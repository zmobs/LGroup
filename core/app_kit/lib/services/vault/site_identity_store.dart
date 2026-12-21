import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';

/// 站点身份服务的开关与端口。
///
/// 站点私钥在 SQLCipher 的 `vault_site_keys` 表里，这里只存部署事实（是否监听、
/// 监听端口）。旧版 `external_access.json`（含已退役的凭据读取令牌）只迁移前两个
/// 字段，令牌不再读取。
class SiteIdentityStore extends ChangeNotifier {
  SiteIdentityStore();

  static final SiteIdentityStore instance = SiteIdentityStore();

  /// 默认端口。管理后台服务端配置里的 `admin.siteAuth.signUrl` 默认使用它。
  static const int defaultPort = 47821;

  static const String _fileName = 'site_identity.json';
  static const String _legacyFileName = 'external_access.json';
  static const int _version = 1;

  File? _file;
  bool _enabled = false;
  int _port = defaultPort;

  bool get isReady => _file != null;

  /// 是否允许站点身份签名（关闭后不监听任何端口）。
  bool get enabled => _enabled;

  int get port => _port;

  File? get file => _file;

  Future<void> init(Directory dataDirectory) async {
    try {
      final directory = Directory(p.join(dataDirectory.path, 'vault'));
      await directory.create(recursive: true);
      final file = File(p.join(directory.path, _fileName));
      _file = file;
      _enabled = false;
      _port = defaultPort;

      // 先读新文件；旧部署没有新文件时迁移旧的开关和端口（忽略旧令牌表）。
      var source = file;
      var migrated = false;
      if (!await source.exists()) {
        final legacy = File(p.join(directory.path, _legacyFileName));
        if (await legacy.exists()) {
          source = legacy;
          migrated = true;
        }
      }
      if (await source.exists()) {
        final raw = await source.readAsString();
        if (raw.trim().isNotEmpty) {
          _apply(jsonDecode(raw));
        }
      }
      if (migrated) {
        await _persist();
      }
      notifyListeners();
    } catch (error, stackTrace) {
      _file = null;
      AppLogger.instance.warn(
        'SiteIdentity',
        '读取站点身份配置失败，按关闭处理',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _apply(Object? decoded) {
    if (decoded is! Map) {
      return;
    }
    _enabled = decoded['enabled'] == true;
    final port = decoded['port'];
    if (port is int && _isValidPort(port)) {
      _port = port;
    }
  }

  Future<void> setEnabled(bool enabled) async {
    if (_enabled == enabled) {
      return;
    }
    _enabled = enabled;
    notifyListeners();
    await _persist();
    AppLogger.instance.info('SiteIdentity', '站点身份服务${enabled ? '开启' : '关闭'}');
  }

  /// 改端口；非法端口返回 false 且不落盘。
  Future<bool> setPort(int port) async {
    if (!_isValidPort(port) || port == _port) {
      return _isValidPort(port);
    }
    _port = port;
    notifyListeners();
    await _persist();
    AppLogger.instance.info('SiteIdentity', '站点身份服务端口改为 $port');
    return true;
  }

  static bool _isValidPort(int port) => port >= 1024 && port <= 65535;

  Future<void> _persist() async {
    final file = _file;
    if (file == null) {
      return;
    }
    try {
      await writeStringAtomically(
        file,
        const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
          'version': _version,
          'enabled': _enabled,
          'port': _port,
        }),
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'SiteIdentity',
        '保存站点身份配置失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
