import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'chat_logger.dart';

/// 局域网直连（终端 ↔ 分身）传输层：发现、鉴权与帧通道。
///
/// 设计要点（doc/lan-direct-connect.md）：
/// - **发现**：daemon 周期性向 UDP 多播组广播 beacon（设备 id / 名称 / 直连端口），
///   主终端监听同一组即可发现同网段的分身，不需要 mDNS 依赖。
/// - **鉴权**：直连不自带信任。主终端先经云端通道向服务端请求一次性
///   `direct_ticket`，服务端把同一票据同时下发给主终端与目标 daemon；
///   daemon 只接受持有效票据的连接。票据有效期 10 分钟，LAN 内可重连。
/// - **通道**：与云端同一套 WebSocket 帧语义（文本 JSON + ping/pong），
///   但角色对等：daemon 是服务端，主终端是客户端，握手用 `direct_auth`。
/// - **语义边界**：v1 直连只承载多步执行的步骤派发与结果回传；任务簿记
///   （进度卡、任务表）仍走云端，由主终端用 `bot_agent_step_report` 补报。

/// 直连握手帧：主终端 → daemon，携带一次性票据。
const String kLanDirectAuthFrame = 'direct_auth';

/// 握手成功回执：daemon → 主终端。
const String kLanDirectReadyFrame = 'direct_ready';

/// 直连通道的默认 TCP 端口（daemon 的 ws 服务端）。
const int kLanDirectDefaultPort = 48986;

/// beacon 的 UDP 多播组与端口。
const String kLanBeaconGroup = '239.99.99.99';
const int kLanBeaconPort = 48987;

/// 票据有效期：超时后 daemon 拒绝新连接（已建立的通道不断）。
const Duration kLanDirectTicketTtl = Duration(minutes: 10);

/// beacon 载荷版本；字段或语义不兼容时递增，监听端按版本忽略。
const int kLanBeaconVersion = 1;

/// daemon 广播的 beacon 信息（也是监听端解析出的结果）。
class LanBeaconInfo {
  const LanBeaconInfo({
    required this.terminalId,
    required this.name,
    required this.port,
    required this.address,
  });

  /// daemon 的终端 id（与云端名册一致，用于匹配目标 bot）。
  final String terminalId;

  /// 展示名（设备名）。
  final String name;

  /// 直连 ws 端口。
  final int port;

  /// beacon 来源 IP（即直连目标地址）。
  final String address;

  /// 编码成 beacon 载荷；解析失败返回 null（异端版本 / 垃圾包）。
  static LanBeaconInfo? tryParse(Map<String, dynamic> map, String address) {
    if (map['v'] != kLanBeaconVersion) {
      return null;
    }
    final terminalId = map['device'];
    final port = map['port'];
    if (terminalId is! String ||
        terminalId.isEmpty ||
        port is! int ||
        port <= 0 ||
        port > 65535) {
      return null;
    }
    return LanBeaconInfo(
      terminalId: terminalId,
      name: map['name'] is String && (map['name'] as String).isNotEmpty
          ? map['name'] as String
          : terminalId,
      port: port,
      address: address,
    );
  }

  Map<String, dynamic> toPayload() => <String, dynamic>{
    'v': kLanBeaconVersion,
    'device': terminalId,
    'name': name,
    'port': port,
  };
}

/// daemon 侧：周期广播 beacon。
///
/// 多播回环关闭——同机分身模式不需要发现自己；跨机同网段可达。
/// 绑定失败（端口占用 / 防火墙）只记日志并停用，不拖垮 daemon。
class LanBeaconAnnouncer {
  LanBeaconAnnouncer({
    required this.infoBuilder,
    this.interval = const Duration(seconds: 2),
    this.logger = const NoopChatLogger(),
    this.logTag = 'Lan',
  });

  /// 每次广播前现算（端口 / 名称可能变化；返回 null 表示本轮不广播）。
  final LanBeaconInfo? Function() infoBuilder;
  final Duration interval;
  final ChatLogger logger;
  final String logTag;

