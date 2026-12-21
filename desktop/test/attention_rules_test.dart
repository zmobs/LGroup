import 'dart:io';

import 'package:dobuilder_app_kit/modules/dashboard/application/attention_delivery.dart';
import 'package:dobuilder_app_kit/modules/dashboard/application/attention_rule_service.dart';
import 'package:dobuilder_app_kit/modules/dashboard/data/attention_rule_store.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/attention_event.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/attention_rule.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_metric.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:dobuilder_app_kit/modules/dashboard/domain/dashboard_snapshot.dart';
import 'package:dobuilder_module_core/dobuilder_module_core.dart'
    show ReminderRuleRepository;
import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';
import 'package:path/path.dart' as p;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

AttentionRule _rule({
  String id = 'rule-1',
  String metricId = 'panel.value',
  AttentionComparator comparator = AttentionComparator.gte,
  num threshold = 80,
  AttentionDeliveryKind delivery = AttentionDeliveryKind.confirm,
  bool enabled = true,
}) {
  return AttentionRule(
    id: id,
    panelId: 'panel',
    metricId: metricId,
    comparator: comparator,
    threshold: threshold,
    delivery: delivery,
    enabled: enabled,
  );
}

DashboardMetric _metric(num? value, {DateTime? updatedAt}) {
  return DashboardMetric(
    id: 'panel.value',
    label: '使用率',
    value: value,
    unit: '%',
    updatedAt: updatedAt ?? DateTime(2026, 12, 11, 10),
  );
}

DashboardSnapshot _snapshot(num? value, {DateTime? updatedAt}) {
  return DashboardSnapshot(
    panels: const [
      DashboardPanel(id: 'panel', title: '面板', icon: Icons.circle_outlined),
    ],
    homePanels: const [],
    metrics: {'panel.value': _metric(value, updatedAt: updatedAt)},
  );
}

