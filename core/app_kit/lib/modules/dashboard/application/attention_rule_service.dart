import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:dobuilder_module_core/dobuilder_module_core.dart'
    show ReminderRuleRepository;
import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';

import '../data/attention_rule_store.dart';
import '../domain/attention_event.dart';
import '../domain/attention_rule.dart';
import '../domain/dashboard_snapshot.dart';

/// 条件提醒规则的评估与状态机。
///
/// 服务只消费大盘快照；触发后产出 [AttentionEvent]，由投递层决定 toast 还是
/// 确认弹窗。规则定义、运行状态与待确认事件统一经 [AttentionRuleStore] 落盘。
class AttentionRuleService extends ChangeNotifier {
  AttentionRuleService({
    required this.store,
    this.ruleRepository,
    this.maxMetricAge,
    DateTime Function()? clock,
    this.deviceId,
  }) : _clock = clock ?? DateTime.now;

  final AttentionRuleStore store;

  /// 规则定义的存储；为空时退回旧行为（定义仍写在 AttentionRuleStore）。
  final ReminderRuleRepository? ruleRepository;

  /// 指标新鲜度上限；为空表示不检查（旧行为）。
  ///
  /// 由组合根按大盘刷新间隔计算，数据源停更超过该时长时规则不触发，
  /// 界面显示「观察中断」。
  final Duration Function()? maxMetricAge;
  final DateTime Function() _clock;

  /// 规则最近一次看到的指标时间；用于按需判断观察是否中断。
  final Map<String, DateTime> _metricUpdatedAt = <String, DateTime>{};

  /// 本机设备标识（`dev_<hex>`）；用于新建规则默认绑定与评估前的范围判定。
  /// 为空时带 `one` 范围的规则在本机不触发，`all` 与未设置范围的照旧。
  final String? deviceId;

  List<AttentionRule> _rules = const [];
  Map<String, AttentionRuleState> _states = const {};
  List<AttentionEvent> _pendingEvents = const [];
  Future<void> _writeQueue = Future<void>.value();
  void Function(AttentionEvent event)? _onEvent;

  bool _loaded = false;

  bool get loaded => _loaded;

  List<AttentionRule> get rules => List.unmodifiable(_rules);

  Map<String, AttentionRuleState> get states => Map.unmodifiable(_states);

  List<AttentionEvent> get pendingEvents => List.unmodifiable(_pendingEvents);

  AttentionRuleState stateFor(String ruleId) =>
      _states[ruleId] ?? const AttentionRuleState();

  /// 这条规则引用的指标是否已经超过新鲜度上限。
  ///
  /// 只按需计算，不额外起定时器；进入页面或快照变化时读取即可。
  bool isRuleStale(String ruleId) {
    final limit = maxMetricAge?.call();
    final updatedAt = _metricUpdatedAt[ruleId];
    if (limit == null || updatedAt == null) {
      return false;
    }
    return _clock().difference(updatedAt) > limit;
  }

  /// 指标最近一次更新时间；没有采到过指标时为空。
  DateTime? metricUpdatedAtFor(String ruleId) => _metricUpdatedAt[ruleId];

  AttentionRule? ruleFor(String ruleId) {
    for (final rule in _rules) {
      if (rule.id == ruleId) {
        return rule;
      }
    }
    return null;
  }

  /// 由组合根注入触发回调；通常是 [AttentionDelivery.enqueue]。
  void setEventSink(void Function(AttentionEvent event)? sink) {
    _onEvent = sink;
  }

  Future<void> load({Iterable<String>? validMetricIds}) async {
    final document = await store.load();
    final repository = ruleRepository;
    final legacyRules = document.rules;
    var definitions = document.rules;
    if (repository != null) {
      final stored = await repository.load();
      final byId = <String, AttentionRule>{
        for (final rule in stored) rule.id: rule,
      };
      // 一次性迁移：旧 dashboard_rules.json 里的定义并入提醒内核；已存在
      // 同 id 的不覆盖，避免同步回来的新定义被旧文件顶掉。
      for (final legacy in legacyRules) {
        if (byId.containsKey(legacy.id)) {
          continue;
        }
        await repository.upsert(legacy);
        byId[legacy.id] = legacy;
      }
      definitions = byId.values.toList();
    }
    final allowed = validMetricIds?.toSet();
    final rules = <AttentionRule>[
      for (final rule in definitions)
        if (allowed == null || allowed.contains(rule.metricId)) rule,
    ];
    final ruleIds = {for (final rule in rules) rule.id};
    _metricUpdatedAt.removeWhere((id, _) => !ruleIds.contains(id));
    _rules = List.unmodifiable(rules);
    _states = Map.unmodifiable({
      for (final entry in document.states.entries)
        if (ruleIds.contains(entry.key)) entry.key: entry.value,
    });
    _pendingEvents = List.unmodifiable([
      for (final event in document.pendingEvents)
        if (ruleIds.contains(event.rule.id)) event,
    ]);
    _loaded = true;
    notifyListeners();
    // 定义已迁到提醒内核后，把旧文件里的副本清空，避免下次重复迁移。
    if (repository != null && document.rules.isNotEmpty) {
      await _persist();
    }
  }

