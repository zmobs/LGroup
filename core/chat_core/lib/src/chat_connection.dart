import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'chat_logger.dart';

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
  });

  /// 默认策略：25s 心跳、75s pong 静默、1s 起指数退避、上限 30s。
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
    this.logger = const NoopChatLogger(),
    this.logTag = 'Conn',
    this.policy = ChatConnectionPolicy.standard,
    ChatSocketOpener? openSocket,
  }) : _openSocket = openSocket ?? WebSocket.connect;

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

  final ChatLogger logger;

  /// 日志 tag（主终端 `Chat`，daemon `WS`）。
  final String logTag;

  final ChatConnectionPolicy policy;

  final ChatSocketOpener _openSocket;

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

  /// 收到服务端 `ready`：清零重连退避计数。
  void markReady() {
    _attempt = 0;
  }

  /// 发送一帧；未连接时静默丢弃。
  void send(Map<String, dynamic> frame) {
    final socket = _socket;
    if (socket == null) {
      return;
    }
    _sendOn(socket, frame);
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
      onConnecting?.call();
      WebSocket socket;
      try {
        socket = await _openSocket(url);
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
        onConnectFailed?.call(error);
        _settleFirstAttempt();
        await _waitBeforeRetry();
        continue;
      }
      if (_stopped || _disposed) {
        await _closeQuietly(socket);
        break;
      }
      _socket = socket;
      final closed = Completer<ChatConnectionClosed>();
      _closed = closed;
      _subscription = socket.listen(
        _handleRaw,
        onError: (Object error) {
          logger.warn(logTag, '连接异常：$error', error: error);
          onSocketError?.call(error);
        },
        onDone: () => _completeClosed(socket),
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
        onConnectFailed?.call(StateError('握手帧准备失败'));
        _settleFirstAttempt();
        await _waitBeforeRetry();
        continue;
      }
      _lastPongAt = DateTime.now();
      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(policy.pingInterval, (_) => _heartbeatTick());
      _sendOn(socket, auth);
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
      await _waitBeforeRetry();
    }
    _settleFirstAttempt();
    _heartbeat?.cancel();
    _heartbeat = null;
    _subscription = null;
    _socket = null;
    _completeClosed();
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
    final delay = _reconnectImmediately
        ? Duration.zero
        : policy.delayForAttempt(_attempt++);
    _reconnectImmediately = false;
    logger.warn(logTag, '连接断开，${delay.inSeconds}s 后重连');
    if (delay <= Duration.zero) {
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
  }

  void _handleRaw(Object? raw) {
    if (raw is! String) {
      return;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map) {
      return;
    }
    final frame = Map<String, dynamic>.from(decoded);
    if (frame['type'] == 'pong') {
      _lastPongAt = DateTime.now();
    }
    // 先镜像再交给宿主：保证合并聊天的会话不会因为宿主分支漏转发而收不到帧。
    onFrameMirror?.call(frame);
    onFrame(frame);
  }

  void _sendOn(WebSocket socket, Map<String, dynamic> frame) {
    try {
      // 必须显式 jsonEncode：dart:io WebSocket.add 对 Map 不会按 JSON 文本帧
      // 发送，服务端收到无效帧会直接断开（1006）。
      socket.add(jsonEncode(frame));
    } catch (error, stackTrace) {
      logger.warn(logTag, '发送帧失败：$error', error: error, stackTrace: stackTrace);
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
