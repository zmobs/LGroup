import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

AppDefinition _definition(Map<String, dynamic> extra) {
  return AppDefinition.tryParse(<String, dynamic>{
    'id': 'workbuddy',
    'version': '1.0.0',
    'name': 'WorkBuddy',
    'source': 'builtin',
    'kind': 'smart',
    ...extra,
  })!;
}

void main() {
  test('surfaces: [component] 标记为可选系统组件', () {
    final definition = _definition(<String, dynamic>{
      'launchable': false,
      'surfaces': <String>['component'],
    });
    expect(definition.isComponent, isTrue);
    expect(definition.hasGuiSurface, isFalse);
    expect(definition.hasCliSurface, isFalse);

    final app = _definition(<String, dynamic>{'launchable': true});
    expect(app.isComponent, isFalse);
    expect(app.hasGuiSurface, isTrue);
  });
  test('旧定义按 capabilityPack 派生独立智能体与 cli 能力面', () {
    final definition = _definition(<String, dynamic>{
      'capabilityPack': 'workbuddy',
      'launchable': true,
    });
    expect(
      definition.effectiveSurfaces,
      containsAll(<AppSurface>[AppSurface.gui, AppSurface.cli]),
    );
    expect(definition.effectiveAgents, hasLength(1));
    expect(definition.effectiveAgents.single.id, 'workbuddy.cli');
    expect(definition.effectiveAgents.single.install, AppAgentInstall.external);
  });

  test('新定义保留 surfaces / agents / familyId 并可回写 JSON', () {
    final definition = _definition(<String, dynamic>{
      'capabilityPack': 'workbuddy',
      'launchable': true,
      'familyId': 'workbuddy-family',
      'surfaces': <String>['gui', 'cli'],
      'agents': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'workbuddy.codebuddy',
          'name': 'CodeBuddy CLI',
          'capabilityPack': 'workbuddy',
          'install': 'bundled',
          'bundledPaths': <String>['{appDir}/versions/*/cli/bin/codebuddy'],
          'login': 'inherit',
          'dialogModes': <String>['cli'],
        },
      ],
    });
    expect(definition.effectiveFamilyId, 'workbuddy-family');
    final agent = definition.effectiveAgents.single;
    expect(agent.install, AppAgentInstall.bundled);
    expect(agent.login, 'inherit');
    expect(agent.bundledPaths, hasLength(1));

    final roundTrip = AppDefinition.tryParse(definition.toJson())!;
    expect(roundTrip.effectiveFamilyId, 'workbuddy-family');
    expect(roundTrip.effectiveAgents.single.id, 'workbuddy.codebuddy');
    expect(roundTrip.effectiveSurfaces, hasLength(2));
  });

  test('同族不同区域条目并存：region 解析、序列化不丢且不做互斥', () {
    final cn = _definition(<String, dynamic>{
      'id': 'traecli',
      'familyId': 'trae',
      'region': 'cn',
      'capabilityPack': 'traecli',
    });
    final intl = _definition(<String, dynamic>{
      'id': 'traecli_intl',
      'familyId': 'trae',
      'region': 'intl',
      'capabilityPack': 'traecli_intl',
    });
    expect(cn.region, AppRegion.cn);
    expect(cn.region.label, '中国版');
    expect(intl.region, AppRegion.intl);
    expect(intl.region.label, '国际版');
    expect(cn.id, isNot(intl.id));
    expect(cn.effectiveFamilyId, intl.effectiveFamilyId);

    final cnRoundTrip = AppDefinition.tryParse(cn.toJson())!;
    final intlRoundTrip = AppDefinition.tryParse(intl.toJson())!;
    expect(cnRoundTrip.region, AppRegion.cn);
    expect(intlRoundTrip.region, AppRegion.intl);
    expect(cn.toJson()['region'], 'cn');

    final neutral = _definition(<String, dynamic>{'id': 'plain'});
    expect(neutral.region, AppRegion.neutral);
    expect(neutral.toJson().containsKey('region'), isFalse);
    expect(AppRegion.parse('global'), AppRegion.intl);
    expect(AppRegion.parse('unknown'), AppRegion.neutral);
  });

  test('内置智能体按 {appDir} 通配取最新版本', () async {
    final root = await Directory.systemTemp.createTemp('app_agent_');
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final oldFile = File(
      p.join(root.path, 'versions', '5.9.0', 'cli', 'bin', 'codebuddy'),
    );
    final newFile = File(
      p.join(root.path, 'versions', '5.13.2', 'cli', 'bin', 'codebuddy'),
    );
    await oldFile.create(recursive: true);
    await newFile.create(recursive: true);
    await newFile.setLastModified(
      DateTime.now().add(const Duration(minutes: 1)),
    );

    final resolved = resolveBundledAgent(
      AppAgentBinding(
        id: 'workbuddy.codebuddy',
        install: AppAgentInstall.bundled,
        bundledPaths: <String>['{appDir}/versions/*/cli/bin/codebuddy'],
      ),
      appExecutable: p.join(root.path, 'WorkBuddy.exe'),
    );
    expect(resolved, isNotNull);
    expect(resolved!.path, newFile.path);
    expect(resolved.runnable, isFalse);
  });

  test('内置 Node 脚本入口按 shebang 视为可执行', () async {
    final root = await Directory.systemTemp.createTemp('app_agent_node_');
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final script = File(
      p.join(root.path, 'versions', '5.13.2', 'cli', 'bin', 'codebuddy'),
    )..createSync(recursive: true);
    await script.writeAsString('#!/usr/bin/env node\n');

    final resolved = resolveBundledAgent(
      AppAgentBinding(
        id: 'workbuddy.codebuddy',
        install: AppAgentInstall.bundled,
        bundledPaths: <String>['{appDir}/versions/*/cli/bin/codebuddy'],
      ),
      appExecutable: p.join(root.path, 'WorkBuddy.exe'),
    );
    expect(resolved, isNotNull);
    expect(resolved!.runnable, isTrue);
  });
}
