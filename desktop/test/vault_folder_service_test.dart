import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/data/app_paths.dart';
import 'package:lgroup_app_kit/services/vault/vault_folder_cipher.dart';
import 'package:lgroup_app_kit/services/vault/vault_folder_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('导入后保持加密，手动进入明文才可读；shutdown 删除明文保留密文', () async {
    final root = await Directory.systemTemp.createTemp('do_builder_vault_svc_');
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final source = await Directory.systemTemp.createTemp(
      'do_builder_vault_source_',
    );
    addTearDown(() async {
      if (await source.exists()) {
        await source.delete(recursive: true);
      }
    });
    final keyFile = File(p.join(source.path, '.ssh', 'id_ed25519'));
    await keyFile.parent.create(recursive: true);
    await keyFile.writeAsString('PRIVATE-KEY');

    final paths = AppPaths(dataDirectory: root);
    final service = VaultFolderService(
      paths: paths,
      masterPassword: 'master-password',
      pollInterval: const Duration(days: 1),
    );

    final folder = await service.importDirectory(source.path, name: 'servers');
    expect(folder.name, 'servers');
    expect(service.fileCountFor(folder.id), 1);

    final workspace = Directory(
      p.join(paths.vaultWorkspacesDirectory.path, folder.id),
    );
    // 导入完成后立即回到加密态：不保留明文工作目录，也不建别名。
    expect(service.isMountedFolder(folder.id), isFalse);
    expect(workspace.existsSync(), isFalse);
    expect(service.aliasPathFor(folder.id), isNull);

    await service.mountFolder(folder.id);
    expect(service.isMountedFolder(folder.id), isTrue);
    expect(service.plaintextUntilFor(folder.id), isNotNull);
    expect(
      await File(p.join(workspace.path, '.ssh', 'id_ed25519')).readAsString(),
      'PRIVATE-KEY',
    );
    expect(File(p.join(workspace.path, 'AGENTS.md')).existsSync(), isTrue);
    expect(await keyFile.readAsString(), 'PRIVATE-KEY');

    // 稳定路径：by-name/<名称> 指向真实工作目录，可直接交给 agent。
    final alias = service.aliasPathFor(folder.id);
    expect(alias, isNotNull);
    expect(p.basename(alias!), 'servers');
    expect(p.dirname(alias), endsWith('by-name'));
    expect(
      await File(p.join(alias, '.ssh', 'id_ed25519')).readAsString(),
      'PRIVATE-KEY',
    );
    expect(service.pathFor(folder.id), alias);

    // workspace.json 记录身份与稳定路径，供 agent 自行发现。
    final info = jsonDecode(
      await File(p.join(workspace.path, '.dobuilder', 'workspace.json'))
          .readAsString(),
    ) as Map<String, dynamic>;
    expect(info['folderId'], folder.id);
    expect(info['aliasPath'], alias);
    expect(info['workspacePath'], workspace.path);
    expect(info['syncStateFile'], endsWith('state.json'));

    final manifest = File(
      p.join(paths.vaultFoldersDirectory.path, folder.id, 'manifest.dbfm'),
    );
    expect(manifest.existsSync(), isTrue);

    // 备份前刷盘：还没等到轮询的新文件也能立即提交成密文。
    await File(p.join(workspace.path, 'extra.txt')).writeAsString('EXTRA');
    await service.flushAll();
    expect(service.fileCountFor(folder.id), 2);

    await service.shutdown();
    service.dispose();
    expect(workspace.existsSync(), isFalse);
    expect(Directory(alias).existsSync(), isFalse);

    final remounted = VaultFolderService(
      paths: paths,
      masterPassword: 'master-password',
      pollInterval: const Duration(days: 1),
    );
    await remounted.loadFolders();
    // 解锁只加载元数据：名称与文件数可读，但没有任何明文目录。
    expect(remounted.folders.single.name, 'servers');
    expect(remounted.folders.single.slug, 'servers');
    expect(remounted.fileCountFor(remounted.folders.single.id), 2);
    expect(remounted.isMountedFolder(remounted.folders.single.id), isFalse);
    expect(remounted.aliasPathFor(remounted.folders.single.id), isNull);
    expect(workspace.existsSync(), isFalse);

    await remounted.mountFolder(remounted.folders.single.id);
    expect(
      await File(p.join(workspace.path, '.ssh', 'id_ed25519')).readAsString(),
      'PRIVATE-KEY',
    );
    final remountedAlias = remounted.aliasPathFor(remounted.folders.single.id);
    expect(remountedAlias, isNotNull);
    expect(p.basename(remountedAlias!), 'servers');
    expect(
      await File(p.join(remountedAlias, '.ssh', 'id_ed25519')).readAsString(),
      'PRIVATE-KEY',
    );

    await remounted.shutdown();
    remounted.dispose();
    expect(manifest.existsSync(), isTrue);
  });

  test('重命名文件夹凭据只改显示名，稳定路径保持不变', () async {
    final root = await Directory.systemTemp.createTemp(
      'do_builder_vault_rename_',
    );
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final source = await Directory.systemTemp.createTemp(
      'do_builder_vault_rename_src_',
    );
    addTearDown(() async {
      if (await source.exists()) {
        await source.delete(recursive: true);
      }
    });
    final keyFile = File(p.join(source.path, '.ssh', 'id_ed25519'));
    await keyFile.parent.create(recursive: true);
    await keyFile.writeAsString('PRIVATE-KEY');

    final paths = AppPaths(dataDirectory: root);
    final service = VaultFolderService(
      paths: paths,
      masterPassword: 'master-password',
      pollInterval: const Duration(days: 1),
    );
    addTearDown(() async {
      await service.shutdown();
      service.dispose();
    });

    final folder = await service.importDirectory(source.path, name: 'servers');
    expect(service.aliasPathFor(folder.id), isNull);

    await expectLater(
      service.renameFolder(folder.id, '   '),
      throwsArgumentError,
      reason: '空白名称不允许',
    );

    // 加密态也能改名：只改加密 manifest 元数据，不建立明文目录。
    await service.renameFolder(folder.id, 'prod-servers');
    expect(service.folders.single.name, 'prod-servers');
    expect(service.folders.single.slug, 'servers');
    expect(service.isMountedFolder(folder.id), isFalse);

    await service.mountFolder(folder.id);
    final aliasPath = service.aliasPathFor(folder.id);
    expect(aliasPath, isNotNull);
    // 显示名只是别名：稳定路径不跟着变，agent 手里的旧路径继续有效。
    expect(p.basename(aliasPath!), 'servers');
    final oldAlias = aliasPath;
    expect(
      FileSystemEntity.typeSync(oldAlias),
      FileSystemEntityType.directory,
      reason: '改名不该作废已交给 agent 的稳定路径',
    );
    expect(
      await File(p.join(aliasPath, '.ssh', 'id_ed25519')).readAsString(),
      'PRIVATE-KEY',
    );
    expect(
      await File(p.join(aliasPath, 'AGENTS.md')).readAsString(),
      contains('prod-servers'),
    );
    final info = jsonDecode(
      await File(p.join(aliasPath, '.dobuilder', 'workspace.json'))
          .readAsString(),
    ) as Map<String, dynamic>;
    expect(info['name'], 'prod-servers');
    expect(info['slug'], 'servers');
    expect(info['aliasPath'], aliasPath);

    // 名称写在加密 manifest 里：重新挂载后仍是新名称，路径仍是原路径。
    await service.shutdown();
    final remounted = VaultFolderService(
      paths: paths,
      masterPassword: 'master-password',
      pollInterval: const Duration(days: 1),
    );
    addTearDown(() async {
      await remounted.shutdown();
      remounted.dispose();
    });
    await remounted.loadFolders();
    expect(remounted.folders.single.name, 'prod-servers');
    expect(remounted.folders.single.slug, 'servers');
    await remounted.mountFolder(remounted.folders.single.id);
    expect(
      p.basename(remounted.aliasPathFor(remounted.folders.single.id)!),
      'servers',
    );
  });

  test('旧数据没有 slug 时按名称补一个，路径与旧版一致', () async {
    final root = await Directory.systemTemp.createTemp(
      'do_builder_vault_legacy_',
    );
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final source = await Directory.systemTemp.createTemp(
      'do_builder_vault_legacy_src_',
    );
    addTearDown(() async {
      if (await source.exists()) {
        await source.delete(recursive: true);
      }
    });

    final paths = AppPaths(dataDirectory: root);
    final service = VaultFolderService(
      paths: paths,
      masterPassword: 'master-password',
      pollInterval: const Duration(days: 1),
    );
    addTearDown(() async {
      await service.shutdown();
      service.dispose();
    });
    final folder = await service.importDirectory(source.path, name: 'servers');
    await service.shutdown();

    // 手工把 manifest 里的 slug 抹掉，模拟旧版本写出的数据。
    final manifestFile = File(
      p.join(paths.vaultFoldersDirectory.path, folder.id, 'manifest.dbfm'),
    );
    final cipher = VaultFolderCipher(
      'master-password',
      folderId: folder.id,
      salt: folder.salt,
    );
    addTearDown(cipher.dispose);
    final decoded = jsonDecode(
      utf8.decode(await cipher.decrypt(await manifestFile.readAsBytes())),
    ) as Map<String, dynamic>;
    decoded.remove('slug');
    await manifestFile.writeAsBytes(
      await cipher.encrypt(utf8.encode(jsonEncode(decoded))),
    );

    final remounted = VaultFolderService(
      paths: paths,
      masterPassword: 'master-password',
      pollInterval: const Duration(days: 1),
    );
    addTearDown(() async {
      await remounted.shutdown();
      remounted.dispose();
    });
    await remounted.loadFolders();

    expect(remounted.folders.single.slug, 'servers');
    await remounted.mountFolder(remounted.folders.single.id);
    expect(
      p.basename(remounted.aliasPathFor(remounted.folders.single.id)!),
      'servers',
      reason: '旧数据的 by-name 路径不能因为迁移而变化',
    );
  });

  test('按名称搜索文件夹凭据', () async {
    final root = await Directory.systemTemp.createTemp(
      'do_builder_vault_search_',
    );
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final source = await Directory.systemTemp.createTemp(
      'do_builder_vault_search_src_',
    );
    addTearDown(() async {
      if (await source.exists()) {
        await source.delete(recursive: true);
      }
    });

    final paths = AppPaths(dataDirectory: root);
    final service = VaultFolderService(
      paths: paths,
      masterPassword: 'master-password',
      pollInterval: const Duration(days: 1),
    );
    addTearDown(() async {
      await service.shutdown();
      service.dispose();
    });

    await service.importDirectory(source.path, name: '生产服务器');
    await service.importDirectory(source.path, name: '数据库配置');

    expect(service.searchFolders('生产').single.name, '生产服务器');
    expect(service.searchFolders('数据库').single.name, '数据库配置');
    expect(service.searchFolders('不存在的关键词'), isEmpty);
    expect(service.searchFolders(''), hasLength(2));
  });

  test('同名文件夹的 slug 与别名目录名都唯一', () async {
    final root = await Directory.systemTemp.createTemp('do_builder_vault_dup_');
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final source = await Directory.systemTemp.createTemp(
      'do_builder_vault_dup_src_',
    );
    addTearDown(() async {
      if (await source.exists()) {
        await source.delete(recursive: true);
      }
    });

    final paths = AppPaths(dataDirectory: root);
    final service = VaultFolderService(
      paths: paths,
      masterPassword: 'master-password',
      pollInterval: const Duration(days: 1),
    );
    addTearDown(() async {
      await service.shutdown();
      service.dispose();
    });

    await service.importDirectory(source.path, name: 'servers');
    await service.importDirectory(source.path, name: 'servers');

    final slugs = service.folders.map((folder) => folder.slug).toList();
    expect(slugs.toSet(), hasLength(2), reason: 'slug 不能重名');
    // slug 就是别名目录名：两者必须对得上，否则「复制路径」会给出对不上的入口。
    for (final folder in service.folders) {
      await service.mountFolder(folder.id);
      expect(p.basename(service.aliasPathFor(folder.id)!), folder.slug);
    }
  });

  test('明文阶段倒计时到期自动加密并删除明文目录', () async {
    final root = await Directory.systemTemp.createTemp('do_builder_vault_ttl_');
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    final source = await Directory.systemTemp.createTemp(
      'do_builder_vault_ttl_src_',
    );
    addTearDown(() async {
      if (await source.exists()) {
        await source.delete(recursive: true);
      }
    });
    await File(p.join(source.path, 'config.yaml')).writeAsString('v1');

    final paths = AppPaths(dataDirectory: root);
    final service = VaultFolderService(
      paths: paths,
      masterPassword: 'master-password',
      pollInterval: const Duration(days: 1),
      plaintextDuration: const Duration(milliseconds: 200),
      expiryCheckInterval: const Duration(milliseconds: 40),
    );
    addTearDown(() async {
      await service.shutdown();
      service.dispose();
    });

    final folder = await service.importDirectory(source.path, name: 'servers');
    await service.mountFolder(folder.id);
    expect(service.isMountedFolder(folder.id), isTrue);
    expect(
      service.plaintextRemaining(folder.id),
      isA<Duration>(),
      reason: '明文阶段应记录到期倒计时',
    );
    final workspace = Directory(
      p.join(paths.vaultWorkspacesDirectory.path, folder.id),
    );
    expect(workspace.existsSync(), isTrue);
    expect(service.aliasPathFor(folder.id), isNotNull);

    // 一键续期：倒计时重置为完整时长，仍在明文阶段。
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final previousUntil = service.plaintextUntilFor(folder.id);
    final extended = await service.extendPlaintext(folder.id);
    expect(previousUntil, isNotNull);
    expect(extended.isAfter(previousUntil!), isTrue);
    expect(service.isMountedFolder(folder.id), isTrue);
    expect(
      service.plaintextRemaining(folder.id)!.inMilliseconds,
      greaterThan(150),
    );

    // 等到倒计时结束：自动收口回加密态，明文目录与别名一起消失。
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while ((service.isMountedFolder(folder.id) ||
            workspace.existsSync() ||
            service.aliasPathFor(folder.id) != null) &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    expect(service.isMountedFolder(folder.id), isFalse);
    expect(service.plaintextUntilFor(folder.id), isNull);
    expect(service.plaintextRemaining(folder.id), isNull);
    expect(workspace.existsSync(), isFalse);
    expect(service.aliasPathFor(folder.id), isNull);
    expect(service.fileCountFor(folder.id), 1);

    // 到期后密文仍完整，可再次手动进入明文。
    await service.mountFolder(folder.id);
    expect(
      await File(p.join(service.pathFor(folder.id), 'config.yaml'))
          .readAsString(),
      'v1',
    );
  });
}
