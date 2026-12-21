import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:test/test.dart';

CapabilitySpec _spec({
  required String id,
  CapabilityNamespace? namespace,
  String version = '1.0.0',
  Map<String, dynamic> parameters = const <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{},
  },
  CapabilityRisk risk = CapabilityRisk.standard,
  bool write = false,
  ApprovalPolicy approval = ApprovalPolicy.none,
  Set<CapabilityExposure> exposures = const <CapabilityExposure>{
    CapabilityExposure.cli,
  },
}) {
  return CapabilitySpec(
    id: id,
    namespace: namespace ?? CapabilityNamespace.fromId(id)!,
    trust: CapabilityTrust.firstParty,
    title: id,
    summary: '$id 摘要',
    description: '$id 说明',
    parameters: parameters,
    errors: const <String>[CapabilityErrorCodes.failed],
    risk: risk,
    write: write,
    approval: approval,
    exposures: exposures,
    version: version,
  );
}

CapabilityDescriptor _descriptor(
  CapabilitySpec spec, {
  CapabilityExecution execution = CapabilityExecution.local,
}) {
  return CapabilityDescriptor(
    spec: spec,
    execution: execution,
    run: (context, args) async => const CapabilityResult.ok(),
  );
}

void main() {
  group('命名空间与执行模型', () {
    test('新增命名空间可以从 id 推断', () {
      expect(
        CapabilityNamespace.fromId('data.diary.read'),
        CapabilityNamespace.data,
      );
      expect(
        CapabilityNamespace.fromId('runtime.run'),
        CapabilityNamespace.runtime,
      );
      expect(
        CapabilityNamespace.fromId('device.metrics'),
        CapabilityNamespace.device,
      );
      expect(
        CapabilityNamespace.fromId('terminal.macos_media.play'),
        CapabilityNamespace.terminal,
      );
      expect(CapabilityExecution.tryParse('owner'), CapabilityExecution.owner);
      expect(CapabilityExecution.tryParse('nope'), isNull);
    });

    test('owner 执行的能力在主终端在线前不可用', () {
      final registry = CapabilityRegistry()
        ..register(
          _descriptor(
            _spec(id: 'data.diary.read'),
            execution: CapabilityExecution.owner,
          ),
        );
      final offline = CapabilityHost(registry: registry);
      expect(
        offline.availability('data.diary.read').reason,
        CapabilityErrorCodes.ownerOffline,
      );
      final online = CapabilityHost(
        registry: registry,
        environment: const CapabilityEnvironment(ownerOnline: true),
      );
      expect(online.availability('data.diary.read').available, isTrue);
    });

    test('catalog 条目带上执行位置', () {
      final registry = CapabilityRegistry()
        ..register(
          _descriptor(
            _spec(id: 'runtime.run'),
            execution: CapabilityExecution.runtime,
          ),
        );
      final entry = CapabilityHost(registry: registry).catalog().single;
      expect(entry.execution, CapabilityExecution.runtime);
      expect(entry.toJson()['execution'], 'runtime');
    });
  });

  group('终端能力包', () {
    TerminalCapabilityPack pack() {
      return TerminalCapabilityPack(
        id: 'macos_media',
        title: 'macOS 媒体控制',
        version: '1.0.0',
        platforms: const <String>{'macos'},
        terminalKinds: const <String>{'desktop'},
        capabilities: <CapabilityDescriptor>[
          _descriptor(
            _spec(
              id: 'terminal.macos_media.play',
              namespace: CapabilityNamespace.terminal,
            ),
          ),
        ],
      );
    }

    test('注册后能力进入同一张表，并记录能力包', () {
      final registry = CapabilityRegistry()..registerTerminalPack(pack());
      expect(registry.length, 1);
      expect(registry.terminalPacks.single.id, 'macos_media');
      expect(registry.find('terminal.macos_media.play'), isNotNull);
      expect(terminalPackIdOf('terminal.macos_media.play'), 'macos_media');
      expect(terminalPackIdOf('os.info'), isNull);
    });

    test('查看另一台终端时按声明的包判定可用性', () {
      final registry = CapabilityRegistry()..registerTerminalPack(pack());
      final declared = CapabilityHost(
        registry: registry,
        environment: const CapabilityEnvironment(
          capabilityPacks: <String>{'macos_media'},
        ),
      );
      expect(
        declared.availability('terminal.macos_media.play').available,
        isTrue,
      );

      final missing = CapabilityHost(
        registry: registry,
        environment: const CapabilityEnvironment(capabilityPacks: <String>{}),
      );
      expect(
        missing.availability('terminal.macos_media.play').reason,
        CapabilityErrorCodes.packMissing,
      );
    });

    test('包 id 非法或覆盖已有能力时拒绝注册', () {
      final bad = TerminalCapabilityPack(
        id: 'Bad Pack',
        title: 'bad',
        capabilities: <CapabilityDescriptor>[
          _descriptor(
            _spec(
              id: 'terminal.bad.play',
              namespace: CapabilityNamespace.terminal,
            ),
          ),
        ],
      );
      expect(
        () => CapabilityRegistry().registerTerminalPack(bad),
        throwsStateError,
      );

      final registry = CapabilityRegistry()
        ..register(_specDescriptor('terminal.macos_media.play'));
      final duplicate = TerminalCapabilityPack(
        id: 'macos_media',
        title: '重复',
        capabilities: <CapabilityDescriptor>[
          _descriptor(
            _spec(
              id: 'terminal.macos_media.play',
              namespace: CapabilityNamespace.terminal,
            ),
          ),
        ],
      );
      expect(() => registry.registerTerminalPack(duplicate), throwsStateError);
    });
  });

  group('目录版本', () {
    test('同一目录稳定，参数或版本变化会产生新版本', () {
      final a = _spec(id: 'os.info');
      final b = _spec(
        id: 'app.status',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'app': <String, dynamic>{'type': 'string'},
          },
        },
      );
      final first = capabilityCatalogVersion(<CapabilitySpec>[a, b]);
      final reordered = capabilityCatalogVersion(<CapabilitySpec>[b, a]);
      expect(reordered, first);

      final changedParameters = _spec(
        id: 'app.status',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'app': <String, dynamic>{'type': 'string', 'maxLength': 32},
          },
        },
      );
      expect(
        capabilityCatalogVersion(<CapabilitySpec>[a, changedParameters]),
        isNot(first),
      );

      final changedVersion = _spec(id: 'os.info', version: '1.0.1');
      expect(
        capabilityCatalogVersion(<CapabilitySpec>[changedVersion, b]),
        isNot(first),
      );
    });

    test('canonical JSON 对键顺序不敏感', () {
      final first = <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{'b': 1, 'a': 2},
      };
      final second = <String, dynamic>{
        'properties': <String, dynamic>{'a': 2, 'b': 1},
        'type': 'object',
      };
      expect(canonicalJsonEncode(first), canonicalJsonEncode(second));
    });
  });

  group('动态绑定', () {
    final spec = _spec(
      id: 'app.workbuddy.run',
      parameters: const <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string', 'maxLength': 4000},
          'mode': <String, dynamic>{
            'type': 'string',
            'enum': <String>['read', 'write'],
          },
        },
        'required': <String>['instruction'],
      },
    );

    test('允许收窄枚举与上限', () {
      final binding = CapabilityDynamicBinding(
        id: spec.id,
        parametersDelta: const <String, dynamic>{
          'properties': <String, dynamic>{
            'instruction': <String, dynamic>{'maxLength': 2000},
            'mode': <String, dynamic>{
              'enum': <String>['read'],
            },
          },
        },
      );
      expect(binding.validate(spec), isEmpty);
      final parameters = binding.applyParameters(spec);
      final properties = parameters['properties'] as Map<String, dynamic>;
      expect(
        (properties['instruction'] as Map<String, dynamic>)['maxLength'],
        2000,
      );
      expect((properties['mode'] as Map<String, dynamic>)['enum'], <String>[
        'read',
      ]);
      // 基线不被修改。
      expect(
        ((spec.parameters['properties'] as Map<String, dynamic>)['mode']
            as Map<String, dynamic>)['enum'],
        <String>['read', 'write'],
      );
    });

    test('放宽上限、新增枚举或新增属性都会失败', () {
      expect(
        CapabilityDynamicBinding(
          id: spec.id,
          parametersDelta: const <String, dynamic>{
            'properties': <String, dynamic>{
              'instruction': <String, dynamic>{'maxLength': 8000},
            },
          },
        ).validate(spec),
        isNotEmpty,
      );
      expect(
        CapabilityDynamicBinding(
          id: spec.id,
          parametersDelta: const <String, dynamic>{
            'properties': <String, dynamic>{
              'mode': <String, dynamic>{
                'enum': <String>['admin'],
              },
            },
          },
        ).validate(spec),
        isNotEmpty,
      );
      expect(
        CapabilityDynamicBinding(
          id: spec.id,
          parametersDelta: const <String, dynamic>{
            'properties': <String, dynamic>{
              'newField': <String, dynamic>{'type': 'string'},
            },
          },
        ).validate(spec),
        isNotEmpty,
      );
    });

    test('超过大小上限时不可用', () {
      final binding = CapabilityDynamicBinding(
        id: spec.id,
        parametersDelta: <String, dynamic>{
          'description': 'x' * (kMaxCapabilityDynamicBytes + 1),
        },
      );
      expect(binding.tooLarge, isTrue);
      expect(binding.validate(spec), isNotEmpty);
    });
  });

  group('HTML 文档', () {
    CapabilityHost host() {
      final registry = CapabilityRegistry()
        ..registerAll(<CapabilityDescriptor>[_descriptor(_spec(id: 'os.info'))])
        ..registerTerminalPack(
          TerminalCapabilityPack(
            id: 'macos_media',
            title: 'macOS 媒体控制',
            capabilities: <CapabilityDescriptor>[
              _descriptor(
                _spec(
                  id: 'terminal.macos_media.play',
                  namespace: CapabilityNamespace.terminal,
                ),
              ),
            ],
          ),
        );
      return CapabilityHost(
        registry: registry,
        environment: const CapabilityEnvironment(
          platform: 'macos',
          capabilityPacks: <String>{'macos_media'},
        ),
      );
    }

    test('输出自包含 HTML、可搜索并带目录版本', () {
      final renderer = CapabilityDocRenderer(host: host(), redact: false);
      final html = renderer.renderHtml();
      expect(html.startsWith('<!doctype html>'), isTrue);
      expect(html, contains('id="q"'));
      expect(html, contains('data-search='));
      expect(html, contains(renderer.host.catalogVersion));
      expect(html, contains('终端专属'));
      expect(html, contains('本机执行'));
      expect(html, isNot(contains('<script src=')));
    });

    test('相同输入输出稳定，且转义描述里的 HTML', () {
      final registry = CapabilityRegistry()
        ..register(_descriptor(_spec(id: 'os.info')));
      final hostile = CapabilitySpec(
        id: 'os.info',
        namespace: CapabilityNamespace.os,
        trust: CapabilityTrust.system,
        title: '注入 <script>alert(1)</script>',
        summary: '摘要 & 说明',
        description: '描述',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        errors: const <String>[CapabilityErrorCodes.failed],
      );
      final host = CapabilityHost(
        registry: CapabilityRegistry()..register(_descriptor(hostile)),
      );
      final first = CapabilityDocRenderer(host: host).renderHtml();
      final second = CapabilityDocRenderer(host: host).renderHtml();
      expect(first, second);
      expect(first, contains('&lt;script&gt;alert(1)&lt;/script&gt;'));
      expect(first, isNot(contains('<script>alert(1)</script>')));
      expect(registry.length, 1);
    });

    test('多终端可用性矩阵按 id 对齐', () {
      final renderer = CapabilityDocRenderer(
        host: host(),
        terminals: const <CapabilityHtmlTerminal>[
          CapabilityHtmlTerminal(
            label: 'Mac mini',
            platform: 'macos',
            availability: <String, CapabilityAvailability>{
              'os.info': CapabilityAvailability.available(),
              'terminal.macos_media.play': CapabilityAvailability.unavailable(
                CapabilityErrorCodes.packMissing,
                hint: '没有声明该能力包',
              ),
            },
          ),
        ],
      );
      final html = renderer.renderHtml();
      expect(html, contains('Mac mini'));
      expect(html, contains('pack_missing'));
    });
  });
}

CapabilityDescriptor _specDescriptor(String id) =>
    _descriptor(_spec(id: id, namespace: CapabilityNamespace.terminal));
