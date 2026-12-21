import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';
import '../../models/chat_models.dart';

/// 本地生成终端凭据失败。
class TerminalProvisionException implements Exception {
  const TerminalProvisionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一次生成的终端凭据。
///
/// [token] 是服务端返回的明文，只在内存里存在到写入 DPAPI 凭据文件为止；
/// [toString] 不输出它，避免被日志或异常信息带走。
class ProvisionedTerminal {
  const ProvisionedTerminal({
    required this.id,
    required this.token,
    required this.label,
    required this.displayName,
    this.avatar = '',
  });

  final String id;
  final String token;
  final String label;
  final String displayName;
  final String avatar;

  static ProvisionedTerminal? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    final token = value['token'];
    if (id is! String || id.isEmpty || token is! String || token.isEmpty) {
      return null;
    }
    return ProvisionedTerminal(
      id: id,
      token: token,
      label: value['label'] is String ? value['label'] as String : '',
      displayName: value['displayName'] is String
          ? value['displayName'] as String
          : '',
      avatar: value['avatar'] is String ? value['avatar'] as String : '',
    );
  }

  @override
  String toString() => 'ProvisionedTerminal(id: $id, token: ***)';
}

/// 登录即终端：用账号会话换本机终端。
///
/// 与旧的 [ProvisionedTerminal] 分开：这个接口要求会话 Bearer，服务端会把终端
/// 绑定到账号（`user_id` / `device_id`），并按账号派生房间（owner 是 `lobby`，
/// member 是 `u_<uid>/lobby`）。[token] 只返回一次，由调用方立刻写进
/// `ChatCredentialsStore`。
class ProvisionedAccountTerminal {
  const ProvisionedAccountTerminal({
    required this.terminalId,
    required this.token,
    required this.room,
    required this.slotId,
    required this.isOwner,
    required this.rotated,
    this.artifact = 'primary',
    this.revokedPrimaryId = '',
  });

  final String terminalId;
  final String token;
  final String room;
  final String slotId;
  final bool isOwner;

  /// true = 同一设备重复登录，只轮换了 token；false = 新设备第一次领取。
  final bool rotated;

  /// primary / satellite，仅用于展示与能力裁剪参考。
  final String artifact;

  /// 历史字段（单主终端时期的「被顶掉」提示）；多主终端后服务端恒不返回。
  final String revokedPrimaryId;

  static ProvisionedAccountTerminal? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final terminalId = value['terminalId'];
    final token = value['token'];
    if (terminalId is! String ||
        terminalId.isEmpty ||
        token is! String ||
        token.isEmpty) {
      return null;
    }
    final room = value['room'];
    return ProvisionedAccountTerminal(
      terminalId: terminalId,
      token: token,
      room: room is String && room.trim().isNotEmpty
          ? room.trim()
          : kChatDefaultRoom,
      slotId: value['slotId'] is String ? value['slotId'] as String : '',
      isOwner: value['isOwner'] == true,
      rotated: value['rotated'] == true,
      artifact: value['artifact'] is String
          ? value['artifact'] as String
          : 'primary',
      revokedPrimaryId: value['revokedPrimaryId'] is String
          ? value['revokedPrimaryId'] as String
          : '',
    );
  }

  @override
  String toString() =>
      'ProvisionedAccountTerminal(id: $terminalId, room: $room, token: ***)';
}

/// 从自有 Worker 申领一组聊天终端凭据。
///
/// 默认的终端聊天室是开放的：调用 Worker 的 `POST /api/terminals` 即可领取，
/// 不需要管理员口令，也不碰保险箱。Token 由服务端随机生成、只返回这一次，
/// 客户端拿到后应立刻交给 [ChatCredentialsStore] 加密落盘，不写日志、
/// 不进剪贴板。
class TerminalProvisionService {
  TerminalProvisionService({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  static const String _tag = 'ChatProvision';

  /// 申领新终端。
  ///
  /// [serverUrl] 是自有 Worker 地址；[label]/[displayName] 会作为终端备注与
  /// 聊天显示名。网络失败、服务端拒绝都以 [TerminalProvisionException] 抛出，
  /// 消息里不含任何凭据值。
  Future<ProvisionedTerminal> create({
    required String serverUrl,
    String label = '',
    String displayName = '',
    String avatar = '',
  }) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      throw const TerminalProvisionException('服务器地址无效');
    }

    final uri = Uri.parse('$base/api/terminals');
    final http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: <String, String>{
              'content-type': 'application/json; charset=utf-8',
              'accept': 'application/json',
              'user-agent': 'DoBuilder/1.0',
            },
            body: jsonEncode(<String, String>{
              'label': _clip(label, 64),
              'displayName': _clip(displayName, 32),
              'avatar': _clip(avatar, 32),
            }),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const TerminalProvisionException('申领终端超时，请检查网络与服务器地址');
    } on SocketException catch (error) {
      throw TerminalProvisionException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw TerminalProvisionException('无法连接服务器：${error.message}');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw TerminalProvisionException(
        '申领终端失败：HTTP ${response.statusCode}${_detail(response)}',
      );
    }

