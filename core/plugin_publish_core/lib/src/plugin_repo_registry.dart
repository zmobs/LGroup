import 'dart:convert';
import 'dart:io';

import 'errors.dart';

/// 一个插件在发布侧的本地登记：仓库、最新 tag、市场版本与状态。
///
/// 它不是安装态（那是 `<数据目录>/plugins/installed.json`），只是发布台账：
/// 有了它，`pluginctl status` / `publish` 不必每次重新问 GitHub 或市场。
final class PluginRepoRecord {
  const PluginRepoRecord({
    required this.id,
    this.repo = '',
    this.name = '',
    this.description = '',
    this.latestTag = '',
    this.marketVersion = '',
    this.marketStatus = '',
    this.updatedAt = '',
  });

  final String id;

  /// 可选的 GitHub 仓库 `owner/name`；本地打包直传的插件可以留空。
  final String repo;
  final String name;
  final String description;

  /// 最近一次发布成功（Actions 成功 + Release 校验通过）的 tag。
  final String latestTag;

  /// 市场当前 published 版本。
  final String marketVersion;

  /// `registered` / `released` / `published` / `revoked` / `unknown`。
  final String marketStatus;
  final String updatedAt;

  PluginRepoRecord copyWith({
    String? repo,
    String? name,
    String? description,
    String? latestTag,
    String? marketVersion,
    String? marketStatus,
    String? updatedAt,
  }) {
    return PluginRepoRecord(
      id: id,
      repo: repo ?? this.repo,
      name: name ?? this.name,
      description: description ?? this.description,
      latestTag: latestTag ?? this.latestTag,
      marketVersion: marketVersion ?? this.marketVersion,
      marketStatus: marketStatus ?? this.marketStatus,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'repo': repo,
    'name': name,
    'description': description,
    'latestTag': latestTag,
    'marketVersion': marketVersion,
    'marketStatus': marketStatus,
    'updatedAt': updatedAt,
  };

  static PluginRepoRecord? tryParse(String id, Object? value) {
    if (value is! Map) {
      return null;
    }
    final repo = value['repo'];
    if (repo != null && repo is! String) {
      return null;
    }
    String? text(String key) {
      final raw = value[key];
      return raw is String ? raw : null;
    }

    return PluginRepoRecord(
      id: id,
      repo: repo is String ? repo.trim() : '',
      name: text('name') ?? '',
      description: text('description') ?? '',
      latestTag: text('latestTag') ?? '',
      marketVersion: text('marketVersion') ?? '',
      marketStatus: text('marketStatus') ?? '',
      updatedAt: text('updatedAt') ?? '',
    );
  }
}

/// `<数据目录>/plugin_repos.json` 的读写。
///
/// 文件损坏时抛 [PluginPublishException] 而不是静默清空：台账丢了会导致
/// `status` 看起来像“从没发布过”，比直接报错更难排查。
final class PluginRepoRegistry {
  PluginRepoRegistry(this.file);

  final File file;

  Future<Map<String, PluginRepoRecord>> load() async {
    if (!await file.exists()) {
      return <String, PluginRepoRecord>{};
    }
    final Map<String, Object?>? root;
    try {
      final decoded = jsonDecode(await file.readAsString());
      root = _asStringMap(decoded);
    } on FormatException catch (error) {
      throw PluginPublishException(
        '插件仓库登记表不是合法 JSON：${file.path}（$error）',
        code: 'registry_corrupt',
        exitCode: 1,
      );
    } on FileSystemException catch (error) {
      throw PluginPublishException(
        '读取插件仓库登记表失败：${file.path}（$error）',
        code: 'registry_io',
        exitCode: 1,
      );
    }
    final plugins = root?['plugins'];
    if (plugins is! Map) {
      return <String, PluginRepoRecord>{};
    }
    final result = <String, PluginRepoRecord>{};
    for (final entry in plugins.entries) {
      final id = entry.key;
      if (id is! String || id.trim().isEmpty) {
        continue;
      }
      final record = PluginRepoRecord.tryParse(id.trim(), entry.value);
      if (record != null) {
        result[id.trim()] = record;
      }
    }
    return result;
  }

  Future<PluginRepoRecord?> find(String id) async {
    final values = await load();
    return values[id.trim()];
  }

  Future<void> upsert(PluginRepoRecord record) async {
    final values = await load();
    values[record.id] = record.copyWith(
      updatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    await _save(values);
  }

  Future<void> remove(String id) async {
    final values = await load();
    if (values.remove(id.trim()) == null) {
      return;
    }
    await _save(values);
  }

  Future<void> _save(Map<String, PluginRepoRecord> values) async {
    final payload = <String, Object?>{
      'schemaVersion': 1,
      'plugins': <String, Object?>{
        for (final entry in values.entries) entry.key: entry.value.toJson(),
      },
    };
    await _writeJsonAtomically(file, payload);
  }
}

Future<void> _writeJsonAtomically(
  File file,
  Map<String, Object?> payload,
) async {
  await file.parent.create(recursive: true);
  final temp = File(
    '${file.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
  );
  try {
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(payload),
      flush: true,
    );
    try {
      await temp.rename(file.path);
    } on FileSystemException {
      if (await file.exists()) {
        await file.delete();
      }
      await temp.rename(file.path);
    }
  } on FileSystemException catch (error) {
    throw PluginPublishException(
      '写入插件仓库登记表失败：${file.path}（$error）',
      code: 'registry_io',
      exitCode: 1,
    );
  } finally {
    if (await temp.exists()) {
      try {
        await temp.delete();
      } on FileSystemException {
        // 文件名带 pid 与时间戳，残留不会覆盖下一次写入。
      }
    }
  }
}

Map<String, Object?>? _asStringMap(Object? value) {
  if (value is! Map) {
    return null;
  }
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is String) {
      result[key] = entry.value;
    }
  }
  return result;
}
