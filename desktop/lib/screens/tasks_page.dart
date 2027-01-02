import 'dart:async';

import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/models/task_record.dart';
import 'package:lgroup_app_kit/services/automation/task_scheduler.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_manager.dart';
import 'package:lgroup_app_kit/widgets/automation_task_dialog.dart';
import 'package:lgroup_app_kit/widgets/automation_task_panel.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/task_filter_bar.dart';
import 'package:lgroup_app_kit/widgets/task_record_card.dart';

enum _TasksView { active, plans, history }

/// 任务页：后台任务调度器的统一入口。
///
/// 默认只展示正在运行与排队中的任务（覆盖插件任务与软件内后台任务），
/// 计划任务是独立维度，已结束的台账记录收进「历史」按需查看，不再占用
/// 主视图。提醒的待触发与待确认归提醒中心。
class TasksPage extends StatefulWidget {
  const TasksPage({super.key, this.scheduler, this.service});

  /// 测试注入；正式运行时使用全局调度器。
  final AutomationTaskScheduler? scheduler;

  /// 测试注入；正式运行时使用全局任务管理器。
  final TaskManager? service;

  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  late final TaskManager _service = widget.service ?? TaskManager.instance;
  late final AutomationTaskScheduler _scheduler =
      widget.scheduler ?? AutomationTaskScheduler.instance;

  /// 历史视图内的终态细筛。
  TaskStatus? _finishedFilter;
  _TasksView _view = _TasksView.active;

  /// 成功的实时刷新 / 定时备份默认收起，避免高频记录刷屏。
  bool _backgroundExpanded = false;

  void _toggleBackground() {
    setState(() => _backgroundExpanded = !_backgroundExpanded);
  }

  Future<void> _createAutomationTask() async {
    final task = await showAutomationTaskDialog(context);
    if (task == null || !mounted) {
      return;
    }
    await _scheduler.upsertTask(task);
    if (!mounted) {
      return;
    }
    context.showAppMessage('已创建计划任务：${task.name}');
  }

