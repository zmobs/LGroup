import 'package:lgroup_platform_core/platform_core.dart';
import 'package:test/test.dart';

void main() {
  test('平台目录包含桌面与鸿蒙，主终端为首项', () {
    expect(kTerminalPlatforms, isNotEmpty);
    expect(primaryPlatformId, 'windows');
    expect(terminalPlatformById('harmonyos')?.role, TerminalRole.primary);
    expect(terminalPlatformById('macos')?.role, TerminalRole.satellite);
  });

  test('终端兼容性按角色与平台分别限制', () {
    const compatibility = TerminalCompatibility(
      roles: <TerminalRole>{TerminalRole.primary},
      platforms: <String>{'windows'},
    );
    expect(compatibility.supports(TerminalRole.primary, 'windows'), isTrue);
    expect(compatibility.supports(TerminalRole.satellite, 'windows'), isFalse);
    expect(compatibility.supports(TerminalRole.primary, 'macos'), isFalse);
  });

  test('不声明限制时对任意角色与平台兼容', () {
    const compatibility = TerminalCompatibility();
    expect(compatibility.isUnrestricted, isTrue);
    expect(compatibility.supports(TerminalRole.satellite, 'linux'), isTrue);
  });
}
