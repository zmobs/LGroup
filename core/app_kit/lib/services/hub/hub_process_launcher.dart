import 'dart:async';
import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';

/// 拉起主终端 Hub daemon 的结果。
enum HubLaunchStatus {
  /// 服务已经在运行（控制端点健康检查通过）。
  alreadyRunning,

  /// 找到了可执行文件并成功拉起，控制端点已就绪。
  started,

  /// 未找到 lgroup-hub 可执行文件，需要先运行安装脚本 / 构建产物。
  notInstalled,

  /// 找到并尝试启动，但超时未就绪或启动失败。
  failed,
}

class HubLaunchResult {
  const HubLaunchResult({
    required this.status,
    required this.message,
    this.binaryPath = '',
  });

  final HubLaunchStatus status;
  final String message;
  final String binaryPath;

  bool get isReady =>
      status == HubLaunchStatus.alreadyRunning ||
      status == HubLaunchStatus.started;
}

/// 桌面 UI 侧的主终端服务拉起器：发现 Hub 未运行时按约定位置查找
/// `lgroup-hub` 可执行文件并以独立进程启动（`serve --data-dir <数据目录>`），
/// 等待回环控制端点就绪；找不到时返回明确的安装引导文案。
///
/// 只负责"拉起"，服务安装 / 登录自启 / 守护重启仍由
/// `core/hub_core/deploy/` 的脚本负责（与分身 daemon 同套生命周期）。
class HubProcessLauncher {
  HubProcessLauncher({
    this.readyTimeout = const Duration(seconds: 8),
    this.healthTimeout = const Duration(seconds: 1),
  });

  final Duration readyTimeout;
  final Duration healthTimeout;

  /// 检查 Hub 是否运行；未运行则尝试拉起。
  Future<HubLaunchResult> ensureRunning(Directory dataDirectory) async {
    final paths = HubPaths(dataDirectory.path);
    if (await _healthy(paths)) {
      return const HubLaunchResult(
        status: HubLaunchStatus.alreadyRunning,
        message: '主终端服务已在运行',
      );
    }
    final binary = findBinary();
    if (binary == null) {
      return HubLaunchResult(
        status: HubLaunchStatus.notInstalled,
        message: _notInstalledMessage(),
      );
    }
    try {
      await Process.start(
        binary.path,
        <String>['serve', '--data-dir', dataDirectory.path],
        workingDirectory: binary.parent.parent.path,
        mode: ProcessStartMode.detached,
      );
    } on Object catch (error) {
      return HubLaunchResult(
        status: HubLaunchStatus.failed,
        message: '启动主终端服务失败：$error',
        binaryPath: binary.path,
      );
    }
    final deadline = DateTime.now().add(readyTimeout);
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      if (await _healthy(paths)) {
        return HubLaunchResult(
          status: HubLaunchStatus.started,
          message: '主终端服务已启动',
          binaryPath: binary.path,
        );
      }
    }
    return HubLaunchResult(
      status: HubLaunchStatus.failed,
      message: '启动主终端服务超时：控制端点未就绪（${binary.path}）',
      binaryPath: binary.path,
    );
  }

  Future<bool> _healthy(HubPaths paths) async {
    final client = HubControlClient(paths, timeout: healthTimeout);
    try {
      final health = await client.health();
      return health['ok'] != false && health.isNotEmpty;
    } on Object {
      return false;
    } finally {
      client.close();
    }
  }

  /// 按优先顺序查找可执行文件：环境变量 → 安装目录 → 运行目录/仓库产物目录。
  File? findBinary() {
    final exeName = Platform.isWindows ? 'lgroup-hub.exe' : 'lgroup-hub';
    final candidates = <String>[
      ..._fromEnv(exeName),
      ..._installedCandidates(exeName),
      ..._devCandidates(exeName),
    ];
    for (final path in candidates) {
      final file = File(path);
      if (file.existsSync()) {
        return file;
      }
    }
    return null;
  }

  List<String> _fromEnv(String exeName) {
    final raw = Platform.environment['LGROUP_HUB_BINARY']?.trim() ?? '';
    if (raw.isEmpty) {
      return const <String>[];
    }
    return <String>[raw, _join(raw, 'bin', exeName), _join(raw, exeName)];
  }

  List<String> _installedCandidates(String exeName) {
    if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA']?.trim() ?? '';
      if (localAppData.isEmpty) {
        return const <String>[];
      }
      return <String>[
        _join(localAppData, 'Programs', 'LGroupHub', 'bin', exeName),
      ];
    }
    final home =
        (Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'])
            ?.trim() ??
        '';
    if (home.isEmpty) {
      return const <String>[];
    }
    if (Platform.isMacOS) {
      return <String>[
        _join(
          home,
          'Library',
          'Application Support',
          'LGroupHub',
          'bin',
          exeName,
        ),
      ];
    }
    return <String>[_join(home, '.local', 'opt', 'lgroup-hub', 'bin', exeName)];
  }

  List<String> _devCandidates(String exeName) {
    final roots = <String>{
      File(Platform.resolvedExecutable).parent.path,
      Directory.current.path,
    };
    final result = <String>[];
    for (final root in roots) {
      var current = Directory(root);
      for (var depth = 0; depth < 8; depth++) {
        result.add(_join(current.path, 'dist', 'hub', 'bin', exeName));
        result.add(
          _join(current.path, 'desktop', 'dist', 'hub', 'bin', exeName),
        );
        result.add(_join(current.path, 'hub', 'bin', exeName));
        final parent = current.parent;
        if (parent.path == current.path) {
          break;
        }
        current = parent;
      }
    }
    return result;
  }

  static String _join(
    String base, [
    String? part1,
    String? part2,
    String? part3,
    String? part4,
    String? part5,
  ]) {
    final sep = Platform.pathSeparator;
    final parts = <String>[base, ?part1, ?part2, ?part3, ?part4, ?part5];
    return _concat(parts, sep);
  }

  static String _concat(List<String> parts, String sep) {
    final buffer = StringBuffer();
    for (final part in parts) {
      if (part.isEmpty) {
        continue;
      }
      if (buffer.isNotEmpty &&
          !buffer.toString().endsWith(sep) &&
          !part.startsWith(sep)) {
        buffer.write(sep);
      }
      buffer.write(part);
    }
    return buffer.toString();
  }

  static String _notInstalledMessage() {
    if (Platform.isWindows) {
      return '主终端服务未运行：未找到 lgroup-hub 可执行文件。'
          '请先构建并安装主终端服务（scripts/build_hub_cli.ps1 后运行 '
          'core/hub_core/deploy/windows/install.ps1）。';
    }
    if (Platform.isMacOS) {
      return '主终端服务未运行：未找到 lgroup-hub 可执行文件。'
          '请先构建并安装主终端服务（scripts/build_hub_cli.sh 后运行 '
          'core/hub_core/deploy/macos/install.sh --binary dist/hub）。';
    }
    return '主终端服务未运行：未找到 lgroup-hub 可执行文件。'
        '请先构建并安装主终端服务（scripts/build_hub_cli.sh 后运行 '
        'core/hub_core/deploy/linux/install.sh --binary dist/hub）。';
  }
}
