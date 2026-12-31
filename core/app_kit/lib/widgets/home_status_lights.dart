import 'dart:async';

import 'package:flutter/material.dart';

import '../core/metrics/metric_ids.dart';
import '../core/metrics/metric_registry.dart';
import '../core/nav_sections.dart';
import '../services/hub/hub_pairing_controller.dart';
import 'status_light.dart';

/// 顶部栏右上角固定的两个指示分组，每组装载一种指示能力。
///
/// - [countIndicators]：计数组（提醒、任务中心），图标 + 标签 + 数量徽标；
/// - [statusIndicators]：状态组（LLM、保险箱、云端），圆点 + 标签表达状态。
class TopBarIndicatorGroups {
  const TopBarIndicatorGroups({
    required this.countIndicators,
    required this.statusIndicators,
  });

  final List<TopBarCountIndicator> countIndicators;
  final List<TopBarStatusIndicator> statusIndicators;
}

/// 从 [MetricRegistry] 构建顶部栏右上角的两组指示器。
///
/// 两组都只做只读订阅：指标由组合根/会话宿主注册，未注册时按中性默认值
/// 处理；调用方监听 [MetricRegistry] 后重新调用本函数即可刷新。
TopBarIndicatorGroups buildHomeTopBarIndicators({
  required Future<void> Function() onRequestUnlock,
  required VoidCallback onOpenSettings,
  required VoidCallback onOpenVault,
  required VoidCallback onOpenChat,
  required VoidCallback onOpenReminders,
  required VoidCallback onOpenTasks,
  VoidCallback? onOpenHub,
  bool hubEnabled = false,
  HubPairingController? hubController,
  MetricRegistry? registry,
}) {
  final target = registry ?? MetricRegistry.instance;
  return TopBarIndicatorGroups(
    countIndicators: _buildCountIndicators(
      target,
      onOpenReminders: onOpenReminders,
      onOpenTasks: onOpenTasks,
    ),
    statusIndicators: _buildStatusIndicators(
      target,
      onRequestUnlock: onRequestUnlock,
      onOpenSettings: onOpenSettings,
      onOpenVault: onOpenVault,
      onOpenChat: onOpenChat,
      onOpenHub: onOpenHub ?? onOpenChat,
      hubEnabled: hubEnabled,
      hubController: hubController,
    ),
  );
}

List<TopBarCountIndicator> _buildCountIndicators(
  MetricRegistry registry, {
  required VoidCallback onOpenReminders,
  required VoidCallback onOpenTasks,
}) {
  final reminderSection = navSectionFor(NavSectionId.reminders);
  final taskSection = navSectionFor(NavSectionId.tasks);
  // 与托盘角标、原侧栏角标同一口径：待确认通知 + 到点未确认 + 条件提醒待确认。
  final pending = registry.intValue(MetricIds.reminderPending);
  final running = registry.intValue(MetricIds.taskRunning);
  return [
    TopBarCountIndicator(
      id: 'reminders',
      icon: pending > 0
          ? reminderSection.filledIcon
          : reminderSection.outlinedIcon,
      label: reminderSection.title,
      count: pending,
      highlight: pending > 0,
      tooltip: pending > 0 ? '$pending 条提醒待确认，点击查看' : '提醒，点击查看',
      onClick: onOpenReminders,
    ),
    TopBarCountIndicator(
      id: 'tasks',
      icon: taskSection.outlinedIcon,
      label: taskSection.title,
      count: running,
      busy: running > 0,
      tooltip: running > 0 ? '$running 个任务运行中，点击查看' : '任务中心，点击查看',
      onClick: onOpenTasks,
    ),
  ];
}

List<TopBarStatusIndicator> _buildStatusIndicators(
  MetricRegistry registry, {
  required Future<void> Function() onRequestUnlock,
  required VoidCallback onOpenSettings,
  required VoidCallback onOpenVault,
  required VoidCallback onOpenChat,
  required VoidCallback onOpenHub,
  required bool hubEnabled,
  required HubPairingController? hubController,
}) {
  final indicators = <TopBarStatusIndicator>[
    _buildLlmIndicator(registry, onOpenSettings),
    _buildVaultIndicator(
      registry,
      onOpenVault: onOpenVault,
      onRequestUnlock: onRequestUnlock,
    ),
  ];
  if (hubEnabled) {
    indicators.add(_buildHubIndicator(hubController, onOpenHub));
  } else {
    final cloud = _buildCloudIndicator(registry, onOpenChat);
    if (cloud != null) {
      indicators.add(cloud);
    }
  }
  return indicators;
}

String _hubTransportLabel(List<Object?> transports) {
  return <String>[
    for (final item in transports)
      if (item is String && item.trim().isNotEmpty)
        item.trim() == 'lan'
            ? 'LAN'
            : item.trim() == 'relay'
            ? '中转'
            : item.trim(),
  ].join(' / ');
}

