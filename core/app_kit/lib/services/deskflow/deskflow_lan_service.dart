import 'dart:async';
import 'dart:io';

import '../../core/app_logger.dart';
import '../../core/pending_save_registry.dart';
import '../../core/process_tree.dart';

/// 一台可以接入键鼠共享的分身。
class DeskflowPeer {
  const DeskflowPeer({
    required this.slotId,
    required this.label,
    required this.ip,
    this.botId = '',
  });

  /// 名额 id，用来生成稳定的屏幕名。
  final String slotId;

  /// 界面展示名。
  final String label;

  /// 分身上报的局域网 IP（只用于挑主端网卡，不直接写进 Deskflow 配置）。
  final String ip;

  /// 分身助手的 id；主端派发 client 启动任务时要用。
  final String botId;

  String get screenName => DeskflowLanService.screenNameFor(slotId);
}

/// 主端键鼠共享（Deskflow server）的本地进程管理。
///
/// 只做三件事：代写隔离的 Deskflow 配置、按配置启动/停止 `deskflow-core`、
/// 把失败原因整理成可展示的文案。配对、权限与跨网限制仍由调用方提示。
///
/// 刻意不走 `app.invoke`：`deskflow-core server` 常驻不退出，而受控调用会等待
/// 退出并受超时约束；这里需要持有进程句柄以便「停止共享」。
class DeskflowLanService {
  DeskflowLanService({
    required this.dataDirectory,
    required this.resolveExecutable,
  });

  final Directory dataDirectory;
  final Future<String?> Function() resolveExecutable;

  Process? _server;
  final List<String> _logTail = <String>[];
  final List<DeskflowPeer> _activePeers = <DeskflowPeer>[];
  static const int _logTailLimit = 12;

  static const String _tag = 'DeskflowLan';
  static const String _shutdownId = 'deskflow.server';

  /// 主端自身在配置里的屏幕名。
  static const String selfScreenName = 'lgroup-main';

  /// 最多同时接入 4 台分身（对应四个方向）。
  static const int maxPeers = 4;

  bool get isServerRunning => _server != null;

  /// 本次 server 接入的分身；停止时用来通知它们停掉 client。
  List<DeskflowPeer> get activePeers =>
      List<DeskflowPeer>.unmodifiable(_activePeers);

  /// 最近一次启动尝试的 Deskflow 日志尾部，给诊断面板看。
  String get lastLog => _logTail.join('\n');

  String get serverConfigPath => _serverConfigFile.path;

  String get linksConfigPath => _serverLinksFile.path;

  /// 24800 是否已有程序在监听；用于启动前占用检查与启动后自检。
  Future<bool> isPortListening({String host = '127.0.0.1'}) async {
    try {
      final socket = await Socket.connect(
        host,
        24800,
        timeout: const Duration(milliseconds: 600),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 选出与分身同网段的本机 IPv4；同网段优先，否则退回第一个私有地址。
  Future<String?> resolveLocalHostFor(List<DeskflowPeer> peers) async {
    final target = peers.isEmpty ? '' : peers.first.ip.trim();
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    String? fallback;
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        final ip = address.address;
        if (ip.startsWith('127.')) {
          continue;
        }
        if (fallback == null && isPrivateIpv4(ip)) {
          fallback = ip;
        }
        if (sameSubnet24(ip, target)) {
          return ip;
        }
      }
    }
    return fallback;
  }

  /// 是否是同一 /24 网段（只接受 IPv4）。
  static bool sameSubnet24(String a, String b) {
    final pa = a.trim().split('.');
    final pb = b.trim().split('.');
    if (pa.length != 4 || pb.length != 4) {
      return false;
    }
    for (var i = 0; i < 4; i++) {
      if (int.tryParse(pa[i]) == null || int.tryParse(pb[i]) == null) {
        return false;
      }
    }
    return pa[0] == pb[0] && pa[1] == pb[1] && pa[2] == pb[2];
  }

  static bool isPrivateIpv4(String ip) {
    final parts = ip.trim().split('.');
    if (parts.length != 4) {
      return false;
    }
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    if (a == null || b == null) {
      return false;
    }
    if (a == 10) {
      return true;
    }
    if (a == 192 && b == 168) {
      return true;
    }
    return a == 172 && b >= 16 && b <= 31;
  }

  /// 生成稳定的屏幕名：只保留 `[a-z0-9-]`，并以 `lgroup-` 前缀。
  static String screenNameFor(String slotId) {
    final normalized = slotId
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9-]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final base = normalized.isEmpty ? 'unknown' : normalized;
    return 'lgroup-$base';
  }

