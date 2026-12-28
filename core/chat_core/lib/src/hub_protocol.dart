/// HubLink 传输层协议（主终端中心化 Primary Hub）：握手、中继、附件分块与备份帧。
///
/// 与 [ChatFrame] 的业务聊天帧不同，这一层由主终端 Hub daemon、HubLink 与
/// 云端中继使用；构建函数纯函数、无状态，只依赖 `dart:convert`。
/// 设计见 `doc/primary-hub-design.md` §4.2、§6.3、§7.5。
library;

import 'dart:convert';

/// HubLink 协议主版本。主版本不一致直接拒绝，不做跨版本兼容。
const int kHubProtocolMajor = 1;

/// 帧格式版本（同主版本内向后兼容地新增字段时递增）。
const int kHubFrameVersion = 1;

/// 服务标识（写入控制端点与健康检查）。
const String kHubServiceName = 'lgroup-hub';

/// 附件分块默认大小与上限（中继单帧 64–256 KiB 分块）。
const int kHubBlobChunkSize = 256 * 1024;
const int kHubBlobMaxChunkBytes = 256 * 1024;

/// 链路心跳周期（秒）。
const int kHubHeartbeatSeconds = 20;

/// HubLink / 中继 / 附件 / 备份帧类型（线上字符串）。
abstract final class HubFrameType {
  // 握手（§4.2）
  static const String hubHello = 'hub_hello';
  static const String hubAuth = 'hub_auth';
  static const String hubReady = 'hub_ready';
  static const String hubError = 'hub_error';

  /// 会话加密信封：握手完成后的业务帧统一用会话密钥 AEAD 密封。
  static const String hubEncrypted = 'hub_encrypted';

  // 中继（§7.5）
  static const String relayAttach = 'relay_attach';
  static const String relayEnvelope = 'relay_envelope';
  static const String relayPeerState = 'relay_peer_state';
  static const String relayPeerJoined = 'relay_peer_joined';
  static const String relayPeerLeft = 'relay_peer_left';
  static const String relayPeerOffline = 'relay_peer_offline';

  // 附件分块（§6.3）
  static const String blobPutBegin = 'blob_put_begin';
  static const String blobPutChunk = 'blob_put_chunk';
  static const String blobPutEnd = 'blob_put_end';
  static const String blobPutAck = 'blob_put_ack';
  static const String blobGetBegin = 'blob_get_begin';
  static const String blobGetChunk = 'blob_get_chunk';
  static const String blobGetAck = 'blob_get_ack';
  static const String blobAbort = 'blob_abort';

  // 备份（§6.3 / §7.6，可选）
  static const String backupPush = 'backup_push';
  static const String backupAck = 'backup_ack';

  static const List<String> all = <String>[
    hubHello,
    hubAuth,
    hubReady,
    hubError,
    hubEncrypted,
    relayAttach,
    relayEnvelope,
    relayPeerState,
    relayPeerJoined,
    relayPeerLeft,
    relayPeerOffline,
    blobPutBegin,
    blobPutChunk,
    blobPutEnd,
    blobPutAck,
    blobGetBegin,
    blobGetChunk,
    blobGetAck,
    blobAbort,
    backupPush,
    backupAck,
  ];
}

/// HubLink 错误码（`hub_error.code` 与 [HubProtocolException.code]）。
abstract final class HubErrorCode {
  static const String protocolVersion = 'protocol_version';
  static const String badFrame = 'bad_frame';
  static const String untrustedPeer = 'untrusted_peer';
  static const String authFailed = 'auth_failed';
  static const String relayNotAttached = 'relay_not_attached';
  static const String peerOffline = 'peer_offline';
  static const String blobTooLarge = 'blob_too_large';
  static const String blobDigestMismatch = 'blob_digest_mismatch';
  static const String backupDisabled = 'backup_disabled';
  static const String rateLimited = 'rate_limited';
}

/// 握手帧里 `hub_auth.role` 的取值。
abstract final class HubAuthRole {
  static const String hub = 'hub';
  static const String peer = 'peer';
}

/// `relay_attach.role` 的取值。
abstract final class HubRelayRole {
  static const String hub = 'hub';
  static const String client = 'client';
}

