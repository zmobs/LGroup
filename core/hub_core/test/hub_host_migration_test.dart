import 'dart:convert';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

final DateTime _fixedNow = DateTime.fromMillisecondsSinceEpoch(1700000000000);

Map<String, dynamic> _mapOf(Object? value) =>
    Map<String, dynamic>.from(value as Map);

Future<String> _buildSourceDataDir(
  Directory root, {
  String primaryTerminalId = 'term_old',
}) async {
  final paths = HubPaths(root.path);
  final daemon = HubDaemon(
    paths: paths,
    enableChat: false,
    taskSweepInterval: null,
    clock: () => _fixedNow,
  );
  await daemon.start(primaryTerminalId: primaryTerminalId);
  final db = daemon.database!;
  final room = HubRoom(db, clock: () => _fixedNow);
  final topic = room.createTopic(name: '迁移主题', kind: 'group');
  room.appendMessage(
    id: 'msg_migrate_1',
    senderId: 'ui:1',
    senderName: '桌面',
    text: '第一条消息',
  );
  room.appendMessage(
    id: 'msg_migrate_2',
    senderId: 'ui:1',
    senderName: '桌面',
    text: '主题内消息',
    topicId: topic.id,
  );
  await room.events.close();

  final peerKeys = await HubIdentityKeys.generate();
  HubPeerStore(db, clock: () => _fixedNow).pair(
    peerId: 'peer_1',
    kind: 'satellite',
    name: '书房分身',
    platform: 'linux',
    publicKey: peerKeys.signingPublicKeyBase64,
    keyId: peerKeys.keyId,
    profile: <String, dynamic>{'version': '0.1.0'},
  );
  HubDeviceStore(db, clock: () => _fixedNow).upsertDevice(
    botId: 'bot_peer_1',
    terminalId: 'peer_1',
    name: '书房分身',
    platform: 'linux',
    kind: 'satellite',
    capabilities: const <String>['diary.list'],
  );
  HubTaskStore(db, clock: () => _fixedNow).createTask(
    id: 'tsk_migrate_1',
    botId: 'bot_peer_1',
    triggerMessageId: 'msg_migrate_2',
    requesterId: 'ui:1',
    ownerTerminalId: 'peer_1',
    instruction: '迁移前任务',
    actionId: 'diary.list',
    args: const <String, dynamic>{'scope': 'today'},
    status: 'dispatched',
    approval: 'trusted',
    transport: 'lan',
  );
  await daemon.attachmentStore!.putBytes(
    utf8.encode('attachment-body-migrate'),
    mime: 'text/plain',
    name: 'note.txt',
    source: 'test',
  );
  await paths.backupKeyFile.writeAsString(
    jsonEncode(<String, dynamic>{
      'version': 1,
      'keyId': 'fakekeyid',
      'key': base64Encode(List<int>.filled(32, 7)),
    }),
    flush: true,
  );
  await paths.llmConfigFile.writeAsString(
    jsonEncode(<String, dynamic>{
      'baseUrl': 'https://llm.example/v1',
      'model': 'test-model',
      'apiKey': 'sk-test',
    }),
    flush: true,
  );
  await daemon.stop();
  return root.path;
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_host_migration_');
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('导出→导入往返：数据等价、epoch+1、新身份、附件与配置保留', () async {
    final sourceDir = Directory('${temp.path}/source')..createSync();
    await _buildSourceDataDir(sourceDir);
    final sourcePaths = HubPaths(sourceDir.path);
    final sourceIdentityBefore = await HubKeyStore(sourcePaths.identityFile)
        .loadOrCreate();

    final daemon = HubDaemon(
      paths: sourcePaths,
      enableChat: false,
      taskSweepInterval: null,
      clock: () => _fixedNow,
    );
    await daemon.start(primaryTerminalId: 'term_old');
    addTearDown(daemon.stop);
    final client = HubControlClient(sourcePaths);
    addTearDown(client.close);

    final sourceHubId = daemon.identity!.hubId;
    final packagePath = '${temp.path}/migrate.lghubmig';
    final exportResult = await client.invoke(
      'hub.host.export',
      args: <String, dynamic>{
        'filePath': packagePath,
        'passphrase': 'correct horse battery staple',
      },
    );
    expect(exportResult['ok'], isTrue);
    expect(exportResult['hubId'], sourceHubId);
    expect(exportResult['epoch'], 1);
    expect(exportResult['primaryTerminalId'], 'term_old');
    expect(exportResult['identityIncluded'], isFalse);
    expect(File(packagePath).existsSync(), isTrue);

    final metadata = await HubHostMigration.readMetadata(packagePath);
    expect(metadata['hubId'], sourceHubId);
    expect(metadata['epoch'], 1);
    expect(metadata['primaryTerminalId'], 'term_old');
    final manifestPaths = (metadata['manifest'] as List)
        .map((item) => (item as Map)['path'] as String)
        .toList();
    expect(manifestPaths, contains('hub.db'));
    expect(manifestPaths, contains('backup.key.json'));
    expect(manifestPaths, contains('llm.json'));
    expect(manifestPaths, isNot(contains('identity.json')));
    expect(
      manifestPaths.any((path) => path.startsWith('attachments/')),
      isTrue,
    );

    await daemon.stop();

    final targetPaths = HubPaths('${temp.path}/target');
    final importResult = await HubHostMigration.importPackage(
      filePath: packagePath,
      passphrase: 'correct horse battery staple',
      targetPaths: targetPaths,
      primaryTerminalId: 'term_new',
      clock: () => _fixedNow,
    );
    expect(importResult['ok'], isTrue);
    expect(importResult['hubId'], sourceHubId);
    expect(importResult['previousEpoch'], 1);
    expect(importResult['epoch'], 2);
    expect(importResult['primaryTerminalId'], 'term_new');
    expect(importResult['reusedIdentity'], isFalse);
    expect(
      importResult['hubKey'],
      isNot(sourceIdentityBefore.signingPublicKeyBase64),
    );
    expect(importResult['attachmentsRestored'], 1);
    expect(importResult['backupPath'], '');

    final targetDb = HubDatabase.open(targetPaths.databaseFile);
    addTearDown(targetDb.close);
    final identity = targetDb.ensureIdentity();
    expect(identity.hubId, sourceHubId);
    expect(identity.epoch, 2);
    expect(identity.primaryTerminalId, 'term_new');
    expect(targetDb.readMeta('migrated_from_primary_terminal_id'), 'term_old');
    expect(targetDb.readMeta('handoff_state'), isNull);

    // 抽样对比消息/主题/名册/信任/任务/附件索引。
    final targetRoom = HubRoom(targetDb, clock: () => _fixedNow);
    addTearDown(targetRoom.events.close);
    final sourceDbCheck = HubDatabase.open(sourcePaths.databaseFile);
    addTearDown(sourceDbCheck.close);
    final sourceRoom = HubRoom(sourceDbCheck, clock: () => _fixedNow);
    addTearDown(sourceRoom.events.close);
    expect(
      targetRoom
          .listMessages(room: 'lobby', limit: 100)
          .messages
          .map((m) => m.id)
          .toList(),
      sourceRoom
          .listMessages(room: 'lobby', limit: 100)
          .messages
          .map((m) => m.id)
          .toList(),
    );
    expect(
      targetRoom.listMessages(room: 'lobby', limit: 100).messages.single.text,
      '第一条消息',
    );
    expect(
      targetRoom.listTopics().map((t) => t.name).toList(),
      sourceRoom.listTopics().map((t) => t.name).toList(),
    );
    expect(
      HubPeerStore(targetDb).find('peer_1')!.publicKey,
      HubPeerStore(sourceDbCheck).find('peer_1')!.publicKey,
    );
    expect(
      HubDeviceStore(targetDb).findByTerminalId('peer_1')!.name,
      HubDeviceStore(sourceDbCheck).findByTerminalId('peer_1')!.name,
    );
    final task = HubTaskStore(targetDb).getTask('tsk_migrate_1');
    expect(task, isNotNull);
    expect(task!.instruction, '迁移前任务');
    expect(task.args['scope'], 'today');

    final attachment = HubAttachmentStore(
      targetDb,
      paths: targetPaths,
    ).listAttachments().single;
    expect(attachment.name, 'note.txt');
    expect(attachment.mime, 'text/plain');
    final bytes = targetPaths
        .attachmentFile(attachment.sha256)
        .readAsBytesSync();
    expect(utf8.decode(bytes), 'attachment-body-migrate');
    expect(
      targetPaths.backupKeyFile.readAsStringSync(),
      sourcePaths.backupKeyFile.readAsStringSync(),
    );
    expect(
      targetPaths.llmConfigFile.readAsStringSync(),
      sourcePaths.llmConfigFile.readAsStringSync(),
    );
    final targetIdentity = await HubKeyStore(targetPaths.identityFile)
        .loadOrCreate();
    expect(targetIdentity.keyId, importResult['hubKeyId']);
    expect(targetIdentity.keyId, isNot(sourceIdentityBefore.keyId));
    final sourceIdentityAfter = await HubKeyStore(sourcePaths.identityFile)
        .loadOrCreate();
    expect(sourceIdentityAfter.keyId, sourceIdentityBefore.keyId);
  });

  test('错误口令 / 损坏包 / 版本不符拒绝且目标目录不被破坏', () async {
    final sourceDir = Directory('${temp.path}/source')..createSync();
    final sourceDb = HubDatabase.open(HubPaths(sourceDir.path).databaseFile);
    addTearDown(sourceDb.close);
    sourceDb.ensureIdentity(primaryTerminalId: 'term_old', nowMs: 1000);
    final packagePath = '${temp.path}/migrate.lghubmig';
    await HubHostMigration.exportPackage(
      db: sourceDb,
      paths: HubPaths(sourceDir.path),
      filePath: packagePath,
      passphrase: 'pw-correct',
      clock: () => _fixedNow,
    );

    await expectLater(
      HubHostMigration.verifyPackage(
        filePath: packagePath,
        passphrase: 'pw-wrong',
      ),
      throwsA(
        isA<HubHostMigrationException>().having(
          (HubHostMigrationException e) => e.code,
          'code',
          'bad_passphrase',
        ),
      ),
    );

    final targetPaths = HubPaths('${temp.path}/target');
    await expectLater(
      HubHostMigration.importPackage(
        filePath: packagePath,
        passphrase: 'pw-wrong',
        targetPaths: targetPaths,
      ),
      throwsA(isA<HubHostMigrationException>()),
    );
    expect(targetPaths.databaseFile.existsSync(), isFalse);

    final raw = File(packagePath).readAsBytesSync();
    final corrupted = List<int>.of(raw);
    corrupted[corrupted.length - 1] ^= 0x01;
    final corruptPath = '${temp.path}/corrupt.lghubmig';
    File(corruptPath).writeAsBytesSync(corrupted);
    await expectLater(
      HubHostMigration.verifyPackage(filePath: corruptPath),
      throwsA(
        isA<HubHostMigrationException>().having(
          (HubHostMigrationException e) => e.code,
          'code',
          'corrupt_package',
        ),
      ),
    );

    final versionText = utf8.encode(
      '{"format":"lgroup-hub-migration","formatVersion":99}',
    );
    final versionBytes = <int>[
      0x4c,
      0x47,
      0x48,
      0x55,
      0x42,
      0x4d,
      0x49,
      0x47,
      0x31,
      0x0a,
      (versionText.length >> 24) & 0xff,
      (versionText.length >> 16) & 0xff,
      (versionText.length >> 8) & 0xff,
      versionText.length & 0xff,
      ...versionText,
    ];
    final versionPath = '${temp.path}/version.lghubmig';
    File(versionPath).writeAsBytesSync(versionBytes);
    await expectLater(
      HubHostMigration.verifyPackage(filePath: versionPath),
      throwsA(
        isA<HubHostMigrationException>().having(
          (HubHostMigrationException e) => e.code,
          'code',
          'unsupported_version',
        ),
      ),
    );
  });

  test('已有 hub.db 默认拒绝覆盖；--force 备份旧库并保留旧 epoch 备份', () async {
    final sourceDir = Directory('${temp.path}/source')..createSync();
    final sourceDb = HubDatabase.open(HubPaths(sourceDir.path).databaseFile);
    addTearDown(sourceDb.close);
    sourceDb.ensureIdentity(primaryTerminalId: 'term_old', nowMs: 1000);
    final packagePath = '${temp.path}/migrate.lghubmig';
    await HubHostMigration.exportPackage(
      db: sourceDb,
      paths: HubPaths(sourceDir.path),
      filePath: packagePath,
      passphrase: 'pw',
      clock: () => _fixedNow,
    );

    final targetPaths = HubPaths('${temp.path}/target');
    await HubHostMigration.importPackage(
      filePath: packagePath,
      passphrase: 'pw',
      targetPaths: targetPaths,
      primaryTerminalId: 'term_first',
      clock: () => _fixedNow,
    );

    await expectLater(
      HubHostMigration.importPackage(
        filePath: packagePath,
        passphrase: 'pw',
        targetPaths: targetPaths,
        primaryTerminalId: 'term_second',
      ),
      throwsA(
        isA<HubHostMigrationException>().having(
          (HubHostMigrationException e) => e.code,
          'code',
          'target_exists',
        ),
      ),
    );
    final unchanged = HubDatabase.open(targetPaths.databaseFile);
    expect(unchanged.ensureIdentity().primaryTerminalId, 'term_first');
    expect(unchanged.ensureIdentity().epoch, 2);
    unchanged.close();

    final forced = await HubHostMigration.importPackage(
      filePath: packagePath,
      passphrase: 'pw',
      targetPaths: targetPaths,
      primaryTerminalId: 'term_second',
      force: true,
      clock: () => _fixedNow,
    );
    expect(forced['epoch'], 2);
    expect(forced['backupPath'], isNotEmpty);
    final backup = File(forced['backupPath'] as String);
    expect(backup.existsSync(), isTrue);
    final backupDb = HubDatabase.open(backup);
    addTearDown(backupDb.close);
    expect(backupDb.ensureIdentity().primaryTerminalId, 'term_first');
    expect(backupDb.ensureIdentity().epoch, 2);
    final replaced = HubDatabase.open(targetPaths.databaseFile);
    addTearDown(replaced.close);
    expect(replaced.ensureIdentity().primaryTerminalId, 'term_second');
    expect(replaced.ensureIdentity().epoch, 2);
    final backups = targetPaths.hubDirectory
        .listSync()
        .whereType<File>()
        .where((file) => file.path.contains('hub.db.bak.'))
        .toList();
    expect(backups, isNotEmpty);
  });

  test('旧 Hub 只读交接拒写、保留只读查询，并支持取消交接', () async {
    final paths = HubPaths('${temp.path}/old_host');
    final daemon = HubDaemon(paths: paths, taskSweepInterval: null);
    await daemon.start(primaryTerminalId: 'term_old');
    addTearDown(daemon.stop);
    final client = HubControlClient(paths);
    addTearDown(client.close);

    final peerKeys = await HubIdentityKeys.generate();
    await client.invoke(
      'hub.peers.pair',
      args: <String, dynamic>{
        'peerId': 'peer_before',
        'kind': 'satellite',
        'publicKey': peerKeys.signingPublicKeyBase64,
      },
    );

    final handoff = await client.invoke(
      'hub.host.handoff',
      args: <String, dynamic>{'migratedTo': 'term_new', 'note': 'migrating'},
    );
    expect(handoff['ok'], isTrue);
    final handoffState = _mapOf(handoff['handoff']);
    expect(handoffState['readOnly'], isTrue);
    expect(handoffState['migratedTo'], 'term_new');

    await expectLater(
      client.invoke(
        'hub.peers.pair',
        args: <String, dynamic>{
          'peerId': 'peer_after',
          'kind': 'satellite',
          'publicKey': peerKeys.signingPublicKeyBase64,
        },
      ),
      throwsA(
        isA<HubControlException>()
            .having(
              (HubControlException e) => e.code,
              'code',
              'handoff_readonly',
            )
            .having((HubControlException e) => e.statusCode, 'status', 423),
      ),
    );
    await expectLater(
      client.invoke(
        'chat.message.send',
        args: <String, dynamic>{
          'id': 'msg_blocked',
          'senderId': 'ui:1',
          'text': 'should fail',
        },
      ),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'handoff_readonly',
        ),
      ),
    );

    final status = await client.status();
    final statusHandoff = _mapOf(status['handoff']);
    expect(statusHandoff['readOnly'], isTrue);
    expect(statusHandoff['state'], 'readonly');
    final peers = await client.invoke('hub.peers.list');
    expect(peers['peers'], hasLength(1));

    final cancelled = await client.invoke('hub.host.handoff.cancel');
    expect(cancelled['cancelled'], isTrue);
    expect(_mapOf(cancelled['handoff'])['readOnly'], isFalse);
    final after = await client.invoke(
      'hub.peers.pair',
      args: <String, dynamic>{
        'peerId': 'peer_after',
        'kind': 'satellite',
        'publicKey': peerKeys.signingPublicKeyBase64,
      },
    );
    expect(_mapOf(after['peer'])['peerId'], 'peer_after');

    // 再次交接后重启：持久只读态阻止写入，且不会自动重开传输。
    await client.invoke('hub.host.handoff');
    await daemon.stop();
    final readOnlyDaemon = HubDaemon(paths: paths, taskSweepInterval: null);
    await readOnlyDaemon.start();
    addTearDown(readOnlyDaemon.stop);
    final restartedClient = HubControlClient(paths);
    addTearDown(restartedClient.close);
    final restartedStatus = await restartedClient.status();
    expect(_mapOf(restartedStatus['handoff'])['readOnly'], isTrue);
    await expectLater(
      restartedClient.invoke(
        'hub.peers.pair',
        args: <String, dynamic>{
          'peerId': 'peer_restart',
          'kind': 'satellite',
          'publicKey': peerKeys.signingPublicKeyBase64,
        },
      ),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'handoff_readonly',
        ),
      ),
    );
  });

  test('CLI host export / verify / import / handoff 闭环', () async {
    final sourceDir = Directory('${temp.path}/source')..createSync();
    await _buildSourceDataDir(sourceDir);
    final sourcePaths = HubPaths(sourceDir.path);
    final daemon = HubDaemon(
      paths: sourcePaths,
      enableChat: false,
      taskSweepInterval: null,
      clock: () => _fixedNow,
    );
    await daemon.start(primaryTerminalId: 'term_old');
    addTearDown(daemon.stop);

    final packagePath = '${temp.path}/cli.lghubmig';
    final exportOut = StringBuffer();
    final exportErr = StringBuffer();
    expect(
      await runHubCli(
        <String>[
          'host',
          'export',
          packagePath,
          '--passphrase',
          'cli-pass',
          '--data-dir',
          sourceDir.path,
        ],
        out: exportOut,
        err: exportErr,
      ),
      0,
      reason: exportErr.toString(),
    );
    expect(File(packagePath).existsSync(), isTrue);
    expect(exportOut.toString(), contains('"ok": true'));

    final verifyOut = StringBuffer();
    expect(
      await runHubCli(
        <String>['host', 'verify', packagePath, '--passphrase', 'cli-pass'],
        out: verifyOut,
        err: StringBuffer(),
      ),
      0,
    );
    expect(verifyOut.toString(), contains('"decrypted": true'));
    final wrongVerifyErr = StringBuffer();
    expect(
      await runHubCli(
        <String>['host', 'verify', packagePath, '--passphrase', 'bad'],
        out: StringBuffer(),
        err: wrongVerifyErr,
      ),
      1,
    );
    expect(wrongVerifyErr.toString(), contains('bad_passphrase'));

    final targetDir = '${temp.path}/cli_target';
    final importOut = StringBuffer();
    final importErr = StringBuffer();
    expect(
      await runHubCli(
        <String>[
          'host',
          'import',
          packagePath,
          '--passphrase',
          'cli-pass',
          '--data-dir',
          targetDir,
          '--primary-terminal-id',
          'term_cli_new',
        ],
        out: importOut,
        err: importErr,
      ),
      0,
      reason: importErr.toString(),
    );
    expect(importOut.toString(), contains('"epoch": 2'));
    final targetPaths = HubPaths(targetDir);
    final targetDb = HubDatabase.open(targetPaths.databaseFile);
    addTearDown(targetDb.close);
    expect(targetDb.ensureIdentity().primaryTerminalId, 'term_cli_new');
    expect(targetDb.ensureIdentity().epoch, 2);

    final badImportErr = StringBuffer();
    expect(
      await runHubCli(
        <String>[
          'host',
          'import',
          packagePath,
          '--passphrase',
          'bad',
          '--data-dir',
          '${temp.path}/cli_bad_target',
        ],
        out: StringBuffer(),
        err: badImportErr,
      ),
      1,
    );
    expect(
      HubPaths('${temp.path}/cli_bad_target').databaseFile.existsSync(),
      isFalse,
    );

    final handoffOut = StringBuffer();
    expect(
      await runHubCli(
        <String>[
          'host',
          'handoff',
          '--migrated-to',
          'term_cli_new',
          '--data-dir',
          sourceDir.path,
        ],
        out: handoffOut,
        err: StringBuffer(),
      ),
      0,
    );
    expect(handoffOut.toString(), contains('"readOnly": true'));
    final client = HubControlClient(sourcePaths);
    addTearDown(client.close);
    await expectLater(
      client.invoke(
        'hub.peers.pair',
        args: <String, dynamic>{
          'peerId': 'peer_cli_blocked',
          'kind': 'satellite',
          'publicKey':
              (await HubIdentityKeys.generate()).signingPublicKeyBase64,
        },
      ),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'handoff_readonly',
        ),
      ),
    );
  });

  test('协议握手回归：hub_hello/hub_ready 携带 epoch，Peer 拒绝更低 epoch', () async {
    final hubKeys = await HubIdentityKeys.generate();
    final peerKeys = await HubIdentityKeys.generate();

    HubHandshake buildHub(int epoch) => HubHandshake(
      role: HubHandshakeRole.hub,
      identity: hubKeys,
      hubId: 'hub_epoch',
      deviceId: 'peer_1',
      peerPublicKey: peerKeys.signingPublicKeyBase64,
      peerKeyId: peerKeys.keyId,
      purpose: 'lan',
      epoch: epoch,
      clock: () => _fixedNow,
    );
    HubHandshake buildPeer({int? lastSeenEpoch}) => HubHandshake(
      role: HubHandshakeRole.peer,
      identity: peerKeys,
      hubId: 'hub_epoch',
      deviceId: 'peer_1',
      hubPublicKey: hubKeys.signingPublicKeyBase64,
      purpose: 'lan',
      lastSeenEpoch: lastSeenEpoch,
      clock: () => _fixedNow,
    );

    final hub = buildHub(3);
    final hello = await hub.start();
    expect(hello.single['epoch'], 3);
    final peer = buildPeer(lastSeenEpoch: 2);
    await peer.start();
    final peerHello = await peer.handleFrame(hello.single);
    expect(peer.remoteEpoch, 3);
    final hubAuth = await hub.handleFrame(peerHello.single);
    final peerAuth = await peer.handleFrame(hubAuth.single);
    final hubReady = await hub.handleFrame(peerAuth.single);
    expect(hubReady.single['epoch'], 3);
    expect(await peer.handleFrame(hubReady.single), isEmpty);
    expect(peer.isComplete, isTrue);
    expect(peer.remoteEpoch, 3);

    final oldHub = buildHub(1);
    final oldHello = await oldHub.start();
    final guardedPeer = buildPeer(lastSeenEpoch: 2);
    await guardedPeer.start();
    await expectLater(
      guardedPeer.handleFrame(oldHello.single),
      throwsA(
        isA<HubProtocolException>().having(
          (HubProtocolException e) => e.code,
          'code',
          'untrusted_peer',
        ),
      ),
    );
  });
}
