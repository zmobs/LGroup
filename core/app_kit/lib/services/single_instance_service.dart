import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import '../core/app_logger.dart';
import '../data/app_config.dart';

/// 单实例服务：同一时间只保留一个 LGroup。
///
/// 第一个实例会独占打开配置目录下的锁文件，并在回环地址上开一个监听端口，
/// 把端口与令牌写进状态文件；之后再次启动时（包括从资源管理器
/// 「用 LGroup 打开」带进来的文件路径），新实例会把文件路径转发给正在
/// 运行的实例，激活它的窗口后自己退出。
class SingleInstanceService {
  SingleInstanceService([
    Directory? stateDirectory,
    this._port = 47811,
    String windowTitle = 'LGroup',
  ]) : _stateDirectory = stateDirectory ?? AppConfig.instance.rootDirectory,
       _windowTitle = windowTitle;

  static final SingleInstanceService instance = SingleInstanceService();

  static const MethodChannel _instanceChannel = MethodChannel(
    'dobuilder/instance',
  );

  /// 窗口类名与标题，用来把已经运行的窗口调到前台。
  static const String _windowClassName = 'FLUTTER_RUNNER_WIN32_WINDOW';

  /// 主窗口标题，必须与原生 runner 里 `Create(L"...")` 的标题一致。
  /// 主终端、管理台、分身各自登记自己的标题，避免把别的应用的窗口拉到前台。
  final String _windowTitle;

  static const String _lockFileName = 'single-instance.lock';
  static const String _stateFileName = 'single-instance.json';
  static const int _portRange = 16;

  /// 本机回环连接，正常响应在毫秒级；不要为失联的主实例等上几秒。
  static const Duration _connectTimeout = Duration(milliseconds: 800);

  /// 主实例刚启动、状态文件还没落盘时留一点余量，之后就快速放弃。
  static const int _forwardAttempts = 3;
  static const Duration _stateRetryDelay = Duration(milliseconds: 150);

  final Directory _stateDirectory;
  int _port;

  ServerSocket? _server;
  Timer? _stateWatchdog;
  int? _lockHandle;
  RandomAccessFile? _posixLock;
  String? _token;
  void Function(List<String> paths)? _handler;
  void Function()? _activationHandler;
  bool _pendingActivation = false;
  final List<List<String>> _pendingRequests = <List<String>>[];

  File get _lockFile => File(p.join(_stateDirectory.path, _lockFileName));
  File get _stateFile => File(p.join(_stateDirectory.path, _stateFileName));

  /// 当前进程是不是主实例。
  bool get isPrimary => _lockHandle != null || _posixLock != null;

  /// 把本应用已经在运行的窗口拉到前台；用构造时登记的窗口标题。
  Future<bool> activatePrimaryWindow() =>
      activateRunningWindow(windowTitle: _windowTitle);

  /// 登记「打开文件」的回调；主实例启动后由界面设置。
  void setOpenFilesHandler(void Function(List<String> paths)? handler) {
    _handler = handler;
    if (handler == null || _pendingRequests.isEmpty) {
      return;
    }
    final pending = List<List<String>>.of(_pendingRequests);
    _pendingRequests.clear();
    for (final paths in pending) {
      handler(paths);
    }
  }

  /// 当前登记的回调，界面销毁时用来判断是不是自己的。
  void Function(List<String> paths)? get openFilesHandler => _handler;

  /// 登记「把主窗口显示到前台」的回调。
  ///
  /// 次实例转发过来的每一次启动请求都会触发它，包括点击任务栏图标这种
  /// **不带文件路径**的启动：主实例此时可能正隐藏在托盘里，必须由它自己
  /// 把窗口 show 出来，否则用户看到的就是新进程窗口一闪而过。
  /// 请求可能比回调登记更早到达，所以补发一次待处理的激活。
  void setActivationHandler(void Function()? handler) {
    _activationHandler = handler;
    if (handler != null && _pendingActivation) {
      _pendingActivation = false;
      handler();
    }
  }

