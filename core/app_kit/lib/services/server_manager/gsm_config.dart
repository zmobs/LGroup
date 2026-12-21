import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';

/// 面板插件保存的 go-server-manager 连接配置。
///
/// 只保存非敏感定位信息与一把管理密钥；密钥用于 AES-256-GCM 信封，
/// 不会上传到任何第三方。
class GsmConfig {
  const GsmConfig({
    this.serverUrl = '',
    this.appId = 'admin',
    this.keyVersion = 1,
    this.key = '',
    this.insecureTls = true,
    this.timeoutSeconds = 20,
  });

  final String serverUrl;
  final String appId;
  final int keyVersion;
  final String key;
  final bool insecureTls;
  final int timeoutSeconds;

  bool get isConfigured =>
      serverUrl.trim().isNotEmpty &&
      appId.trim().isNotEmpty &&
      key.trim().isNotEmpty &&
      keyVersion > 0;

  GsmConfig copyWith({
    String? serverUrl,
    String? appId,
    int? keyVersion,
    String? key,
    bool? insecureTls,
    int? timeoutSeconds,
  }) {
    return GsmConfig(
      serverUrl: serverUrl ?? this.serverUrl,
      appId: appId ?? this.appId,
      keyVersion: keyVersion ?? this.keyVersion,
      key: key ?? this.key,
      insecureTls: insecureTls ?? this.insecureTls,
      timeoutSeconds: timeoutSeconds ?? this.timeoutSeconds,
    );
  }

  factory GsmConfig.fromJson(Map<String, dynamic> json) {
    return GsmConfig(
      serverUrl: '${json['serverUrl'] ?? ''}'.trim(),
      appId: '${json['appId'] ?? 'admin'}'.trim().isEmpty
          ? 'admin'
          : '${json['appId']}'.trim(),
      keyVersion: _intOr(json['keyVersion'], 1),
      key: '${json['key'] ?? ''}'.trim(),
      insecureTls: json['insecureTls'] is bool
          ? json['insecureTls'] as bool
          : true,
      timeoutSeconds: _intOr(json['timeoutSeconds'], 20),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'serverUrl': serverUrl,
    'appId': appId,
    'keyVersion': keyVersion,
    'key': key,
    'insecureTls': insecureTls,
    'timeoutSeconds': timeoutSeconds,
  };

  static int _intOr(Object? value, int fallback) {
    if (value is int) {
      return value;
    }
    return int.tryParse('${value ?? ''}') ?? fallback;
  }
}

/// 配置读写：`<数据目录>/go_server_manager/config.json`。
class GsmConfigStore {
  GsmConfigStore(this.dataDirectory);

  final Directory dataDirectory;

  File get file =>
      File(p.join(dataDirectory.path, 'go_server_manager', 'config.json'));

  Future<GsmConfig> load() async {
    try {
      if (!await file.exists()) {
        return const GsmConfig();
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return const GsmConfig();
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const GsmConfig();
      }
      return GsmConfig.fromJson(<String, dynamic>{
        for (final entry in decoded.entries) '${entry.key}': entry.value,
      });
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'GsmConfig',
        '读取 go-server-manager 配置失败，按未配置处理',
        error: error,
        stackTrace: stackTrace,
      );
      return const GsmConfig();
    }
  }

  Future<void> save(GsmConfig config) async {
    final target = file;
    await target.parent.create(recursive: true);
    await writeStringAtomically(
      target,
      const JsonEncoder.withIndent('  ').convert(config.toJson()),
    );
    AppLogger.instance.info(
      'GsmConfig',
      '已保存 go-server-manager 连接：${config.appId}@${config.serverUrl}',
    );
  }
}
