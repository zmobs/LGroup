import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../models/chat_models.dart';
import '../../models/chat_usage.dart';
import 'chat_credentials_store.dart';

class ChatUsageException implements Exception {
  const ChatUsageException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 查询终端聊天室 Worker 的连通性与远端用量。
///
/// 凭据从 [ChatCredentialsStore] 读取（Token 由 DPAPI 保护），只在真正刷新时
/// 发起网络请求。服务端需部署 `0002_usage.sql` 迁移后才会有用量数据。
class ChatUsageService extends ChangeNotifier {
  ChatUsageService({
    required this.store,
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  final ChatCredentialsStore store;
  final http.Client _client;
  final Duration timeout;

  ChatCredentials? _credentials;
  ChatUsage? _usage;
  bool _loading = false;
  bool _checking = false;
  bool _disposed = false;
  bool? _serverReachable;
  String? _error;
  String? _healthError;
  Future<void>? _loadFuture;

  ChatCredentials? get credentials => _credentials;

  ChatUsage? get usage => _usage;

  bool get loading => _loading;

  bool get checking => _checking;

  bool? get serverReachable => _serverReachable;

  String? get error => _error;

  String? get healthError => _healthError;

  bool get hasCredentials => _credentials != null;

  Future<void> loadCredentials({bool force = false}) {
    if (!force && _credentials != null) {
      return Future.value();
    }
    return _loadFuture ??= _loadCredentials().whenComplete(() {
      _loadFuture = null;
    });
  }

  Future<void> _loadCredentials() async {
    _credentials = await store.read();
    _notify();
  }

  /// 网络请求可能在宿主释放之后才回来；已 dispose 的 ChangeNotifier 不能再通知。
  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Map<String, String> _terminalHeaders() {
    final credentials = _credentials;
    if (credentials == null) {
      throw const ChatUsageException('尚未配置云端凭据，请先到「终端聊天室」页登录');
    }
    final base = credentials.httpBase;
    if (base.isEmpty) {
      throw const ChatUsageException('服务器地址无效');
    }
    return <String, String>{
      'x-terminal-id': credentials.terminalId,
      'x-terminal-token': credentials.token,
      'accept': 'application/json',
      'user-agent': 'DoBuilder/1.0',
    };
  }

  Future<bool> checkHealth({String? serverUrl}) async {
    if (_checking) {
      return _serverReachable ?? false;
    }
    var base = normalizeChatServerUrl(serverUrl ?? '');
    if (base.isEmpty) {
      await loadCredentials();
      try {
        _terminalHeaders();
        base = _credentials!.httpBase;
      } on ChatUsageException catch (error) {
        _healthError = error.message;
        _serverReachable = false;
        _notify();
        return false;
      }
    }

    _checking = true;
    _healthError = null;
    _notify();
    try {
      final response = await _client
          .get(Uri.parse('$base/health'))
          .timeout(timeout);
      final ok = response.statusCode >= 200 && response.statusCode < 300;
      _serverReachable = ok;
      if (!ok) {
        _healthError = '服务器返回 HTTP ${response.statusCode}';
      }
      return ok;
    } on TimeoutException {
      _serverReachable = false;
      _healthError = '连接超时，请检查网络与 Worker 地址';
    } on SocketException catch (error) {
      _serverReachable = false;
      _healthError = '无法连接服务器：${error.message}';
    } on http.ClientException catch (error) {
      _serverReachable = false;
      _healthError = '无法连接服务器：${error.message}';
    } catch (error) {
      _serverReachable = false;
      _healthError = '检查失败：$error';
    } finally {
      _checking = false;
      _notify();
    }
    return false;
  }

  Future<void> refresh() async {
    if (_loading) {
      return;
    }
    await loadCredentials();
    late final Uri uri;
    late final Map<String, String> headers;
    try {
      headers = _terminalHeaders();
      uri = Uri.parse('${_credentials!.httpBase}/api/usage');
    } on ChatUsageException catch (error) {
      _error = error.message;
      _usage = null;
      _notify();
      return;
    }

    _loading = true;
    _error = null;
    _notify();

    try {
      final response = await _client
          .get(uri, headers: headers)
          .timeout(timeout);
      if (response.statusCode == 401) {
        throw const ChatUsageException('终端凭据无效或已吊销');
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ChatUsageException('用量接口返回 HTTP ${response.statusCode}');
      }
      final body = utf8.decode(response.bodyBytes, allowMalformed: true);
      if (body.isEmpty) {
        throw const FormatException('用量接口返回空响应');
      }
      _usage = ChatUsage.fromJson(jsonDecode(body));
      _serverReachable = true;
      _healthError = null;
    } on TimeoutException {
      _error = '用量查询超时，请检查网络';
      _usage = null;
    } on SocketException catch (error) {
      _error = '无法连接服务器：${error.message}';
      _usage = null;
    } on http.ClientException catch (error) {
      _error = '无法连接服务器：${error.message}';
      _usage = null;
    } on FormatException catch (error) {
      _error = '用量数据格式无法识别：${error.message}';
      _usage = null;
    } on ChatUsageException catch (error) {
      _error = error.message;
      _usage = null;
    } catch (error) {
      _error = '用量查询失败：$error';
      _usage = null;
    } finally {
      _loading = false;
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _client.close();
    super.dispose();
  }
}
