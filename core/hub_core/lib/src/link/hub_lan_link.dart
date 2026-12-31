import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:lgroup_chat_core/lgroup_chat_core.dart'
    show HubProtocolException, LanBeaconInfo, LanBeaconListener;

import '../daemon/hub_event_bus.dart';
import 'hub_keys.dart';
import 'hub_link_manager.dart';
import 'hub_link_session.dart';
import 'hub_peer_store.dart';

/// LAN HubLink 端点默认路径（daemon 监听 48986，Hub 主动拨入）。
const String kHubLanLinkPath = '/hub-link';

/// 基于 WebSocket 文本 JSON 帧的 [HubLinkChannel]。
///
/// ping/pong 由链路层心跳处理；业务帧只做 JSON 编解码，不解析业务语义。
class HubWebSocketLinkChannel implements HubLinkChannel {
  HubWebSocketLinkChannel(this.socket) {
    _subscription = socket.listen(
      (Object? raw) {
        if (_closed || _incoming.isClosed) {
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
        _incoming.add(Map<String, dynamic>.from(decoded));
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!_incoming.isClosed) {
          _incoming.addError(error, stackTrace);
        }
      },
      onDone: () {
        if (!_incoming.isClosed) {
          unawaited(_incoming.close());
        }
      },
      cancelOnError: false,
    );
  }

  final WebSocket socket;
  final StreamController<Map<String, dynamic>> _incoming =
      StreamController<Map<String, dynamic>>.broadcast();
  StreamSubscription<dynamic>? _subscription;
  bool _closed = false;

  bool get isOpen => !_closed && socket.readyState == WebSocket.open;

  @override
  Stream<Map<String, dynamic>> get incoming => _incoming.stream;

