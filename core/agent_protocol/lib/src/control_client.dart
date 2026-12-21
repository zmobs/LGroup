import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'control_endpoint.dart';

/// 控制面协议版本，随响应一起返回，便于界面/脚本判断兼容性。
///
/// '2' 起新增 `chat.*`（`serve --chat` 才可用）；旧客户端不看版本号，
/// 新客户端可用它判断 daemon 是否支持聊天投影。
/// '3' 起响应/事件帧带 `stateVersion`，事件帧带 `seq`，写命令支持幂等键。
/// 这些字段都是附加的：v3 客户端连 v2 daemon 时缺字段按「不支持」处理即可。
const String kControlProtocolVersion = '3';

/// 检测事件 seq 是否出现跳号。
///
/// 返回 `(expected, actual)` 表示从 [last] 到 [current] 之间丢了帧；
/// 返回 null 表示连续或无法判断（首次事件/旧 daemon 无 seq）。
/// 抽成纯函数便于单测跳号逻辑，不依赖真实 socket。
({int expected, int actual})? detectSequenceGap(int? last, int? current) {
  if (last == null || current == null) {
    return null;
  }
  final expected = last + 1;
  return current == expected ? null : (expected: expected, actual: current);
}

/// 控制面客户端。供 `ctl` 命令与界面/脚本调用。
class AgentControlClient {
  AgentControlClient(
    this.socketPath, {
    this.timeout = const Duration(seconds: 5),
    this.endpoint,
    String? token,
  }) : _explicitToken = token?.trim() ?? '';

  /// 控制面标记路径（socket 文件或端口文件）。
  final String socketPath;
  final Duration timeout;

  /// 显式注入的传输（测试 / 平台覆盖）；为空时按 [socketPath] + 宿主平台解析。
  final ControlEndpoint? endpoint;

  late final ControlEndpoint _endpoint =
      endpoint ?? controlEndpointFor(socketPath);

  final String _explicitToken;
  String? _cachedToken;

  /// 读取本次实例的控制面令牌：显式参数 → 环境变量 → 标记文件同目录令牌文件。
  Future<String> _authToken() async {
    final cached = _cachedToken;
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
    if (_explicitToken.isNotEmpty) {
      _cachedToken = _explicitToken;
      return _explicitToken;
    }
    final fromEnv =
        Platform.environment['DOBUILDER_AGENT_CONTROL_TOKEN']?.trim() ?? '';
    if (fromEnv.isNotEmpty) {
      _cachedToken = fromEnv;
      return fromEnv;
    }
    try {
      final file = File(_endpoint.tokenPath);
      if (await file.exists()) {
        final value = (await file.readAsString()).trim();
        if (value.isNotEmpty) {
          _cachedToken = value;
          return value;
        }
      }
    } on FileSystemException {
      // 落到下面的统一错误。
    }
    throw const SocketException(
      '控制面鉴权令牌缺失：daemon 未启动、令牌文件不可读，或未设置 DOBUILDER_AGENT_CONTROL_TOKEN',
    );
  }

  /// 发送一条命令。
  ///
  /// [idempotencyKey] 只对写命令有意义：同一 key 在服务端 10 分钟内只执行一次，
  /// 重试会拿到带 `replayed:true` 的首次结果。不传则与旧行为完全一致。
  Future<Map<String, dynamic>> send(
    Map<String, dynamic> request, {
    String? idempotencyKey,
  }) async {
    final token = await _authToken();
    final socket = await _endpoint.connect(timeout: timeout);
    try {
      final completer = Completer<Map<String, dynamic>>();
      final buffer = StringBuffer();
      socket.listen(
        (data) {
          buffer.write(utf8.decode(data, allowMalformed: true));
          final text = buffer.toString();
          final index = text.indexOf('\n');
          if (index >= 0 && !completer.isCompleted) {
            final line = text.substring(0, index).trim();
            try {
              final decoded = jsonDecode(line);
              if (decoded is Map) {
                completer.complete(Map<String, dynamic>.from(decoded));
              } else {
                completer.completeError(const FormatException('响应不是 JSON 对象'));
              }
            } on FormatException catch (error) {
              completer.completeError(error);
            }
          }
        },
        onError: (Object error) {
          if (!completer.isCompleted) {
            completer.completeError(error);
          }
        },
        onDone: () {
          if (!completer.isCompleted) {
            completer.completeError(const SocketException('控制面连接已关闭且无响应'));
          }
        },
      );
      final key = idempotencyKey?.trim() ?? '';
      socket.writeln(
        jsonEncode(<String, dynamic>{
          ...request,
          'token': token,
          if (key.isNotEmpty) 'idempotencyKey': key,
        }),
      );
      return await completer.future.timeout(timeout);
    } finally {
      socket.destroy();
    }
  }

