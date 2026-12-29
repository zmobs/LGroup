import 'dart:async';

import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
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

/// 提醒中心：以邮件收件箱式列表集中管理到点提醒、事件通知与条件提醒。
///
/// 顶部只保留「待确认 / 未来 / 已完成」三个状态页签与搜索；默认落在「未来」
/// 并按时间分组，已完成只在「已完成」页签里出现。条件规则与普通提醒混排，
/// 编辑仍复用原有的提醒/规则编辑器。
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

  /// 0 = 未来提醒（默认），1 = 待确认。托盘/横幅入口用这个值定位。
  final int initialTab;

  @override
  State<ReminderCenterPage> createState() => _ReminderCenterPageState();
}

class _ReminderCenterPageState extends State<ReminderCenterPage> {
  final TextEditingController _search = TextEditingController();
  ReminderStatusFilter _statusFilter = ReminderStatusFilter.upcoming;

  /// 发信人筛选：空字符串表示全部，否则对应 [ReminderSenderInfo.id]。
  String _senderFilter = '';

  @override
  void initState() {
    super.initState();
    _statusFilter = _filterForTab(widget.initialTab);
  }

  @override
  void didUpdateWidget(ReminderCenterPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab) {
      setState(() {
        _statusFilter = _filterForTab(widget.initialTab);
      });
    }
  }

  static ReminderStatusFilter _filterForTab(int tab) {
    return tab == 1
        ? ReminderStatusFilter.awaiting
        : ReminderStatusFilter.upcoming;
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
            title: '信息',
            subtitle: '集中管理信息：默认看未来安排，到点的留在待确认，处理完进入已完成。',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (delivery != null)
                  IconButton(
                    tooltip: '默认投递方式',
                    onPressed: () => unawaited(_openDeliverySettings(delivery)),
                    icon: const Icon(Icons.tune_rounded, size: 20),
                  ),
                if (reminders != null) ...[
                  const SizedBox(width: AppSpacing.xs),
                  FilledButton.icon(
                    onPressed: () => unawaited(_newReminder(reminders)),
                    icon: const Icon(Icons.add_alarm_rounded, size: 18),
                    label: const Text('新建信息'),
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
    final senders = _senderOptions(items);
    final senderCounts = <String, int>{};
    for (final item in items) {
      senderCounts[item.sender.id] = (senderCounts[item.sender.id] ?? 0) + 1;
    }
    final effectiveSender = senders.any((sender) => sender.id == _senderFilter)
        ? _senderFilter
        : '';
    final visible = items
        .where(_matchesStatus)
        .where((item) => _matchesSender(item, effectiveSender))
        .where(_matchesSearch)
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _FilterBar(
          statusFilter: _statusFilter,
          counts: _counts(items),
          senders: senders,
          senderCounts: senderCounts,
          senderFilter: effectiveSender,
          search: _search,
          onStatusChanged: (value) => setState(() => _statusFilter = value),
          onSenderChanged: (value) => setState(() => _senderFilter = value),
          onSearchChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: AppSpacing.sm),
        Expanded(child: _buildList(visible, now)),
      ],
    );
  }

  Widget _buildList(List<ReminderListItem> visible, DateTime now) {
    if (visible.isEmpty) {
      return _emptyState();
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

    final children = <Widget>[];
    switch (_statusFilter) {
      case ReminderStatusFilter.awaiting:
        children.addAll(awaiting.map(_buildRow));
      case ReminderStatusFilter.upcoming:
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
      case ReminderStatusFilter.done:
        children.addAll(done.map(_buildRow));
    }
    return ListView(children: children);
  }

  Widget _emptyState() {
    if (_search.text.trim().isNotEmpty) {
      return const EmptyState(
        icon: Icons.search_off_rounded,
        title: '没有找到匹配的信息',
        message: '换个关键词试试，或清空搜索框。',
      );
    }
    return switch (_statusFilter) {
      ReminderStatusFilter.awaiting => const EmptyState(
        icon: Icons.notifications_none_rounded,
        title: '没有待确认的信息',
        message: '到点或触发的信息会先出现在这里。',
      ),
      ReminderStatusFilter.upcoming => const EmptyState(
        icon: Icons.event_available_outlined,
        title: '暂无未来信息',
        message: '点右上角「新建信息」安排一条。',
      ),
      ReminderStatusFilter.done => const EmptyState(
        icon: Icons.history_rounded,
        title: '还没有已完成信息',
        message: '处理完的信息会归档到这里。',
      ),
    };
  }

  Widget _buildRow(ReminderListItem item) {
    return ReminderRow(
      key: ValueKey(item.key),
      item: item,
      onTap: () => unawaited(_openItem(item)),
      onSenderTap: () => unawaited(_openSender(item.sender)),
      primaryLabel: _primaryLabel(item),
      onPrimaryAction: item.needsAction
          ? () => unawaited(_primaryAction(item))
          : null,
    );
  }

  Future<void> _openSender(ReminderSenderInfo sender) async {
    final delivery = widget.delivery;
    final related = _buildItems(DateTime.now())
        .where((item) => item.sender.id == sender.id)
        .toList();
    final times = <DateTime>[
      for (final item in related)
        if (item.sortAt != null) item.sortAt!,
    ]..sort();
    final awaiting = related
        .where((item) => item.state == ReminderItemState.awaiting)
        .length;
    final first = times.isEmpty ? null : times.first;
    final last = times.isEmpty ? null : times.last;
    var muted = delivery?.preferences.isSenderMuted(sender.id) ?? false;
    final unsupported = delivery == null;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Row(
            children: [
              Icon(
                sender.icon,
                size: 20,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  sender.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (sender.verified) ...[
                const SizedBox(width: 4),
                Icon(
                  Icons.verified_rounded,
                  size: 18,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ],
            ],
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SenderDetailLine(label: '身份', value: sender.kindLabel),
                _SenderDetailLine(label: '标识', value: sender.id),
                if (sender.sourceLabel != null)
                  _SenderDetailLine(label: '来源', value: sender.sourceLabel!),
                _SenderDetailLine(
                  label: '信息',
                  value: '共 ${related.length} 条（待确认 $awaiting）',
                ),
                if (first != null)
                  _SenderDetailLine(
                    label: '首次',
                    value: formatReminderMoment(first, DateTime.now()),
                  ),
                if (last != null)
                  _SenderDetailLine(
                    label: '最近',
                    value: formatReminderMoment(last, DateTime.now()),
                  ),
                const SizedBox(height: AppSpacing.sm),
                SwitchListTile(
                  value: muted,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('静音此发信人'),
                  subtitle: Text(
                    unsupported
                        ? '当前不可用：提醒投递服务未接入。'
                        : '静音后仍保留在列表里，但不再写托盘、发系统通知或播提示音。',
                  ),
                  onChanged: unsupported
                      ? null
                      : (value) async {
                          final preferences = delivery.preferences;
                          final next = Set<String>.from(
                            preferences.mutedSenderIds,
                          );
                          if (value) {
                            next.add(sender.id);
                          } else {
                            next.remove(sender.id);
                          }
                          await delivery.setPreferences(
                            preferences.copyWith(mutedSenderIds: next),
                          );
                          if (!context.mounted) {
                            return;
                          }
                          setDialogState(() => muted = value);
                        },
                ),
              ],
            ),
          ),
          actions: [
            if (!sender.id.startsWith('__'))
              TextButton(
                onPressed: () {
                  setState(() => _senderFilter = sender.id);
                  Navigator.of(dialogContext).pop();
                },
                child: const Text('只看该发信人'),
              ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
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
    final sender = ReminderSenderCatalog.resolve(
      reminder.sender,
      reminder.source,
    );
    return ReminderListItem(
      key: 'reminder:${reminder.id}',
      kind: reminder.isNotice
          ? ReminderItemKind.notice
          : ReminderItemKind.timer,
      state: state,
      title: reminder.message,
      detail: reminder.isNotice ? reminder.body : '',
      sender: sender,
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
      senderMuted: prefs?.isSenderMuted(sender.id) ?? false,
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
    final sender = ReminderSenderCatalog.fromSource(
      ReminderSourceCatalog.condition,
    );
    return ReminderListItem(
      key: 'rule:${rule.id}',
      kind: ReminderItemKind.condition,
      state: itemState,
      title: event?.message ?? '条件提醒：${rule.metricId}',
      sender: sender,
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
      senderMuted: prefs?.isSenderMuted(sender.id) ?? false,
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

  ({int awaiting, int upcoming, int done}) _counts(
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
    return (awaiting: awaiting, upcoming: upcoming, done: done);
  }

  bool _matchesStatus(ReminderListItem item) {
    return switch (_statusFilter) {
      ReminderStatusFilter.awaiting => item.state == ReminderItemState.awaiting,
      ReminderStatusFilter.upcoming =>
        item.state == ReminderItemState.upcoming ||
            item.state == ReminderItemState.persistent,
      ReminderStatusFilter.done => item.state == ReminderItemState.done,
    };
  }

  bool _matchesSender(ReminderListItem item, String filter) {
    if (filter.isEmpty) {
      return true;
    }
    return item.sender.id == filter;
  }

  List<ReminderSenderInfo> _senderOptions(List<ReminderListItem> items) {
    final byId = <String, ReminderSenderInfo>{};
    for (final item in items) {
      byId.putIfAbsent(item.sender.id, () => item.sender);
    }
    final list = byId.values.toList();
    list.sort((a, b) {
      final byKind = a.kind.index.compareTo(b.kind.index);
      return byKind != 0 ? byKind : a.name.compareTo(b.name);
    });
    return list;
  }

  bool _matchesSearch(ReminderListItem item) {
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) {
      return true;
    }
    return item.title.toLowerCase().contains(query) ||
        item.detail.toLowerCase().contains(query) ||
        item.sender.name.toLowerCase().contains(query) ||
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
    required this.senders,
    required this.senderCounts,
    required this.senderFilter,
    required this.search,
    required this.onStatusChanged,
    required this.onSenderChanged,
    required this.onSearchChanged,
  });

  final ReminderStatusFilter statusFilter;
  final ({int awaiting, int upcoming, int done}) counts;
  final List<ReminderSenderInfo> senders;
  final Map<String, int> senderCounts;
  final String senderFilter;
  final TextEditingController search;
  final ValueChanged<ReminderStatusFilter> onStatusChanged;
  final ValueChanged<String> onSenderChanged;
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
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: search,
                onChanged: onSearchChanged,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                  hintText: '搜索发信人或信息内容',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            SizedBox(
              width: 168,
              child: InputDecorator(
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(
                    Icons.person_search_outlined,
                    size: 18,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                  ),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: senderFilter,
                    isDense: true,
                    isExpanded: true,
                    items: <DropdownMenuItem<String>>[
                      const DropdownMenuItem<String>(
                        value: '',
                        child: Text('全部发信人'),
                      ),
                      for (final sender in senders)
                        DropdownMenuItem<String>(
                          value: sender.id,
                          child: Text(
                            '${sender.displayName} (${senderCounts[sender.id] ?? 0})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) => onSenderChanged(value ?? ''),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 发信人详情里的一行「标签：值」。
class _SenderDetailLine extends StatelessWidget {
  const _SenderDetailLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 52,
            child: Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
