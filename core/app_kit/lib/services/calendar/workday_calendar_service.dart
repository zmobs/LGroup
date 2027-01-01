import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';
import 'workday_local_collector.dart';
import 'workday_package_client.dart';

/// 法定工作日数据的本机容器与分发同步。
///
/// 数据包放在 `<数据目录>/calendar/cn_workdays.json`；不存在或损坏时退回
/// 「周一至周五」并标记 `weekday-fallback`，不阻断日历规则运行，但界面会
/// 显示数据版本与覆盖截止日。
///
/// 采集与分发链路（方案 §2.2）：
/// - 配置了 [WorkdayLocalCollector] 时由**本机直接采集**上游 holiday-cn 年度文件
///   （当年与次年），服务端分发地址仅在采集失败/离线时作兜底镜像；
/// - 启动后按 [checkInterval]（默认一周）检查一次 [packageUrl]，带 ETag；
/// - 数据包必须通过 schema、checksum（配置公钥时含签名）与覆盖期校验；
/// - 校验通过后用临时文件原子替换本机数据，并 `notifyListeners()`，
///   由组合根通知 [VisionService] 重算下一次触发；
/// - 网络失败或校验失败保留旧数据，[lastSyncError] 供界面提示。
class WorkdayCalendarService extends ChangeNotifier {
  WorkdayCalendarService({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static final WorkdayCalendarService instance = WorkdayCalendarService();

  static const String sourceId = 'builtin.workday.calendar';

  /// 中国大陆工作日插件声明的观测点全局 id。
  static const String cnPluginPointId = 'com.dobuilder.workday_cn.workday';
  static const String fileName = 'cn_workdays.json';
  static const String metaFileName = 'cn_workdays.meta.json';
  static const String _tag = 'WorkdayCalendar';

  /// 默认检查间隔：客户端每周看一次数据包。
  static const Duration defaultCheckInterval = Duration(days: 7);

  /// 失败后的重试间隔；避免离线启动被反复请求拖慢。
  static const Duration defaultFailureRetry = Duration(hours: 1);

  final DateTime Function() _clock;

  Directory? _dataDirectory;
  HolidayDataSet _data = HolidayDataSet.weekdayFallback();
  bool _loaded = false;
  String? _loadError;

  WorkdayPackageClient? _packageClient;
  WorkdayLocalCollector? _localCollector;
  Duration _checkInterval = defaultCheckInterval;
  Duration _failureRetry = defaultFailureRetry;
  _SyncMeta? _meta;
  bool _syncing = false;
  String? _lastSyncError;

  HolidayDataSet get data => _data;

  String? get loadError => _loadError;

  bool get loaded => _loaded;

  bool get usingFallback => _data.version == 'weekday-fallback';

  /// 已配置的数据包地址；为空表示只读本机数据，不联网。
  Uri? get packageUrl => _packageClient?.endpoint;

  /// 是否配置了本机采集或服务端兜底通道。
  bool get canSync => _localCollector != null || _packageClient != null;

  /// 最近一次同步的错误；成功后清空。
  String? get lastSyncError => _lastSyncError;

  /// 是否正在同步。
  bool get syncing => _syncing;

  /// 本机数据包的 checksum（来自上次成功同步的元数据）。
  String? get packageChecksum => _meta?.checksum;

  /// 上次成功检查/更新的时间。
  DateTime? get lastCheckedAt {
    final ms = _meta?.lastCheckedAtMs;
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<void> configure(
    Directory directory, {
    Uri? packageUrl,
    http.Client? packageHttpClient,
    String? packagePublicKey,
    WorkdayLocalCollector? localCollector,
    Duration checkInterval = defaultCheckInterval,
    Duration failureRetry = defaultFailureRetry,
    bool autoSync = true,
  }) async {
    final directoryChanged =
        _dataDirectory == null || _dataDirectory!.path != directory.path;
    _dataDirectory = directory;
    if (directoryChanged) {
      _meta = null;
    }
    if (localCollector != null) {
      _localCollector = localCollector;
    }
    if (packageUrl != null) {
      _packageClient = WorkdayPackageClient(
        endpoint: packageUrl,
        httpClient: packageHttpClient,
        publicKeyBase64: packagePublicKey,
        clock: _clock,
      );
    }
    _checkInterval = checkInterval;
    _failureRetry = failureRetry;
    await reload();
    if (autoSync && (_packageClient != null || _localCollector != null)) {
      unawaited(syncIfDue());
    }
  }

  Future<void> reload() async {
    final directory = _dataDirectory;
    if (directory == null) {
      _loaded = true;
      notifyListeners();
      return;
    }
    final file = _packageFile(directory);
    if (!await file.exists()) {
      _data = HolidayDataSet.weekdayFallback();
      _loadError = '未安装法定工作日数据包，暂按周一至周五判断';
      _loaded = true;
      notifyListeners();
      return;
    }
    try {
      final parsed = HolidayDataSet.fromJson(
        jsonDecode(await file.readAsString()),
      );
      if (parsed == null) {
        throw const FormatException('工作日数据包字段不完整');
      }
      _data = parsed;
      _loadError = null;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '读取法定工作日数据失败，继续使用旧数据',
        error: error,
        stackTrace: stackTrace,
      );
      _loadError = '$error';
    }
    _loaded = true;
    notifyListeners();
  }

  /// 到点才检查；[force] 用于设置页的「立即检查」。
  Future<void> syncIfDue({bool force = false}) async {
    final client = _packageClient;
    final directory = _dataDirectory;
    if (client == null || directory == null) {
      return;
    }
    final meta = await _loadMeta(directory);
    final next = meta.nextAttemptAtMs ?? 0;
    if (!force && _clock().millisecondsSinceEpoch < next) {
      return;
    }
    await sync(force: force);
  }

  /// 采集/拉取并应用数据包；失败时保留本机数据，不抛出网络/校验异常。
  Future<WorkdayFetchResult> sync({bool force = false}) async {
    final client = _packageClient;
    final localCollector = _localCollector;
    final directory = _dataDirectory;
    if (client == null && localCollector == null) {
      return const WorkdayFetchResult(
        status: WorkdayPackageStatus.unavailable,
        message: '未配置数据包采集或分发地址',
      );
    }
    if (directory == null) {
      return const WorkdayFetchResult(
        status: WorkdayPackageStatus.unavailable,
        message: '数据目录未就绪',
      );
    }
    if (_syncing) {
      return const WorkdayFetchResult(
        status: WorkdayPackageStatus.busy,
        message: '数据包同步进行中',
      );
    }
    _syncing = true;
    try {
      final meta = await _loadMeta(directory);
      var result = localCollector != null
          ? await localCollector.collect()
          : const WorkdayFetchResult(
              status: WorkdayPackageStatus.unavailable,
              message: '未配置数据包采集地址',
            );
      if (result.status == WorkdayPackageStatus.unavailable && client != null) {
        final localMessage = result.message;
        result = await client.fetch(etag: meta.etag);
        if (result.status == WorkdayPackageStatus.unavailable &&
            localMessage != null &&
            localMessage.isNotEmpty) {
          result = WorkdayFetchResult(
            status: result.status,
            etag: result.etag,
            message: '$localMessage；兜底分发也失败：${result.message ?? ''}',
          );
        }
      }
      final now = _clock();
      if (result.status == WorkdayPackageStatus.updated &&
          !usingFallback &&
          result.package != null &&
          meta.checksum != null &&
          result.package!.checksum == meta.checksum) {
        result = WorkdayFetchResult(
          status: WorkdayPackageStatus.notModified,
          etag: result.etag,
          message: '数据包未更新',
        );
      }
      switch (result.status) {
        case WorkdayPackageStatus.updated:
          final package = result.package!;
          if (!usingFallback &&
              package.data.coverageEnd.compareTo(_data.coverageEnd) < 0) {
            final message =
                '数据包覆盖期早于本机数据'
                '（${package.data.coverageEnd} < ${_data.coverageEnd}）';
            _lastSyncError = message;
            meta.nextAttemptAtMs = now
                .add(_failureRetry)
                .millisecondsSinceEpoch;
            await _writeMeta(directory, meta);
            AppLogger.instance.warn(_tag, message);
            return WorkdayFetchResult(
              status: WorkdayPackageStatus.unavailable,
              message: message,
            );
          }
          await _writeAtomically(
            _packageFile(directory),
            jsonEncode(package.data.toJson()),
          );
          _data = package.data;
          _loadError = null;
          _lastSyncError = null;
          meta
            ..etag = result.etag ?? meta.etag
            ..checksum = package.checksum
            ..version = package.data.version
            ..lastCheckedAtMs = now.millisecondsSinceEpoch
            ..nextAttemptAtMs = now.add(_checkInterval).millisecondsSinceEpoch;
          await _writeMeta(directory, meta);
          _loaded = true;
          notifyListeners();
          AppLogger.instance.info(
            _tag,
            '法定工作日数据包已更新：${package.data.version}'
            '（覆盖至 ${package.data.coverageEnd}）',
          );
          return result;
        case WorkdayPackageStatus.notModified:
          _lastSyncError = null;
          meta
            ..etag = result.etag ?? meta.etag
            ..lastCheckedAtMs = now.millisecondsSinceEpoch
            ..nextAttemptAtMs = now.add(_checkInterval).millisecondsSinceEpoch;
          await _writeMeta(directory, meta);
          return result;
        case WorkdayPackageStatus.unavailable:
        case WorkdayPackageStatus.busy:
          _lastSyncError = result.message ?? '数据包同步失败';
          meta.nextAttemptAtMs = now.add(_failureRetry).millisecondsSinceEpoch;
          await _writeMeta(directory, meta);
          AppLogger.instance.debug(_tag, '检查法定工作日数据包失败：$_lastSyncError');
          return result;
      }
    } catch (error, stackTrace) {
      _lastSyncError = '$error';
      AppLogger.instance.warn(
        _tag,
        '同步法定工作日数据包失败，继续使用旧数据',
        error: error,
        stackTrace: stackTrace,
      );
      return WorkdayFetchResult(
        status: WorkdayPackageStatus.unavailable,
        message: _lastSyncError,
      );
    } finally {
      _syncing = false;
    }
  }

  bool isWorkday(DateTime instant) => _data.isWorkday(instant);

  /// 北京时间今天（本地零点的日期对象，字段即北京日期）。
  DateTime get todayBeijing {
    final wall = _clock().toUtc().add(beijingOffset);
    return DateTime(wall.year, wall.month, wall.day);
  }

  /// 从 [from] 当天起找最近的工作日（含当天），最多向后找 400 天。
  DateTime? nextWorkdayOnOrAfter(DateTime from) {
    final base = DateTime.utc(from.year, from.month, from.day);
    for (var offset = 0; offset <= 400; offset++) {
      final day = base.add(Duration(days: offset));
      if (_data.isWorkdayDate(day.year, day.month, day.day)) {
        return DateTime(day.year, day.month, day.day);
      }
    }
    return null;
  }

  /// 最近的工作日（含今天）；数据异常时返回 null。
  DateTime? get nextWorkday => nextWorkdayOnOrAfter(todayBeijing);

  /// 某个日期在数据包里的性质；超出覆盖范围时返回 null。
  WorkdayDayKind? kindOnDate(DateTime date) {
    if (!_data.coversDate(date.year, date.month, date.day)) {
      return null;
    }
    final key = _dateKeyOf(date);
    if (_data.workdays.contains(key)) {
      return WorkdayDayKind.makeupWorkday;
    }
    if (_data.holidays.contains(key)) {
      return WorkdayDayKind.holiday;
    }
    return _data.isWorkdayDate(date.year, date.month, date.day)
        ? WorkdayDayKind.workday
        : WorkdayDayKind.restDay;
  }

  static String _dateKeyOf(DateTime date) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year.toString().padLeft(4, '0')}-${two(date.month)}-'
        '${two(date.day)}';
  }

