import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';

import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import '../apps/app_invocation_service.dart';
import 'task_api_context.dart';
import 'task_api_http.dart';
import 'url_policy.dart';

// 能力枚举迁到了模型层（调度/持久化/宿主共用一份定义）；这里转出以保持
// 既有 `import task_api.dart` 的调用方可用。
export 'package:dobuilder_task_core/dobuilder_task_core.dart'
    show TaskCapability;

// 错误类型与权限集合的稳定入口，调用方不需要知道内部拆分。
export 'task_api_context.dart' show TaskApiException, TaskPermissions;

/// 任务脚本能看到的 `app.*` 能力。
///
/// 只做「按任务授权 + 参数校验 + 资源限制」，不把原始的文件、进程、网络对象
/// 暴露给脚本。所有返回值都必须是 JSON 可编码的类型，方便经桥回传。
///
/// HTTP 的实现拆到 [TaskApiHttpHandler]，其余能力留在本文件；对外接口不变。
class TaskApiHost {
  TaskApiHost({
    required this.permissions,
    required this.urlPolicy,
    http.Client? client,
    Future<List<InternetAddress>> Function(String host)? resolver,
    this.notifier,
    Map<String, String>? storage,
    this.onStorageChanged,
    this.diaryContentReader,
    this.taskRecordsReader,
    this.appInvocationProvider,
    this.maxResponseBytes = 2 * 1024 * 1024,
    this.requestTimeout = const Duration(seconds: 15),
    this.maxHeaderCount = 32,
    this.maxHeaderValueLength = 2048,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _storage = storage ?? <String, String>{} {
    _context = TaskApiContext(
      permissions: permissions,
      urlPolicy: urlPolicy,
      client: _client,
      resolver: resolver ?? InternetAddress.lookup,
      maxResponseBytes: maxResponseBytes,
      requestTimeout: requestTimeout,
      maxHeaderCount: maxHeaderCount,
      maxHeaderValueLength: maxHeaderValueLength,
      storage: _storage,
      notifier: notifier,
      onStorageChanged: onStorageChanged,
      diaryContentReader: diaryContentReader,
      taskRecordsReader: taskRecordsReader,
    );
    _http = TaskApiHttpHandler(_context);
  }

  static final RegExp _storageKeyPattern = RegExp(r'^[A-Za-z0-9_.-]{1,64}$');

  static const int maxStorageKeys = 200;
  static const int maxStorageBytes = 512 * 1024;

  /// `app.diary.read` 单次最多跨多少天。
  static const int maxDiaryRangeDays = 92;

  /// 单日正文最多返回多少字符（超出截断并标记 truncated）。
  static const int maxDiaryDayChars = 20000;

  /// 整次读取返回内容的总字符预算。
  static const int maxDiaryTotalChars = 256000;

  /// `app.tasks.list` 默认与最大返回条数。
  static const int defaultTaskRecordLimit = 50;
  static const int maxTaskRecordLimit = 200;

  final TaskPermissions permissions;
  final UrlPolicy urlPolicy;
  final int maxResponseBytes;
  final Duration requestTimeout;
  final int maxHeaderCount;
  final int maxHeaderValueLength;

  final http.Client _client;
  final bool _ownsClient;
  final Map<String, String> _storage;
  late final TaskApiContext _context;
  late final TaskApiHttpHandler _http;

  final void Function(String title, String body)? notifier;

  /// `app.storage.set` 成功写入内存后调用，用于把值落盘。
  final Future<void> Function(Map<String, String> values)? onStorageChanged;

  /// `app.diary.read` 的数据源：按 `YYYY-MM-DD` 返回当天日记内容，
  /// 无内容返回空串。由装配层注入（生产环境走 [DiaryRepository.contentFor]）。
  final Future<String> Function(String dateKey)? diaryContentReader;

  /// `app.tasks.list` 的数据源：返回最近至多 [limit] 条执行记录的
  /// JSON 可编码快照（新→旧）。由装配层注入（生产环境走任务中心）。
  /// 每条含稳定的 `state` id 与中文 `status`（兼容旧脚本）。
  final Future<List<Map<String, Object?>>> Function(int limit)?
  taskRecordsReader;

  /// `app.invoke` / `app.status` 的调用服务：由装配层注入共享实例。
  ///
  /// 与机器人不同，这里靠任务级 [TaskCapability.apps] 授权，不弹每次确认；
  /// 任务脚本是用户保存过的，不能现场生成命令或任意路径。
  final AppInvocationService? Function()? appInvocationProvider;

  /// 只读快照，便于测试或后续落盘。
  Map<String, String> get storage => UnmodifiableMapView(_storage);

  /// 处理脚本通过 `sendMessage('app', ...)` 发来的一次调用。
  Future<Object?> dispatch(Object? payload) async {
    final request = TaskApiContext.asMap(payload, field: 'payload');
    final op = TaskApiContext.requireString(
      request['op'],
      field: 'op',
      maxLength: 64,
    );
    final args = TaskApiContext.asMap(request['args'], field: 'args');
    switch (op) {
      case 'http.get':
        return _http.get(args);
      case 'storage.get':
        return _storageGet(args);
      case 'storage.set':
        return _storageSet(args);
      case 'notify':
        return _notify(args);
      case 'diary.read':
        return _diaryRead(args);
      case 'tasks.list':
        return _tasksList(args);
      case 'app.invoke':
        return _appInvoke(args);
      case 'app.status':
        return _appStatus(args);
      case 'log':
        return _log(args);
      default:
        throw TaskApiException('unknown_op', '未知能力：$op');
    }
  }

  Object? _storageGet(Map<String, Object?> args) {
    _context.requireCapability(TaskCapability.storage);
    final key = _storageKey(args['key']);
    return _storage[key];
  }

  Future<Object?> _storageSet(Map<String, Object?> args) async {
    _context.requireCapability(TaskCapability.storage);
    final key = _storageKey(args['key']);
    final value = TaskApiContext.requireString(
      args['value'],
      field: 'value',
      maxLength: 64 * 1024,
      trim: false,
    );

    final previous = _storage[key];
    _storage[key] = value;
    if (_storage.length > maxStorageKeys) {
      _restoreStorage(key, previous);
      throw TaskApiException('storage_full', '任务存储最多 $maxStorageKeys 个键');
    }
    var totalBytes = 0;
    for (final entry in _storage.entries) {
      totalBytes += entry.key.length + entry.value.length;
    }
    if (totalBytes > maxStorageBytes) {
      _restoreStorage(key, previous);
      throw TaskApiException(
        'storage_full',
        '任务存储超过 ${maxStorageBytes ~/ 1024} KiB',
      );
    }

    final writer = onStorageChanged;
    if (writer != null) {
      try {
        await writer(
          Map<String, String>.unmodifiable(Map<String, String>.from(_storage)),
        );
      } catch (error) {
        _restoreStorage(key, previous);
        throw TaskApiException('storage_error', '保存任务存储失败：$error');
      }
    }
    return true;
  }

  void _restoreStorage(String key, String? previous) {
    if (previous == null) {
      _storage.remove(key);
    } else {
      _storage[key] = previous;
    }
  }

  String _storageKey(Object? value) {
    final key = TaskApiContext.requireString(
      value,
      field: 'key',
      maxLength: 64,
    );
    if (!_storageKeyPattern.hasMatch(key)) {
      throw const TaskApiException(
        'invalid_argument',
        '存储键只能包含字母、数字、下划线、点和短横线，最长 64',
      );
    }
    return key;
  }

  Future<Object?> _diaryRead(Map<String, Object?> args) async {
    _context.requireCapability(TaskCapability.diary);
    final reader = diaryContentReader;
    if (reader == null) {
      throw const TaskApiException('capability_unavailable', '当前没有可用的日记数据源');
    }
    final fromKey = _requireDateKey(args['from'], field: 'from');
    final toKey = _requireDateKey(args['to'], field: 'to');
    final from = DateTime.parse(fromKey);
    final to = DateTime.parse(toKey);
    if (to.isBefore(from)) {
      throw const TaskApiException('invalid_argument', 'to 不能早于 from');
    }
    final spanDays = to.difference(from).inDays + 1; // 闭区间天数，两端都是本地零点。
    if (spanDays > maxDiaryRangeDays) {
      throw TaskApiException(
        'range_too_large',
        '一次最多读取 $maxDiaryRangeDays 天，请分段读取',
      );
    }

    final days = <Map<String, Object?>>[];
    var usedChars = 0;
    var truncated = false;
    for (
      var day = DateTime(from.year, from.month, from.day);
      !day.isAfter(to);
      day = DateTime(day.year, day.month, day.day + 1)
    ) {
      final dateKey = _formatDateKey(day);
      String content;
      try {
        content = await reader(dateKey);
      } on TaskApiException {
        rethrow;
      } catch (error) {
        throw TaskApiException('diary_read_failed', '读取 $dateKey 失败：$error');
      }
      if (content.isEmpty) {
        continue;
      }
      if (content.length > maxDiaryDayChars) {
        content = content.substring(0, maxDiaryDayChars);
        truncated = true;
      }
      if (usedChars + content.length > maxDiaryTotalChars) {
        truncated = true;
        break;
      }
      usedChars += content.length;
      days.add(<String, Object?>{'date': dateKey, 'content': content});
    }
    return <String, Object?>{
      'from': fromKey,
      'to': toKey,
      'days': days,
      'truncated': truncated,
    };
  }

  Future<Object?> _tasksList(Map<String, Object?> args) async {
    _context.requireCapability(TaskCapability.tasks);
    final provider = taskRecordsReader;
    if (provider == null) {
      throw const TaskApiException('capability_unavailable', '当前没有可用的任务记录源');
    }
    var limit = defaultTaskRecordLimit;
    final rawLimit = args['limit'];
    if (rawLimit != null) {
      if (rawLimit is! num) {
        throw const TaskApiException('invalid_argument', 'limit 必须是数字');
      }
      limit = rawLimit.round();
      if (limit < 1 || limit > maxTaskRecordLimit) {
        throw TaskApiException(
          'invalid_argument',
          'limit 必须在 1 到 $maxTaskRecordLimit 之间',
        );
      }
    }
    return provider(limit);
  }

  Future<Object?> _appInvoke(Map<String, Object?> args) async {
    _context.requireCapability(TaskCapability.apps);
    final invocation = appInvocationProvider?.call();
    if (invocation == null) {
      throw const TaskApiException('capability_unavailable', '当前没有可用的应用调用服务');
    }
    final appId = TaskApiContext.requireString(
      args['app'],
      field: 'app',
      maxLength: 64,
    );
    final actionId = TaskApiContext.requireString(
      args['action'],
      field: 'action',
      maxLength: 64,
    );
    final app = invocation.findApp(appId);
    if (app == null) {
      throw TaskApiException('unknown_app', '未注册的应用：$appId');
    }
    final spec = app.invokeSpec(actionId);
    if (spec == null) {
      throw TaskApiException('unknown_action', '应用 $appId 没有动作 $actionId');
    }

    final rawArgs = args['args'];
    if (rawArgs != null && rawArgs is! Map) {
      throw const TaskApiException('invalid_argument', 'args 必须是对象');
    }
    final invokeArgs = <String, dynamic>{
      for (final entry
          in (rawArgs as Map? ?? const <dynamic, dynamic>{}).entries)
        '${entry.key}': entry.value,
    };
    final validationError = invocation.validate(spec, invokeArgs);
    if (validationError != null) {
      throw TaskApiException('invalid_argument', validationError);
    }

    // 与机器人共用同一条调用链路；notInstalled 作为规范失败随结果返回。
    final result = await invocation.invoke(app, spec, invokeArgs);
    return <String, Object?>{
      'ok': result.ok,
      'reason': result.outcome.name,
      'message': result.message,
      'app': app.id,
      'action': spec.id,
      if (result.stdout.isNotEmpty) 'stdout': result.stdout,
      if (result.stderr.isNotEmpty) 'stderr': result.stderr,
      if (result.exitCode != null) 'exitCode': result.exitCode,
    };
  }

  Future<Object?> _appStatus(Map<String, Object?> args) async {
    _context.requireCapability(TaskCapability.apps);
    final invocation = appInvocationProvider?.call();
    if (invocation == null) {
      throw const TaskApiException('capability_unavailable', '当前没有可用的应用调用服务');
    }
    final appId = TaskApiContext.requireString(
      args['app'],
      field: 'app',
      maxLength: 64,
    );
    final app = invocation.findApp(appId);
    if (app == null) {
      throw TaskApiException('unknown_app', '未注册的应用：$appId');
    }
    final status = await invocation.status(app);
    return <String, Object?>{
      'app': app.id,
      'installed': status.installed,
      'unsupported': status.unsupported,
      if (status.location != null) 'location': status.location!,
    };
  }

  static String _requireDateKey(Object? value, {required String field}) {
    final text = TaskApiContext.requireString(
      value,
      field: field,
      maxLength: 10,
    );
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text) ||
        DateTime.tryParse(text) == null) {
      throw TaskApiException('invalid_argument', '$field 必须是 YYYY-MM-DD');
    }
    return text;
  }