  /// Deskflow 1.27 的全局配置：屏幕（computer）在这里声明，links 指向独立文件。
  ///
  /// 1.27 起 `screens` 段不再从服务端外部配置读取；屏幕名必须写成
  /// `[computer_<name>]`，并把 `links` 放到 `externalConfigFile`。
  static String buildServerConfig(
    List<DeskflowPeer> peers, {
    String selfName = selfScreenName,
    required String linksFilePath,
  }) {
    _requirePeers(peers);
    final buffer = StringBuffer()
      ..writeln('[core]')
      ..writeln('computerName=$selfName')
      ..writeln()
      ..writeln('[server]')
      ..writeln('externalConfig=true')
      ..writeln('externalConfigFile=${_forwardSlashes(linksFilePath)}')
      ..writeln()
      // TLS 关：1.27 的 headless client 要求预先信任对端指纹，GUI 之外的
      // 信任存储不可写；已配对的局域网设备用明文连接，否则会直接连不上。
      ..writeln('[security]')
      ..writeln('tlsEnabled=false')
      ..writeln()
      ..writeln('[computer_$selfName]')
      ..writeln('name=$selfName');
    for (final peer in peers) {
      buffer
        ..writeln()
        ..writeln('[computer_${peer.screenName}]')
        ..writeln('name=${peer.screenName}');
    }
    return buffer.toString();
  }

  /// 服务端外部配置：只放 links 与热键；屏幕名已在全局配置里声明。
  static String buildServerLinksConfig(
    List<DeskflowPeer> peers, {
    String selfName = selfScreenName,
  }) {
    _requirePeers(peers);
    const directions = <String>['right', 'up', 'left', 'down'];
    const reverse = <String, String>{
      'right': 'left',
      'left': 'right',
      'up': 'down',
      'down': 'up',
    };
    final buffer = StringBuffer()
      ..writeln('section: links')
      ..writeln('    $selfName:');
    for (var i = 0; i < peers.length; i++) {
      buffer.writeln('        ${directions[i]} = ${peers[i].screenName}');
    }
    for (var i = 0; i < peers.length; i++) {
      final peer = peers[i];
      buffer
        ..writeln('    ${peer.screenName}:')
        ..writeln('        ${reverse[directions[i]]} = $selfName');
    }
    buffer
      ..writeln('end')
      ..writeln()
      ..writeln('section: options')
      ..writeln('    keystroke(control+alt+Left) = switchToScreen($selfName)')
      ..writeln('    keystroke(control+alt+Right) = switchInDirection(right)')
      ..writeln('    keystroke(control+alt+Up) = switchInDirection(up)')
      ..writeln('    keystroke(control+alt+Down) = switchInDirection(down)')
      ..writeln('end');
    return buffer.toString();
  }

  static void _requirePeers(List<DeskflowPeer> peers) {
    if (peers.isEmpty || peers.length > maxPeers) {
      throw ArgumentError('接入分身数量必须在 1–$maxPeers 之间');
    }
  }

  static String _forwardSlashes(String path) => path.replaceAll('\\', '/');

  /// 分身配置：主端地址与稳定屏幕名都在这里，不依赖 Deskflow GUI 设置。
  static String buildClientConfig({
    required String slotId,
    required String remoteHost,
  }) {
    return <String>[
      '[core]',
      'computerName=${screenNameFor(slotId)}',
      '',
      '[client]',
      'remoteHost=$remoteHost',
      '',
      '[security]',
      'tlsEnabled=false',
      '',
    ].join('\n');
  }

