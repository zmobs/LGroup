import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import 'hub_keys.dart';
import 'hub_peer_store.dart';

/// 握手角色：Hub 主动发送 hello，Peer 应答。
enum HubHandshakeRole { hub, peer }

/// Hub 侧收到的本地一次性 join 请求（peer hello 的 `join` 字段 + 帧内设备身份）。
class HubJoinRequest {
  const HubJoinRequest({
    required this.code,
    required this.deviceId,
    required this.publicKey,
    required this.keyId,
    required this.kind,
    required this.name,
    required this.platform,
    required this.profile,
  });

  final String code;
  final String deviceId;
  final String publicKey;
  final String keyId;
  final String kind;
  final String name;
  final String platform;
  final Map<String, dynamic> profile;
}

/// Hub 侧校验 join code 并写 pin / 绑定分身记录；拒绝时返回 null。
typedef HubJoinAcceptor = Future<HubTrustedPeer?> Function(
  HubJoinRequest request,
);

/// HubLink 端到端握手（§4.2）：双向 pin 校验 + nonce/时间戳 transcript 签名 +
/// 临时 X25519 ECDH 派生会话密钥。LAN 与 relay 共用同一套状态机。
///
/// 状态顺序：
/// 1. Hub → Peer: `hub_hello`
/// 2. Peer → Hub: `hub_hello`（携带 `ephKey`）
/// 3. Hub → Peer: `hub_auth`
/// 4. Peer → Hub: `hub_auth`
/// 5. Hub → Peer: `hub_ready`（握手完成，双方得到 [sessionCipher]）
///
/// 任何 pin 不匹配、签名失败、协议主版本不一致、时间戳超窗直接抛
/// [HubProtocolException]（`protocol_version` / `untrusted_peer` / `auth_failed` / `bad_frame`）。
class HubHandshake {
  HubHandshake({
    required this.role,
    required this.identity,
    required this.hubId,
    String deviceId = '',
    String hubPublicKey = '',
    String peerPublicKey = '',
    this.peerLookup,
    this.joinAcceptor,
    this.joinPayload,
    this.purpose = 'lan',
    this.peerKeyId = '',
    this.profile = const <String, dynamic>{},
    this.epoch = 1,
    this.lastSeenEpoch,
    DateTime Function()? clock,
    this.clockSkew = const Duration(minutes: 5),
    Random? random,
  }) : hubPublicKey = hubPublicKey.trim(),
       _deviceId = deviceId.trim(),
       _peerPublicKey = peerPublicKey.trim(),
       _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure() {
    if (role == HubHandshakeRole.peer && this.hubPublicKey.isEmpty) {
      throw ArgumentError.value(
        hubPublicKey,
        'hubPublicKey',
        'Peer 必须 pin 住 Hub 公钥',
      );
    }
    if (role == HubHandshakeRole.hub &&
        peerLookup == null &&
        _peerPublicKey.isEmpty) {
      throw ArgumentError.value(
        peerPublicKey,
        'peerPublicKey',
        'Hub 必须 pin 住 Peer 公钥',
      );
    }
  }

  final HubHandshakeRole role;
  final HubIdentityKeys identity;
  final String hubId;
  String _deviceId;

  /// 对端设备 id（Hub 动态入站场景在收到 peer hello 后解析）。
  String get deviceId => _deviceId;

  /// 对端 pin 住的签名公钥（base64 Ed25519）。
  final String hubPublicKey;
  String _peerPublicKey;

  /// Hub 侧动态 pin 查找（接受客户端/手机入站连接时按 peer hello 的 deviceId 查 pin）。
  final HubTrustedPeer? Function(String peerId)? peerLookup;

  /// Hub 侧本地 join 受理：pin 未命中时用 peer hello 的 `join` 校验一次性码。
  final HubJoinAcceptor? joinAcceptor;

  /// Peer 侧首次连 Hub 时随 peer hello 发出的 `join` 字段（含一次性 code）。
  final Map<String, dynamic>? joinPayload;
  final String purpose;
  final String peerKeyId;
  final Map<String, dynamic> profile;

  /// Hub 侧当前权威 epoch（写入 hub_hello / hub_ready）。
  final int epoch;

