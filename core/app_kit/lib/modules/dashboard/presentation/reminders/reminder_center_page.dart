import 'dart:async';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart'
    show ReminderDelivery, RunOn;
import 'package:flutter/material.dart';

import '../../../../core/app_feedback.dart';
import '../../../../core/design_tokens.dart';
import '../../../../core/reminder_sources.dart';
import '../../../../models/diary_reminder.dart';
import '../../../../widgets/empty_state.dart';
import '../../../../widgets/page_header.dart';
import '../../application/attention_delivery.dart';
import '../../application/attention_rule_service.dart';
import '../../application/dashboard_service.dart';
import '../../application/reminder_service.dart';
import '../../domain/attention_event.dart';
import '../../domain/attention_rule.dart';
import '../../domain/reminder_delivery_mapping.dart';
import '../../domain/reminder_preferences.dart';
import '../attention/pending_attention_list.dart';
import 'reminder_delivery_settings.dart';
import 'reminder_dialog.dart';
import 'reminder_format.dart';
import 'reminder_list.dart';

/// 提醒中心：以收件箱式列表集中管理到点提醒、事件通知与条件提醒。
///
/// 列表按「待确认置顶 → 未来按时间分组 → 持续生效 → 已完成折叠」组织；
/// 条件规则作为「条件触发」的行出现，不再单独占一个区块。顶部只保留筛选、
/// 搜索与「默认方式」入口，编辑仍复用原有的提醒/规则编辑器。
class ReminderCenterPage extends StatefulWidget {
  const ReminderCenterPage({
    super.key,
    this.reminders,
    this.rules,
    this.delivery,
    this.initialTab = 0,
  });

  final ReminderService? reminders;
  final AttentionRuleService? rules;
  final AttentionDelivery? delivery;

  /// 0 = 日记提醒所在的全部条目，1 = 只看条件触发。托盘/横幅入口用这个值定位。
  final int initialTab;

  @override
  State<ReminderCenterPage> createState() => _ReminderCenterPageState();
}

class _ReminderCenterPageState extends State<ReminderCenterPage> {
  final TextEditingController _search = TextEditingController();
  ReminderStatusFilter _statusFilter = ReminderStatusFilter.all;
  late String _sourceFilter;
  bool _historyExpanded = false;

  @override
  void initState() {
    super.initState();
    _sourceFilter = widget.initialTab == 1
        ? ReminderSourceCatalog.condition
        : '';
  }

