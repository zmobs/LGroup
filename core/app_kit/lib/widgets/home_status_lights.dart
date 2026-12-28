import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/metrics/metric_ids.dart';
import '../core/metrics/metric_registry.dart';
import '../core/nav_sections.dart';
import '../core/status_light.dart';
import '../modules/dashboard/application/attention_delivery.dart';
import '../modules/dashboard/application/reminder_service.dart';
import '../modules/task/records/task_center_service.dart';

/// 顶部栏右侧「内置功能」组：提醒、任务中心两个常驻模块入口。
///
/// 与 [buildHomeStatusLights] 的只读状态灯分成两组，渲染时由顶部栏用竖线隔开。
/// 提醒带待确认数量并用告警色强调（守住「有提醒但看不见」的底线），任务中心
/// 在运行中任务大于 0 时显示加载圈与数量；两者点击都切换到对应分区页面。
List<Widget> buildHomeModuleEntries({
  required DiaryReminderService? reminders,
  required AttentionDelivery? attention,
  required VoidCallback onOpenReminders,
  required VoidCallback onOpenTasks,
}) {
  final reminderSection = navSectionFor(NavSectionId.reminders);
  final taskSection = navSectionFor(NavSectionId.tasks);
  final tasks = TaskCenterService.instance;
  return [
    ListenableBuilder(
      listenable: Listenable.merge(<Listenable?>[reminders, attention]),
      builder: (context, _) {
        // 与托盘角标、原侧栏角标同一口径：待确认通知 + 到点未确认 + 条件提醒待确认。
        final pending =
            (reminders?.unconfirmedCount ?? 0) + (attention?.pendingCount ?? 0);
        return TopBarModuleEntry(
          key: const ValueKey('top-bar-reminders'),
          icon: pending > 0
              ? reminderSection.filledIcon
              : reminderSection.outlinedIcon,
          label: reminderSection.title,
          count: pending,
          highlight: pending > 0,
          tooltip: pending > 0 ? '$pending 条提醒待确认，点击查看' : '提醒，点击查看',
          onClick: onOpenReminders,
        );
      },
    ),
    ListenableBuilder(
      listenable: tasks,
      builder: (context, _) {
        final running = tasks.runningCount;
        return TopBarModuleEntry(
          key: const ValueKey('top-bar-tasks'),
          icon: taskSection.outlinedIcon,
          label: taskSection.title,
          count: running,
          busy: running > 0,
          tooltip: running > 0 ? '$running 个任务运行中，点击查看' : '任务中心，点击查看',
          onClick: onOpenTasks,
        );
      },
    ),
  ];
}

/// 顶部栏右侧的状态灯组：大模型、保险箱、云端。
///
/// 指示灯只做只读展示：统一订阅 [MetricRegistry]，不再直连各业务服务。
/// 指标源由组合根/会话宿主注册；未注册时按中性默认值展示。
///
/// 备份状态不再做成顶部指示灯：内容变化时几乎总是「待备份」，常亮黄色反而是
/// 噪音；备份的入口和状态在侧边栏与备份页里查看。
List<Widget> buildHomeStatusLights({
  required Future<void> Function() onRequestUnlock,
  required VoidCallback onOpenSettings,
  required VoidCallback onOpenVault,
  required VoidCallback onOpenChat,
}) {
  final registry = MetricRegistry.instance;
  return [
    _buildLlmLight(registry, onOpenSettings),
    _buildVaultLight(
      registry,
      onOpenVault: onOpenVault,
      onRequestUnlock: onRequestUnlock,
    ),
    _buildCloudLight(registry, onOpenChat),
  ];
}

Widget _buildLlmLight(MetricRegistry registry, VoidCallback onOpenSettings) {
  return ListenableBuilder(
    listenable: registry,
    builder: (context, _) {
      final ready = registry.boolValue(MetricIds.llmChatConfigured);
      final locked = registry.boolValue(MetricIds.llmChatKeyLocked);
      final reviewReady = registry.boolValue(MetricIds.llmReviewConfigured);
      final reviewText = reviewReady
          ? '审核已配置'
          : '审核未配置，写操作全部转人工确认';
      return StatusLight(
        label: 'LLM',
        dotColor: ready ? AppColors.success : AppColors.warning,
        tooltip: locked
            ? '聊天理解 Key 已锁定，点击前往智能代理解锁保险箱'
            : ready
            ? '聊天理解已配置；$reviewText，点击前往智能代理'
            : '聊天理解尚未配置（需 API 地址与模型名）；$reviewText，点击前往智能代理',
        onClick: onOpenSettings,
      );
    },
  );
}

Widget _buildVaultLight(
  MetricRegistry registry, {
  required VoidCallback onOpenVault,
  required Future<void> Function() onRequestUnlock,
}) {
  return ListenableBuilder(
    listenable: registry,
    builder: (context, _) {
      final unlocked = registry.boolValue(MetricIds.vaultUnlocked);
      return StatusLight(
        label: '保险箱',
        dotColor: unlocked ? AppColors.success : AppColors.warning,
        tooltip: unlocked ? '保险箱已解锁，点击查看凭据' : '保险箱未解锁，点击输入主密码',
        onClick: () {
          if (unlocked) {
            onOpenVault();
          } else {
            unawaited(onRequestUnlock());
          }
        },
      );
    },
  );
}

/// 云端灯只读指标：账号登录态（`account.signedIn`）与连接状态
/// （`cloud.connection`：disconnected / connecting / connected / error）。
///
/// 未登录时即使没有连接也不能说成「云端未连接」，否则灯会误导用户去排查网络。
Widget _buildCloudLight(MetricRegistry registry, VoidCallback onOpenChat) {
  return ListenableBuilder(
    listenable: registry,
    builder: (context, _) {
      final connectionRegistered =
          registry.read(MetricIds.cloudConnection) != null;
      if (!connectionRegistered) {
        return const SizedBox.shrink();
      }
      final signedIn = registry.boolValue(
        MetricIds.accountSignedIn,
        fallback: true,
      );
      if (!signedIn) {
        return StatusLight(
          label: '云端',
          dotColor: (scheme) => scheme.outline,
          tooltip: '未登录云端，点击登录后连接',
          onClick: onOpenChat,
        );
      }
      final connection = registry.stringValue(
        MetricIds.cloudConnection,
        fallback: 'disconnected',
      );
      final (
        AppColorFn dotColor,
        bool busy,
        String tooltip,
      ) = switch (connection) {
        'connected' => (
          AppColors.success,
          false,
          '云端已连接，点击查看聊天室',
        ),
        'connecting' => (AppColors.warning, true, '正在连接云端…'),
        'error' => (AppColors.danger, false, '云端连接异常，点击重试连接'),
        _ => (
          (scheme) => scheme.outline,
          false,
          '已登录云端，尚未连接，点击打开聊天室连接',
        ),
      };
      return StatusLight(
        label: '云端',
        dotColor: dotColor,
        busy: busy,
        tooltip: tooltip,
        onClick: onOpenChat,
      );
    },
  );
}
