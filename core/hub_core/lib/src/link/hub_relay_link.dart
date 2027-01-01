import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import '../daemon/hub_event_bus.dart';
import 'hub_keys.dart';
import 'hub_link_session.dart';

/// 中继外层信封里的 sid 生成器（同一 peer 的链路标识，便于云端路由与排障）。
String _randomSid(String peerId, Random random) {
  final suffix = random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
  return 'sid_${peerId}_$suffix';
}

/// 把中继通道封装成 [HubLinkChannel]：业务帧 JSON → `relay_envelope` 的
/// `payload`（base64 UTF-8），云端只读路由字段转发，不解析内容。
class HubRelayPeerChannel implements HubLinkChannel {
  HubRelayPeerChannel({
    required HubRelayConnector connector,
    required this.peerId,
    required this.sid,
  }) : _connector = connector;

  final HubRelayConnector _connector;
  final String peerId;
  final String sid;
  final StreamController<Map<String, dynamic>> _incoming =
      StreamController<Map<String, dynamic>>.broadcast();
  bool _closed = false;
  int _nextSeq = 0;

  bool get isClosed => _closed;

  @override
  Stream<Map<String, dynamic>> get incoming => _incoming.stream;

  @override
  Future<void> send(Map<String, dynamic> frame) async {
    if (_closed) {
      throw StateError('中继链路已关闭');
    }
    final envelope = RelayEnvelope(
      hubId: _connector.hubId,
      peerId: peerId,
      sid: sid,
      seq: _nextSeq++,
      payload: utf8.encode(jsonEncode(frame)),
    );
    await _connector._sendEnvelope(envelope);
  }

  void _deliver(RelayEnvelope envelope) {
    if (_closed || _incoming.isClosed) {
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(envelope.payload));
    } on FormatException {
      return;
    }
    if (decoded is! Map) {
      return;
    }
    _incoming.add(Map<String, dynamic>.from(decoded));
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _connector._dropChannel(peerId, this);
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

/// Hub / 客户端侧的中继 WebSocket 连接器（§6.3 / §7.5）。
///
/// - 出站连接云端 `/api/hub/relay` 后先发 `relay_attach`；
/// - 收到 `relay_peer_joined` 时通过 [onPeerJoined] 通知宿主，由宿主用
///   [HubLinkSession.forHubInbound] 建立端到端握手；
/// - 收发的所有业务帧都封装在 `relay_envelope` 内，加密仍由 HubLink 会话负责，
///   中继只看到路由字段与密文长度。
class HubRelayConnector {
  HubRelayConnector({
    required this.hubId,
    required this.endpoint,
    this.role = HubRelayRole.hub,
    this.peerId = '',
    this.deviceId = '',
    this.headers = const <String, dynamic>{},
    this.connectTimeout = const Duration(seconds: 8),
    HubEventBus? events,
    Random? random,
    this.onPeerJoined,
  }) : _events = events,
       _random = random ?? Random.secure() {
    if (role == HubRelayRole.client && peerId.trim().isEmpty) {
      throw ArgumentError.value(peerId, 'peerId', '客户端中继需要 peerId');
    }
  }

  final String hubId;
  final Uri endpoint;
  final String role;
  final String peerId;
  final String deviceId;
  final Map<String, dynamic> headers;
  final Duration connectTimeout;
  final HubEventBus? _events;
  final Random _random;

  /// Hub 角色收到新客户端接入时回调（可选；也可只监听事件总线）。
  final void Function(HubRelayPeerChannel channel)? onPeerJoined;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSubscription;
  final Map<String, HubRelayPeerChannel> _channels =
      <String, HubRelayPeerChannel>{};
  bool _started = false;
  bool _closed = false;
  String? _lastError;

  bool get isConnected => !_closed && _socket?.readyState == WebSocket.open;

  String? get lastError => _lastError;

  /// 当前已建立通道的 peerId 列表。
  List<String> get peerIds => List<String>.unmodifiable(_channels.keys);