  RawDatagramSocket? _socket;
  Timer? _timer;
  DateTime? _lastSentAt;
  String _lastError = '';
  int _sentCount = 0;
  LanBeaconInfo? _lastInfo;
  bool _loggedFirstSend = false;
  DateTime _lastErrorLogAt = DateTime.fromMillisecondsSinceEpoch(0);

  void _recordError(String message, {Object? error}) {
    _lastError = message;
    final now = DateTime.now();
    if (now.difference(_lastErrorLogAt) < const Duration(seconds: 60)) {
      return;
    }
    _lastErrorLogAt = now;
    logger.warn(logTag, message, error: error);
  }

  bool get isActive => _timer != null;
  DateTime? get lastSentAt => _lastSentAt;
  String get lastError => _lastError;
  int get sentCount => _sentCount;

  /// 现场自检用的状态快照（`dobuilder-agent ctl lan.status` 直接消费）。
  Map<String, Object?> statusJson() => <String, Object?>{
    'active': isActive && _socket != null,
    'group': kLanBeaconGroup,
    'port': kLanBeaconPort,
    'intervalSeconds': interval.inSeconds,
    'sentCount': _sentCount,
    'lastSentAt': _lastSentAt?.toIso8601String(),
    'lastError': _lastError,
    if (_lastInfo != null) ...<String, Object?>{
      'device': _lastInfo!.terminalId,
      'name': _lastInfo!.name,
      'advertisedPort': _lastInfo!.port,
    },
  };

  Future<void> start() async {
    if (_timer != null) {
      return;
    }
    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      _socket?.multicastLoopback = false;
      _socket?.multicastHops = 1;
      _lastError = '';
    } catch (error, stackTrace) {
      _lastError = 'beacon 发送口绑定失败：$error';
      logger.warn(
        logTag,
        'beacon 发送口绑定失败，直连发现不可用：$error',
        error: error,
        stackTrace: stackTrace,
      );
      _socket = null;
    }
    _timer = Timer.periodic(interval, (_) => _announce());
    _announce();
    logger.info(
      logTag,
      'beacon 广播已启动（$kLanBeaconGroup:$kLanBeaconPort，每 ${interval.inSeconds}s）',
    );
  }

  void _announce() {
    final socket = _socket;
    if (socket == null) {
      return;
    }
    final info = infoBuilder();
    if (info == null) {
      _lastError = 'beacon 载荷未就绪（infoBuilder 返回 null）';
      return;
    }
    try {
      final bytes = socket.send(
        utf8.encode(jsonEncode(info.toPayload())),
        InternetAddress(kLanBeaconGroup),
        kLanBeaconPort,
      );
      if (bytes <= 0) {
        _recordError('beacon 发送返回 $bytes 字节（$kLanBeaconGroup:$kLanBeaconPort）');
        return;
      }
      _sentCount++;
      _lastSentAt = DateTime.now();
      _lastInfo = info;
      _lastError = '';
      if (!_loggedFirstSend) {
        _loggedFirstSend = true;
        logger.info(
          logTag,
          'beacon 首帧已发送：device=${info.terminalId} name=${info.name} '
          '直连端口=${info.port} 目标=$kLanBeaconGroup:$kLanBeaconPort',
        );
      }
    } catch (error) {
      _recordError('beacon 发送失败：$error', error: error);
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    final socket = _socket;
    _socket = null;
    // RawDatagramSocket.close 是同步 void，不 await。
    socket?.close();
  }
}

/// 主终端侧：监听同网段 daemon 的 beacon。
class LanBeaconListener {
  LanBeaconListener({
    this.logger = const NoopChatLogger(),
    this.logTag = 'Lan',
    this.onBeacon,
  });

