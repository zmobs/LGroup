import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';

import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import '../services/automation/task_scheduler.dart';
import 'automation_task_dialog.dart';
import 'empty_state.dart';

/// 任务页里的「计划任务」视图：列出、启停、编辑、立即执行和删除任务。
class AutomationTaskPanel extends StatefulWidget {
  const AutomationTaskPanel({
    super.key,
    required this.scheduler,
    required this.onCreate,
  });

  final AutomationTaskScheduler scheduler;

  /// 由任务页提供：打开新建对话框并落盘。
  final VoidCallback onCreate;

  @override
  State<AutomationTaskPanel> createState() => _AutomationTaskPanelState();
}

class _AutomationTaskPanelState extends State<AutomationTaskPanel> {
  final Set<String> _runningIds = <String>{};

  @override
  void initState() {
    super.initState();
    if (!widget.scheduler.initialized) {
      unawaited(widget.scheduler.initialize());
    }
  }

  Future<void> _edit(AutomationTask task) async {
    final updated = await showAutomationTaskDialog(context, initial: task);
    if (updated == null || !mounted) {
      return;
    }
    await widget.scheduler.upsertTask(updated);
    if (!mounted) {
      return;
    }
    context.showAppMessage('已保存：${updated.name}');
  }

  Future<void> _toggle(AutomationTask task) async {
    await widget.scheduler.upsertTask(task.copyWith(enabled: !task.enabled));
    if (!mounted) {
      return;
    }
    context.showAppMessage(
      task.enabled ? '已停用：${task.name}' : '已启用：${task.name}',
    );
  }

  Future<void> _delete(AutomationTask task) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除计划任务',
      message: '确定删除「${task.name}」吗？任务定义会从配置文件移除，已有执行记录保留。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await widget.scheduler.removeTask(task.id);
    if (!mounted) {
      return;
    }
    context.showAppMessage('已删除：${task.name}');
  }

  Future<void> _runNow(AutomationTask task) async {
    setState(() => _runningIds.add(task.id));
    try {
      final result = await widget.scheduler.runNow(task.id);
      if (!mounted) {
        return;
      }
      if (result == null) {
        context.showAppError('任务不存在：${task.name}');
      } else if (result.isError) {
        context.showAppError('执行失败：${_shorten(result.text)}');
      } else {
        context.showAppMessage('已执行：${_shorten(result.text)}');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Automation',
        '执行计划任务失败：${task.name}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('执行失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _runningIds.remove(task.id));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.scheduler,
      builder: (context, _) {
        final records = widget.scheduler.records;
        if (records.isEmpty) {
          return EmptyState(
            icon: Icons.schedule_rounded,
            title: '还没有计划任务',
            message: '创建一个任务，到点由应用执行脚本。脚本只能使用任务授权的主机和能力。',
            action: FilledButton.icon(
              onPressed: widget.onCreate,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('新建任务'),
            ),
          );
        }
        return ListView.separated(
          itemCount: records.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            final record = records[index];
            return _AutomationTaskCard(
              record: record,
              running: _runningIds.contains(record.task.id),
              onRun: () => unawaited(_runNow(record.task)),
              onEdit: () => unawaited(_edit(record.task)),
              onToggle: () => unawaited(_toggle(record.task)),
              onDelete: () => unawaited(_delete(record.task)),
            );
          },
        );
      },
    );
  }

  static String _shorten(String text) {
    final singleLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.isEmpty) {
      return '完成';
    }
    return singleLine.length <= 80
        ? singleLine
        : '${singleLine.substring(0, 80)}…';
  }
}

class _AutomationTaskCard extends StatelessWidget {
  const _AutomationTaskCard({
    required this.record,
    required this.running,
    required this.onRun,
    required this.onEdit,
    required this.onToggle,
    required this.onDelete,
  });

  final AutomationTaskRecord record;
  final bool running;
  final VoidCallback onRun;
  final VoidCallback onEdit;
  final VoidCallback onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final task = record.task;
    final enabled = task.enabled;
    final next = record.nextRunAt;
    final last = record.lastRunAt;
    final accent = enabled ? scheme.primary : scheme.onSurfaceVariant;
    final hosts = task.httpHosts.isEmpty
        ? '无网络权限'
        : '网络：${task.httpHosts.join(', ')}';
    final scheduleText = enabled && next != null
        ? '下次 ${formatDateTime(next)}'
        : '已停用';
    final lastText = last == null ? '尚未运行' : '上次 ${formatDateTime(last)}';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              enabled ? Icons.schedule_rounded : Icons.pause_circle_outline,
              size: 20,
              color: accent,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        task.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: AppTextSizes.bodyLarge,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _Badge(label: enabled ? '启用' : '停用', color: accent),
                    if (task.notify) ...[
                      const SizedBox(width: 6),
                      _Badge(label: '通知', color: scheme.tertiary),
                    ],
                    if (task.capabilities.contains(TaskCapability.diary)) ...[
                      const SizedBox(width: 6),
                      _Badge(label: '日记', color: scheme.tertiary),
                    ],
                    if (task.capabilities.contains(TaskCapability.tasks)) ...[
                      const SizedBox(width: 6),
                      _Badge(label: '记录', color: scheme.tertiary),
                    ],
                    const SizedBox(width: 8),
                    Text(
                      formatTaskTrigger(task.trigger),
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '$scheduleText · $lastText · $hosts',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _scriptPreview(task.script),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontFamily: 'Consolas',
                    fontFamilyFallback: const <String>[
                      'Cascadia Mono',
                      'Courier New',
                    ],
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                  ),
                ),
              ],
            ),
          ),
          if (running)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 10),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IconButton(
              tooltip: '立即执行',
              onPressed: onRun,
              icon: const Icon(Icons.play_arrow_rounded, size: 19),
            ),
          IconButton(
            tooltip: '编辑',
            onPressed: onEdit,
            icon: const Icon(Icons.edit_outlined, size: 18),
          ),
          IconButton(
            tooltip: enabled ? '停用' : '启用',
            onPressed: onToggle,
            icon: Icon(
              enabled
                  ? Icons.pause_circle_outline_rounded
                  : Icons.play_circle_outline_rounded,
              size: 18,
            ),
          ),
          IconButton(
            tooltip: '删除',
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
          ),
        ],
      ),
    );
  }

  static String _scriptPreview(String script) {
    final firstLine = script
        .split('\n')
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty, orElse: () => '');
    return firstLine.isEmpty ? '（空脚本）' : firstLine;
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

String formatTaskInterval(Duration interval) {
  final minutes = interval.inMinutes;
  if (minutes <= 0) {
    return '每 30 分钟';
  }
  if (minutes % (24 * 60) == 0) {
    return '每 ${minutes ~/ (24 * 60)} 天';
  }
  if (minutes % 60 == 0) {
    return '每 ${minutes ~/ 60} 小时';
  }
  return '每 $minutes 分钟';
}

/// 任务卡片的触发摘要：间隔型沿用原文案，时点型显示「每天/周几 + 时点」。
String formatTaskTrigger(AutomationTrigger trigger) {
  return switch (trigger) {
    final IntervalTrigger value => formatTaskInterval(value.normalizedInterval),
    final DailyTimesTrigger value => _formatDaily(value),
  };
}

String _formatDaily(DailyTimesTrigger trigger) {
  const weekdayNames = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  final prefix = trigger.weekdays.isEmpty
      ? '每天'
      : ([
          for (final day in trigger.weekdays.toList()..sort())
            weekdayNames[day - 1],
        ]).join('、');
  return '$prefix ${trigger.times.join('、')}';
}