/// Hub 模式顶部灯：只看主终端服务与 peer Link，不读云端通道状态。
TopBarStatusIndicator _buildHubIndicator(
  HubPairingController? hub,
  VoidCallback onOpenHub,
) {
  final connected = hub?.isConnected ?? false;
  if (!connected) {
    return TopBarStatusIndicator(
      id: 'hub',
      label: '主终端',
      status: TopBarStatus.error,
      tooltip: '主终端服务未运行，点击查看',
      onClick: onOpenHub,
    );
  }
  final peers = hub?.hubPeers ?? const <Map<String, dynamic>>[];
  final peerSummary = <String>[];
  for (final peer in peers) {
    if (peer['revoked'] == true) {
      continue;
    }
    final id = '${peer['peerId'] ?? ''}'.trim();
    final name = '${peer['name'] ?? ''}'.trim();
    final label = name.isNotEmpty ? name : (id.isNotEmpty ? id : '未命名终端');
    final online = peer['online'] == true;
    if (!online) {
      peerSummary.add('$label 未连接主终端');
      continue;
    }
    final transportsRaw = peer['transports'];
    final transports = transportsRaw is List
        ? _hubTransportLabel(transportsRaw)
        : '';
    peerSummary.add(
      transports.isEmpty ? '$label 在线' : '$label 在线（$transports）',
    );
  }
  final tooltip = peerSummary.isEmpty
      ? '主终端服务运行中，暂无已配对终端，点击查看'
      : '主终端服务运行中：${peerSummary.join('、')}';
  return TopBarStatusIndicator(
    id: 'hub',
    label: '主终端',
    status: TopBarStatus.ok,
    tooltip: tooltip,
    onClick: onOpenHub,
  );
}

TopBarStatusIndicator _buildLlmIndicator(
  MetricRegistry registry,
  VoidCallback onOpenSettings,
) {
  if (registry.read(MetricIds.llmChatConfigured) == null) {
    return TopBarStatusIndicator(
      id: 'llm',
      label: 'LLM',
      status: TopBarStatus.unknown,
      tooltip: '聊天理解状态尚未就绪，点击前往智能代理',
      onClick: onOpenSettings,
    );
  }
  final ready = registry.boolValue(MetricIds.llmChatConfigured);
  final locked = registry.boolValue(MetricIds.llmChatKeyLocked);
  final reviewReady = registry.boolValue(MetricIds.llmReviewConfigured);
  final reviewText = reviewReady ? '审核已配置' : '审核未配置，写操作全部转人工确认';
  return TopBarStatusIndicator(
    id: 'llm',
    label: 'LLM',
    status: ready && !locked ? TopBarStatus.ok : TopBarStatus.warn,
    tooltip: locked
        ? '聊天理解 Key 已锁定，点击前往智能代理解锁保险箱'
        : ready
        ? '聊天理解已配置；$reviewText，点击前往智能代理'
        : '聊天理解尚未配置（需 API 地址与模型名）；$reviewText，点击前往智能代理',
    onClick: onOpenSettings,
  );
}

TopBarStatusIndicator _buildVaultIndicator(
  MetricRegistry registry, {
  required VoidCallback onOpenVault,
  required Future<void> Function() onRequestUnlock,
}) {
  if (registry.read(MetricIds.vaultUnlocked) == null) {
    return TopBarStatusIndicator(
      id: 'vault',
      label: '保险箱',
      status: TopBarStatus.unknown,
      tooltip: '保险箱状态尚未就绪，点击查看',
      onClick: onOpenVault,
    );
  }
  final unlocked = registry.boolValue(MetricIds.vaultUnlocked);
  return TopBarStatusIndicator(
    id: 'vault',
    label: '保险箱',
    status: unlocked ? TopBarStatus.ok : TopBarStatus.warn,
    tooltip: unlocked ? '保险箱已解锁，点击查看凭据' : '保险箱未解锁，点击输入主密码',
    onClick: () {
      if (unlocked) {
        onOpenVault();
      } else {
        unawaited(onRequestUnlock());
      }
    },
  );
}

/// 云端灯只读指标：账号登录态（`account.signedIn`）与连接状态
/// （`cloud.connection`：disconnected / connecting / connected / error）。
///
/// 未登录时即使没有连接也不能说成「云端未连接」，否则灯会误导用户去排查网络。
TopBarStatusIndicator? _buildCloudIndicator(
  MetricRegistry registry,
  VoidCallback onOpenChat,
) {
  if (registry.read(MetricIds.cloudConnection) == null) {
    return null;
  }
  final signedIn = registry.boolValue(
    MetricIds.accountSignedIn,
    fallback: true,
  );
  if (!signedIn) {
    return TopBarStatusIndicator(
      id: 'cloud',
      label: '云端',
      status: TopBarStatus.unknown,
      tooltip: '未登录云端，点击登录后连接',
      onClick: onOpenChat,
    );
  }
  final connection = registry.stringValue(
    MetricIds.cloudConnection,
    fallback: 'disconnected',
  );
  final (TopBarStatus status, bool busy, String tooltip) = switch (connection) {
    'connected' => (TopBarStatus.ok, false, '云端已连接，点击查看聊天室'),
    'connecting' => (TopBarStatus.warn, true, '正在连接云端…'),
    'error' => (TopBarStatus.error, false, '云端连接异常，点击重试连接'),
    _ => (TopBarStatus.unknown, false, '已登录云端，尚未连接，点击打开聊天室连接'),
  };
  return TopBarStatusIndicator(
    id: 'cloud',
    label: '云端',
    status: status,
    busy: busy,
    tooltip: tooltip,
    onClick: onOpenChat,
  );
}
