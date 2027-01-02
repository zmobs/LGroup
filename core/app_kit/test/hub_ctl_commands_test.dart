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
  test('hub.status / hub.sync / hub.satellites 经回环端点读写；未运行报 not_ready', () async {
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
      run('hub.satellites'),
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
    expect(synced['satellites'], isEmpty);
    expect(synced['links'], isEmpty);
    expect(synced['tasks'], isEmpty);

    final flushed = await run(
      'hub.sync',
      args: <String, Object?>{'flush': true},
    );
    expect(flushed['flushed'], isTrue);
    final flush = flushed['flush'] as Map<String, Object?>;
    expect(flush['sweep'], isA<Map>());
    expect(flush['redispatched'], isA<Map>());

    // 新建分身（写入需 --yes）、轮换、撤销/恢复、移除（需 --yes --force）。
    await expectLater(
      run(
        'hub.satellite.create',
        args: <String, Object?>{'label': '书房分身', 'platform': 'linux'},
      ),
      throwsA(isA<CtlException>()),
    );
    final created = await run(
      'hub.satellite.create',
      args: <String, Object?>{'label': '书房分身', 'platform': 'linux'},
      confirmed: true,
    );
    final satellite = created['satellite'] as Map<String, Object?>;
    final id = satellite['id'] as String;
    expect(created['joinCode'], isNotEmpty);
    expect(
      ((await run('hub.satellites'))['satellites'] as List),
      hasLength(1),
    );

    final rotated = await run(
      'hub.satellite.rotate',
      args: <String, Object?>{'id': id},
      confirmed: true,
    );
    expect(rotated['joinCode'], isNot(created['joinCode']));

    // 未接入的分身无法撤销；移除成功。
    final removed = await run(
      'hub.satellite.remove',
      args: <String, Object?>{'id': id},
      confirmed: true,
      force: true,
    );
    expect(removed['removed'], isTrue);
    expect((await run('hub.satellites'))['satellites'] as List, isEmpty);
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