  File get _serverConfigFile => File(
    '${dataDirectory.path}${Platform.pathSeparator}deskflow'
    '${Platform.pathSeparator}server.conf',
  );

  File get _serverLinksFile => File(
    '${dataDirectory.path}${Platform.pathSeparator}deskflow'
    '${Platform.pathSeparator}server-links.conf',
  );

  /// 启动主端 server；已在运行时先停再起，避免端口占用。
  Future<void> startServer(List<DeskflowPeer> peers) async {
    if (peers.isEmpty || peers.length > maxPeers) {
      throw const DeskflowLanException('请选择 1 到 4 台在线分身');
    }
    await stopServer();
    // 端口可能刚被上一个实例释放；等一小会儿再判断是否被别的程序占用。
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (await isPortListening()) {
      // 上次应用异常退出 / 被强制结束可能留下我们自己启动的 deskflow-core server；
      // 只清理命令行里带本应用 server.conf 的遗留进程，其它程序占用仍按失败处理。
      if (await _reclaimStaleServer()) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (await isPortListening()) {
        throw const DeskflowLanException(
          'TCP 24800 已被占用：可能已有 Deskflow 或其他程序在监听，先关闭它再试',
        );
      }
    }

    final executable = await resolveExecutable();
    if (executable == null || executable.isEmpty) {
      throw const DeskflowLanException('本机未安装 Deskflow，请先到「应用」页安装');
    }

    final linksFile = _serverLinksFile;
    await linksFile.parent.create(recursive: true);
    await linksFile.writeAsString(buildServerLinksConfig(peers), flush: true);
    final file = _serverConfigFile;
    await file.writeAsString(
      buildServerConfig(peers, linksFilePath: linksFile.path),
      flush: true,
    );

    _logTail.clear();
    final Process process;
    try {
      process = await Process.start(
        executable,
        <String>['server', '-s', file.path],
        workingDirectory: file.parent.path,
        runInShell: false,
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        _tag,
        '启动 Deskflow 主控失败',
        error: error,
        stackTrace: stackTrace,
      );
      throw DeskflowLanException('启动 Deskflow 主控失败：$error');
    }

    process.stdout
        .transform(systemEncoding.decoder)
        .listen((line) => _appendLog(line));
    process.stderr
        .transform(systemEncoding.decoder)
        .listen((line) => _appendLog(line));

    // 1.5s 内退出说明配置/权限有问题；把日志尾部带回界面。
    final exited = await Future.any<bool>(<Future<bool>>[
      process.exitCode.then((_) => true),
      Future<bool>.delayed(const Duration(milliseconds: 1500), () => false),
    ]);
    if (exited) {
      final tail = _logTail.isEmpty ? '' : '：${_logTail.last}';
      throw DeskflowLanException('Deskflow 主控启动失败$tail');
    }

    // 进程没退出不代表 server 真的起来了：确认 24800 已监听，否则带回日志。
    final localHost = await resolveLocalHostFor(peers);
    var listening = false;
    for (var i = 0; i < 6; i++) {
      if (await isPortListening() ||
          (localHost != null && await isPortListening(host: localHost))) {
        listening = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    if (!listening) {
      await killProcessTree(process);
      final tail = lastLog.isEmpty ? '' : '：$lastLog';
      throw DeskflowLanException('Deskflow 主控没有在 24800 端口监听$tail');
    }

    _server = process;
    _activePeers
      ..clear()
      ..addAll(peers);
    // 正常情况下托盘「退出」会先 flushAll；这里挂上停止主控，避免直接退出进程
    // 时把 deskflow-core 留在后台占着 24800。
    PendingSaveRegistry.register(_shutdownId, () => stopServer());
    AppLogger.instance.info(_tag, 'Deskflow 主控已启动：${peers.length} 台分身');
  }

  /// 停止主端 server；没有运行时是空操作。
  Future<void> stopServer() async {
    PendingSaveRegistry.unregister(_shutdownId);
    final process = _server;
    _server = null;
    _activePeers.clear();
    if (process == null) {
      return;
    }
    await killProcessTree(process);
    AppLogger.instance.info(_tag, 'Deskflow 主控已停止');
  }

  /// 清理上次运行遗留、仍占着 24800 的本应用主控进程。
  ///
  /// 只处理命令行同时包含 deskflow 与本应用 `server.conf` 路径的监听进程，
  /// 用户自己开的 Deskflow 或其它程序不会被误杀。
  Future<bool> _reclaimStaleServer() async {
    final pids = await _listeningPids();
    if (pids.isEmpty) {
      return false;
    }
    final normalizedConfig = _serverConfigFile.path
        .replaceAll('\\', '/')
        .toLowerCase();
    var killed = false;
    for (final pid in pids) {
      final commandLine = await _commandLineOf(pid);
      final normalizedCmd = commandLine.replaceAll('\\', '/').toLowerCase();
      if (!normalizedCmd.contains('deskflow') ||
          !normalizedCmd.contains(normalizedConfig)) {
        AppLogger.instance.warn(
          _tag,
          'TCP 24800 被其它进程占用：pid=$pid cmd=$commandLine',
        );
        continue;
      }
      final ok = await _killPidTree(pid);
      AppLogger.instance.info(
        _tag,
        ok
            ? '已清理上次遗留的 Deskflow 主控进程 pid=$pid'
            : '清理遗留 Deskflow 主控进程失败 pid=$pid',
      );
      killed = killed || ok;
    }
    return killed;
  }

  Future<List<int>> _listeningPids() async {
    final pids = <int>[];
    try {
      if (Platform.isWindows) {
        final result = await Process.run('netstat', <String>[
          '-ano',
          '-p',
          'tcp',
        ]);
        if (result.exitCode != 0) {
          return pids;
        }
        for (final line in '${result.stdout}'.split('\n')) {
          final parts = line.trim().split(RegExp(r'\s+'));
          if (parts.length < 5) {
            continue;
          }
          if (parts[1].endsWith(':24800') &&
              parts[3].toUpperCase() == 'LISTENING') {
            final pid = int.tryParse(parts.last);
            if (pid != null && !pids.contains(pid)) {
              pids.add(pid);
            }
          }
        }
        return pids;
      }
      final result = await Process.run('lsof', <String>[
        '-nP',
        '-iTCP:24800',
        '-sTCP:LISTEN',
        '-t',
      ]);
      if (result.exitCode != 0) {
        return pids;
      }
      for (final line in '${result.stdout}'.split('\n')) {
        final pid = int.tryParse(line.trim());
        if (pid != null && !pids.contains(pid)) {
          pids.add(pid);
        }
      }
    } catch (_) {
      // 查询工具不可用时按未找到处理，后续仍走「端口被占用」报错。
    }
    return pids;
  }

  Future<String> _commandLineOf(int pid) async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('powershell', <String>[
          '-NoProfile',
          '-Command',
          "(Get-CimInstance Win32_Process -Filter 'ProcessId=$pid').CommandLine",
        ]);
        return result.exitCode == 0 ? '${result.stdout}'.trim() : '';
      }
      final result = await Process.run('ps', <String>[
        '-p',
        '$pid',
        '-o',
        'command=',
      ]);
      return result.exitCode == 0 ? '${result.stdout}'.trim() : '';
    } catch (_) {
      return '';
    }
  }

  Future<bool> _killPidTree(int pid) async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('taskkill', <String>[
          '/PID',
          '$pid',
          '/T',
          '/F',
        ]);
        return result.exitCode == 0;
      }
      final result = await Process.run('kill', <String>['-9', '$pid']);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  void _appendLog(String line) {
    final text = line.trim();
    if (text.isEmpty) {
      return;
    }
    _logTail.add(text);
    if (_logTail.length > _logTailLimit) {
      _logTail.removeAt(0);
    }
  }
}

class DeskflowLanException implements Exception {
  const DeskflowLanException(this.message);

  final String message;

  @override
  String toString() => message;
}