  Future<void> start() async {
    if (_started || _closed) {
      return;
    }
    _started = true;
    final WebSocket socket;
    try {
      final target = endpoint.replace(
        queryParameters: <String, String>{
          ...endpoint.queryParameters,
          'hubId': hubId,
        },
      );
      socket = await WebSocket.connect(
        target.toString(),
        headers: headers,
      ).timeout(connectTimeout);
    } on Object catch (error) {
      _lastError = '$error';
      _started = false;
      _emit('relay.disconnected', <String, dynamic>{'error': _lastError});
      rethrow;
    }
    if (_closed) {
      await socket.close();
      return;
    }
    _socket = socket;
    _socketSubscription = socket.listen(
      (Object? raw) {
        if (_closed) {
          return;
        }
        final String text;
        if (raw is String) {
          text = raw;
        } else if (raw is List<int>) {
          try {
            text = utf8.decode(raw);
          } on FormatException {
            return;
          }
        } else {
          return;
        }
        final Object? decoded;
        try {
          decoded = jsonDecode(text);
        } on FormatException {
          return;
        }
        if (decoded is! Map) {
          return;
        }
        _handleFrame(Map<String, dynamic>.from(decoded));
      },
      onError: (Object error, StackTrace stackTrace) {
        _lastError = '$error';
      },
      onDone: () {
        if (_closed) {
          return;
        }
        _emit('relay.disconnected', <String, dynamic>{
          if (_lastError != null) 'error': _lastError,
        });
      },
      cancelOnError: false,
    );
    await _sendRaw(
      HubProtocol.relayAttach(
        role: role,
        hubId: hubId,
        peerId: role == HubRelayRole.client ? peerId : '',
        deviceId: deviceId,
      ),
    );
    _emit('relay.attached', <String, dynamic>{
      'hubId': hubId,
      'role': role,
      if (peerId.isNotEmpty) 'peerId': peerId,
    });
  }

  /// 取/建某个 peer 的中继通道（Hub 角色用于对端；客户端角色用自身 peerId）。
  HubRelayPeerChannel peerChannel(String peerKey) {
    final key = peerKey.trim().isEmpty ? peerId.trim() : peerKey.trim();
    final existing = _channels[key];
    if (existing != null && !existing.isClosed) {
      return existing;
    }
    final channel = HubRelayPeerChannel(
      connector: this,
      peerId: key,
      sid: _randomSid(key, _random),
    );
    _channels[key] = channel;
    return channel;
  }

  void _dropChannel(String key, HubRelayPeerChannel channel) {
    if (identical(_channels[key], channel)) {
      _channels.remove(key);
    }
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    final channels = List<HubRelayPeerChannel>.of(_channels.values);
    _channels.clear();
    for (final channel in channels) {
      await channel.close();
    }
    final subscription = _socketSubscription;
    _socketSubscription = null;
    if (subscription != null) {
      try {
        await subscription.cancel();
      } on Object {
        // 连接已断开时忽略。
      }
    }
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        await socket.close();
      } on Object {
        // 同上。
      }
    }
  }

  void _handleFrame(Map<String, dynamic> frame) {
    final type = frame['type'];
    switch (type) {
      case HubFrameType.relayPeerState:
        _emit('relay.state', <String, dynamic>{
          'hubId': frame['hubId'],
          'hubAttached': frame['hubAttached'] == true,
          'peers': frame['peers'] is List
              ? <String>[
                  for (final item in frame['peers'] as List)
                    if (item is String && item.isNotEmpty) item,
                ]
              : const <String>[],
        });
      case HubFrameType.relayPeerJoined:
        final joined = frame['peerId'];
        if (joined is String && joined.trim().isNotEmpty) {
          final channel = peerChannel(joined);
          _emit('relay.peer_joined', <String, dynamic>{'peerId': joined});
          onPeerJoined?.call(channel);
        }
      case HubFrameType.relayPeerLeft:
        final left = frame['peerId'];
        if (left is String && left.trim().isNotEmpty) {
          unawaited(_channels.remove(left)?.close());
          _emit('relay.peer_left', <String, dynamic>{'peerId': left});
        }
      case HubFrameType.relayPeerOffline:
        final target = frame['peerId'];
        if (target is String && target.trim().isNotEmpty) {
          _emit('relay.peer_offline', <String, dynamic>{
            'peerId': target,
            if (frame['reqId'] is String) 'reqId': frame['reqId'],
          });
        }
      case HubFrameType.relayEnvelope:
        _handleEnvelope(frame);
      default:
        break;
    }
  }

  void _handleEnvelope(Map<String, dynamic> frame) {
    final RelayEnvelope envelope;
    try {
      envelope = RelayEnvelope.parse(frame);
    } on HubProtocolException {
      return;
    }
    if (envelope.hubId != hubId) {
      return;
    }
    final channel = _channels[envelope.peerId];
    if (channel == null || channel.isClosed) {
      return;
    }
    channel._deliver(envelope);
  }

  Future<void> _sendEnvelope(RelayEnvelope envelope) async {
    await _sendRaw(envelope.toFrame());
  }

  Future<void> _sendRaw(Map<String, dynamic> frame) async {
    final socket = _socket;
    if (_closed || socket == null || socket.readyState != WebSocket.open) {
      throw StateError('中继连接已关闭');
    }
    socket.add(jsonEncode(frame));
  }

  void _emit(String type, Map<String, dynamic> payload) {
    _events?.emit(type, payload);
  }
}

