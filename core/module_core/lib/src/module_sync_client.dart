import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'config_sync.dart';

/// 模块配置同步接口调用失败。
class ModuleSyncException implements Exception {
  const ModuleSyncException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  /// 服务端还是旧版本（没有 `/api/modules/*` 路由）：调用方应静默跳过而不是报错。
  bool get unsupported => statusCode == 404;

  @override
  String toString() => message;
}

/// 一次 `POST /api/modules/<module>/sync` 的结果。
class ModuleSyncResult {
  const ModuleSyncResult({required this.revision, required this.records});

  final int revision;
  final List<SyncRecord> records;
}

/// 账号级模块配置同步的 HTTP 客户端。
///
/// 两种身份二选一：账号会话（[accessToken] → `Authorization: Bearer`，主终端用）
/// 或分身 / CLI 的终端凭据（[terminalId] + [terminalToken] → `x-terminal-*`，
/// 服务端按终端归属解析到账号）。协议与字段口径只有这一份，Flutter 与 worker 共用。
class ModuleSyncClient {
  ModuleSyncClient({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  Future<ModuleSyncResult> sync({
    required String serverUrl,
    String? accessToken,
    String? terminalId,
    String? terminalToken,
    required String module,
    required int since,
    required List<SyncRecord> changes,
  }) async {
    final base = serverUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse('$base/api/modules/$module/sync');
    final headers = _authHeaders(
      accessToken: accessToken,
      terminalId: terminalId,
      terminalToken: terminalToken,
    );
    try {
      final response = await _client
          .post(
            uri,
            headers: headers,
            body: jsonEncode(<String, Object?>{
              'since': since,
              'changes': [for (final change in changes) change.toJson()],
            }),
          )
          .timeout(timeout);
      final decoded = _decode(response);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final message = decoded['error'];
        throw ModuleSyncException(
          message is String && message.trim().isNotEmpty
              ? message
              : '同步失败（HTTP ${response.statusCode}）',
          statusCode: response.statusCode,
        );
      }
      final revision = decoded['revision'];
      final rawRecords = decoded['records'];
      final records = <SyncRecord>[];
      if (rawRecords is List) {
        for (final item in rawRecords) {
          final record = SyncRecord.tryParse(item);
          if (record != null) {
            records.add(record);
          }
        }
      }
      return ModuleSyncResult(
        revision: revision is num && revision.isFinite
            ? revision.toInt()
            : since,
        records: records,
      );
    } on TimeoutException {
      throw const ModuleSyncException('模块同步请求超时');
    } on SocketException catch (error) {
      throw ModuleSyncException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw ModuleSyncException('模块同步请求失败：${error.message}');
    }
  }

  Map<String, String> _authHeaders({
    String? accessToken,
    String? terminalId,
    String? terminalToken,
  }) {
    final headers = <String, String>{
      'content-type': 'application/json',
      'accept': 'application/json',
    };
    final token = accessToken?.trim() ?? '';
    if (token.isNotEmpty) {
      headers['authorization'] = 'Bearer $token';
      return headers;
    }
    final id = terminalId?.trim() ?? '';
    final secret = terminalToken?.trim() ?? '';
    if (id.isEmpty || secret.isEmpty) {
      throw const ModuleSyncException('缺少同步凭据：需要账号会话或终端凭据');
    }
    headers['x-terminal-id'] = id;
    headers['x-terminal-token'] = secret;
    return headers;
  }

  Map<String, dynamic> _decode(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // 非 JSON 响应按状态码处理。
    }
    return <String, dynamic>{};
  }

  void close() => _client.close();
}