  final ChatLogger logger;
  final String logTag;

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _subscription;
  List<String> _localAddresses = const <String>[];
  String _lastError = '';
  int _packetsReceived = 0;
  DateTime? _lastPacketAt;
  String _lastPacketFrom = '';
  String _lastPacketTerminalId = '';
  final Map<String, DateTime> _loggedTerminals = <String, DateTime>{};

  /// 发现 / 刷新一台同网段分身时回调。
  final void Function(LanBeaconInfo beacon)? onBeacon;

  bool get isActive => _socket != null;
  String get lastError => _lastError;
  List<String> get localAddresses => _localAddresses;
  int get packetsReceived => _packetsReceived;
  DateTime? get lastPacketAt => _lastPacketAt;
  String get lastPacketFrom => _lastPacketFrom;
  String get lastPacketTerminalId => _lastPacketTerminalId;

  /// 现场自检用的状态快照（主终端状态文件与 CLI 直接消费）。
  Map<String, Object?> statusJson() => <String, Object?>{
    'active': isActive,
    'group': kLanBeaconGroup,
    'port': kLanBeaconPort,
    'localAddresses': _localAddresses,
    'packetsReceived': _packetsReceived,
    'lastPacketAt': _lastPacketAt?.toIso8601String(),
    'lastPacketFrom': _lastPacketFrom,
    'lastPacketTerminalId': _lastPacketTerminalId,
    'lastError': _lastError,
  };

  Future<void> start() async {
    if (_socket != null) {
      return;
    }
    _localAddresses = await _localIPv4Addresses();
    final RawDatagramSocket socket;
    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        kLanBeaconPort,
        reuseAddress: true,
      );
      socket.joinMulticast(InternetAddress(kLanBeaconGroup));
      _lastError = '';
    } catch (error, stackTrace) {
      _lastError = 'beacon 监听绑定失败：$error';
      logger.warn(
        logTag,
        'beacon 监听绑定失败（$kLanBeaconGroup:$kLanBeaconPort），直连发现不可用：$error',
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }
    _socket = socket;
    _subscription = socket.listen(
      (event) {
        if (event == RawSocketEvent.closed) {
          logger.warn(logTag, 'beacon 监听 socket 已关闭');
          return;
        }
        if (event != RawSocketEvent.read) {
          return;
        }
        final packet = socket.receive();
        if (packet == null) {
          return;
        }
        _packetsReceived++;
        _lastPacketAt = DateTime.now();
        _lastPacketFrom = packet.address.address;
        Map<String, dynamic>? decoded;
        try {
          final value = jsonDecode(utf8.decode(packet.data));
          decoded = value is Map ? Map<String, dynamic>.from(value) : null;
        } catch (error) {
          logger.debug(
            logTag,
            '收到无法解析的 beacon（来自 ${packet.address.address}）：$error',
          );
          return;
        }
        if (decoded == null) {
          logger.debug(logTag, '忽略非对象 beacon（来自 ${packet.address.address}）');
          return;
        }
        final beacon = LanBeaconInfo.tryParse(decoded, packet.address.address);
        if (beacon == null) {
          logger.info(
            logTag,
            '忽略不兼容 beacon：来自=${packet.address.address} '
            'v=${decoded['v']} device=${decoded['device']} port=${decoded['port']}',
          );
          return;
        }
        _lastPacketTerminalId = beacon.terminalId;
        final now = DateTime.now();
        final lastLogged = _loggedTerminals[beacon.terminalId];
        final firstSeen =
            lastLogged == null ||
            now.difference(lastLogged) > const Duration(seconds: 60);
        if (firstSeen) {
          _loggedTerminals[beacon.terminalId] = now;
          logger.info(
            logTag,
            '收到 beacon：device=${beacon.terminalId} name=${beacon.name} '
            '来源=${beacon.address} 直连端口=${beacon.port}',
          );
        } else {
          logger.debug(
            logTag,
            'beacon 刷新：device=${beacon.terminalId} 来源=${beacon.address}',
          );
        }
        onBeacon?.call(beacon);
      },
      onError: (Object error) {
        _lastError = 'beacon 监听异常：$error';
        logger.warn(logTag, _lastError, error: error);
      },
      onDone: () {
        _socket = null;
        logger.warn(logTag, 'beacon 监听已结束');
      },
      cancelOnError: false,
    );
    logger.info(
      logTag,
      'beacon 监听已启动（$kLanBeaconGroup:$kLanBeaconPort，'
      '本机地址=${_localAddresses.join('、')}）',
    );
  }

  Future<void> stop() async {
    await _subscription?.cancel();
    _subscription = null;
    final socket = _socket;
    _socket = null;
    socket?.close();
  }
}