  /// 删除一条执行记录：先确认，再删，并给出结果提示。
  Future<void> _removeRecord(TaskRecord record) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除这条任务记录？',
      message: '会删除「${record.label}」这条执行记录，删除后无法恢复。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      _service.remove(record.id);
      context.showAppMessage('已删除「${record.label}」的记录');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Tasks',
        '删除任务记录失败：${record.label}',
        error: error,
        stackTrace: stackTrace,
      );
      context.showAppError('删除失败：$error');
    }
  }

  Future<void> _cancelRecord(TaskRecord record) async {
    final runId = record.runId ?? '';
    if (runId.isEmpty) {
      context.showAppError('这条记录没有关联的运行实例');
      return;
    }
    final result = await _service.cancel(runId: runId);
    if (!mounted) {
      return;
    }
    if (result.accepted) {
      context.showAppMessage(
        record.status == TaskStatus.pending ? '已取消排队' : '已请求停止',
      );
      return;
    }
    context.showAppError(result.message ?? '当前运行无法取消');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final all = _service.records;
        final active = all
            .where((record) => !record.status.isFinished)
            .toList(growable: false);
        final finishedAll = all
            .where((record) => record.status.isFinished)
            .toList(growable: false);
        final plans = _view == _TasksView.plans;
        final history = _view == _TasksView.history;
        final subtitle = switch (_view) {
          _TasksView.active => '统一调度插件与软件内后台任务：这里只展示运行中与排队中的任务；已结束记录收进「历史」。',
          _TasksView.plans => '计划任务到点由应用执行脚本；关闭应用后不会触发，且只存在并作用于本机。',
          _TasksView.history => '已结束后台任务的记录归档；按状态筛选回看，可清空或单条删除。',
        };
        final Widget? trailing = plans
            ? FilledButton.icon(
                onPressed: _createAutomationTask,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('新建任务'),
              )
            : history
            ? _ClearFinishedButton(
                service: _service,
                visible: finishedAll.any((record) => record.status.isFinished),
              )
            : null;
        return Padding(
          padding: AppSpacing.pagePadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(title: '任务', subtitle: subtitle, trailing: trailing),
              const SizedBox(height: AppSpacing.lg),
              SegmentedButton<_TasksView>(
                segments: const <ButtonSegment<_TasksView>>[
                  ButtonSegment<_TasksView>(
                    value: _TasksView.active,
                    label: Text('进行中'),
                    icon: Icon(Icons.play_circle_outline_rounded, size: 17),
                  ),
                  ButtonSegment<_TasksView>(
                    value: _TasksView.plans,
                    label: Text('计划任务'),
                    icon: Icon(Icons.schedule_rounded, size: 17),
                  ),
                  ButtonSegment<_TasksView>(
                    value: _TasksView.history,
                    label: Text('历史'),
                    icon: Icon(Icons.history_rounded, size: 17),
                  ),
                ],
                selected: <_TasksView>{_view},
                showSelectedIcon: false,
                onSelectionChanged: (selection) {
                  setState(() => _view = selection.first);
                },
              ),
              const SizedBox(height: AppSpacing.md),
              if (plans)
                Expanded(
                  child: AutomationTaskPanel(
                    scheduler: _scheduler,
                    onCreate: () => unawaited(_createAutomationTask()),
                  ),
                )
              else if (history)
                Expanded(child: _buildHistory(finishedAll))
              else
                Expanded(child: _buildActive(active)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildActive(List<TaskRecord> active) {
    if (active.isEmpty) {
      return const EmptyState(
        icon: Icons.hourglass_empty_rounded,
        title: '当前没有运行中的后台任务',
        message: '插件任务、备份、构建、脚本与实时刷新等后台任务运行时，会出现在这里进行调度与停止操作。',
      );
    }
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: _SectionHeader(
            icon: Icons.play_circle_outline_rounded,
            title: '运行与排队',
            count: active.length,
            expanded: true,
            onTap: null,
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.only(top: AppSpacing.sm),
          sliver: SliverList.separated(
            itemCount: active.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) => TaskRecordCard(
              record: active[index],
              onDismiss: () => unawaited(_removeRecord(active[index])),
              onCancel: _service.isRecordCancelable(active[index])
                  ? () => unawaited(_cancelRecord(active[index]))
                  : null,
            ),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
      ],
    );
  }

  Widget _buildHistory(List<TaskRecord> finishedAll) {
    if (finishedAll.isEmpty) {
      return const EmptyState(
        icon: Icons.history_rounded,
        title: '还没有历史记录',
        message: '后台任务结束后的记录会收进这里，可在此按成功、失败、超时等状态筛选回看。',
      );
    }
    final shown = finishedAll
        .where((record) => matchesFinishedFilter(record, _finishedFilter))
        .toList();
    // 成功的高频后台记录单独收进「系统后台」；失败 / 取消 / 跳过仍在主列表。
    final finishedMain = shown
        .where((record) => !record.isFoldableBackground)
        .toList();
    final background = shown
        .where((record) => record.isFoldableBackground)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TaskFilterBar(
          records: finishedAll,
          filter: _finishedFilter,
          onChanged: (value) => setState(() => _finishedFilter = value),
        ),
        const SizedBox(height: AppSpacing.sm),
        Expanded(
          child: finishedMain.isEmpty && background.isEmpty
              ? Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.sm),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: _NoMatchHint(filterLabel: _finishedFilter?.label),
                  ),
                )
              : CustomScrollView(
                  slivers: [
                    if (finishedMain.isNotEmpty)
                      SliverPadding(
                        padding: const EdgeInsets.only(top: AppSpacing.sm),
                        sliver: SliverList.separated(
                          itemCount: finishedMain.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, index) => TaskRecordCard(
                            record: finishedMain[index],
                            onDismiss: () =>
                                unawaited(_removeRecord(finishedMain[index])),
                            onCancel:
                                _service.isRecordCancelable(finishedMain[index])
                                ? () => unawaited(
                                    _cancelRecord(finishedMain[index]),
                                  )
                                : null,
                          ),
                        ),
                      ),
                    if (background.isNotEmpty)
                      ..._backgroundSlivers(
                        records: background,
                        expanded: _backgroundExpanded,
                        onToggle: _toggleBackground,
                      ),
                    const SliverToBoxAdapter(
                      child: SizedBox(height: AppSpacing.md),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  /// 「系统后台」子段：标题行始终可见并带计数，卡片列表按展开状态渲染。
  List<Widget> _backgroundSlivers({
    required List<TaskRecord> records,
    required bool expanded,
    required VoidCallback? onToggle,
  }) {
    return <Widget>[
      SliverToBoxAdapter(
        child: _BackgroundHeader(
          count: records.length,
          expanded: expanded,
          onTap: onToggle,
        ),
      ),
      if (expanded)
        SliverPadding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          sliver: SliverList.separated(
            itemCount: records.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) => TaskRecordCard(
              record: records[index],
              onDismiss: () => unawaited(_removeRecord(records[index])),
              onCancel: _service.isRecordCancelable(records[index])
                  ? () => unawaited(_cancelRecord(records[index]))
                  : null,
            ),
          ),
        ),
    ];
  }
}