    final decoded = jsonDecode(
      utf8.decode(response.bodyBytes, allowMalformed: true),
    );
    final terminal = ProvisionedTerminal.tryParse(decoded);
    if (terminal == null) {
      throw const TerminalProvisionException('申领终端返回的格式无法识别');
    }
    AppLogger.instance.info(
      _tag,
      '申领终端成功 id=${terminal.id} label=${terminal.label}',
    );
    return terminal;
  }

  /// 登录即终端：拿账号会话换本机终端（`POST /api/me/terminals`）。
  ///
  /// 服务端按 `deviceId` 复用终端：同一设备重复登录只轮换 token（`rotated`），
  /// 新设备会建一条绑定账号的新终端；主终端唯一，新登录会顶掉该账号的旧主终端。
  Future<ProvisionedAccountTerminal> createWithSession({
    required String serverUrl,
    required String accessToken,
    required String deviceId,
    String name = '',
    String platform = '',
    String label = '',
    String displayName = '',
    String avatar = '',
    String artifact = 'primary',
  }) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      throw const TerminalProvisionException('服务器地址无效');
    }
    if (accessToken.trim().isEmpty) {
      throw const TerminalProvisionException('请先登录账号');
    }
    final http.Response response;
    try {
      response = await _client
          .post(
            Uri.parse('$base/api/me/terminals'),
            headers: <String, String>{
              'content-type': 'application/json; charset=utf-8',
              'accept': 'application/json',
              'authorization': 'Bearer ${accessToken.trim()}',
              'user-agent': 'DoBuilder/1.0',
            },
            body: jsonEncode(<String, String>{
              'deviceId': _clip(deviceId, 80),
              'name': _clip(name, 64),
              'platform': _clip(platform, 20),
              'artifact': artifact == 'satellite' ? 'satellite' : 'primary',
              'label': _clip(label, 32),
              'displayName': _clip(displayName, 32),
              'avatar': _clip(avatar, 32),
            }),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const TerminalProvisionException('领取终端超时，请检查网络与服务器地址');
    } on SocketException catch (error) {
      throw TerminalProvisionException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw TerminalProvisionException('无法连接服务器：${error.message}');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final reason = _detail(response);
      switch (response.statusCode) {
        case 401:
          throw const TerminalProvisionException('登录已失效，请重新登录');
        case 409:
          throw TerminalProvisionException(
            reason.isEmpty ? '领取终端被拒绝：设备数已到上限' : '领取终端被拒绝$reason',
          );
        case 429:
          throw TerminalProvisionException('领取终端过于频繁，请稍后再试$reason');
        case 503:
          throw TerminalProvisionException('服务器未启用登录即终端$reason');
        default:
          throw TerminalProvisionException(
            '领取终端失败：HTTP ${response.statusCode}$reason',
          );
      }
    }

    final decoded = jsonDecode(
      utf8.decode(response.bodyBytes, allowMalformed: true),
    );
    final terminal = ProvisionedAccountTerminal.tryParse(decoded);
    if (terminal == null) {
      throw const TerminalProvisionException('领取终端返回的格式无法识别');
    }
    AppLogger.instance.info(
      _tag,
      '登录即终端成功 id=${terminal.terminalId} room=${terminal.room} '
      'rotated=${terminal.rotated}',
    );
    return terminal;
  }

  static String _clip(String value, int max) {
    final text = value.trim();
    return text.length <= max ? text : text.substring(0, max);
  }

  /// 错误信息里带一句服务端原因，但不回显请求体或 Token。
  static String _detail(http.Response response) {
    try {
      final decoded = jsonDecode(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      if (decoded is Map && decoded['error'] is String) {
        return '：${decoded['error']}';
      }
    } catch (_) {
      // 响应不是 JSON 时忽略，保留状态码即可。
    }
    return '';
  }

  void close() => _client.close();
}