  /// Peer 侧本地已见最高 epoch；收到更低 epoch 一律拒绝（防旧主机抢回权威）。
  final int? lastSeenEpoch;

  int? _remoteEpoch;
  Map<String, dynamic> _remoteProfile = const <String, dynamic>{};

  /// 对端 Hub 的 epoch（Peer 侧从 hub_hello / hub_ready 读取）。
  int? get remoteEpoch => _remoteEpoch;

  /// 握手上报的对端设备档案（Hub 侧收到 peer hello 时填充）。
  Map<String, dynamic> get remoteProfile => _remoteProfile;
  final Duration clockSkew;

  final DateTime Function() _clock;
  final Random _random;

  bool _started = false;
  bool _complete = false;
  int _phase = 0;

  String _nonceH = '';
  String _nonceD = '';
  int _tsH = 0;
  int _tsD = 0;
  String _hubKey = '';
  String _deviceKey = '';
  String _ephH = '';
  String _ephD = '';
  KeyPair? _localEphemeral;
  String _transcript = '';
  String? _sessionId;
  HubSessionCipher? _sessionCipher;
  List<int>? _pendingHubToPeerKey;
  List<int>? _pendingPeerToHubKey;

  bool get isComplete => _complete;

  String? get sessionId => _sessionId;

  HubSessionCipher? get sessionCipher => _sessionCipher;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  String _randomHex(int bytes) {
    final buffer = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  /// 生成自身 nonce / 时间戳 / 临时 X25519 密钥；Hub 额外返回首帧 `hub_hello`。
  Future<List<Map<String, dynamic>>> start() async {
    if (_started) {
      throw StateError('握手已启动');
    }
    _started = true;
    final ephemeral = await X25519().newKeyPair();
    _localEphemeral = ephemeral;
    final publicKey = await ephemeral.extractPublicKey();
    final ephemeralPublic = base64Encode(publicKey.bytes);
    final now = _nowMs();
    if (role == HubHandshakeRole.hub) {
      _nonceH = _randomHex(16);
      _tsH = now;
      _hubKey = identity.signingPublicKeyBase64;
      _ephH = ephemeralPublic;
      final hello = HubProtocol.helloFromHub(
        hubId: hubId,
        hubKey: _hubKey,
        nonceH: _nonceH,
        ts: _tsH,
        purpose: purpose,
        ephemeralKey: _ephH,
      );
      hello['epoch'] = epoch;
      return <Map<String, dynamic>>[hello];
    }
    _nonceD = _randomHex(16);
    _tsD = now;
    _deviceKey = identity.signingPublicKeyBase64;
    _ephD = ephemeralPublic;
    return const <Map<String, dynamic>>[];
  }

  /// 处理对端发来的一帧，返回需要回复的帧（可能为空）。
  Future<List<Map<String, dynamic>>> handleFrame(
    Map<String, dynamic> frame,
  ) async {
    if (!_started) {
      throw StateError('请先调用 start()');
    }
    if (_complete) {
      throw const HubProtocolException(HubErrorCode.badFrame, '握手已完成，不再接受握手帧');
    }
    if (role == HubHandshakeRole.hub) {
      switch (_phase) {
        case 0:
          return _hubOnPeerHello(frame);
        case 1:
          return _hubOnPeerAuth(frame);
        default:
          throw const HubProtocolException(HubErrorCode.badFrame, 'Hub 握手阶段异常');
      }
    }
    switch (_phase) {
      case 0:
        return _peerOnHubHello(frame);
      case 1:
        return _peerOnHubAuth(frame);
      case 2:
        return _peerOnHubReady(frame);
      default:
        throw const HubProtocolException(HubErrorCode.badFrame, 'Peer 握手阶段异常');
    }
  }

  // ---- Hub 侧 ----

  Future<List<Map<String, dynamic>>> _hubOnPeerHello(
    Map<String, dynamic> frame,
  ) async {
    if (frame['type'] != HubFrameType.hubHello ||
        frame['deviceKey'] is! String ||
        frame['deviceId'] is! String) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        '缺少 peer hub_hello 字段',
      );
    }
    _checkProtocol(frame);
    _checkPurpose(frame);
    final frameHubId = frame['hubId'];
    if (frameHubId is String && frameHubId.isNotEmpty && frameHubId != hubId) {
      throw const HubProtocolException(
        HubErrorCode.untrustedPeer,
        'peer hello 的 hubId 与本机不一致',
      );
    }
    final incomingDeviceId = frame['deviceId'] as String;
    final keyId = frame['keyId'];
    if (keyId is! String || keyId.isEmpty) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'peer hello 缺少 keyId',
      );
    }
    final deviceKey = frame['deviceKey'] as String;
    final lookup = peerLookup;
    if (lookup != null) {
      var pinned = lookup(incomingDeviceId);
      if ((pinned == null || pinned.revoked) && joinAcceptor != null) {
        pinned = await _tryAcceptJoin(
          frame: frame,
          incomingDeviceId: incomingDeviceId,
          deviceKey: deviceKey,
          keyId: keyId,
        );
      }
      if (pinned == null || pinned.revoked) {
        throw const HubProtocolException(
          HubErrorCode.untrustedPeer,
          '未配对的设备或已撤销信任，拒绝握手',
        );
      }
      if (pinned.publicKey != deviceKey) {
        throw const HubProtocolException(
          HubErrorCode.untrustedPeer,
          'peer 公钥与本地 pin 不一致',
        );
      }
      if (pinned.keyId.isNotEmpty && keyId != pinned.keyId) {
        throw const HubProtocolException(
          HubErrorCode.untrustedPeer,
          'peer hello 的 keyId 与 pin 不一致',
        );
      }
      _deviceId = incomingDeviceId;
      _peerPublicKey = deviceKey;
    } else {
      if (incomingDeviceId != _deviceId) {
        throw const HubProtocolException(
          HubErrorCode.untrustedPeer,
          'peer hello 的 deviceId 与预期不符',
        );
      }
      if (peerKeyId.isNotEmpty && keyId != peerKeyId) {
        throw const HubProtocolException(
          HubErrorCode.untrustedPeer,
          'peer hello 的 keyId 与 pin 不一致',
        );
      }
      if (deviceKey != _peerPublicKey) {
        throw const HubProtocolException(
          HubErrorCode.untrustedPeer,
          'peer 公钥与本地 pin 不一致',
        );
      }
    }
    final nonceD = frame['nonceD'];
    if (nonceD is! String || nonceD.isEmpty) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'peer hello 缺少 nonceD',
      );
    }
    if (nonceD == _nonceH) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'peer hello 复用了 Hub nonce',
      );
    }
    _checkTs(frame['ts']);
    final ephD = _readEphemeral(frame['ephKey'], 'ephKey');
    _nonceD = nonceD;
    _deviceKey = deviceKey;
    _ephD = ephD;
    _tsD = (frame['ts'] as num).toInt();
    final rawProfile = frame['profile'];
    if (rawProfile is Map) {
      _remoteProfile = Map<String, dynamic>.from(rawProfile);
    }
    _transcript = _buildTranscript();
    final signature = await identity.signString(_transcript);
    _phase = 1;
    return <Map<String, dynamic>>[
      HubProtocol.hubAuth(role: HubAuthRole.hub, sig: signature),
    ];
  }

  /// pin 未命中且帧内带 `join` 时，交给 [HubJoinAcceptor] 校验一次性码。
  Future<HubTrustedPeer?> _tryAcceptJoin({
    required Map<String, dynamic> frame,
    required String incomingDeviceId,
    required String deviceKey,
    required String keyId,
  }) async {
    final acceptor = joinAcceptor;
    final rawJoin = frame['join'];
    if (acceptor == null || rawJoin is! Map) {
      return null;
    }
    final code = rawJoin['code'];
    if (code is! String || code.trim().isEmpty) {
      return null;
    }
    try {
      final keyBytes = base64Decode(deviceKey.trim());
      if (keyBytes.length != 32) {
        return null;
      }
    } on FormatException {
      return null;
    }
    final profile = <String, dynamic>{};
    final rawProfile = rawJoin['profile'] ?? frame['profile'];
    if (rawProfile is Map) {
      profile.addAll(Map<String, dynamic>.from(rawProfile));
    }
    String text(Object? value, String fallback) {
      if (value is String && value.trim().isNotEmpty) {
        return value.trim();
      }
      return fallback;
    }

    final peer = await acceptor(
      HubJoinRequest(
        code: code,
        deviceId: incomingDeviceId,
        publicKey: deviceKey,
        keyId: keyId,
        kind: text(rawJoin['kind'], 'satellite'),
        name: text(rawJoin['name'], incomingDeviceId),
        platform: text(rawJoin['platform'], ''),
        profile: profile,
      ),
    );
    if (peer == null || peer.peerId != incomingDeviceId) {
      return null;
    }
    return peer;
  }

  Future<List<Map<String, dynamic>>> _hubOnPeerAuth(
    Map<String, dynamic> frame,
  ) async {
    if (frame['type'] != HubFrameType.hubAuth ||
        frame['role'] != HubAuthRole.peer) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'Hub 期望 peer hub_auth',
      );
    }
    final sig = frame['sig'];
    if (sig is! String || sig.isEmpty) {
      throw const HubProtocolException(HubErrorCode.badFrame, 'hub_auth 缺少签名');
    }
    final ok = await HubIdentityKeys.verifyString(
      _transcript,
      sig,
      _peerPublicKey,
    );
    if (!ok) {
      throw const HubProtocolException(HubErrorCode.authFailed, 'peer 签名校验失败');
    }
    final keys = await _deriveKeys();
    final sid = 'sess_${_nowMs().toRadixString(36)}_${_randomHex(6)}';
    _sessionId = sid;
    _sessionCipher = HubSessionCipher(
      sessionId: sid,
      sendKey: keys.hubToPeer,
      receiveKey: keys.peerToHub,
      isHub: true,
    );
    _phase = 2;
    _complete = true;
    final ready = HubProtocol.hubReady(
      sessionId: sid,
      hubId: hubId,
      resume: false,
      seq: 0,
      negotiated: <String, dynamic>{
        'cipher': HubSessionCipher.cipherName,
        'proto': kHubProtocolMajor,
      },
    );
    ready['epoch'] = epoch;
    return <Map<String, dynamic>>[ready];
  }

  // ---- Peer 侧 ----

  Future<List<Map<String, dynamic>>> _peerOnHubHello(
    Map<String, dynamic> frame,
  ) async {
    if (frame['type'] != HubFrameType.hubHello ||
        frame['hubKey'] is! String ||
        frame['hubId'] is! String ||
        frame['nonceH'] is! String ||
        frame['deviceKey'] != null) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        '缺少 Hub hello 字段',
      );
    }
    _checkProtocol(frame);
    _checkPurpose(frame);
    if (frame['hubId'] != hubId) {
      throw const HubProtocolException(
        HubErrorCode.untrustedPeer,
        'Hub hello 的 hubId 与本地 pin 不一致',
      );
    }
    final hubKey = frame['hubKey'] as String;
    if (hubKey != hubPublicKey) {
      throw const HubProtocolException(
        HubErrorCode.untrustedPeer,
        'Hub 公钥与本地 pin 不一致（主终端可能已更换，请重新配对/确认新公钥）',
      );
    }
    _checkRemoteEpoch(frame, 'hub_hello');
    final nonceH = frame['nonceH'] as String;
    if (nonceH.isEmpty) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'Hub hello 的 nonceH 为空',
      );
    }
    if (nonceH == _nonceD) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'Hub hello 复用了 Peer nonce',
      );
    }
    _checkTs(frame['ts']);
    final ephH = _readEphemeral(frame['ephKey'], 'ephKey');
    _nonceH = nonceH;
    _hubKey = hubKey;
    _ephH = ephH;
    _tsH = (frame['ts'] as num).toInt();
    _transcript = _buildTranscript();
    _phase = 1;
    final hello = HubProtocol.helloFromPeer(
      deviceId: deviceId,
      keyId: identity.keyId,
      deviceKey: identity.signingPublicKeyBase64,
      nonceD: _nonceD,
      ts: _tsD,
      profile: profile,
      purpose: purpose,
      ephemeralKey: _ephD,
      hubId: hubId,
    );
    final join = joinPayload;
    if (join != null && join.isNotEmpty) {
      hello['join'] = join;
    }
    return <Map<String, dynamic>>[hello];
  }

  Future<List<Map<String, dynamic>>> _peerOnHubAuth(
    Map<String, dynamic> frame,
  ) async {
    if (frame['type'] != HubFrameType.hubAuth ||
        frame['role'] != HubAuthRole.hub) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'Peer 期望 hub hub_auth',
      );
    }
    final sig = frame['sig'];
    if (sig is! String || sig.isEmpty) {
      throw const HubProtocolException(HubErrorCode.badFrame, 'hub_auth 缺少签名');
    }
    final ok = await HubIdentityKeys.verifyString(
      _transcript,
      sig,
      hubPublicKey,
    );
    if (!ok) {
      throw const HubProtocolException(HubErrorCode.authFailed, 'Hub 签名校验失败');
    }
    final keys = await _deriveKeys();
    _pendingHubToPeerKey = keys.hubToPeer;
    _pendingPeerToHubKey = keys.peerToHub;
    final ownSig = await identity.signString(_transcript);
    _phase = 2;
    return <Map<String, dynamic>>[
      HubProtocol.hubAuth(
        role: HubAuthRole.peer,
        sig: ownSig,
        keyId: identity.keyId,
      ),
    ];
  }

  Future<List<Map<String, dynamic>>> _peerOnHubReady(
    Map<String, dynamic> frame,
  ) async {
    if (frame['type'] != HubFrameType.hubReady) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'Peer 期望 hub_ready',
      );
    }
    if (frame['hubId'] != hubId) {
      throw const HubProtocolException(
        HubErrorCode.untrustedPeer,
        'hub_ready 的 hubId 与本机不一致',
      );
    }
    _checkRemoteEpoch(frame, 'hub_ready');
    final sid = frame['sessionId'];
    if (sid is! String || sid.isEmpty) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'hub_ready 缺少 sessionId',
      );
    }
    final negotiated = frame['negotiated'];
    if (negotiated is Map) {
      final cipher = negotiated['cipher'];
      if (cipher is String &&
          cipher.isNotEmpty &&
          cipher != HubSessionCipher.cipherName) {
        throw const HubProtocolException(HubErrorCode.badFrame, '不支持的会话加密算法');
      }
    }
    final hubToPeer = _pendingHubToPeerKey;
    final peerToHub = _pendingPeerToHubKey;
    if (hubToPeer == null || peerToHub == null) {
      throw const HubProtocolException(HubErrorCode.badFrame, '尚未协商会话密钥');
    }
    _sessionId = sid;
    _sessionCipher = HubSessionCipher(
      sessionId: sid,
      sendKey: peerToHub,
      receiveKey: hubToPeer,
      isHub: false,
    );
    _pendingHubToPeerKey = null;
    _pendingPeerToHubKey = null;
    _phase = 3;
    _complete = true;
    return const <Map<String, dynamic>>[];
  }

  // ---- 公共校验与密钥派生 ----

  void _checkProtocol(Map<String, dynamic> frame) {
    final proto = frame['proto'];
    if (proto is! int) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'hub_hello 缺少协议版本',
      );
    }
    ensureHubProtocol(proto);
  }

  void _checkRemoteEpoch(Map<String, dynamic> frame, String frameName) {
    final raw = frame['epoch'];
    if (raw == null) {
      return;
    }
    if (raw is! int || raw < 1) {
      throw HubProtocolException(
        HubErrorCode.badFrame,
        '$frameName 的 epoch 非法：$raw',
      );
    }
    final seen = lastSeenEpoch;
    if (seen != null && raw < seen) {
      throw HubProtocolException(
        HubErrorCode.untrustedPeer,
        '$frameName 的 epoch=$raw 低于本地已见 epoch=$seen（疑似旧主机抢回权威）',
      );
    }
    final previous = _remoteEpoch;
    if (previous != null && previous != raw) {
      throw HubProtocolException(
        HubErrorCode.badFrame,
        '$frameName 的 epoch=$raw 与握手开始时 epoch=$previous 不一致',
      );
    }
    _remoteEpoch = raw;
  }

  void _checkPurpose(Map<String, dynamic> frame) {
    final value = frame['purpose'];
    if (value == null) {
      return;
    }
    if (value is! String || value != purpose) {
      throw HubProtocolException(
        HubErrorCode.badFrame,
        '连接用途不匹配：期望 $purpose，收到 $value',
      );
    }
  }

  void _checkTs(Object? raw) {
    if (raw is! num) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        'hub_hello 缺少时间戳',
      );
    }
    final ts = raw.toInt();
    if ((_nowMs() - ts).abs() > clockSkew.inMilliseconds) {
      throw const HubProtocolException(
        HubErrorCode.authFailed,
        'hub_hello 时间戳超出容差',
      );
    }
  }

  String _readEphemeral(Object? raw, String field) {
    if (raw is! String || raw.isEmpty) {
      throw HubProtocolException(HubErrorCode.badFrame, '缺少 $field');
    }
    final List<int> bytes;
    try {
      bytes = base64Decode(raw);
    } on FormatException {
      throw HubProtocolException(HubErrorCode.badFrame, '$field 不是合法 base64');
    }
    if (bytes.length != 32) {
      throw HubProtocolException(HubErrorCode.badFrame, '$field 长度非法');
    }
    return raw;
  }

  String _buildTranscript() {
    return jsonEncode(<String, dynamic>{
      'v': kHubProtocolMajor,
      'hubId': hubId,
      'deviceId': deviceId,
      'nonceH': _nonceH,
      'nonceD': _nonceD,
      'tsH': _tsH,
      'tsD': _tsD,
      'purpose': purpose,
      'hubKey': _hubKey,
      'deviceKey': _deviceKey,
      'ephH': _ephH,
      'ephD': _ephD,
    });
  }

  Future<({List<int> hubToPeer, List<int> peerToHub})> _deriveKeys() async {
    final localEphemeral = _localEphemeral;
    if (localEphemeral == null) {
      throw StateError('临时密钥尚未生成');
    }
    final remoteEphemeralRaw = role == HubHandshakeRole.hub ? _ephD : _ephH;
    final List<int> remoteBytes;
    try {
      remoteBytes = base64Decode(remoteEphemeralRaw);
    } on FormatException {
      throw const HubProtocolException(HubErrorCode.badFrame, '对方临时公钥非法');
    }
    if (remoteBytes.length != 32) {
      throw const HubProtocolException(HubErrorCode.badFrame, '对方临时公钥长度非法');
    }
    final remotePublic = SimplePublicKey(remoteBytes, type: KeyPairType.x25519);
    final shared = await X25519().sharedSecretKey(
      keyPair: localEphemeral,
      remotePublicKey: remotePublic,
    );
    final sharedBytes = await shared.extractBytes();
    final transcriptHash = (await Sha256().hash(utf8.encode(_transcript)))
        .bytes;
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final hubToPeer = await hkdf.deriveKey(
      secretKey: SecretKey(sharedBytes),
      nonce: transcriptHash,
      info: utf8.encode('lgroup-hub-session-v1:h2p'),
    );
    final peerToHub = await hkdf.deriveKey(
      secretKey: SecretKey(sharedBytes),
      nonce: transcriptHash,
      info: utf8.encode('lgroup-hub-session-v1:p2h'),
    );
    return (hubToPeer: hubToPeer.bytes, peerToHub: peerToHub.bytes);
  }
}