  @override
  void didUpdateWidget(ReminderCenterPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab) {
      setState(() {
        _statusFilter = ReminderStatusFilter.all;
        _sourceFilter = widget.initialTab == 1
            ? ReminderSourceCatalog.condition
            : '';
      });
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _newReminder(ReminderService service) {
    return showDialog<void>(
      context: context,
      builder: (_) => ReminderDialog(service: service, date: DateTime.now()),
    );
  }

  Future<void> _openDeliverySettings(AttentionDelivery delivery) {
    return showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: ReminderDeliverySettings(delivery: delivery),
          ),
        ),
      ),
    );
  }

  Future<void> _acknowledge(
    AttentionEvent event,
    AttentionRuleService rules,
    AttentionDelivery delivery,
  ) async {
    if (delivery.pendingEvents.any((item) => item.id == event.id)) {
      await delivery.acknowledge(event);
      return;
    }
    await rules.acknowledgeEvent(event.id);
  }

  Future<void> _openItem(ReminderListItem item) async {
    if (item.isCondition) {
      final rules = widget.rules;
      final delivery = widget.delivery;
      if (rules == null || delivery == null) {
        return;
      }
      await showAttentionCenter(
        context,
        dashboard: DashboardService.instance,
        rules: rules,
        delivery: delivery,
      );
      return;
    }
    final reminders = widget.reminders;
    final reminder = item.reminder;
    if (reminders == null || reminder == null) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => ReminderDialog(
        service: reminders,
        date: reminder.scheduledAt,
        initialEditReminderId: reminder.id,
      ),
    );
  }

  Future<void> _primaryAction(ReminderListItem item) async {
    if (item.isCondition) {
      final event = item.event;
      final rules = widget.rules;
      final delivery = widget.delivery;
      if (event == null || rules == null || delivery == null) {
        return;
      }
      await _acknowledge(event, rules, delivery);
      return;
    }
    final reminders = widget.reminders;
    final reminder = item.reminder;
    if (reminders == null || reminder == null) {
      return;
    }
    await reminders.markDone(reminder.id);
    if (!mounted) {
      return;
    }
    context.showAppMessage('已标记完成');
  }

  @override
  Widget build(BuildContext context) {
    final reminders = widget.reminders;
    final rules = widget.rules;
    final delivery = widget.delivery;
    final listenables = <Listenable>[?reminders, ?rules, ?delivery];

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.xl,
        AppSpacing.page,
        AppSpacing.page,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: '提醒中心',
            subtitle: '按触发条件管理全部提醒：到点、外部通知与指标条件；待确认置顶，未来按时间分组。',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (delivery != null)
                  IconButton(
                    tooltip: '默认提醒方式',
                    onPressed: () => unawaited(_openDeliverySettings(delivery)),
                    icon: const Icon(Icons.tune_rounded, size: 20),
                  ),
                if (reminders != null) ...[
                  const SizedBox(width: AppSpacing.xs),
                  FilledButton.icon(
                    onPressed: () => unawaited(_newReminder(reminders)),
                    icon: const Icon(Icons.add_alarm_rounded, size: 18),
                    label: const Text('新建提醒'),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Expanded(
            child: ListenableBuilder(
              listenable: Listenable.merge(listenables),
              builder: (context, _) => _buildBody(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final now = DateTime.now();
    final items = _buildItems(now);
    final sources = _sourceOptions(items);
    final visible = items
        .where(_matchesStatus)
        .where((item) => _matchesSource(item))
        .where((item) => _matchesSearch(item))
        .toList();

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 196,
          child: _SourceRail(
            sources: sources,
            selected: _sourceFilter,
            totalCount: items.length,
            countFor: (id) => id.isEmpty
                ? items.length
                : items.where((item) => item.sourceRaw == id).length,
            onSelect: (value) => setState(() => _sourceFilter = value),
          ),
        ),
        const SizedBox(width: AppSpacing.lg),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _FilterBar(
                statusFilter: _statusFilter,
                counts: _counts(items),
                search: _search,
                onStatusChanged: (value) =>
                    setState(() => _statusFilter = value),
                onSearchChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: AppSpacing.sm),
              Expanded(child: _buildList(visible, now)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildList(List<ReminderListItem> visible, DateTime now) {
    if (visible.isEmpty) {
      return const EmptyState(
        icon: Icons.inbox_outlined,
        title: '没有符合条件的提醒',
        message: '换个筛选条件，或点右上角「新建提醒」添加一条。',
      );
    }

    final awaiting = visible
        .where((item) => item.state == ReminderItemState.awaiting)
        .toList();
    final upcoming = visible
        .where((item) => item.state == ReminderItemState.upcoming)
        .toList();
    final persistent = visible
        .where((item) => item.state == ReminderItemState.persistent)
        .toList();
    final done = visible
        .where((item) => item.state == ReminderItemState.done)
        .toList();

    awaiting.sort(_descBySortAt);
    upcoming.sort(_ascBySortAt);
    persistent.sort(_descBySortAt);
    done.sort(_descBySortAt);

    final children = <Widget>[const ReminderTableHeader()];
    if (awaiting.isNotEmpty) {
      children.add(
        ReminderSectionHeader(
          title: '待确认',
          count: awaiting.length,
          expanded: true,
        ),
      );
      children.addAll(awaiting.map(_buildRow));
    }
    if (upcoming.isNotEmpty) {
      for (final group in _groupUpcoming(upcoming, now)) {
        children.add(
          ReminderSectionHeader(
            title: group.$1,
            count: group.$2.length,
            expanded: true,
          ),
        );
        children.addAll(group.$2.map(_buildRow));
      }
    }
    if (persistent.isNotEmpty) {
      children.add(
        ReminderSectionHeader(
          title: '持续生效',
          count: persistent.length,
          expanded: true,
        ),
      );
      children.addAll(persistent.map(_buildRow));
    }
    if (done.isNotEmpty) {
      final expanded =
          _historyExpanded || _statusFilter == ReminderStatusFilter.done;
      children.add(
        ReminderSectionHeader(
          title: '已完成',
          count: done.length,
          expanded: expanded,
          onTap: _statusFilter == ReminderStatusFilter.done
              ? null
              : () => setState(() => _historyExpanded = !_historyExpanded),
        ),
      );
      if (expanded) {
        children.addAll(done.map(_buildRow));
      }
    }
    return ListView(children: children);
  }

  Widget _buildRow(ReminderListItem item) {
    return ReminderRow(
      key: ValueKey(item.key),
      item: item,
      onTap: () => unawaited(_openItem(item)),
      primaryLabel: _primaryLabel(item),
      onPrimaryAction: item.needsAction
          ? () => unawaited(_primaryAction(item))
          : null,
    );
  }

  String? _primaryLabel(ReminderListItem item) {
    if (!item.needsAction) {
      return null;
    }
    return item.isCondition ? '知道了' : '完成';
  }

  List<ReminderListItem> _buildItems(DateTime now) {
    final prefs = widget.delivery?.preferences;
    final items = <ReminderListItem>[
      for (final reminder
          in widget.reminders?.reminders ?? const <DiaryReminder>[])
        if (!reminder.isCondition) _itemFromReminder(reminder, prefs, now),
    ];
    final rules = widget.rules;
    if (rules != null) {
      for (final rule in rules.rules) {
        items.add(_itemFromRule(rule, rules, prefs, now));
      }
    }
    return items;
  }

  ReminderListItem _itemFromReminder(
    DiaryReminder reminder,
    ReminderPreferences? prefs,
    DateTime now,
  ) {
    final overdue =
        !reminder.isNotice &&
        !reminder.isDone &&
        !reminder.scheduledAt.isAfter(now);
    final state = reminder.isDone
        ? ReminderItemState.done
        : reminder.isAwaitingAck || overdue
        ? ReminderItemState.awaiting
        : ReminderItemState.upcoming;
    final moment = reminder.createdAt ?? reminder.scheduledAt;
    return ReminderListItem(
      key: 'reminder:${reminder.id}',
      kind: reminder.isNotice
          ? ReminderItemKind.notice
          : ReminderItemKind.timer,
      state: state,
      title: reminder.message,
      detail: reminder.isNotice ? reminder.body : '',
      sourceRaw: reminder.source,
      sourceLabel: ReminderSourceCatalog.resolve(reminder.source).displayLabel,
      scopeLabel: _scopeLabel(reminder.runOn),
      triggerLabel: reminder.isNotice
          ? '投递即触发'
          : reminder.scheduledAt.isBefore(now) && !reminder.isDone
          ? '已到点'
          : formatReminderMoment(reminder.scheduledAt, now),
      deliveryLabel: reminder.isNotice
          ? '—'
          : _deliveryLabel(reminder.delivery, prefs),
      momentLabel: formatReminderMoment(moment, now),
      sortAt: reminder.isNotice ? moment : reminder.scheduledAt,
      reminder: reminder,
    );
  }

  ReminderListItem _itemFromRule(
    AttentionRule rule,
    AttentionRuleService rules,
    ReminderPreferences? prefs,
    DateTime now,
  ) {
    final event = _latestPendingEvent(rules.pendingEvents, rule.id);
    final state = rules.stateFor(rule.id);
    final fired = event != null || state.phase == AttentionPhase.fired;
    final itemState = !rule.enabled
        ? ReminderItemState.done
        : fired
        ? ReminderItemState.awaiting
        : state.phase == AttentionPhase.acknowledged
        ? ReminderItemState.done
        : ReminderItemState.persistent;
    final moment = event?.firedAt ?? state.lastFiredAt;
    final stale = rules.isRuleStale(rule.id);
    final threshold = _formatNumber(rule.threshold);
    final trigger = event != null
        ? '${event.metric.label} ${rule.comparatorLabel} $threshold${event.metric.unit}'
        : '${rule.metricId} ${rule.comparatorLabel} $threshold';
    final delivery =
        rule.delivery?.label ??
        (prefs == null ? '默认' : '默认·${prefs.defaultDelivery.label}');
    return ReminderListItem(
      key: 'rule:${rule.id}',
      kind: ReminderItemKind.condition,
      state: itemState,
      title: event?.message ?? '条件提醒：${rule.metricId}',
      sourceRaw: ReminderSourceCatalog.condition,
      sourceLabel: ReminderSourceCatalog.resolve(
        ReminderSourceCatalog.condition,
      ).label,
      scopeLabel: _scopeLabel(rule.runOn),
      triggerLabel: !rule.enabled
          ? '已停用'
          : stale
          ? '$trigger · 观察中断'
          : trigger,
      deliveryLabel: delivery,
      momentLabel: moment == null ? '—' : formatReminderMoment(moment, now),
      sortAt: moment,
      stale: stale,
      event: event,
      rule: rule,
    );
  }

  AttentionEvent? _latestPendingEvent(
    List<AttentionEvent> events,
    String ruleId,
  ) {
    AttentionEvent? latest;
    for (final event in events) {
      if (event.rule.id != ruleId) {
        continue;
      }
      if (latest == null || event.firedAt.isAfter(latest.firedAt)) {
        latest = event;
      }
    }
    return latest;
  }

  List<ReminderSourceInfo> _sourceOptions(List<ReminderListItem> items) {
    final ids = <String>{};
    for (final item in items) {
      ids.add(item.sourceRaw);
    }
    // 当前筛选的来源可能因为没有条目而不再出现；保留它，避免下拉框的
    // value 不在 items 里触发断言。
    if (_sourceFilter.isNotEmpty) {
      ids.add(_sourceFilter);
    }
    final sources =
        ids
            .where((value) => value.isNotEmpty)
            .map(ReminderSourceCatalog.resolve)
            .toList()
          ..sort(ReminderSourceCatalog.compare);
    return sources;
  }

  ({int all, int awaiting, int upcoming, int done}) _counts(
    List<ReminderListItem> items,
  ) {
    var awaiting = 0;
    var upcoming = 0;
    var done = 0;
    for (final item in items) {
      switch (item.state) {
        case ReminderItemState.awaiting:
          awaiting++;
        case ReminderItemState.upcoming:
        case ReminderItemState.persistent:
          upcoming++;
        case ReminderItemState.done:
          done++;
      }
    }
    return (
      all: items.length,
      awaiting: awaiting,
      upcoming: upcoming,
      done: done,
    );
  }

  bool _matchesStatus(ReminderListItem item) {
    return switch (_statusFilter) {
      ReminderStatusFilter.all => true,
      ReminderStatusFilter.awaiting => item.state == ReminderItemState.awaiting,
      ReminderStatusFilter.upcoming =>
        item.state == ReminderItemState.upcoming ||
            item.state == ReminderItemState.persistent,
      ReminderStatusFilter.done => item.state == ReminderItemState.done,
    };
  }

  bool _matchesSource(ReminderListItem item) {
    return _sourceFilter.isEmpty || item.sourceRaw == _sourceFilter;
  }

  bool _matchesSearch(ReminderListItem item) {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) {
      return true;
    }
    return item.title.toLowerCase().contains(query) ||
        item.detail.toLowerCase().contains(query) ||
        item.sourceLabel.toLowerCase().contains(query) ||
        item.triggerLabel.toLowerCase().contains(query);
  }

  List<(String, List<ReminderListItem>)> _groupUpcoming(
    List<ReminderListItem> items,
    DateTime now,
  ) {
    final groups = <String, List<ReminderListItem>>{
      '今天': <ReminderListItem>[],
      '明天': <ReminderListItem>[],
      '本周': <ReminderListItem>[],
      '更远': <ReminderListItem>[],
    };
    for (final item in items) {
      final at = item.sortAt;
      final key = at == null ? '更远' : _dayGroup(at, now);
      groups[key]!.add(item);
    }
    return <(String, List<ReminderListItem>)>[
      for (final entry in groups.entries)
        if (entry.value.isNotEmpty) (entry.key, entry.value),
    ];
  }

  String _dayGroup(DateTime at, DateTime now) {
    final days = DateTime(
      at.year,
      at.month,
      at.day,
    ).difference(DateTime(now.year, now.month, now.day)).inDays;
    if (days <= 0) {
      return '今天';
    }
    if (days == 1) {
      return '明天';
    }
    if (days < 7) {
      return '本周';
    }
    return '更远';
  }

  static int _descBySortAt(ReminderListItem a, ReminderListItem b) {
    final left = a.sortAt;
    final right = b.sortAt;
    if (left == null && right == null) {
      return 0;
    }
    if (left == null) {
      return 1;
    }
    if (right == null) {
      return -1;
    }
    return right.compareTo(left);
  }

  static int _ascBySortAt(ReminderListItem a, ReminderListItem b) {
    final left = a.sortAt;
    final right = b.sortAt;
    if (left == null && right == null) {
      return 0;
    }
    if (left == null) {
      return 1;
    }
    if (right == null) {
      return -1;
    }
    return left.compareTo(right);
  }

  static String _deliveryLabel(
    ReminderDelivery? delivery,
    ReminderPreferences? prefs,
  ) {
    final explicit = reminderDeliveryLabel(delivery);
    if (explicit != null) {
      return explicit;
    }
    return prefs == null ? '默认' : '默认·${prefs.defaultDelivery.label}';
  }

  static String _scopeLabel(RunOn? runOn) {
    if (runOn == null) {
      return '未限制';
    }
    return runOn.isAll ? '所有设备' : '指定设备';
  }

  static String _formatNumber(num value) {
    if (value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return value.toString();
  }
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({
    required this.statusFilter,
    required this.counts,
    required this.search,
    required this.onStatusChanged,
    required this.onSearchChanged,
  });

  final ReminderStatusFilter statusFilter;
  final ({int all, int awaiting, int upcoming, int done}) counts;
  final TextEditingController search;
  final ValueChanged<ReminderStatusFilter> onStatusChanged;
  final ValueChanged<String> onSearchChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedButton<ReminderStatusFilter>(
            segments: <ButtonSegment<ReminderStatusFilter>>[
              ButtonSegment<ReminderStatusFilter>(
                value: ReminderStatusFilter.all,
                label: Text('全部 ${counts.all}'),
              ),
              ButtonSegment<ReminderStatusFilter>(
                value: ReminderStatusFilter.awaiting,
                label: Text('待确认 ${counts.awaiting}'),
              ),
              ButtonSegment<ReminderStatusFilter>(
                value: ReminderStatusFilter.upcoming,
                label: Text('未来 ${counts.upcoming}'),
              ),
              ButtonSegment<ReminderStatusFilter>(
                value: ReminderStatusFilter.done,
                label: Text('已完成 ${counts.done}'),
              ),
            ],
            selected: <ReminderStatusFilter>{statusFilter},
            showSelectedIcon: false,
            onSelectionChanged: (selection) => onStatusChanged(selection.first),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: search,
          onChanged: onSearchChanged,
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
            hintText: '搜索提醒内容',
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadii.sm),
            ),
          ),
        ),
      ],
    );
  }
}

