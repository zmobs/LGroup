import 'package:dobuilder_app_kit/services/agent/delegated_capability_roles.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('数据查询、提醒、自动化、系统电源归宿主', () {
    for (final id in <String>[
      'diary.list',
      'diary.read',
      'music.list',
      'library.search',
      'reminder.create',
      'automation.run',
      'backup.status',
      'system.power',
      'notify',
    ]) {
      expect(isDelegatedHostCapability(id), isTrue, reason: id);
      expect(isDelegatedExecutorCapability(id), isFalse, reason: id);
    }
  });

  test('执行与设备操作归 daemon', () {
    for (final id in <String>[
      'runtime.run',
      'runtime.shell',
      'project.push',
      'app.open',
      'plugin.invoke',
      'system.metrics',
      'os.info',
      'sandbox.file.read',
    ]) {
      expect(isDelegatedHostCapability(id), isFalse, reason: id);
      expect(isDelegatedExecutorCapability(id), isTrue, reason: id);
    }
  });

  test('分类二分没有交集', () {
    final ids = <String>[
      'diary.list',
      'runtime.run',
      'reminder.create',
      'app.open',
      'system.power',
      'plugin.invoke',
    ];
    expect(delegatedCapabilityConflicts(ids), isEmpty);
  });
}
