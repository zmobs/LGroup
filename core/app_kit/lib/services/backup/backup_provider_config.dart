import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class BackupProviderConfig {
  const BackupProviderConfig({
    required this.type,
    required this.appKey,
    required this.appSecret,
    required this.appName,
  });

  static const String _configDirectory = 'config';
  static const String _configFileName = 'backup_providers.json';

  final String type;
  final String appKey;
  final String appSecret;
  final String appName;

  String get displayName => switch (type) {
    'baidu' => '百度网盘',
    _ => type,
  };

  static Future<BackupProviderConfig?> loadBundled({
    List<Directory>? searchRoots,
  }) async {
    for (final root in searchRoots ?? _defaultSearchRoots()) {
      final file = File(p.join(root.path, _configDirectory, _configFileName));
      if (!await file.exists()) {
        continue;
      }
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! Map) {
          return null;
        }
        return _parse(decoded.cast<String, Object?>());
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  static List<Directory> _defaultSearchRoots() {
    return [File(Platform.resolvedExecutable).parent, Directory.current];
  }

  static BackupProviderConfig? _parse(Map<String, Object?> document) {
    final rawProviders = document['providers'];
    if (rawProviders is! Map) {
      return null;
    }

    final providers = rawProviders.map((key, value) => MapEntry('$key', value));
    final defaultProvider = document['defaultProvider'] as String?;
    Object? selected;
    String? providerKey;
    if (defaultProvider != null && defaultProvider.trim().isNotEmpty) {
      providerKey = defaultProvider.trim();
      selected = providers[providerKey];
    } else if (providers.length == 1) {
      providerKey = providers.keys.first;
      selected = providers.values.first;
    }
    if (selected is! Map) {
      return null;
    }

    final provider = selected.cast<String, Object?>();
    final type = (provider['type'] as String? ?? providerKey ?? 'baidu')
        .trim()
        .toLowerCase();
    if (type != 'baidu') {
      return null;
    }

    final appKey = _normalizeCredential(provider['appKey'] as String? ?? '');
    final appSecret = _normalizeCredential(
      provider['appSecret'] as String? ?? '',
    );
    final appName = (provider['appName'] as String? ?? '').trim();
    if (appKey.isEmpty || appSecret.isEmpty || !_isValidAppName(appName)) {
      return null;
    }

    return BackupProviderConfig(
      type: type,
      appKey: appKey,
      appSecret: appSecret,
      appName: appName,
    );
  }

  static bool _isValidAppName(String value) {
    return value.isNotEmpty &&
        value != '.' &&
        value != '..' &&
        !value.contains('/') &&
        !value.contains(r'\') &&
        !RegExp(r'[\x00-\x1f]').hasMatch(value);
  }

  static String _normalizeCredential(String value) {
    return value.replaceAll(RegExp(r'[\s\u200B-\u200D\uFEFF]'), '');
  }
}