/// 协议帧校验失败或解码失败。
class HubProtocolException implements Exception {
  const HubProtocolException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'HubProtocolException($code): $message';
}

/// HubLink 帧构造与解码。所有构造器返回可直接 `jsonEncode` 的 Map，并对关键
/// 字段做最小校验；未知字段由解码端忽略，保证同主版本内滚动升级。
abstract final class HubProtocol {
  static Map<String, dynamic> _base(String type, Map<String, dynamic> fields) {
    return <String, dynamic>{'type': type, ...fields};
  }

  // ---- 握手 ----

  static Map<String, dynamic> helloFromHub({
    required String hubId,
    required String hubKey,
    required String nonceH,
    required int ts,
    int protocol = kHubProtocolMajor,
    String purpose = '',
    String ephemeralKey = '',
  }) {
    _requireNonEmpty(hubId, 'hubId');
    _requireNonEmpty(hubKey, 'hubKey');
    _requireNonEmpty(nonceH, 'nonceH');
    _requireNonNegative(ts, 'ts');
    return _base(HubFrameType.hubHello, <String, dynamic>{
      'v': kHubFrameVersion,
      'proto': protocol,
      'hubId': hubId,
      'hubKey': hubKey,
      'nonceH': nonceH,
      'ts': ts,
      if (purpose.isNotEmpty) 'purpose': purpose,
      if (ephemeralKey.isNotEmpty) 'ephKey': ephemeralKey,
    });
  }

  static Map<String, dynamic> helloFromPeer({
    required String deviceId,
    required String keyId,
    required String deviceKey,
    required String nonceD,
    required int ts,
    Map<String, dynamic> profile = const <String, dynamic>{},
    int protocol = kHubProtocolMajor,
    String purpose = '',
    String ephemeralKey = '',
    String hubId = '',
  }) {
    _requireNonEmpty(deviceId, 'deviceId');
    _requireNonEmpty(keyId, 'keyId');
    _requireNonEmpty(deviceKey, 'deviceKey');
    _requireNonEmpty(nonceD, 'nonceD');
    _requireNonNegative(ts, 'ts');
    return _base(HubFrameType.hubHello, <String, dynamic>{
      'v': kHubFrameVersion,
      'proto': protocol,
      'deviceId': deviceId,
      'keyId': keyId,
      'deviceKey': deviceKey,
      'nonceD': nonceD,
      'ts': ts,
      'profile': Map<String, dynamic>.from(profile),
      if (hubId.isNotEmpty) 'hubId': hubId,
      if (purpose.isNotEmpty) 'purpose': purpose,
      if (ephemeralKey.isNotEmpty) 'ephKey': ephemeralKey,
    });
  }

  static Map<String, dynamic> hubAuth({
    required String role,
    required String sig,
    String keyId = '',
  }) {
    if (role != HubAuthRole.hub && role != HubAuthRole.peer) {
      throw HubProtocolException(
        HubErrorCode.badFrame,
        'hub_auth.role 非法：$role',
      );
    }
    _requireNonEmpty(sig, 'sig');
    return _base(HubFrameType.hubAuth, <String, dynamic>{
      'v': kHubFrameVersion,
      'role': role,
      'sig': sig,
      if (keyId.isNotEmpty) 'keyId': keyId,
    });
  }

