import 'package:lgroup_capability_core/capability_core.dart';
import 'package:test/test.dart';

void main() {
  test('canonical id 映射覆盖旧聊天能力且幂等', () {
    expect(canonicalCapabilityId('tasks.list'), 'device.tasks.list');
    expect(canonicalCapabilityId('system.metrics'), 'device.metrics');
    expect(canonicalCapabilityId('runtime.shell'), 'runtime.shell');
    expect(canonicalCapabilityId('os.power.shutdown'), 'os.power.shutdown');
    expect(
      canonicalCapabilityId(canonicalCapabilityId('project.clone')),
      'runtime.project.clone',
    );
    expect(canonicalCapabilityId('reminder.create'), 'builtin.reminder.create');
    expect(canonicalCapabilityId('logs.tail'), 'builtin.logs.tail');
    expect(
      canonicalCapabilityId('network.public_ip'),
      'builtin.network.public_ip',
    );
  });

  test('shared 旧能力 id 归一后前缀必须匹配合法命名空间', () {
    for (final id in kSharedCapabilitySpecs.keys) {
      final canonical = canonicalCapabilityId(id);
      final prefix = canonical.split('.').first;
      expect(
        CapabilityNamespace.tryParse(prefix),
        isNotNull,
        reason: '$id → $canonical 的前缀 $prefix 不是合法命名空间',
      );
    }
  });

  test('cube 目录投影 auth 帧：单一真源、保留 actions 与动态描述', () {
    final registry = CapabilityRegistry();
    registry.register(
      CapabilityDescriptor(
        spec: CapabilitySpec(
          id: 'device.tasks.list',
          namespace: CapabilityNamespace.device,
          trust: CapabilityTrust.firstParty,
          title: '任务列表',
          summary: '列出本机任务',
          description: '列出本机任务详情',
          parameters: const <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{},
          },
          errors: const <String>['failed'],
          exposures: const <CapabilityExposure>{
            CapabilityExposure.cli,
            CapabilityExposure.remote,
          },
        ),
        run: (context, args) async => CapabilityResult.ok(data: 'ok'),
      ),
    );
    registry.register(
      CapabilityDescriptor(
        spec: CapabilitySpec(
          id: 'app.invoke',
          namespace: CapabilityNamespace.app,
          trust: CapabilityTrust.firstParty,
          title: '调用应用',
          summary: '调用本机应用',
          description: '调用本机应用',
          parameters: const <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{},
          },
          errors: const <String>['failed'],
          write: true,
          exposures: const <CapabilityExposure>{
            CapabilityExposure.cli,
            CapabilityExposure.remote,
          },
          approval: ApprovalPolicy.localOrServer,
        ),
        run: (context, args) async => CapabilityResult.ok(data: 'ok'),
      ),
    );
    final host = CapabilityHost(registry: registry);
    final projection = projectCapabilitiesForRemote(
      host,
      actionsByCapability: <String, List<Map<String, dynamic>>>{
        'app.invoke': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'dialog.dispatch'},
        ],
      },
      descriptionsByCapability: <String, String>{
        'app.invoke': '应用动作必填参数：instruction→dialog.dispatch',
      },
    );
    expect(
      projection.capabilities,
      containsAll(<String>['device.tasks.list', 'app.invoke']),
    );
    expect(projection.writeCapabilities, <String>['app.invoke']);
    expect(projection.capabilitySpecs.length, 2);
    final invoke = projection.capabilitySpecs.firstWhere(
      (item) => item['id'] == 'app.invoke',
    );
    expect(invoke['description'], '应用动作必填参数：instruction→dialog.dispatch');
    expect(
      ((invoke['actions'] as List).single as Map)['id'],
      'dialog.dispatch',
    );
    expect(invoke['write'], isTrue);
    expect(
      projection.toAuthFrameFields()['capabilities'],
      projection.capabilities,
    );
  });
}