Future<List<String>> _localIPv4Addresses() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    return <String>[
      for (final interface in interfaces)
        for (final address in interface.addresses)
          '${interface.name}:${address.address}',
    ];
  } on Object {
    return const <String>[];
  }
}

/// daemon 侧直连 ws 服务端：票据门禁 + 单活跃对端 + ping/pong。
///
/// 新对端握手成功会顶替旧对端（主终端重启重连的场景）；票据无效直接断开。
class LanDirectServer {
  LanDirectServer({
    required this.validateTicket,
    required this.onFrame,
    this.port = kLanDirectDefaultPort,
    this.logger = const NoopChatLogger(),
    this.logTag = 'Lan',
    this.handshakeTimeout = const Duration(seconds: 10),
  });

  /// 校验 (ticket, terminalId)；返回 false 时立即断开对端。
  final bool Function(String ticket, String terminalId) validateTicket;

  /// 收到对端一帧（ping/pong 已在内部处理，不回调）。
  final void Function(Map<String, dynamic> frame) onFrame;

  final int port;
  final ChatLogger logger;
  final String logTag;
  final Duration handshakeTimeout;

  HttpServer? _server;
  WebSocket? _peer;

  bool get hasPeer => _peer != null && _peer!.readyState == WebSocket.open;

  /// ws 服务端是否已监听（绑定失败时为 false）。
  bool get isServing => _server != null;

  /// 本机实际监听地址（用于日志与自检）。
  int? get boundPort => _server?.port;

