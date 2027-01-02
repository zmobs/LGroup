import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';
import '../../models/chat_models.dart';
import 'chat_credentials_store.dart';

/// 配对流程失败。[message] 直接面向用户，不含任何凭据值。
class PairingException implements Exception {
  const PairingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 服务器主终端查询结果。
///
/// 保留「确实未认领」和「读不到」的区别：自动认领只能在确认未认领时发生，
/// 网络错误或旧部署不能当成空 owner。
class OwnerLookup {
  const OwnerLookup({
    required this.reachable,
    required this.supported,
    this.ownerTerminalId,
    this.error = '',
  });

  /// 服务器是否返回了 HTTP 响应。
  final bool reachable;

  /// 服务器是否提供 `/api/owner` 接口。
  final bool supported;

  /// 已认领的主终端 id；为空表示服务器可达且尚未认领。
  final String? ownerTerminalId;

  /// 读取失败原因；成功时为空串。
  final String error;

  bool get claimed =>
      ownerTerminalId != null && ownerTerminalId!.trim().isNotEmpty;
}

/// 配对串解析结果：把「Worker 地址」和「一次性码」合成一条可复制的字符串。
class PairingLink {
  const PairingLink({required this.serverUrl, required this.code});

  final String serverUrl;
  final String code;

  /// `dobuilder://pair?u=https%3A%2F%2F...&c=123456`
  ///
  /// 分身不需要知道 Worker 地址，地址随串一起带过去——否则「分身不配 Worker」
  /// 就无从落实：它连提交配对码的入口都找不到。
  String encode() => Uri(
    scheme: 'dobuilder',
    host: 'pair',
    queryParameters: <String, String>{'u': serverUrl, 'c': code},
  ).toString();

  /// 解析用户粘贴的配对串。
  ///
  /// 容错处理聊天工具带来的首尾引号、尖括号与空白；只认 `dobuilder://pair`。
  /// 返回 null 表示这串不是配对串（例如用户只贴了 6 位码，没有地址）。
  static PairingLink? tryParse(String raw) {
    var value = raw.trim();
    while (value.isNotEmpty) {
      final first = value[0];
      final last = value[value.length - 1];
      const wrappers = <String, String>{
        '"': '"',
        "'": "'",
        '<': '>',
        '“': '”',
        '‘': '’',
        '「': '」',
      };
      if (wrappers.containsKey(first) && last == wrappers[first]) {
        value = value.substring(1, value.length - 1).trim();
        continue;
      }
      break;
    }
    if (value.isEmpty) {
      return null;
    }
    final uri = Uri.tryParse(value);
    if (uri == null || uri.scheme.toLowerCase() != 'dobuilder') {
      return null;
    }
    // 允许 dobuilder://pair 与 dobuilder:pair?u=… 两种写法。
    final host = uri.host.isEmpty ? uri.path : uri.host;
    if (host.toLowerCase() != 'pair') {
      return null;
    }
    final serverUrl = normalizeChatServerUrl(uri.queryParameters['u'] ?? '');
    final code = normalizePairingCode(uri.queryParameters['c'] ?? '');
    if (serverUrl.isEmpty || code.isEmpty) {
      return null;
    }
    return PairingLink(serverUrl: serverUrl, code: code);
  }
}

/// 把用户输入的码归一成 6 位纯数字；不合法返回空串。
///
/// 允许全角数字、空格与连字符：配对码是要手抄/口述的，输入容忍度要比格式更宽。
String normalizePairingCode(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    if (rune >= 0xFF10 && rune <= 0xFF19) {
      buffer.writeCharCode(rune - 0xFF10 + 0x30);
    } else if (rune >= 0x30 && rune <= 0x39) {
      buffer.writeCharCode(rune);
    }
  }
  final digits = buffer.toString();
  return digits.length == 6 ? digits : '';
}

