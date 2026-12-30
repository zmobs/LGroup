import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'chat_logger.dart';

/// 连接失败的错误类别，供宿主区分「DNS 解析坏了」与「网络/服务端不通」。
///
/// 睡眠唤醒后路由器 DNS 只返回 IPv6 或缺 A 记录时，Dart 的 `getaddrinfo`
/// 会抛 `Failed host lookup`（errno 8 / EAI_AGAIN），此时单纯重试 WebSocket
/// 永远撞同一堵墙；只有把它单独识别出来，才能做 DNS 探活与针对性提示。
enum ChatConnectionErrorKind { dns, network, auth, server, unknown }

/// 把底层建连异常归类。
///
/// 只做字符串 / 类型特征匹配，不依赖具体平台：macOS 报
/// `Failed host lookup ... errno = 8`，Linux / Android 报
/// `Name or service not known` 或 `EAI_AGAIN`，都能命中 `dns`。
ChatConnectionErrorKind classifyChatConnectionError(Object error) {
  final text = '$error'.toLowerCase();
  if (text.contains('failed host lookup') ||
      text.contains('name or service not known') ||
      text.contains('nodename nor servname') ||
      text.contains('eai_again') ||
      text.contains('eai_noname') ||
      text.contains('errno = 8') ||
      text.contains('getaddrinfo')) {
    return ChatConnectionErrorKind.dns;
  }
  if (error is TimeoutException ||
      error is SocketException ||
      text.contains('connection refused') ||
      text.contains('network is unreachable') ||
      text.contains('connection reset') ||
      text.contains('connection timed out') ||
      text.contains('timeout') ||
      text.contains('handshakeexception') ||
      text.contains('certificate') ||
      text.contains('tls') ||
      text.contains('websocket')) {
    return ChatConnectionErrorKind.network;
  }
  return ChatConnectionErrorKind.unknown;
}

/// 面向用户的错误分类提示，供 UI 在 `lastError` 之上给出可操作建议。
String chatConnectionErrorHint(ChatConnectionErrorKind kind) => switch (kind) {
  ChatConnectionErrorKind.dns => 'DNS 解析失败：请检查网络或系统 DNS（睡眠唤醒后路由器 DNS 可能未恢复）',
  ChatConnectionErrorKind.network => '网络不可达：请检查网络、代理或防火墙',
  ChatConnectionErrorKind.auth => '凭据或认证失败：请重新配对',
  ChatConnectionErrorKind.server => '服务端暂时不可用，请稍后重试',
  ChatConnectionErrorKind.unknown => '连接异常，请检查网络后重试',
};

/// 云端连接策略：心跳、半死判定与重连退避的唯一参数来源。
///
/// 主终端 `ChatSession` 与无头 daemon `AgentWsClient` 共用这一份。以前两处各自
/// 硬编码（数值恰好相同：25s 心跳、3 个周期无 pong 判定半死、1s 起翻倍上限
/// 30s），改一边不会带动另一边——漂移了就会出现「主终端掉线、分身正常」。
class ChatConnectionPolicy {
  const ChatConnectionPolicy({
    this.pingInterval = const Duration(seconds: 25),
    this.pongSilenceTimeout = const Duration(seconds: 75),
    this.reconnectBase = const Duration(seconds: 1),
    this.reconnectMax = const Duration(seconds: 30),
    this.dnsProbeInterval = const Duration(seconds: 5),
    this.connectTimeout = const Duration(seconds: 15),
  });

  /// 默认策略：25s 心跳、75s pong 静默、1s 起指数退避、上限 30s、15s 建连超时。
  static const ChatConnectionPolicy standard = ChatConnectionPolicy();

  /// 心跳发送间隔；也是 `ping` 帧的唯一节奏。
  final Duration pingInterval;

  /// 连续这么久没收到 `pong` 即判定连接半死（DNS 污染 / NAT 黑洞），
  /// 主动断开走重连，避免一条「看起来还开着」的 socket 继续代表本机在线。
  final Duration pongSilenceTimeout;

