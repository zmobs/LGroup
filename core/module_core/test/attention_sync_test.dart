import 'dart:io';

import 'package:dobuilder_module_core/dobuilder_module_core.dart';
import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart'
    show ReminderDelivery, ReminderKind, RunOn;
import 'package:test/test.dart';

void main() {
  test('规则定义与提醒条目双向映射', () {
    final rule = const AttentionRule(
      id: 'rule_map',
      panelId: 'wallet',
      metricId: 'wallet.balance',
      comparator: AttentionComparator.lt,
      threshold: 100,
      delivery: AttentionDeliveryKind.tray,
      enabled: false,
      runOn: RunOn.all(),
    );
    final reminder = rule.toReminder(createdAt: DateTime(2026, 12, 20));
    expect(reminder.kind, ReminderKind.condition);
    expect(reminder.condition?.metricId, 'wallet.balance');
    expect(reminder.condition?.threshold, 100);
    expect(reminder.condition?.enabled, isFalse);
    expect(reminder.delivery, ReminderDelivery.tray);
    expect(reminder.runOn, const RunOn.all());

    final back = AttentionRule.fromReminder(reminder);
    expect(back?.id, 'rule_map');
    expect(back?.panelId, 'wallet');
    expect(back?.comparator, AttentionComparator.lt);
    expect(back?.delivery, AttentionDeliveryKind.tray);
    expect(back?.enabled, isFalse);
  });

  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('attention_sync_');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  const localRule = AttentionRule(
    id: 'rule_a',
    panelId: 'tasks',
    metricId: 'pending',
    comparator: AttentionComparator.gte,
    threshold: 3,
  );
  const removedRule = AttentionRule(
    id: 'rule_removed',
    panelId: 'tasks',
    metricId: 'overdue',
    comparator: AttentionComparator.gt,
    threshold: 1,
  );
  final remoteRule = AttentionRule(
    id: 'rule_remote',
    panelId: 'storage',
    metricId: 'free',
    comparator: AttentionComparator.lt,
    threshold: 10,
    delivery: AttentionDeliveryKind.confirm,
  );

  test('规则存储可读写，损坏文件经 onError 上报并回退空文档', () async {
    final errors = <String>[];
    final store = AttentionRuleStore(
      root,
      onError: (message, error, stackTrace) => errors.add(message),
    );
    await store.save(
      const AttentionRuleDocument(
        rules: [localRule],
        states: {'rule_a': AttentionRuleState(phase: AttentionPhase.fired)},
      ),
    );
    final loaded = await store.load();
    expect(loaded.rules.single.id, 'rule_a');
    expect(loaded.states['rule_a']?.phase, AttentionPhase.fired);

    await File('${root.path}/dashboard_rules.json').writeAsString('{bad');
    final broken = await store.load();
    expect(broken.rules, isEmpty);
    expect(errors, hasLength(1));
  });

  test('同步适配器读取规则并按远端集合合并，保留状态、清理不存在的规则', () async {
    final store = AttentionRuleStore(root);
    await store.save(
      const AttentionRuleDocument(
        rules: [localRule, removedRule],
        states: {
          'rule_a': AttentionRuleState(phase: AttentionPhase.fired),
          'rule_removed': AttentionRuleState(phase: AttentionPhase.fired),
        },
      ),
    );
    final adapter = attentionRulesSyncAdapter();
    expect(adapter.module, 'attention_rules');

    final localRecords = await adapter.load(root);
    expect(localRecords.keys, containsAll(<String>['rule_a', 'rule_removed']));

    var applied = 0;
    final merging = attentionRulesSyncAdapter(
      onApplied: (root) async => applied++,
    );
    await merging.apply(root, <String, Map<String, Object?>>{
      'rule_a': localRule.toJson(),
      'rule_remote': remoteRule.toJson(),
    });

    expect(applied, 1);
    final document = await store.load();
    // 已存在的规则保持原顺序，新规则按 id 追加。
    expect(document.rules.map((rule) => rule.id), <String>[
      'rule_a',
      'rule_remote',
    ]);
    expect(document.rules.last.delivery, AttentionDeliveryKind.confirm);
    expect(document.states['rule_a']?.phase, AttentionPhase.fired);
    expect(document.states.containsKey('rule_removed'), isFalse);
  });

  test('提醒同步适配器按触发时间排序落盘', () async {
    final adapter = remindersSyncAdapter();
    expect(adapter.module, 'reminders');
    await adapter.apply(root, <String, Map<String, Object?>>{
      'r_late': <String, Object?>{
        'id': 'r_late',
        'title': '晚',
        'kind': 'timer',
        'source': 'cli',
        'severity': 'info',
        'scheduledAt': DateTime(2026, 12, 20, 10).toIso8601String(),
        'createdAt': DateTime(2026, 12, 19, 9).toIso8601String(),
        'status': 'pending',
      },
      'r_early': <String, Object?>{
        'id': 'r_early',
        'title': '早',
        'kind': 'timer',
        'source': 'cli',
        'severity': 'info',
        'scheduledAt': DateTime(2026, 12, 20, 8).toIso8601String(),
        'createdAt': DateTime(2026, 12, 19, 9).toIso8601String(),
        'status': 'pending',
      },
    });
    final loaded = await adapter.load(root);
    expect(loaded.keys, containsAll(<String>['r_late', 'r_early']));
    final file = await File('${root.path}/reminders/reminders.json')
        .readAsString();
    expect(file.indexOf('r_early'), lessThan(file.indexOf('r_late')));
  });
}
