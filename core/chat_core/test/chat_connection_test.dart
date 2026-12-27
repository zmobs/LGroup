import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 共享连接实现（[ChatConnection]）的行为测试：重连、退避、半死判定、
/// 立即重连与无端点退出。`ChatSession` 与 `AgentWsClient` 都跑在这一层上。
void main() {
  test(
    'Dart 侧只有 chat_connection.dart 与 lan_direct.dart 直接调用 WebSocket.connect',
    () {
      // 结构门禁：主终端、聊天室、daemon 都必须经 ChatConnection 建连，
      // 不允许再出现第二处「自己开 WebSocket、自己起心跳」的实现。
      // 例外：lan_direct.dart 是局域网直连通道——对等角色（daemon 是服务端、
      // 单次建连、票据握手），不走云端的重连循环语义，见 doc/lan-direct-connect.md。
      final repoRoot = Directory.current.parent.parent;
      final allowed = <String>{
        p.normalize(
          p.join(
            repoRoot.path,
            'core',
            'chat_core',
            'lib',
            'src',
            'chat_connection.dart',
          ),
        ),
        p.normalize(
          p.join(
            repoRoot.path,
            'core',
            'chat_core',
            'lib',
            'src',
            'lan_direct.dart',
          ),
        ),
      };
      final roots = <String>[
        p.join(repoRoot.path, 'desktop', 'lib'),
        p.join(repoRoot.path, '..', 'lg-agent-worker', 'agent', 'lib'),
        p.join(repoRoot.path, 'core', 'chat_core', 'lib'),
      ].where((path) => Directory(path).existsSync());
      final offenders = <String>[];
      for (final root in roots) {
        for (final entity in Directory(root).listSync(recursive: true)) {
          if (entity is! File || !entity.path.endsWith('.dart')) {
            continue;
          }
          if (allowed.contains(p.normalize(entity.path))) {
            continue;
          }
          final source = entity.readAsStringSync();
          // 注释里提到的也算：避免「说一套写一套」。
          if (source.contains('WebSocket.connect')) {
            offenders.add(p.relative(entity.path, from: repoRoot.path));
          }
        }
      }
      expect(offenders, isEmpty);
    },
  );

  test('鸿蒙 ArkTS 连接策略与 ChatConnectionPolicy.standard 同值', () {
    // 鸿蒙端没有共享 Dart 代码，数值由 ArkTS 镜像 DbConnectionPolicy.ets 维护；
    // 这里做参数门禁，任一侧漂移都会在本测试失败。
    final repoRoot = Directory.current.parent.parent;
    final policyFile = File(
      p.join(
        repoRoot.path,
        'mobile',
        'entry',
        'src',
        'main',
        'ets',
        'net',
        'DbConnectionPolicy.ets',
      ),
    );
    if (!policyFile.existsSync()) {
      return;
    }
    final source = policyFile.readAsStringSync();
    int readMs(String field) {
      final match = RegExp('$field\\s*:\\s*number\\s*=\\s*(\\d+)')
          .firstMatch(source);
      expect(match, isNotNull, reason: 'DbConnectionPolicy 缺少 $field');
      return int.parse(match!.group(1)!);
    }

    const standard = ChatConnectionPolicy.standard;
    expect(readMs('pingIntervalMs'), standard.pingInterval.inMilliseconds);
    expect(
      readMs('pongSilenceTimeoutMs'),
      standard.pongSilenceTimeout.inMilliseconds,
    );
    expect(readMs('reconnectBaseMs'), standard.reconnectBase.inMilliseconds);
    expect(readMs('reconnectMaxMs'), standard.reconnectMax.inMilliseconds);

    final linkFile = File(
      p.join(
        repoRoot.path,
        'mobile',
        'entry',
        'src',
        'main',
        'ets',
        'net',
        'DbLink.ets',
      ),
    );
    if (linkFile.existsSync()) {
      final linkSource = linkFile.readAsStringSync();
      expect(linkSource, contains('DbConnectionPolicy'));
      // 不允许绕过策略再硬编码心跳 / 退避毫秒。
      expect(
        RegExp(r'\)\s*,\s*20000\s*\)').hasMatch(linkSource),
        isFalse,
        reason: 'DbLink 的心跳间隔必须取 DbConnectionPolicy.pingIntervalMs',
      );
      expect(linkSource.contains('2000 * this.reconnectAttempt'), isFalse);
    }
  });

  test('退避序列与旧两处实现一致：1s 起翻倍，上限 30s', () {
    const policy = ChatConnectionPolicy.standard;
    final delays = <int>[
      for (var i = 0; i < 8; i++) policy.delayForAttempt(i).inSeconds,
    ];
    expect(delays, <int>[1, 2, 4, 8, 16, 30, 30, 30]);
  });

  test('没有可用端点：结束循环、不重连，并回调 onNoEndpoint', () async {
    var resolved = 0;
    var noEndpoint = 0;
    final connection = ChatConnection(
      policy: const ChatConnectionPolicy(
        reconnectBase: Duration(milliseconds: 10),
        reconnectMax: Duration(milliseconds: 20),
      ),
      resolveUrl: () async {
        resolved += 1;
        return null;
      },
      buildAuth: () async => <String, dynamic>{'type': 'auth'},
      onFrame: (_) {},
      onNoEndpoint: () => noEndpoint += 1,
    );
    await connection.run().timeout(const Duration(seconds: 3));
    expect(resolved, 1);
    expect(noEndpoint, 1);
    expect(connection.isActive, isFalse);
  });

  test('连接被服务端关闭后自动重连，每次重发现算的握手帧', () async {
    final server = await _TestWsServer.start();
    addTearDown(server.close);
    final frames = <Map<String, dynamic>>[];
    final connection = ChatConnection(
      policy: _fastPolicy,
      resolveUrl: () async => server.url,
      buildAuth: () async => <String, dynamic>{'type': 'auth', 'token': 'tok'},
      onFrame: frames.add,
    );
    addTearDown(connection.stop);

    final running = connection.run();
    await _until(() => server.authFrames.length == 1);
    // 第一条连接由服务端主动关闭（1001 = going away），客户端应自动重连。
    await server.connections.first.close(1001, 'restart');
    await _until(() => server.authFrames.length >= 2);
    expect(server.authFrames[1]['token'], 'tok');

    // 重连后的 socket 可正常发帧，且必须是 JSON 文本帧。
    final receivedBefore = server.received.length;
    connection.send(<String, dynamic>{'type': 'hello'});
    await _until(() => server.received.length > receivedBefore);
    expect(server.received.last, contains('"hello"'));

    await connection.stop();
    await running.timeout(const Duration(seconds: 3));
    expect(connection.isActive, isFalse);
  });

  test('每个服务端帧都镜像给第二个消费者（合并聊天的 ChatSession）', () async {
    final server = await _TestWsServer.start();
    addTearDown(server.close);
    final hostFrames = <Map<String, dynamic>>[];
    final mirrored = <Map<String, dynamic>>[];
    final connection = ChatConnection(
      policy: _fastPolicy,
      resolveUrl: () async => server.url,
      buildAuth: () async => <String, dynamic>{'type': 'auth'},
      onFrame: hostFrames.add,
      onFrameMirror: mirrored.add,
    );
    addTearDown(connection.stop);
    final running = connection.run();
    await _until(() => server.authFrames.length == 1);

    server.connections.first.add(
      jsonEncode(<String, dynamic>{
        'type': 'ready',
        'self': <String, dynamic>{'id': 't1', 'name': '分身'},
      }),
    );
    await _until(() => mirrored.isNotEmpty);
    expect(mirrored.single['type'], 'ready');
    // 宿主自己的分支也必须照旧收到，镜像不能抢走帧。
    expect(hostFrames.single['type'], 'ready');

    await connection.stop();
    await running.timeout(const Duration(seconds: 3));
  });

  test('连续收不到 pong 判定半死：主动断开并重连', () async {
    final server = await _TestWsServer.start();
    addTearDown(server.close);
    final logger = _RecordingLogger();
    final connection = ChatConnection(
      logger: logger,
      policy: const ChatConnectionPolicy(
        pingInterval: Duration(milliseconds: 20),
        pongSilenceTimeout: Duration(milliseconds: 60),
        reconnectBase: Duration(milliseconds: 20),
        reconnectMax: Duration(milliseconds: 40),
      ),
      resolveUrl: () async => server.url,
      buildAuth: () async => <String, dynamic>{'type': 'auth'},
      onFrame: (_) {},
    );
    addTearDown(connection.stop);

    final running = connection.run();
    // 假服务端不回 pong：第一条连接会被判半死、断开，随后出现第二条握手。
    await _until(() => server.authFrames.length >= 2);
    expect(logger.warnings.any((line) => line.contains('pong 静默超时')), isTrue);
    await connection.stop();
    await running.timeout(const Duration(seconds: 3));
  });

  test('stop 后不等收尾立刻 start：旧循环退出后仍会启动新一轮', () async {
    final server = await _TestWsServer.start();
    addTearDown(server.close);
    final connection = ChatConnection(
      policy: _fastPolicy,
      resolveUrl: () async => server.url,
      buildAuth: () async => <String, dynamic>{'type': 'auth'},
      onFrame: (_) {},
    );
    addTearDown(connection.stop);

    final first = connection.run();
    await _until(() => server.authFrames.length == 1);

    final stopping = connection.stop();
    final restarting = connection.start();
    await stopping;
    await restarting.timeout(const Duration(seconds: 3));
    await _until(() => server.authFrames.length >= 2);

    await connection.stop();
    await first.timeout(const Duration(seconds: 3));
  });

  test('reconnectNow 跳过退避等待立即重连', () async {
    final server = await _TestWsServer.start();
    addTearDown(server.close);
    final connection = ChatConnection(
      // 退避基数 10s：不等 reconnectNow 的话不可能很快重连。
      policy: const ChatConnectionPolicy(
        pingInterval: Duration(seconds: 30),
        pongSilenceTimeout: Duration(seconds: 90),
        reconnectBase: Duration(seconds: 10),
        reconnectMax: Duration(seconds: 30),
      ),
      resolveUrl: () async => server.url,
      buildAuth: () async => <String, dynamic>{'type': 'auth'},
      onFrame: (_) {},
    );
    addTearDown(connection.stop);

    final running = connection.run();
    await _until(() => server.authFrames.length == 1);
    final started = DateTime.now();
    await server.connections.first.close(1000, 'bye');
    connection.reconnectNow();
    await _until(() => server.authFrames.length >= 2);
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 2)),
    );
    await connection.stop();
    await running.timeout(const Duration(seconds: 3));
  });

  test('DNS 失败按跨平台错误文本分类，普通网络错误不误判', () {
    expect(
      classifyChatConnectionError(
        SocketException(
          "Failed host lookup: 'chat.laizutuan.com' "
          '(OS Error: nodename nor servname provided, or not known, errno = 8)',
        ),
      ),
      ChatConnectionErrorKind.dns,
    );
    expect(
      classifyChatConnectionError(
        const SocketException('Name or service not known (EAI_AGAIN)'),
      ),
      ChatConnectionErrorKind.dns,
    );
    expect(
      classifyChatConnectionError(
        const SocketException('Connection refused, errno = 61'),
      ),
      ChatConnectionErrorKind.network,
    );
    expect(
      classifyChatConnectionError(StateError('握手帧准备失败')),
      ChatConnectionErrorKind.unknown,
    );
  });

  test('DNS 故障在退避期探活恢复后提前重连，不必等满退避', () async {
    final server = await _TestWsServer.start();
    addTearDown(server.close);
    var dnsHealthy = false;
    var probeCalls = 0;
    var attempts = 0;
    final connection = ChatConnection(
      policy: const ChatConnectionPolicy(
        pingInterval: Duration(seconds: 30),
        pongSilenceTimeout: Duration(seconds: 90),
        reconnectBase: Duration(seconds: 10),
        reconnectMax: Duration(seconds: 30),
        dnsProbeInterval: Duration(milliseconds: 20),
      ),
      resolveUrl: () async => server.url,
      buildAuth: () async => <String, dynamic>{'type': 'auth'},
      onFrame: (_) {},
      openSocket: (url) async {
        attempts++;
        if (attempts == 1) {
          throw SocketException(
            "Failed host lookup: 'chat.example.com' "
            '(OS Error: nodename nor servname provided, or not known, errno = 8)',
          );
        }
        return WebSocket.connect(url);
      },
      dnsProbe: (host) async {
        probeCalls++;
        return dnsHealthy;
      },
    );
    addTearDown(connection.stop);

    final running = connection.run();
    await _until(() => probeCalls >= 1);
    dnsHealthy = true;
    await _until(
      () => server.authFrames.length == 1,
      timeout: const Duration(seconds: 3),
    );
    expect(attempts, greaterThanOrEqualTo(2));
    await connection.stop();
    await running.timeout(const Duration(seconds: 3));
  });

  test('网络/唤醒事件打断退避立即重连', () async {
    final server = await _TestWsServer.start();
    addTearDown(server.close);
    var attempts = 0;
    final connection = ChatConnection(
      policy: const ChatConnectionPolicy(
        pingInterval: Duration(seconds: 30),
        pongSilenceTimeout: Duration(seconds: 90),
        reconnectBase: Duration(seconds: 10),
        reconnectMax: Duration(seconds: 30),
      ),
      resolveUrl: () async => server.url,
      buildAuth: () async => <String, dynamic>{'type': 'auth'},
      onFrame: (_) {},
      openSocket: (url) async {
        attempts++;
        if (attempts == 1) {
          throw const SocketException('Connection refused, errno = 61');
        }
        return WebSocket.connect(url);
      },
    );
    addTearDown(connection.stop);

    final running = connection.run();
    await _until(() => attempts == 1);
    connection.notifyNetworkChanged();
    await _until(
      () => server.authFrames.length == 1,
      timeout: const Duration(seconds: 3),
    );
    await connection.stop();
    await running.timeout(const Duration(seconds: 3));
  });

  test('建连握手超时后不卡死在 connecting，按失败处理并自动重试', () async {
    final server = await _TestWsServer.start();
    addTearDown(server.close);
    var attempts = 0;
    final failures = <Object>[];
    final connection = ChatConnection(
      policy: const ChatConnectionPolicy(
        pingInterval: Duration(seconds: 30),
        pongSilenceTimeout: Duration(seconds: 90),
        reconnectBase: Duration(milliseconds: 20),
        reconnectMax: Duration(milliseconds: 40),
        connectTimeout: Duration(milliseconds: 80),
      ),
      resolveUrl: () async => server.url,
      buildAuth: () async => <String, dynamic>{'type': 'auth'},
      onFrame: (_) {},
      onConnectFailed: failures.add,
      openSocket: (url) async {
        attempts++;
        if (attempts == 1) {
          return Completer<WebSocket>().future;
        }
        return WebSocket.connect(url);
      },
    );
    addTearDown(connection.stop);

    final running = connection.run();
    await _until(
      () => server.authFrames.length == 1,
      timeout: const Duration(seconds: 3),
    );
    expect(attempts, greaterThanOrEqualTo(2));
    expect(failures.whereType<TimeoutException>(), isNotEmpty);
    expect(
      classifyChatConnectionError(
        failures.firstWhere((error) => error is TimeoutException),
      ),
      ChatConnectionErrorKind.network,
    );
    await connection.stop();
    await running.timeout(const Duration(seconds: 3));
  });

  test('默认实现：服务端接受 TCP 但不完成升级时主动超时并中止连接', () async {
    final raw = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = <Socket>[];
    raw.listen(accepted.add);
    addTearDown(() async {
      for (final socket in accepted) {
        socket.destroy();
      }
      await raw.close();
    });
    final failures = <Object>[];
    final connection = ChatConnection(
      policy: const ChatConnectionPolicy(
        pingInterval: Duration(seconds: 30),
        pongSilenceTimeout: Duration(seconds: 90),
        reconnectBase: Duration(milliseconds: 20),
        reconnectMax: Duration(milliseconds: 40),
        connectTimeout: Duration(milliseconds: 120),
      ),
      resolveUrl: () async => 'ws://127.0.0.1:${raw.port}/ws',
      buildAuth: () async => <String, dynamic>{'type': 'auth'},
      onFrame: (_) {},
      onConnectFailed: failures.add,
    );
    addTearDown(connection.stop);

    final running = connection.run();
    await _until(
      () => failures.isNotEmpty,
      timeout: const Duration(seconds: 3),
    );
    expect(failures.first, isA<TimeoutException>());
    await connection.stop();
    await running.timeout(const Duration(seconds: 3));
  });
}

