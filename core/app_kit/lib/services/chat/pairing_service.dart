import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';
import '../../models/chat_models.dart';
import '../../models/terminal_slot.dart';
import 'chat_credentials_store.dart';

/// 配对流程失败。[message] 直接面向用户，不含任何凭据值。
class PairingException implements Exception {
  const PairingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 主终端生成的一次性配对码。
class PairingCode {
  const PairingCode({
    required this.code,
    required this.room,
    required this.slotId,
    required this.expiresAt,
  });

  final String code;
  final String room;

  /// 这条码签给哪个名额；分身拿到凭据后服务端自动绑定，用户无需输入。
  final String slotId;
  final DateTime expiresAt;

  /// 剩余有效时长；已过期返回 [Duration.zero]。
  Duration get remaining {
    final left = expiresAt.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }
}

/// 房间里的设备条目：主终端或已绑定的分身。
class PairingDevice {
  const PairingDevice({
    required this.terminalId,
    required this.name,
    required this.platform,
    required this.artifact,
    required this.online,
    required this.lastSeenAt,
  });

  final String terminalId;
  final String name;
  final String platform;
  final String artifact;
  final bool online;
  final DateTime? lastSeenAt;

  static PairingDevice? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['terminalId'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    final seen = value['lastSeenAt'];
    return PairingDevice(
      terminalId: id,
      name: value['name'] is String ? value['name'] as String : '',
      platform: value['platform'] is String ? value['platform'] as String : '',
      artifact: value['artifact'] is String ? value['artifact'] as String : '',
      online: value['online'] == true,
      lastSeenAt: seen is num
          ? DateTime.fromMillisecondsSinceEpoch(seen.toInt())
          : null,
    );
  }
}

/// 房间配对状态：主终端是否存在 / 是否在线 / 已经绑了几台分身。
///
/// [primaryExists] 以服务端已认领的 owner 为准（与派发校验同一个真源），
/// 认领后即使主终端离线也允许配对；只有旧部署没有 owner 表时才回退产物判定。
/// [primaryOnline] 只影响界面文案，主终端关机不该把已配对的分身锁死。
class PairingState {
  const PairingState({
    required this.primaryExists,
    required this.primaryOnline,
    required this.primary,
    required this.satellites,
    this.ownerTerminalId,
  });

  final bool primaryExists;
  final bool primaryOnline;
  final PairingDevice? primary;
  final List<PairingDevice> satellites;

  /// 服务器唯一主终端。为空表示旧部署尚未认领，界面按兼容逻辑处理。
  final String? ownerTerminalId;

  /// 是否已经认领 owner。未认领时旧部署仍可按产物配对，新部署会拒绝配对。
  bool get hasOwner => ownerTerminalId != null && ownerTerminalId!.isNotEmpty;