  String get todayKey => beijingDateKey(DateTime.now());

  /// 下一个放假日；数据包没有放假日时返回 null。
  String? get nextHoliday {
    final today = todayKey;
    String? next;
    for (final key in _data.holidays) {
      if (key.compareTo(today) < 0) {
        continue;
      }
      if (next == null || key.compareTo(next) < 0) {
        next = key;
      }
    }
    return next;
  }

  String get coverageEnd => _data.coverageEnd;

  String get version => _data.version;

  File _packageFile(Directory directory) => File(
    '${directory.path}${Platform.pathSeparator}calendar'
    '${Platform.pathSeparator}$fileName',
  );

  File _metaFile(Directory directory) => File(
    '${directory.path}${Platform.pathSeparator}calendar'
    '${Platform.pathSeparator}$metaFileName',
  );

  Future<_SyncMeta> _loadMeta(Directory directory) async {
    final cached = _meta;
    if (cached != null) {
      return cached;
    }
    var meta = _SyncMeta.empty();
    final file = _metaFile(directory);
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          meta = _SyncMeta.fromJson(decoded);
        }
      }
    } catch (error) {
      AppLogger.instance.debug(_tag, '工作日同步元数据损坏，按未同步处理：$error');
    }
    _meta = meta;
    return meta;
  }

  Future<void> _writeMeta(Directory directory, _SyncMeta meta) async {
    _meta = meta;
    try {
      await _writeAtomically(_metaFile(directory), jsonEncode(meta.toJson()));
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '写入工作日同步元数据失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 先写临时文件再替换，避免半截文件被当成有效数据包。
  Future<void> _writeAtomically(File target, String content) async {
    final directory = target.parent;
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final temp = File('${target.path}.tmp');
    await temp.writeAsString(content, flush: true);
    if (await target.exists()) {
      await target.delete();
    }
    await temp.rename(target.path);
  }
}

/// 周一至周日的短标签。
String workdayWeekdayLabel(DateTime date) {
  const labels = <String>['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  return labels[(date.weekday - DateTime.monday).clamp(0, 6)];
}

/// 日历视图里单日期的性质。
enum WorkdayDayKind {
  /// 正常工作（周一至周五，或数据包没有特殊标记）。
  workday,

  /// 周末休息。
  restDay,

  /// 法定节假日。
  holiday,

  /// 调休上班（法定休息日但需要上班）。
  makeupWorkday,
}

class _SyncMeta {
  _SyncMeta({
    this.etag,
    this.checksum,
    this.version,
    this.lastCheckedAtMs,
    this.nextAttemptAtMs,
  });

  factory _SyncMeta.empty() => _SyncMeta();

  factory _SyncMeta.fromJson(Map<Object?, Object?> raw) => _SyncMeta(
    etag: raw['etag'] is String ? raw['etag'] as String : null,
    checksum: raw['checksum'] is String ? raw['checksum'] as String : null,
    version: raw['version'] is String ? raw['version'] as String : null,
    lastCheckedAtMs: raw['lastCheckedAtMs'] is num
        ? (raw['lastCheckedAtMs'] as num).toInt()
        : null,
    nextAttemptAtMs: raw['nextAttemptAtMs'] is num
        ? (raw['nextAttemptAtMs'] as num).toInt()
        : null,
  );

  String? etag;
  String? checksum;
  String? version;
  int? lastCheckedAtMs;
  int? nextAttemptAtMs;

  Map<String, Object?> toJson() => <String, Object?>{
    if (etag != null) 'etag': etag,
    if (checksum != null) 'checksum': checksum,
    if (version != null) 'version': version,
    if (lastCheckedAtMs != null) 'lastCheckedAtMs': lastCheckedAtMs,
    if (nextAttemptAtMs != null) 'nextAttemptAtMs': nextAttemptAtMs,
  };
}