/// 客户端侧经中继接入 Hub 的连接结果（已握手会话 + 中继连接器）。
class HubRelayClientConnection {
  HubRelayClientConnection({required this.connector, required this.session});

  final HubRelayConnector connector;
  final HubLinkSession session;

  Future<void> close() async {
    await session.close();
    await connector.close();
  }
}

/// 客户端/手机侧中继拨号器：出站连 `/api/hub/relay`（client 角色），用本地 pin
/// 住的 Hub 公钥完成 HubLink 握手，返回就绪会话。
class HubRelayClientDialer {
  HubRelayClientDialer({
    required this.identity,
    required this.hubId,
    required this.hubPublicKey,
    required this.deviceId,
    this.join,
    this.headers = const <String, dynamic>{},
    this.connectTimeout = const Duration(seconds: 8),
    this.handshakeTimeout = const Duration(seconds: 10),
    this.lastSeenEpoch,
    DateTime Function()? clock,
    Random? random,
  }) : _clock = clock,
       _random = random;

  final HubIdentityKeys identity;
  final String hubId;
  final String hubPublicKey;
  final String deviceId;

  /// 首次加入 Hub 时随 peer hello 发出的一次性 join 字段。
  final Map<String, dynamic>? join;
  final int? lastSeenEpoch;
  final Map<String, dynamic> headers;
  final Duration connectTimeout;
  final Duration handshakeTimeout;
  final DateTime Function()? _clock;
  final Random? _random;

  Future<HubRelayClientConnection?> connect({
    required Uri endpoint,
    String purpose = 'lan',
    Map<String, dynamic> profile = const <String, dynamic>{},
  }) async {
    final device = deviceId.trim();
    if (device.isEmpty) {
      return null;
    }
    final connector = HubRelayConnector(
      hubId: hubId,
      endpoint: endpoint,
      role: HubRelayRole.client,
      peerId: device,
      deviceId: device,
      headers: headers,
      connectTimeout: connectTimeout,
      random: _random,
    );
    try {
      await connector.start();
    } on Object {
      await connector.close();
      return null;
    }
    HubLinkSession? session;
    try {
      session = HubLinkSession.forPeer(
        channel: connector.peerChannel(device),
        identity: identity,
        hubId: hubId,
        hubPublicKey: hubPublicKey,
        deviceId: device,
        transport: HubLinkTransport.relay,
        purpose: purpose,
        profile: profile,
        join: join,
        lastSeenEpoch: lastSeenEpoch,
        clock: _clock,
        random: _random,
      );
    } on HubProtocolException {
      await connector.close();
      return null;
    }
    await session.start();
    final ready = await session.ready.timeout(
      handshakeTimeout,
      onTimeout: () => false,
    );
    if (!ready || session.state != HubLinkState.ready) {
      await session.close();
      await connector.close();
      return null;
    }
    return HubRelayClientConnection(connector: connector, session: session);
  }
}
