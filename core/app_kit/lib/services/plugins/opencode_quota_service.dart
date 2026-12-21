import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../data/app_config.dart';
import '../../models/opencode_quota.dart';
import '../../modules/dashboard/domain/dashboard_refresh_result.dart';

class OpencodeQuotaException implements Exception {
  const OpencodeQuotaException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// OpenCode Go 套餐额度查询。
///
/// Key 保存在 `config.json` 的 `plugins.opencode_quota.apiKey`，读写时由
/// [AppConfig] 统一做 DPAPI 保护。只有面板真正展示这个插件时才发起网络请求。
class OpencodeQuotaService extends ChangeNotifier {
  OpencodeQuotaService({
    http.Client? client,
    AppConfig? config,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client(),
       _config = config ?? AppConfig.instance;

  static final OpencodeQuotaService instance = OpencodeQuotaService();

  static const String pluginId = 'opencode_quota';

  /// 合并后的市场插件 id；配置存储键、数据源 id 与宿主动作命名空间仍沿用旧值。
  static const String marketPluginId = 'com.dobuilder.opencode';
  static const String usageUrl = 'https://opencode.ai/zen/go/v1/usage';
  static const String consoleUrl = 'https://opencode.ai/console';

  final http.Client _client;
  final AppConfig _config;
  final Duration timeout;

  String _apiKey = '';
  bool _keyLoaded = false;
  Future<void>? _configFuture;
  bool _loading = false;
  OpencodeQuota? _quota;
  String? _error;

  String get apiKey => _apiKey;

  bool get hasApiKey => _apiKey.isNotEmpty;

  bool get loading => _loading;

  OpencodeQuota? get quota => _quota;

  String? get error => _error;

  Future<void> loadConfig() {
    if (_keyLoaded) {
      return Future.value();
    }
    return _configFuture ??= _loadConfig().whenComplete(() {
      _configFuture = null;
    });
  }

  Future<void> _loadConfig() async {
    final values = await _config.readPluginConfig(pluginId);
    final rawKey = values['apiKey'];
    _apiKey = rawKey is String ? rawKey.trim() : '';
    _keyLoaded = true;
    notifyListeners();
  }

  Future<void> saveApiKey(String apiKey) async {
    final trimmed = apiKey.trim();
    _apiKey = trimmed;
    _keyLoaded = true;
    await _config.writePluginConfig(
      pluginId,
      trimmed.isEmpty ? const {} : {'apiKey': trimmed},
    );
    _quota = null;
    _error = null;
    notifyListeners();
    if (trimmed.isNotEmpty) {
      await refresh();
    }
  }

  /// 刷新额度并把成功/失败结果返回给调度层。
  ///
  /// 错误同时保留在 [error] 里供卡片显示，但不再靠调用方读取该字段判断结果。
  Future<DashboardRefreshResult> refresh() async {
    final stopwatch = Stopwatch()..start();
    DashboardRefreshResult result(bool ok, String message) {
      return DashboardRefreshResult(
        ok: ok,
        message: message,
        duration: stopwatch.elapsed,
      );
    }

    if (_loading) {
      return result(true, '上一次刷新尚未结束，跳过本次');
    }
    if (!_keyLoaded) {
      await loadConfig();
    }
    if (_loading) {
      return result(true, '上一次刷新尚未结束，跳过本次');
    }
    if (_apiKey.isEmpty) {
      _quota = null;
      _error = '尚未配置 API Key';
      notifyListeners();
      return result(false, _error!);
    }

    _loading = true;
    _error = null;
    notifyListeners();

    try {
      final response = await _client
          .get(
            Uri.parse(usageUrl),
            headers: {
              'Authorization': 'Bearer $_apiKey',
              'Accept': 'application/json',
              'User-Agent': 'DoBuilder/1.0',
            },
          )
          .timeout(timeout);

      if (response.statusCode == 401) {
        throw const OpencodeQuotaException('API Key 无效或已过期');
      }
      if (response.statusCode == 403) {
        throw const OpencodeQuotaException('该 API Key 未订阅 OpenCode Go');
      }
      if (response.statusCode == 404) {
        throw const OpencodeQuotaException('额度接口不可用，可能已变更');
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw OpencodeQuotaException('额度接口返回 ${response.statusCode}');
      }

      final body = utf8.decode(response.bodyBytes, allowMalformed: true);
      final decoded = body.isEmpty ? null : jsonDecode(body);
      _quota = OpencodeQuota.fromJson(decoded);
    } on TimeoutException {
      _error = '额度查询超时，请检查网络连接';
      _quota = null;
    } on SocketException catch (error) {
      _error = '无法连接额度接口：${error.message}';
      _quota = null;
    } on http.ClientException catch (error) {
      _error = '无法连接额度接口：${error.message}';
      _quota = null;
    } on FormatException {
      _error = '额度数据格式无法识别';
      _quota = null;
    } on OpencodeQuotaException catch (error) {
      _error = error.message;
      _quota = null;
    } catch (error) {
      _error = '额度查询失败：$error';
      _quota = null;
    } finally {
      _loading = false;
      notifyListeners();
    }
    return result(_error == null, _error ?? '额度已更新');
  }

  void close() => _client.close();
}
