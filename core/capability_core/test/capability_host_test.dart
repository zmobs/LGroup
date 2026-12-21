import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:test/test.dart';

CapabilityDescriptor _descriptor({
  required String id,
  CapabilityNamespace? namespace,
  bool write = false,
  bool stateful = false,
  bool requiresDesktopSession = false,
  Set<String> permissions = const <String>{},
  Set<String> platforms = const <String>{},
  Set<CapabilityExposure> exposures = const <CapabilityExposure>{
    CapabilityExposure.cli,
  },
  ApprovalPolicy approval = ApprovalPolicy.none,
  CapabilityHandler? run,
}) => CapabilityDescriptor(
  spec: CapabilitySpec(
    id: id,
    namespace: namespace ?? CapabilityNamespace.fromId(id)!,
    trust: CapabilityTrust.system,
    title: id,
    summary: '测试能力 $id',
    description: '测试能力 $id。',
    parameters: const <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    },
    errors: const <String>[CapabilityErrorCodes.failed],
    write: write,
    stateful: stateful,
    requiresDesktopSession: requiresDesktopSession,
    permissions: permissions,
    platforms: platforms,
    exposures: exposures,
    approval: write ? approval : ApprovalPolicy.none,
  ),
  run:
      run ??
      (context, args) async => CapabilityResult.ok(
        message: 'ok',
        data: <String, Object?>{'confirmed': context.confirmed},
      ),
);

CapabilityHost _host({
  CapabilityEnvironment environment = const CapabilityEnvironment(
    platform: 'windows',
  ),
  List<CapabilityDescriptor> descriptors = const <CapabilityDescriptor>[],
}) {
  final registry = CapabilityRegistry();
  registry.registerAll(descriptors);
  return CapabilityHost(registry: registry, environment: environment);
}

void main() {
  test('平台不匹配 / 缺少权限 / 缺少桌面会话时不可用', () {
    final noSession = _host(
      environment: const CapabilityEnvironment(platform: 'linux'),
      descriptors: <CapabilityDescriptor>[
        _descriptor(
          id: 'native.screen.capture',
          permissions: const <String>{'screen-recording'},
          requiresDesktopSession: true,
        ),
      ],
    );
    expect(
      noSession.availability('native.screen.capture').reason,
      CapabilityErrorCodes.noDesktopSession,
    );

    final noPermission = _host(
      environment: const CapabilityEnvironment(
        platform: 'linux',
        desktopSession: true,
      ),
      descriptors: <CapabilityDescriptor>[
        _descriptor(
          id: 'native.screen.capture',
          permissions: const <String>{'screen-recording'},
        ),
      ],
    );
    expect(
      noPermission.availability('native.screen.capture').reason,
      CapabilityErrorCodes.permissionMissing,
    );

    final wrongPlatform = _host(
      environment: const CapabilityEnvironment(platform: 'linux'),
      descriptors: <CapabilityDescriptor>[
        _descriptor(id: 'os.info', platforms: const <String>{'windows'}),
      ],
    );
    expect(
      wrongPlatform.availability('os.info').reason,
      CapabilityErrorCodes.unsupportedPlatform,
    );
  });

  test('有状态能力在本机策略关闭或没有 daemon 时不可用', () {
    final stateful = _descriptor(id: 'app.session', stateful: true);
    final noDaemon = _host(descriptors: <CapabilityDescriptor>[stateful]);
    expect(
      noDaemon.availability('app.session').reason,
      CapabilityErrorCodes.daemonRequired,
    );
    final disabled = _host(
      environment: const CapabilityEnvironment(
        platform: 'windows',
        daemonPresent: true,
        policy: CapabilityPolicy(enabled: <String, bool>{'app.session': false}),
      ),
      descriptors: <CapabilityDescriptor>[stateful],
    );
    expect(
      disabled.availability('app.session').reason,
      CapabilityErrorCodes.disabledByPolicy,
    );
  });

  test('写能力未确认拒绝，确认后执行', () async {
    final host = _host(
      descriptors: <CapabilityDescriptor>[
        _descriptor(
          id: 'os.power.shutdown',
          write: true,
          approval: ApprovalPolicy.localOrServer,
        ),
      ],
    );
    final denied = await host.invoke(
      'os.power.shutdown',
      const <String, dynamic>{},
    );
    expect(denied.ok, isFalse);
    expect(denied.code, CapabilityErrorCodes.confirmationRequired);

    final ok = await host.invoke(
      'os.power.shutdown',
      const <String, dynamic>{},
      confirmed: true,
    );
    expect(ok.ok, isTrue);
  });

  test('token 审批缺少 token 时拒绝', () async {
    final host = _host(
      descriptors: <CapabilityDescriptor>[
        _descriptor(
          id: 'os.clipboard.write',
          write: true,
          approval: ApprovalPolicy.token,
        ),
      ],
    );
    expect(
      (await host.invoke('os.clipboard.write', const <String, dynamic>{})).code,
      CapabilityErrorCodes.denied,
    );
    expect(
      (await host.invoke(
        'os.clipboard.write',
        const <String, dynamic>{},
        token: 't',
      )).ok,
      isTrue,
    );
  });

  test('暴露面策略拦截 native remote 与 plugin script', () async {
    final native = _host(
      descriptors: <CapabilityDescriptor>[
        _descriptor(
          id: 'native.screen.capture',
          exposures: const <CapabilityExposure>{
            CapabilityExposure.cli,
            CapabilityExposure.remote,
          },
        ),
      ],
    );
    expect(
      (await native.invoke(
        'native.screen.capture',
        const <String, dynamic>{},
        exposure: CapabilityExposure.remote,
      )).code,
      CapabilityErrorCodes.disabledByPolicy,
    );

    final plugin = _host(
      descriptors: <CapabilityDescriptor>[
        _descriptor(
          id: 'plugin.logs.tail',
          namespace: CapabilityNamespace.plugin,
          exposures: const <CapabilityExposure>{
            CapabilityExposure.cli,
            CapabilityExposure.script,
          },
        ),
      ],
    );
    expect(
      (await plugin.invoke(
        'plugin.logs.tail',
        const <String, dynamic>{},
        exposure: CapabilityExposure.script,
      )).code,
      CapabilityErrorCodes.disabledByPolicy,
    );
  });

  test('未知能力返回 unknown_capability，执行异常归一成 failed', () async {
    final host = _host(
      descriptors: <CapabilityDescriptor>[
        _descriptor(
          id: 'os.boom',
          run: (context, args) async => throw StateError('炸了'),
        ),
      ],
    );
    expect(
      (await host.invoke('os.missing', const <String, dynamic>{})).code,
      CapabilityErrorCodes.unknownCapability,
    );
    expect(
      (await host.invoke('os.boom', const <String, dynamic>{})).code,
      CapabilityErrorCodes.failed,
    );
  });

  test('catalog 稳定排序并带不可用原因', () {
    final host = _host(
      environment: const CapabilityEnvironment(platform: 'linux'),
      descriptors: <CapabilityDescriptor>[
        _descriptor(
          id: 'native.screen.capture',
          permissions: const <String>{'screen-recording'},
        ),
        _descriptor(id: 'os.info'),
      ],
    );
    final catalog = host.catalog();
    expect(catalog.map((entry) => entry.spec.id), <String>[
      'os.info',
      'native.screen.capture',
    ]);
    expect(catalog.last.availability.available, isFalse);
  });
}