  void _notifyActivation() {
    final handler = _activationHandler;
    if (handler == null) {
      _pendingActivation = true;
      return;
    }
    try {
      handler();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Instance',
        '激活主窗口失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 原生层（macOS 的「用 LGroup 打开」）送进来的文件路径。
  ///
  /// 与 socket 转发走同一条路径：先尝试激活窗口，再交给已注册的处理函数；
  /// 界面还没注册时先排队，等 `setOpenFilesHandler` 时补发。
  void handleExternalFiles(List<String> paths) {
    if (paths.isEmpty) {
      return;
    }
    _notifyActivation();
    _dispatch(paths);
  }

  /// 尝试成为主实例。
  ///
  /// 返回 false 表示已经有实例在运行，调用方应当把请求转发过去。
  Future<bool> tryStartPrimary() async {
    if (!Platform.isWindows) {
      // macOS / Linux 都走 POSIX 文件锁：拿不到锁说明已有实例在跑，
      // 锁随进程退出自动释放。Linux 分身 UI 与 macOS 同构。
      final posixLock = _acquirePosixLock();
      if (posixLock == null) {
        return false;
      }
      _posixLock = posixLock;
    } else {
      final lock = _acquireLock();
      if (lock == null) {
        return false;
      }
      _lockHandle = lock;
    }

    for (var offset = 0; offset < _portRange; offset++) {
      final port = _port + offset;
      try {
        final server = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          port,
          shared: false,
        );
        _server = server;
        _port = port;
        _token = _randomToken();
        server.listen(
          _handleConnection,
          onError: (Object _) {},
          cancelOnError: false,
        );
        // 同步落盘：主实例对外可见之前，状态文件必须已经就位，否则后续
        // 启动只能退化成 Win32 激活，文件路径也没法转发。
        await _writeState();
        _startStateWatchdog();
        AppLogger.instance.info('Instance', '单实例监听端口：$port');
        return true;
      } on SocketException {
        continue;
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'Instance',
          '绑定单实例端口失败',
          error: error,
          stackTrace: stackTrace,
        );
        return true;
      }
    }
    AppLogger.instance.info('Instance', '单实例端口全部被占用，本次运行不会接收转发请求');
    return true;
  }

  /// 把文件路径转发给已经在运行的实例。
  ///
  /// 窗口激活已由 Win32 侧独立完成，这里只负责文件路径，所以一旦连不上就
  /// 快速失败：返回 false 后调用方仍会走 Win32 兜底或残留锁接管，用户不会
  /// 因为一次 IPC 往返失败而干等好几秒。
  Future<bool> forwardToRunning(List<String> paths) async {
    for (var attempt = 0; attempt < _forwardAttempts; attempt++) {
      final state = await _readState();
      if (state != null) {
        // 端口和令牌已知，连一次不上就别再空等。**不要删状态文件**：一旦
        // 删掉，本实例之后的所有启动都找不到转发通道，且主实例不会重写。
        return _sendTo(state, paths);
      }
      if (attempt + 1 < _forwardAttempts) {
        await Future<void>.delayed(_stateRetryDelay);
      }
    }
    return false;
  }

