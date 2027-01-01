import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

void main() {
  group('parsePluginManifest', () {
    test('合法 manifest', () {
      final result = parsePluginManifest(mottoManifest());
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      final manifest = result.value!;
      expect(manifest.id, 'com.dobuilder.motto');
      expect(manifest.name, '座右铭');
      expect(manifest.version, const PluginVersion(1, 0, 0));
      expect(manifest.uiPath, 'ui.json');
      expect(manifest.minAppVersion, const PluginVersion(1, 2, 0));
      expect(manifest.uses, <String>['motto.load', 'motto.save', 'ui.close']);
      expect(manifest.dashboardContributionId, 'motto');
      expect(manifest.compatibility.roles, <PluginRole>{PluginRole.primary});
    });

    test('缺少必填字段时不可用', () {
      for (final key in <String>[
        'schemaVersion',
        'apiVersion',
        'id',
        'name',
        'version',
        'ui',
        'uses',
      ]) {
        final json = mottoManifest()..remove(key);
        final result = parsePluginManifest(json);
        expect(result.value, isNull, reason: key);
        expect(result.hasErrors, isTrue, reason: key);
      }
    });

    test('不支持的 schemaVersion / apiVersion', () {
      final schema = mottoManifest()..['schemaVersion'] = 2;
      expect(parsePluginManifest(schema).value, isNull);

      final api = mottoManifest()..['apiVersion'] = 2;
      expect(parsePluginManifest(api).value, isNull);
    });

    test('非法 id / 版本 / 空名称', () {
      final badId = mottoManifest()..['id'] = 'Motto';
      expect(parsePluginManifest(badId).value, isNull);

      final badVersion = mottoManifest()..['version'] = '1.0';
      expect(parsePluginManifest(badVersion).value, isNull);

      final emptyName = mottoManifest()..['name'] = '   ';
      expect(parsePluginManifest(emptyName).value, isNull);
    });

    test('UI 与 icon 必须是包内相对路径', () {
      for (final value in <String>[
        '/etc/ui.json',
        '../ui.json',
        r'C:\ui.json',
      ]) {
        final json = mottoManifest()..['ui'] = value;
        expect(parsePluginManifest(json).value, isNull, reason: value);
      }
      final icon = mottoManifest()..['icon'] = 'assets/icon.jpg';
      expect(parsePluginManifest(icon).value, isNull);
    });

    test('uses 非法或重复', () {
      final invalid = mottoManifest()
        ..['uses'] = <Object?>['motto.load', 'Bad Action'];
      expect(parsePluginManifest(invalid).value, isNull);

      final duplicate = mottoManifest()
        ..['uses'] = <Object?>['motto.load', 'motto.load', 'motto.save'];
      final result = parsePluginManifest(duplicate);
      expect(result.ok, isTrue);
      expect(result.value!.uses, <String>['motto.load', 'motto.save']);
      expect(result.hasWarnings, isTrue);

      final empty = mottoManifest()..['uses'] = <Object?>[];
      final emptyResult = parsePluginManifest(empty);
      expect(emptyResult.ok, isTrue);
      expect(emptyResult.value!.uses, isEmpty);
    });

    test('未知字段只记警告', () {
      final json = mottoManifest()..['extra'] = true;
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue);
      expect(result.warnings.single.path, 'manifest.extra');
    });

    test('兼容性非法角色', () {
      final json = mottoManifest()
        ..['compatibility'] = <String, Object?>{
          'roles': <Object?>['server'],
        };
      final result = parsePluginManifest(json);
      expect(result.value, isNull);
      expect(result.hasErrors, isTrue);
    });

    test('dashboard 可选且校验 contributionId', () {
      final without = mottoManifest()..remove('dashboard');
      expect(parsePluginManifest(without).ok, isTrue);

      final bad = mottoManifest()
        ..['dashboard'] = <String, Object?>{'contributionId': 42};
      expect(parsePluginManifest(bad).value, isNull);
    });

    test('toJson 能回写核心字段', () {
      final manifest = parsePluginManifest(mottoManifest()).value!;
      final json = manifest.toJson();
      expect(json['id'], 'com.dobuilder.motto');
      expect(json['version'], '1.0.0');
      expect(json['uses'], <String>['motto.load', 'motto.save', 'ui.close']);
    });

    test('changelog 可选并原样回写', () {
      final without = parsePluginManifest(mottoManifest()).value!;
      expect(without.changelog, isEmpty);
      expect(without.toJson().containsKey('changelog'), isFalse);

      final json = mottoManifest()
        ..['changelog'] = '修复崩溃\n新增到期时间';
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.changelog, '修复崩溃\n新增到期时间');
      expect(result.value!.toJson()['changelog'], '修复崩溃\n新增到期时间');

      final tooLong = mottoManifest()..['changelog'] = 'x' * 4001;
      expect(parsePluginManifest(tooLong).hasErrors, isTrue);
    });

    test('缺省 kind=ui、render=declarative，ui 必需', () {
      final result = parsePluginManifest(mottoManifest());
      expect(result.value!.kind, PluginKind.ui);
      expect(result.value!.render, PluginUiRender.declarative);
      expect(result.value!.isDeclarativeUi, isTrue);
      expect(result.value!.uiPath, 'ui.json');
      expect(result.value!.permissions, isEmpty);
    });

    test('旧 uiKind=declarative / script 按兼容别名读取', () {
      final declarative = parsePluginManifest(mottoManifest()).value!;
      expect(declarative.kind, PluginKind.ui);
      expect(declarative.render, PluginUiRender.declarative);

      final script = mottoManifest()
        ..['uiKind'] = 'script'
        ..remove('ui')
        ..['runtime'] = <String, Object?>{'entry': 'main.js'};
      final scriptResult = parsePluginManifest(script);
      expect(scriptResult.ok, isTrue, reason: scriptResult.issues.join('\n'));
      expect(scriptResult.value!.render, PluginUiRender.script);
      expect(scriptResult.value!.isScriptUi, isTrue);
    });

    test('uiKind=builtin / web 已移除，直接报错', () {
      for (final removed in <String>['builtin', 'web']) {
        final result = parsePluginManifest(
          mottoManifest()..['uiKind'] = removed,
        );
        expect(result.value, isNull, reason: removed);
        expect(result.hasErrors, isTrue, reason: removed);
      }
    });

    test('未知 uiKind 直接拒绝', () {
      final json = mottoManifest()..['uiKind'] = 'native';
      final result = parsePluginManifest(json);
      expect(result.value, isNull);
      expect(result.hasErrors, isTrue);
    });

    test('builtinId 已移除，只记未知字段警告', () {
      final json = mottoManifest()..['builtinId'] = 'motto';
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue);
      expect(result.hasWarnings, isTrue);
      expect(result.warnings.single.path, 'manifest.builtinId');
    });

    test('kind=capability 不要求 ui，且不能声明 ui / render', () {
      final base = mottoManifest()
        ..['kind'] = 'capability'
        ..remove('ui')
        ..remove('uiKind')
        ..['uses'] = <Object?>['ui.close'];
      final ok = parsePluginManifest(base);
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));
      expect(ok.value!.kind, PluginKind.capability);
      expect(ok.value!.isCapability, isTrue);
      expect(ok.value!.uiPath, isNull);

      expect(
        parsePluginManifest(
          mottoManifest()
            ..['kind'] = 'capability'
            ..remove('uiKind'),
        ).hasErrors,
        isTrue,
        reason: 'capability 声明了 ui',
      );
      expect(
        parsePluginManifest(base..['render'] = 'script').hasErrors,
        isTrue,
        reason: 'capability 声明了 render',
      );
    });

    test('kind=capability 可用 runtime+actions 实现并提供宿主动作', () {
      final result = parsePluginManifest(<String, Object?>{
        'schemaVersion': 1,
        'apiVersion': 1,
        'id': 'com.example.browserprovider',
        'name': '浏览器提供者',
        'version': '1.0.0',
        'uses': <String>[],
        'kind': 'capability',
        'runtime': <String, Object?>{'entry': 'main.js'},
        'actions': <String>['browser.open'],
        'provides': <String>['browser.open'],
      });
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.isCapability, isTrue);
      expect(result.value!.provides, <String>['browser.open']);
      expect(result.value!.scriptActions, <String>['browser.open']);
      expect(result.value!.runtimePath, 'main.js');
    });

    test('requiresComponents 声明可选组件前置依赖并校验非法项', () {
      final valid = mottoManifest()
        ..['requiresComponents'] = <Object?>['cef', 'ffmpeg'];
      final ok = parsePluginManifest(valid);
      expect(ok.hasErrors, isFalse);
      expect(ok.value!.requiresComponents, <String>['cef', 'ffmpeg']);
      expect(ok.value!.toJson()['requiresComponents'], <String>[
        'cef',
        'ffmpeg',
      ]);

      final defaulted = parsePluginManifest(mottoManifest());
      expect(defaulted.value!.requiresComponents, isEmpty);
      expect(
        defaulted.value!.toJson().containsKey('requiresComponents'),
        false,
      );

      final notList = mottoManifest()..['requiresComponents'] = 'cef';
      expect(parsePluginManifest(notList).hasErrors, isTrue);

      final invalid = mottoManifest()
        ..['requiresComponents'] = <Object?>['Bad Id', 3];
      final result = parsePluginManifest(invalid);
      expect(result.hasErrors, isTrue);
      expect(
        result.issues.where(
          (issue) => issue.path.contains('requiresComponents'),
        ),
        hasLength(2),
      );

      final duplicate = mottoManifest()
        ..['requiresComponents'] = <Object?>['cef', ' cef '];
      final warned = parsePluginManifest(duplicate);
      expect(warned.hasErrors, isFalse);
      expect(warned.value!.requiresComponents, <String>['cef']);
      expect(
        warned.issues.any(
          (issue) =>
              issue.path.contains('requiresComponents') &&
              issue.severity == PluginIssueSeverity.warning,
        ),
        isTrue,
      );
    });

    test('provides 校验：必须是可提供动作且有同名 actions 实现', () {
      final base = <String, Object?>{
        'schemaVersion': 1,
        'apiVersion': 1,
        'id': 'com.example.browserprovider',
        'name': '浏览器提供者',
        'version': '1.0.0',
        'uses': <String>[],
        'kind': 'capability',
        'runtime': <String, Object?>{'entry': 'main.js'},
      };
      final missingAction = parsePluginManifest(<String, Object?>{
        ...base,
        'actions': <String>['other.action'],
        'provides': <String>['browser.open'],
      });
      expect(missingAction.hasErrors, isTrue);

      final unknown = parsePluginManifest(<String, Object?>{
        ...base,
        'actions': <String>['motto.load'],
        'provides': <String>['motto.load'],
      });
      expect(unknown.hasErrors, isTrue);

      final alsoUses = parsePluginManifest(<String, Object?>{
        ...base,
        'uses': <String>['browser.open'],
        'actions': <String>['browser.open'],
        'provides': <String>['browser.open'],
      });
      expect(alsoUses.hasErrors, isTrue);
    });

    test('render 与 uiKind 冲突时报错，只写 render 时警告', () {
      final conflict = mottoManifest()..['render'] = 'script';
      expect(parsePluginManifest(conflict).hasErrors, isTrue);

      final renderOnly = mottoManifest()
        ..remove('uiKind')
        ..['render'] = 'declarative';
      final result = parsePluginManifest(renderOnly);
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.hasWarnings, isTrue);
    });

    test('permissions 只收已知权限，未知项记警告', () {
      final json = mottoManifest()
        ..['permissions'] = <Object?>['storage', 'network', 'unknown']
        ..['networkHosts'] = <Object?>['api.example.com'];
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue);
      expect(result.value!.permissions, <String>['storage', 'network']);
      expect(
        result.warnings.map((issue) => issue.path),
        contains('manifest.permissions[2]'),
      );
      expect(
        result.warnings.any((issue) => issue.message.contains('没有被任何 uses 动作')),
        isTrue,
      );

      final notList = mottoManifest()..['permissions'] = 'storage';
      expect(parsePluginManifest(notList).value, isNull);
    });

    test('satellite 声明解析平台、能力与运行身份，并校验权限配套', () {
      final json = mottoManifest()
        ..['permissions'] = <Object?>['satellite']
        ..['satellite'] = <String, Object?>{
          'platforms': <Object?>['linux'],
          'capabilities': <Object?>['systemd.units', 'apps.deploy'],
          'privilege': 'root',
          'reason': '部署并管理 Go 应用',
        };
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      final satellite = result.value!.satellite!;
      expect(result.value!.needsSatellite, isTrue);
      expect(satellite.platforms, <String>['linux']);
      expect(satellite.capabilities, <String>['systemd.units', 'apps.deploy']);
      expect(satellite.requiresRoot, isTrue);
      expect(satellite.reason, '部署并管理 Go 应用');
      expect(
        result.value!.toJson()['satellite'],
        <String, Object?>{
          'platforms': <String>['linux'],
          'capabilities': <String>['systemd.units', 'apps.deploy'],
          'privilege': 'root',
          'reason': '部署并管理 Go 应用',
        },
      );

      // 缺 satellite 权限或缺少配置块都不允许加载。
      final missingPermission = mottoManifest()
        ..['satellite'] = <String, Object?>{
          'platforms': <Object?>['linux'],
          'capabilities': <Object?>['systemd.units'],
        };
      expect(parsePluginManifest(missingPermission).value, isNull);

      final missingSpec = mottoManifest()
        ..['permissions'] = <Object?>['satellite'];
      expect(parsePluginManifest(missingSpec).value, isNull);

      // 平台、能力 id、privilege 非法都要报错。
      final badPlatform = mottoManifest()
        ..['permissions'] = <Object?>['satellite']
        ..['satellite'] = <String, Object?>{
          'platforms': <Object?>['android'],
          'capabilities': <Object?>['systemd.units'],
        };
      expect(parsePluginManifest(badPlatform).value, isNull);

      final badCapability = mottoManifest()
        ..['permissions'] = <Object?>['satellite']
        ..['satellite'] = <String, Object?>{
          'platforms': <Object?>['linux'],
          'capabilities': <Object?>['../shell'],
        };
      expect(parsePluginManifest(badCapability).value, isNull);

      final badPrivilege = mottoManifest()
        ..['permissions'] = <Object?>['satellite']
        ..['satellite'] = <String, Object?>{
          'platforms': <Object?>['linux'],
          'capabilities': <Object?>['systemd.units'],
          'privilege': 'admin',
        };
      expect(parsePluginManifest(badPrivilege).value, isNull);
    });

    test('library.shared 必须搭配 library，未消费的权限记警告', () {
      final missingBase = mottoManifest()
        ..['permissions'] = <Object?>['library.shared'];
      final missingBaseResult = parsePluginManifest(missingBase);
      expect(missingBaseResult.value, isNull);
      expect(
        missingBaseResult.errors.map((issue) => issue.message),
        contains('声明 library.shared 时必须同时声明 permissions 里的 library'),
      );

      final unused = mottoManifest()
        ..['permissions'] = <Object?>['library', 'library.shared'];
      final unusedResult = parsePluginManifest(unused);
      expect(unusedResult.ok, isTrue);
      expect(
        unusedResult.warnings.any(
          (issue) => issue.message.contains('权限「library」没有被任何 uses 动作'),
        ),
        isTrue,
      );

      final used = mottoManifest()
        ..['permissions'] = <Object?>['library', 'library.shared']
        ..['uses'] = <Object?>['library.items.list', 'ui.close'];
      final usedResult = parsePluginManifest(used);
      expect(usedResult.ok, isTrue, reason: usedResult.issues.join('\n'));
      expect(
        usedResult.warnings.where(
          (issue) => issue.message.contains('没有被任何 uses 动作'),
        ),
        isEmpty,
      );
    });

    test('script 界面不需要 ui.json，但必须声明 runtime.entry', () {
      final json = mottoManifest()
        ..['uiKind'] = 'script'
        ..remove('ui')
        ..['runtime'] = <String, Object?>{'entry': 'main.js'};
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.render, PluginUiRender.script);
      expect(result.value!.uiPath, isNull);
      expect(result.value!.runtimePath, 'main.js');

      final missingRuntime = mottoManifest()
        ..['uiKind'] = 'script'
        ..remove('ui');
      final missingResult = parsePluginManifest(missingRuntime);
      expect(missingResult.value, isNull);
      expect(missingResult.hasErrors, isTrue);
    });

    test('declarative 可以声明 QuickJS 逻辑入口与脚本动作', () {
      final json = mottoManifest()
        ..['runtime'] = <String, Object?>{'entry': 'main.js'}
        ..['actions'] = <Object?>['generate', 'save'];
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.runtimePath, 'main.js');
      expect(result.value!.scriptActions, <String>['generate', 'save']);
    });

    test('脚本动作不能与宿主动作重名，且必须配 runtime', () {
      final duplicate = mottoManifest()
        ..['runtime'] = <String, Object?>{'entry': 'main.js'}
        ..['actions'] = <Object?>['motto.load'];
      final duplicateResult = parsePluginManifest(duplicate);
      expect(duplicateResult.value, isNull);
      expect(duplicateResult.hasErrors, isTrue);

      final missingRuntime = mottoManifest()
        ..['actions'] = <Object?>['generate'];
      expect(parsePluginManifest(missingRuntime).value, isNull);

      final duplicateAction = mottoManifest()
        ..['runtime'] = <String, Object?>{'entry': 'main.js'}
        ..['actions'] = <Object?>['generate', 'generate'];
      final duplicateActionResult = parsePluginManifest(duplicateAction);
      expect(duplicateActionResult.ok, isTrue);
      expect(duplicateActionResult.value!.scriptActions, <String>['generate']);
      expect(duplicateActionResult.hasWarnings, isTrue);
    });

    test('networkHosts 校验主机模式并要求 network 权限', () {
      final json = mottoManifest()
        ..['permissions'] = <Object?>['network']
        ..['networkHosts'] = <Object?>[
          'api.example.com',
          '*.example.org',
          '*.example.org',
          'http://bad.example.com',
          '*',
        ];
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue);
      expect(result.value!.networkHosts, <String>[
        'api.example.com',
        '*.example.org',
      ]);
      expect(
        result.warnings.map((issue) => issue.path),
        containsAll(<String>[
          'manifest.networkHosts[2]',
          'manifest.networkHosts[3]',
          'manifest.networkHosts[4]',
        ]),
      );

      final missingPermission = mottoManifest()
        ..['networkHosts'] = <Object?>['api.example.com'];
      final missingResult = parsePluginManifest(missingPermission);
      expect(missingResult.ok, isTrue);
      expect(missingResult.hasWarnings, isTrue);
    });

    test('保留 id 判定', () {
      expect(isReservedPluginId('com.dobuilder.cleaner'), isTrue);
      expect(isReservedPluginId('com.dobuilder2.demo'), isFalse);
      expect(isReservedPluginId('com.example.demo'), isFalse);
    });

    test('dashboard.panels 解析面板、卡片与 tick', () {
      final json = mottoManifest()
        ..['runtime'] = <String, Object?>{'entry': 'main.js'}
        ..['actions'] = <Object?>['status', 'load', 'save']
        ..['uses'] = <Object?>['ui.close']
        ..['dashboard'] = <String, Object?>{
          'panels': <Object?>[
            <String, Object?>{
              'id': 'deepseek_peak',
              'title': 'DeepSeek 时段',
              'description': '高峰/空闲与倒计时',
              'icon': 'schedule',
              'group': 'DeepSeek',
              'priority': 31,
              'display': 'dsl',
              'card': 'card.json',
              'settings': 'ui.json',
              'metrics': <Object?>['deepseek_peak.switchAt'],
              'dataSource': 'deepseek_peak',
              'tick': <String, Object?>{
                'action': 'status',
                'intervalSeconds': 30,
              },
            },
          ],
        };
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      final panel = result.value!.dashboardPanels.single;
      expect(panel.id, 'deepseek_peak');
      expect(panel.display, PluginDashboardDisplay.dsl);
      expect(panel.cardPath, 'card.json');
      expect(panel.settingsPath, 'ui.json');
      expect(panel.metricIds, <String>['deepseek_peak.switchAt']);
      expect(panel.dataSource, 'deepseek_peak');
      expect(panel.tick!.action, 'status');
      expect(panel.tick!.intervalSeconds, 30);
      expect(result.value!.toJson()['dashboard'], isA<Map<String, Object?>>());
    });

    test('dashboard 面板校验 id、display、路径与 tick', () {
      Map<String, Object?> panel(Map<String, Object?> overrides) =>
          <String, Object?>{
            'id': 'demo_panel',
            'title': '演示',
            'display': 'dsl',
            'card': 'card.json',
            ...overrides,
          };

      final cases = <Map<String, Object?>>[
        panel(<String, Object?>{'id': 'Bad-Panel'}),
        panel(<String, Object?>{'display': 'customBuiltin'}),
        panel(<String, Object?>{'display': 'dsl', 'card': null}),
        panel(<String, Object?>{'card': '../card.json'}),
        panel(<String, Object?>{'settings': 'C:/ui.json'}),
        panel(<String, Object?>{'dataSource': 'bad/source'}),
        panel(<String, Object?>{
          'tick': <String, Object?>{'action': 'missing', 'intervalSeconds': 30},
        }),
        panel(<String, Object?>{
          'tick': <String, Object?>{'action': 'status', 'intervalSeconds': 0},
        }),
      ];
      for (final item in cases) {
        final json = mottoManifest()
          ..['runtime'] = <String, Object?>{'entry': 'main.js'}
          ..['actions'] = <Object?>['status']
          ..['dashboard'] = <String, Object?>{
            'panels': <Object?>[item],
          };
        expect(parsePluginManifest(json).value, isNull, reason: '$item');
      }
    });

    test('dashboard 面板 id 重复与数量上限', () {
      final duplicate = mottoManifest()
        ..['dashboard'] = <String, Object?>{
          'panels': <Object?>[
            <String, Object?>{'id': 'same', 'title': 'A'},
            <String, Object?>{'id': 'same', 'title': 'B'},
          ],
        };
      expect(parsePluginManifest(duplicate).value, isNull);

      final tooMany = mottoManifest()
        ..['dashboard'] = <String, Object?>{
          'panels': <Object?>[
            for (var index = 0; index < 13; index++)
              <String, Object?>{'id': 'p$index', 'title': 'P$index'},
          ],
        };
      expect(parsePluginManifest(tooMany).value, isNull);
    });

    test('native sidecar 声明可解析并回写', () {
      final json = mottoManifest()
        ..['permissions'] = <Object?>['native', 'input.keyboard']
        ..['native'] = <String, Object?>{
          'kind': 'sidecar',
          'abiVersion': 1,
          'artifacts': <Object?>[
            <String, Object?>{
              'platform': 'windows',
              'arch': 'x64',
              'entry': 'native/win-x64/host.exe',
              'sha256': 'a' * 64,
            },
          ],
          'capabilities': <Object?>['input.keyboard'],
        };
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      final native = result.value!.native!;
      expect(native.kind, 'sidecar');
      expect(native.abiVersion, kSupportedNativeAbiVersion);
      expect(native.capabilities, <String>['input.keyboard']);
      final artifact = native.artifactFor(platformId: 'windows', archId: 'x64');
      expect(artifact?.entry, 'native/win-x64/host.exe');
      expect(result.value!.toJson()['native'], isA<Map<String, Object?>>());
    });

    test('native 拒绝 DLL、错误能力与 Windows 非 exe 入口', () {
      final dll = mottoManifest()
        ..['permissions'] = <Object?>['native']
        ..['native'] = <String, Object?>{
          'kind': 'dll',
          'abiVersion': 1,
          'artifacts': <Object?>[
            <String, Object?>{
              'platform': 'windows',
              'arch': 'x64',
              'entry': 'native/host.dll',
            },
          ],
        };
      expect(parsePluginManifest(dll).value, isNull);

      final capability = mottoManifest()
        ..['permissions'] = <Object?>['native']
        ..['native'] = <String, Object?>{
          'kind': 'sidecar',
          'abiVersion': 1,
          'artifacts': <Object?>[
            <String, Object?>{
              'platform': 'windows',
              'arch': 'x64',
              'entry': 'native/host.exe',
            },
          ],
          'capabilities': <Object?>['input.keyboard'],
        };
      expect(parsePluginManifest(capability).value, isNull);

      final wrongEntry = mottoManifest()
        ..['permissions'] = <Object?>['native']
        ..['native'] = <String, Object?>{
          'kind': 'sidecar',
          'abiVersion': 1,
          'artifacts': <Object?>[
            <String, Object?>{
              'platform': 'windows',
              'arch': 'x64',
              'entry': 'native/host',
            },
          ],
        };
      expect(parsePluginManifest(wrongEntry).value, isNull);
    });

    test('requires.hostFeatures 合法通过并回写', () {
      final json = mottoManifest()
        ..['requires'] = <String, Object?>{
          'hostFeatures': <Object?>[
            'ui.action.multi',
            'ui.list.sortFilterSearch',
          ],
        };
      final result = parsePluginManifest(json);
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.hostFeatures, <String>[
        'ui.action.multi',
        'ui.list.sortFilterSearch',
      ]);
      expect(result.value!.toJson()['requires'], <String, Object?>{
        'hostFeatures': <String>[
          'ui.action.multi',
          'ui.list.sortFilterSearch',
        ],
      });

      final defaulted = parsePluginManifest(mottoManifest());
      expect(defaulted.value!.hostFeatures, isEmpty);
      expect(defaulted.value!.toJson().containsKey('requires'), isFalse);
    });

    test('requires.hostFeatures 未知特性/非法声明报错', () {
      final unknown = mottoManifest()
        ..['requires'] = <String, Object?>{
          'hostFeatures': <Object?>['ui.future.feature'],
        };
      final unknownResult = parsePluginManifest(unknown);
      expect(unknownResult.hasErrors, isTrue);
      expect(
        unknownResult.errors.any(
          (issue) =>
              issue.path == 'manifest.requires.hostFeatures[0]' &&
              issue.message.contains('宿主不支持'),
        ),
        isTrue,
      );

      final notList = mottoManifest()
        ..['requires'] = <String, Object?>{
          'hostFeatures': 'ui.action.multi',
        };
      expect(parsePluginManifest(notList).hasErrors, isTrue);

      final notObject = mottoManifest()..['requires'] = <Object?>['ui.action.multi'];
      expect(parsePluginManifest(notObject).hasErrors, isTrue);

      for (final bad in const <Object?>['', 'UI.Action', 42]) {
        final json = mottoManifest()
          ..['requires'] = <String, Object?>{
            'hostFeatures': <Object?>[bad],
          };
        final result = parsePluginManifest(json);
        expect(result.hasErrors, isTrue, reason: '$bad');
        expect(
          result.errors.any(
            (issue) => issue.path == 'manifest.requires.hostFeatures[0]',
          ),
          isTrue,
          reason: '$bad',
        );
      }
    });
  });
}
