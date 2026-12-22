import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';
import 'package:test/test.dart';

void main() {
  group('buildInstallCommand', () {
    test('macOS 生成 curl 引导脚本命令并带平台与架构', () {
      final command = buildInstallCommand(
        serverUrl: 'https://chat.example.com/',
        platform: 'macos',
        code: '428137',
        arch: 'arm64',
      );
      expect(
        command,
        "curl -fsSL 'https://chat.example.com/api/artifacts/install.sh' | "
        "bash -s -- --server 'https://chat.example.com' "
        "--code '428137' --platform 'macos' --arch 'arm64'",
      );
    });

    test('Linux 未指定架构时不带 --arch', () {
      final command = buildInstallCommand(
        serverUrl: 'https://chat.example.com',
        platform: 'linux',
        code: '428137',
      );
      expect(command, isNot(contains('--arch')));
      expect(command, contains("--platform 'linux'"));
      expect(command, contains("--code '428137'"));
    });

    test('Windows 生成 PowerShell 引导命令', () {
      final command = buildInstallCommand(
        serverUrl: 'https://chat.example.com',
        platform: 'windows',
        code: '428137',
        arch: 'x64',
      );
      expect(
        command,
        startsWith('powershell -NoProfile -ExecutionPolicy Bypass'),
      );
      expect(
        command,
        contains("(irm 'https://chat.example.com/api/artifacts/install.ps1')"),
      );
      expect(command, contains("-Server 'https://chat.example.com'"));
      expect(command, contains("-Code '428137'"));
      expect(command, contains("-Platform 'windows'"));
      expect(command, contains("-Arch 'x64'"));
    });

    test('平台不支持或参数缺失返回空串', () {
      expect(
        buildInstallCommand(
          serverUrl: 'https://chat.example.com',
          platform: 'android',
          code: '428137',
        ),
        isEmpty,
      );
      expect(
        buildInstallCommand(serverUrl: '', platform: 'linux', code: '428137'),
        isEmpty,
      );
      expect(
        buildInstallCommand(
          serverUrl: 'https://chat.example.com',
          platform: 'linux',
          code: '  ',
        ),
        isEmpty,
      );
    });
  });

  group('buildJoinCommand', () {
    test('生成短链邀请命令，curl 与 wget 两种写法', () {
      expect(
        buildJoinCommand(
          serverUrl: 'https://chat.example.com/',
          code: 'k7m2x9abcd',
        ),
        "curl -fsSL 'https://chat.example.com/j/k7m2x9abcd' | sh",
      );
      expect(
        buildJoinCommand(
          serverUrl: 'https://chat.example.com',
          code: 'k7m2x9abcd',
          wget: true,
        ),
        "wget -qO- 'https://chat.example.com/j/k7m2x9abcd' | sh",
      );
    });

    test('服务器或邀请码为空返回空串', () {
      expect(buildJoinCommand(serverUrl: '', code: 'k7m2x9abcd'), isEmpty);
      expect(
        buildJoinCommand(serverUrl: 'https://chat.example.com', code: '  '),
        isEmpty,
      );
    });
  });
}