  static const PairingState empty = PairingState(
    primaryExists: false,
    primaryOnline: false,
    primary: null,
    satellites: <PairingDevice>[],
  );
}

/// 服务器主终端查询结果。
///
/// 与 [PairingState] 不同，这里保留「确实未认领」和「读不到」的区别：
/// 自动认领只能在确认未认领时发生，网络错误或旧部署不能当成空 owner。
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

/// 主终端 / 分身两端的配对接口客户端。
///
/// 主终端用 [createCode] 生成一次性码；分身用 [claim] 拿码换终端凭据；
/// 两边都可以用 [readState] 查房间里有没有主终端、已经绑了几台分身。
class PairingService {
  PairingService({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  static const String _tag = 'Pairing';

  /// 主终端为某个名额生成一次性码（需要主终端自己的终端凭据）。
  Future<PairingCode> createCode({
    required ChatCredentials credentials,
    required String slotId,
    String? room,
  }) async {
    final targetSlot = slotId.trim();
    if (targetSlot.isEmpty) {
      throw const PairingException('请先选择一个终端实例');
    }
    final base = normalizeChatServerUrl(credentials.serverUrl);
    final targetRoom = (room ?? credentials.room).trim().isEmpty
        ? kChatDefaultRoom
        : (room ?? credentials.room).trim();
    final decoded = await _post('$base/api/pair/offer', <String, dynamic>{
      'room': targetRoom,
      'slotId': targetSlot,
    }, credentials: credentials);
    final code = decoded['code'];
    final expiresAt = decoded['expiresAt'];
    if (code is! String || code.isEmpty || expiresAt is! num) {
      throw const PairingException('配对码返回格式无法识别');
    }
    AppLogger.instance.info(_tag, '已生成配对码 room=$targetRoom slot=$targetSlot');
    return PairingCode(
      code: code,
      room: decoded['room'] is String ? decoded['room'] as String : targetRoom,
      slotId: decoded['slotId'] is String
          ? decoded['slotId'] as String
          : targetSlot,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(expiresAt.toInt()),
    );
  }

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

  /// 读房间配对状态。失败返回 [PairingState.empty]，界面按「读不到」处理。
  Future<PairingState> readState({
    required String serverUrl,
    String room = kChatDefaultRoom,
  }) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      return PairingState.empty;
    }
    final uri = Uri.parse('$base/api/pair/state')
        .replace(queryParameters: <String, String>{'room': room});
    final http.Response response;
    try {
      response = await _client.get(uri, headers: _headers()).timeout(timeout);
    } on TimeoutException {
      return PairingState.empty;
    } on SocketException {
      return PairingState.empty;
    } on http.ClientException {
      return PairingState.empty;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return PairingState.empty;
    }
    final decoded = _decode(response);
    if (decoded == null) {
      return PairingState.empty;
    }
    final satellites = decoded['satellites'];
    final owner = decoded['ownerTerminalId'];
    return PairingState(
      primaryExists: decoded['primaryExists'] == true,
      primaryOnline: decoded['primaryOnline'] == true,
      primary: PairingDevice.tryParse(decoded['primary']),
      ownerTerminalId: owner is String && owner.trim().isNotEmpty
          ? owner.trim()
          : null,
      satellites: satellites is List
          ? satellites
                .map(PairingDevice.tryParse)
                .whereType<PairingDevice>()
                .toList()
          : const <PairingDevice>[],
    );
  }

  /// 读取主终端预置的终端名额。失败抛 [PairingException]，界面显示错误与重试。
  ///
  /// 服务端要求主终端凭据（名额接口只对 owner 开放），所以这里必须带上
  /// [credentials]，否则会拿到 401/409 而不是名额列表。
  Future<List<TerminalSlot>> readSlots({
    required ChatCredentials credentials,
    String? room,
  }) async {
    final page = await readSlotsPage(credentials: credentials, room: room);
    return page.slots;
  }