  static Map<String, dynamic> hubReady({
    required String sessionId,
    required String hubId,
    required bool resume,
    required int seq,
    int heartbeatSec = kHubHeartbeatSeconds,
    Map<String, dynamic> negotiated = const <String, dynamic>{},
  }) {
    _requireNonEmpty(sessionId, 'sessionId');
    _requireNonEmpty(hubId, 'hubId');
    _requireNonNegative(seq, 'seq');
    if (heartbeatSec <= 0) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'heartbeatSec 必须为正数',
      );
    }
    return _base(HubFrameType.hubReady, <String, dynamic>{
      'v': kHubFrameVersion,
      'sessionId': sessionId,
      'hubId': hubId,
      'resume': resume,
      'seq': seq,
      'heartbeatSec': heartbeatSec,
      'negotiated': Map<String, dynamic>.from(negotiated),
    });
  }

  static Map<String, dynamic> hubError({
    required String code,
    String message = '',
    bool fatal = true,
  }) {
    _requireNonEmpty(code, 'code');
    return _base(HubFrameType.hubError, <String, dynamic>{
      'v': kHubFrameVersion,
      'code': code,
      'message': message,
      'fatal': fatal,
    });
  }

  // ---- 中继 ----

  static Map<String, dynamic> relayAttach({
    required String role,
    required String hubId,
    String peerId = '',
    String deviceId = '',
  }) {
    if (role != HubRelayRole.hub && role != HubRelayRole.client) {
      throw HubProtocolException(
        HubErrorCode.badFrame,
        'relay_attach.role 非法：$role',
      );
    }
    _requireNonEmpty(hubId, 'hubId');
    if (role == HubRelayRole.client) {
      _requireNonEmpty(peerId, 'peerId');
    }
    return _base(HubFrameType.relayAttach, <String, dynamic>{
      'v': kHubFrameVersion,
      'role': role,
      'hubId': hubId,
      if (peerId.isNotEmpty) 'peerId': peerId,
      if (deviceId.isNotEmpty) 'deviceId': deviceId,
    });
  }

  static Map<String, dynamic> relayPeerState({
    required String hubId,
    required bool hubAttached,
    List<String> peers = const <String>[],
  }) {
    _requireNonEmpty(hubId, 'hubId');
    return _base(HubFrameType.relayPeerState, <String, dynamic>{
      'v': kHubFrameVersion,
      'hubId': hubId,
      'hubAttached': hubAttached,
      'peers': List<String>.of(peers),
    });
  }

  static Map<String, dynamic> relayPeerJoined(String peerId) =>
      _relayPeerEvent(HubFrameType.relayPeerJoined, peerId);

  static Map<String, dynamic> relayPeerLeft(String peerId) =>
      _relayPeerEvent(HubFrameType.relayPeerLeft, peerId);

  static Map<String, dynamic> relayPeerOffline({
    required String peerId,
    String reqId = '',
  }) {
    _requireNonEmpty(peerId, 'peerId');
    return _base(HubFrameType.relayPeerOffline, <String, dynamic>{
      'v': kHubFrameVersion,
      'peerId': peerId,
      if (reqId.isNotEmpty) 'reqId': reqId,
    });
  }

  static Map<String, dynamic> _relayPeerEvent(String type, String peerId) {
    _requireNonEmpty(peerId, 'peerId');
    return _base(type, <String, dynamic>{
      'v': kHubFrameVersion,
      'peerId': peerId,
    });
  }

  // ---- 附件分块 ----
  // blobId 一律是内容 sha256（小写 hex），消息只引用 blobId，不依赖云端路径。

  static Map<String, dynamic> blobPutBegin({
    required String blobId,
    required int size,
    int chunkSize = kHubBlobChunkSize,
  }) {
    _requireDigest(blobId, 'blobId');
    if (size < 0) {
      throw const HubProtocolException(HubErrorCode.badFrame, 'size 不能为负');
    }
    if (chunkSize <= 0 || chunkSize > kHubBlobMaxChunkBytes) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'chunkSize 超出允许范围',
      );
    }
    return _base(HubFrameType.blobPutBegin, <String, dynamic>{
      'v': kHubFrameVersion,
      'blobId': blobId,
      'size': size,
      'chunkSize': chunkSize,
    });
  }

  static Map<String, dynamic> blobPutChunk({
    required String blobId,
    required int index,
    required List<int> data,
  }) {
    _requireDigest(blobId, 'blobId');
    _requireNonNegative(index, 'index');
    if (data.isEmpty || data.length > kHubBlobMaxChunkBytes) {
      throw const HubProtocolException(HubErrorCode.badFrame, '分块数据为空或超过上限');
    }
    return _base(HubFrameType.blobPutChunk, <String, dynamic>{
      'v': kHubFrameVersion,
      'blobId': blobId,
      'index': index,
      'data': base64Encode(data),
    });
  }

  static Map<String, dynamic> blobPutEnd({required String blobId}) {
    _requireDigest(blobId, 'blobId');
    return _base(HubFrameType.blobPutEnd, <String, dynamic>{
      'v': kHubFrameVersion,
      'blobId': blobId,
    });
  }

  static Map<String, dynamic> blobPutAck({
    required String blobId,
    required bool ok,
    String error = '',
  }) {
    _requireDigest(blobId, 'blobId');
    return _base(HubFrameType.blobPutAck, <String, dynamic>{
      'v': kHubFrameVersion,
      'blobId': blobId,
      'ok': ok,
      if (error.isNotEmpty) 'error': error,
    });
  }

  static Map<String, dynamic> blobGetBegin({required String blobId}) {
    _requireDigest(blobId, 'blobId');
    return _base(HubFrameType.blobGetBegin, <String, dynamic>{
      'v': kHubFrameVersion,
      'blobId': blobId,
    });
  }

  static Map<String, dynamic> blobGetChunk({
    required String blobId,
    required int index,
    required List<int> data,
    bool last = false,
  }) {
    _requireDigest(blobId, 'blobId');
    _requireNonNegative(index, 'index');
    if (data.isEmpty || data.length > kHubBlobMaxChunkBytes) {
      throw const HubProtocolException(HubErrorCode.badFrame, '分块数据为空或超过上限');
    }
    return _base(HubFrameType.blobGetChunk, <String, dynamic>{
      'v': kHubFrameVersion,
      'blobId': blobId,
      'index': index,
      'data': base64Encode(data),
      'last': last,
    });
  }

  static Map<String, dynamic> blobGetAck({
    required String blobId,
    required int receivedBytes,
    required bool ok,
  }) {
    _requireDigest(blobId, 'blobId');
    _requireNonNegative(receivedBytes, 'receivedBytes');
    return _base(HubFrameType.blobGetAck, <String, dynamic>{
      'v': kHubFrameVersion,
      'blobId': blobId,
      'receivedBytes': receivedBytes,
      'ok': ok,
    });
  }

  static Map<String, dynamic> blobAbort({
    required String blobId,
    String reason = '',
  }) {
    _requireDigest(blobId, 'blobId');
    return _base(HubFrameType.blobAbort, <String, dynamic>{
      'v': kHubFrameVersion,
      'blobId': blobId,
      if (reason.isNotEmpty) 'reason': reason,
    });
  }

  // ---- 备份（可选，默认关闭） ----

  static Map<String, dynamic> backupPush({
    required String batchId,
    required String hubId,
    required int prevCursor,
    required List<Map<String, dynamic>> items,
  }) {
    _requireNonEmpty(batchId, 'batchId');
    _requireNonEmpty(hubId, 'hubId');
    _requireNonNegative(prevCursor, 'prevCursor');
    final normalized = <Map<String, dynamic>>[];
    for (final item in items) {
      _requireNonEmpty(item['entity'], 'items[].entity');
      _requireNonEmpty(item['id'], 'items[].id');
      _requireNonEmpty(item['op'], 'items[].op');
      final rev = item['rev'];
      if (rev is! int || rev < 0) {
        throw const HubProtocolException(
          HubErrorCode.badFrame,
          'items[].rev 必须是非负整数',
        );
      }
      _requireNonEmpty(item['ciphertext'], 'items[].ciphertext');
      normalized.add(Map<String, dynamic>.from(item));
    }
    return _base(HubFrameType.backupPush, <String, dynamic>{
      'v': kHubFrameVersion,
      'batchId': batchId,
      'hubId': hubId,
      'prevCursor': prevCursor,
      'items': normalized,
    });
  }

  static Map<String, dynamic> backupAck({
    required String batchId,
    required int accepted,
    required int cursor,
    List<Map<String, dynamic>> rejected = const <Map<String, dynamic>>[],
  }) {
    _requireNonEmpty(batchId, 'batchId');
    _requireNonNegative(accepted, 'accepted');
    _requireNonNegative(cursor, 'cursor');
    return _base(HubFrameType.backupAck, <String, dynamic>{
      'v': kHubFrameVersion,
      'batchId': batchId,
      'accepted': accepted,
      'cursor': cursor,
      'rejected': rejected
          .map((Map<String, dynamic> item) => Map<String, dynamic>.from(item))
          .toList(growable: false),
    });
  }
}