  /// 重连退避基数：第 0 次等待 [reconnectBase]，之后逐次翻倍。
  final Duration reconnectBase;

  /// 重连退避上限。
  final Duration reconnectMax;

  /// 退避期间 DNS 探活间隔：一旦解析恢复就立刻重连，不必等满退避。
  final Duration dnsProbeInterval;

  /// 单次建连 + TLS/WebSocket 升级的总时限。
  ///
  /// TCP 已建立但握手被网络中途丢弃时，`WebSocket.connect` 不会自己返回；
  /// 没有这道超时，重连循环会永久停在 connecting，既不报错也不再重试。
  final Duration connectTimeout;

  /// 第 [attempt] 次重连（从 0 起）前的等待：base、2×base、4×base… 不超过 max。
  Duration delayForAttempt(int attempt) {
    var milliseconds = reconnectBase.inMilliseconds;
    if (milliseconds < 0) {
      milliseconds = 0;
    }
    for (
      var i = 0;
      i < attempt && milliseconds < reconnectMax.inMilliseconds;
      i++
    ) {
      milliseconds *= 2;
    }
    if (milliseconds > reconnectMax.inMilliseconds) {
      milliseconds = reconnectMax.inMilliseconds;
    }
    return Duration(milliseconds: milliseconds);
  }
}

/// 一次连接尝试的结果：socket 关闭时的服务端原因（close code / reason）。
class ChatConnectionClosed {
  const ChatConnectionClosed({this.code, this.reason});

  /// WebSocket close code；null 表示底层没给出（例如直接断开）。
  final int? code;

  /// WebSocket close reason；空串表示没有。
  final String? reason;

  @override
  String toString() => 'code=$code reason=${reason ?? ''}';
}

/// 打开 WebSocket 的函数；测试注入假实现，生产固定 `WebSocket.connect`。
typedef ChatSocketOpener = Future<WebSocket> Function(String url);

/// 云端 WebSocket 的唯一连接实现：建连、握手帧发送、心跳、半死判定、重连退避。
///
/// 谁在用：
/// - `ChatSession`（主终端聊天 / 共享聊天室）在没有外部 `transport` 时用它；
/// - 无头 daemon 的 `AgentWsClient` 用它承载 `agent`（+ `chat` 合并）连接；
/// - `relay`（stdio MCP）复用同一实现做只读旁路连接。
///
/// 它拥有 socket 与重连循环，同一实例同一时刻只有一条 socket；但不管帧的语义：
/// 握手帧由 [buildAuth] 现算，收帧交给 [onFrame]，状态命名由各宿主的回调映射。
/// 合并连接的 `ChatSession` 走 `ChatSocketTransport` 时根本不会创建它。
class ChatConnection {
  ChatConnection({
    required this.resolveUrl,
    required this.buildAuth,
    required this.onFrame,
    this.onFrameMirror,
    this.onConnecting,
    this.onConnectFailed,
    this.onSocketError,
    this.onPongSilenceTimeout,
    this.onClosed,
    this.onNoEndpoint,
    this.onErrorClassified,
    this.onDnsFailure,
    this.logger = const NoopChatLogger(),
    this.logTag = 'Conn',
    this.policy = ChatConnectionPolicy.standard,
    ChatSocketOpener? openSocket,
    Future<bool> Function(String host)? dnsProbe,
  }) : _openSocket = openSocket,
       _dnsProbe = dnsProbe ?? _defaultDnsProbe;

  /// 每次尝试前解析目标地址（允许每次重连重新读凭据 / 配置）。
  ///
  /// 返回 null 或空串表示「没有可用的连接端点」（例如本机还没申领凭据）：
  /// 结束循环、不重连，并回调 [onNoEndpoint]。
  final Future<String?> Function() resolveUrl;

  /// 连接建立后现算握手帧（主机名 / 应用状态 / 凭据都可能变化）。
  ///
  /// 抛异常或返回 null 视为本次握手失败：关掉这条 socket，走退避重试。
  final Future<Map<String, dynamic>?> Function() buildAuth;