const ChatConnectionPolicy _fastPolicy = ChatConnectionPolicy(
  pingInterval: Duration(seconds: 30),
  pongSilenceTimeout: Duration(seconds: 90),
  reconnectBase: Duration(milliseconds: 20),
  reconnectMax: Duration(milliseconds: 40),
);

class _TestWsServer {
  _TestWsServer._(this._server);

  final HttpServer _server;
  final List<WebSocket> connections = <WebSocket>[];
  final List<Map<String, dynamic>> authFrames = <Map<String, dynamic>>[];
  final List<String> received = <String>[];

  String get url => 'ws://127.0.0.1:${_server.port}/ws';

  static Future<_TestWsServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final result = _TestWsServer._(server);
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      result.connections.add(socket);
      socket.listen((raw) {
        if (raw is! String) {
          return;
        }
        result.received.add(raw);
        try {
          final frame = jsonDecode(raw);
          if (frame is Map && frame['type'] == 'auth') {
            result.authFrames.add(Map<String, dynamic>.from(frame));
          }
        } catch (_) {
          // 测试服务端只关心文本帧是否合法 JSON。
        }
      }, onDone: () {});
    });
    return result;
  }

  Future<void> close() async {
    for (final socket in connections) {
      await socket.close();
    }
    await _server.close(force: true);
  }
}

class _RecordingLogger implements ChatLogger {
  final List<String> warnings = <String>[];

  @override
  void debug(String tag, String message) {}

  @override
  void info(String tag, String message) {}

  @override
  void warn(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    warnings.add(message);
  }

  @override
  void error(
    String tag,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    warnings.add(message);
  }
}

Future<void> _until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
