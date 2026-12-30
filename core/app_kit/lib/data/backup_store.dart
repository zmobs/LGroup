import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import '../core/secret_protector.dart';
import '../models/backup_models.dart';

/// 备份配置与同步状态都保存在数据目录的独立 JSON 文件中。
///
/// 这样加密数据库只保存密码条目，只在用户修改密码时才会被写入。
/// 这两个文件都不参与云端备份。
class BackupStore {
  BackupStore(Directory dataDirectory)
    : _configFile = File(p.join(dataDirectory.path, 'backup_config.json')),
      _stateFile = File(p.join(dataDirectory.path, 'backup_state.json'));

  static const String configFileName = 'backup_config.json';
  static const String stateFileName = 'backup_state.json';

  final File _configFile;
  final File _stateFile;

  Future<BackupConfig> loadConfig() async {
    final json = await _readJson(_configFile);
    if (json == null) {
      return BackupConfig();
    }
    return BackupConfig.fromJson(
      _transformConfig(json, SecretProtector.readOrKeep),
    );
  }

  Future<void> saveConfig(BackupConfig config) {
    return _writeJson(
      _configFile,
      _transformConfig(config.toJson(), SecretProtector.protectIfNeeded),
    );
  }

  Future<BackupState> loadState() async {
    final json = await _readJson(_stateFile);
    if (json == null) {
      return BackupState();
    }
    return BackupState.fromJson(json);
  }

  Future<void> saveState(BackupState state) {
    return _writeJson(_stateFile, state.toJson());
  }

  Future<void> clearState() async {
    if (await _stateFile.exists()) {
      await _stateFile.delete();
    }
  }

  /// 把旧版本存在 SQLCipher 数据库中的备份配置迁移到独立文件。
  ///
  /// 旧版本还在这里保存同步状态，但旧状态针对的是历史上的整体快照，
  /// 与新结构不兼容，直接丢弃，首次同步会重新上传全部文件。
  Future<void> migrateLegacy(Database db) async {
    final legacyTables = await _existingLegacyTables(db);
    if (legacyTables.isEmpty) {
      return;
    }

    if (!await _configFile.exists() &&
        legacyTables.contains('backup_settings')) {
      try {
        final rows = await db.query(
          'backup_settings',
          columns: ['data'],
          where: 'id = ?',
          whereArgs: [1],
          limit: 1,
        );
        final raw = rows.isEmpty ? null : rows.first['data'] as String?;
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            await saveConfig(
              BackupConfig.fromJson(decoded.cast<String, Object?>()),
            );
          }
        }
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'BackupStore',
          '迁移旧备份配置失败',
          error: error,
          stackTrace: stackTrace,
        );
        // 旧配置无法解析时保持未配置状态，用户重新填写即可。
      }
    }

    for (final table in legacyTables) {
      try {
        await db.execute('DROP TABLE IF EXISTS $table');
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'BackupStore',
          '删除旧备份数据表失败：$table',
          error: error,
          stackTrace: stackTrace,
        );
        // 删除失败不影响后续使用，只是数据库会保留一个空表。
      }
    }
  }

  Future<Set<String>> _existingLegacyTables(Database db) async {
    try {
      final rows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name IN ('backup_settings', 'backup_files')",
      );
      return {
        for (final row in rows)
          if (row['name'] is String) row['name'] as String,
      };
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'BackupStore',
        '查询旧备份数据表失败',
        error: error,
        stackTrace: stackTrace,
      );
      return const {};
    }
  }

  static const List<String> _secretFields = <String>[
    'appSecret',
    'accessToken',
    'refreshToken',
  ];

  static Map<String, Object?> _transformConfig(
    Map<String, Object?> json,
    String Function(String) transform,
  ) {
    final result = Map<String, Object?>.from(json);
    _transformSecrets(result, transform);
    final nested = result['baidu'];
    if (nested is Map) {
      final baidu = Map<String, Object?>.from(nested.cast<String, Object?>());
      _transformSecrets(baidu, transform);
      result['baidu'] = baidu;
    }
    final destinations = result['destinations'];
    if (destinations is List) {
      result['destinations'] = [
        for (final raw in destinations)
          if (raw is Map)
            _transformDestination(raw.cast<String, Object?>(), transform)
          else
            raw,
      ];
    }
    return result;
  }

  static Map<String, Object?> _transformDestination(
    Map<String, Object?> destination,
    String Function(String) transform,
  ) {
    final result = Map<String, Object?>.from(destination);
    final secrets = result['secrets'];
    if (secrets is Map) {
      final transformed = Map<String, Object?>.from(
        secrets.cast<String, Object?>(),
      );
      for (final key in transformed.keys.toList()) {
        final value = transformed[key];
        if (value is String) {
          transformed[key] = transform(value);
        }
      }
      result['secrets'] = transformed;
    }
    return result;
  }

  static void _transformSecrets(
    Map<String, Object?> json,
    String Function(String) transform,
  ) {
    for (final key in _secretFields) {
      final value = json[key];
      if (value is String) {
        json[key] = transform(value);
      }
    }
  }

  Future<Map<String, Object?>?> _readJson(File file) async {
    try {
      if (!await file.exists()) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        return decoded.cast<String, Object?>();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'BackupStore',
        '读取 JSON 文件失败：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
    return null;
  }

  Future<void> _writeJson(File file, Map<String, Object?> json) {
    return writeStringAtomically(file, jsonEncode(json));
  }
}