  /// 收到一帧合法 JSON 对象帧。
  ///
  /// `pong` 已在内部更新静默计时，仍原样转发，宿主可自行打日志或忽略。
  final void Function(Map<String, dynamic> frame) onFrame;

  /// 第二个帧消费者（合并聊天用）。
  ///
  /// socket 只有 [ChatConnection] 一处入口，所有解码后的帧都会先镜像给这里，
  /// 再由宿主按自己的语义处理。daemon 的 `agent+chat` 合并连接靠它把
  /// `ready` / `message` / 成员与主题帧同步给 [ChatSession]，避免宿主在
  /// `_onData` 里手写转发时漏掉某一类帧（漏掉后表现为「UI 显示已连接，
  /// 但收发都没有」）。
  final void Function(Map<String, dynamic> frame)? onFrameMirror;

  /// 开始一次连接尝试（`connecting`）。
  final void Function()? onConnecting;

  /// socket 建立失败（DNS / 证书 / 连接被拒），随后会按退避重试。
  final void Function(Object error)? onConnectFailed;

  /// 已建立连接上的流错误；连接可能仍会走到 close。
  final void Function(Object error)? onSocketError;

  /// pong 静默超时：即将主动断开并重连（宿主可先把状态写成「正在重连」）。
  final void Function()? onPongSilenceTimeout;

  /// 连接被关闭（主动 [stop] 不会触发）；随后会按退避重试。
  final void Function(ChatConnectionClosed info)? onClosed;

  /// 没有可用端点，循环结束且不再重试。
  final void Function()? onNoEndpoint;

  /// 每次建连失败后回调错误类别，供宿主把真实原因（如 DNS 故障）上报到状态/UI。
  final void Function(ChatConnectionErrorKind kind, Object error)?
  onErrorClassified;

  /// 连续 DNS 解析失败时回调，宿主可据此尝试刷新本机 DNS 缓存（如 macOS 的
  /// `dscacheutil -flushcache`），无需等系统缓存自然过期。
  final void Function(Object error)? onDnsFailure;

  final ChatLogger logger;

  /// 日志 tag（主终端 `Chat`，daemon `WS`）。
  final String logTag;

  final ChatConnectionPolicy policy;

  /// 测试注入的建连实现；为空时走带超时与可强制中止的默认实现。
  final ChatSocketOpener? _openSocket;
  final Future<bool> Function(String host) _dnsProbe;

  ChatConnectionErrorKind? _lastFailureKind;
  String? _lastUrl;
  int _dnsFailures = 0;
  Timer? _dnsProbeTimer;
  bool _dnsProbing = false;

  bool _disposed = false;
  bool _stopped = true;
  bool _active = false;
  Completer<void>? _done;
  Completer<void>? _firstAttempt;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  Completer<ChatConnectionClosed>? _closed;
  Timer? _heartbeat;
  DateTime _lastPongAt = DateTime.now();
  Completer<void>? _backoffWake;
  bool _reconnectImmediately = false;
  int _attempt = 0;

  /// socket 当前是否打开（不代表已收到 `ready`）。
  bool get isOpen => _socket != null;

  /// 重连循环是否在运行（连接中 / 已连接 / 退避等待中都算）。
  bool get isActive => _active;

  /// 已请求停止（循环可能还在做完手上的收尾）。
  bool get isStopped => _stopped;

  /// 启动循环并等待其结束；已在运行时返回同一个 Future。
  ///
  /// [stop] 之后循环可能还剩一两个 microtask 才收尾；此时再 [run] 会等旧循环
  /// 完全退出后重新开始，避免「刚 stop 就 start」把新的启动吞掉。
  Future<void> run() {
    if (_disposed) {
      return Future<void>.value();
    }
    final existing = _done;
    if (existing != null) {
      if (!_stopped) {
        return existing.future;
      }
      return existing.future.then((_) {
        if (_disposed) {
          return Future<void>.value();
        }
        return run();
      });
    }
    final done = Completer<void>();
    final first = Completer<void>();
    _done = done;
    _firstAttempt = first;
    _active = true;
    _stopped = false;
    _reconnectImmediately = false;
    unawaited(
      _loop()
          .catchError((Object error, StackTrace stackTrace) {
            logger.error(
              logTag,
              '连接循环异常退出：$error',
              error: error,
              stackTrace: stackTrace,
            );
          })
          .whenComplete(() {
            _active = false;
            _settleFirstAttempt();
            if (identical(_done, done)) {
              _done = null;
            }
            if (identical(_firstAttempt, first)) {
              _firstAttempt = null;
            }
            if (!done.isCompleted) {
              done.complete();
            }
          }),
    );
    return done.future;
  }

