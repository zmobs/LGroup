import 'package:flutter/foundation.dart';

import '../../core/metrics/metric_descriptor.dart';
import '../../core/metrics/metric_ids.dart';
import '../../core/metrics/metric_registry.dart';
import '../../core/metrics/metric_value.dart';
import '../../core/vault_state.dart';
import '../../data/app_config.dart';
import '../../models/llm_agent.dart';
import '../../models/llm_config.dart';
import '../../modules/dashboard/application/attention_delivery.dart';
import '../../modules/dashboard/application/reminder_service.dart';
import '../../modules/task/records/task_center_service.dart';
import '../backup/auto_backup_scheduler.dart';
import '../chat/account_controller.dart';
import '../chat/chat_controller.dart';

/// 注册主终端常驻指标：保险箱、LLM、任务中心、自动备份。
///
/// 在组合根启动、长生命周期服务就绪后调用；指标只读这些服务的既有单一来源，
/// 不反向驱动业务。重复调用按同 id 覆盖（支持数据目录切换后的重绑）。
void registerBuiltinMetrics({
  MetricRegistry? registry,
  TaskCenterService? taskCenter,
  AutoBackupScheduler? autoBackup,
  AppConfig? config,
}) {
  final target = registry ?? MetricRegistry.instance;
  final tasks = taskCenter ?? TaskCenterService.instance;
  final backup = autoBackup ?? AutoBackupScheduler.instance;
  final appConfig = config ?? AppConfig.instance;

  target.register(
    MetricRegistration(
      descriptor: const MetricDescriptor(
        id: MetricIds.vaultUnlocked,
        owner: 'vault',
        label: '保险箱已解锁',
        description: '个人数据是否处于解锁会话中；锁箱后立即为 false',
        kind: MetricKind.boolean,
      ),
      read: () => MetricBool(VaultState.instance.unlocked),
      listenable: VaultState.instance,
    ),
  );

  final llmConfigs = appConfig.llmAgentConfigs;
  target.register(
    MetricRegistration(
      descriptor: const MetricDescriptor(
        id: MetricIds.llmChatConfigured,
        owner: 'llm',
        label: '聊天理解已配置',
        description: '聊天理解已填写 API 地址与模型且 Key 可用',
        kind: MetricKind.boolean,
      ),
      read: () =>
          MetricBool(_chatConfig(llmConfigs.value)?.isConfigured ?? false),
      listenable: llmConfigs,
    ),
  );
  target.register(
    MetricRegistration(
      descriptor: const MetricDescriptor(
        id: MetricIds.llmChatKeyLocked,
        owner: 'llm',
        label: '聊天理解 Key 已锁定',
        description: '聊天理解 Key 由主密码加密且当前保险箱未解锁',
        kind: MetricKind.boolean,
      ),
      read: () => MetricBool(_chatConfig(llmConfigs.value)?.keyLocked ?? false),
      listenable: llmConfigs,
    ),
  );
  target.register(
    MetricRegistration(
      descriptor: const MetricDescriptor(
        id: MetricIds.llmReviewConfigured,
        owner: 'llm',
        label: '审核模型已配置',
        description: '写操作审核模型是否已配置',
        kind: MetricKind.boolean,
      ),
      read: () => MetricBool(
        llmConfigs.value[LlmAgentId.review]?.isConfigured ?? false,
      ),
      listenable: llmConfigs,
    ),
  );

  target.register(
    MetricRegistration(
      descriptor: const MetricDescriptor(
        id: MetricIds.taskRunning,
        owner: 'task',
        label: '运行中任务数',
        description: '任务中心当前进行中的任务数量',
        kind: MetricKind.integer,
      ),
      read: () => MetricInt(tasks.runningCount),
      listenable: tasks,
    ),
  );

  target.register(
    MetricRegistration(
      descriptor: const MetricDescriptor(
        id: MetricIds.backupAutoEnabled,
        owner: 'backup',
        label: '定时备份已开启',
        description: '用户是否开启每天定时备份',
        kind: MetricKind.boolean,
      ),
      read: () => MetricBool(backup.enabled),
      listenable: backup,
    ),
  );
  target.register(
    MetricRegistration(
      descriptor: const MetricDescriptor(
        id: MetricIds.backupAutoPending,
        owner: 'backup',
        label: '有待补跑的定时备份',
        description: '当天到点但未满足解锁前置条件的备份时点仍待执行',
        kind: MetricKind.boolean,
      ),
      read: () => MetricBool(backup.hasPendingSlot),
      listenable: backup,
    ),
  );
}

/// 注册提醒待确认数量指标：待确认通知 + 到点未确认 + 条件提醒待确认。
///
/// 与托盘角标、侧栏角标保持同一口径；顶部栏计数组只读这一条指标。
void registerReminderMetrics({
  MetricRegistry? registry,
  required DiaryReminderService? reminders,
  required AttentionDelivery? attention,
}) {
  final target = registry ?? MetricRegistry.instance;
  target.register(
    MetricRegistration(
      descriptor: const MetricDescriptor(
        id: MetricIds.reminderPending,
        owner: 'reminder',
        label: '提醒待确认数',
        description: '待确认通知 + 到点未确认 + 条件提醒待确认的总数',
        kind: MetricKind.integer,
      ),
      read: () => MetricInt(
        (reminders?.unconfirmedCount ?? 0) + (attention?.pendingCount ?? 0),
      ),
      listenable: Listenable.merge(<Listenable?>[reminders, attention]),
    ),
  );
}

/// 注册会话级指标：云端连接、账号登录态。
///
/// 返回注销句柄；聊天服务被替换或宿主释放时调用，避免旧控制器监听残留。
void Function() registerSessionMetrics({
  MetricRegistry? registry,
  required ChatController chat,
  AccountController? account,
}) {
  final target = registry ?? MetricRegistry.instance;
  target.register(
    MetricRegistration(
      descriptor: const MetricDescriptor(
        id: MetricIds.cloudConnection,
        owner: 'cloud',
        label: '云端连接状态',
        description: 'disconnected / connecting / connected / error',
        kind: MetricKind.string,
      ),
      read: () => MetricString(chat.state.name),
      listenable: chat,
    ),
  );
  if (account != null) {
    target.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: MetricIds.accountSignedIn,
          owner: 'account',
          label: '账号已登录',
          description: '本机是否已登录云端账号',
          kind: MetricKind.boolean,
        ),
        read: () => MetricBool(account.signedIn),
        listenable: account,
      ),
    );
  }
  return () {
    target.unregister(MetricIds.cloudConnection);
    target.unregister(MetricIds.accountSignedIn);
  };
}

LlmConfig? _chatConfig(Map<LlmAgentId, LlmConfig?> configs) {
  return configs[LlmAgentId.chat];
}