/// 配对 / 终端名额接口客户端。
///
/// 分身用 [claim] 拿码换终端凭据；主终端用名额接口维护云端终端实例，
/// 并用主终端归属接口核对 / 认领服务器 owner。
class PairingService {
  PairingService({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  static const String _tag = 'Pairing';

  /// 分身用配对码换取终端凭据，并直接落盘到分身目录。
  ///
  /// 服务端在配对成功时就创建了这个终端；本地写入失败会抛错，需要重新配对。
  Future<ChatCredentials> claim({
    required PairingLink link,
    required String displayName,
    ChatCredentialsStore? store,
  }) async {
    final decoded = await _post(
      '${link.serverUrl}/api/pair/claim',
      <String, dynamic>{
        'code': link.code,
        'displayName': displayName,
        'deviceLabel': displayName,
      },
    );
    final id = decoded['id'];
    final token = decoded['token'];
    if (id is! String || id.isEmpty || token is! String || token.isEmpty) {
      throw const PairingException('配对成功的返回里缺少终端凭据');
    }
    final credentials = ChatCredentials(
      serverUrl: link.serverUrl,
      terminalId: id,
      token: token,
      room: decoded['room'] is String && (decoded['room'] as String).isNotEmpty
          ? decoded['room'] as String
          : kChatDefaultRoom,
      // 配对出的终端也归属主账号：写入 userId，换账号时客户端才能判断
      // 「这条凭据是不是当前账号的」。
      userId: decoded['userId'] is String ? decoded['userId'] as String : '',
      displayName: displayName,
      // 用户把分身接进自己的房间，就是「允许消息与上下文进这台机器」的授权。
      botConsentAccepted: true,
    );
    if (store != null) {
      await store.write(credentials);
    }
    AppLogger.instance.info(
      _tag,
      '分身配对成功 terminal=$id room=${credentials.room}',
    );
    return credentials;
  }

  /// 读取服务器唯一主终端。失败返回 null，界面按「未认领/读不到」处理。
  Future<String?> readOwner({required String serverUrl}) async {
    final lookup = await lookupOwner(serverUrl: serverUrl);
    return lookup.ownerTerminalId;
  }

  /// 读取主终端，同时区分「未认领」「读不到」与「旧部署没有接口」。
  ///
  /// 自动认领必须依赖这个结果：只有服务器明确返回空 owner 才能 claim，
  /// 超时、断网或旧部署都应当保持原状，等下次启动再试。
  Future<OwnerLookup> lookupOwner({required String serverUrl}) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      return const OwnerLookup(
        reachable: false,
        supported: false,
        error: '服务器地址无效',
      );
    }
    final http.Response response;
    try {
      response = await _client
          .get(Uri.parse('$base/api/owner'), headers: _headers())
          .timeout(timeout);
    } on TimeoutException {
      return const OwnerLookup(
        reachable: false,
        supported: false,
        error: '连接服务器超时',
      );
    } on SocketException catch (error) {
      return OwnerLookup(
        reachable: false,
        supported: false,
        error: '无法连接服务器：${error.message}',
      );
    } on http.ClientException catch (error) {
      return OwnerLookup(
        reachable: false,
        supported: false,
        error: '无法连接服务器：${error.message}',
      );
    }
    if (response.statusCode == 404 || response.statusCode == 405) {
      return const OwnerLookup(
        reachable: true,
        supported: false,
        error: '服务器版本不支持主终端信息接口',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return OwnerLookup(
        reachable: true,
        supported: true,
        error:
            '${_errorOf(response) ?? '读取主终端失败'}（HTTP ${response.statusCode}）',
      );
    }
    final decoded = _decode(response);
    if (decoded == null) {
      return const OwnerLookup(
        reachable: true,
        supported: true,
        error: '服务器返回的格式无法识别',
      );
    }
    final owner = decoded['ownerTerminalId'];
    return OwnerLookup(
      reachable: true,
      supported: true,
      ownerTerminalId: owner is String && owner.trim().isNotEmpty
          ? owner.trim()
          : null,
    );
  }

  /// 把当前终端认领为服务器主终端（需要 `ADMIN_TOKEN`）。
  ///
  /// 部署者持有管理员口令，因此这个接口等于「谁部署谁当主终端」。已认领给
  /// 别的终端时服务端返回 409，需要改用 [transferOwner]。
  Future<void> claimOwner({
    required String serverUrl,
    required ChatCredentials credentials,
    required String adminToken,
  }) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      throw const PairingException('服务器地址无效');
    }
    await _post(
      '$base/api/owner/claim',
      const <String, dynamic>{},
      credentials: credentials,
      adminToken: adminToken,
    );
    AppLogger.instance.info(_tag, '已认领服务器主终端：${credentials.terminalId}');
  }

  /// 把主终端转移给另一台终端（需要 `ADMIN_TOKEN`）。
  Future<void> transferOwner({
    required String serverUrl,
    required String terminalId,
    required String adminToken,
  }) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      throw const PairingException('服务器地址无效');
    }
    final target = terminalId.trim();
    if (target.isEmpty) {
      throw const PairingException('请填写目标终端 ID');
    }
    await _post('$base/api/owner/transfer', <String, dynamic>{
      'terminalId': target,
    }, adminToken: adminToken);
    AppLogger.instance.info(_tag, '已转移服务器主终端：$target');
  }

  Future<Map<String, dynamic>> _post(
    String url,
    Map<String, dynamic> body, {
    ChatCredentials? credentials,
    String? adminToken,
    String method = 'POST',
  }) async {
    // 所有配对/管理请求都携带终端或管理员凭据：统一在这里拒绝非回环明文 http，
    // 不要只在 claim 一处校验（createCode / readSlotsPage 等同样敏感）。
    final securityError = insecureChatServerError(url);
    if (securityError != null) {
      throw PairingException(securityError);
    }
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      throw const PairingException('服务器地址无效');
    }
    final token = adminToken?.trim() ?? '';
    final http.Response response;
    try {
      final request = http.Request(method, uri)
        ..headers.addAll(<String, String>{
          ..._headers(),
          if (credentials != null) ...<String, String>{
            'x-terminal-id': credentials.terminalId,
            'x-terminal-token': credentials.token,
          },
          if (token.isNotEmpty) 'authorization': 'Bearer $token',
        })
        ..body = jsonEncode(body);
      response = await http.Response.fromStream(
        await _client.send(request).timeout(timeout),
      );
    } on TimeoutException {
      throw const PairingException('连接服务器超时，请检查网络');
    } on SocketException catch (error) {
      throw PairingException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw PairingException('无法连接服务器：${error.message}');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw PairingException(
        '${_errorOf(response) ?? '请求失败'}（HTTP ${response.statusCode}）',
      );
    }
    final decoded = _decode(response);
    if (decoded == null) {
      throw const PairingException('服务器返回的格式无法识别');
    }
    return decoded;
  }

  Map<String, String> _headers() => <String, String>{
    'content-type': 'application/json; charset=utf-8',
    'accept': 'application/json',
    'user-agent': 'LGroup/1.0',
  };

  Map<String, dynamic>? _decode(http.Response response) {
    try {
      final decoded = jsonDecode(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      return decoded is Map
          ? decoded.map((key, value) => MapEntry('$key', value))
          : null;
    } catch (_) {
      return null;
    }
  }

  /// 服务端返回的 `error` 字段是给人看的中文说明，直接透出即可。
  String? _errorOf(http.Response response) {
    final decoded = _decode(response);
    final error = decoded?['error'];
    return error is String && error.trim().isNotEmpty ? error.trim() : null;
  }

  void close() => _client.close();
}