  /// 本机能力清单（id / description / write / risk / parameters）。
  Future<List<Map<String, dynamic>>> capabilities() async {
    final response = await send(<String, dynamic>{'cmd': 'capabilities.list'});
    if (response['ok'] != true) {
      throw StateError('控制面错误：${response['error'] ?? '未知错误'}');
    }
    final data = response['data'];
    final raw = data is Map ? data['capabilities'] : null;
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return <Map<String, dynamic>>[
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// canonical 能力目录（spec + 可用性）；旧 daemon 不支持时返回空列表。
  Future<List<Map<String, dynamic>>> capabilityCatalog() async {
    final response = await send(<String, dynamic>{
      'cmd': 'capabilities.catalog',
    });
    if (response['ok'] != true) {
      return const <Map<String, dynamic>>[];
    }
    final data = response['data'];
    final raw = data is Map ? data['capabilities'] : null;
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return <Map<String, dynamic>>[
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// 直接在本机执行一个能力；写操作需要界面确认后传 [confirmed]。
  ///
  /// 失败时抛 [StateError]，错误文案来自控制面（含 `confirmation_required`）。
  Future<Map<String, dynamic>> invokeCapability(
    String id, {
    Map<String, dynamic> args = const <String, dynamic>{},
    bool confirmed = false,
  }) async {
    final response = await send(<String, dynamic>{
      'cmd': 'capabilities.invoke',
      'id': id,
      'args': args,
      'confirmed': confirmed,
    });
    if (response['ok'] != true) {
      throw StateError('能力调用失败：${response['error'] ?? '未知错误'}');
    }
    final data = response['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// 启动一次有状态能力会话；失败时抛 [StateError]。
  Future<Map<String, dynamic>> startCapabilitySession(
    String id, {
    Map<String, dynamic> args = const <String, dynamic>{},
    bool confirmed = false,
  }) async {
    final response = await send(<String, dynamic>{
      'cmd': 'capabilities.session.start',
      'id': id,
      'args': args,
      'confirmed': confirmed,
    });
    if (response['ok'] != true) {
      throw StateError('会话启动失败：${response['error'] ?? '未知错误'}');
    }
    final data = response['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// 查询一次会话；失败时抛 [StateError]。
  Future<Map<String, dynamic>> capabilitySessionStatus(String sessionId) async {
    final response = await send(<String, dynamic>{
      'cmd': 'capabilities.session.status',
      'sessionId': sessionId,
    });
    if (response['ok'] != true) {
      throw StateError('查询会话失败：${response['error'] ?? '未知错误'}');
    }
    final data = response['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// 停止一次会话；失败时抛 [StateError]。
  Future<Map<String, dynamic>> stopCapabilitySession(String sessionId) async {
    final response = await send(<String, dynamic>{
      'cmd': 'capabilities.session.stop',
      'sessionId': sessionId,
    });
    if (response['ok'] != true) {
      throw StateError('停止会话失败：${response['error'] ?? '未知错误'}');
    }
    final data = response['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// 列出 daemon 持有的会话；旧 daemon 不支持时返回空列表。
  Future<List<Map<String, dynamic>>> capabilitySessions() async {
    final response = await send(<String, dynamic>{
      'cmd': 'capabilities.session.list',
    });
    if (response['ok'] != true) {
      return const <Map<String, dynamic>>[];
    }
    final data = response['data'];
    final raw = data is Map ? data['sessions'] : null;
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return <Map<String, dynamic>>[
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// 订阅控制面推送（`events.subscribe`）。
  ///
  /// 与 [send] 不同，这里保持长连接：返回对象里的 `events` 持续吐出
  /// `{"event":...,"data":...}` 帧，第一帧 `ack` 之后才算订阅成功；
  /// 被拒绝（例如进程不支持）时流先给一个 [FormatException] 再结束。
  Future<AgentControlSubscription> subscribe({
    void Function(int expected, int actual)? onSequenceGap,
  }) async {
    final token = await _authToken();
    final socket = await _endpoint.connect(timeout: timeout);
    final controller = StreamController<Map<String, dynamic>>();
    var acknowledged = false;
    int? lastSeq;
    final lines = const LineSplitter()
        .bind(utf8.decoder.bind(socket))
        .listen(
          (line) {
            final trimmed = line.trim();
            if (trimmed.isEmpty) {
              return;
            }
            Map<String, dynamic>? frame;
            try {
              final decoded = jsonDecode(trimmed);
              if (decoded is Map) {
                frame = Map<String, dynamic>.from(decoded);
              }
            } on FormatException {
              return;
            }
            if (frame == null) {
              return;
            }
            if (!acknowledged) {
              acknowledged = true;
              if (frame['ok'] != true) {
                controller.addError(
                  FormatException('订阅控制面失败：${frame['error'] ?? '未知错误'}'),
                );
                unawaited(controller.close());
              }
              return;
            }
            // v3 事件帧带单调 seq：检测丢帧并回调，让上层决定重新拉快照。
            // 旧 daemon 没有 seq 时保持静默，不误报。
            final seq = frame['seq'];
            if (seq is int) {
              final gap = detectSequenceGap(lastSeq, seq);
              if (gap != null) {
                onSequenceGap?.call(gap.expected, gap.actual);
              }
              lastSeq = seq;
            }
            controller.add(frame);
          },
          onError: (Object error) {
            if (!controller.isClosed) {
              controller.addError(error);
            }
          },
          onDone: () {
            if (!controller.isClosed) {
              unawaited(controller.close());
            }
          },
        );
    socket.writeln(
      jsonEncode(<String, dynamic>{'cmd': 'events.subscribe', 'token': token}),
    );
    return AgentControlSubscription._(
      socket,
      lines,
      controller.stream,
      controller,
    );
  }
}

/// 控制面订阅句柄：`events` 是推送帧流，[close] 断开长连接。
class AgentControlSubscription {
  AgentControlSubscription._(
    this._socket,
    this._lines,
    this.events,
    this._controller,
  );

  final Socket _socket;
  final StreamSubscription<String> _lines;
  final Stream<Map<String, dynamic>> events;
  final StreamController<Map<String, dynamic>> _controller;

  Future<void> close() async {
    await _lines.cancel();
    _socket.destroy();
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}
