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

enum _TasksView { records, plans }

/// 任务页：执行记录 + 计划任务。
///
/// 执行记录按生命周期分区展示：进行中 / 已完成（复用 [TaskBucket]，
/// 判定集中在 [TaskStatusX.bucket]）。计划任务是独立维度，走
/// [AutomationTaskPanel]，不与执行记录混在一起。将来要发生的事（计划任务定义、
/// 待触发提醒）不在这里列「计划中」；到点提醒的确认归提醒中心。
class TasksPage extends StatefulWidget {
  const TasksPage({super.key, this.scheduler, this.service});

  /// 测试注入；正式运行时使用全局调度器。
  final AutomationTaskScheduler? scheduler;

  /// 测试注入；正式运行时使用全局任务中心。
  final TaskManager? service;

  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  late final TaskManager _service = widget.service ?? TaskManager.instance;
  late final AutomationTaskScheduler _scheduler =
      widget.scheduler ?? AutomationTaskScheduler.instance;

  /// 已完成段内的终态细筛。
  TaskStatus? _finishedFilter;
  _TasksView _view = _TasksView.records;

  /// 被手动折叠的分区。
  ///
  /// 「已完成」默认收起，避免历史记录一进页面就占满屏；进行中保持默认展开。
  final Set<TaskBucket> _collapsed = {TaskBucket.finished};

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

  void _toggleBucket(TaskBucket bucket) {
    setState(() {
      if (_collapsed.contains(bucket)) {
        _collapsed.remove(bucket);
      } else {
        _collapsed.add(bucket);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final all = _service.records;
        final plans = _view == _TasksView.plans;
        return Padding(
          padding: AppSpacing.pagePadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeader(
                title: '任务中心',
                subtitle: plans ? '计划任务到点由应用执行脚本；关闭应用后不会触发，且只存在并作用于本机。' : '后台任务、定时备份与实时面板刷新的执行记录，按进行中 / 已完成分区展示；成功的高频后台记录收进「系统后台」。需要确认的提醒请到「提醒」。',
                trailing: plans
                    ? FilledButton.icon(
                        onPressed: _createAutomationTask,
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('新建任务'),
                      )
                    : _ClearFinishedButton(
                        service: _service,
                        visible: all.any((record) => record.status.isFinished),
                      ),
              ),
              const SizedBox(height: AppSpacing.lg),
              SegmentedButton<_TasksView>(
                segments: const <ButtonSegment<_TasksView>>[
                  ButtonSegment<_TasksView>(
                    value: _TasksView.records,
                    label: Text('执行记录'),
                    icon: Icon(Icons.receipt_long_rounded, size: 17),
                  ),
                  ButtonSegment<_TasksView>(
                    value: _TasksView.plans,
                    label: Text('计划任务'),
                    icon: Icon(Icons.schedule_rounded, size: 17),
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
              else if (all.isEmpty)
                Expanded(
                  child: EmptyState(
                    icon: Icons.task_alt_outlined,
                    title: '还没有任务记录',
                    message: '在这里查看打包脚本、定时备份和实时面板刷新的每次执行结果；到点提醒由「提醒」管理。',
                  ),
                )
              else
                Expanded(child: _buildSections(all)),
            ],
          ),
        );
      },
    );
  }

  /// 执行记录的两段分区。
  Widget _buildSections(List<TaskRecord> all) {
    final active = _bucket(all, TaskBucket.active);
    final finishedAll = _bucket(all, TaskBucket.finished);
    final finishedShown = finishedAll
        .where((record) => matchesFinishedFilter(record, _finishedFilter))
        .toList();
    // 成功的高频后台记录单独收进「系统后台」；失败 / 取消 / 跳过仍在主列表。
    final finishedMain = finishedShown
        .where((record) => !record.isFoldableBackground)
        .toList();
    final background = finishedShown
        .where((record) => record.isFoldableBackground)
        .toList();

    final slivers = <Widget>[
      ..._section(
        bucket: TaskBucket.active,
        icon: Icons.play_circle_outline_rounded,
        total: active.length,
        visible: active,
        emptyHint: '当前没有正在执行的任务',
      ),
      ..._section(
        bucket: TaskBucket.finished,
        icon: Icons.history_rounded,
        total: finishedAll.length,
        visible: finishedMain,
        emptyHint: '还没有已结束的记录',
        belowHeader: TaskFilterBar(
          records: finishedAll,
          filter: _finishedFilter,
          onChanged: (value) => setState(() => _finishedFilter = value),
        ),
        background: background,
        backgroundExpanded: _backgroundExpanded,
        onToggleBackground: _toggleBackground,
      ),
    ];
    return CustomScrollView(slivers: slivers);
  }

  List<TaskRecord> _bucket(List<TaskRecord> all, TaskBucket bucket) {
    return all.where((record) => record.status.bucket == bucket).toList();
  }

  /// 单个分区的 slivers：空段渲染淡化提示行，非空段渲染可折叠标题 + 卡片列表。
  ///
  /// [background] 是成功的高频后台记录，渲染成嵌套的「系统后台」折叠子段；
  /// 它默认收起，且独立于 [bucket] 自己的折叠状态。
  List<Widget> _section({
    required TaskBucket bucket,
    required IconData icon,
    required int total,
    required List<TaskRecord> visible,
    required String emptyHint,
    Widget? belowHeader,
    List<TaskRecord> background = const <TaskRecord>[],
    bool backgroundExpanded = false,
    VoidCallback? onToggleBackground,
  }) {
    if (total == 0) {
      return [
        SliverPadding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          sliver: SliverToBoxAdapter(
            child: _EmptySection(
              icon: icon,
              label: bucket.label,
              hint: emptyHint,
            ),
          ),
        ),
      ];
    }
    final expanded = !_collapsed.contains(bucket);
    return [
      SliverToBoxAdapter(
        child: _SectionHeader(
          icon: icon,
          title: bucket.label,
          count: total,
          expanded: expanded,
          onTap: () => _toggleBucket(bucket),
        ),
      ),
      if (expanded) ...[
        if (belowHeader != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: belowHeader,
            ),
          ),
        if (visible.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            sliver: SliverList.separated(
              itemCount: visible.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) => TaskRecordCard(
                record: visible[index],
                onDismiss: () => unawaited(_removeRecord(visible[index])),
                onCancel: _service.isRecordCancelable(visible[index])
                    ? () => unawaited(_cancelRecord(visible[index]))
                    : null,
              ),
            ),
          )
        else if (background.isEmpty)
          SliverPadding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            sliver: SliverToBoxAdapter(
              child: _NoMatchHint(filterLabel: _finishedFilter?.label),
            ),
          ),
        if (background.isNotEmpty)
          ..._backgroundSlivers(
            records: background,
            expanded: backgroundExpanded,
            onToggle: onToggleBackground,
          ),
        const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
      ],
    ];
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

/// 分区标题行：可点击折叠 / 展开，带记录计数。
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
  final VoidCallback onTap;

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
              size: 20,
              color: scheme.onSurfaceVariant,
            ),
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

/// 空分区的淡化提示行。
class _EmptySection extends StatelessWidget {
  const _EmptySection({
    required this.icon,
    required this.label,
    required this.hint,
  });

  final IconData icon;
  final String label;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Opacity(
      opacity: 0.7,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Row(
          children: [
            Icon(icon, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: AppSpacing.sm),
            Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.bodyLarge,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                hint,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.9),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 已完成段被终态细筛筛空时的提示。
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
