import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';

/// 一条市场撤销记录：某个已发布的 (插件 id, 版本) 被下架或判为不安全。
final class PluginRevocation {
  const PluginRevocation({
    required this.pluginId,
    required this.version,
    this.reason = '',
    this.createdAt = 0,
  });

  final String pluginId;
  final String version;
  final String reason;
  final int createdAt;

  static String keyFor(String pluginId, String version) => '$pluginId@$version';

  String get key => keyFor(pluginId, version);

  Map<String, Object?> toJson() => <String, Object?>{
    'pluginId': pluginId,
    'version': version,
    'reason': reason,
    'createdAt': createdAt,
  };

  static PluginRevocation? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final pluginId = _string(value['plugin_id'] ?? value['pluginId']);
    final version = _string(value['version']);
    if (pluginId == null || version == null) {
      return null;
    }
    return PluginRevocation(
      pluginId: pluginId,
      version: version,
      reason: _string(value['reason']) ?? '',
      createdAt: _int(value['created_at'] ?? value['createdAt']) ?? 0,
    );
  }
}

/// 把市场撤销记录持久化到 `<数据目录>/plugins/revocations.json`。
///
/// 市场的 `/revocations` 只在打开市场时拉取；落盘后 [PluginHost] 才能在
/// 启动、重载时把「已安装但被撤销」的版本标成停用，而不是只在市场弹窗里提示。
final class PluginRevocationStore {
  PluginRevocationStore(this.dataDirectory);

  final Directory dataDirectory;

  File get indexFile =>
      File(p.join(dataDirectory.path, 'plugins', 'revocations.json'));

  Future<Map<String, PluginRevocation>> load() async {
    try {
      if (!await indexFile.exists()) {
        return <String, PluginRevocation>{};
      }
      final decoded = jsonDecode(await indexFile.readAsString());
      if (decoded is! Map) {
        return <String, PluginRevocation>{};
      }
      final raw = decoded['revocations'];
      if (raw is! List) {
        return <String, PluginRevocation>{};
      }
      final result = <String, PluginRevocation>{};
      for (final item in raw) {
        final revocation = PluginRevocation.tryParse(item);
        if (revocation != null) {
          result[revocation.key] = revocation;
        }
      }
      return result;
    } catch (error) {
      AppLogger.instance.warn('PluginRevocation', '读取撤销记录失败：$error');
      return <String, PluginRevocation>{};
    }
  }

  /// 合并一批撤销记录；只有内容变化时才落盘并返回 `true`。
  Future<bool> merge(Iterable<PluginRevocation> incoming) async {
    final current = await load();
    var changed = false;
    for (final item in incoming) {
      final existing = current[item.key];
      if (existing == null ||
          existing.reason != item.reason ||
          item.createdAt > existing.createdAt) {
        current[item.key] = item;
        changed = true;
      }
    }
    if (changed) {
      await _write(current);
    }
    return changed;
  }

  Future<void> _write(Map<String, PluginRevocation> values) async {
    await indexFile.parent.create(recursive: true);
    final payload = <String, Object?>{
      'schemaVersion': 1,
      'revocations': <Object?>[for (final item in values.values) item.toJson()],
    };
    await writeStringAtomically(indexFile, jsonEncode(payload));
  }
}

String? _string(Object? value) => value is String ? value : null;

int? _int(Object? value) {
  if (value is num && value.isFinite) {
    return value.toInt();
  }
  return null;
}