/// 中继外层信封：只暴露路由字段（hubId / peerId / sid / seq），`payload` 是
/// 端到端加密后的不透明字节（JSON 传输用 base64）。
class RelayEnvelope {
  RelayEnvelope({
    required this.hubId,
    required this.peerId,
    required this.sid,
    required this.seq,
    required List<int> payload,
  }) : payload = List<int>.unmodifiable(payload) {
    if (hubId.isEmpty || peerId.isEmpty || sid.isEmpty) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'relay_envelope 路由字段不能为空',
      );
    }
    if (seq < 0) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'relay_envelope.seq 不能为负',
      );
    }
  }

  /// 从帧 Map 解析。`type` 存在时必须是 `relay_envelope`。
  factory RelayEnvelope.parse(Object? raw) {
    if (raw is! Map) {
      throw const HubProtocolException(HubErrorCode.badFrame, '信封不是对象');
    }
    final map = Map<String, dynamic>.from(raw);
    final type = map['type'];
    if (type != null && type != HubFrameType.relayEnvelope) {
      throw HubProtocolException(
        HubErrorCode.badFrame,
        '不是 relay_envelope 帧：$type',
      );
    }
    final hubId = map['hubId'];
    final peerId = map['peerId'];
    final sid = map['sid'];
    final seq = map['seq'];
    final payload = map['payload'];
    if (hubId is! String || peerId is! String || sid is! String) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'relay_envelope 缺少路由字段',
      );
    }
    if (seq is! int) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'relay_envelope.seq 不是整数',
      );
    }
    if (payload is! String) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'relay_envelope.payload 不是 base64 字符串',
      );
    }
    final List<int> bytes;
    try {
      bytes = base64Decode(payload);
    } on FormatException {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'relay_envelope.payload 不是合法 base64',
      );
    }
    return RelayEnvelope(
      hubId: hubId,
      peerId: peerId,
      sid: sid,
      seq: seq,
      payload: bytes,
    );
  }

  final String hubId;
  final String peerId;
  final String sid;
  final int seq;
  final List<int> payload;

  Map<String, dynamic> toFrame() => <String, dynamic>{
    'type': HubFrameType.relayEnvelope,
    'v': kHubFrameVersion,
    'hubId': hubId,
    'peerId': peerId,
    'sid': sid,
    'seq': seq,
    'payload': base64Encode(payload),
  };

  String encode() => jsonEncode(toFrame());
}

