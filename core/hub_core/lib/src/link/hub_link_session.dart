import 'dart:async';
import 'dart:math';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import 'hub_handshake.dart';
import 'hub_keys.dart';
import 'hub_peer_store.dart';

/// 链路传输类型：LAN 优先，跨网走 relay；协议层不关心底层 socket 实现。
enum HubLinkTransport { lan, relay }

enum HubLinkState { idle, handshaking, ready, closed, error }

/// 传输无关的帧通道：LAN WebSocket、云端中继或测试内存通道都实现这一接口。
abstract interface class HubLinkChannel {
  Stream<Map<String, dynamic>> get incoming;

  Future<void> send(Map<String, dynamic> frame);

  Future<void> close();
}

/// 已完成握手的 Hub 链路会话（单条 Link）：把 [HubHandshake] 与会话加密接到
/// 任意 [HubLinkChannel] 上。
///
/// - 握手阶段收发明文 `hub_hello` / `hub_auth` / `hub_ready`；
/// - 握手完成后所有业务帧统一走 `hub_encrypted` 会话密文；
/// - 握手失败、收到 `hub_error`、篡改/重放帧时进入 `error` 并断开，
///   同时尽力给对端发一帧 `hub_error`。
class HubLinkSession {
  HubLinkSession({
    required HubLinkChannel channel,
    required HubHandshake handshake,
    required this.transport,
  }) : _channel = channel,
       _handshake = handshake;

  /// Hub 侧会话：信任根来自本地 `trusted_peers` 的 pin（未配对/已撤销直接拒绝）。
  factory HubLinkSession.forHub({
    required HubLinkChannel channel,
    required HubIdentityKeys identity,
    required String hubId,
    required HubTrustedPeer peer,
    HubLinkTransport transport = HubLinkTransport.lan,
    String purpose = 'lan',
    int epoch = 1,
    DateTime Function()? clock,
    Duration clockSkew = const Duration(minutes: 5),
    Random? random,
  }) {
    if (peer.revoked) {
      throw const HubProtocolException(
        HubErrorCode.untrustedPeer,
        '该设备已被撤销信任，拒绝建立链路',
      );
    }
    return HubLinkSession(
      channel: channel,
      transport: transport,
      handshake: HubHandshake(
        role: HubHandshakeRole.hub,
        identity: identity,
        hubId: hubId,
        deviceId: peer.peerId,
        hubPublicKey: identity.signingPublicKeyBase64,
        peerPublicKey: peer.publicKey,
        peerKeyId: peer.keyId,
        purpose: purpose,
        epoch: epoch,
        clock: clock,
        clockSkew: clockSkew,
        random: random,
      ),
    );
  }

  /// Hub 侧入站会话：连接来自手机/客户端等，peerId 在 peer hello 到达后
  /// 通过 [peerLookup]（本地 trusted_peers pin）动态校验。
  factory HubLinkSession.forHubInbound({
    required HubLinkChannel channel,
    required HubIdentityKeys identity,
    required String hubId,
    required HubTrustedPeer? Function(String peerId) peerLookup,
    HubJoinAcceptor? joinAcceptor,
    HubLinkTransport transport = HubLinkTransport.lan,
    String purpose = 'lan',
    int epoch = 1,
    DateTime Function()? clock,
    Duration clockSkew = const Duration(minutes: 5),
    Random? random,
  }) {
    return HubLinkSession(
      channel: channel,
      transport: transport,
      handshake: HubHandshake(
        role: HubHandshakeRole.hub,
        identity: identity,
        hubId: hubId,
        hubPublicKey: identity.signingPublicKeyBase64,
        peerLookup: peerLookup,
        joinAcceptor: joinAcceptor,
        purpose: purpose,
        epoch: epoch,
        clock: clock,
        clockSkew: clockSkew,
        random: random,
      ),
    );
  }

