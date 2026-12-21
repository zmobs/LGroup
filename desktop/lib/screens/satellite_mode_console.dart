import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:dobuilder_app_kit/core/app_colors.dart';
import 'package:dobuilder_app_kit/core/app_confirm.dart';
import 'package:dobuilder_app_kit/core/design_tokens.dart';
import 'package:dobuilder_app_kit/models/agent_task_record.dart';
import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/services/agent/delegated_executor_supervisor.dart';

/// 桌面主终端进入「分身模式」后的独立控制台。
///
/// 只展示受控状态与收到的任务/执行结果，不显示聊天与主终端功能；
/// 移动主终端离线后服务端会把模式切回主终端，根界面自动恢复主终端。
/// 用户也可以在这里主动退出，退出只是让本机回到待机主终端并回报服务端，
/// 不会退回主终端控制权。
class SatelliteModeConsole extends StatefulWidget {
  const SatelliteModeConsole({
    super.key,
    required this.primaryState,
    required this.taskFeed,
    this.executorConflict,
    this.delegatedTaskFeed,
    this.delegatedState,
    this.delegatedError,
    this.delegatedWorkerVersion,
    this.onExit,
  });

  final ValueListenable<ChatPrimaryState> primaryState;
  final ValueListenable<List<AgentTaskRecord>> taskFeed;

  /// 委托 worker 就绪后改读 daemon 任务快照；为空时始终读进程内任务表。
  final ValueListenable<List<AgentTaskRecord>>? delegatedTaskFeed;

  /// 同机已有执行代理（daemon 复用了同一身份）时的冲突说明；空串表示正常执行。
  final ValueListenable<String>? executorConflict;

  /// 委托执行 worker 的状态 / 错误 / 版本；未启用时为空。
  final ValueListenable<DelegatedExecutorState>? delegatedState;
  final ValueListenable<String>? delegatedError;
  final ValueListenable<String>? delegatedWorkerVersion;

  /// 本地退出分身模式；为 null 时不提供退出入口（测试或嵌入宿主）。
  final VoidCallback? onExit;

  @override
  State<SatelliteModeConsole> createState() => _SatelliteModeConsoleState();
}

class _SatelliteModeConsoleState extends State<SatelliteModeConsole> {
  bool _exiting = false;
  Timer? _exitResetTimer;

  @override
  void dispose() {
    _exitResetTimer?.cancel();
    super.dispose();
  }