  /// 读取席位列表 + 服务端配额。终端页用这个版本显示 `2/3` 并做前置拦截。
  Future<TerminalSlotPage> readSlotsPage({
    required ChatCredentials credentials,
    String? room,
  }) async {
    final base = normalizeChatServerUrl(credentials.serverUrl);
    if (base.isEmpty) {
      throw const PairingException('服务器地址无效');
    }
    final targetRoom = (room ?? credentials.room).trim();
    final uri = Uri.parse('$base/api/terminals/slots').replace(
      queryParameters: <String, String>{
        'room': targetRoom.isEmpty ? kChatDefaultRoom : targetRoom,
      },
    );
    final http.Response response;
    try {
      response = await _client
          .get(
            uri,
            headers: <String, String>{
              ..._headers(),
              'x-terminal-id': credentials.terminalId,
              'x-terminal-token': credentials.token,
            },
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const PairingException('连接服务器超时，请检查网络');
    } on SocketException catch (error) {
      throw PairingException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw PairingException('无法连接服务器：${error.message}');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw PairingException(
        '${_errorOf(response) ?? '读取终端实例失败'}（HTTP ${response.statusCode}）',
      );
    }
    final decoded = _decode(response);
    final slots = decoded?['slots'];
    if (slots is! List) {
      throw const PairingException('终端实例返回格式无法识别');
    }
    return TerminalSlotPage(
      slots: slots
          .map(TerminalSlot.tryParse)
          .whereType<TerminalSlot>()
          .toList(),
      limits: TerminalSlotLimits.tryParse(decoded?['limits']),
    );
  }

  /// 新增一个终端名额。
  Future<TerminalSlot?> createSlot({
    required ChatCredentials credentials,
    required String label,
    required String platform,
    bool chatEnabled = true,
    String approvalMode = 'confirm',
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
    Map<String, String>? extra,
    String? room,
  }) async {
    final decoded = await _post(
      '${normalizeChatServerUrl(credentials.serverUrl)}/api/terminals/slots',
      <String, dynamic>{
        'room': (room ?? credentials.room).trim().isEmpty
            ? kChatDefaultRoom
            : (room ?? credentials.room).trim(),
        'label': label.trim(),
        'platform': platform,
        'chatEnabled': chatEnabled,
        'approvalMode': approvalMode,
        'allowWriteAuto': allowWriteAuto,
        'allowMediumAuto': allowMediumAuto,
        'extra': ?extra,
      },
      credentials: credentials,
    );
    final id = decoded['id'];
    return id is String && id.isNotEmpty
        ? TerminalSlot(
            id: id,
            label: label.trim(),
            platform: platform,
            isPrimary: false,
            terminalId: null,
            online: false,
            status: TerminalSlotStatus.unclaimed,
            chatEnabled: chatEnabled,
            approvalMode: approvalMode,
            allowWriteAuto: allowWriteAuto,
            allowMediumAuto: allowMediumAuto,
            botId: decoded['botId'] is String ? decoded['botId'] as String : '',
            platformSupport: 'ready',
            extra: Map<String, String>.unmodifiable(
              extra ?? const <String, String>{},
            ),
          )
        : null;
  }

  /// 修改名额的名称、平台或自定义注册信息。
  ///
  /// [extra] 省略时服务端保留原值；传入时整体替换（只收 string→string）。
  Future<void> updateSlot({
    required ChatCredentials credentials,
    required String slotId,
    required String label,
    required String platform,
    bool? chatEnabled,
    String? approvalMode,
    bool? allowWriteAuto,
    bool? allowMediumAuto,
    Map<String, String>? extra,
    String? room,
  }) async {
    await _post(
      '${normalizeChatServerUrl(credentials.serverUrl)}/api/terminals/slots/${Uri.encodeComponent(slotId)}/update',
      <String, dynamic>{
        'room': room ?? credentials.room,
        'label': label.trim(),
        'platform': platform,
        'chatEnabled': ?chatEnabled,
        'approvalMode': ?approvalMode,
        'allowWriteAuto': ?allowWriteAuto,
        'allowMediumAuto': ?allowMediumAuto,
        // 不传时省略字段：服务端保持原值，兼容旧服务端。
        'extra': ?extra,
      },
      credentials: credentials,
    );
  }

  /// 解绑名额：设备立刻失去接入资格，名额保留，可重新配对。
  Future<void> unbindSlot({
    required ChatCredentials credentials,
    required String slotId,
    String? room,
  }) async {
    await _post(
      '${normalizeChatServerUrl(credentials.serverUrl)}/api/terminals/slots/${Uri.encodeComponent(slotId)}/unbind',
      <String, dynamic>{'room': room ?? credentials.room},
      credentials: credentials,
    );
  }

  /// 恢复已停用的名额。服务端会重新占用一个分身配额；满额返回 409。
  Future<void> restoreSlot({
    required ChatCredentials credentials,
    required String slotId,
    String? room,
  }) async {
    await _post(
      '${normalizeChatServerUrl(credentials.serverUrl)}/api/terminals/slots/${Uri.encodeComponent(slotId)}/restore',
      <String, dynamic>{'room': room ?? credentials.room},
      credentials: credentials,
    );
  }

  /// 删除名额；同时作废尚未使用的配对码，并吊销绑定的终端。
  Future<void> deleteSlot({
    required ChatCredentials credentials,
    required String slotId,
    String? room,
  }) async {
    await _post(
      '${normalizeChatServerUrl(credentials.serverUrl)}/api/terminals/slots/${Uri.encodeComponent(slotId)}',
      <String, dynamic>{'room': room ?? credentials.room},
      credentials: credentials,
      method: 'DELETE',
    );
  }

  /// 重新签发名额凭据，返回新 Token（只显示一次）。
  ///
  /// 旧 Token 立即失效；服务端不再推送，分身需要重新配对或手工写入新 Token。
  Future<String> rotateSlot({
    required ChatCredentials credentials,
    required String slotId,
    String? room,
  }) async {
    final decoded = await _post(
      '${normalizeChatServerUrl(credentials.serverUrl)}/api/terminals/slots/${Uri.encodeComponent(slotId)}/rotate',
      <String, dynamic>{'room': room ?? credentials.room},
      credentials: credentials,
    );
    final token = decoded['token'];
    if (token is! String || token.isEmpty) {
      throw const PairingException('重新签发成功但服务端没有返回新凭据');
    }
    return token;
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
    'user-agent': 'DoBuilder/1.0',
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