  /// Peer（分身 / 客户端）侧会话：只 pin 住 Hub 公钥，不依赖云端签发票据。
  factory HubLinkSession.forPeer({
    required HubLinkChannel channel,
    required HubIdentityKeys identity,
    required String hubId,
    required String hubPublicKey,
    required String deviceId,
    HubLinkTransport transport = HubLinkTransport.lan,
    String purpose = 'lan',
    Map<String, dynamic> profile = const <String, dynamic>{},
    Map<String, dynamic>? join,
    int? lastSeenEpoch,
    DateTime Function()? clock,
    Duration clockSkew = const Duration(minutes: 5),
    Random? random,
  }) {
    return HubLinkSession(
      channel: channel,
      transport: transport,
      handshake: HubHandshake(
        role: HubHandshakeRole.peer,
        identity: identity,
        hubId: hubId,
        deviceId: deviceId,
        hubPublicKey: hubPublicKey,
        peerPublicKey: identity.signingPublicKeyBase64,
        purpose: purpose,
        profile: profile,
        joinPayload: join,
        lastSeenEpoch: lastSeenEpoch,
        clock: clock,
        clockSkew: clockSkew,
        random: random,
      ),
    );
  }

  final HubLinkChannel _channel;
  final HubHandshake _handshake;

  /// 对端设备 id（Hub 侧为配对设备，入站会话在握手完成后解析；Peer 侧为本机设备 id）。
  String get deviceId => _handshake.deviceId;

  /// 本条链路传输：`lan` / `relay`。
  final HubLinkTransport transport;

  final StreamController<Map<String, dynamic>> _frames =
      StreamController<Map<String, dynamic>>.broadcast();
  final Completer<bool> _readyCompleter = Completer<bool>();
  final Completer<void> _doneCompleter = Completer<void>();
  StreamSubscription<Map<String, dynamic>>? _subscription;
  Future<void> _receiveChain = Future<void>.value();
  Future<void> _sendChain = Future<void>.value();
  HubLinkState _state = HubLinkState.idle;
  bool _started = false;
  HubProtocolException? _lastError;
  String? _sessionId;

  HubLinkState get state => _state;

  bool get isReady => _state == HubLinkState.ready;

  HubProtocolException? get lastError => _lastError;

  String? get sessionId => _sessionId;

  HubHandshakeRole get role => _handshake.role;

  /// 握手协商的连接用途（`lan` / `relay` / `ui` / `task` 等）。
  String get purpose => _handshake.purpose;

  /// 握手上报的对端设备档案（Hub 侧来自 peer hello）。
  Map<String, dynamic> get peerProfile => _handshake.remoteProfile;

  /// 对端 Hub 的 epoch（Peer 侧握手后可用）。
  int? get remoteEpoch => _handshake.remoteEpoch;

  HubSessionCipher? get sessionCipher => _handshake.sessionCipher;

  /// 握手完成时为 `true`，失败/关闭时为 `false`（不抛未捕获错误）。
  Future<bool> get ready => _readyCompleter.future;

  /// 会话结束（关闭或失败）后完成。
  Future<void> get done => _doneCompleter.future;

  /// 握手完成后对端发来的已解密业务帧。
  Stream<Map<String, dynamic>> get frames => _frames.stream;

  /// 开始握手并挂上入站监听；Hub 侧会主动发出 `hub_hello`。
  Future<void> start() async {
    if (_started) {
      throw StateError('HubLinkSession 已启动');
    }
    _started = true;
    _state = HubLinkState.handshaking;
    _subscription = _channel.incoming.listen(
      _enqueueIncoming,
      onError: (Object error, StackTrace stackTrace) {
        _enqueueFailure(error);
      },
      onDone: _handleChannelDone,
      cancelOnError: false,
    );
    try {
      final outbound = await _handshake.start();
      for (final frame in outbound) {
        await _channel.send(frame);
      }
    } on Object catch (error, stackTrace) {
      await _fail(error, stackTrace);
    }
  }

