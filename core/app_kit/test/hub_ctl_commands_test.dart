// JSON 响应断言按动态 Map 取值，测试文件统一豁免 dynamic 调用提示。
// ignore_for_file: avoid_dynamic_calls

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/ctl/ctl_command_registry.dart';
import 'package:lgroup_app_kit/services/ctl/hub_ctl_commands.dart';
import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:lgroup_hub_core/hub_core.dart';

void main() {
  test('hub.status / hub.peers 经回环端点读取主终端状态与链路；未运行报 not_ready', () async {
    final temp = Directory.systemTemp.createTempSync('ctl_hub_cmd_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final registry = CtlCommandRegistry();
    registry.registerAll(buildHubCtlCommands());

    Future<Map<String, Object?>> run(
      String name, {
      Map<String, Object?> args = const <String, Object?>{},
    }) => registry.execute(
      name: name,
      args: args,
      confirmed: false,
      force: false,
      dryRun: false,
      dataDirectory: temp,
      vaultUnlocked: false,
      accountLoggedIn: false,
    );

    // Hub 未运行：明确 not_ready。
    await expectLater(
      run('hub.status'),
      throwsA(
        isA<CtlException>().having(
          (CtlException e) => e.code,
          'code',
          CtlErrorCodes.notReady,
        ),
      ),
    );
    await expectLater(
      run('hub.peers'),
      throwsA(
        isA<CtlException>().having(
          (CtlException e) => e.code,
          'code',
          CtlErrorCodes.notReady,
        ),
      ),
    );

    final daemon = HubDaemon(
      paths: HubPaths(temp.path),
      enableChat: false,
      taskSweepInterval: null,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final hubId = daemon.identity!.hubId;
    daemon.peerStore!.pair(
      peerId: 'dev_1',
      kind: 'satellite',
      name: '书房分身',
      platform: 'linux',
      publicKey: 'peer-pub',
      keyId: 'k1',
    );

    final status = await run('hub.status');
    expect(status['service'], 'lgroup-hub');
    expect(status['alive'], isTrue);
    expect(status['hubId'], hubId);
    expect(status['hubKey'], isNotEmpty);
    expect(status['peers'], isEmpty);
    expect(status['tasks'], containsPair('active', 0));

    final peers = await run('hub.peers');
    expect((peers['peers'] as List), hasLength(1));
    final firstPeer = (peers['peers'] as List).single as Map<String, Object?>;
    expect(firstPeer['peerId'], 'dev_1');
    expect(peers['links'], isEmpty);

    // includeRevoked 透传。
    daemon.peerStore!.revoke('dev_1');
    expect(((await run('hub.peers'))['peers'] as List), isEmpty);
    expect(
      ((await run(
            'hub.peers',
            args: <String, Object?>{'includeRevoked': true},
          ))['peers']
          as List),
      hasLength(1),
    );
  });
}
