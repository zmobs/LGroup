import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';

/// 插件包内脚本（QuickJS）可用的持久化存储。
///
/// 每个插件一个文件：`<数据目录>/plugin_storage/<pluginId>.json`，与安装目录
/// 分开，卸载插件不会连带删除用户授权给脚本的数据。键与总大小都有上限，
/// 写入走原子替换 + 串行队列，避免两个动作同时写坏文件。
final class PluginStorage {
  PluginStorage({required this.dataDirectory, required this.pluginId});

  static const int maxKeys = 200;
  static const int maxBytes = 512 * 1024;
  static const int maxKeyLength = 64;
  static final RegExp _keyPattern = RegExp(r'^[A-Za-z0-9_.-]{1,64}$');

  final Directory dataDirectory;
  final String pluginId;

  Map<String, Object?>? _values;
  Future<void> _writeQueue = Future<void>.value();

  File get storageFile =>
      File(p.join(dataDirectory.path, 'plugin_storage', '$pluginId.json'));

  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _writeQueue.then((_) => action());
    _writeQueue = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<Map<String, Object?>> _load() async {
    final cached = _values;
    if (cached != null) {
      return cached;
    }
    final values = <String, Object?>{};
    try {
      final file = storageFile;
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          final raw = decoded['values'];
          if (raw is Map) {
            for (final entry in raw.entries) {
              if (entry.key is String) {
                values[entry.key as String] = entry.value;
              }
            }
          }
        }
      }
    } catch (error) {
      AppLogger.instance.warn(
        'PluginStorage',
        '读取插件 $pluginId 的存储失败，将从空存储开始：$error',
      );
    }
    _values = values;
    return values;
  }

  Future<Object?> get(String key) async {
    _checkKey(key);
    final values = await _load();
    return values[key];
  }

  Future<void> set(String key, Object? value) {
    _checkKey(key);
    return _serialized(() async {
      final values = await _load();
      final next = Map<String, Object?>.from(values);
      if (value == null) {
        next.remove(key);
      } else {
        next[key] = value;
      }
      if (next.length > maxKeys) {
        throw StateError('插件存储最多 $maxKeys 个键');
      }
      // 用实际落盘形态计数，避免把不可编码的值写进去。
      final encoded = jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'values': next,
      });
      if (encoded.length > maxBytes) {
        throw StateError('插件存储超过 ${maxBytes ~/ 1024} KiB 上限');
      }
      await writeStringAtomically(storageFile, encoded);
      _values = next;
    });
  }

  Future<void> remove(String key) {
    _checkKey(key);
    return _serialized(() async {
      final values = await _load();
      if (!values.containsKey(key)) {
        return;
      }
      final next = Map<String, Object?>.from(values)..remove(key);
      final encoded = jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'values': next,
      });
      await writeStringAtomically(storageFile, encoded);
      _values = next;
    });
  }

  void _checkKey(String key) {
    if (key.isEmpty || key.length > maxKeyLength) {
      throw ArgumentError('存储键长度必须在 1~$maxKeyLength 之间');
    }
    if (!_keyPattern.hasMatch(key)) {
      throw ArgumentError('存储键只能包含字母、数字、下划线、点和连字符');
    }
  }

  /// 测试/重启模拟用：丢弃内存缓存，下次读取重新读盘。
  void resetCache() {
    _values = null;
  }
}
