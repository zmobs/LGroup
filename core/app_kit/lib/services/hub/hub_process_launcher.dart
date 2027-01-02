import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';

import '../chat/chat_credentials_store.dart';
import 'hub_relay_defaults.dart';

/// 读取 `<数据目录>/config.json` 或上一级 `config.json` 的 `hub` 区块。
///
/// 解析规则与桌面 `readHubConfigForDataDirectory` 一致：读失败/不存在返回空表。
Future<Map<String, dynamic>> readHubConfigForLauncher(
  Directory dataDirectory,
) async {
  final candidates = <File>[
    File('${dataDirectory.path}${Platform.pathSeparator}config.json'),
    File('${dataDirectory.parent.path}${Platform.pathSeparator}config.json'),
  ];
  for (final file in candidates) {
    try {
      if (!await file.exists()) {
        continue;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        final hub = decoded['hub'];
        if (hub is Map) {
          return hub.map((key, value) => MapEntry('$key', value));
        }
      }
    } on Object {
      continue;
    }
  }
  return const <String, dynamic>{};
}

/// 把 `config.json` 的 `hub` 区块转成 `lgroup-hub serve` 参数。
///
/// 字段缺失不传对应参数；空值/读失败不产生参数。
List<String> buildHubServeConfigArgs(Map<String, dynamic> hubConfig) {
  if (hubConfig.isEmpty) {
    return const <String>[];
  }
  final relay = _mapOf(hubConfig['relay']) ?? _mapOf(hubConfig['relayConfig']);
  final backup =
      _mapOf(hubConfig['backup']) ?? _mapOf(hubConfig['backupConfig']);
  final blob =
      _mapOf(hubConfig['blobStaging']) ??
      _mapOf(hubConfig['blobStage']) ??
      _mapOf(hubConfig['blobs']) ??
      _mapOf(hubConfig['blobStagingConfig']);
  final relayUrl =
      _firstString(<Object?>[
        hubConfig['relayUrl'],
        hubConfig['relay_url'],
        hubConfig['relayEndpoint'],
        relay?['url'],
        relay?['endpoint'],
        relay?['wsUrl'],
      ]) ??
      '';
  final relayToken =
      _firstString(<Object?>[
        hubConfig['relayToken'],
        hubConfig['relay_token'],
        relay?['token'],
      ]) ??
      '';
  final backupEnabled =
      hubConfig['backupEnabled'] == true ||
      hubConfig['backup_enabled'] == true ||
      backup?['enabled'] == true;
  final backupUrl =
      _firstString(<Object?>[
        hubConfig['backupUrl'],
        hubConfig['backup_url'],
        hubConfig['backupEndpoint'],
        backup?['url'],
        backup?['endpoint'],
      ]) ??
      '';
  final backupToken =
      _firstString(<Object?>[
        hubConfig['backupToken'],
        hubConfig['backup_token'],
        backup?['token'],
      ]) ??
      '';
  final backupInterval =
      _firstString(<Object?>[
        hubConfig['backupInterval'],
        hubConfig['backup_interval'],
        hubConfig['backupIntervalSeconds'],
        backup?['interval'],
        backup?['intervalSeconds'],
      ]) ??
      '';
  final blobUrl =
      _firstString(<Object?>[
        hubConfig['blobStageUrl'],
        hubConfig['blob_stage_url'],
        hubConfig['blobStagingEndpoint'],
        blob?['stagingEndpoint'],
        blob?['url'],
        blob?['endpoint'],
      ]) ??
      '';
  final blobToken =
      _firstString(<Object?>[
        hubConfig['blobStageToken'],
        hubConfig['blob_stage_token'],
        blob?['token'],
      ]) ??
      '';
  final blobThreshold =
      _firstString(<Object?>[
        hubConfig['blobStageThreshold'],
        hubConfig['blob_stage_threshold'],
        hubConfig['blobStageThresholdBytes'],
        blob?['thresholdBytes'],
        blob?['threshold'],
      ]) ??
      '';
  return <String>[
    if (relayUrl.isNotEmpty) ...<String>['--relay-url', relayUrl],
    if (relayToken.isNotEmpty) ...<String>['--relay-token', relayToken],
    if (backupEnabled || backupUrl.isNotEmpty) '--backup-enabled',
    if (backupUrl.isNotEmpty) ...<String>['--backup-url', backupUrl],
    if (backupToken.isNotEmpty) ...<String>['--backup-token', backupToken],
    if (backupInterval.isNotEmpty) ...<String>[
      '--backup-interval',
      backupInterval,
    ],
    if (blobUrl.isNotEmpty) ...<String>['--blob-stage-url', blobUrl],
    if (blobToken.isNotEmpty) ...<String>['--blob-stage-token', blobToken],
    if (blobThreshold.isNotEmpty) ...<String>[
      '--blob-stage-threshold',
      blobThreshold,
    ],
  ];
}

/// 未显式配置 `hub.relay` 时，用主终端终端凭据补齐 relay 地址与令牌。
///
/// 只读本地 `chat/credentials.json`；文件不存在或解不开时原样返回，
/// 不阻断 Hub 冷启动。
Future<Map<String, dynamic>> withHubRelayDefaults(
  Directory dataDirectory,
  Map<String, dynamic> hubConfig,
) async {
  final relay = _mapOf(hubConfig['relay']) ?? _mapOf(hubConfig['relayConfig']);
  final hasRelayUrl =
      _firstString(<Object?>[
        hubConfig['relayUrl'],
        hubConfig['relay_url'],
        hubConfig['relayEndpoint'],
        relay?['url'],
        relay?['endpoint'],
        relay?['wsUrl'],
      ]) !=
      null;
  final hasRelayToken =
      _firstString(<Object?>[
        hubConfig['relayToken'],
        hubConfig['relay_token'],
        relay?['token'],
      ]) !=
      null;
  if (hasRelayUrl && hasRelayToken) {
    return hubConfig;
  }
  try {
    final credentials = await ChatCredentialsStore(dataDirectory).read();
    if (credentials == null) {
      return hubConfig;
    }
    final next = Map<String, dynamic>.from(hubConfig);
    final nextRelay = Map<String, dynamic>.from(
      relay ?? const <String, dynamic>{},
    );
    if (!hasRelayUrl) {
      final url = hubRelayUrlForServerUrl(credentials.serverUrl);
      if (url != null && url.trim().isNotEmpty) {
        nextRelay['url'] = url;
      }
    }
    if (!hasRelayToken && credentials.token.trim().isNotEmpty) {
      nextRelay['token'] = credentials.token.trim();
    }
    if (nextRelay.isNotEmpty) {
      next['relay'] = nextRelay;
    }
    return next;
  } on Object {
    return hubConfig;
  }
}

String? _firstString(List<Object?> candidates) {
  for (final candidate in candidates) {
    if (candidate is String && candidate.trim().isNotEmpty) {
      return candidate.trim();
    }
    if (candidate is num) {
      return '$candidate';
    }
  }
  return null;
}

Map<String, dynamic>? _mapOf(Object? value) {
  if (value is Map) {
    return value.map((key, value) => MapEntry('$key', value));
  }
  return null;
}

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
    var configArgs = const <String>[];
    try {
      final hubConfig = await readHubConfigForLauncher(dataDirectory);
      final effective = await withHubRelayDefaults(dataDirectory, hubConfig);
      configArgs = buildHubServeConfigArgs(effective);
    } on Object {
      configArgs = const <String>[];
    }
    try {
      await Process.start(
        binary.path,
        <String>['serve', '--data-dir', dataDirectory.path, ...configArgs],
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
