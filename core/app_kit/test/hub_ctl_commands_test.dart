// JSON 响应断言按动态 Map 取值，测试文件统一豁免 dynamic 调用提示。
// ignore_for_file: avoid_dynamic_calls

import 'dart:convert';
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
      bool confirmed = false,
      bool force = false,
    }) => registry.execute(
      name: name,
      args: args,
      confirmed: confirmed,
      force: force,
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

    final synced = await run('hub.sync');
    expect(synced['synced'], isTrue);
    expect(synced['hubId'], hubId);
    expect(synced['alive'], isTrue);
    expect(synced['peers'] as List, hasLength(1));
    expect(synced['links'], isEmpty);
    expect(synced['devices'], isEmpty);
    expect(synced['tasks'], isEmpty);
    expect(synced['pendingConfirmations'], isEmpty);
    expect(synced.containsKey('flush'), isFalse);

    final flushed = await run(
      'hub.sync',
      args: <String, Object?>{'flush': true},
    );
    expect(flushed['flushed'], isTrue);
    final flush = flushed['flush'] as Map<String, Object?>;
    expect(flush['sweep'], isA<Map>());
    expect(flush['redispatched'], isA<Map>());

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

    // 配对写入需要 --yes；撤销/删除需要 --yes --force。
    await expectLater(
      run(
        'hub.pair',
        args: <String, Object?>{
          'peerId': 'dev_2',
          'kind': 'satellite',
          'publicKey': 'peer-pub-2',
        },
      ),
      throwsA(isA<CtlException>()),
    );
    final paired = await run(
      'hub.pair',
      args: <String, Object?>{
        'peerId': 'dev_2',
        'kind': 'satellite',
        'publicKey': 'peer-pub-2',
        'keyId': 'k2',
        'name': '客厅分身',
        'platform': 'windows',
        'profile': <String, Object?>{'version': '0.2.0'},
      },
      confirmed: true,
    );
    final peer = paired['peer'] as Map<String, Object?>;
    expect(peer['peerId'], 'dev_2');
    expect(peer['keyId'], 'k2');
    expect(peer['profile'], containsPair('version', '0.2.0'));
    expect(((await run('hub.peers'))['peers'] as List), hasLength(1));

    await expectLater(
      run(
        'hub.revoke',
        args: <String, Object?>{'peerId': 'dev_2'},
        confirmed: true,
      ),
      throwsA(isA<CtlException>()),
    );
    final revoked = await run(
      'hub.revoke',
      args: <String, Object?>{'peerId': 'dev_2'},
      confirmed: true,
      force: true,
    );
    expect(revoked['revoked'], isTrue);
    expect(((await run('hub.peers'))['peers'] as List), isEmpty);

    final removed = await run(
      'hub.remove',
      args: <String, Object?>{'peerId': 'dev_2'},
      confirmed: true,
      force: true,
    );
    expect(removed['removed'], isTrue);
    expect(
      ((await run(
            'hub.peers',
            args: <String, Object?>{'includeRevoked': true},
          ))['peers']
          as List),
      hasLength(1),
      reason: 'dev_1 仍保留 revoked 记录',
    );

    // 设备名册：写入（--yes）、列表、删除（--yes --force）。
    await expectLater(
      run('hub.device.upsert', args: <String, Object?>{'terminalId': 'dev_3'}),
      throwsA(isA<CtlException>()),
    );
    final upserted = await run(
      'hub.device.upsert',
      args: <String, Object?>{
        'terminalId': 'dev_3',
        'name': '书房分身',
        'platform': 'linux',
        'capabilities': <String>['diary.list', 'reminder.create'],
        'writeCapabilities': <String>['reminder.create'],
        'approvalMode': 'auto',
        'allowWriteAuto': true,
      },
      confirmed: true,
    );
    final device = upserted['device'] as Map<String, Object?>;
    expect(device['terminalId'], 'dev_3');
    expect(device['name'], '书房分身');
    expect(device['approvalMode'], 'auto');
    expect(device['allowWriteAuto'], isTrue);
    expect(device['capabilities'], contains('reminder.create'));

    final devices = await run('hub.devices');
    expect(devices['devices'] as List, hasLength(1));
    final listed = (devices['devices'] as List).single as Map<String, Object?>;
    expect(listed['terminalId'], 'dev_3');
    expect(listed['online'], isFalse);

    final removedDevice = await run(
      'hub.device.remove',
      args: <String, Object?>{'botId': device['botId']},
      confirmed: true,
      force: true,
    );
    expect(removedDevice['removed'], isTrue);
    expect((await run('hub.devices'))['devices'] as List, isEmpty);
  });

  test('hub.backup.restore 命令：dry-run 只校验、实际写回需确认且同 rev 幂等', () async {
    final temp = Directory.systemTemp.createTempSync('ctl_hub_backup_restore_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final registry = CtlCommandRegistry();
    registry.registerAll(buildHubCtlCommands());
    final daemon = HubDaemon(
      paths: HubPaths(temp.path),
      enableChat: false,
      taskSweepInterval: null,
      enableBackup: true,
      backupInterval: const Duration(hours: 1),
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    daemon.database!.raw.execute(
      'INSERT INTO hub_memory (id, scope, text, created_at) VALUES (?, ?, ?, ?)',
      <Object?>['mem_1', 'room:main', 'remember secret alpha', 1700000000000],
    );
    final ran = await daemon.backupService!.runOnce(upload: false);
    expect(ran['inserted'] as int, greaterThan(0));
    daemon.database!.raw.execute(
      'UPDATE hub_memory SET text = ? WHERE id = ?',
      <Object?>['changed locally', 'mem_1'],
    );

    Future<Map<String, Object?>> run(
      String name, {
      Map<String, Object?> args = const <String, Object?>{},
      bool confirmed = false,
      bool force = false,
      bool dryRun = false,
    }) => registry.execute(
      name: name,
      args: args,
      confirmed: confirmed,
      force: force,
      dryRun: dryRun,
      dataDirectory: temp,
      vaultUnlocked: false,
      accountLoggedIn: false,
    );

    final dry = await run('hub.backup.restore', dryRun: true);
    expect(dry['ok'], isTrue);
    expect(dry['dryRun'], isTrue);
    expect(dry['applied'], 0);
    expect(dry['wouldApply'] as int, greaterThan(0));
    expect(
      daemon.database!.raw
          .select("SELECT text FROM hub_memory WHERE id = 'mem_1'")
          .first['text'],
      'changed locally',
    );

    await expectLater(
      run('hub.backup.restore'),
      throwsA(
        isA<CtlException>().having(
          (CtlException e) => e.code,
          'code',
          CtlErrorCodes.confirmationRequired,
        ),
      ),
    );

    final restored = await run(
      'hub.backup.restore',
      confirmed: true,
      force: true,
    );
    expect(restored['applied'] as int, greaterThan(0));
    expect(restored['conflictPolicy'], 'monotonic_rev');
    expect(
      daemon.database!.raw
          .select("SELECT text FROM hub_memory WHERE id = 'mem_1'")
          .first['text'],
      'remember secret alpha',
    );

    final again = await run('hub.backup.restore', confirmed: true, force: true);
    expect(again['applied'], 0);
    expect(again['idempotent'] as int, greaterThan(0));
  });

  test('hub.backup.restoreAttachments：dry-run 只校验、写回需确认且已存在跳过', () async {
    final temp = Directory.systemTemp.createTempSync('ctl_hub_att_restore_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final registry = CtlCommandRegistry();
    registry.registerAll(buildHubCtlCommands());
    final daemon = HubDaemon(
      paths: HubPaths(temp.path),
      enableChat: false,
      taskSweepInterval: null,
      enableBackup: true,
      enableBackupAttachments: true,
      backupInterval: const Duration(hours: 1),
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final bytes = utf8.encode('ctl attachment restore content');
    final record = await daemon.attachmentStore!.putBytes(
      bytes,
      mime: 'text/plain',
      name: 'ctl.txt',
    );
    final ran = await daemon.backupService!.runOnce(upload: false);
    expect((ran['attachments'] as Map<String, dynamic>)['new'], 1);
    final target = HubPaths(temp.path).attachmentFile(record.sha256);
    target.deleteSync();

    Future<Map<String, Object?>> run(
      String name, {
      Map<String, Object?> args = const <String, Object?>{},
      bool confirmed = false,
      bool force = false,
      bool dryRun = false,
    }) => registry.execute(
      name: name,
      args: args,
      confirmed: confirmed,
      force: force,
      dryRun: dryRun,
      dataDirectory: temp,
      vaultUnlocked: false,
      accountLoggedIn: false,
    );

    final dry = await run(
      'hub.backup.restoreAttachments',
      args: <String, Object?>{'source': 'outbox'},
      dryRun: true,
    );
    expect(dry['ok'], isTrue);
    expect(dry['dryRun'], isTrue);
    expect(dry['attachments'], 1);
    expect(dry['restored'], 0);
    expect(dry['wouldRestore'], 1);
    expect(target.existsSync(), isFalse);

    await expectLater(
      run(
        'hub.backup.restoreAttachments',
        args: <String, Object?>{'source': 'outbox'},
      ),
      throwsA(
        isA<CtlException>().having(
          (CtlException e) => e.code,
          'code',
          CtlErrorCodes.confirmationRequired,
        ),
      ),
    );

    final restored = await run(
      'hub.backup.restoreAttachments',
      args: <String, Object?>{'source': 'outbox'},
      confirmed: true,
      force: true,
    );
    expect(restored['restored'], 1);
    expect(restored['skipped'], 0);
    expect(target.existsSync(), isTrue);
    expect(target.readAsBytesSync(), bytes);

    final again = await run(
      'hub.backup.restoreAttachments',
      args: <String, Object?>{'source': 'outbox'},
      confirmed: true,
      force: true,
    );
    expect(again['restored'], 0);
    expect(again['skipped'], 1);
  });
}
