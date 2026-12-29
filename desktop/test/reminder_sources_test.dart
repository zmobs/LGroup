import 'package:lgroup_app_kit/core/reminder_sources.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderSender, ReminderSenderKind;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('已知来源映射为中文名与分组', () {
    final diary = ReminderSourceCatalog.resolve('diary');
    expect(diary.label, '日记');
    expect(diary.group, ReminderSourceGroup.me);
    expect(diary.displayLabel, '日记');

    final buildWatch = ReminderSourceCatalog.resolve('build-watch');
    expect(buildWatch.label, '构建守望');
    expect(buildWatch.group, ReminderSourceGroup.tools);
  });

  test('未登记来源保留原始 id 并标注外部', () {
    final info = ReminderSourceCatalog.resolve('some-app');
    expect(info.label, 'some-app');
    expect(info.group, ReminderSourceGroup.external);
    expect(info.external, isTrue);
    expect(info.displayLabel, 'some-app · 外部');
  });

  test('条件规则伪来源归到内置模块', () {
    final info = ReminderSourceCatalog.resolve(ReminderSourceCatalog.condition);
    expect(info.label, '条件规则');
    expect(info.group, ReminderSourceGroup.builtin);
    expect(info.external, isFalse);
  });

  test('空来源显示未知来源，不丢条目', () {
    final info = ReminderSourceCatalog.resolve('  ');
    expect(info.label, '未知来源');
    expect(info.group, ReminderSourceGroup.external);
  });

  test('按分组顺序排序：我 → 内置 → 本机工具 → 外部', () {
    final sources = <ReminderSourceInfo>[
      ReminderSourceCatalog.resolve('some-app'),
      ReminderSourceCatalog.resolve('cli'),
      ReminderSourceCatalog.resolve(ReminderSourceCatalog.condition),
      ReminderSourceCatalog.resolve('diary'),
    ]..sort(ReminderSourceCatalog.compare);

    expect(sources.map((info) => info.group).toList(), <ReminderSourceGroup>[
      ReminderSourceGroup.me,
      ReminderSourceGroup.builtin,
      ReminderSourceGroup.tools,
      ReminderSourceGroup.external,
    ]);
  });

  test('结构化发信人优先：外部应用带认证标记与来源说明', () {
    final info = ReminderSenderCatalog.resolve(
      const ReminderSender(
        kind: ReminderSenderKind.externalApp,
        id: 'app_1',
        name: '构建系统',
        verified: true,
      ),
      'build-watch',
    );
    expect(info.id, 'app_1');
    expect(info.name, '构建系统');
    expect(info.kind, ReminderSenderKind.externalApp);
    expect(info.verified, isTrue);
    expect(info.displayName, '构建系统 · 已认证');
    expect(info.sourceLabel, '构建守望');
  });

  test('旧数据没有 sender 时按来源回退推导发信人类型', () {
    expect(
      ReminderSenderCatalog.resolve(null, 'diary').kind,
      ReminderSenderKind.self,
    );
    expect(
      ReminderSenderCatalog.resolve(null, 'cli').kind,
      ReminderSenderKind.cli,
    );
    expect(
      ReminderSenderCatalog.resolve(null, 'build-watch').kind,
      ReminderSenderKind.device,
    );
    expect(
      ReminderSenderCatalog.resolve(null, 'approval').kind,
      ReminderSenderKind.builtin,
    );
    final external = ReminderSenderCatalog.resolve(null, 'some-app');
    expect(external.kind, ReminderSenderKind.externalApp);
    expect(external.name, 'some-app');
    expect(external.verified, isFalse);
  });
}
