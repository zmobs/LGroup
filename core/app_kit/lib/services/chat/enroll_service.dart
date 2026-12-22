import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';
import '../../models/chat_models.dart';

/// 短链邀请接口失败；[message] 直接面向用户，不含凭据。
class EnrollException implements Exception {
  const EnrollException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 主终端生成的一次性短链邀请。
class EnrollInvite {
  const EnrollInvite({
    required this.code,
    required this.url,
    required this.expiresAt,
    required this.autoApprove,
    required this.sshEnabled,
    this.slotId = '',
  });

  final String code;
  final String url;
  final DateTime expiresAt;
  final bool autoApprove;
  final bool sshEnabled;

  /// 绑定到的未接入席位 id；空串表示目标机上报后按主机名自动新建席位。
  final String slotId;

  Duration get remaining {
    final left = expiresAt.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }
}

/// 待主终端确认的设备（自动通过开启时通常不会出现）。
class PendingEnrollment {
  const PendingEnrollment({
    required this.id,
    required this.hostname,
    required this.platform,
    required this.arch,
    required this.loginUser,
    required this.clientIp,
    required this.sshEnabled,
    required this.createdAt,
    required this.expiresAt,
  });

  final String id;
  final String hostname;
  final String platform;
  final String arch;
  final String loginUser;
  final String clientIp;
  final bool sshEnabled;
  final DateTime createdAt;
  final DateTime expiresAt;

  String get platformLabel => switch (platform) {
    'macos' => 'macOS',
    'linux' => 'Linux',
    'windows' => 'Windows',
    _ => platform,
  };

  static PendingEnrollment? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    return PendingEnrollment(
      id: id,
      hostname: value['hostname'] is String ? value['hostname'] as String : '',
      platform: value['platform'] is String ? value['platform'] as String : '',
      arch: value['arch'] is String ? value['arch'] as String : '',
      loginUser: value['loginUser'] is String
          ? value['loginUser'] as String
          : '',
      clientIp: value['clientIp'] is String ? value['clientIp'] as String : '',
      sshEnabled: value['sshEnabled'] == true,
      createdAt: value['createdAt'] is num
          ? DateTime.fromMillisecondsSinceEpoch(
              (value['createdAt'] as num).toInt(),
            )
          : DateTime.now(),
      expiresAt: value['expiresAt'] is num
          ? DateTime.fromMillisecondsSinceEpoch(
              (value['expiresAt'] as num).toInt(),
            )
          : DateTime.now(),
    );
  }
}

