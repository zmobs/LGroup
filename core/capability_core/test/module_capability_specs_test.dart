import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:test/test.dart';

void main() {
  test('模块能力 id 唯一且前缀与命名空间一致', () {
    final ids = <String>{};
    for (final spec in kModuleCapabilitySpecs) {
      expect(ids.add(spec.id), isTrue, reason: '重复 id: ${spec.id}');
      expect(spec.namespace, CapabilityNamespace.builtin);
      expect(spec.validate(), isEmpty, reason: spec.id);
      expect(spec.validateForDocs(), isEmpty, reason: spec.id);
    }
  });

  test('写操作声明审批且不进脚本，只读能力可进脚本', () {
    for (final spec in kModuleCapabilitySpecs) {
      if (spec.write) {
        expect(spec.approval, isNot(ApprovalPolicy.none), reason: spec.id);
        expect(
          spec.exposures.contains(CapabilityExposure.script),
          isFalse,
          reason: '${spec.id} 是写操作，本期不进脚本',
        );
      } else {
        expect(
          spec.exposures.contains(CapabilityExposure.script),
          isTrue,
          reason: '${spec.id} 是只读能力，应可进脚本',
        );
        expect(spec.approval, ApprovalPolicy.none, reason: spec.id);
      }
    }
  });

  test('reminder.create 旧 id 作为 canonical 能力的别名保留', () {
    final create = moduleCapabilitySpec('builtin.reminder.create');
    expect(create, isNotNull);
    expect(create!.aliases, contains('reminder.create'));
    expect(create.write, isTrue);
  });

  test('moduleCapabilitySpec 只按 canonical id 查找', () {
    expect(moduleCapabilitySpec('builtin.tasks.records'), isNotNull);
    expect(moduleCapabilitySpec('builtin.reminder.list'), isNotNull);
    expect(moduleCapabilitySpec('builtin.dashboard.snapshot'), isNotNull);
    expect(moduleCapabilitySpec('tasks.records'), isNull);
  });
}
