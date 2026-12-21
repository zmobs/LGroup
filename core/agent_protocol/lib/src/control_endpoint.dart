import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 控制面鉴权令牌文件后缀：与标记文件同目录，例如 `worker.sock.token` /
/// `worker.port.token`。
///
/// daemon 启动时把本次令牌写入该文件，客户端按同一路径读取。它不是对抗
/// 「同用户恶意进程」的边界，而是让控制面从「能连上就能发命令」变成
/// 「必须持有本次实例的令牌」。
const String kControlTokenSuffix = '.token';

/// 端口文件名：Windows 控制面用回环 TCP，端口号写在这里。
const String kControlPortFileName = 'worker.port';

/// Unix 控制面标记文件名。
const String kControlSocketFileName = 'worker.sock';

/// 是否使用回环 TCP 传输（`dart:io` 不提供命名管道 API，Windows 只能走 TCP）。
bool usesLoopbackControl(String platform) {
  final key = platform.trim().toLowerCase();
  return key == 'windows' || key == 'win32';
}

/// 实例目录下的默认控制面标记路径。
///
/// - Unix：`<root>/worker.sock`
/// - Windows：`<root>/worker.port`（内容为端口号的 JSON）
String defaultControlMarkerPath(Directory root, {String? platform}) {
  final name = usesLoopbackControl(platform ?? Platform.operatingSystem)
      ? kControlPortFileName
      : kControlSocketFileName;
  return p.join(root.path, name);
}

/// 控制面地址：Unix 是 socket 路径，Windows 是端口文件路径。
///
/// 两种实现对外只暴露「绑定 / 连接 / 活跃探测 / 释放」四个动作，协议层
/// （`control_server.dart`）不关心传输差异。支持带前缀的显式地址：
/// `unix:/path/to/worker.sock` / `tcp:/path/to/worker.port`。
ControlEndpoint controlEndpointFor(String address, {String? platform}) {
  final raw = address.trim();
  if (raw.isEmpty) {
    throw ArgumentError.value(address, 'address', '控制面地址不能为空');
  }
  if (raw.startsWith('unix:')) {
    return UnixControlEndpoint(raw.substring('unix:'.length));
  }
  if (raw.startsWith('tcp:')) {
    return LoopbackControlEndpoint(raw.substring('tcp:'.length));
  }
  if (raw.startsWith('port:')) {
    return LoopbackControlEndpoint(raw.substring('port:'.length));
  }
  return usesLoopbackControl(platform ?? Platform.operatingSystem)
      ? LoopbackControlEndpoint(raw)
      : UnixControlEndpoint(raw);
}

/// 控制面传输抽象。
abstract class ControlEndpoint {
  const ControlEndpoint();

  /// 传输类型：`unix` / `tcp`。
  String get kind;

  /// 日志与 `status` 展示用。
  String get label;

  /// 标记文件路径（socket 文件或端口文件）；令牌文件是它加 `.token`。
  String get markerPath;

  /// 令牌文件路径。
  String get tokenPath => '$markerPath$kControlTokenSuffix';

  /// 绑定并开始监听。已有活跃 worker 时抛 [StateError]。
  ///
  /// [metadata] 会写进端口文件（例如协议版本、pid），Unix 实现忽略。
  Future<ServerSocket> bind({Map<String, Object?> metadata = const {}});

  /// 连到当前实例的控制面。
  Future<Socket> connect({Duration timeout = const Duration(seconds: 5)});

  /// 标记文件指向的 worker 是否仍在监听。
  ///
  /// 能建立连接即视为活跃；连接被拒视为残留。其它异常保守判定为活跃，
  /// 避免误删仍在工作的实例。
  Future<bool> hasActiveListener({
    Duration probeTimeout = const Duration(milliseconds: 500),
  });

  /// 停止后清理标记文件。失败不抛：不影响主流程。
  Future<void> release();
}

/// Unix domain socket 实现。
class UnixControlEndpoint extends ControlEndpoint {
  const UnixControlEndpoint(this.markerPath);

  @override
  final String markerPath;

  @override
  String get kind => 'unix';

  @override
  String get label => 'unix:$markerPath';