  Future<void> updateDirectory(
    Directory directory, {
    Iterable<String>? validMetricIds,
  }) async {
    await store.setDirectory(directory);
    await ruleRepository?.setDirectory(directory);
    await load(validMetricIds: validMetricIds);
  }

  /// 每次快照变化都调用：命中只触发一次，条件回落后重新武装。
  void evaluate(DashboardSnapshot snapshot) {
    if (!_loaded) {
      return;
    }
    var changed = false;
    final states = Map<String, AttentionRuleState>.of(_states);
    final events = List<AttentionEvent>.of(_pendingEvents);
    final now = _clock();
    final staleAfter = maxMetricAge?.call();

    for (final rule in _rules) {
      if (!rule.enabled) {
        continue;
      }
      // 触发范围不归本机的规则跳过：不触发、不改状态、不补跑。
      if (!rule.matchesDevice(deviceId)) {
        continue;
      }
      final metric = snapshot.metrics[rule.metricId];
      // 指标还没采到时保持原状态：启动瞬间的数据缺口不能当作「条件回落」，
      // 否则未确认提醒恢复后会在第一次刷新时重复触发。
      if (metric == null || metric.value == null) {
        continue;
      }
      _metricUpdatedAt[rule.id] = metric.updatedAt;
      // 数据源停更时不能拿旧值判定，也不能当作条件回落重新武装。
      if (staleAfter != null && now.difference(metric.updatedAt) > staleAfter) {
        continue;
      }
      final matched = rule.matches(metric.value);
      final state = states[rule.id] ?? const AttentionRuleState();

      if (matched) {
        if (state.phase == AttentionPhase.armed) {
          states[rule.id] = state.copyWith(
            phase: AttentionPhase.fired,
            lastFiredAt: now,
          );
          final event = AttentionEvent(
            id: '${rule.id}@${now.microsecondsSinceEpoch}',
            rule: rule,
            panelTitle: _panelTitle(snapshot, rule),
            metric: metric,
            firedAt: now,
          );
          events.add(event);
          changed = true;
          _onEvent?.call(event);
        }
        continue;
      }

      if (state.phase != AttentionPhase.armed) {
        states[rule.id] = state.copyWith(phase: AttentionPhase.armed);
        changed = true;
      }
    }

    if (!changed) {
      return;
    }
    _states = Map.unmodifiable(states);
    _pendingEvents = List.unmodifiable(events);
    notifyListeners();
    unawaited(_persist());
  }

  String _panelTitle(DashboardSnapshot snapshot, AttentionRule rule) {
    for (final panel in snapshot.panels) {
      if (panel.id == rule.panelId) {
        return panel.title;
      }
    }
    return rule.panelId;
  }

  Future<void> upsertRule(AttentionRule rule) async {
    // 新建 / 编辑时未指定触发范围：默认绑定创建它的这台设备。
    final local = deviceId?.trim() ?? '';
    final normalized = rule.runOn == null && local.isNotEmpty
        ? rule.copyWith(runOn: RunOn.one(local))
        : rule;
    await ruleRepository?.upsert(normalized);
    final rules = List<AttentionRule>.of(_rules);
    final index = rules.indexWhere((item) => item.id == normalized.id);
    if (index >= 0) {
      rules[index] = normalized;
    } else {
      rules.add(normalized);
    }
    _rules = List.unmodifiable(rules);
    // 修改条件视为新规则：清掉旧状态，下一次快照会重新判定。
    _states = Map.unmodifiable({
      ..._states,
      rule.id: const AttentionRuleState(),
    });
    _pendingEvents = List.unmodifiable([
      for (final event in _pendingEvents)
        if (event.rule.id != rule.id) event,
    ]);
    notifyListeners();
    await _persist();
  }