  /// 发送一条业务帧（会话加密）；握手未完成抛 [StateError]。
  Future<void> send(Map<String, dynamic> frame) {
    final result = _sendChain.then((_) async {
      if (_state != HubLinkState.ready) {
        throw StateError('HubLink 会话尚未就绪');
      }
      final cipher = _handshake.sessionCipher;
      if (cipher == null) {
        throw const HubProtocolException(HubErrorCode.badFrame, '会话密钥尚未协商完成');
      }
      final sealed = await cipher.encryptFrame(frame);
      await _channel.send(sealed);
    });
    _sendChain = result.catchError((Object _) {});
    return result;
  }

  /// 主动关闭链路（可重复调用）。
  Future<void> close() async {
    if (_state == HubLinkState.closed) {
      return;
    }
    _state = HubLinkState.closed;
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) {
      try {
        await subscription.cancel();
      } on Object {
        // 连接已断开时忽略。
      }
    }
    try {
      await _channel.close();
    } on Object {
      // 同上。
    }
    await _finish();
  }

  void _enqueueIncoming(Map<String, dynamic> frame) {
    _receiveChain = _receiveChain.then((_) async {
      try {
        await _handleIncoming(frame);
      } on Object catch (error, stackTrace) {
        await _fail(error, stackTrace);
      }
    });
  }

  void _enqueueFailure(Object error) {
    _receiveChain = _receiveChain.then((_) async {
      final wrapped = error is HubProtocolException
          ? error
          : HubProtocolException(HubErrorCode.badFrame, '链路接收异常：$error');
      await _fail(wrapped, StackTrace.current);
    });
  }

  Future<void> _handleIncoming(Map<String, dynamic> frame) async {
    if (_state != HubLinkState.handshaking && _state != HubLinkState.ready) {
      return;
    }
    final type = frame['type'];
    if (type == HubFrameType.hubError) {
      throw HubProtocolException(
        '${frame['code'] ?? HubErrorCode.badFrame}',
        '${frame['message'] ?? ''}',
      );
    }
    if (_state == HubLinkState.handshaking) {
      final replies = await _handshake.handleFrame(frame);
      for (final reply in replies) {
        await _channel.send(reply);
      }
      if (_handshake.isComplete) {
        _sessionId = _handshake.sessionId;
        _state = HubLinkState.ready;
        if (!_readyCompleter.isCompleted) {
          _readyCompleter.complete(true);
        }
      }
      return;
    }
    if (type != HubFrameType.hubEncrypted) {
      throw const HubProtocolException(HubErrorCode.badFrame, '握手完成后收到未加密的帧');
    }
    final cipher = _handshake.sessionCipher;
    if (cipher == null) {
      throw const HubProtocolException(HubErrorCode.badFrame, '会话密钥缺失');
    }
    final opened = await cipher.decryptFrame(frame);
    if (!_frames.isClosed) {
      _frames.add(opened);
    }
  }

  void _handleChannelDone() {
    if (_state == HubLinkState.closed || _state == HubLinkState.error) {
      return;
    }
    _state = HubLinkState.closed;
    if (!_readyCompleter.isCompleted) {
      _readyCompleter.complete(false);
    }
    unawaited(_finish());
  }

  Future<void> _fail(Object error, StackTrace stackTrace) async {
    if (_state == HubLinkState.closed || _state == HubLinkState.error) {
      return;
    }
    final wrapped = error is HubProtocolException
        ? error
        : HubProtocolException(HubErrorCode.badFrame, '$error');
    _lastError = wrapped;
    _state = HubLinkState.error;
    try {
      await _channel.send(
        HubProtocol.hubError(
          code: wrapped.code,
          message: wrapped.message,
          fatal: true,
        ),
      );
    } on Object {
      // 对端已断开时忽略。
    }
    try {
      await _channel.close();
    } on Object {
      // 同上。
    }
    if (!_frames.isClosed) {
      _frames.addError(wrapped, stackTrace);
    }
    await _finish();
  }

  Future<void> _finish() async {
    if (!_readyCompleter.isCompleted) {
      _readyCompleter.complete(false);
    }
    if (!_frames.isClosed) {
      await _frames.close();
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }
}
