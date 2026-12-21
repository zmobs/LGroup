import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'protocol.dart';

class PairingException implements Exception {
  const PairingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 配对成功返回的一组凭据；room/slotId 由服务端下发，客户端不猜。
class AgentCredentials {
  const AgentCredentials({
    required this.terminalId,
    required this.token,
    required this.room,
    required this.slotId,
  });

  final String terminalId;
  final String token;
  final String room;
  final String slotId;

  static AgentCredentials? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    final token = map['token'];
    final slotId = map['slotId'];
    if (id is! String ||
        id.isEmpty ||
        token is! String ||
        token.isEmpty ||
        slotId is! String ||
        slotId.isEmpty) {
      return null;
    }
    final room = map['room'];
    return AgentCredentials(
      terminalId: id,
      token: token,
      room: room is String && room.isNotEmpty ? room : kChatDefaultRoom,
      slotId: slotId,
    );
  }
}

/// 分身侧配对接口：`POST /api/pair/claim`，只凭一次性码换凭据。
class PairingClient {
  PairingClient({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
    this.userAgent = 'DoBuilderAgent/0.0.0',
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  /// 请求头 `user-agent`，由宿主注入自己的版本标签。
  final String userAgent;

  Future<AgentCredentials> claim({
    required String serverUrl,
    required String code,
    required String displayName,
  }) async {
    final securityError = insecureChatServerUrlError(serverUrl);
    if (securityError != null) {
      throw PairingException(securityError);
    }
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      throw const PairingException('Worker 地址无效');
    }
    final uri = Uri.parse('$base/api/pair/claim');
    final http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: <String, String>{
              'content-type': 'application/json; charset=utf-8',
              'accept': 'application/json',
              'user-agent': userAgent,
            },
            body: jsonEncode(<String, dynamic>{
              'code': code,
              'displayName': displayName,
              'deviceLabel': displayName,
            }),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const PairingException('连接服务器超时，请检查网络');
    } on SocketException catch (error) {
      throw PairingException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw PairingException('无法连接服务器：${error.message}');
    }

    final decoded = _decode(response);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final detail = decoded?['error'];
      throw PairingException(
        '${detail is String && detail.isNotEmpty ? detail : '配对失败'}'
        '（HTTP ${response.statusCode}）',
      );
    }
    final credentials = AgentCredentials.tryParse(decoded);
    if (credentials == null) {
      throw const PairingException('配对成功的返回里缺少终端凭据');
    }
    return credentials;
  }

  void close() => _client.close();

  Map<String, dynamic>? _decode(http.Response response) {
    try {
      final decoded = jsonDecode(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      return decoded is Map
          ? decoded.map((key, value) => MapEntry('$key', value))
          : null;
    } on FormatException {
      return null;
    }
  }
}
