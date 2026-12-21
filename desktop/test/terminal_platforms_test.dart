import 'package:dobuilder_app_kit/core/agent_platforms.dart';
import 'package:dobuilder_app_kit/core/terminal_platforms.dart';
import 'package:dobuilder_app_kit/services/apps/app_manager_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_catalog_fixture.dart';

/// 终端平台目录是「设置 → 终端平台」与应用「终端兼容性」标签的唯一数据源，
/// 这里守住它和配对目录、应用平台目录之间的对应关系。
void main() {
  test('主终端覆盖 Windows / 鸿蒙，分身覆盖 macOS / Linux / Windows', () {
    final ids = kTerminalPlatforms.map((platform) => platform.id).toList();
    expect(ids.toSet().length, ids.length, reason: '平台 id 必须唯一');

    final primary = kTerminalPlatforms
        .where((platform) => platform.role == TerminalRole.primary)
        .toList();
    expect(primary.map((platform) => platform.id), <String>[
      'windows',
      'harmonyos',
    ]);
    expect(
      primary.every(
        (platform) => platform.status == TerminalPlatformStatus.ready,
      ),
      isTrue,
    );

    final satellites = kTerminalPlatforms.where(
      (platform) => platform.role == TerminalRole.satellite,
    );
    expect(
      satellites.map((platform) => platform.id),
      containsAll(<String>['macos', 'linux']),
    );

    final harmony = terminalPlatformById('harmonyos');
    expect(harmony, isNotNull);
    expect(harmony!.role, TerminalRole.primary);
    expect(harmony.status, TerminalPlatformStatus.ready);
    expect(harmony.satelliteStatus, isNull);
    expect(terminalPlatformById('unknown'), isNull);
  });

  test('终端主终端列表按 Windows → 鸿蒙，分身列表按 macOS → Linux → Windows', () {
    expect(kPrimaryTerminalPlatforms.map((platform) => platform.id), <String>[
      'windows',
      'harmonyos',
    ]);
    expect(kSatelliteTerminalPlatforms.map((platform) => platform.id), <String>[
      'macos',
      'linux',
      'windows',
    ]);

    expect(
      terminalPlatformById('macos')!.satelliteStatus,
      TerminalPlatformStatus.ready,
    );
    expect(
      terminalPlatformById('linux')!.satelliteStatus,
      TerminalPlatformStatus.ready,
    );
    // Windows 主终端已支持，作为分身只出无头 worker，同样已就绪；
    // 鸿蒙只做主终端，不提供分身入口。
    expect(
      terminalPlatformById('windows')!.satelliteStatus,
      TerminalPlatformStatus.ready,
    );
    expect(terminalPlatformById('harmonyos')!.satelliteStatus, isNull);
  });

  test('已支持的分身平台必须在配对目录里同样已就绪', () {
    for (final platform in kTerminalPlatforms) {
      if (platform.satelliteStatus != TerminalPlatformStatus.ready) {
        continue;
      }
      final agent = agentPlatformById(platform.id);
      expect(agent, isNotNull, reason: '${platform.id} 不在 kAgentPlatforms 里');
      expect(agent!.ready, isTrue, reason: '${platform.id} 的配对就绪状态与终端平台目录不一致');
    }
  });

  test('每个应用平台都能映射到已支持的终端平台', () {
    for (final platformKey in AppPlatforms.all) {
      final platform = terminalPlatformForAppPlatform(platformKey);
      expect(platform, isNotNull, reason: '$platformKey 没有终端平台映射');
      expect(platform!.status, TerminalPlatformStatus.ready);
    }
    expect(terminalPlatformForAppPlatform('linux_64'), isNull);
  });

  test('应用目录声明的平台都在终端平台目录内', () {
    for (final app in testCatalog()) {
      for (final platformKey in app.platforms.keys) {
        if (platformKey == AppPlatforms.linux64) {
          // Linux 只用于无头执行端（server-manager），不进入终端平台目录。
          continue;
        }
        expect(
          terminalPlatformForAppPlatform(platformKey),
          isNotNull,
          reason: '${app.name} 声明了没有终端平台映射的 $platformKey',
        );
      }
    }
  });
}
