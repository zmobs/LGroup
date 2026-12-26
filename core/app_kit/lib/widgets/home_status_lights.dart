import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/nav_sections.dart';
import '../core/status_light.dart';
import '../core/vault_state.dart';
import '../data/app_config.dart';
import '../models/llm_agent.dart';
import '../models/llm_config.dart';
import '../modules/dashboard/application/attention_delivery.dart';
import '../modules/dashboard/application/reminder_service.dart';
import '../modules/task/records/task_center_service.dart';
import '../services/chat/account_controller.dart';
import '../services/chat/chat_controller.dart';
import '../services/chat/chat_service.dart';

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
/// 每颗灯自带所需的状态监听（LLM 走 [AppConfig.llmAgentConfigs]、保险箱走
/// [VaultState]、云端走共享的 [ChatService] + [AccountController]），快捷入口条
/// 只负责把它们摆到右边，不再由页面透传一次性的布尔快照。
///
/// 备份状态不再做成顶部指示灯：内容变化时几乎总是「待备份」，常亮黄色反而是
/// 噪音；备份的入口和状态在侧边栏与备份页里查看。
List<Widget> buildHomeStatusLights({
  required ChatController? chat,
  required AccountController? account,
  required Future<void> Function() onRequestUnlock,
  required VoidCallback onOpenSettings,
  required VoidCallback onOpenVault,
  required VoidCallback onOpenChat,
}) {
  return [
    _buildLlmLight(onOpenSettings),
    _buildVaultLight(
      onOpenVault: onOpenVault,
      onRequestUnlock: onRequestUnlock,
    ),
    _buildCloudLight(chat, account, onOpenChat),
  ];
}

Widget _buildLlmLight(VoidCallback onOpenSettings) {
  return ValueListenableBuilder<Map<LlmAgentId, LlmConfig?>>(
    valueListenable: AppConfig.instance.llmAgentConfigs,
    builder: (context, configs, _) {
      final chat = configs[LlmAgentId.chat];
      final review = configs[LlmAgentId.review];
      final ready = chat?.isConfigured ?? false;
      final locked = chat?.keyLocked ?? false;
      final reviewText = review == null || !review.isConfigured
          ? '审核未配置，写操作全部转人工确认'
          : '审核已配置';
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

Widget _buildVaultLight({
  required VoidCallback onOpenVault,
  required Future<void> Function() onRequestUnlock,
}) {
  return ListenableBuilder(
    listenable: VaultState.instance,
    builder: (context, _) {
      final unlocked = VaultState.instance.unlocked;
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

/// 云端灯直接复用聊天页的同一条 WS 连接（[ChatService]），不再单独做
/// `/health` 探测：连通性的唯一真相就是这条实时连接的状态。进入终端聊天室连上后
/// 灯会立即变绿，无需手动点灯；首页仍不主动发起连接，避免未经请求的网络请求。
///
/// 账号状态（[AccountController]）是另一份全局状态：未登录时即使没有连接也不能
/// 说成「云端未连接」，否则灯会误导用户去排查网络。因此登录态也参与展示与
/// 提示，登录后未连接时点灯则打开终端聊天室按需连接。
Widget _buildCloudLight(
  ChatController? chat,
  AccountController? account,
  VoidCallback onOpenChat,
) {
  if (chat == null) {
    return const SizedBox.shrink();
  }
  final listenable = account == null
      ? chat
      : Listenable.merge(<Listenable>[chat, account]);
  return ListenableBuilder(
    listenable: listenable,
    builder: (context, _) {
      // 没有账号控制器（测试 / 裁剪过的宿主）时沿用只看连接状态的旧口径。
      final signedIn = account?.signedIn ?? true;
      if (!signedIn) {
        return StatusLight(
          label: '云端',
          dotColor: (scheme) => scheme.outline,
          tooltip: '未登录云端，点击登录后连接',
          onClick: onOpenChat,
        );
      }
      final (
        AppColorFn dotColor,
        bool busy,
        String tooltip,
        VoidCallback onClick,
      ) = switch (chat.state) {
        ChatConnectionState.connected => (
          AppColors.success,
          false,
          '云端已连接，点击查看聊天室',
          onOpenChat,
        ),
        ChatConnectionState.connecting => (
          AppColors.warning,
          true,
          '正在连接云端…',
          onOpenChat,
        ),
        ChatConnectionState.error => (
          AppColors.danger,
          false,
          '云端连接异常，点击重试连接',
          () => unawaited(chat.connect()),
        ),
        ChatConnectionState.disconnected => (
          (scheme) => scheme.outline,
          false,
          '已登录云端，尚未连接，点击打开聊天室连接',
          onOpenChat,
        ),
      };
      return StatusLight(
        label: '云端',
        dotColor: dotColor,
        busy: busy,
        tooltip: tooltip,
        onClick: onClick,
      );
    },
  );
}
