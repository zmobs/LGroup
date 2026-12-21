import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:test/test.dart';

CapabilitySpec _spec({
  String id = 'os.info',
  CapabilityNamespace namespace = CapabilityNamespace.os,
  String title = '主机信息',
  String summary = '读取主机信息。',
  String description = '读取本机基础信息。',
  CapabilityRisk risk = CapabilityRisk.standard,
  bool write = false,
  ApprovalPolicy approval = ApprovalPolicy.none,
  Set<CapabilityExposure> exposures = const <CapabilityExposure>{
    CapabilityExposure.cli,
  },
  List<String> errors = const <String>[CapabilityErrorCodes.failed],
  List<CapabilityExample> examples = const <CapabilityExample>[],
  Set<String> platforms = const <String>{},
  Set<CapabilityHostRole> hostRoles = const <CapabilityHostRole>{},
  Map<String, dynamic> parameters = const <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{},
  },
}) => CapabilitySpec(
  id: id,
  namespace: namespace,
  trust: CapabilityTrust.system,
  title: title,
  summary: summary,
  description: description,
  parameters: parameters,
  examples: examples,
  errors: errors,
  platforms: platforms,
  hostRoles: hostRoles,
  risk: risk,
  write: write,
  approval: approval,
  exposures: exposures,
);

void main() {
  test('合法描述符通过校验，并自动生成 toolName', () {
    final spec = _spec();
    expect(spec.validate(), isEmpty);
    expect(spec.toolName, 'os_info');
    expect(spec.toJson()['namespace'], 'os');
  });

  test('summary 超长 / 命名空间前缀不一致会失败', () {
    final spec = _spec(
      id: 'native.screen.capture',
      namespace: CapabilityNamespace.os,
      summary: 'x' * 161,
    );
    final issues = spec.validate();
    expect(issues.any((issue) => issue.contains('命名空间')), isTrue);
    expect(issues.any((issue) => issue.contains('160')), isTrue);
  });

  test('写操作必须声明审批方式', () {
    final issues = _spec(write: true).validate();
    expect(issues.any((issue) => issue.contains('审批')), isTrue);
  });

  test('空 errors / 空 exposures 会被拒绝', () {
    final issues = _spec(
      errors: const <String>[],
      exposures: const <CapabilityExposure>{},
    ).validate();
    expect(issues.any((issue) => issue.contains('errors')), isTrue);
    expect(issues.any((issue) => issue.contains('exposures')), isTrue);
  });

  test('文档门禁要求有参数时有示例且有调用方式', () {
    final spec = _spec(
      parameters: const <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'text': <String, dynamic>{'type': 'string'},
        },
      },
    );
    final issues = spec.validateForDocs();
    expect(issues.any((issue) => issue.contains('示例')), isTrue);
  });

  test('示例参数可序列化', () {
    const example = CapabilityExample(
      title: '关机',
      args: <String, dynamic>{'action': 'shutdown'},
      cli: 'dobuilder-agent cap invoke os.power.shutdown',
    );
    final json = example.toJson();
    expect(json['args'], <String, dynamic>{'action': 'shutdown'});
  });

  test('toJson → fromJson 往返保留关键字段（控制面目录消费）', () {
    final original = _spec(
      write: true,
      exposures: const <CapabilityExposure>{
        CapabilityExposure.cli,
        CapabilityExposure.remote,
      },
      approval: ApprovalPolicy.localOrServer,
      examples: const <CapabilityExample>[
        CapabilityExample(
          title: '读取',
          args: <String, dynamic>{'action': 'shutdown'},
          cli: 'dobuilder-agent cap invoke os.info',
        ),
      ],
    );
    final restored = CapabilitySpec.fromJson(original.toJson());
    expect(restored.id, original.id);
    expect(restored.namespace, original.namespace);
    expect(restored.trust, original.trust);
    expect(restored.title, original.title);
    expect(restored.summary, original.summary);
    expect(restored.description, original.description);
    expect(restored.parameters, original.parameters);
    expect(restored.errors, original.errors);
    expect(restored.platforms, original.platforms);
    expect(restored.permissions, original.permissions);
    expect(restored.risk, original.risk);
    expect(restored.write, original.write);
    expect(restored.stateful, original.stateful);
    expect(restored.exposures, original.exposures);
    expect(restored.approval, original.approval);
    expect(restored.aliases, original.aliases);
    expect(restored.toolName, original.toolName);
    expect(
      restored.examples.single.toJson(),
      original.examples.single.toJson(),
    );
  });

  test('平台兼容性二维：hostRoles 参与序列化，platforms 保留', () {
    final spec = _spec(
      platforms: const <String>{'macos', 'linux'},
      hostRoles: const <CapabilityHostRole>{CapabilityHostRole.satellite},
    );
    final restored = CapabilitySpec.fromJson(spec.toJson());
    expect(restored.hostRoles, <CapabilityHostRole>{
      CapabilityHostRole.satellite,
    });
    expect(restored.platforms, <String>{'macos', 'linux'});
    expect(spec.toJson()['hostRoles'], <String>['satellite']);
  });

  test('空 hostRoles 不写进 JSON，旧目录读到空集当作两端通用', () {
    final json = _spec().toJson();
    expect(json.containsKey('hostRoles'), isFalse);
    final restored = CapabilitySpec.fromJson(<String, dynamic>{
      'id': 'os.info',
      'namespace': 'os',
      'errors': <String>['failed'],
    });
    expect(restored.hostRoles, isEmpty);
  });

  test('三分类从命名空间派生，覆盖全部命名空间', () {
    final expected = <CapabilityNamespace, CapabilityTier>{
      CapabilityNamespace.os: CapabilityTier.systemApi,
      CapabilityNamespace.builtin: CapabilityTier.builderEnv,
      CapabilityNamespace.app: CapabilityTier.builderEnv,
      CapabilityNamespace.data: CapabilityTier.builderEnv,
      CapabilityNamespace.runtime: CapabilityTier.builderEnv,
      CapabilityNamespace.device: CapabilityTier.builderEnv,
      CapabilityNamespace.terminal: CapabilityTier.builderEnv,
      CapabilityNamespace.native: CapabilityTier.openApi,
      CapabilityNamespace.sandbox: CapabilityTier.openApi,
      CapabilityNamespace.plugin: CapabilityTier.openApi,
    };
    for (final namespace in CapabilityNamespace.values) {
      expect(
        CapabilityTier.of(namespace),
        expected[namespace],
        reason: '${namespace.wire} 的分类映射',
      );
    }
    expect(CapabilityTier.values.map((tier) => tier.wire).toSet(), <String>{
      'systemApi',
      'builderEnv',
      'openApi',
    });
  });

  test('fromJson 对缺字段的旧目录给安全默认值', () {
    final spec = CapabilitySpec.fromJson(<String, dynamic>{
      'id': 'os.info',
      'namespace': 'os',
      'title': '主机信息',
      'summary': '只读',
      'description': '只读。',
      'errors': <String>['failed'],
    });
    expect(spec.parameters['type'], 'object');
    expect(spec.exposures, <CapabilityExposure>{CapabilityExposure.cli});
    expect(spec.approval, ApprovalPolicy.none);
    expect(spec.risk, CapabilityRisk.standard);
    expect(spec.trust, CapabilityTrust.firstParty);
  });
}
