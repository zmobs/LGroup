import 'dart:async';
import 'dart:io';

import 'package:lgroup_module_core/lgroup_module_core.dart' as sync;
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show moduleDataRoot;

import '../../core/app_logger.dart';
import '../../modules/dashboard/application/attention_rule_service.dart';
import '../../modules/dashboard/application/dashboard_service.dart';
import '../../modules/dashboard/application/reminder_service.dart';
import '../../modules/task/models/task_outcome.dart';
import '../../modules/task/scheduler/scheduled_job.dart';
import '../../modules/task/scheduler/task_schedule.dart';
import '../../modules/task/scheduler/task_scheduler.dart';

/// 同步所需的最小会话信息；未登录或本机设备标识还没就绪时返回 null。
class ModuleSyncAuth {
  const ModuleSyncAuth({
    required this.serverUrl,
    required this.accessToken,
    required this.accountId,
    required this.deviceId,
  });

  final String serverUrl;
  final String accessToken;
  final String accountId;
  final String deviceId;
}

typedef ModuleSyncAuthProvider = Future<ModuleSyncAuth?> Function();

/// 账号级模块配置同步（提醒定义 / 状态、条件提醒规则、数据大盘面板配置）。
///
/// 同步循环、传输协议以及三个模块的本地读写适配器都在
/// `lgroup_module_core`（与 worker 同一份）；Flutter 侧只负责：
/// 按账号给出本地根目录、落地后通知界面服务刷新。计划任务定义、脚本、执行记录
/// 不参与（设备级，纯本机）；未登录 / 离线 / 服务端未升级（404）静默跳过。
class ModuleSyncService {
  ModuleSyncService({
    required this.dataDirectory,
    required this.authProvider,
    DateTime Function()? clock,
    sync.ModuleSyncClient? client,
    this.ledgerStore = const sync.ModuleSyncLedgerStore(),
    this.reminders,
    this.rules,
    this.dashboard,
    this.scheduler,
  }) {
    _engine = sync.ModuleSyncEngine(
      sessionProvider: _session,
      clock: clock,
      client: client,
      ledgerStore: ledgerStore,
      logger: sync.ModuleSyncLogger(
        debug: (message) => AppLogger.instance.debug(_tag, message),
        warn: (message, {error, stackTrace}) => AppLogger.instance.warn(
          _tag,
          message,
          error: error,
          stackTrace: stackTrace,
        ),
      ),
      adapters: <sync.ModuleSyncAdapter>[
        sync.remindersSyncAdapter(
          module: remindersModule,
          onApplied: _afterRemindersApplied,
        ),
        sync.dashboardPanelsSyncAdapter(
          module: panelsModule,
          onError: _onStoreError,
          onApplied: _afterPanelsApplied,
        ),
      ],
    );
  }

  static const String remindersModule = 'reminders';
  static const String panelsModule = 'dashboard_panels';
  static const String _periodicJobId = 'module_sync:pull';
  static const String _tag = 'ModuleSync';

  final Directory dataDirectory;
  final ModuleSyncAuthProvider authProvider;
  final sync.ModuleSyncLedgerStore ledgerStore;
  final ReminderService? reminders;
  final AttentionRuleService? rules;
  final DashboardService? dashboard;
  final TaskScheduler? scheduler;
  late final sync.ModuleSyncEngine _engine;
  TaskScheduler? _registeredScheduler;

  /// 把定时拉取注册到任务模块的统一周期调度器（默认 20 分钟）；
  /// 配合界面变更时的 [syncNow] 即时推送。
  void start({Duration interval = const Duration(minutes: 20)}) {
    final target = scheduler ?? TaskScheduler.instance;
    _registeredScheduler = target;
    target.register(
      ScheduledJob(
        id: _periodicJobId,
        owner: 'module_sync',
        label: '账号模块同步',
        schedule: TaskSchedule.interval(interval),
        record: false,
        concurrent: true,
        timeout: const Duration(minutes: 5),
        onRun: () async {
          await syncNow();
          return const TaskOutcome.succeeded();
        },
      ),
    );
    target.start();
  }

  void dispose() {
    _registeredScheduler?.unregister(_periodicJobId);
    _registeredScheduler = null;
    _engine.dispose();
  }

  /// 立即同步一轮（串行排队）。
  ///
  /// [pull] 为 false 时只在账本对比出本地变更才发请求（界面刚改完时的触发）；
  /// 为 true 时总是拉取一次远端变化（定时 / 登录后 / 切账号后）。
  Future<void> syncNow({bool pull = true}) => _engine.syncNow(pull: pull);

  /// 只拉取「提醒」模块（信息页手动刷新用），不动其它模块。
  Future<void> pullRemindersNow() =>
      _engine.syncNow(pull: true, modules: const <String>{remindersModule});

  Future<sync.ModuleSyncSession?> _session() async {
    final auth = await authProvider();
    if (auth == null || auth.accessToken.trim().isEmpty) {
      return null;
    }
    return sync.ModuleSyncSession(
      serverUrl: auth.serverUrl,
      accessToken: auth.accessToken,
      deviceId: auth.deviceId,
      rootDirectory: moduleDataRoot(dataDirectory, accountId: auth.accountId),
    );
  }

  void _onStoreError(String message, Object error, StackTrace stackTrace) {
    AppLogger.instance.error(
      'Dashboard',
      message,
      error: error,
      stackTrace: stackTrace,
    );
  }

  Future<void> _afterRemindersApplied(Directory root) async {
    await reminders?.refresh();
    // 条件规则定义现在随 reminders.json 同步，落盘后重新读取定义即可。
    await rules?.reloadFromReminders();
  }

  Future<void> _afterPanelsApplied(Directory root) async {
    final service = dashboard;
    if (service == null) {
      return;
    }
    final prefs = await sync.DashboardPanelStore(
      root,
      onError: _onStoreError,
    ).load();
    await service.applySyncedHomePanelIds(
      prefs?.homePanelIds ?? const <String>[],
      stored: prefs != null,
    );
  }
}