  Future<void> removeRule(String ruleId) async {
    await ruleRepository?.remove(ruleId);
    _metricUpdatedAt.remove(ruleId);
    _rules = List.unmodifiable([
      for (final rule in _rules)
        if (rule.id != ruleId) rule,
    ]);
    final states = Map<String, AttentionRuleState>.of(_states)..remove(ruleId);
    _states = Map.unmodifiable(states);
    _pendingEvents = List.unmodifiable([
      for (final event in _pendingEvents)
        if (event.rule.id != ruleId) event,
    ]);
    notifyListeners();
    await _persist();
  }

  /// 用户确认或手动复位：当前条件即使仍成立也不再触发，直到回落后再武装。
  Future<void> acknowledgeRule(String ruleId, {String? eventId}) async {
    final state = stateFor(ruleId);
    final now = _clock();
    _states = Map.unmodifiable({
      ..._states,
      ruleId: state.copyWith(
        phase: AttentionPhase.acknowledged,
        acknowledgedAt: now,
      ),
    });
    _pendingEvents = List.unmodifiable([
      for (final event in _pendingEvents)
        if (event.id != eventId && event.rule.id != ruleId) event,
    ]);
    notifyListeners();
    await _persist();
  }

  Future<void> acknowledgeEvent(String eventId) async {
    for (final event in _pendingEvents) {
      if (event.id == eventId) {
        await acknowledgeRule(event.rule.id, eventId: eventId);
        return;
      }
    }
  }

  /// toast 已展示：只记录送达时间，不改变 fired 状态机的防重复语义。
  Future<void> markDelivered(String ruleId) async {
    if (!_states.containsKey(ruleId)) {
      return;
    }
    _states = Map.unmodifiable({
      ..._states,
      ruleId: stateFor(ruleId).copyWith(deliveredAt: _clock()),
    });
    notifyListeners();
    await _persist();
  }

  /// 等待所有落盘写入完成；测试与退出前使用。
  /// 账号同步把远端合并后的规则集合落盘后调用：替换内存规则并清理已删除
  /// 规则的状态 / 待确认事件，再落盘一次保证与本地文件一致。
  Future<void> applySyncedRules(List<AttentionRule> rules) async {
    final repository = ruleRepository;
    if (repository != null) {
      // 定义已经随 reminders.json 同步；这里只重新读取，不再写旧规则文件。
      await reloadFromReminders();
      return;
    }
    final ids = {for (final rule in rules) rule.id};
    _metricUpdatedAt.removeWhere((id, _) => !ids.contains(id));
    _rules = List.unmodifiable(rules);
    _states = Map.unmodifiable({
      for (final entry in _states.entries)
        if (ids.contains(entry.key)) entry.key: entry.value,
    });
    _pendingEvents = List.unmodifiable([
      for (final event in _pendingEvents)
        if (ids.contains(event.rule.id)) event,
    ]);
    notifyListeners();
    await _persist();
  }

  /// 提醒同步落盘后重新读取条件规则定义；运行态按 id 保留。
  Future<void> reloadFromReminders() async {
    final repository = ruleRepository;
    if (repository == null) {
      return;
    }
    final rules = await repository.load();
    final ids = {for (final rule in rules) rule.id};
    _metricUpdatedAt.removeWhere((id, _) => !ids.contains(id));
    _rules = List.unmodifiable(rules);
    _states = Map.unmodifiable({
      for (final entry in _states.entries)
        if (ids.contains(entry.key)) entry.key: entry.value,
    });
    _pendingEvents = List.unmodifiable([
      for (final event in _pendingEvents)
        if (ids.contains(event.rule.id)) event,
    ]);
    notifyListeners();
    await _persist();
  }

  Future<void> flush() => _writeQueue;

  Future<void> _persist() {
    final document = AttentionRuleDocument(
      rules: ruleRepository == null ? _rules : const <AttentionRule>[],
      states: _states,
      pendingEvents: _pendingEvents,
    );
    final pending = _writeQueue.then((_) => store.save(document));
    _writeQueue = pending.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        // save 内部已写 ERROR 日志；这里只保证后续写入还能继续排队。
      },
    );
    return pending;
  }
}
