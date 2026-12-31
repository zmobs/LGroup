import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/services/ctl/ctl_command_registry.dart';
import 'package:lgroup_app_kit/services/ctl/data_ctl_commands.dart';
import 'package:lgroup_app_kit/services/ctl/debug_ctl_commands.dart';
import 'package:lgroup_app_kit/services/ctl/hub_ctl_commands.dart';
import 'package:lgroup_app_kit/services/ctl/vault_ctl_commands.dart';
import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';

/// 每个一级导航分区必须映射到一个 CLI 功能域（files 由 ui 域承接）。
const Map<NavSectionId, String> kNavToCtlDomain = <NavSectionId, String>{
  NavSectionId.diary: 'diary',
  NavSectionId.reminders: 'reminders',
  NavSectionId.projects: 'projects',
  NavSectionId.files: 'ui',
  NavSectionId.vault: 'vault',
  NavSectionId.library: 'library',
  NavSectionId.plugins: 'plugins',
  NavSectionId.apps: 'apps',
  NavSectionId.tasks: 'tasks',
  NavSectionId.backup: 'backup',
  NavSectionId.cliAccess: 'vault',
  NavSectionId.dashboard: 'vision',
  NavSectionId.terminalPlatforms: 'terminals',
  NavSectionId.cloud: 'chat',
  NavSectionId.satelliteDialog: 'chat',
  NavSectionId.cloudRooms: 'rooms',
  NavSectionId.brain: 'brain',
};

/// 已完成命令注册的域（P0 调试 + P1 数据域）。P2/P3 域接入时同步补这里。
const Set<String> kImplementedCtlDomains = <String>{
  'debug',
  'reminders',
  'diary',
  'tasks',
  'backup',
  'settings',
  'vault',
  'hub',
};

void main() {
  test('every NavSectionId maps to a known CLI domain', () {
    for (final id in NavSectionId.values) {
      expect(
        kNavToCtlDomain.containsKey(id),
        isTrue,
        reason: '缺少分区 $id 的 CLI 域映射',
      );
      expect(kCtlDomains, contains(kNavToCtlDomain[id]));
    }
  });

  test('registered domains cover implemented set', () {
    final registry = CtlCommandRegistry();
    registry.registerAll(
      buildDebugCtlCommands(
        DebugCtlSources(
          appVersion: 'test',
          statusExtra: () => <String, Object?>{},
        ),
      ),
    );
    registry.registerAll(<CtlCommand>[
      ...buildReminderCtlCommands(() => null),
      ...buildDiaryCtlCommands(() => null, () => null),
      ...buildTaskCtlCommands(() => null),
      ...buildBackupCtlCommands(() => null),
      ...buildSettingsCtlCommands(),
      ...buildHubCtlCommands(),
      ...buildVaultCtlCommands(
        VaultCtlSources(passwords: () => null, folders: () => null),
      ),
    ]);
    final domains = registry.descriptors().map((d) => d.domain).toSet();
    expect(domains, containsAll(kImplementedCtlDomains));
    expect(registry.contains('debug.status'), isTrue);
    expect(registry.contains('debug.doctor'), isTrue);
    expect(registry.contains('debug.screenshot'), isTrue);
    expect(registry.contains('reminders.add'), isTrue);
    expect(registry.contains('diary.save'), isTrue);
    expect(registry.contains('hub.status'), isTrue);
    expect(registry.contains('hub.sync'), isTrue);
    expect(registry.contains('hub.peers'), isTrue);
    final names = registry.descriptors().map((d) => d.name).toList();
    expect(names.toSet().length, names.length);
  });
}
