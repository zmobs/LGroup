import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_colors.dart';
import '../core/app_text_styles.dart';
import '../core/design_tokens.dart';
import '../services/network/network_channel_supervisor.dart';

/// 统一网络通道状态面板：云端 WS、共享聊天室 WS、局域网直连共用一份监督快照。
///
/// 终端页与设置页的全局入口共用此面板；只做诊断展示与统一刷新，
/// 不参与各通道的在线判定。
class NetworkChannelsPanel extends StatelessWidget {
  const NetworkChannelsPanel({
    super.key,
    required this.supervisor,
    this.title = '内置网络通道',
    this.margin = const EdgeInsets.only(bottom: AppSpacing.md),
  });

  final NetworkChannelSupervisor supervisor;
  final String title;
  final EdgeInsetsGeometry margin;

  static String kindLabel(NetworkChannelKind kind) => switch (kind) {
    NetworkChannelKind.cloudWebSocket => '云端中继/备份',
    NetworkChannelKind.sharedRoomWebSocket => '共享聊天室 WS',
    NetworkChannelKind.lanDirect => '局域网直连',
  };

  static String stateLabel(NetworkChannelState state) => switch (state) {
    NetworkChannelState.stopped => '未启动',
    NetworkChannelState.starting => '启动中',
    NetworkChannelState.ready => '正常',
    NetworkChannelState.degraded => '监听中（未直连）',
    NetworkChannelState.error => '异常',
  };

  static IconData iconFor(NetworkChannelKind kind) => switch (kind) {
    NetworkChannelKind.cloudWebSocket => Icons.cloud_outlined,
    NetworkChannelKind.sharedRoomWebSocket => Icons.forum_outlined,
    NetworkChannelKind.lanDirect => Icons.lan_outlined,
  };

  static Color stateColor(ColorScheme scheme, NetworkChannelState state) =>
      switch (state) {
        NetworkChannelState.ready => AppColors.success(scheme),
        NetworkChannelState.error => AppColors.danger(scheme),
        NetworkChannelState.degraded ||
        NetworkChannelState.starting => AppColors.warning(scheme),
        NetworkChannelState.stopped => scheme.outline,
      };

  Future<void> _copyDiagnostics(BuildContext context) async {
    final text = const JsonEncoder.withIndent('  ')
        .convert(supervisor.toJson());
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) {
      return;
    }
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('网络诊断已复制'), duration: Duration(seconds: 2)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: supervisor,
      builder: (context, _) {
        final snapshots = supervisor.snapshots;
        final payload = supervisor.toJson();
        final hubRaw = payload['hub'];
        final hub = supervisor.hubStatusProvider != null && hubRaw is Map
            ? Map<String, Object?>.from(hubRaw)
            : null;
        final hubAlive = hub?['alive'] == true;
        final hubId = '${hub?['hubId'] ?? ''}'.trim();
        final hubError = '${hub?['lastError'] ?? ''}'.trim();
        final hubPeersRaw = hub?['peers'];
        final hubPeerCount = hubPeersRaw is List ? hubPeersRaw.length : 0;
        return Container(
          margin: margin,
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.35),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    Icons.hub_outlined,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '复制网络诊断',
                    onPressed: () => unawaited(_copyDiagnostics(context)),
                    icon: const Icon(Icons.copy_all_outlined, size: 16),
                    visualDensity: VisualDensity.compact,
                  ),
                  TextButton(
                    onPressed: () =>
                        unawaited(supervisor.handleNetworkChanged()),
                    child: const Text('刷新通道'),
                  ),
                ],
              ),
              if (hub != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.dns_outlined,
                        size: 16,
                        color: hubAlive
                            ? AppColors.success(scheme)
                            : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          '主终端服务 · ${hubAlive ? '运行中' : '未运行'}'
                          '${hubId.isEmpty ? '' : ' · $hubId'}'
                          '${hubPeerCount > 0 ? ' · $hubPeerCount 条链路' : ''}'
                          '${hubError.isEmpty ? '' : '：$hubError'}',
                          style: AppTextStyles.small(scheme)
                              .copyWith(height: 1.4),
                        ),
                      ),
                    ],
                  ),
                ),
              if (snapshots.isEmpty && hub == null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    '尚未注册通道',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                for (final snapshot in snapshots)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          iconFor(snapshot.kind),
                          size: 16,
                          color: stateColor(scheme, snapshot.state),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            '${kindLabel(snapshot.kind)} · '
                            '${stateLabel(snapshot.state)}'
                            '${snapshot.lastError.isEmpty ? '' : '：${snapshot.lastError}'}',
                            style: TextStyle(
                              fontSize: AppTextSizes.small,
                              height: 1.4,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              if (snapshots.isNotEmpty || hub != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    '诊断文件：数据目录/network/status.json',
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: scheme.outline,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
