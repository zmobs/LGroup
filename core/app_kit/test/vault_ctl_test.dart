import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/data/app_paths.dart';
import 'package:lgroup_app_kit/services/ctl/ctl_command_registry.dart';
import 'package:lgroup_app_kit/services/ctl/vault_ctl_commands.dart';
import 'package:lgroup_app_kit/services/vault/vault_ctl_grant_store.dart';
import 'package:lgroup_app_kit/services/vault/vault_folder_service.dart';
import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:path/path.dart' as p;

void main() {
  test('grant store issue/validate/scope/revoke/expiry', () async {
    final dir = await Directory.systemTemp.createTemp('lg_grant_');
    addTearDown(() => dir.delete(recursive: true));
    final store = VaultCtlGrantStore();
    await store.ensure(dir);
    expect(
      () => store.validateToken(null, requireWrite: false),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.grantRequired,
        ),
      ),
    );
    final readIssued = await store.issue(
      label: '只读测试',
      allowWrite: false,
      ttl: const Duration(minutes: 30),
    );
    expect(readIssued.file.existsSync(), isTrue);
    expect(readIssued.file.readAsStringSync(), readIssued.plaintext);
    final storeJson = store.storeFile!.readAsStringSync();
    expect(storeJson, isNot(contains(readIssued.plaintext)));
    expect(jsonDecode(storeJson), containsPair('version', 1));
    final readGrant = store.validateToken(
      readIssued.plaintext,
      requireWrite: false,
    );
    expect(readGrant.canWrite, isFalse);
    expect(
      () => store.validateToken(readIssued.plaintext, requireWrite: true),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.grantScopeDenied,
        ),
      ),
    );
    expect(
      () => store.validateToken('lgvg_bad', requireWrite: false),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.grantInvalid,
        ),
      ),
    );
    expect(
      () => store.validateToken(
        readIssued.plaintext,
        requireWrite: false,
        now: DateTime.now().add(const Duration(hours: 2)),
      ),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.grantExpired,
        ),
      ),
    );
    await store.revoke(readIssued.record.id);
    expect(readIssued.file.existsSync(), isFalse);
    expect(
      () => store.validateToken(readIssued.plaintext, requireWrite: false),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.grantRevoked,
        ),
      ),
    );
  });

  test('folder credential create / putFile / listFiles / exportFile', () async {
    final dir = await Directory.systemTemp.createTemp('lg_vault_folder_');
    addTearDown(() => dir.delete(recursive: true));
    final paths = AppPaths(dataDirectory: dir, migrateLegacy: false);
    final service = VaultFolderService(
      paths: paths,
      masterPassword: 'test-master-password',
    );
    addTearDown(() async {
      await service.shutdown();
    });
    await service.mountAll();
    final folder = await service.createFolder('测试凭据');
    expect(folder.name, '测试凭据');
    expect(service.folderById(folder.id), isNotNull);
    expect(service.listFiles(folder.id), isEmpty);

    final source = File(p.join(dir.path, 'source.txt'));
    await source.writeAsString('vault-file-content');
    await service.putFile(folder.id, source.path, relativePath: 'docs/a.txt');
    final files = service.listFiles(folder.id);
    expect(files.map((item) => item['path']), contains('docs/a.txt'));

    final out = File(p.join(dir.path, 'exported.txt'));
    final bytes = await service.exportFile(folder.id, 'docs/a.txt', out.path);
    expect(bytes, 'vault-file-content'.length);
    expect(out.readAsStringSync(), 'vault-file-content');

    expect(
      () =>
          service.putFile(folder.id, source.path, relativePath: '../evil.txt'),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('vault commands enforce unlock/account/grant/confirmation', () async {
    final dir = await Directory.systemTemp.createTemp('lg_vault_cmd_');
    addTearDown(() => dir.delete(recursive: true));
    final paths = AppPaths(dataDirectory: dir, migrateLegacy: false);
    final service = VaultFolderService(
      paths: paths,
      masterPassword: 'test-master-password',
    );
    addTearDown(() async {
      await service.shutdown();
    });
    await service.mountAll();
    final registry = CtlCommandRegistry()
      ..setVaultGrantValidator((token, {required requireWrite}) async {
        if (token != 'lgvg_test') {
          throw const CtlException(CtlErrorCodes.grantRequired, '需要授权');
        }
      })
      ..registerAll(
        buildVaultCtlCommands(
          VaultCtlSources(passwords: () => null, folders: () => service),
        ),
      );
    Future<Map<String, Object?>> exec(
      String name, {
      Map<String, Object?> args = const <String, Object?>{},
      bool confirmed = false,
      bool unlocked = true,
      bool account = true,
      String? grant,
    }) {
      return registry.execute(
        name: name,
        args: args,
        confirmed: confirmed,
        force: false,
        dryRun: false,
        dataDirectory: dir,
        vaultUnlocked: unlocked,
        accountLoggedIn: account,
        grantToken: grant,
      );
    }

    expect(
      () => exec(
        'vault.folders.create',
        args: <String, Object?>{'name': 'x'},
        confirmed: true,
        unlocked: false,
        grant: 'lgvg_test',
      ),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.vaultLocked,
        ),
      ),
    );
    expect(
      () => exec(
        'vault.folders.create',
        args: <String, Object?>{'name': 'x'},
        confirmed: true,
        account: false,
        grant: 'lgvg_test',
      ),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.accountRequired,
        ),
      ),
    );
    expect(
      () => exec(
        'vault.folders.create',
        args: <String, Object?>{'name': 'x'},
        confirmed: true,
      ),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.grantRequired,
        ),
      ),
    );
    expect(
      () => exec(
        'vault.folders.create',
        args: <String, Object?>{'name': 'x'},
        grant: 'lgvg_test',
      ),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.confirmationRequired,
        ),
      ),
    );
    final created = await exec(
      'vault.folders.create',
      args: <String, Object?>{'name': 'CLI 文件夹'},
      confirmed: true,
      grant: 'lgvg_test',
    );
    expect(created['name'], 'CLI 文件夹');
    final listed = await exec('vault.folders.list', grant: 'lgvg_test');
    expect((listed['folders'] as List), hasLength(1));
  });
}