  static String _formatDateKey(DateTime day) {
    return '${day.year.toString().padLeft(4, '0')}-'
        '${day.month.toString().padLeft(2, '0')}-'
        '${day.day.toString().padLeft(2, '0')}';
  }

  Object? _notify(Map<String, Object?> args) {
    _context.requireCapability(TaskCapability.notify);
    final title = TaskApiContext.requireString(
      args['title'],
      field: 'title',
      maxLength: 120,
    );
    final body = TaskApiContext.requireString(
      args['body'],
      field: 'body',
      maxLength: 2000,
    );
    final sink = notifier;
    if (sink == null) {
      throw const TaskApiException('notify_unavailable', '当前没有可用的通知通道');
    }
    sink(title, body);
    return true;
  }

  Object? _log(Map<String, Object?> args) {
    final level = TaskApiContext.optionalString(
      args['level'],
      field: 'level',
      maxLength: 16,
    )?.toLowerCase();
    final message = TaskApiContext.requireString(
      args['message'],
      field: 'message',
      maxLength: 2000,
    );
    switch (level ?? 'info') {
      case 'debug':
        AppLogger.instance.debug('Automation', message);
        return null;
      case 'warn':
        AppLogger.instance.warn('Automation', message);
        return null;
      case 'error':
        AppLogger.instance.error('Automation', message);
        return null;
      default:
        AppLogger.instance.info('Automation', message);
        return null;
    }
  }

  void dispose() {
    if (_ownsClient) {
      _client.close();
    }
  }
}
