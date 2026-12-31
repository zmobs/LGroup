import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderDelivery, ReminderKind, ReminderLimits, RunOn;
import 'package:path/path.dart' as p;

import '../../../core/app_logger.dart';
import '../../../core/internal_reminder_api.dart';
import '../../../core/formatters.dart';
import '../../../core/reminder_relative_time.dart';
import '../../../data/diary_meta_database.dart';
import '../../../data/diary_reminder_migration.dart';
import '../../../data/diary_reminder_repository.dart';
import '../../../data/diary_reminder_state_store.dart';
import '../../../data/diary_repository.dart';
import '../../../data/reminder_repository.dart';
import '../../../models/diary_reminder.dart';
import '../../../models/task_record.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../../task/models/task_outcome.dart';
import '../../task/records/task_center_service.dart';
import '../../task/scheduler/scheduled_job.dart';
import '../../task/scheduler/task_schedule.dart';
import '../../task/scheduler/task_scheduler.dart';

typedef DiaryReminderNotifier = Future<void> Function(DiaryReminder reminder);

/// 按"当前数据目录"新建提醒存储；切换目录时用它重绑，避免写入旧路径。
///
/// 返回 null 表示这次没能建起来（例如迁移失败），调用方退回 SQLite。
typedef ReminderRepositoryFactory = Future<ReminderRepository?> Function(
  Directory diaryDirectory,
);

/// 全部提醒的汇总统计。
class DiaryReminderStats {
  const DiaryReminderStats({required this.pending, required this.done});

  final int pending;
  final int done;
}

/// 日记定时提醒服务。
///
/// 数据由外部注入的 [ReminderRepository] 提供：主力端是提醒中心内核
/// （`reminders/reminders.json`，与 `remind` CLI 共用），测试与回退路径是
/// SQLite。服务本身只管增删改、调度、到点判定与「每天提前提醒」去重缓存。
///
/// 到点投递分两层：应用内横幅放进 [notices] 由顶部横幅展示；后台兜底
/// （托盘 / 系统通知 / 提示音）交给宿主注入的 [onNotify]，主力端接
/// `AttentionDelivery.deliverReminder`。到点只写 `notifiedAt`（已提醒），
/// 用户确认后才 `done`，因此横幅自动收起不会让提醒无声消失。
class ReminderService extends ChangeNotifier implements InternalReminderApi {
  ReminderService({
    required Directory directory,
    DiaryReminderNotifier? onNotify,
    DateTime Function()? clock,
    this.checkInterval = const Duration(seconds: 20),
    TaskCenterService? taskCenter,
    TaskScheduler? scheduler,
    ReminderRepository? repository,
    ReminderRepositoryFactory? repositoryFactory,
    this.deviceId,
  }) : _directory = directory,
       _metaDatabase = DiaryMetaDatabase(directory),
       _stateStore = DiaryReminderStateStore(directory),
       _onNotify = onNotify ?? ((_) async {}),
       _clock = clock ?? DateTime.now,
       _injectedRepository = repository,
       // 命名参数不能直接写成 this._privateField，这里只能显式赋值。
       // ignore: prefer_initializing_formals
       _repositoryFactory = repositoryFactory {
    _scheduler =
        scheduler ??
        TaskScheduler(
          taskCenter: taskCenter ?? TaskCenterService.instance,
          clock: _clock,
          tickInterval: checkInterval,
        );
    _ownsScheduler = scheduler == null;
    _repository = repository ?? DiaryReminderRepository(_metaDatabase);
    _migration = DiaryReminderMigration(
      directory: directory,
      diaryRepository: DiaryRepository(directory),
      repository: _repository,
    );
  }

  static int _idSequence = 0;
  static const String _dailyPrefix = 'daily:';
  static const String _owner = 'dashboard.reminder';

  final DiaryReminderNotifier _onNotify;
  final DateTime Function() _clock;
  final Duration checkInterval;

  /// 本机设备标识（`dev_<hex>`）；用于绑定新建提醒的触发范围与判断是否触发。
  /// 为空时新提醒不绑定（旧语义），带 `one` 范围的提醒在本机不会触发。
  final String? deviceId;
  late final TaskScheduler _scheduler;
  late final bool _ownsScheduler;
  final Set<String> _scheduledIds = <String>{};

  Directory _directory;
  DiaryMetaDatabase _metaDatabase;
  DiaryReminderStateStore _stateStore;
  late ReminderRepository _repository;

  /// 宿主注入的存储（主力端用提醒中心内核）；为空时用 SQLite。
  final ReminderRepository? _injectedRepository;

  /// 切换数据目录时按新目录重建存储。
  final ReminderRepositoryFactory? _repositoryFactory;

  /// 本次运行里已经弹过横幅的通知 id：只在内存，避免每次 refresh 重弹。
  final Set<String> _announcedNoticeIds = <String>{};
  late DiaryReminderMigration _migration;

  List<DiaryReminder> _reminders = const [];
  List<DiaryReminderNotice> _notices = const [];
  int _noticeSequence = 0;
  Set<String> _fired = {};
  Future<void> _refreshQueue = Future<void>.value();
  Future<void> _stateQueue = Future<void>.value();
  bool _initialized = false;
  bool _checking = false;
  bool _closed = false;
  bool _suspended = false;