/// 分身短链登记（enroll）的主终端接口客户端。
///
/// 主终端生成一次性短链 -> 目标机执行并上报 -> 服务端自动建席位 / 等主终端确认
/// -> 目标机拿配对码走原有安装链路。这里只负责主终端这一侧的管理接口。
class EnrollService {
  EnrollService({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  static const String _tag = 'Enroll';

  void close() => _client.close();

  /// 生成一次性短链邀请。默认自动通过（目标机上报即建席位并发配对码）。
  ///
  /// 传入 [slotId] 时把短链绑定到该未接入席位（一键安装命令走这条路），
  /// 目标机上报后直接把该席位签给这台设备；不传时按主机名自动新建席位。
  Future<EnrollInvite> createInvite({
    required ChatCredentials credentials,
    bool autoApprove = true,
    bool sshEnabled = true,
    String sshPublicKey = '',
    String slotId = '',
  }) async {
    final base = _baseOf(credentials);
    final decoded = await _request(
      'POST',
      '$base/api/enroll/invites',
      credentials: credentials,
      body: <String, dynamic>{
        'autoApprove': autoApprove,
        'sshEnabled': sshEnabled,
        if (sshPublicKey.trim().isNotEmpty) 'sshPublicKey': sshPublicKey.trim(),
        if (slotId.trim().isNotEmpty) 'slotId': slotId.trim(),
      },
    );
    final code = decoded['code'];
    final url = decoded['url'];
    final expiresAt = decoded['expiresAt'];
    if (code is! String || code.isEmpty || expiresAt is! num) {
      throw const EnrollException('短链邀请返回格式无法识别');
    }
    AppLogger.instance.info(_tag, '已生成短链邀请');
    return EnrollInvite(
      code: code,
      url: url is String && url.isNotEmpty ? url : '$base/j/$code',
      expiresAt: DateTime.fromMillisecondsSinceEpoch(expiresAt.toInt()),
      autoApprove: decoded['autoApprove'] != false,
      sshEnabled: decoded['sshEnabled'] != false,
      slotId: decoded['slotId'] is String
          ? decoded['slotId'] as String
          : slotId.trim(),
    );
  }

  /// 待确认设备列表。
  Future<List<PendingEnrollment>> listPending({
    required ChatCredentials credentials,
  }) async {
    final base = _baseOf(credentials);
    final decoded = await _request(
      'GET',
      '$base/api/enroll/pending',
      credentials: credentials,
    );
    final sessions = decoded['sessions'];
    if (sessions is! List) {
      return const <PendingEnrollment>[];
    }
    return sessions
        .map(PendingEnrollment.tryParse)
        .whereType<PendingEnrollment>()
        .toList();
  }

  /// 确认接入某台待确认设备；[slotId] 为空时按主机名自动新建席位。
  Future<void> approve({
    required ChatCredentials credentials,
    required String sessionId,
    String? slotId,
  }) async {
    final base = _baseOf(credentials);
    await _request(
      'POST',
      '$base/api/enroll/sessions/${Uri.encodeComponent(sessionId)}/approve',
      credentials: credentials,
      body: <String, dynamic>{
        if (slotId != null && slotId.trim().isNotEmpty) 'slotId': slotId.trim(),
      },
    );
  }

  /// 忽略某台待确认设备。
  Future<void> reject({
    required ChatCredentials credentials,
    required String sessionId,
  }) async {
    final base = _baseOf(credentials);
    await _request(
      'POST',
      '$base/api/enroll/sessions/${Uri.encodeComponent(sessionId)}/reject',
      credentials: credentials,
      body: const <String, dynamic>{},
    );
  }

  String _baseOf(ChatCredentials credentials) {
    final base = normalizeChatServerUrl(credentials.serverUrl);
    if (base.isEmpty) {
      throw const EnrollException('服务器地址无效');
    }
    final securityError = insecureChatServerError(base);
    if (securityError != null) {
      throw EnrollException(securityError);
    }
    return base;
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String url, {
    required ChatCredentials credentials,
    Map<String, dynamic>? body,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      throw const EnrollException('服务器地址无效');
    }
    final http.Response response;
    try {
      final request = http.Request(method, uri)
        ..headers.addAll(<String, String>{
          'content-type': 'application/json; charset=utf-8',
          'accept': 'application/json',
          'user-agent': 'LGroup/1.0',
          'x-terminal-id': credentials.terminalId,
          'x-terminal-token': credentials.token,
        });
      if (body != null) {
        request.body = jsonEncode(body);
      }
      response = await http.Response.fromStream(
        await _client.send(request).timeout(timeout),
      );
    } on TimeoutException {
      throw const EnrollException('连接服务器超时，请检查网络');
    } on SocketException catch (error) {
      throw EnrollException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw EnrollException('无法连接服务器：${error.message}');
    }
    Map<String, dynamic>? decoded;
    try {
      final value = jsonDecode(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      if (value is Map) {
        decoded = value.map((key, value) => MapEntry('$key', value));
      }
    } catch (_) {
      decoded = null;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message = decoded?['error'];
      throw EnrollException(
        message is String && message.trim().isNotEmpty
            ? '${message.trim()}（HTTP ${response.statusCode}）'
            : '请求失败（HTTP ${response.statusCode}）',
      );
    }
    if (decoded == null) {
      throw const EnrollException('服务器返回的格式无法识别');
    }
    return decoded;
  }
}
