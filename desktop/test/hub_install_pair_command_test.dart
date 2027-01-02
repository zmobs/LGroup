import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup/screens/hub_install_pair_command.dart';

String _validHubKey() => base64Encode(List<int>.filled(32, 7));

void main() {
  final hubKey = _validHubKey();

  group('resolveHubPairOptions / buildHubSatelliteInstallCommand', () {
    test('Hub 公钥非法或身份缺失时给出引导而不是无效命令', () {
      final invalid = resolveHubPairOptions(
        connected: true,
        hubId: 'hub_1',
        hubKey: 'not-base64!',
      );
      expect(invalid.isReady, isFalse);
      expect(invalid.guidance, contains('不合法'));

      final missing = resolveHubPairOptions(connected: true, hubId: 'hub_1');
      expect(missing.isReady, isFalse);
      expect(missing.guidance, contains('尚未就绪'));
    });

    test(
      'buildHubSatelliteInstallCommand Linux 含安装码、Hub 配对与 join code 及可选参数',
      () {
        final command = buildHubSatelliteInstallCommand(
          serverUrl: 'https://chat.example.com/',
          installCode: 'install-code-1',
          platform: 'linux',
          arch: 'x64',
          hubId: 'hub_1',
          hubKey: hubKey,
          hubKeyId: 'key_1',
          hubJoinCode: 'join-code-abcdef',
          relayUrl: 'wss://chat.example.com/api/hub/relay',
          relayToken: 'relay-secret',
          backupEnabled: true,
          backupUrl: 'https://chat.example.com',
          backupToken: 'backup-secret',
          backupInterval: '600',
          blobStageUrl: 'https://chat.example.com',
          blobStageToken: 'blob-secret',
          blobStageThreshold: '4194304',
        );
        expect(command, startsWith('curl -fsSL '));
        expect(command, contains("--server 'https://chat.example.com'"));
        expect(command, contains("--install-code 'install-code-1'"));
        expect(command, contains("--platform 'linux'"));
        expect(command, contains("--arch 'x64'"));
        expect(command, contains("--hub-id 'hub_1'"));
        expect(command, contains("--hub-key '$hubKey'"));
        expect(command, contains("--hub-key-id 'key_1'"));
        expect(command, contains("--hub-join-code 'join-code-abcdef'"));
        expect(
          command,
          contains("--relay-url 'wss://chat.example.com/api/hub/relay'"),
        );
        expect(command, contains("--relay-token 'relay-secret'"));
        expect(command, contains('--backup-enabled'));
        expect(command, contains("--backup-url 'https://chat.example.com'"));
        expect(command, contains("--backup-token 'backup-secret'"));
        expect(command, contains("--backup-interval '600'"));
        expect(
          command,
          contains("--blob-stage-url 'https://chat.example.com'"),
        );
        expect(command, contains("--blob-stage-token 'blob-secret'"));
        expect(command, contains("--blob-stage-threshold '4194304'"));
      },
    );

    test('buildHubSatelliteInstallCommand macOS 缺省可选参数时不传对应 flag', () {
      final command = buildHubSatelliteInstallCommand(
        serverUrl: 'https://chat.example.com',
        installCode: 'install-code-2',
        platform: 'macos',
        hubId: 'hub_1',
        hubKey: hubKey,
        hubJoinCode: 'join-code-xyz',
      );
      expect(command, isNotEmpty);
      expect(command, contains("--install-code 'install-code-2'"));
      expect(command, contains("--hub-join-code 'join-code-xyz'"));
      expect(command, isNot(contains('--arch')));
      expect(command, isNot(contains('--hub-key-id')));
      expect(command, isNot(contains('--relay-url')));
      expect(command, isNot(contains('--relay-token')));
      expect(command, isNot(contains('--backup-enabled')));
      expect(command, isNot(contains('--backup-url')));
      expect(command, isNot(contains('--blob-stage-url')));
    });

    test(
      'buildHubSatelliteInstallCommand Windows 使用 PowerShell PascalCase 参数',
      () {
        final command = buildHubSatelliteInstallCommand(
          serverUrl: 'https://chat.example.com',
          installCode: 'install-code-3',
          platform: 'windows',
          arch: 'x64',
          hubId: 'hub_1',
          hubKey: hubKey,
          hubKeyId: 'key_1',
          hubJoinCode: 'join-code-win',
          relayUrl: 'wss://chat.example.com/api/hub/relay',
        );
        expect(
          command,
          startsWith('powershell -NoProfile -ExecutionPolicy Bypass'),
        );
        expect(command, contains("-Server 'https://chat.example.com'"));
        expect(command, contains("-InstallCode 'install-code-3'"));
        expect(command, contains("-Platform 'windows'"));
        expect(command, contains("-Arch 'x64'"));
        expect(command, contains("-HubId 'hub_1'"));
        expect(command, contains("-HubKey '$hubKey'"));
        expect(command, contains("-HubKeyId 'key_1'"));
        expect(command, contains("-HubJoinCode 'join-code-win'"));
        expect(
          command,
          contains("-RelayUrl 'wss://chat.example.com/api/hub/relay'"),
        );
        expect(command, endsWith('"'));
        expect(command, isNot(contains('-Code ')));
      },
    );

    test('buildHubSatelliteInstallCommand 必填缺失或不支持平台返回空串', () {
      expect(
        buildHubSatelliteInstallCommand(
          serverUrl: '',
          installCode: 'c',
          platform: 'linux',
          hubId: 'hub_1',
          hubKey: hubKey,
          hubJoinCode: 'join',
        ),
        isEmpty,
      );
      expect(
        buildHubSatelliteInstallCommand(
          serverUrl: 'https://chat.example.com',
          installCode: '',
          platform: 'linux',
          hubId: 'hub_1',
          hubKey: hubKey,
          hubJoinCode: 'join',
        ),
        isEmpty,
      );
      expect(
        buildHubSatelliteInstallCommand(
          serverUrl: 'https://chat.example.com',
          installCode: 'c',
          platform: 'linux',
          hubId: 'hub_1',
          hubKey: hubKey,
          hubJoinCode: '',
        ),
        isEmpty,
      );
      expect(
        buildHubSatelliteInstallCommand(
          serverUrl: 'https://chat.example.com',
          installCode: 'c',
          platform: 'android',
          hubId: 'hub_1',
          hubKey: hubKey,
          hubJoinCode: 'join',
        ),
        isEmpty,
      );
    });

    test('pairCommand 生成目标设备可执行的 hub pair 命令', () {
      final resolved = resolveHubPairOptions(
        connected: true,
        hubId: 'hub_1',
        hubKey: hubKey,
        hubKeyId: 'key_1',
      );
      final command = resolved.options!.pairCommand(
        configDir: '/var/lib/dobuilder-agent',
        instance: 'ops',
      );
      expect(command, startsWith('dobuilder-agent hub pair'));
      expect(command, contains("--hub-id 'hub_1'"));
      expect(command, contains("--hub-key '$hubKey'"));
      expect(command, contains("--hub-key-id 'key_1'"));
      expect(command, contains("--config-dir '/var/lib/dobuilder-agent'"));
      expect(command, contains("--instance 'ops'"));
    });
  });
}