  Future<void> _exitSatelliteMode() async {
    if (_exiting || widget.onExit == null) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '退出分身模式？',
      message:
          '退出后本机恢复主终端界面；移动主终端仍在线时，本机变为待机主终端，'
          '可随时从顶部提示条再次进入分身模式。',
      actionLabel: '退出分身模式',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _exiting = true);
    widget.onExit!();
    _exitResetTimer?.cancel();
    _exitResetTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _exiting) {
        setState(() => _exiting = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ValueListenableBuilder<ChatPrimaryState>(
          valueListenable: widget.primaryState,
          builder: (context, state, _) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _ConsoleHeader(
                  state: state,
                  onExit: widget.onExit == null
                      ? null
                      : () => unawaited(_exitSatelliteMode()),
                  exiting: _exiting,
                ),
                if (widget.executorConflict != null)
                  ValueListenableBuilder<String>(
                    valueListenable: widget.executorConflict!,
                    builder: (context, conflict, _) {
                      if (conflict.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return _ExecutorConflictBanner(message: conflict);
                    },
                  ),
                if (widget.delegatedState != null)
                  _DelegatedStatus(
                    state: widget.delegatedState!,
                    error: widget.delegatedError,
                    version: widget.delegatedWorkerVersion,
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.xxl,
                    0,
                    AppSpacing.xxl,
                    AppSpacing.md,
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.task_alt_rounded,
                        size: 18,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Text(
                        '接收到的任务',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: _TaskList(
                    processFeed: widget.taskFeed,
                    delegatedFeed: widget.delegatedTaskFeed,
                    delegatedState: widget.delegatedState,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _TaskList extends StatelessWidget {
  const _TaskList({
    required this.processFeed,
    this.delegatedFeed,
    this.delegatedState,
  });

  final ValueListenable<List<AgentTaskRecord>> processFeed;
  final ValueListenable<List<AgentTaskRecord>>? delegatedFeed;
  final ValueListenable<DelegatedExecutorState>? delegatedState;

  @override
  Widget build(BuildContext context) {
    final state = delegatedState;
    if (state == null || delegatedFeed == null) {
      return _buildList(processFeed);
    }
    return ValueListenableBuilder<DelegatedExecutorState>(
      valueListenable: state,
      builder: (context, value, _) {
        // 委托 worker 接管后任务落在 daemon；其余状态仍看进程内任务表。
        return _buildList(
          value == DelegatedExecutorState.ready ? delegatedFeed! : processFeed,
        );
      },
    );
  }

  Widget _buildList(ValueListenable<List<AgentTaskRecord>> feed) {
    return ValueListenableBuilder<List<AgentTaskRecord>>(
      valueListenable: feed,
      builder: (context, records, _) {
        if (records.isEmpty) {
          return const _EmptyTasks();
        }
        return ListView.separated(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xxl,
            0,
            AppSpacing.xxl,
            AppSpacing.xxl,
          ),
          itemCount: records.length,
          separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
          itemBuilder: (context, index) => _TaskCard(record: records[index]),
        );
      },
    );
  }
}

class _DelegatedStatus extends StatelessWidget {
  const _DelegatedStatus({required this.state, this.error, this.version});

  final ValueListenable<DelegatedExecutorState> state;
  final ValueListenable<String>? error;
  final ValueListenable<String>? version;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<DelegatedExecutorState>(
      valueListenable: state,
      builder: (context, value, _) {
        if (value == DelegatedExecutorState.disabled) {
          return const SizedBox.shrink();
        }
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final (label, hint, color) = switch (value) {
          DelegatedExecutorState.disabled => ('未启用', '', scheme.outline),
          DelegatedExecutorState.checking => (
            '校验中',
            '检查内置 worker',
            scheme.primary,
          ),
          DelegatedExecutorState.starting => (
            '启动中',
            '正在拉起委托 worker',
            scheme.primary,
          ),
          DelegatedExecutorState.ready => (
            '就绪',
            'daemon 已接管执行连接',
            AppColors.success(scheme),
          ),
          DelegatedExecutorState.degraded => (
            '降级',
            '已回退进程内执行',
            AppColors.warning(scheme),
          ),
          DelegatedExecutorState.stopping => (
            '停止中',
            '正在退出委托 worker',
            scheme.outline,
          ),
        };
        return ValueListenableBuilder<String>(
          valueListenable: error ?? const AlwaysStoppedAnimation<String>(''),
          builder: (context, errorText, _) {
            return ValueListenableBuilder<String>(
              valueListenable:
                  version ?? const AlwaysStoppedAnimation<String>(''),
              builder: (context, versionText, _) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.xxl,
                    0,
                    AppSpacing.xxl,
                    AppSpacing.md,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.lg,
                      vertical: AppSpacing.md,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(AppRadii.lg),
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(Icons.memory_rounded, size: 18, color: color),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            '委托执行：$label · $hint'
                            '${errorText.isEmpty ? '' : ' · $errorText'}'
                            '${versionText.isEmpty ? '' : ' · worker $versionText'}',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}

class _ExecutorConflictBanner extends StatelessWidget {
  const _ExecutorConflictBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xxl,
        0,
        AppSpacing.xxl,
        AppSpacing.md,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: BorderRadius.circular(AppRadii.lg),
          border: Border.all(color: scheme.error.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: <Widget>[
            Icon(Icons.report_problem_outlined, size: 18, color: scheme.error),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConsoleHeader extends StatelessWidget {
  const _ConsoleHeader({
    required this.state,
    required this.onExit,
    required this.exiting,
  });

  final ChatPrimaryState state;
  final VoidCallback? onExit;
  final bool exiting;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(AppRadii.lg),
                ),
                child: Icon(
                  Icons.devices_other_rounded,
                  color: scheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '分身模式',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      state.mobileOnline
                          ? '受控于移动主终端：本机作为分身设备接收指令，移动主终端离线后自动恢复主终端。'
                          : '等待移动主终端状态同步…',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (onExit != null) ...<Widget>[
                const SizedBox(width: AppSpacing.md),
                TextButton.icon(
                  onPressed: exiting ? null : onExit,
                  icon: exiting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.logout_rounded),
                  label: Text(exiting ? '切换中…' : '退出分身模式'),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.md,
            ),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(AppRadii.lg),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.info_outline_rounded,
                  size: 18,
                  color: scheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '主终端名额保留、不占分身名额；聊天与主终端派发/审批功能在分身模式期间收起。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyTasks extends StatelessWidget {
  const _EmptyTasks();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.inbox_outlined, size: 44, color: scheme.outline),
          const SizedBox(height: AppSpacing.md),
          Text(
            '等待移动主终端下发任务…',
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _TaskCard extends StatelessWidget {
  const _TaskCard({required this.record});

  final AgentTaskRecord record;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (label, color) = _statusOf(record.status, scheme);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  record.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xxs,
                ),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                ),
                child: Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (record.result.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              child: Text(
                record.result.trim(),
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
          if (record.note.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              record.note.trim(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          Text(
            '更新于 ${_formatTime(record.updatedAt)}',
            style: theme.textTheme.labelSmall?.copyWith(color: scheme.outline),
          ),
        ],
      ),
    );
  }

  static (String, Color) _statusOf(AgentTaskStatus status, ColorScheme scheme) {
    return switch (status) {
      AgentTaskStatus.queued => ('排队中', scheme.primary),
      AgentTaskStatus.running => ('执行中', scheme.primary),
      AgentTaskStatus.success => ('已完成', AppColors.success(scheme)),
      AgentTaskStatus.failed => ('失败', AppColors.danger(scheme)),
      AgentTaskStatus.timeout => ('超时', AppColors.warning(scheme)),
      AgentTaskStatus.canceled => ('已取消', scheme.outline),
    };
  }

  static String _formatTime(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}