  Future<bool> _sendTo(
    ({String token, int port}) state,
    List<String> paths,
  ) async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        state.port,
        timeout: _connectTimeout,
      );
      final payload = jsonEncode(<String, Object>{
        'token': state.token,
        'paths': paths,
      });
      socket.write('$payload\n');
      await socket.flush();
      final response = await socket.first
          .timeout(_connectTimeout, onTimeout: () => Uint8List(0))
          .then((chunk) => utf8.decode(chunk));
      return response.trim() == 'ok';
    } catch (error) {
      AppLogger.instance.error('Instance', '转发文件到已有实例失败', error: error);
      return false;
    } finally {
      // flush/读取响应抛异常时也要释放句柄。
      socket?.destroy();
    }
  }

  /// 转发通道不可用时，用 Win32 找到并激活已经运行的窗口。
  ///
  /// 关键：**必须跳过本进程刚创建的窗口**。新进程与主实例用的是同一个窗口
  /// 类名和标题，直接 FindWindow 极可能命中自己；把它拉到前台后本进程又
  /// 立刻 exit，用户看到的就是「一闪而过」，而托盘里的主窗口始终没被显示。
  ///
  /// 返回 false 表示没有找到别的进程的窗口，调用方可以按残留锁处理。
  ///
  /// [windowTitle] 必须和原生 runner 建窗时的标题一致；默认是主终端的 `LGroup`。
  static Future<bool> activateRunningWindow({
    String windowTitle = 'LGroup',
  }) async {
    if (Platform.isMacOS) {
      try {
        return await _instanceChannel.invokeMethod<bool>(
              'activateRunningApp',
            ) ??
            false;
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'Instance',
          '激活已有窗口失败',
          error: error,
          stackTrace: stackTrace,
        );
        return false;
      }
    }
    if (!Platform.isWindows) {
      return false;
    }
    final className = _windowClassName.toNativeUtf16();
    final title = windowTitle.toNativeUtf16();
    final processId = malloc<Uint32>();
    try {
      final selfPid = GetCurrentProcessId();
      var window = 0;
      while (true) {
        // 遍历所有同名窗口，而不是只取第一个。
        window = FindWindowEx(0, window, className, title);
        if (window == 0) {
          return false;
        }
        processId.value = 0;
        GetWindowThreadProcessId(window, processId);
        if (processId.value == selfPid) {
          continue;
        }
        if (IsIconic(window) != 0) {
          ShowWindow(window, SW_RESTORE);
        } else {
          // 只有 SW_SHOW 能把被 SW_HIDE 隐藏到托盘的窗口重新显示出来。
          ShowWindow(window, SW_SHOW);
        }
        BringWindowToTop(window);
        // 借助前台窗口的线程输入队列，才能可靠地把窗口抢到前台。
        final foreground = GetForegroundWindow();
        final foregroundThread = GetWindowThreadProcessId(foreground, nullptr);
        final currentThread = GetCurrentThreadId();
        if (foregroundThread != 0 && foregroundThread != currentThread) {
          AttachThreadInput(currentThread, foregroundThread, TRUE);
          SetForegroundWindow(window);
          AttachThreadInput(currentThread, foregroundThread, FALSE);
        } else {
          SetForegroundWindow(window);
        }
        return true;
      }
    } catch (error) {
      AppLogger.instance.error('Instance', '激活已有窗口失败', error: error);
      return false;
    } finally {
      malloc.free(processId);
      malloc.free(className);
      malloc.free(title);
    }
  }

  /// 从命令行参数里挑出要打开的文件。
  static List<String> parseFileArguments(
    List<String> args, {
    Set<String> ignored = const <String>{},
  }) {
    final files = <String>[];
    for (final argument in args) {
      final value = argument.trim();
      if (value.isEmpty || value.startsWith('-') || ignored.contains(value)) {
        continue;
      }
      final file = File(value);
      if (!file.existsSync()) {
        continue;
      }
      files.add(p.normalize(p.absolute(file.path)));
    }
    return files;
  }

  /// macOS 用 POSIX 文件锁：拿不到锁说明已有实例在跑，锁随进程退出自动释放。
  RandomAccessFile? _acquirePosixLock() {
    try {
      _stateDirectory.createSync(recursive: true);
    } catch (_) {
      // 目录建不出来时下面会打不开锁文件，按「没有别的实例」处理。
    }
    RandomAccessFile? handle;
    try {
      handle = _lockFile.openSync(mode: FileMode.append);
      handle.lockSync(FileLock.exclusive);
      return handle;
    } on FileSystemException {
      handle?.closeSync();
      return null;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Instance',
        '获取单实例锁失败',
        error: error,
        stackTrace: stackTrace,
      );
      handle?.closeSync();
      return null;
    }
  }

  /// 独占打开锁文件；返回 null 表示已经有实例持有它。
  int? _acquireLock() {
    if (!Platform.isWindows) {
      return 1;
    }
    try {
      _stateDirectory.createSync(recursive: true);
    } catch (_) {
      // 目录建不出来时下面会打不开锁文件，按「没有别的实例」处理。
    }
    final name = _lockFile.path.toNativeUtf16();
    try {
      final handle = CreateFile(
        name,
        GENERIC_READ | GENERIC_WRITE,
        0,
        nullptr,
        OPEN_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        0,
      );
      if (handle == 0 || handle == -1) {
        return null;
      }
      return handle;
    } catch (error) {
      AppLogger.instance.error('Instance', '获取单实例锁失败', error: error);
      return null;
    } finally {
      malloc.free(name);
    }
  }

  Future<void> _handleConnection(Socket socket) async {
    final completer = Completer<String>();
    final buffer = StringBuffer();
    StreamSubscription<List<int>>? subscription;

    void completeLine([String value = '']) {
      if (!completer.isCompleted) {
        completer.complete(value);
      }
      // 首行到手后暂停读取，避免后续数据继续占用应用内存。
      subscription?.pause();
    }

    subscription = socket.listen(
      (chunk) {
        if (completer.isCompleted) {
          return;
        }
        if (buffer.length + chunk.length > 64 * 1024) {
          socket.destroy();
          completeLine();
          return;
        }
        buffer.write(utf8.decode(chunk, allowMalformed: true));
        final raw = buffer.toString();
        if (raw.contains('\n')) {
          completeLine(raw);
        }
      },
      onError: (Object _) => completeLine(),
      onDone: () => completeLine(buffer.toString()),
      cancelOnError: false,
    );

    try {
      final raw = await completer.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => '',
      );
      final line = raw.split('\n').first;
      if (line.trim().isEmpty) {
        return;
      }
      final decoded = jsonDecode(line);
      if (decoded is! Map) {
        return;
      }
      if (decoded['token'] != _token) {
        socket.write('denied\n');
        await socket.flush();
        return;
      }
      final rawPaths = decoded['paths'];
      final paths = <String>[
        if (rawPaths is List)
          for (final item in rawPaths)
            if (item is String && item.trim().isNotEmpty) item,
      ];
      // 先记录 / 触发窗口激活，再回 ok：次实例拿到成功响应时，主实例已经
      // 处理过这次启动请求。反过来（先回 ok 再激活）会留下一个竞态——
      // 次实例可能已经退出，主实例的待处理激活还没落下；回调登记得晚的
      // 场景下这次激活就会丢。
      _notifyActivation();
      socket.write('ok\n');
      await socket.flush();
      // 不带文件的启动（例如点击任务栏固定图标）同样要把主窗口从托盘拉回来；
      // 文件分发仍放在响应之后，避免处理函数阻塞转发方退出。
      _dispatch(paths);
    } catch (error) {
      AppLogger.instance.error('Instance', '处理转发请求失败', error: error);
    } finally {
      await subscription
          .cancel()
          .timeout(const Duration(seconds: 1), onTimeout: () {})
          .catchError((Object _) {});
      socket.destroy();
    }
  }

  void _dispatch(List<String> paths) {
    if (paths.isEmpty) {
      return;
    }
    final handler = _handler;
    if (handler == null) {
      _pendingRequests.add(paths);
      return;
    }
    handler(paths);
  }

  Future<void> _writeState() async {
    final token = _token;
    if (token == null) {
      return;
    }
    try {
      await _stateDirectory.create(recursive: true);
      await _stateFile.writeAsString(
        jsonEncode(<String, Object>{'token': token, 'port': _port}),
        flush: true,
      );
    } catch (error) {
      AppLogger.instance.error('Instance', '写入单实例状态文件失败', error: error);
    }
  }

  /// 状态文件可能被清理工具或旧版本逻辑删掉，而主实例启动时只写一次。
  /// 低频自检让它自愈，否则之后所有启动都找不到转发通道，文件路径也丢了。
  void _startStateWatchdog() {
    _stateWatchdog?.cancel();
    _stateWatchdog = Timer.periodic(const Duration(seconds: 30), (_) async {
      if (_token == null) {
        return;
      }
      try {
        if (!await _stateFile.exists()) {
          await _writeState();
          AppLogger.instance.info('Instance', '单实例状态文件缺失，已重新写入');
        }
      } catch (_) {
        // 自检失败不影响主流程，下一轮再试。
      }
    });
  }

  Future<({String token, int port})?> _readState() async {
    try {
      if (!await _stateFile.exists()) {
        return null;
      }
      final raw = await _stateFile.readAsString();
      if (raw.trim().isEmpty) {
        return null;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      final token = decoded['token'];
      final port = decoded['port'];
      if (token is! String || token.isEmpty || port is! num) {
        return null;
      }
      return (token: token, port: port.toInt());
    } catch (error) {
      AppLogger.instance.error('Instance', '读取单实例状态文件失败', error: error);
      return null;
    }
  }

  Future<void> _deleteState() async {
    try {
      if (await _stateFile.exists()) {
        await _stateFile.delete();
      }
    } catch (_) {
      // 状态文件删不掉不影响下一次启动。
    }
  }

  /// 转发失败、也找不到已运行窗口时，清理残留状态再尝试成为主实例。
  ///
  /// 锁文件靠进程句柄独占，进程异常退出后句柄会释放但文件可能残留，状态
  /// 文件里的端口/令牌也会变陈旧。若锁仍被别的进程独占，Windows 会拒绝
  /// 删除，重新获取锁依旧失败并返回 false，不会出现两个实例同时运行。
  Future<bool> retryAfterStaleLock() async {
    await _deleteState();
    try {
      if (await _lockFile.exists()) {
        await _lockFile.delete();
      }
    } catch (_) {
      // 删不掉说明确实还有进程持有它，交给下面的重新获取来判断。
    }
    return tryStartPrimary();
  }

  /// 释放监听端口与锁文件句柄。
  Future<void> dispose() async {
    _stateWatchdog?.cancel();
    _stateWatchdog = null;
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close();
    }
    final handle = _lockHandle;
    _lockHandle = null;
    if (handle != null) {
      CloseHandle(handle);
    }
    final posix = _posixLock;
    _posixLock = null;
    if (posix != null) {
      try {
        posix.unlockSync();
      } catch (_) {}
      try {
        posix.closeSync();
      } catch (_) {}
    }
  }

  String _randomToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return base64Url.encode(bytes);
  }
}