  /// 最近一次检查到点提醒的时间；只在内存，不写盘。
  DateTime? lastCheckAt;

  bool get initialized => _initialized;

  List<DiaryReminder> get reminders => List.unmodifiable(_reminders);

  /// 等待在界面顶部横幅展示的通知，按触发顺序排列。
  List<DiaryReminderNotice> get notices => List.unmodifiable(_notices);

  /// 关闭一条横幅；不影响提醒本身的状态与去重缓存。
  void dismissNotice(String id) {
    if (!_notices.any((notice) => notice.id == id)) {
      return;
    }
    _notices = [
      for (final notice in _notices)
        if (notice.id != id) notice,
    ];
    notifyListeners();
  }

  /// 与其他日记元数据（标签、主题）共用的数据库连接。
  DiaryMetaDatabase get metaDatabase => _metaDatabase;

  /// 全部提醒的状态汇总，供提醒管理界面展示。
  Future<DiaryReminderStats> stats() async {
    final counts = await _repository.statusCounts();
    return DiaryReminderStats(
      pending: counts[DiaryReminder.statusPending] ?? 0,
      done: counts[DiaryReminder.statusDone] ?? 0,
    );
  }

  /// 日历上展示的提醒日期：只有真正完成的提醒才不再占用圆点，外部通知不算日记提醒。
  ///
  /// 到点但还没确认的提醒保留圆点——它仍然是这一天待处理的事，
  /// 圆点消失就等于「提醒已经无声处理掉了」。
  Set<String> get reminderDates => {
    for (final item in _reminders)
      if (!item.isDone && !item.isNotice && !item.isCondition) item.dateKey,
  };

  int get pendingCount => _reminders
      .where((reminder) => !reminder.isNotified && !reminder.isCondition)
      .length;

  /// 待确认的外部通知数量：侧栏「提醒中心」角标用。
  int get pendingNoticeCount =>
      _reminders.where((item) => item.isNotice && !item.isDone).length;

  /// 需要用户看一眼的条目：到点未确认的定时提醒 + 待确认的外部通知。
  ///
  /// 与 [pendingCount] 不同，已经触发过的提醒不会因为「弹过横幅」就消失，
  /// 只有真正完成（或稍后/顺延回未来）后才会从这里移除。
  int get unconfirmedCount =>
      _reminders.where((item) => item.isAwaitingAck).length;

  /// 每条待触发提醒的下一次“需要占用注意力”的时间（提醒 id → 时间）。
  ///
  /// 与调度器注册的任务保持一致，供设备任务聚合层回答“下一次什么时候
  /// 触发”，避免外部再按 `scheduledAt` 自行猜测（每日提前提醒比它更早）。
  /// 这条提醒是否归属本机触发范围。
  ///
  /// 没有 `runOn` 的旧数据视为不限制（继续在本机触发）；`one` 必须匹配本机
  /// 设备标识，`all` 任何设备都触发。不匹配时直接跳过，不记跳过记录、不补跑。
  bool _matchesRunOn(DiaryReminder reminder) {
    final runOn = reminder.runOn;
    if (runOn == null) {
      return true;
    }
    return runOn.matches(deviceId);
  }