/// 左侧来源栏：按「我 → 内置模块 → 本机工具 → 外部应用」分组，带条数。
class _SourceRail extends StatelessWidget {
  const _SourceRail({
    required this.sources,
    required this.selected,
    required this.totalCount,
    required this.countFor,
    required this.onSelect,
  });

  final List<ReminderSourceInfo> sources;
  final String selected;
  final int totalCount;
  final int Function(String) countFor;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final children = <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppSpacing.xs,
          AppSpacing.sm,
          AppSpacing.sm,
        ),
        child: Text(
          '来源',
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            fontWeight: FontWeight.w600,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
      _railTile(
        context,
        id: '',
        label: '全部来源',
        icon: Icons.inbox_outlined,
        count: totalCount,
      ),
    ];
    ReminderSourceGroup? current;
    for (final info in sources) {
      if (current != info.group) {
        current = info.group;
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm,
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.xs,
            ),
            child: Text(
              info.group.label,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        );
      }
      children.add(
        _railTile(
          context,
          id: info.id,
          label: info.displayLabel,
          icon: info.icon,
          count: countFor(info.id),
        ),
      );
    }
    return Card(
      margin: EdgeInsets.zero,
      child: ListView(
        padding: const EdgeInsets.all(AppSpacing.sm),
        children: children,
      ),
    );
  }

  Widget _railTile(
    BuildContext context, {
    required String id,
    required String label,
    required IconData icon,
    required int count,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final active = selected == id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: active
            ? scheme.primary.withValues(alpha: 0.1)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadii.sm),
        child: InkWell(
          onTap: () => onSelect(id),
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.sm,
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: active ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      color: active ? scheme.primary : scheme.onSurface,
                    ),
                  ),
                ),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