  @override
  Future<ServerSocket> bind({Map<String, Object?> metadata = const {}}) async {
    final file = File(markerPath);
    await file.parent.create(recursive: true);
    if (await file.exists()) {
      // 已有监听者 = 另一个活跃 worker 正在占用。直接删除会让它的控制面
      // 失效（客户端连到新 socket，却找不到旧 worker），必须先探测。
      if (await hasActiveListener()) {
        throw StateError('控制面 socket $markerPath 已被活跃 worker 占用');
      }
      // 仅异常退出残留的死 socket 才清理。
      await file.delete();
    }
    return ServerSocket.bind(
      InternetAddress(markerPath, type: InternetAddressType.unix),
      0,
    );
  }

  @override
  Future<Socket> connect({Duration timeout = const Duration(seconds: 5)}) {
    return Socket.connect(
      InternetAddress(markerPath, type: InternetAddressType.unix),
      0,
      timeout: timeout,
    );
  }

  @override
  Future<bool> hasActiveListener({
    Duration probeTimeout = const Duration(milliseconds: 500),
  }) async {
    Socket? probe;
    try {
      probe = await Socket.connect(
        InternetAddress(markerPath, type: InternetAddressType.unix),
        0,
        timeout: probeTimeout,
      );
      return true;
    } on SocketException {
      return false;
    } catch (_) {
      // 超时等不确定错误：保守判定为活跃，避免误删。
      return true;
    } finally {
      probe?.destroy();
    }
  }

  @override
  Future<void> release() async {
    final file = File(markerPath);
    if (!await file.exists()) {
      return;
    }
    try {
      await file.delete();
    } on FileSystemException {
      // 退出时清理失败不影响主流程。
    }
  }
}

/// 回环 TCP 实现：只绑 `127.0.0.1`，端口由系统分配后写进端口文件。
///
/// 为什么不用命名管道：`dart:io` 没有对应 API，只能 FFI 包 `CreateNamedPipeW`，
/// 还要自己桥接按行读写与订阅推送。回环 TCP 复用现有 `ServerSocket` /
/// `Socket` 与首帧令牌鉴权，代价只是多一个端口文件。
class LoopbackControlEndpoint extends ControlEndpoint {
  const LoopbackControlEndpoint(this.markerPath);

  @override
  final String markerPath;

  @override
  String get kind => 'tcp';

  @override
  String get label => 'tcp:$markerPath';

  @override
  Future<ServerSocket> bind({Map<String, Object?> metadata = const {}}) async {
    final file = File(markerPath);
    await file.parent.create(recursive: true);
    if (await file.exists()) {
      if (await hasActiveListener()) {
        throw StateError('控制面端口文件 $markerPath 已被活跃 worker 占用');
      }
      try {
        await file.delete();
      } on FileSystemException {
        // 端口文件删不掉也不影响重新绑定：下面会覆盖写入。
      }
    }
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final payload = <String, Object?>{
      'port': server.port,
      'pid': pid,
      'startedAt': DateTime.now().millisecondsSinceEpoch,
      ...metadata,
    };
    await file.writeAsString('${jsonEncode(payload)}\n', flush: true);
    return server;
  }

  @override
  Future<Socket> connect({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final port = await _readPort();
    if (port == null) {
      throw SocketException('控制面端口文件不可读或不存在：$markerPath（daemon 未启动？）');
    }
    return Socket.connect(InternetAddress.loopbackIPv4, port, timeout: timeout);
  }

  @override
  Future<bool> hasActiveListener({
    Duration probeTimeout = const Duration(milliseconds: 500),
  }) async {
    final port = await _readPort();
    if (port == null) {
      return false;
    }
    Socket? probe;
    try {
      probe = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: probeTimeout,
      );
      return true;
    } on SocketException {
      return false;
    } catch (_) {
      return true;
    } finally {
      probe?.destroy();
    }
  }

  @override
  Future<void> release() async {
    final file = File(markerPath);
    if (!await file.exists()) {
      return;
    }
    try {
      await file.delete();
    } on FileSystemException {
      // 退出时清理失败不影响主流程。
    }
  }

  Future<int?> _readPort() async {
    try {
      final text = await File(markerPath).readAsString();
      final decoded = jsonDecode(text.trim());
      if (decoded is! Map) {
        return null;
      }
      final port = decoded['port'];
      if (port is! num) {
        return null;
      }
      final value = port.toInt();
      return value > 0 && value <= 65535 ? value : null;
    } on Object {
      // 文件不存在、不是 JSON、被别的实例写坏：都当作「没有可用端口」。
      return null;
    }
  }
}