  Map<String, DateTime> get nextTriggers {
    final now = _clock();
    final triggers = <String, DateTime>{};
    for (final reminder in _reminders) {
      if (reminder.isNotified || !_matchesRunOn(reminder)) {
        continue;
      }
      final next = _nextTriggerFor(reminder, now);
      if (next != null) {
        triggers[reminder.id] = next;
      }
    }
    return triggers;
  }

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    // 外部没有注入共享调度器时，本服务自己持有并启动它，保证独立运行
    // （测试、无头宿主）也能在到点触发。
    if (_ownsScheduler) {
      _scheduler.start();
    }
    await _migrate();
    _fired = await _loadFiredState();
    await refresh();
    await checkDue(aggregate: true);
    _syncSchedules();
  }

  /// 数据目录切换后重新加载对应目录下的提醒。
  Future<void> updateDirectory(Directory directory) async {
    if (p.equals(p.normalize(directory.path), p.normalize(_directory.path))) {
      return;
    }
    await suspend();
    _directory = directory;
    _stateStore = DiaryReminderStateStore(directory);
    await resume();
  }

  /// 账号切换后提醒存储根目录随账号目录变化，重新打开当前数据目录下的仓储。
  ///
  /// 等价于先挂起再恢复：释放旧连接、按当前会话重新解析存储路径并重排调度。
  Future<void> rebindStorage() async {
    if (!_initialized || _closed) {
      return;
    }
    await suspend();
    if (_closed) {
      return;
    }
    await resume();
  }

  /// 暂停调度并关闭数据库连接，供备份恢复等会替换数据目录的操作使用。
  ///
  /// 恢复流程会整体替换数据目录；如果不先释放连接，Windows 上旧目录可能
  /// 因为文件被占用而无法移动/删除，恢复后的新库也无法被正确打开。
  Future<void> suspend() async {
    // 挂起期间不再重排任务：数据库即将关闭，调度器触发也只会失败。
    _suspended = true;
    _clearSchedules();
    if (_ownsScheduler) {
      _scheduler.stop();
    }
    await _refreshQueue;
    await _stateQueue;
    await _metaDatabase.close();
  }

  /// 重新打开数据库、恢复调度。数据目录未变时也适用（例如恢复备份之后）。
  Future<void> resume() async {
    _suspended = false;
    await _metaDatabase.close();
    if (_ownsScheduler) {
      _scheduler.start();
    }
    _metaDatabase = DiaryMetaDatabase(_directory);
    final factory = _repositoryFactory;
    if (factory != null) {
      _repository =
          await factory(_directory) ?? DiaryReminderRepository(_metaDatabase);
    } else {
      _repository =
          _injectedRepository ?? DiaryReminderRepository(_metaDatabase);
    }
    _migration = DiaryReminderMigration(
      directory: _directory,
      diaryRepository: DiaryRepository(_directory),
      repository: _repository,
    );
    _reminders = const [];
    _notices = const [];
    _announcedNoticeIds.clear();
    _fired = {};
    if (!_initialized) {
      return;
    }
    await _migrate();
    _fired = await _loadFiredState();
    await refresh();
    await checkDue(aggregate: true);
    _syncSchedules();
  }

  void _clearSchedules() {
    for (final id in _scheduledIds) {
      _scheduler.unregister(id);
    }
    _scheduledIds.clear();
  }

  List<DiaryReminder> remindersFor(DateTime date) {
    final key = formatDateKey(date);
    return [
      for (final reminder in _reminders)
        if (!reminder.isNotice &&
            !reminder.isCondition &&
            reminder.dateKey == key)
          reminder,
    ];
  }

  /// 绑定到某一日记页（`pg_xxx`）的全部提醒，供日记右侧面板展示。
  ///
  /// 与 [remindersFor] 不同，不看提醒的触发时间；完成的提醒也会返回，
  /// 只有删除后才不再出现。外部通知与条件规则不属于日记页提醒。
  List<DiaryReminder> remindersForPage(String pageId) {
    final key = pageId.trim();
    if (key.isEmpty) {
      return const [];
    }
    final result = [
      for (final reminder in _reminders)
        if (!reminder.isNotice &&
            !reminder.isCondition &&
            reminder.pageId == key)
          reminder,
    ];
    result.sort((a, b) {
      final byTime = a.scheduledAt.compareTo(b.scheduledAt);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    return result;
  }

  /// 重新从数据库加载全部提醒。
  Future<void> refresh() {
    final task = _refreshQueue.then((_) => _loadAll());
    _refreshQueue = task.then<void>((_) {}, onError: (Object _) {});
    return task;
  }

  Future<DiaryReminder> addReminder({
    required DateTime scheduledAt,
    required String message,
    String body = '',
    String pageId = '',
    bool remindDaily = false,
    RunOn? runOn,
    ReminderDelivery? delivery,
  }) async {
    final trimmed = message.trim();
    final local = deviceId?.trim() ?? '';
    final reminder = DiaryReminder(
      id: _newId(),
      scheduledAt: scheduledAt,
      message: trimmed.isEmpty ? '该写日记了' : trimmed,
      body: _truncate(body.trim(), ReminderLimits.bodyMaxLength),
      pageId: pageId.trim(),
      remindDaily: remindDaily,
      runOn: runOn ?? (local.isEmpty ? null : RunOn.one(local)),
      delivery: delivery,
      createdAt: _clock(),
    );
    await _repository.insert(reminder);
    await _applyReminders([..._reminders, reminder]);
    return reminder;
  }

  /// 用相对时间创建提醒，例如「5 分钟后」「十分钟后」「2 天后」。
  ///
  /// 相对表达只用来算出 [DiaryReminder.scheduledAt]，不会存进数据库；
  /// [now] 可注入固定时钟，便于界面预览与测试对齐同一个基准时刻。
  Future<DiaryReminder> addReminderIn({
    required String relative,
    required String message,
    String pageId = '',
    bool remindDaily = false,
    ReminderDelivery? delivery,
    DateTime Function()? now,
  }) {
    final scheduledAt = resolveReminderRelativeTime(
      relative,
      (now ?? _clock)(),
    );
    return addReminder(
      scheduledAt: scheduledAt,
      message: message,
      pageId: pageId,
      remindDaily: remindDaily,
      delivery: delivery,
    );
  }

  /// 内部模块投递一条事件通知（投递即待确认）。
  ///
  /// 与外部 `remind add` / 收件箱 JSON 走同一份提醒中心存储；写入后会立即
  /// 进入内存列表并触发横幅与提示音，同一 [InternalReminderNotice.id] 重复
  /// 投递时不再重复写入。字段超长时按提醒内核上限截断。
  @override
  Future<bool> postNotice(InternalReminderNotice notice) async {
    final title = _truncate(notice.title.trim(), ReminderLimits.titleMaxLength);
    if (title.isEmpty) {
      return false;
    }
    final source = _truncate(
      notice.source.trim().isEmpty ? 'manual' : notice.source.trim(),
      ReminderLimits.sourceMaxLength,
    );
    final requestedId = notice.id?.trim() ?? '';
    if (requestedId.isNotEmpty && _find(requestedId) != null) {
      return false;
    }
    final id =
        requestedId.isEmpty || requestedId.length > ReminderLimits.idMaxLength
        ? _newId()
        : requestedId;
    final now = _clock();
    final rawUrl = notice.url?.trim() ?? '';
    final reminder = DiaryReminder(
      id: id,
      scheduledAt: now,
      message: title,
      createdAt: now,
      kind: ReminderKind.notice,
      source: source,
      body: _truncate(notice.body.trim(), ReminderLimits.bodyMaxLength),
      url: rawUrl.isEmpty ? null : rawUrl,
      severity: notice.severity,
      delivery: notice.delivery,
    );
    try {
      await _repository.insert(reminder);
      await _applyReminders([..._reminders, reminder]);
      return true;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryReminder',
        '投递内部通知失败：$title',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  /// 同步某一来源的活跃待确认通知：新增静默写入，消失的标记完成。
  @override
  Future<void> syncNotices({
    required String source,
    required Map<String, InternalReminderNotice> active,
  }) {
    final normalizedSource = _truncate(
      source.trim().isEmpty ? 'manual' : source.trim(),
      ReminderLimits.sourceMaxLength,
    );
    final snapshot = Map<String, InternalReminderNotice>.of(active);
    final task = _refreshQueue.then(
      (_) => _syncNoticesNow(normalizedSource, snapshot),
    );
    _refreshQueue = task.then<void>((_) {}, onError: (Object _) {});
    return task;
  }

  Future<void> _syncNoticesNow(
    String source,
    Map<String, InternalReminderNotice> active,
  ) async {
    final now = _clock();
    final all = await _repository.loadAll();
    final result = <DiaryReminder>[...all];
    final byId = <String, DiaryReminder>{for (final item in all) item.id: item};
    var changed = false;
    for (final entry in active.entries) {
      final rawId = entry.key.trim();
      if (rawId.isEmpty) {
        continue;
      }
      final id = rawId.length > ReminderLimits.idMaxLength ? _newId() : rawId;
      final notice = entry.value;
      final title = _truncate(
        notice.title.trim(),
        ReminderLimits.titleMaxLength,
      );
      if (title.isEmpty) {
        continue;
      }
      final existing = byId[id];
      if (existing == null) {
        final rawUrl = notice.url?.trim() ?? '';
        final reminder = DiaryReminder(
          id: id,
          scheduledAt: now,
          message: title,
          createdAt: now,
          kind: ReminderKind.notice,
          source: source,
          body: _truncate(notice.body.trim(), ReminderLimits.bodyMaxLength),
          url: rawUrl.isEmpty ? null : rawUrl,
          severity: notice.severity,
          delivery: notice.delivery,
        );
        try {
          await _repository.insert(reminder);
          result.add(reminder);
          byId[id] = reminder;
          changed = true;
        } on Object catch (error, stackTrace) {
          AppLogger.instance.error(
            'DiaryReminder',
            '同步内部状态通知失败：$title',
            error: error,
            stackTrace: stackTrace,
          );
        }
        continue;
      }
      if (existing.isDone) {
        // 状态仍然活跃但用户在提醒中心点了完成：恢复为待确认。
        final reopened = existing.copyWith(
          status: DiaryReminder.statusPending,
          clearCompletedAt: true,
          clearNotifiedAt: true,
        );
        try {
          await _repository.update(reopened);
          final index = result.indexWhere((item) => item.id == id);
          if (index >= 0) {
            result[index] = reopened;
          }
          byId[id] = reopened;
          changed = true;
        } on Object catch (error, stackTrace) {
          AppLogger.instance.error(
            'DiaryReminder',
            '恢复内部状态通知失败：$title',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    }
    final activeIds = active.keys.map((key) => key.trim()).toSet();
    for (var index = 0; index < result.length; index++) {
      final reminder = result[index];
      if (reminder.source != source ||
          reminder.kind != ReminderKind.notice ||
          reminder.isDone ||
          activeIds.contains(reminder.id)) {
        continue;
      }
      final done = reminder.copyWith(
        status: DiaryReminder.statusDone,
        completedAt: now,
        notifiedAt: reminder.notifiedAt ?? now,
      );
      try {
        await _repository.update(done);
        result[index] = done;
        changed = true;
      } on Object catch (error, stackTrace) {
        AppLogger.instance.error(
          'DiaryReminder',
          '收尾内部状态通知失败：${reminder.message}',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    if (changed) {
      await _applyReminders(result, announce: false);
    }
  }

  static String _truncate(String value, int maxLength) {
    if (value.length <= maxLength) {
      return value;
    }
    return value.substring(0, maxLength);
  }

  Future<void> removeReminder(String id) async {
    if (_find(id) == null) {
      return;
    }
    await _repository.delete(id);
    _dropNotices(id);
    await _applyReminders([
      for (final reminder in _reminders)
        if (reminder.id != id) reminder,
    ]);
  }

  /// 编辑一条已有提醒的内容、时间以及「每天提前提醒」选项。
  ///
  /// 修改后的时间如果仍在未来且时间确实变了，会清除已完成状态，让调整到
  /// 未来的提醒可以再次触发；只改文字则保留原状态。
  /// 返回更新后的提醒，编号找不到时返回 null。
  Future<DiaryReminder?> updateReminder(
    String id, {
    required DateTime scheduledAt,
    required String message,
    String? body,
    bool remindDaily = false,
    RunOn? runOn,
    ReminderDelivery? delivery,
    bool clearDelivery = false,
  }) async {
    final target = _find(id);
    if (target == null) {
      return null;
    }

    final trimmed = message.trim();
    final timeChanged = !_sameMinute(target.scheduledAt, scheduledAt);
    final resetNotified = timeChanged && scheduledAt.isAfter(_clock());
    final updated = target.copyWith(
      scheduledAt: scheduledAt,
      message: trimmed.isEmpty ? '该写日记了' : trimmed,
      body: body == null
          ? null
          : _truncate(body.trim(), ReminderLimits.bodyMaxLength),
      remindDaily: remindDaily,
      // runOn 不传时保留原值；传 RunOn.all() 或 RunOn.one(...) 覆盖。
      runOn: runOn,
      // delivery 不传时保留原值；clearDelivery 明确回到「跟随默认」。
      delivery: delivery,
      clearDelivery: clearDelivery,
      status: resetNotified
          ? DiaryReminder.statusPending
          : (target.isDone
                ? DiaryReminder.statusDone
                : DiaryReminder.statusPending),
      clearCompletedAt: resetNotified,
      clearNotifiedAt: resetNotified,
    );
    await _repository.update(updated);
    _dropNotices(id);
    await _applyReminders([
      for (final reminder in _reminders)
        if (reminder.id == id) updated else reminder,
    ]);
    return updated;
  }

  /// 手动把一条提醒标记为已完成，不再等待到点通知。
  Future<DiaryReminder?> markDone(String id) async {
    final target = _find(id);
    if (target == null) {
      return null;
    }
    final now = _clock();
    final updated = target.copyWith(
      status: DiaryReminder.statusDone,
      completedAt: now,
      notifiedAt: target.notifiedAt ?? now,
    );
    await _repository.update(updated);
    _dropNotices(id);
    await _applyReminders([
      for (final reminder in _reminders)
        if (reminder.id == id) updated else reminder,
    ]);
    return updated;
  }

  /// 稍后提醒：把时间推到 [delay] 之后并恢复为待提醒。
  Future<DiaryReminder?> snooze(
    String id, {
    Duration delay = const Duration(minutes: 10),
  }) async {
    final target = _find(id);
    if (target == null) {
      return null;
    }
    final updated = target.copyWith(
      scheduledAt: _clock().add(delay),
      status: DiaryReminder.statusPending,
      clearCompletedAt: true,
      clearNotifiedAt: true,
    );
    await _repository.update(updated);
    _dropNotices(id);
    await _applyReminders([
      for (final reminder in _reminders)
        if (reminder.id == id) updated else reminder,
    ]);
    return updated;
  }

  /// 顺延提醒：在原计划时间上推迟 [days] 天（默认 1 天），保留原来的时刻。
  ///
  /// 与 [snooze] 不同，顺延基于原 [DiaryReminder.scheduledAt] 而不是当前时间，
  /// 因此时刻不变；「每天提前提醒」选项保持原样。
  Future<DiaryReminder?> postpone(String id, {int days = 1}) async {
    final target = _find(id);
    if (target == null) {
      return null;
    }
    final updated = target.copyWith(
      scheduledAt: target.scheduledAt.add(Duration(days: days)),
      status: DiaryReminder.statusPending,
      clearCompletedAt: true,
      clearNotifiedAt: true,
    );
    await _repository.update(updated);
    _dropNotices(id);
    await _applyReminders([
      for (final reminder in _reminders)
        if (reminder.id == id) updated else reminder,
    ]);
    return updated;
  }

  /// 检查到点提醒，以及开启「每天提前提醒」后的当日提醒。
  ///
  /// 返回本次实际通知的提醒数量。生产环境由 [TaskScheduler] 按每条提醒
  /// 注册的一次性任务调用；这里保留为主动检查入口，便于启动补偿与测试。
  ///
  /// [aggregate] 为 true 时（启动 / 恢复后），一次命中多条只弹一条汇总横幅，
  /// 避免应用关了一夜后逐条补弹形成打扰风暴。
  Future<int> checkDue({DateTime? at, bool aggregate = false}) async {
    lastCheckAt = at ?? _clock();
    if (_checking) {
      return 0;
    }
    _checking = true;
    var count = 0;
    try {
      final now = at ?? _clock();
      final targets = <String>[];
      for (final reminder in _reminders) {
        // 通知类不参与到点触发：它们待用户确认，不该被自动标成完成。
        // 条件提醒由千里眼按指标触发，不走进这里的时间补跑。
        if (reminder.isNotice ||
            reminder.isCondition ||
            !_matchesRunOn(reminder)) {
          continue;
        }
        if (!reminder.isNotified && !reminder.scheduledAt.isAfter(now)) {
          targets.add(reminder.id);
          continue;
        }
        if (!_shouldRemindDaily(reminder, now)) {
          continue;
        }
        if (_fired.contains(reminder.dailyFingerprint(now))) {
          continue;
        }
        targets.add(reminder.id);
      }
      if (aggregate && targets.length > 1) {
        count = await _catchUp(targets, now);
      } else {
        for (final id in targets) {
          final outcome = await _fireReminder(id, at: now, sync: false);
          if (outcome != null) {
            count++;
          }
        }
      }
    } finally {
      _checking = false;
    }
    if (count > 0) {
      _syncSchedules();
    }
    return count;
  }

  /// 启动补偿：把一批已到点 / 今日待提前提醒合并成一条汇总横幅。
  ///
  /// 到点提醒只写 `notifiedAt`（已提醒），仍然保持待确认；用户点开提醒中心
  /// 后逐条完成，或在横幅上直接点「完成」。这样「弹过」不再等于「已处理」。
  Future<int> _catchUp(List<String> targets, DateTime now) async {
    var count = 0;
    DiaryReminder? first;
    final updatedById = <String, DiaryReminder>{};
    for (final id in targets) {
      final reminder = _find(id);
      if (reminder == null || reminder.isNotified) {
        continue;
      }
      if (!reminder.scheduledAt.isAfter(now)) {
        updatedById[id] = reminder.copyWith(notifiedAt: now);
        first ??= reminder;
        count++;
        continue;
      }
      if (!_shouldRemindDaily(reminder, now)) {
        continue;
      }
      final key = reminder.dailyFingerprint(now);
      if (_fired.contains(key)) {
        continue;
      }
      _fired.add(key);
      first ??= reminder;
      count++;
    }
    if (count == 0 || first == null) {
      return 0;
    }

    for (final updated in updatedById.values) {
      try {
        await _repository.update(updated);
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'DiaryReminder',
          '标记提醒已提醒失败：${updated.message}',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    await _persistFiredState();
    if (updatedById.isNotEmpty) {
      await _applyReminders([
        for (final item in _reminders) updatedById[item.id] ?? item,
      ], syncSchedules: false);
    }

    _pushSummary(first, count);
    await _notifySafely(first.copyWith(message: '有 $count 条提醒需要处理'));
    return count;
  }

  Future<TaskOutcome?> _fireReminder(
    String id, {
    DateTime? at,
    bool sync = true,
  }) async {
    final reminder = _find(id);
    final now = at ?? _clock();
    lastCheckAt = now;
    if (reminder == null ||
        reminder.isNotified ||
        reminder.isCondition ||
        !_matchesRunOn(reminder)) {
      if (sync) {
        _syncSchedules();
      }
      return null;
    }

    final TaskOutcome outcome;
    if (!reminder.scheduledAt.isAfter(now)) {
      outcome = await _fireDue(reminder, now);
    } else if (_shouldRemindDaily(reminder, now)) {
      final key = reminder.dailyFingerprint(now);
      if (_fired.contains(key)) {
        if (sync) {
          _syncSchedules();
        }
        return const TaskOutcome.skipped(detail: '今天已提前提醒');
      }
      outcome = await _fireDaily(reminder, now, key);
    } else {
      if (sync) {
        _syncSchedules();
      }
      return const TaskOutcome.skipped(detail: '未到提醒时间');
    }

    if (sync) {
      _syncSchedules();
    }
    return outcome;
  }

  Future<TaskOutcome> _fireDue(DiaryReminder reminder, DateTime now) async {
    _pushNotice(reminder);
    final delivered = await _notifySafely(reminder);
    _publishDueEvent(reminder, now);

    // 到点只记录「已提醒」，不再直接写成完成：用户确认、稍后或顺延后
    // 才结束，避免横幅在后台自动收起后整条提醒无声消失。
    final updated = reminder.copyWith(notifiedAt: now);
    try {
      await _repository.update(updated);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryReminder',
        '标记提醒已提醒失败：${reminder.message}',
        error: error,
        stackTrace: stackTrace,
      );
    }
    await _applyReminders([
      for (final item in _reminders)
        if (item.id == reminder.id) updated else item,
    ], syncSchedules: false);
    return delivered
        ? const TaskOutcome.succeeded(detail: '提醒已触发，待用户确认')
        : TaskOutcome.failed(detail: '发送提醒通知失败，提醒仍待确认');
  }

  Future<TaskOutcome> _fireDaily(
    DiaryReminder reminder,
    DateTime now,
    String key,
  ) async {
    _fired.add(key);
    await _persistFiredState();
    _pushNotice(reminder, daysAhead: _daysUntil(reminder, now));
    final delivered = await _notifySafely(_advanceReminder(reminder, now));
    _publishDueEvent(reminder, now, name: 'daily');
    return delivered
        ? const TaskOutcome.succeeded(detail: '每日提前提醒已触发')
        : const TaskOutcome.failed(detail: '发送提前提醒失败');
  }

  /// 提醒到点后往宿主事件总线推一条事件：订阅 `reminder.due` 的插件页会
  /// 收到，不需要插件发起任何动作调用。
  void _publishDueEvent(
    DiaryReminder reminder,
    DateTime now, {
    String name = 'due',
  }) {
    try {
      PluginEventBus.instance.publish(
        PluginEventBus.reminderDueSourceId,
        name: name,
        channel: reminder.source,
        timestamp: now,
        payload: <String, Object?>{
          'id': reminder.id,
          'message': reminder.message,
          'body': reminder.body,
          'source': reminder.source,
          'severity': reminder.severity.name,
          'scheduledAt': reminder.scheduledAt.millisecondsSinceEpoch,
        },
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'DiaryReminder',
        '推送提醒事件失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 通知出口失败只写日志，不阻断提醒状态落库（否则会无限重试）。
  Future<bool> _notifySafely(DiaryReminder reminder) async {
    try {
      await _onNotify(reminder);
      return true;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryReminder',
        '发送提醒通知失败：${reminder.message}',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  /// 按当前提醒列表重新注册一次性调度；业务数据是唯一真相。
  void _syncSchedules() {
    if (!_initialized || _suspended) {
      return;
    }
    final now = _clock();
    final active = <String>{};
    for (final reminder in _reminders) {
      // 外部通知没有"到点"概念：一直待确认，不进调度器。
      // 触发范围不归本机的提醒（别的设备的）也跳过，不补跑。
      if (reminder.isNotified ||
          reminder.isNotice ||
          reminder.isCondition ||
          !_matchesRunOn(reminder)) {
        continue;
      }
      final next = _nextTriggerFor(reminder, now);
      if (next == null) {
        continue;
      }
      final id = 'reminder:${reminder.id}';
      active.add(id);
      _scheduler.register(
        ScheduledJob(
          id: id,
          owner: _owner,
          label: reminder.message,
          schedule: TaskSchedule.oneShot(next),
          source: TaskRecordSource.reminder,
          // 提醒的触发与确认由提醒中心呈现，不在任务中心再留一份重复记录。
          record: false,
          onRun: () async =>
              await _fireReminder(reminder.id) ??
              const TaskOutcome.skipped(detail: '提醒已失效'),
        ),
      );
    }
    for (final id in _scheduledIds.difference(active)) {
      _scheduler.unregister(id);
    }
    _scheduledIds
      ..clear()
      ..addAll(active);
  }

  DateTime? _nextTriggerFor(DiaryReminder reminder, DateTime now) {
    if (reminder.isNotified ||
        reminder.isNotice ||
        reminder.isCondition ||
        !_matchesRunOn(reminder)) {
      return null;
    }
    final due = reminder.scheduledAt;
    var next = due.isAfter(now) ? due : now;
    final daily = _nextDailyCheckpoint(reminder, now);
    if (daily != null && daily.isBefore(next)) {
      next = daily;
    }
    return next;
  }

  DateTime? _nextDailyCheckpoint(DiaryReminder reminder, DateTime now) {
    if (!reminder.remindDaily) {
      return null;
    }
    if (reminder.isNotified) {
      return null;
    }
    if (!now.isBefore(reminder.scheduledAt)) {
      return null;
    }
    if (formatDateKey(now) == reminder.dateKey) {
      return null;
    }
    final todayAt = DateTime(
      now.year,
      now.month,
      now.day,
      reminder.scheduledAt.hour,
      reminder.scheduledAt.minute,
    );
    if (!todayAt.isBefore(now)) {
      return todayAt;
    }
    if (!_fired.contains(reminder.dailyFingerprint(now))) {
      return now;
    }
    return todayAt.add(const Duration(days: 1));
  }

  /// 是否应该在今天发一次提前提醒。
  ///
  /// 只在提醒日期之前、当天已过设定时刻、且尚未到点时生效；提醒当天
  /// 交给正式的到点通知，避免同一天弹两次。
  bool _shouldRemindDaily(DiaryReminder reminder, DateTime now) {
    if (!reminder.remindDaily || reminder.isNotified) {
      return false;
    }
    if (!now.isBefore(reminder.scheduledAt)) {
      return false;
    }
    if (formatDateKey(now) == reminder.dateKey) {
      return false;
    }
    final todayAt = DateTime(
      now.year,
      now.month,
      now.day,
      reminder.scheduledAt.hour,
      reminder.scheduledAt.minute,
    );
    return !now.isBefore(todayAt);
  }

  /// 提前提醒的通知内容：带上距离目标日期还有几天。
  DiaryReminder _advanceReminder(DiaryReminder reminder, DateTime now) {
    final days = _daysUntil(reminder, now);
    return reminder.copyWith(message: '提前提醒 · 还有 $days 天：${reminder.message}');
  }

  /// 距离提醒日期的天数，用于横幅上的「还有 N 天」。
  int _daysUntil(DiaryReminder reminder, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(
      reminder.scheduledAt.year,
      reminder.scheduledAt.month,
      reminder.scheduledAt.day,
    );
    return target.difference(today).inDays;
  }

  /// 把一条已触发的提醒放进横幅队列，等待界面展示。
  void _pushNotice(DiaryReminder reminder, {int? daysAhead}) {
    _noticeSequence++;
    _notices = [
      ..._notices,
      DiaryReminderNotice(
        id: '${reminder.id}@$_noticeSequence',
        reminder: reminder,
        daysAhead: daysAhead,
      ),
    ];
    notifyListeners();
  }

  /// 启动补偿的汇总横幅：多条提醒合并成一条，点开后到提醒中心逐条处理。
  void _pushSummary(DiaryReminder reminder, int count) {
    _noticeSequence++;
    _notices = [
      ..._notices,
      DiaryReminderNotice(
        id: 'summary:${reminder.id}@$_noticeSequence',
        reminder: reminder,
        summaryCount: count,
      ),
    ];
    notifyListeners();
  }

  /// 新到的外部通知弹一次横幅。
  ///
  /// 只弹本进程第一次见到的、最近半小时内创建的通知：启动时不要把几天前的
  /// 待确认通知重弹一遍；同一 id 在内存里记过就不再弹（refresh 会频繁调用）。
  void _announceNewNotices() {
    final now = _clock();
    for (final reminder in _reminders) {
      if (!reminder.isNotice || reminder.isDone) {
        continue;
      }
      if (!_announcedNoticeIds.add(reminder.id)) {
        continue;
      }
      final createdAt = reminder.createdAt ?? reminder.scheduledAt;
      if (now.difference(createdAt) > const Duration(minutes: 30)) {
        continue;
      }
      _pushNotice(reminder);
      // 外部通知也要走声音 / 后台托盘：只在应用内弹横幅，最小化时会完全错过。
      unawaited(_notifySafely(reminder));
    }
  }

  /// 提醒被删除、完成或推迟后，对应的横幅已经没有意义，一并移除。
  void _dropNotices(String reminderId) {
    final remaining = [
      for (final notice in _notices)
        if (notice.reminder.id != reminderId) notice,
    ];
    if (remaining.length != _notices.length) {
      _notices = remaining;
      // 队列变了要通知界面，否则横幅会继续显示已经处理掉的提醒。
      notifyListeners();
    }
  }

  /// 提醒只精确到分钟；旧数据可能带秒，比较时忽略秒。
  static bool _sameMinute(DateTime a, DateTime b) {
    return a.year == b.year &&
        a.month == b.month &&
        a.day == b.day &&
        a.hour == b.hour &&
        a.minute == b.minute;
  }

  Future<void> _loadAll() async {
    try {
      final reminders = await _repository.loadAll();
      await _applyReminders(reminders);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryReminder',
        '读取提醒失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _applyReminders(
    List<DiaryReminder> reminders, {
    bool syncSchedules = true,
    bool announce = true,
  }) async {
    await _pruneFiredState(reminders);
    final sorted = <DiaryReminder>[...reminders]
      ..sort((a, b) => a.scheduledAt.compareTo(b.scheduledAt));
    _reminders = List.unmodifiable(sorted);
    if (announce) {
      _announceNewNotices();
    }
    if (syncSchedules) {
      _syncSchedules();
    }
    notifyListeners();
  }

  /// 只保留仍有效的「每天提前提醒」指纹，其余缓存清理掉。
  Future<void> _pruneFiredState(List<DiaryReminder> reminders) async {
    if (_fired.isEmpty) {
      return;
    }
    final dailyIds = {
      for (final reminder in reminders)
        if (!reminder.isNotified && reminder.remindDaily) reminder.id,
    };
    final pruned = {
      for (final fingerprint in _fired)
        if (_isLiveDailyFingerprint(fingerprint, dailyIds)) fingerprint,
    };
    if (pruned.length == _fired.length) {
      return;
    }
    _fired = pruned;
    await _persistFiredState();
  }

  bool _isLiveDailyFingerprint(String fingerprint, Set<String> dailyIds) {
    if (!fingerprint.startsWith(_dailyPrefix)) {
      return false;
    }
    for (final id in dailyIds) {
      if (fingerprint.startsWith('$_dailyPrefix$id@')) {
        return true;
      }
    }
    return false;
  }

  Future<void> _migrate() async {
    try {
      await _migration.run();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryReminder',
        '迁移旧提醒失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 旧版缓存里还可能留着到点提醒的指纹；现在只有提前提醒需要缓存。
  Future<Set<String>> _loadFiredState() async {
    final stored = await _stateStore.load();
    return {
      for (final fingerprint in stored)
        if (fingerprint.startsWith(_dailyPrefix)) fingerprint,
    };
  }

  DiaryReminder? _find(String id) {
    for (final reminder in _reminders) {
      if (reminder.id == id) {
        return reminder;
      }
    }
    return null;
  }

  Future<void> _persistFiredState() {
    final snapshot = Set<String>.of(_fired);
    final pending = _stateQueue.then((_) => _stateStore.save(snapshot));
    _stateQueue = pending.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        AppLogger.instance.error(
          'DiaryReminder',
          '保存提醒状态失败',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
    return pending;
  }

  String _newId() {
    _idSequence++;
    final stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    return '$stamp-${_idSequence.toRadixString(36)}';
  }

  /// 停止调度并释放数据库连接，便于测试或彻底退出。
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    InternalReminders.unbind(this);
    _clearSchedules();
    if (_ownsScheduler) {
      _scheduler.dispose();
    }
    await _metaDatabase.close();
  }

  @override
  void dispose() {
    InternalReminders.unbind(this);
    if (!_closed) {
      _closed = true;
      _clearSchedules();
      if (_ownsScheduler) {
        _scheduler.dispose();
      }
      unawaited(_metaDatabase.close());
    }
    super.dispose();
  }
}

typedef DiaryReminderService = ReminderService;