  Future<void> start() async {
    if (_server != null) {
      return;
    }
    final HttpServer server;
    try {
      server = await HttpServer.bind(
        InternetAddress.anyIPv4,
        port,
        shared: true,
      );
    } catch (error, stackTrace) {
      logger.warn(
        logTag,
        '直连端口 $port 绑定失败：$error',
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }
    _server = server;
    logger.info(logTag, '直连服务端已监听 :${server.port}');
    server.listen((request) {
      if (request.uri.path != '/lan' ||
          WebSocketTransformer.isUpgradeRequest(request) == false) {
        request.response.statusCode = HttpStatus.badRequest;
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
    } catch (error) {
      logger.warn(logTag, 'ws 升级失败：$error');
      return;
    }
    // ws 流只能订阅一次：握手与开放阶段共用同一订阅，用阶段开关切换。
    var authed = false;
    var handshakeSettled = false;
    final firstFrame = Completer<Map<String, dynamic>?>();
    socket.listen(
      (raw) {
        if (!handshakeSettled) {
          if (raw is String && !firstFrame.isCompleted) {
            try {
              final value = jsonDecode(raw);
              firstFrame.complete(
                value is Map ? Map<String, dynamic>.from(value) : null,
              );
            } catch (_) {
              // 非 JSON 首帧继续等，超时统一处理。
            }
          }
          return;
        }
        if (!authed || raw is! String) {
          return;
        }
        Map<String, dynamic>? frame;
        try {
          final value = jsonDecode(raw);
          frame = value is Map ? Map<String, dynamic>.from(value) : null;
        } catch (_) {
          return;
        }
        final type = frame?['type'];
        if (type == 'ping') {
          unawaited(_send(socket, const <String, dynamic>{'type': 'pong'}));
          return;
        }
        if (frame != null) {
          onFrame(frame);
        }
      },
      onDone: () {
        handshakeSettled = true;
        if (!firstFrame.isCompleted) {
          firstFrame.complete(null);
        }
        if (identical(_peer, socket)) {
          _peer = null;
          logger.info(logTag, '对端连接已断开');
        }
      },
    );
    // 握手门禁：超时或票据无效即断开。
    Map<String, dynamic>? auth;
    try {
      auth = await firstFrame.future.timeout(handshakeTimeout);
    } on TimeoutException {
      logger.info(logTag, '对端握手超时，断开');
      handshakeSettled = true;
      unawaited(_closeQuietly(socket));
      return;
    }
    handshakeSettled = true;
    final ticket = auth?['ticket'];
    final terminalId = auth?['terminalId'];
    if (ticket is! String ||
        ticket.isEmpty ||
        terminalId is! String ||
        terminalId.isEmpty ||
        !validateTicket(ticket, terminalId)) {
      logger.warn(logTag, '对端票据无效，断开（terminalId=$terminalId）');
      unawaited(socket.close(4003, 'invalid ticket'));
      return;
    }
    // 单活跃对端：新对端顶替旧的。
    final previous = _peer;
    _peer = socket;
    authed = true;
    if (previous != null && previous != socket) {
      logger.info(logTag, '新对端接入，顶替旧连接');
      unawaited(_closeQuietly(previous));
    }
    logger.info(logTag, '对端已接入（terminalId=$terminalId）');
    unawaited(
      _send(socket, const <String, dynamic>{'type': kLanDirectReadyFrame}),
    );
  }

  /// 向对端发一帧；未握手 / 已断开时静默丢弃。
  void send(Map<String, dynamic> frame) {
    final peer = _peer;
    if (peer == null) {
      return;
    }
    unawaited(_send(peer, frame));
  }

  Future<void> _send(WebSocket socket, Map<String, dynamic> frame) async {
    try {
      socket.add(jsonEncode(frame));
    } catch (error) {
      logger.debug(logTag, '发送帧失败：$error');
    }
  }

  Future<void> stop() async {
    final peer = _peer;
    _peer = null;
    if (peer != null) {
      unawaited(_closeQuietly(peer));
    }
    final server = _server;
    _server = null;
    await server?.close(force: true);
    logger.info(logTag, '直连服务端已停止');
  }

  Future<void> _closeQuietly(WebSocket socket) async {
    try {
      await socket.close();
    } catch (_) {}
  }
}

/// 主终端侧直连通道：单次建连、票据握手、ping/pong 保活。
///
/// 不自带重连循环——断开后由协调器决定（重新要票据或回落云端）。
class LanDirectChannel {
  LanDirectChannel({
    required this.logger,
    this.logTag = 'Lan',
    this.pingInterval = const Duration(seconds: 20),
    this.pongSilenceTimeout = const Duration(seconds: 60),
  });

  final ChatLogger logger;
  final String logTag;
  final Duration pingInterval;
  final Duration pongSilenceTimeout;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  Timer? _ping;
  DateTime _lastPongAt = DateTime.now();
  bool _closedByUs = false;

  bool get isOpen => _socket != null && _socket!.readyState == WebSocket.open;

  /// 建连并完成票据握手；成功返回 true。
  ///
  /// [onFrame] 收到对端业务帧（ping/pong 内部消化）；[onClosed] 在连接断开时
  /// 回调一次（主动 [close] 不会触发）。
  Future<bool> connect({
    required String host,
    required int port,
    required String ticket,
    required String terminalId,
    required void Function(Map<String, dynamic> frame) onFrame,
    void Function(String reason)? onClosed,
    Duration handshakeTimeout = const Duration(seconds: 8),
  }) async {
    if (_socket != null) {
      await close();
    }
    final WebSocket socket;
    try {
      socket = await WebSocket.connect('ws://$host:$port/lan')
          .timeout(handshakeTimeout);
    } catch (error, stackTrace) {
      logger.warn(
        logTag,
        '直连 $host:$port 失败：$error',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
    _socket = socket;
    _lastPongAt = DateTime.now();
    _closedByUs = false;
    try {
      socket.add(
        jsonEncode(<String, dynamic>{
          'type': kLanDirectAuthFrame,
          'ticket': ticket,
          'terminalId': terminalId,
        }),
      );
    } catch (error) {
      logger.warn(logTag, '发送握手帧失败：$error');
      await close();
      return false;
    }
    final ready = Completer<bool>();
    // ws 流只能订阅一次：握手与开放阶段共用同一订阅，用阶段开关切换。
    var handshakeSettled = false;
    _subscription = socket.listen(
      (raw) {
        if (!handshakeSettled) {
          if (raw is! String || ready.isCompleted) {
            return;
          }
          Map<String, dynamic>? frame;
          try {
            final value = jsonDecode(raw);
            frame = value is Map ? Map<String, dynamic>.from(value) : null;
          } catch (_) {
            return;
          }
          final type = frame?['type'];
          if (type == kLanDirectReadyFrame) {
            ready.complete(true);
          } else if (type == 'error') {
            logger.warn(logTag, '直连被拒：${frame?['message'] ?? ''}');
            ready.complete(false);
          }
          return;
        }
        if (raw is! String) {
          return;
        }
        Map<String, dynamic>? frame;
        try {
          final value = jsonDecode(raw);
          frame = value is Map ? Map<String, dynamic>.from(value) : null;
        } catch (_) {
          return;
        }
        if (frame?['type'] == 'pong') {
          _lastPongAt = DateTime.now();
          return;
        }
        if (frame != null) {
          onFrame(frame);
        }
      },
      onError: (Object error) {
        if (!ready.isCompleted) {
          ready.complete(false);
        }
        logger.warn(logTag, '直连异常：$error');
      },
      onDone: () {
        handshakeSettled = true;
        if (!ready.isCompleted) {
          ready.complete(false);
        }
        _ping?.cancel();
        _ping = null;
        _socket = null;
        if (!_closedByUs) {
          logger.info(logTag, '直连已断开');
          onClosed?.call('closed');
        }
      },
      cancelOnError: false,
    );
    bool ok;
    try {
      ok = await ready.future.timeout(handshakeTimeout);
    } on TimeoutException {
      ok = false;
    }
    if (!ok) {
      handshakeSettled = true;
      await _subscription?.cancel();
      _subscription = null;
      _socket = null;
      unawaited(_closeSocket(socket));
      return false;
    }
    logger.info(logTag, '直连已建立 $host:$port');
    // 握手完成：同一订阅切换到开放阶段（ping 保活 + 帧转发）。
    handshakeSettled = true;
    _ping?.cancel();
    _ping = Timer.periodic(pingInterval, (_) {
      final current = _socket;
      if (current == null) {
        return;
      }
      if (DateTime.now().difference(_lastPongAt) > pongSilenceTimeout) {
        logger.warn(logTag, 'pong 静默超时，关闭直连');
        unawaited(close());
        onClosed?.call('pong silence');
        return;
      }
      try {
        current.add(jsonEncode(const <String, dynamic>{'type': 'ping'}));
      } catch (_) {}
    });
    return true;
  }

  /// 发一帧到对端；未连接时静默丢弃。
  void send(Map<String, dynamic> frame) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) {
      return;
    }
    try {
      socket.add(jsonEncode(frame));
    } catch (error) {
      logger.debug(logTag, '直连发送失败：$error');
    }
  }

  Future<void> close() async {
    _closedByUs = true;
    _ping?.cancel();
    _ping = null;
    await _subscription?.cancel();
    _subscription = null;
    final socket = _socket;
    _socket = null;
    await _closeSocket(socket);
  }

  Future<void> _closeSocket(WebSocket? socket) async {
    if (socket == null) {
      return;
    }
    try {
      await socket.close();
    } catch (_) {}
  }
}
