import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dobuilder_app_kit/models/vault_folder.dart';
import 'package:dobuilder_app_kit/services/vault/vault_folder_cipher.dart';
import 'package:dobuilder_app_kit/services/vault/vault_folder_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late Directory folderDirectory;
  late Directory workspace;
  late Uint8List salt;

  VaultFolderSync buildSync() {
    return VaultFolderSync(
      folderId: 'vf_test',
      cipher: VaultFolderCipher(
        'master-password',
        folderId: 'vf_test',
        salt: salt,
        iterations: 1000,
      ),
      folderDirectory: folderDirectory,
      workspaceDirectory: workspace,
      pollInterval: const Duration(days: 1),
    );
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('do_builder_vault_sync_');
    folderDirectory = Directory(p.join(root.path, 'vault_folders', 'vf_test'));
    workspace = Directory(p.join(root.path, 'vault_workspaces', 'vf_test'));
    salt = VaultFolder.newSalt();
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('新建、修改、删除与密文存储', () async {
    final sync = buildSync();
    await sync.mount();
    await sync.setName('server-config');

    final keyFile = File(p.join(workspace.path, '.ssh', 'id_ed25519'));
    await keyFile.parent.create(recursive: true);
    await keyFile.writeAsString('PRIVATE-KEY-CONTENT');
    await sync.syncNow(force: true);

    expect(sync.manifest.version, 1);
    expect(sync.files, hasLength(1));
    expect(sync.manifest.name, 'server-config');
    expect(
      await File(p.join(folderDirectory.path, 'manifest.dbfm')).exists(),
      isTrue,
    );
    final object = File(
      p.join(folderDirectory.path, 'objects', sync.files.first.object),
    );
    expect(await object.exists(), isTrue);
    expect(
      String.fromCharCodes(await object.readAsBytes()),
      isNot(contains('PRIVATE')),
    );

    final firstObject = sync.files.first.object;
    await keyFile.writeAsString('ROTATED-PRIVATE-KEY');
    await sync.syncNow(force: true);
    expect(sync.manifest.version, 2);
    expect(sync.files.first.object, isNot(firstObject));
    expect(sync.files.first.previousObject, firstObject);

    await keyFile.delete();
    await sync.syncNow();
    expect(sync.files, hasLength(1));
    await sync.syncNow();
    expect(sync.files, isEmpty);
    expect(
      await File(p.join(folderDirectory.path, 'objects', firstObject)).exists(),
      isFalse,
    );

    sync.dispose();
  });

  test('重新挂载后解密内容一致，且可恢复上一版', () async {
    final sync = buildSync();
    await sync.mount();
    await sync.setName('config');
    final config = File(p.join(workspace.path, 'config.yaml'));
    await config.writeAsString('version: 1');
    await sync.syncNow(force: true);

    await config.writeAsString('version: 2');
    await sync.syncNow(force: true);
    expect(await sync.restorePrevious('config.yaml'), isTrue);
    expect(await config.readAsString(), 'version: 1');
    await sync.syncNow(force: true);
    sync.dispose();

    await workspace.delete(recursive: true);
    final remounted = buildSync();
    await remounted.mount();
    expect(
      await File(p.join(workspace.path, 'config.yaml')).readAsString(),
      'version: 1',
    );
    expect(remounted.manifest.name, 'config');
    remounted.dispose();
  });

  test('同步水位写到 .dobuilder/state.json，且该文件不参与加密', () async {
    final sync = buildSync();
    await sync.mount();

    Future<Map<String, dynamic>> readState() async {
      final raw = await sync.stateFile.readAsString();
      return jsonDecode(raw) as Map<String, dynamic>;
    }

    expect(await sync.stateFile.exists(), isTrue);
    var state = await readState();
    expect(state['version'], 0);
    expect(state['pending'], isEmpty);

    await File(p.join(workspace.path, 'a.txt')).writeAsString('A');
    await sync.syncNow(force: true);
    state = await readState();
    expect(state['version'], 1);
    expect(state['fileCount'], 1);
    expect(state['pending'], isEmpty);

    // 第一次轮询只记录待定，不算提交。
    await File(p.join(workspace.path, 'b.txt')).writeAsString('B');
    await sync.syncNow();
    state = await readState();
    expect(state['version'], 1);
    expect(state['pending'], contains('b.txt'));

    // 第二次观测到相同 size+mtime 才提交。
    await sync.syncNow();
    state = await readState();
    expect(state['version'], 2);
    expect(state['fileCount'], 2);
    expect(state['pending'], isEmpty);

    expect(
      sync.files.map((file) => file.path),
      isNot(contains('.dobuilder/state.json')),
    );
    sync.dispose();
  });

  test('轮换同名 key 时不会丢失新内容', () async {
    final sync = buildSync();
    await sync.mount();
    final keyFile = File(p.join(workspace.path, 'id_rsa'));
    await keyFile.writeAsString('old-key');
    await sync.syncNow(force: true);
    await keyFile.writeAsString('new-key');
    await sync.syncNow(force: true);
    expect(await keyFile.readAsString(), 'new-key');
    sync.dispose();
  });
}