  @override
  Future<void> send(Map<String, dynamic> frame) async {
    if (_closed || socket.readyState != WebSocket.open) {
      throw StateError('LAN 链路已关闭');
    }
    socket.add(jsonEncode(frame));
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    final sub = _subscription;
    _subscription = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } on Object {
        // 连接已断开时忽略。
      }
    }
    try {
      await socket.close();
    } on Object {
      // 同上。
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

/// Hub 侧 LAN 拨号器：连接 daemon 监听的 48986 WebSocket，建立 [HubLinkSession]。
///
/// 连接方向固定为"daemon 监听、Hub 主动拨入"；鉴权走 §4.2 双向 pin 握手，
/// 不依赖云端票据。
class HubLanDialer {
  HubLanDialer({
    required this.identity,
    required this.hubId,
    this.path = kHubLanLinkPath,
    this.connectTimeout = const Duration(seconds: 5),
    this.handshakeTimeout = const Duration(seconds: 10),
    this.epoch = 1,
    DateTime Function()? clock,
    Random? random,
  }) : _clock = clock,
       _random = random;

  final HubIdentityKeys identity;
  final String hubId;
  final String path;
  final Duration connectTimeout;
  final Duration handshakeTimeout;
  final int epoch;
  final DateTime Function()? _clock;
  final Random? _random;

  /// 拨入 [host]:[port] 并完成握手；成功返回已就绪会话，失败/超时返回 null。
  Future<HubLinkSession?> connect({
    required HubTrustedPeer peer,
    required String host,
    required int port,
    HubLinkTransport transport = HubLinkTransport.lan,
    String purpose = 'lan',
  }) async {
    final uri = Uri(
      scheme: 'ws',
      host: host,
      port: port,
      path: path.isEmpty ? kHubLanLinkPath : path,
    );
    final WebSocket socket;
    try {
      socket = await WebSocket.connect(uri.toString()).timeout(connectTimeout);
    } on Object {
      return null;
    }
    final channel = HubWebSocketLinkChannel(socket);
    HubLinkSession? session;
    try {
      session = HubLinkSession.forHub(
        channel: channel,
        identity: identity,
        hubId: hubId,
        peer: peer,
        transport: transport,
        purpose: purpose,
        epoch: epoch,
        clock: _clock,
        random: _random,
      );
    } on HubProtocolException {
      await channel.close();
      return null;
    }
    await session.start();
    final ready = await session.ready.timeout(
      handshakeTimeout,
      onTimeout: () => false,
    );
    if (!ready || session.state != HubLinkState.ready) {
      await session.close();
      return null;
    }
    return session;
  }

  /// 拨入并登记到 [manager]；失败返回 false。
  Future<bool> connectAndAttach(
    HubLinkManager manager, {
    required HubTrustedPeer peer,
    required String host,
    required int port,
    HubLinkTransport transport = HubLinkTransport.lan,
  }) async {
    final session = await connect(
      peer: peer,
      host: host,
      port: port,
      transport: transport,
    );
    if (session == null) {
      return false;
    }
    final attached = await manager.attachSession(peer.peerId, session);
    if (!attached) {
      await session.close();
      return false;
    }
    return true;
  }
}

/// 客户端/手机侧 LAN 拨号器：连接 Hub daemon 监听的入站端点（默认 48987），
/// 以 peer 角色完成 HubLink 双向 pin 握手，返回已就绪会话。
class HubLanClientDialer {
  HubLanClientDialer({
    required this.identity,
    required this.hubId,
    required this.hubPublicKey,
    required this.deviceId,
    this.path = kHubLanLinkPath,
    this.connectTimeout = const Duration(seconds: 5),
    this.handshakeTimeout = const Duration(seconds: 10),
    this.lastSeenEpoch,
    DateTime Function()? clock,
    Random? random,
  }) : _clock = clock,
       _random = random;

  final HubIdentityKeys identity;
  final String hubId;

  /// 配对时 pin 住的 Hub 公钥（`hub.status` 的 `hubKey`）。
  final String hubPublicKey;
  final String deviceId;
  final String path;
  final Duration connectTimeout;
  final Duration handshakeTimeout;
  final int? lastSeenEpoch;
  final DateTime Function()? _clock;
  final Random? _random;

  Future<HubLinkSession?> connect({
    required String host,
    required int port,
    HubLinkTransport transport = HubLinkTransport.lan,
    String purpose = 'lan',
    Map<String, dynamic> profile = const <String, dynamic>{},
  }) async {
    final uri = Uri(
      scheme: 'ws',
      host: host,
      port: port,
      path: path.isEmpty ? kHubLanLinkPath : path,
    );
    final WebSocket socket;
    try {
      socket = await WebSocket.connect(uri.toString()).timeout(connectTimeout);
    } on Object {
      return null;
    }
    final channel = HubWebSocketLinkChannel(socket);
    HubLinkSession? session;
    try {
      session = HubLinkSession.forPeer(
        channel: channel,
        identity: identity,
        hubId: hubId,
        hubPublicKey: hubPublicKey,
        deviceId: deviceId,
        transport: transport,
        purpose: purpose,
        profile: profile,
        lastSeenEpoch: lastSeenEpoch,
        clock: _clock,
        random: _random,
      );
    } on HubProtocolException {
      await channel.close();
      return null;
    }
    await session.start();
    final ready = await session.ready.timeout(
      handshakeTimeout,
      onTimeout: () => false,
    );
    if (!ready || session.state != HubLinkState.ready) {
      await session.close();
      return null;
    }
    return session;
  }
}

/// daemon / 客户端侧 LAN 监听端点：绑定端口接受 WebSocket 升级，把原始信道交给
/// 调用方建立握手会话（Hub 为新链路发起方，Peer/客户端等待 hub_hello）。
class HubLanInboundServer {
  HubLanInboundServer({
    required this.onConnection,
    this.port = kHubLanDefaultPort,
    this.path = kHubLanLinkPath,
    this.host = '0.0.0.0',
  });

  final FutureOr<void> Function(
    HubWebSocketLinkChannel channel,
    String remoteAddress,
  )
  onConnection;
  final int port;
  final String path;
  final String host;

  HttpServer? _server;
  final Set<HubWebSocketLinkChannel> _channels = <HubWebSocketLinkChannel>{};

  bool get isServing => _server != null;

  int? get boundPort => _server?.port;

  Future<void> start() async {
    if (_server != null) {
      return;
    }
    final InternetAddress address = host == '0.0.0.0'
        ? InternetAddress.anyIPv4
        : InternetAddress(host);
    final server = await HttpServer.bind(address, port, shared: true);
    _server = server;
    server.listen((request) {
      if (request.uri.path != path ||
          !WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.notFound;
        unawaited(request.response.close());
        return;
      }
      unawaited(_accept(request));
    });
  }

  Future<void> _accept(HttpRequest request) async {
    final WebSocket socket;
    try {
      socket = await WebSocketTransformer.upgrade(request);
    } on Object {
      return;
    }
    final channel = HubWebSocketLinkChannel(socket);
    final remote = request.connectionInfo?.remoteAddress.address ?? '';
    _channels.add(channel);
    try {
      await onConnection(channel, remote);
    } on Object {
      await channel.close();
      rethrow;
    }
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    final channels = List<HubWebSocketLinkChannel>.of(_channels);
    _channels.clear();
    for (final channel in channels) {
      await channel.close();
    }
    await server?.close(force: true);
  }
}

/// 旧 `lan_direct` 默认端口（daemon 监听 48986）。
const int kHubLanDefaultPort = 48986;

/// Hub daemon 面向客户端/手机（Hub 入站会话）的默认 LAN 端口。
const int kHubLanClientDefaultPort = 48987;

/// Hub 侧自动发现并拨入管理器：监听 LAN beacon，对已配对且不在线的 peer 拨入
/// 其 beacon 声明的 host/port，成功后登记到 [HubLinkManager]；断开后允许下次
/// beacon 触发重连。
class HubLanDiscoveryConnector {
  HubLanDiscoveryConnector({
    required this.dialer,
    required this.manager,
    required HubTrustedPeer? Function(String peerId) peerResolver,
    HubEventBus? events,
    this.beaconStart,
  }) : _peerResolver = peerResolver,
       _events = events;

  final HubLanDialer dialer;
  final HubLinkManager manager;
  final HubTrustedPeer? Function(String peerId) _peerResolver;
  final HubEventBus? _events;

  /// 测试/宿主可替换 beacon 来源；默认使用 [LanBeaconListener]。
  final Future<void> Function(void Function(LanBeaconInfo beacon) onBeacon)?
  beaconStart;

  final Set<String> _connecting = <String>{};
  LanBeaconListener? _listener;
  bool _started = false;

  bool get isStarted => _started;

  Future<void> start() async {
    if (_started) {
      return;
    }
    _started = true;
    final custom = beaconStart;
    if (custom != null) {
      await custom(_handleBeacon);
      return;
    }
    final listener = LanBeaconListener(
      onBeacon: _handleBeacon,
      logTag: 'HubLink',
    );
    _listener = listener;
    await listener.start();
  }

  Future<void> stop() async {
    _started = false;
    final listener = _listener;
    _listener = null;
    await listener?.stop();
  }

  void _handleBeacon(LanBeaconInfo beacon) {
    if (!_started) {
      return;
    }
    final peerId = beacon.terminalId.trim();
    if (peerId.isEmpty || manager.isOnline(peerId)) {
      return;
    }
    final peer = _peerResolver(peerId);
    if (peer == null || peer.revoked) {
      return;
    }
    if (!_connecting.add(peerId)) {
      return;
    }
    unawaited(() async {
      try {
        final attached = await dialer.connectAndAttach(
          manager,
          peer: peer,
          host: beacon.address,
          port: beacon.port,
        );
        if (attached) {
          _events?.emit('link.discovered', <String, dynamic>{
            'peerId': peerId,
            'address': beacon.address,
            'port': beacon.port,
          });
        }
      } finally {
        _connecting.remove(peerId);
      }
    }());
  }
}