/// 把线上 JSON 文本解码成帧 Map；不是合法 JSON 对象或缺 `type` 时抛
/// [HubProtocolException]（`bad_frame`）。
Map<String, dynamic> decodeHubFrame(String raw) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    throw const HubProtocolException(HubErrorCode.badFrame, 'JSON 解析失败');
  }
  if (decoded is! Map) {
    throw const HubProtocolException(HubErrorCode.badFrame, '帧不是 JSON 对象');
  }
  final map = Map<String, dynamic>.from(decoded);
  final type = map['type'];
  if (type is! String || type.isEmpty) {
    throw const HubProtocolException(HubErrorCode.badFrame, '帧缺少 type');
  }
  return map;
}

/// 校验协议主版本；不一致抛 `protocol_version`。
void ensureHubProtocol(int proto) {
  if (proto != kHubProtocolMajor) {
    throw HubProtocolException(
      HubErrorCode.protocolVersion,
      '协议主版本不匹配：期望 $kHubProtocolMajor，收到 $proto',
    );
  }
}

final RegExp _digestPattern = RegExp(r'^[0-9a-f]{64}$');

void _requireNonEmpty(Object? value, String name) {
  if (value is! String || value.isEmpty) {
    throw HubProtocolException(HubErrorCode.badFrame, '字段 $name 必须是非空字符串');
  }
}

void _requireNonNegative(Object? value, String name) {
  if (value is! int || value < 0) {
    throw HubProtocolException(HubErrorCode.badFrame, '字段 $name 必须是非负整数');
  }
}

void _requireDigest(Object? value, String name) {
  if (value is! String || !_digestPattern.hasMatch(value)) {
    throw HubProtocolException(
      HubErrorCode.badFrame,
      '字段 $name 必须是 64 位小写 sha256 hex',
    );
  }
}
