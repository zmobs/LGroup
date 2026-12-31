import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_catalog_fixture.dart';

void main() {
  List<AppInvokeSpec> allSpecs() => <AppInvokeSpec>[
    for (final app in testCatalog()) ...app.invokes,
  ];

  AppInvokeSpec specById(String id) =>
      allSpecs().firstWhere((spec) => spec.id == id);

  group('调用规格注册表约束', () {
    test('调用规格由动态注册表守护，不绑定具体应用数量', () {
      // 数量会随目录演进变化，守护的是「注册表允许 → 规格唯一 → 归属正确」。
      final catalog = BotAppCatalog(
        apps: testCatalog(),
        registry: AppRegistry(builtin: loadTestDefinitions()),
      );
      expect(catalog.apps, isNotEmpty);
      expect(
        catalog.apps.map((app) => app.id),
        testCatalog().map((app) => app.id),
      );
      final specs = catalog.specs;
      expect(specs.map((spec) => spec.id).toSet().length, specs.length);
      for (final app in catalog.apps) {
        for (final spec in app.invokes) {
          expect(spec.id, startsWith('${app.id}.'));
          expect(app.invokeSpec(spec.id), same(spec));
        }
      }
    });

    test('动作 id 全局唯一，且以前缀应用 id 命名', () {
      final specs = allSpecs();
      expect(specs.map((spec) => spec.id).toSet().length, specs.length);
      for (final app in testCatalog()) {
        for (final spec in app.invokes) {
          expect(spec.id, startsWith('${app.id}.'));
          expect(app.invokeSpec(spec.id), same(spec));
        }
      }
    });

    test('argvTemplate 的占位符都在参数 schema 里', () {
      for (final spec in allSpecs()) {
        final names = spec.parameterNames;
        final placeholders = <String>{
          ...spec.placeholders,
          ...spec.optionalPlaceholders,
        };
        for (final placeholder in placeholders) {
          expect(
            names,
            contains(placeholder),
            reason: '${spec.id} 的占位符 {$placeholder} 没有 schema 定义',
          );
        }
      }
    });

    test('required 参数都在 properties 里，schema 类型为 object', () {
      for (final spec in allSpecs()) {
        expect(spec.parameters['type'], 'object');
        final required = spec.parameters['required'];
        expect(required, isA<List>());
        for (final name in required as List) {
          expect(
            spec.parameterNames,
            contains(name),
            reason: '${spec.id} 的必填参数 $name 没有 schema 定义',
          );
        }
      }
    });

    test('allowedValues 的键都在参数 schema 里，且能读到 items.enum', () {
      for (final spec in allSpecs()) {
        for (final key in spec.allowedValues.keys) {
          expect(spec.parameterNames, contains(key));
        }
      }
      final workbuddy = specById('workbuddy.run');
      expect(workbuddy.allowedValuesFor('allowedTools'), <String>{
        'Read',
        'Grep',
        'Glob',
        'WebSearch',
      });
      final opencode = specById('opencode.run');
      expect(opencode.parameterNames, <String>{
        'instruction',
        'model',
        'agent',
        'variant',
        'title',
        'auto',
      });
      expect(opencode.argvTemplate, isNot(contains('--allowedTools')));
      expect(opencode.supportsSessionResume, isTrue);
      expect(opencode.resumeFlag, '--session');
      expect(
        opencode.optionalArgvGroups,
        containsAll(<List<String>>[
          <String>['-m', '{model}'],
          <String>['--agent', '{agent}'],
          <String>['--variant', '{variant}'],
          <String>['--title', '{title}'],
        ]),
      );
      expect(opencode.flagArgvGroups['auto'], <String>['--auto']);
      expect(opencode.renderFlagArgv(<String, dynamic>{'auto': true}), <String>[
        '--auto',
      ]);
      expect(opencode.renderFlagArgv(<String, dynamic>{'auto': false}), isEmpty);
      expect(
        (opencode.schemaFor('auto')?['x-lgroup'] as Map?)?['risk'],
        'high',
      );
      expect(
        (opencode.schemaFor('auto')?['x-lgroup'] as Map?)?['requiresConfirm'],
        isTrue,
      );
      final qodercn = specById('qodercn.run');
      expect(qodercn.allowedValuesFor('allowedTools'), <String>{
        'Read',
        'Grep',
        'Glob',
        'WebSearch',
      });
      expect(qodercn.parameterNames, <String>{
        'instruction',
        'allowedTools',
        'model',
        'agent',
        'permissionMode',
        'maxOutputTokens',
        'appendSystemPrompt',
      });
      expect(qodercn.argvTemplate, containsAll(<String>['-p', 'json']));
      expect(qodercn.argvTemplate, contains('--permission-mode'));
      expect(qodercn.argvTemplate, contains('{permissionMode}'));
      expect(qodercn.allowedValuesFor('permissionMode'), <String>{
        'default',
        'accept_edits',
        'bypass_permissions',
        'dont_ask',
        'auto',
      });
      expect(qodercn.schemaFor('permissionMode')?['default'], 'dont_ask');
      expect(
        qodercn.optionalArgvGroups,
        containsAll(<List<String>>[
          <String>['-m', '{model}'],
          <String>['--agent', '{agent}'],
          <String>['--max-output-tokens', '{maxOutputTokens}'],
          <String>['--append-system-prompt', '{appendSystemPrompt}'],
        ]),
      );
      expect(qodercn.supportsOwnerSkipPermissions, isFalse);
      expect(qodercn.supportsSessionResume, isTrue);
      expect(qodercn.resumeFlag, '--resume');
      expect(qodercn.supportsProjectDirectory, isTrue);
      expect(qodercn.remoteSession, isTrue);
      expect(workbuddy.remoteSession, isTrue);
      expect(
        workbuddy.argvTemplate,
        containsAll(<String>['--output-format', 'stream-json']),
      );
      expect(workbuddy.streaming, isTrue);
      expect(opencode.remoteSession, isTrue);
    });

    test('危险开关只能作为带风险确认的结构化布尔字段，不能进模板或原始参数', () {
      final workbuddy = specById('workbuddy.run');
      expect(workbuddy.supportsOwnerSkipPermissions, isTrue);
      expect(workbuddy.supportsSessionResume, isTrue);
      expect(workbuddy.flagArgvGroups['skipPermissions'], <String>['-y']);
      expect(
        workbuddy.schemaFor('skipPermissions')?['type'],
        'boolean',
      );
      expect(
        (workbuddy.schemaFor('skipPermissions')?['x-lgroup'] as Map?)?['risk'],
        'high',
      );
      for (final spec in allSpecs()) {
        expect(spec.parameterNames, isNot(contains('resumeSession')));
        expect(spec.parameterNames, isNot(contains('sessionId')));
        expect(spec.parameterNames, isNot(contains('workingDirectory')));
        expect(spec.parameterNames, isNot(contains('projectDir')));
        // 每个 flagArgvGroups 的 key 必须是已声明的 boolean 参数，且带风险确认。
        for (final key in spec.flagArgvGroups.keys) {
          final schema = spec.schemaFor(key);
          expect(schema, isNotNull, reason: '${spec.id} 的开关 $key 没有 schema 定义');
          expect(schema!['type'], 'boolean', reason: '${spec.id} 的开关 $key 必须是布尔参数');
          final meta = schema['x-lgroup'];
          expect(meta, isA<Map>(), reason: '${spec.id} 的开关 $key 缺少 x-lgroup');
          expect(
            (meta as Map)['risk'],
            isNot('low'),
            reason: '${spec.id} 的开关 $key 必须标注风险等级',
          );
          expect(
            meta['requiresConfirm'],
            isTrue,
            reason: '${spec.id} 的开关 $key 必须要求确认',
          );
        }
      }
      expect(workbuddy.parameterNames, isNot(contains('projectId')));
    });

    test('工作目录只能由 owner 设置，且只在声明的动作上生效', () {
      final withWorkingDir = <String>{
        for (final spec in allSpecs())
          if (spec.supportsWorkingDirectory) spec.id,
      };
      expect(withWorkingDir, <String>{'wrangler.deploy', 'git.status'});
      for (final spec in allSpecs()) {
        if (!withWorkingDir.contains(spec.id)) {
          expect(
            spec.supportsWorkingDirectory,
            isFalse,
            reason: '${spec.id} 未声明需要工作目录',
          );
        }
      }
    });

    test('wrangler 动作不接模型参数，模板只含固定子命令', () {
      expect(specById('wrangler.whoami').argvTemplate, <String>['whoami']);
      expect(specById('wrangler.deploy').argvTemplate, <String>['deploy']);
      for (final id in <String>['wrangler.whoami', 'wrangler.deploy']) {
        expect(specById(id).parameterNames, isEmpty);
      }
    });

    test('项目目录只在声明了可选项目目录的动作上生效', () {
      final withProjectDir = <String>{
        for (final spec in allSpecs())
          if (spec.supportsProjectDirectory) spec.id,
      };
      expect(withProjectDir, <String>{
        'opencode.run',
        'qodercn.run',
        'workbuddy.run',
        'traecli.run',
        'traecli_intl.run',
      });
      // 目录只能由执行端按主题 projectId 解析，模型参数永远不能带路径。
      for (final spec in allSpecs()) {
        expect(spec.parameterNames, isNot(contains('workingDirectory')));
      }
    });

    test('所有外部应用能力都不可脚本化，且按写操作对待', () {
      for (final spec in allSpecs()) {
        expect(spec.scriptable, isFalse, reason: '${spec.id} 不能进只读脚本沙箱');
        // server-manager 的只读子动作（env/list/health/logs）不改变本机状态，
        // 允许 write=false；其余外部应用动作仍一律按写操作确认。
        if (spec.id.startsWith('server_manager.') && !spec.write) {
          continue;
        }
        expect(spec.write, isTrue, reason: '${spec.id} 启动程序应走写操作确认');
      }
    });

    test('说明文案非空，模板不含 shell 元字符与危险开关', () {
      final forbidden = <String>[
        '-y',
        '--auto',
        '--mcp-config',
        '--settings',
        '--add-dir',
        '--resume',
      ];
      for (final spec in allSpecs()) {
        expect(spec.label.trim(), isNotEmpty);
        expect(spec.description.trim(), isNotEmpty);
        expect(spec.argvTemplate, isNotEmpty);
        final tokens = <String>[
          ...spec.argvTemplate,
          for (final group in spec.optionalArgvGroups) ...group,
        ];
        for (final token in tokens) {
          for (final flag in forbidden) {
            expect(
              token.contains(flag),
              isFalse,
              reason: '${spec.id} 模板不应包含 $flag',
            );
          }
          expect(
            token,
            isNot(matches(RegExp(r'[;&|<>`$]'))),
            reason: '${spec.id} 模板不应含 shell 元字符',
          );
        }
        // 结构化开关只允许字面量片段，且绝不能含占位符或 shell 元字符。
        for (final group in spec.flagArgvGroups.values) {
          for (final token in group) {
            expect(
              token.contains('{'),
              isFalse,
              reason: '${spec.id} 开关片段不应带占位符',
            );
            expect(
              token,
              isNot(matches(RegExp(r'[;&|<>`$]'))),
              reason: '${spec.id} 开关片段不应含 shell 元字符',
            );
          }
        }
      }
    });
  });

  group('argv 模板渲染', () {
    test('占位符按传入值替换，字面量原样保留', () {
      final spec = specById('rustdesk.connect');
      expect(spec.renderArgv(<String, String>{'peerId': '12345678'}), <String>[
        '--connect',
        '12345678',
      ]);
    });

    test('未提供的占位符保留原样，便于执行端发现漏传参数', () {
      final spec = specById('workbuddy.run');
      final argv = spec.renderArgv(<String, String>{'instruction': '总结周报'});
      expect(argv[0], '-p');
      expect(argv[1], '总结周报');
      expect(argv, contains('{allowedTools}'));
    });

    test('参数值作为独立 argv 元素，不被 shell 解释', () {
      final spec = specById('rustdesk.connect');
      final argv = spec.renderArgv(<String, String>{'peerId': 'abc; rm -rf /'});
      expect(argv, <String>['--connect', 'abc; rm -rf /']);
    });
  });

  group('RustDesk 设备号 schema', () {
    test('接受纯数字与含下划线、点、短横线的自定义 ID', () {
      final properties =
          specById('rustdesk.connect').parameters['properties']
              as Map<String, dynamic>;
      final peerId = properties['peerId'] as Map<String, dynamic>;
      final pattern = RegExp(peerId['pattern'] as String);
      for (final id in <String>['123456789', 'abc_def-01', 'my.device-1']) {
        expect(pattern.hasMatch(id), isTrue, reason: '应接受 $id');
      }
      expect(pattern.hasMatch('ab'), isFalse);
      expect(pattern.hasMatch('bad id'), isFalse);
      expect(peerId['maxLength'], 64);
    });
  });

  group('Deskflow 键鼠共享', () {
    test('只有 client 动作；地址由宿主代写配置，不进命令行', () {
      // Deskflow 1.27 的 CLI 只接受 server / client 两个 coremode；主端自己
      // 起 server，派给分身的只有 client，地址写成隔离的 -s 配置文件。
      final client = specById('deskflow.client');
      expect(client.argvTemplate, <String>['client']);
      expect(
        client.parameterNames,
        containsAll(<String>['remoteHost', 'slotId', 'enabled']),
      );
      expect(client.argvTemplate, isNot(contains('{remoteHost}')));
      expect(
        allSpecs()
            .where((spec) => spec.id.startsWith('deskflow.'))
            .map((s) => s.id),
        <String>['deskflow.client'],
      );
    });

    test('启动类动作不等待退出、不读输出，避免把启动当连上', () {
      final spec = specById('deskflow.client');
      expect(spec.waitForExit, isFalse, reason: '不应等待常驻进程退出');
      expect(spec.captureOutput, isFalse, reason: '不应假装读到了会话结果');
      expect(spec.write, isTrue);
    });
  });

  group('结果模型', () {
    test('launched 视为成功，其余 outcome 均为失败', () {
      const success = AppInvokeResult(
        outcome: AppInvokeOutcome.launched,
        message: 'ok',
        elapsed: Duration.zero,
      );
      expect(success.ok, isTrue);

      for (final outcome in AppInvokeOutcome.values) {
        if (outcome == AppInvokeOutcome.launched) {
          continue;
        }
        expect(
          AppInvokeResult(
            outcome: outcome,
            message: outcome.name,
            elapsed: Duration.zero,
          ).ok,
          isFalse,
        );
      }
    });

    test('notInstalled 是一等公民的失败分支', () {
      expect(AppInvokeOutcome.values, contains(AppInvokeOutcome.notInstalled));
    });
  });
}