/// 分区标题行：可点击折叠 / 展开，带记录计数；[onTap] 为空时仅作静态标题。
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.icon,
    required this.title,
    required this.count,
    required this.expanded,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final int count;
  final bool expanded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadii.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Row(
          children: [
            if (onTap != null)
              Icon(
                expanded
                    ? Icons.expand_less_rounded
                    : Icons.chevron_right_rounded,
                size: 20,
                color: scheme.onSurfaceVariant,
              )
            else
              const SizedBox(width: 4),
            const SizedBox(width: AppSpacing.xs),
            Icon(icon, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: AppSpacing.sm),
            Text(
              title,
              style: const TextStyle(
                fontSize: AppTextSizes.title,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            _CountBadge(count: count),
          ],
        ),
      ),
    );
  }
}

/// 「系统后台」子段标题：明确写出折叠的是什么，避免用户以为记录丢了。
class _BackgroundHeader extends StatelessWidget {
  const _BackgroundHeader({
    required this.count,
    required this.expanded,
    required this.onTap,
  });

  final int count;
  final bool expanded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadii.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Row(
          children: [
            Icon(
              expanded
                  ? Icons.expand_less_rounded
                  : Icons.chevron_right_rounded,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: AppSpacing.xs),
            Icon(Icons.tune_rounded, size: 17, color: scheme.onSurfaceVariant),
            const SizedBox(width: AppSpacing.sm),
            Text(
              '系统后台',
              style: const TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            _CountBadge(count: count),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                '实时刷新 / 定时备份的成功记录',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        '$count',
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w600,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 历史视图被终态细筛筛空时的提示。
class _NoMatchHint extends StatelessWidget {
  const _NoMatchHint({this.filterLabel});

  final String? filterLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Text(
        filterLabel == null ? '还没有已结束的记录' : '「$filterLabel」状态下暂无记录，换个筛选条件试试。',
        style: TextStyle(
          fontSize: AppTextSizes.body,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _ClearFinishedButton extends StatelessWidget {
  const _ClearFinishedButton({required this.service, required this.visible});

  final TaskManager service;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    if (!visible) {
      return const SizedBox.shrink();
    }
    return TextButton.icon(
      onPressed: () => unawaited(_clearFinished(context)),
      icon: const Icon(Icons.clear_all_rounded, size: 18),
      label: const Text('清空已完成'),
    );
  }

  /// 清空已完成是批量删除，先确认一次再动手。进行中的记录不受影响。
  Future<void> _clearFinished(BuildContext context) async {
    final count = service.records
        .where((record) => record.status.isFinished)
        .length;
    final confirmed = await showAppConfirm(
      context,
      title: '清空已完成的记录？',
      message: '会删掉 $count 条已结束的记录，进行中的任务保持不变，删除后无法恢复。',
      actionLabel: '清空',
      destructive: true,
    );
    if (!confirmed || !context.mounted) {
      return;
    }
    try {
      service.clearFinished();
      context.showAppMessage('已清空 $count 条已完成的记录');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Tasks',
        '清空已完成记录失败',
        error: error,
        stackTrace: stackTrace,
      );
      context.showAppError('清空失败：$error');
    }
  }
}
