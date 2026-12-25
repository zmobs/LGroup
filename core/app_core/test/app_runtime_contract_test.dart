import 'package:lgroup_app_core/app_core.dart';
import 'package:test/test.dart';

import 'support/catalog_fixture.dart';

void main() {
  final definitions = loadSnapshotDefinitions();
  final views = catalogFixture();

  test('代码侧执行契约与目录定义一一对应', () {
    // 只保留运行时 `app.invoke` 契约、但有意不进应用页目录的例外。
    // `server_manager.*` 仍通过 app_runtime_contract 暴露给机器人 / 自动化，
    // 入口改为「扩展能力 → 服务」，不再出现在应用目录（见 AGENTS.md）。
    // 新增例外必须连同原因写在这里，否则视为漏定义。
    const contractOnlyExemptions = <String>{'server_manager'};
    final byId = <String, AppDefinition>{
      for (final definition in definitions) definition.id: definition,
    };
    final contractIds = <String>[
      for (final contract in kAppRuntimeContracts) contract.id,
    ];
    expect(contractIds.toSet(), hasLength(contractIds.length));
    for (final contract in kAppRuntimeContracts) {
      final definition = byId[contract.id];
      if (contractOnlyExemptions.contains(contract.id)) {
        expect(
          definition,
          isNull,
          reason: '${contract.id} 已有目录定义，应从 contractOnlyExemptions 删掉',
        );
        continue;
      }
      expect(definition, isNotNull, reason: '缺少应用定义 ${contract.id}');
      expect(
        definition!.capabilityPack,
        contract.id,
        reason: '${contract.id} 的定义没有通过 capabilityPack 关联执行契约',
      );
    }
    for (final definition in definitions) {
      if (definition.capabilityPack.isEmpty) {
        continue;
      }
      expect(
        contractIds,
        contains(definition.capabilityPack),
        reason: '${definition.id} 声明了 capabilityPack，但没有对应执行契约',
      );
    }
  });

  test('运行时视图只由定义 + 契约合成，不复制目录字段', () {
    for (final view in views) {
      final definition = definitions.firstWhere((item) => item.id == view.id);
      expect(view.name, definition.name);
      expect(view.description, definition.description);
      expect(view.launchable, definition.launchable);
      expect(view.managedInstall, definition.managedInstall);
      final expectedPlatforms = <String>{
        for (final platform in definition.detect.keys)
          if (AppPlatforms.keyForWire(platform) case final key?) key,
      };
      expect(view.platforms.keys.toSet(), expectedPlatforms);
      final contract = runtimeContractFor(
        definition.capabilityPack.isEmpty
            ? definition.id
            : definition.capabilityPack,
      );
      final expectedInvokes =
          contract?.invokes.map((spec) => spec.id).toList() ?? const <String>[];
      expect(view.invokes.map((spec) => spec.id).toList(), expectedInvokes);
    }
  });

  test('官方脚本渠道只来自代码契约，包引用渠道来自定义', () {
    final opencode = views.firstWhere((app) => app.id == 'opencode');
    final opencodeChannels = <String>{
      for (final channel in opencode.installChannels) channel.id,
    };
    expect(opencodeChannels, containsAll(<String>['npm', 'script']));

    final git = views.firstWhere((app) => app.id == 'git');
    expect(
      git.installChannels.map((channel) => channel.id),
      contains('winget'),
    );
    expect(
      git.installChannels.map((channel) => channel.id),
      isNot(contains('script')),
    );
  });

  test('pathCommand / processName 由定义合成到运行时视图', () {
    final wechat = views.firstWhere((app) => app.id == 'wechat');
    expect(wechat.processName, 'WeChat');
    expect(wechat.pathCommand, isEmpty);
    final git = views.firstWhere((app) => app.id == 'git');
    expect(git.pathCommand, 'git');
  });
}