  /// 启动循环并等待首次尝试有结果：连上并发出握手帧 / 建连失败 / 无端点 /
  /// 被停止。用于 `ChatSession.connect`——旧实现也是等首连结果后返回，
  /// 调用方 `await connect()` 后再看状态不会早于首次尝试。
  Future<void> start() {
    if (_disposed) {
      return Future<void>.value();
    }
    final existing = _done;
    if (existing != null) {
      if (_stopped) {
        // 上一轮已 stop、循环还在收尾：等它完全退出后重新启动。
        return existing.future.then((_) => start());
      }
      final first = _firstAttempt;
      return first == null ? Future<void>.value() : first.future;
    }
    unawaited(run());
    final first = _firstAttempt;
    if (first == null) {
      return Future<void>.value();
    }
    return first.future;
  }

  /// 停止循环并关闭当前 socket；不会触发 [onClosed]。
  ///
  /// 不等待进行中的建连操作完成（DNS / TCP 握手可能挂很久）：那些操作返回后
  /// 循环看到 `_stopped` 会自行退出，[run] 的 Future 随之完成。
  Future<void> stop() async {
    _stopped = true;
    _reconnectImmediately = false;
    _cancelDnsProbe();
    final wake = _backoffWake;
    _backoffWake = null;
    if (wake != null && !wake.isCompleted) {
      wake.complete();
    }
    _settleFirstAttempt();
    await _teardownSocket();
  }

