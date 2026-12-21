import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:test/test.dart';

CapabilityDescriptor _descriptor(
  String id, {
  String? toolName,
  List<String> aliases = const <String>[],
  CapabilityHandler? run,
}) => CapabilityDescriptor(
  spec: CapabilitySpec(
    id: id,
    namespace: CapabilityNamespace.fromId(id) ?? CapabilityNamespace.builtin,
    trust: CapabilityTrust.firstParty,
    title: id,
    summary: '测试能力 $id',
    description: '测试能力 $id。',
    parameters: const <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    },
    errors: const <String>[CapabilityErrorCodes.failed],
    toolName: toolName,
    aliases: aliases,
  ),
  run: run ?? (context, args) async => const CapabilityResult.ok(message: 'ok'),
);

void main() {
  test('按 canonical id 与别名都能找到能力', () {
    final registry = CapabilityRegistry();
    registry.register(
      _descriptor('os.info', aliases: const <String>['device.info']),
    );
    expect(registry.find('os.info')?.spec.id, 'os.info');
    expect(registry.find('device.info')?.spec.id, 'os.info');
    expect(registry.canonicalIdOfAlias('device.info'), 'os.info');
  });

  test('重复 id / toolName / 别名冲突会抛 StateError', () {
    final registry = CapabilityRegistry();
    registry.register(_descriptor('os.info'));
    expect(
      () => registry.register(_descriptor('os.info')),
      throwsA(isA<StateError>()),
    );
    expect(
      () => registry.register(_descriptor('os.host', toolName: 'os_info')),
      throwsA(isA<StateError>()),
    );
    expect(
      () => registry.register(
        _descriptor('os.alias', aliases: const <String>['os.info']),
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('canonical id 撞上已有别名时拒绝注册（避免同一字符串两种答案）', () {
    final registry = CapabilityRegistry();
    registry.register(
      _descriptor('os.info', aliases: const <String>['os.legacy_info']),
    );
    expect(
      () => registry.register(_descriptor('os.legacy_info')),
      throwsA(isA<StateError>()),
    );
    // 原有别名解析不受影响。
    expect(registry.find('os.legacy_info')?.spec.id, 'os.info');
  });

  test('排序先按命名空间再按 id', () {
    final registry = CapabilityRegistry();
    registry.registerAll(<CapabilityDescriptor>[
      _descriptor('plugin.z.action'),
      _descriptor('os.z'),
      _descriptor('builtin.a'),
      _descriptor('os.a'),
    ]);
    expect(registry.sorted().map((item) => item.spec.id), <String>[
      'os.a',
      'os.z',
      'builtin.a',
      'plugin.z.action',
    ]);
  });
}
