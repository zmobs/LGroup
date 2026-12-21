import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import '../models/vault_folder.dart';
import 'app_paths.dart';

/// 对 `<dataDir>/vault_folders/registry.json` 的原子读写。
class VaultFolderRepository {
  VaultFolderRepository(this.paths);

  final AppPaths paths;

  File get registryFile =>
      File(p.join(paths.vaultFoldersDirectory.path, 'registry.json'));

  Future<List<VaultFolder>> load() async {
    final file = registryFile;
    if (!await file.exists()) {
      return const [];
    }
    try {
      final raw = jsonDecode(await file.readAsString());
      final list = raw is Map ? raw['folders'] : raw;
      if (list is! List) {
        return const [];
      }
      final folders = <VaultFolder>[];
      for (final item in list) {
        final folder = VaultFolder.fromRegistryJson(item);
        if (folder != null) {
          folders.add(folder);
        }
      }
      return folders;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '读取 registry.json 失败',
        error: error,
        stackTrace: stackTrace,
      );
      return const [];
    }
  }

  Future<void> save(List<VaultFolder> folders) async {
    await paths.vaultFoldersDirectory.create(recursive: true);
    final content = const JsonEncoder.withIndent('  ').convert({
      'version': 1,
      'folders': [for (final folder in folders) folder.toRegistryJson()],
    });
    await writeStringAtomically(registryFile, content);
  }
}