/// 会话帧加密（AES-256-GCM）：按方向派生独立密钥，确定性 nonce 由单调序号构成；
/// 序号重复/乱序或认证失败一律拒收并断开。
class HubSessionCipher {
  HubSessionCipher({
    required this.sessionId,
    required List<int> sendKey,
    required List<int> receiveKey,
    required this.isHub,
  }) : _sendKey = SecretKeyData(List<int>.unmodifiable(sendKey)),
       _receiveKey = SecretKeyData(List<int>.unmodifiable(receiveKey)) {
    if (sendKey.length != 32 || receiveKey.length != 32) {
      throw ArgumentError('AES-256-GCM 会话密钥必须为 32 字节');
    }
  }

  static const String cipherName = 'aes-256-gcm';
  static const String hubToPeerDir = 'h2p';
  static const String peerToHubDir = 'p2h';
  static const List<int> _noncePrefix = <int>[0x4c, 0x47, 0x48, 0x31];

  final String sessionId;
  final bool isHub;
  final SecretKeyData _sendKey;
  final SecretKeyData _receiveKey;
  final AesGcm _cipher = AesGcm.with256bits();

  int _sendSeq = 0;
  int _recvSeq = 0;

  String get sendDirection => isHub ? hubToPeerDir : peerToHubDir;

