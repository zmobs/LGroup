import 'dart:async';

import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/models/agent_task_record.dart';
import 'package:lgroup_app_kit/services/agent/agent_runtime.dart';

/// Hub 模式分身的主页面：只展示本机 daemon 的 HubLink 连接状态与任务。
///
/// 云端 Room 的配对/聊天页在 Hub 模式下没有凭据可用，这里直接用本机
/// daemon 控制面快照告诉用户当前是否已连上主终端、为什么没连上。
class HubSatelliteView extends StatefulWidget {
  const HubSatelliteView({super.key, required this.runtime});

  final AgentRuntime runtime;

  @override
  State<HubSatelliteView> createState() => _HubSatelliteViewState();
}

class _HubSatelliteViewState extends State<HubSatelliteView> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      unawaited(widget.runtime.refreshDaemonPresence());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _text(Object? value) {
    if (value == null) {
      return '';
    }
    return '$value'.trim();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = widget.runtime.daemonStatus;
    final hubRaw = status['hub'];
    final hub = hubRaw is Map
        ? Map<String, dynamic>.from(hubRaw)
        : const <String, dynamic>{};
    final online = hub['online'] == true;
    final hubId = _text(hub['hubId']);
    final transport = _text(hub['transport']);
    final lastError = _text(hub['lastError']);
    final relayRaw = hub['relay'];
    final relay = relayRaw is Map
        ? Map<String, dynamic>.from(relayRaw)
        : const <String, dynamic>{};
    final relayConnected = relay['connected'] == true;
    final terminalId = _text(status['terminalId']);
    final version = _text(status['version']);
    final color = online ? const Color(0xFF16A34A) : scheme.outline;

    return ListView(
      padding: AppSpacing.pagePadding,
      children: <Widget>[
        Text('分身状态', style: theme.textTheme.headlineSmall),
        const AppGap.xs(),
        Text(
          'Hub 模式下分身由本机常驻服务执行任务，这里展示它与主终端的连接状态。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const AppGap.lg(),
        Card(
          elevation: 0,
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(Icons.circle, size: 12, color: color),
                    const SizedBox(width: 8),
                    Text(
                      online ? '已连接主终端' : '未连接主终端',
                      style: theme.textTheme.titleMedium,
                    ),
                  ],
                ),
                const AppGap.md(),
                _Row('终端 ID', terminalId.isEmpty ? '-' : terminalId),
                _Row('Hub ID', hubId.isEmpty ? '-' : hubId),
                if (transport.isNotEmpty) _Row('链路', transport),
                if (relay.isNotEmpty)
                  _Row('云端中继', relayConnected ? '已连接' : '未连接'),
                if (version.isNotEmpty) _Row('版本', version),
                if (!online) ...<Widget>[
                  const AppGap.sm(),
                  Text(
                    lastError.isEmpty
                        ? '分身正在等待主终端接入；请确认主终端 Hub 已启用云端中继并在线。'
                        : '最近错误：$lastError',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: lastError.isEmpty
                          ? scheme.onSurfaceVariant
                          : scheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const AppGap.lg(),
        Text('任务', style: theme.textTheme.titleMedium),
        const AppGap.sm(),
        ValueListenableBuilder<List<AgentTaskRecord>>(
          valueListenable: widget.runtime.tasks,
          builder: (context, tasks, _) {
            if (tasks.isEmpty) {
              return Text(
                '还没有任务。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (final task in tasks)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: const Icon(Icons.task_alt, size: 18),
                    title: Text(task.title),
                    subtitle: Text(
                      <String>[
                        formatDateTime(task.updatedAt),
                        if (task.note.isNotEmpty) task.note,
                      ].join(' · '),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(width: 76, child: Text(label)),
          Expanded(child: SelectableText(value)),
        ],
      ),
    );
  }
}
