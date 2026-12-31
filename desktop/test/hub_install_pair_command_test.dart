import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup/screens/hub_install_pair_command.dart';

String _validHubKey() => base64Encode(List<int>.filled(32, 7));

void main() {
  final hubKey = _validHubKey();

  group('resolveHubPairOptions / buildHubInstallCommandWithPairing', () {
    test('Hub 未运行返回引导且不生成命令', () {
      final resolved = resolveHubPairOptions(
        connected: false,
        hubId: 'hub_1',
        hubKey: hubKey,
        hubKeyId: 'key_1',
      );
      expect(resolved.isReady, isFalse);
      expect(resolved.guidance, contains('主终端服务未运行'));
      final result = buildHubInstallCommandWithPairing(
        serverUrl: 'https://chat.example.com',
        platform: 'linux',
        code: '428137',
        pairing: resolved,
      );
      expect(result.isReady, isFalse);
      expect(result.command, isEmpty);
      expect(result.guidance, contains('主终端服务未运行'));
    });

    test('Linux 安装命令包含 hub pair 参数并透传 relay/backup 可选参数', () {
      final resolved = resolveHubPairOptions(
        connected: true,
        hubId: 'hub_1',
        hubKey: hubKey,
        hubKeyId: 'key_1',
        hubConfig: const <String, dynamic>{
          'relayUrl': 'wss://chat.example.com/api/hub/relay',
          'relayToken': 'relay-secret',
          'backupEnabled': true,
          'backupUrl': 'https://chat.example.com',
          'backupToken': 'backup-secret',
          'backupInterval': 600,
        },
      );
      expect(resolved.isReady, isTrue);
      final result = buildHubInstallCommandWithPairing(
        serverUrl: 'https://chat.example.com',
        platform: 'linux',
        code: '428137',
        arch: 'x64',
        pairing: resolved,
      );
      expect(result.isReady, isTrue);
      expect(result.command, contains("--hub-id 'hub_1'"));
      expect(result.command, contains("--hub-key '$hubKey'"));
      expect(result.command, contains("--hub-key-id 'key_1'"));
      expect(
        result.command,
        contains("--relay-url 'wss://chat.example.com/api/hub/relay'"),
      );
      expect(result.command, contains("--relay-token 'relay-secret'"));
      expect(result.command, contains('--backup-enabled'));
      expect(result.command, contains("--backup-url 'https://chat.example.com'"));
      expect(result.command, contains("--backup-token 'backup-secret'"));
      expect(result.command, contains("--backup-interval '600'"));
    });

    test('可选参数缺失时不传对应 flag', () {
      final resolved = resolveHubPairOptions(
        connected: true,
        hubStatus: <String, dynamic>{
          'hubId': 'hub_1',
          'hubKey': hubKey,
          'hubKeyId': 'key_1',
        },
      );
      final result = buildHubInstallCommandWithPairing(
        serverUrl: 'https://chat.example.com',
        platform: 'macos',
        code: '428137',
        pairing: resolved,
      );
      expect(result.isReady, isTrue);
      expect(result.command, isNot(contains('--relay-url')));
      expect(result.command, isNot(contains('--relay-token')));
      expect(result.command, isNot(contains('--backup-url')));
      expect(result.command, isNot(contains('--backup-token')));
      expect(result.command, isNot(contains('--backup-enabled')));
    });

    test('Windows 安装命令在 PowerShell -Command 内附带 PascalCase Hub 参数', () {
      final resolved = resolveHubPairOptions(
        connected: true,
        hubId: 'hub_1',
        hubKey: hubKey,
        hubKeyId: 'key_1',
        hubConfig: const <String, dynamic>{
          'relayUrl': 'wss://chat.example.com/api/hub/relay',
        },
      );
      final result = buildHubInstallCommandWithPairing(
        serverUrl: 'https://chat.example.com',
        platform: 'windows',
        code: '428137',
        arch: 'x64',
        pairing: resolved,
      );
      expect(result.isReady, isTrue);
      expect(result.command, contains("-HubId 'hub_1'"));
      expect(result.command, contains("-HubKey '$hubKey'"));
      expect(result.command, contains("-HubKeyId 'key_1'"));
      expect(
        result.command,
        contains("-RelayUrl 'wss://chat.example.com/api/hub/relay'"),
      );
      expect(result.command, endsWith('"'));
    });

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