  String get receiveDirection => isHub ? peerToHubDir : hubToPeerDir;

  /// 把业务帧加密成 `hub_encrypted` 信封。
  Future<Map<String, dynamic>> encryptFrame(Map<String, dynamic> frame) async {
    final seq = ++_sendSeq;
    final nonce = _nonceFor(seq);
    final aad = utf8.encode('$sessionId|$sendDirection|$seq');
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode(frame)),
      secretKey: _sendKey,
      nonce: nonce,
      aad: aad,
    );
    return <String, dynamic>{
      'type': HubFrameType.hubEncrypted,
      'v': kHubFrameVersion,
      'sid': sessionId,
      'dir': sendDirection,
      'seq': seq,
      'nonce': base64Encode(nonce),
      'ciphertext': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    };
  }

  /// 解开对端发来的 `hub_encrypted` 信封；重放/乱序/篡改一律抛 `auth_failed`。
  Future<Map<String, dynamic>> decryptFrame(Map<String, dynamic> sealed) async {
    if (sealed['type'] != HubFrameType.hubEncrypted) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        '不是 hub_encrypted 帧',
      );
    }
    if (sealed['sid'] != sessionId) {
      throw const HubProtocolException(HubErrorCode.authFailed, '会话 id 不匹配');
    }
    if (sealed['dir'] != receiveDirection) {
      throw const HubProtocolException(HubErrorCode.badFrame, '会话帧方向不匹配');
    }
    final seq = sealed['seq'];
    if (seq is! int || seq <= 0) {
      throw const HubProtocolException(HubErrorCode.badFrame, '会话帧序号非法');
    }
    if (seq != _recvSeq + 1) {
      throw const HubProtocolException(HubErrorCode.authFailed, '会话帧序号重放或乱序');
    }
    final List<int> nonce;
    final List<int> cipherText;
    final List<int> mac;
    try {
      nonce = base64Decode('${sealed['nonce'] ?? ''}');
      cipherText = base64Decode('${sealed['ciphertext'] ?? ''}');
      mac = base64Decode('${sealed['mac'] ?? ''}');
    } on FormatException {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        '会话帧 base64 字段非法',
      );
    }
    final expectedNonce = _nonceFor(seq);
    if (!_bytesEqual(nonce, expectedNonce)) {
      throw const HubProtocolException(
        HubErrorCode.authFailed,
        '会话帧 nonce 非法（疑似重放）',
      );
    }
    final aad = utf8.encode('$sessionId|$receiveDirection|$seq');
    final List<int> clearText;
    try {
      clearText = await _cipher.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
        secretKey: _receiveKey,
        aad: aad,
      );
    } on Object {
      throw const HubProtocolException(HubErrorCode.authFailed, '会话帧认证失败');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(clearText));
    } on Object {
      throw const HubProtocolException(HubErrorCode.badFrame, '会话帧明文不是合法 JSON');
    }
    if (decoded is! Map) {
      throw const HubProtocolException(
        HubErrorCode.badFrame,
        '会话帧明文不是 JSON 对象',
      );
    }
    _recvSeq = seq;
    return Map<String, dynamic>.from(decoded);
  }

  static Uint8List _nonceFor(int seq) {
    final nonce = Uint8List(12);
    nonce.setAll(0, _noncePrefix);
    final data = ByteData.sublistView(nonce);
    data.setUint64(4, seq, Endian.big);
    return nonce;
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