  /// 释放：之后 [run] / [start] 都不再工作。
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    unawaited(stop());
  }

  /// 立即重连：跳过本次退避等待并关掉当前 socket。
  ///
  /// [code] / [reason] 透传给 WebSocket close（凭据轮换用 4001 让服务端区分原因）；
  /// 没有打开的 socket（正在退避等待或建连中）时只打断等待、立刻进入下一次尝试。
  void reconnectNow({int? code, String? reason}) {
    if (_disposed || _stopped) {
      return;
    }
    _reconnectImmediately = true;
    final socket = _socket;
    if (socket != null) {
      unawaited(_closeSocket(socket, code: code, reason: reason));
    }
    final wake = _backoffWake;
    _backoffWake = null;
    if (wake != null && !wake.isCompleted) {
      wake.complete();
    }
  }

  /// 收到服务端 `ready`：清零重连退避计数与 DNS 故障记录。
  void markReady() {
    _attempt = 0;
    _lastFailureKind = null;
    _dnsFailures = 0;
    _cancelDnsProbe();
  }

  /// 系统网络变更 / 睡眠唤醒时由宿主调用：打断退避等待，立刻重探一次。
  ///
  /// 已连着 socket 时不主动断开（连接可能仍然可用，交给心跳判定半死），
  /// 除非 [forceReconnect] 为 true。这样唤醒后即使退避已到 30s，也能在
  /// DNS 恢复的第一时间重新建连，而不是干等下一次退避到期。
  void notifyNetworkChanged({bool forceReconnect = false}) {
    if (_disposed || _stopped) {
      return;
    }
    logger.info(logTag, '网络/唤醒事件，提前检查连接');
    if (_socket == null) {
      _reconnectImmediately = true;
      final wake = _backoffWake;
      _backoffWake = null;
      if (wake != null && !wake.isCompleted) {
        wake.complete();
      }
    } else if (forceReconnect) {
      reconnectNow();
    }
  }

  /// 记录一次失败并回调分类；DNS 失败额外触发宿主的自愈钩子。
  void _recordFailure(Object error) {
    final kind = classifyChatConnectionError(error);
    _lastFailureKind = kind;
    if (kind == ChatConnectionErrorKind.dns) {
      _dnsFailures++;
      logger.warn(logTag, 'DNS 解析失败（连续 $_dnsFailures 次）：$error');
      onDnsFailure?.call(error);
    } else {
      _dnsFailures = 0;
    }
    onErrorClassified?.call(kind, error);
  }

  /// 退避期间按固定节奏探一次 IPv4 A 记录；一旦恢复立刻唤醒重连。
  void _startDnsProbe(String? url) {
    final host = _hostOf(url);
    if (host == null) {
      return;
    }
    _cancelDnsProbe();
    final interval = policy.dnsProbeInterval;
    if (interval <= Duration.zero) {
      return;
    }
    _dnsProbeTimer = Timer.periodic(
      interval,
      (_) => unawaited(_probeDns(host)),
    );
  }

  void _cancelDnsProbe() {
    _dnsProbeTimer?.cancel();
    _dnsProbeTimer = null;
  }

  Future<void> _probeDns(String host) async {
    if (_dnsProbing || _stopped || _disposed) {
      return;
    }
    if (_lastFailureKind != ChatConnectionErrorKind.dns) {
      _cancelDnsProbe();
      return;
    }
    _dnsProbing = true;
    try {
      final ok = await _dnsProbe(host)
          .timeout(const Duration(seconds: 2), onTimeout: () => false);
      if (!ok || _stopped || _disposed) {
        return;
      }
      if (_lastFailureKind != ChatConnectionErrorKind.dns) {
        return;
      }
      logger.info(logTag, 'DNS 解析已恢复（$host），提前重连');
      _cancelDnsProbe();
      _reconnectImmediately = true;
      final wake = _backoffWake;
      _backoffWake = null;
      if (wake != null && !wake.isCompleted) {
        wake.complete();
      }
    } catch (_) {
      // 探活失败保持退避，下一个周期继续。
    } finally {
      _dnsProbing = false;
    }
  }

  /// 默认按 IPv4 A 记录探活：睡眠唤醒后路由器常只留下 IPv6 记录，此时
  /// WebSocket 仍连不上，不能把「有 IPv6」误判成 DNS 已恢复。
  static Future<bool> _defaultDnsProbe(String host) async {
    if (InternetAddress.tryParse(host) != null) {
      return true;
    }
    try {
      final addresses = await InternetAddress.lookup(
        host,
        type: InternetAddressType.IPv4,
      );
      return addresses.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static String? _hostOf(String? url) {
    if (url == null || url.isEmpty) {
      return null;
    }
    final uri = Uri.tryParse(url);
    final host = uri?.host;
    return host == null || host.isEmpty ? null : host;
  }

  /// 发送一帧；返回是否已交给 socket（未连接时返回 false，由调用方标记失败）。
  bool send(Map<String, dynamic> frame) {
    final socket = _socket;
    if (socket == null) {
      return false;
    }
    return _sendOn(socket, frame);
  }

  Future<void> _loop() async {
    while (!_stopped && !_disposed) {
      final String? url;
      try {
        url = await resolveUrl();
      } catch (error, stackTrace) {
        logger.warn(
          logTag,
          '读取连接地址失败：$error',
          error: error,
          stackTrace: stackTrace,
        );
        if (_stopped || _disposed) {
          break;
        }
        _recordFailure(error);
        onConnectFailed?.call(error);
        _settleFirstAttempt();
        await _waitBeforeRetry();
        continue;
      }
      if (_stopped || _disposed) {
        break;
      }
      if (url == null || url.isEmpty) {
        _stopped = true;
        onNoEndpoint?.call();
        _settleFirstAttempt();
        break;
      }
      _lastUrl = url;
      onConnecting?.call();
      WebSocket socket;
      try {
        socket = await _openSocketWithTimeout(url);
      } catch (error, stackTrace) {
        logger.warn(
          logTag,
          '连接 $url 失败：$error',
          error: error,
          stackTrace: stackTrace,
        );
        if (_stopped || _disposed) {
          break;
        }
        _recordFailure(error);
        onConnectFailed?.call(error);
        _settleFirstAttempt();
        await _waitBeforeRetry();
        continue;
      }
      if (_stopped || _disposed) {
        await _closeQuietly(socket);
        break;
      }
      // 建连成功即清 DNS 故障标记：后续若再断，按新错误重新分类。
      _lastFailureKind = null;
      _dnsFailures = 0;
      _cancelDnsProbe();
      _socket = socket;
      final closed = Completer<ChatConnectionClosed>();
      _closed = closed;
      _subscription = socket.listen(
        _handleRaw,
        onError: (Object error) {
          logger.warn(logTag, '连接异常：$error', error: error);
          onSocketError?.call(error);
        },
        onDone: () {
          logger.info(
            logTag,
            '连接已关闭 code=${socket.closeCode} reason=${socket.closeReason}',
          );
          _completeClosed(socket);
        },
        cancelOnError: false,
      );
      Map<String, dynamic>? auth;
      try {
        auth = await buildAuth();
      } catch (error, stackTrace) {
        logger.warn(
          logTag,
          '准备握手帧失败：$error',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (_stopped || _disposed) {
        await _teardownSocket();
        break;
      }
      if (auth == null) {
        await _teardownSocket();
        final authError = StateError('握手帧准备失败');
        _recordFailure(authError);
        onConnectFailed?.call(authError);
        _settleFirstAttempt();
        await _waitBeforeRetry();
        continue;
      }
      _lastPongAt = DateTime.now();
      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(policy.pingInterval, (_) => _heartbeatTick());
      _sendOn(socket, auth);
      logger.info(
        logTag,
        '已发送 auth 握手帧：terminalId=${auth['terminalId']} room=${auth['room']} role=${auth['role']} roles=${auth['roles']} hasDevice=${auth['device'] != null} projects=${(auth['projects'] as List<dynamic>?)?.length ?? 0}',
      );
      logger.info(logTag, '已连接 $url，等待 ready');
      _settleFirstAttempt();
      final info = await closed.future;
      _heartbeat?.cancel();
      _heartbeat = null;
      _subscription = null;
      if (identical(_socket, socket)) {
        _socket = null;
      }
      if (identical(_closed, closed)) {
        _closed = null;
      }
      if (_stopped || _disposed) {
        break;
      }
      onClosed?.call(info);
      // 宿主可能在 onClosed 里把不可恢复的错误（如 1008 被移出）判成终态并 stop。
      if (_stopped || _disposed) {
        break;
      }
      await _waitBeforeRetry();
    }
    _settleFirstAttempt();
    _cancelDnsProbe();
    _heartbeat?.cancel();
    _heartbeat = null;
    _subscription = null;
    _socket = null;
    _completeClosed();
  }

  /// 在 [ChatConnectionPolicy.connectTimeout] 内完成 TCP / TLS / WS 升级。
  ///
  /// 默认实现带一个独立 [HttpClient]：超时或异常时 `close(force: true)`
  /// 强制中止半开连接，避免只完成 TCP、握手卡死的 socket 永远占着连接槽。
  Future<WebSocket> _openSocketWithTimeout(String url) async {
    final timeout = policy.connectTimeout;
    final opener = _openSocket;
    if (opener != null) {
      return opener(url).timeout(
        timeout,
        onTimeout: () =>
            throw TimeoutException('WebSocket 建连/握手超时：$url', timeout),
      );
    }
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final socket = await WebSocket.connect(url, customClient: client).timeout(
        timeout,
        onTimeout: () {
          client.close(force: true);
          return throw TimeoutException('WebSocket 建连/握手超时：$url', timeout);
        },
      );
      client.close();
      return socket;
    } catch (_) {
      client.close(force: true);
      rethrow;
    }
  }

  void _settleFirstAttempt() {
    final first = _firstAttempt;
    if (first != null && !first.isCompleted) {
      first.complete();
    }
  }

  void _heartbeatTick() {
    final socket = _socket;
    if (socket == null) {
      return;
    }
    if (DateTime.now().difference(_lastPongAt) > policy.pongSilenceTimeout) {
      logger.warn(logTag, 'pong 静默超时，主动断开并重连');
      _heartbeat?.cancel();
      _heartbeat = null;
      onPongSilenceTimeout?.call();
      unawaited(_closeSocket(socket));
      return;
    }
    _sendOn(socket, const <String, dynamic>{'type': 'ping'});
  }

  Future<void> _waitBeforeRetry() async {
    if (_stopped || _disposed) {
      return;
    }
    _cancelDnsProbe();
    // DNS 故障时在退避期间持续探活：解析一恢复就打断等待，不必等满 30s。
    if (_lastFailureKind == ChatConnectionErrorKind.dns) {
      _startDnsProbe(_lastUrl);
      final host = _hostOf(_lastUrl);
      if (host != null) {
        unawaited(_probeDns(host));
      }
    }
    final delay = _reconnectImmediately
        ? Duration.zero
        : policy.delayForAttempt(_attempt++);
    _reconnectImmediately = false;
    logger.warn(logTag, '连接断开，${delay.inSeconds}s 后重连');
    if (delay <= Duration.zero) {
      _cancelDnsProbe();
      return;
    }
    final wake = Completer<void>();
    _backoffWake = wake;
    await Future.any<void>(<Future<void>>[
      Future<void>.delayed(delay),
      wake.future,
    ]);
    if (identical(_backoffWake, wake)) {
      _backoffWake = null;
    }
    _cancelDnsProbe();
  }

  void _handleRaw(Object? raw) {
    if (raw is! String) {
      return;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      logger.warn(logTag, '收到无法解析的文本帧（${raw.length} 字符）');
      return;
    }
    if (decoded is! Map) {
      logger.warn(logTag, '收到非对象帧（${raw.length} 字符）');
      return;
    }
    final frame = Map<String, dynamic>.from(decoded);
    final type = frame['type'];
    if (type == 'pong') {
      _lastPongAt = DateTime.now();
    } else {
      logger.debug(logTag, '收到帧 type=$type');
    }
    // 先镜像再交给宿主：保证合并聊天的会话不会因为宿主分支漏转发而收不到帧。
    onFrameMirror?.call(frame);
    onFrame(frame);
  }

  bool _sendOn(WebSocket socket, Map<String, dynamic> frame) {
    try {
      // 必须显式 jsonEncode：dart:io WebSocket.add 对 Map 不会按 JSON 文本帧
      // 发送，服务端收到无效帧会直接断开（1006）。
      socket.add(jsonEncode(frame));
      return true;
    } catch (error, stackTrace) {
      logger.warn(logTag, '发送帧失败：$error', error: error, stackTrace: stackTrace);
      return false;
    }
  }

  Future<void> _closeSocket(
    WebSocket socket, {
    int? code,
    String? reason,
  }) async {
    try {
      if (code != null) {
        await socket.close(code, reason ?? '');
      } else {
        await socket.close();
      }
    } catch (error) {
      logger.warn(logTag, '关闭连接失败：$error', error: error);
    }
  }

  Future<void> _closeQuietly(WebSocket socket) async {
    try {
      await socket.close();
    } catch (_) {
      // 已断开时关闭失败不影响退出。
    }
  }

  /// 停掉当前 socket 但不广播 [onClosed]（主动停止 / 握手失败 / 释放）。
  Future<void> _teardownSocket() async {
    _heartbeat?.cancel();
    _heartbeat = null;
    final subscription = _subscription;
    final socket = _socket;
    _subscription = null;
    _socket = null;
    _completeClosed(socket);
    await subscription?.cancel();
    if (socket != null) {
      await _closeQuietly(socket);
    }
  }

  void _completeClosed([WebSocket? socket]) {
    final closed = _closed;
    _closed = null;
    if (closed == null || closed.isCompleted) {
      return;
    }
    final source = socket ?? _socket;
    closed.complete(
      ChatConnectionClosed(
        code: source?.closeCode,
        reason: source?.closeReason,
      ),
    );
  }
}