void main() {
  late Directory directory;
  late AttentionRuleStore store;
  final services = <AttentionRuleService>[];

  /// 统一登记创建的 service：规则异步落盘，tearDown 里必须先 flush 再删目录，
  /// 否则写入会落到已删除的路径，把下一个用例带崩。
  AttentionRuleService createService() {
    final service = AttentionRuleService(store: store);
    services.add(service);
    return service;
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('attention_rules_');
    store = AttentionRuleStore(directory);
  });

  tearDown(() async {
    for (final service in services) {
      await service.flush();
    }
    services.clear();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('条件规则按 runOn 判定，新建默认绑定本机设备', () async {
    final service = AttentionRuleService(store: store, deviceId: 'dev_local');
    services.add(service);
    await service.load();
    final events = <AttentionEvent>[];
    service.setEventSink(events.add);

    await service.upsertRule(
      _rule().copyWith(runOn: const RunOn.one('dev_other')),
    );
    service.evaluate(_snapshot(90));
    expect(events, isEmpty);
    expect(service.stateFor('rule-1').phase, AttentionPhase.armed);

    await service.upsertRule(_rule(id: 'rule-2'));
    expect(service.ruleFor('rule-2')?.runOn, const RunOn.one('dev_local'));

    await service.upsertRule(
      _rule(id: 'rule-3').copyWith(runOn: const RunOn.all()),
    );
    service.evaluate(_snapshot(90));
    expect(
      events.map((event) => event.rule.id),
      containsAll(['rule-2', 'rule-3']),
    );
    expect(events.any((event) => event.rule.id == 'rule-1'), isFalse);

    // 落盘再读回，runOn 仍保留。
    final reloaded = AttentionRuleService(store: store, deviceId: 'dev_local');
    services.add(reloaded);
    await reloaded.load();
    expect(reloaded.ruleFor('rule-3')?.runOn, const RunOn.all());
    expect(reloaded.ruleFor('rule-2')?.runOn, const RunOn.one('dev_local'));
  });

  test('比较符边界与非数值指标', () {
    expect(_rule().matches(80), isTrue);
    expect(_rule().matches(79.9), isFalse);
    expect(_rule(comparator: AttentionComparator.gt).matches(80), isFalse);
    expect(_rule(comparator: AttentionComparator.lt).matches(79), isTrue);
    expect(_rule(comparator: AttentionComparator.lte).matches(80), isTrue);
    expect(_rule().matches(null), isFalse);
  });

  test('触发一次、复位后不重复、回落后重新武装', () async {
    final service = createService();
    await service.load();
    await service.upsertRule(_rule());
    final events = <AttentionEvent>[];
    service.setEventSink(events.add);

    service.evaluate(_snapshot(85));
    service.evaluate(_snapshot(90));
    expect(events, hasLength(1));
    expect(service.stateFor('rule-1').phase, AttentionPhase.fired);

    await service.acknowledgeEvent(events.single.id);
    service.evaluate(_snapshot(95));
    expect(events, hasLength(1), reason: '确认后条件仍成立不能再次触发');
    expect(service.stateFor('rule-1').phase, AttentionPhase.acknowledged);

    service.evaluate(_snapshot(70));
    expect(service.stateFor('rule-1').phase, AttentionPhase.armed);
    service.evaluate(_snapshot(81));
    expect(events, hasLength(2));
  });

  test('启动瞬间指标缺失不视为回落，恢复后不会重复触发', () async {
    final service = createService();
    await service.load();
    await service.upsertRule(_rule());
    final events = <AttentionEvent>[];
    service.setEventSink(events.add);

    service.evaluate(_snapshot(90));
    expect(events, hasLength(1));
    service.evaluate(const DashboardSnapshot(panels: [], homePanels: []));
    expect(service.stateFor('rule-1').phase, AttentionPhase.fired);
    service.evaluate(_snapshot(95));
    expect(events, hasLength(1));
  });

  test('禁用规则不触发，删除时清理状态与待确认事件', () async {
    final service = createService();
    await service.load();
    await service.upsertRule(_rule(enabled: false));
    final events = <AttentionEvent>[];
    service.setEventSink(events.add);
    service.evaluate(_snapshot(90));
    expect(events, isEmpty);

    await service.upsertRule(_rule());
    service.evaluate(_snapshot(90));
    expect(events, hasLength(1));
    await service.removeRule('rule-1');
    expect(service.pendingEvents, isEmpty);
    expect(service.states, isEmpty);
  });

  test('规则与状态原子落盘，重启后恢复未确认事件', () async {
    final service = createService();
    await service.load();
    await service.upsertRule(_rule());
    service.evaluate(_snapshot(88));
    await service.flush();

    final reloaded = createService();
    await reloaded.load();
    expect(reloaded.rules, hasLength(1));
    expect(reloaded.stateFor('rule-1').phase, AttentionPhase.fired);
    expect(reloaded.pendingEvents, hasLength(1));
    expect(reloaded.pendingEvents.single.metric.value, 88);

    await reloaded.acknowledgeEvent(reloaded.pendingEvents.single.id);
    await reloaded.flush();
    final third = createService();
    await third.load();
    expect(third.pendingEvents, isEmpty);
    expect(third.stateFor('rule-1').phase, AttentionPhase.acknowledged);
  });

  test('文件损坏时回退空文档，不吞掉后续写入', () async {
    await store.file.writeAsString('{broken');
    final document = await store.load();
    expect(document.rules, isEmpty);
    expect(document.states, isEmpty);

    final service = createService();
    await service.load();
    await service.upsertRule(_rule());
    expect((await store.load()).rules, hasLength(1));
  });

  test('加载时清理指向不存在指标的旧规则', () async {
    await store.save(
      AttentionRuleDocument(
        rules: [
          _rule(),
          // 这条指向已下线指标的规则应当被清掉；同名同指标的重复规则测不出清理。
          _rule(id: 'rule-2', metricId: 'legacy.metric'),
        ],
      ),
    );
    final service = createService();
    await service.load(validMetricIds: {'panel.value'});
    expect(service.rules.map((rule) => rule.id), ['rule-1']);
  });

  test('确认队列按 FIFO 逐条展示，toast 不进确认队列', () async {
    final toasts = <String>[];
    final acknowledged = <String>[];
    final delivery = AttentionDelivery(
      isForeground: () => true,
      onToast: toasts.add,
      onAcknowledge: (event) async {
        acknowledged.add(event.id);
      },
    );
    final first = _event('first');
    final second = _event('second');
    delivery
      ..enqueue(_event('toast', delivery: AttentionDeliveryKind.toast))
      ..enqueue(first)
      ..enqueue(second);

    expect(toasts, hasLength(1));
    expect(delivery.pendingCount, 2);
    expect(delivery.current?.id, 'first');
    await delivery.acknowledgeCurrent();
    expect(delivery.current?.id, 'second');
    await delivery.acknowledgeCurrent();
    expect(delivery.current, isNull);
    expect(acknowledged, ['first', 'second']);
  });

  test('规则定义迁入提醒内核：旧文件清空，增删都走 reminders', () async {
    final center = ReminderCenter(
      store: ReminderStore(
        File(p.join(directory.path, 'reminders', 'reminders.json')),
      ),
    );
    final repository = ReminderRuleRepository(center);
    await store.save(
      AttentionRuleDocument(
        rules: [_rule(id: 'legacy')],
        states: const {},
        pendingEvents: const [],
      ),
    );
    final service = AttentionRuleService(
      store: store,
      ruleRepository: repository,
    );
    services.add(service);

    await service.load();
    expect(service.rules.map((rule) => rule.id), contains('legacy'));

    final conditions = await center.list(kind: ReminderKind.condition);
    expect(conditions.map((item) => item.id), contains('legacy'));
    expect(conditions.single.condition?.metricId, 'panel.value');

    // 旧文件里的定义副本被清空，避免下次重复迁移。
    final document = await store.load();
    expect(document.rules, isEmpty);

    await service.upsertRule(_rule(id: 'new-rule'));
    expect(
      (await center.list(kind: ReminderKind.condition)).map((item) => item.id),
      containsAll(['legacy', 'new-rule']),
    );

    await service.removeRule('legacy');
    expect(
      (await center.list(kind: ReminderKind.condition)).map((item) => item.id),
      isNot(contains('legacy')),
    );
  });

  test('指标超过新鲜度上限时观察中断：不触发、不回落，恢复后重新判定', () async {
    final service = AttentionRuleService(
      store: store,
      clock: () => DateTime(2026, 12, 11, 11),
      maxMetricAge: () => const Duration(minutes: 10),
    );
    services.add(service);
    await service.load();
    final events = <AttentionEvent>[];
    service.setEventSink(events.add);
    await service.upsertRule(_rule());

    // 指标停留在 30 分钟前：不触发，但状态保持 armed，不当作条件回落。
    service.evaluate(_snapshot(90, updatedAt: DateTime(2026, 12, 11, 10, 30)));
    expect(events, isEmpty);
    expect(service.isRuleStale('rule-1'), isTrue);
    expect(service.stateFor('rule-1').phase, AttentionPhase.armed);

    // 指标恢复新鲜后正常触发，观察中断解除。
    service.evaluate(_snapshot(90, updatedAt: DateTime(2026, 12, 11, 10, 55)));
    expect(events, hasLength(1));
    expect(service.isRuleStale('rule-1'), isFalse);
  });

  test('后台提醒走托盘兜底，事件仍留在待确认队列', () async {
    final tray = <String>[];
    final delivery = AttentionDelivery(
      isForeground: () => false,
      onToast: (_) => fail('后台不应该弹应用内提示'),
      onTray: (title, message) async {
        tray.add('$title：$message');
      },
    );
    delivery.enqueue(_event('background'));
    expect(tray, hasLength(1));
    expect(delivery.pendingCount, 1);
    expect(delivery.current?.id, 'background');
  });
}

AttentionEvent _event(
  String id, {
  AttentionDeliveryKind delivery = AttentionDeliveryKind.confirm,
}) {
  return AttentionEvent(
    id: id,
    rule: _rule(id: 'rule-$id', delivery: delivery),
    panelTitle: '面板',
    metric: _metric(90),
    firedAt: DateTime(2026, 12, 11, 10),
  );
}
