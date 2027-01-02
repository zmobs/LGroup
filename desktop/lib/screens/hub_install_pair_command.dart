import 'dart:convert';
import 'dart:io';

import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';

/// Hub 未运行时生成安装/配对命令的统一引导文案。
const String kHubNotRunningGuidance =
    '主终端服务未运行：请先启动主终端 Hub（登录自启或执行 '
    'core/hub_core/deploy 下的安装脚本），连接恢复后再生成安装/配对命令。';

/// Hub 已连接但还没拿到 hubId / hubKey 时的引导。
const String kHubIdentityUnavailableGuidance =
    'Hub 身份或公钥尚未就绪：请确认主终端服务运行中，点击「重新对账」后重试。';

/// Hub 状态里的身份/公钥格式不合法时的引导。
const String kHubInvalidIdentityGuidance =
    'Hub 配对参数不合法：请检查主终端 Hub 的 hubId / hubKey / hubKeyId 后重试。';

/// Hub 下发的配对参数 + 可选 relay/backup/blob-stage 透传参数。
///
/// 只保存非敏感与可选值；序列化时才拼进命令行，字段缺失时对应参数不传。
class HubPairOptions {
  const HubPairOptions({
    required this.hubId,
    required this.hubKey,
    this.hubKeyId = '',
    this.relayUrl = '',
    this.relayToken = '',
    this.backupEnabled = false,
    this.backupUrl = '',
    this.backupToken = '',
    this.backupInterval = '',
    this.blobStageUrl = '',
    this.blobStageToken = '',
    this.blobStageThreshold = '',
  });

  final String hubId;
  final String hubKey;
  final String hubKeyId;
  final String relayUrl;
  final String relayToken;
  final bool backupEnabled;
  final String backupUrl;
  final String backupToken;
  final String backupInterval;
  final String blobStageUrl;
  final String blobStageToken;
  final String blobStageThreshold;

  /// 可选 relay/backup/blob-stage 透传参数（kebab-case）。
  List<String> _optionalCliArgs() => <String>[
    if (relayUrl.trim().isNotEmpty) ...<String>['--relay-url', relayUrl],
    if (relayToken.trim().isNotEmpty) ...<String>['--relay-token', relayToken],
    if (backupEnabled || backupUrl.trim().isNotEmpty) ...<String>[
      '--backup-enabled',
    ],
    if (backupUrl.trim().isNotEmpty) ...<String>['--backup-url', backupUrl],
    if (backupToken.trim().isNotEmpty) ...<String>[
      '--backup-token',
      backupToken,
    ],
    if (backupInterval.trim().isNotEmpty) ...<String>[
      '--backup-interval',
      backupInterval,
    ],
    if (blobStageUrl.trim().isNotEmpty) ...<String>[
      '--blob-stage-url',
      blobStageUrl,
    ],
    if (blobStageToken.trim().isNotEmpty) ...<String>[
      '--blob-stage-token',
      blobStageToken,
    ],
    if (blobStageThreshold.trim().isNotEmpty) ...<String>[
      '--blob-stage-threshold',
      blobStageThreshold,
    ],
  ];

  /// 可选 relay/backup/blob-stage 透传参数（PascalCase）。
  List<String> _optionalPowershellArgs() => <String>[
    if (relayUrl.trim().isNotEmpty) ...<String>['-RelayUrl', relayUrl],
    if (relayToken.trim().isNotEmpty) ...<String>['-RelayToken', relayToken],
    if (backupEnabled || backupUrl.trim().isNotEmpty) ...<String>[
      '-BackupEnabled',
    ],
    if (backupUrl.trim().isNotEmpty) ...<String>['-BackupUrl', backupUrl],
    if (backupToken.trim().isNotEmpty) ...<String>['-BackupToken', backupToken],
    if (backupInterval.trim().isNotEmpty) ...<String>[
      '-BackupInterval',
      backupInterval,
    ],
    if (blobStageUrl.trim().isNotEmpty) ...<String>[
      '-BlobStageUrl',
      blobStageUrl,
    ],
    if (blobStageToken.trim().isNotEmpty) ...<String>[
      '-BlobStageToken',
      blobStageToken,
    ],
    if (blobStageThreshold.trim().isNotEmpty) ...<String>[
      '-BlobStageThreshold',
      blobStageThreshold,
    ],
  ];

  /// 安装脚本/worker 通用的 kebab-case 参数序列（不含可执行名）。
  List<String> cliArgs() => <String>[
    '--hub-id',
    hubId,
    '--hub-key',
    hubKey,
    if (hubKeyId.trim().isNotEmpty) ...<String>['--hub-key-id', hubKeyId],
    ..._optionalCliArgs(),
  ];

  /// Hub 卫星安装命令（带一次性 join code）的 kebab-case 参数序列。
  List<String> satelliteCliArgs(String hubJoinCode) => <String>[
    '--hub-id',
    hubId,
    '--hub-key',
    hubKey,
    if (hubKeyId.trim().isNotEmpty) ...<String>['--hub-key-id', hubKeyId],
    '--hub-join-code',
    hubJoinCode,
    ..._optionalCliArgs(),
  ];

  /// Windows PowerShell 安装脚本参数序列（PascalCase，不含开关名）。
  List<String> powershellArgs() => <String>[
    '-HubId',
    hubId,
    '-HubKey',
    hubKey,
    if (hubKeyId.trim().isNotEmpty) ...<String>['-HubKeyId', hubKeyId],
    ..._optionalPowershellArgs(),
  ];

  /// Hub 卫星安装命令（带一次性 join code）的 PascalCase 参数序列。
  List<String> satellitePowershellArgs(String hubJoinCode) => <String>[
    '-HubId',
    hubId,
    '-HubKey',
    hubKey,
    if (hubKeyId.trim().isNotEmpty) ...<String>['-HubKeyId', hubKeyId],
    '-HubJoinCode',
    hubJoinCode,
    ..._optionalPowershellArgs(),
  ];

  /// 目标设备上执行的 `dobuilder-agent hub pair ...` 命令（用于展示/手动兜底）。
  String pairCommand({
    String executable = 'dobuilder-agent',
    String configDir = '',
    String instance = '',
  }) {
    final args = <String>[
      executable,
      'hub',
      'pair',
      '--hub-id',
      _singleQuoteSh(hubId),
      '--hub-key',
      _singleQuoteSh(hubKey),
      if (hubKeyId.trim().isNotEmpty) ...<String>[
        '--hub-key-id',
        _singleQuoteSh(hubKeyId),
      ],
      if (configDir.trim().isNotEmpty) ...<String>[
        '--config-dir',
        _singleQuoteSh(configDir),
      ],
      if (instance.trim().isNotEmpty) ...<String>[
        '--instance',
        _singleQuoteSh(instance),
      ],
    ];
    return args.join(' ');
  }
}

/// 解析 Hub 配对参数的结果：要么 ready，要么给出明确引导（不生成命令）。
class HubPairResolution {
  const HubPairResolution.ready(this.options) : guidance = '';

  const HubPairResolution.unavailable(this.guidance) : options = null;

  final HubPairOptions? options;
  final String guidance;

  bool get isReady => options != null;
}

String? validateHubId(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    return 'hubId 不能为空';
  }
  if (!RegExp(r'^[A-Za-z0-9._:-]{1,128}$').hasMatch(trimmed)) {
    return 'hubId 格式非法（允许字母、数字与 . _ : -，最长 128 位）';
  }
  return null;
}

String? validateHubKey(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    return 'hubKey 不能为空';
  }
  try {
    final bytes = base64.decode(trimmed);
    if (bytes.length != 32) {
      return 'hubKey 必须是 32 字节 Ed25519 公钥（base64）';
    }
  } on FormatException {
    return 'hubKey 不是合法的 base64';
  }
  return null;
}

String? validateHubKeyId(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  if (!RegExp(r'^[A-Za-z0-9._:-]{1,64}$').hasMatch(trimmed)) {
    return 'hubKeyId 格式非法（允许字母、数字与 . _ : -，最长 64 位）';
  }
  return null;
}

/// 从 Hub 状态（`hub.status`）与 Hub 配置（`config.json` 的 `hub` 区块）解析
/// 配对参数；Hub 未运行或身份缺失/非法时返回明确引导而不是无效命令。
HubPairResolution resolveHubPairOptions({
  required bool connected,
  String hubId = '',
  String hubKey = '',
  String hubKeyId = '',
  Map<String, dynamic>? hubStatus,
  Map<String, dynamic>? hubConfig,
  String defaultRelayUrl = '',
  String defaultRelayToken = '',
}) {
  if (!connected) {
    return const HubPairResolution.unavailable(kHubNotRunningGuidance);
  }
  final status = hubStatus ?? const <String, dynamic>{};
  final config = hubConfig ?? const <String, dynamic>{};
  final resolvedId = _firstString(<Object?>[hubId, status['hubId']]) ?? '';
  final resolvedKey =
      _firstString(<Object?>[
        hubKey,
        status['hubKey'],
        status['hubPublicKey'],
      ]) ??
      '';
  final resolvedKeyId =
      _firstString(<Object?>[hubKeyId, status['hubKeyId']]) ?? '';
  if (resolvedId.isEmpty || resolvedKey.isEmpty) {
    return const HubPairResolution.unavailable(kHubIdentityUnavailableGuidance);
  }
  if (validateHubId(resolvedId) != null ||
      validateHubKey(resolvedKey) != null ||
      validateHubKeyId(resolvedKeyId) != null) {
    return const HubPairResolution.unavailable(kHubInvalidIdentityGuidance);
  }
  final relayConfig = _mapOf(config['relay']) ?? _mapOf(status['relay']);
  final backupConfig = _mapOf(config['backup']) ?? _mapOf(status['backup']);
  final blobConfig =
      _mapOf(config['blobStaging']) ??
      _mapOf(config['blobStage']) ??
      _mapOf(config['blobs']) ??
      _mapOf(status['blobs']);
  return HubPairResolution.ready(
    HubPairOptions(
      hubId: resolvedId,
      hubKey: resolvedKey,
      hubKeyId: resolvedKeyId,
      relayUrl:
          _firstString(<Object?>[
            config['relayUrl'],
            config['relay_url'],
            config['relayEndpoint'],
            status['relayUrl'],
            status['relayEndpoint'],
            relayConfig?['url'],
            relayConfig?['endpoint'],
            relayConfig?['wsUrl'],
            defaultRelayUrl,
          ]) ??
          '',
      relayToken:
          _firstString(<Object?>[
            config['relayToken'],
            config['relay_token'],
            status['relayToken'],
            relayConfig?['token'],
            defaultRelayToken,
          ]) ??
          '',
      backupEnabled:
          config['backupEnabled'] == true ||
          config['backup_enabled'] == true ||
          status['backupEnabled'] == true ||
          backupConfig?['enabled'] == true,
      backupUrl:
          _firstString(<Object?>[
            config['backupUrl'],
            config['backup_url'],
            config['backupEndpoint'],
            status['backupUrl'],
            status['backupEndpoint'],
            backupConfig?['url'],
            backupConfig?['endpoint'],
          ]) ??
          '',
      backupToken:
          _firstString(<Object?>[
            config['backupToken'],
            config['backup_token'],
            status['backupToken'],
            backupConfig?['token'],
          ]) ??
          '',
      backupInterval:
          _firstString(<Object?>[
            config['backupInterval'],
            config['backup_interval'],
            config['backupIntervalSeconds'],
            status['backupInterval'],
            backupConfig?['interval'],
            backupConfig?['intervalSeconds'],
          ]) ??
          '',
      blobStageUrl:
          _firstString(<Object?>[
            config['blobStageUrl'],
            config['blob_stage_url'],
            config['blobStagingEndpoint'],
            status['blobStageUrl'],
            blobConfig?['stagingEndpoint'],
            blobConfig?['url'],
            blobConfig?['endpoint'],
          ]) ??
          '',
      blobStageToken:
          _firstString(<Object?>[
            config['blobStageToken'],
            config['blob_stage_token'],
            status['blobStageToken'],
            blobConfig?['token'],
          ]) ??
          '',
      blobStageThreshold:
          _firstString(<Object?>[
            config['blobStageThreshold'],
            config['blob_stage_threshold'],
            config['blobStageThresholdBytes'],
            status['blobStageThreshold'],
            blobConfig?['thresholdBytes'],
            blobConfig?['threshold'],
          ]) ??
          '',
    ),
  );
}

/// 生成带 Hub 配对参数的一键安装命令；Hub 未运行/参数缺失时返回引导。
class HubInstallCommandResult {
  const HubInstallCommandResult.ready(this.command) : guidance = '';

  const HubInstallCommandResult.unavailable(this.guidance) : command = '';

  final String command;
  final String guidance;

  bool get isReady => command.isNotEmpty;
}

HubInstallCommandResult buildHubInstallCommandWithPairing({
  required String serverUrl,
  required String platform,
  required String code,
  String arch = '',
  required HubPairResolution pairing,
}) {
  final options = pairing.options;
  if (options == null) {
    return HubInstallCommandResult.unavailable(pairing.guidance);
  }
  final base = buildInstallCommand(
    serverUrl: serverUrl,
    platform: platform,
    code: code,
    arch: arch,
  );
  if (base.isEmpty) {
    return const HubInstallCommandResult.unavailable('该平台暂不支持一键安装命令，请手动配对。');
  }
  if (platform.trim() == 'windows') {
    final suffix = _quotePowerShellArgs(options.powershellArgs());
    if (base.endsWith('"')) {
      return HubInstallCommandResult.ready(
        '${base.substring(0, base.length - 1)} $suffix"',
      );
    }
    return HubInstallCommandResult.ready('$base $suffix');
  }
  final suffix = _quoteShellArgs(options.cliArgs());
  return HubInstallCommandResult.ready('$base $suffix');
}

/// 生成 Hub 模式（分身/空白设备）的一键安装命令：
/// 云端一次性安装码换产物票 + 本地 Hub 一次性 join code 完成首次握手 pin。
///
/// 必填 `serverUrl` / `installCode` / `platform` / `hubId` / `hubKey` /
/// `hubJoinCode`；可选 `arch` / `hubKeyId` / relay/backup/blob 透传参数。
/// 必填缺失、平台不支持或 Hub 配对参数为空时返回空串。
String buildHubSatelliteInstallCommand({
  required String serverUrl,
  required String installCode,
  required String platform,
  required String hubId,
  required String hubKey,
  required String hubJoinCode,
  String hubKeyId = '',
  String arch = '',
  String relayUrl = '',
  String relayToken = '',
  bool backupEnabled = false,
  String backupUrl = '',
  String backupToken = '',
  String backupInterval = '',
  String blobStageUrl = '',
  String blobStageToken = '',
  String blobStageThreshold = '',
}) {
  final server = serverUrl.trim().replaceFirst(RegExp(r'/+$'), '');
  final normalizedCode = installCode.trim();
  final normalizedPlatform = platform.trim();
  final normalizedArch = arch.trim();
  final resolvedHubId = hubId.trim();
  final resolvedHubKey = hubKey.trim();
  final resolvedJoinCode = hubJoinCode.trim();
  if (server.isEmpty ||
      normalizedCode.isEmpty ||
      resolvedHubId.isEmpty ||
      resolvedHubKey.isEmpty ||
      resolvedJoinCode.isEmpty ||
      !kInstallCommandPlatforms.contains(normalizedPlatform)) {
    return '';
  }
  final options = HubPairOptions(
    hubId: resolvedHubId,
    hubKey: resolvedHubKey,
    hubKeyId: hubKeyId.trim(),
    relayUrl: relayUrl.trim(),
    relayToken: relayToken.trim(),
    backupEnabled: backupEnabled,
    backupUrl: backupUrl.trim(),
    backupToken: backupToken.trim(),
    backupInterval: backupInterval.trim(),
    blobStageUrl: blobStageUrl.trim(),
    blobStageToken: blobStageToken.trim(),
    blobStageThreshold: blobStageThreshold.trim(),
  );
  if (normalizedPlatform == 'windows') {
    final psUrl = '$server/api/artifacts/install.ps1';
    final args = <String>[
      '-Server',
      server,
      '-InstallCode',
      normalizedCode,
      '-Platform',
      normalizedPlatform,
      if (normalizedArch.isNotEmpty) ...<String>['-Arch', normalizedArch],
      ...options.satellitePowershellArgs(resolvedJoinCode),
    ];
    return 'powershell -NoProfile -ExecutionPolicy Bypass -Command '
        '"& ([scriptblock]::Create((irm ${_singleQuotePs(psUrl)}))) '
        '${_quotePowerShellArgs(args)}"';
  }
  final scriptUrl = '$server/api/artifacts/install.sh';
  final args = <String>[
    '--server',
    server,
    '--install-code',
    normalizedCode,
    '--platform',
    normalizedPlatform,
    if (normalizedArch.isNotEmpty) ...<String>['--arch', normalizedArch],
    ...options.satelliteCliArgs(resolvedJoinCode),
  ];
  return 'curl -fsSL ${_singleQuoteSh(scriptUrl)} | bash -s -- '
      '${_quoteShellArgs(args)}';
}

/// 读取 `<数据目录>/config.json` 或上一级 `config.json` 里的 `hub` 区块。
///
/// 桌面主程序默认数据目录是 `%APPDATA%/DoBuilder/data`，配置文件在上一级
/// `%APPDATA%/DoBuilder/config.json`；测试/自定义目录也可能直接放在数据目录内。
Future<Map<String, dynamic>> readHubConfigForDataDirectory(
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

String _singleQuoteSh(String value) => "'${value.replaceAll("'", r"'\''")}'";

String _singleQuotePs(String value) => "'${value.replaceAll("'", "''")}'";

String _quoteShellArgs(List<String> args) {
  final out = <String>[];
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg.startsWith('--')) {
      out.add(arg);
      continue;
    }
    out.add(_singleQuoteSh(arg));
  }
  return out.join(' ');
}

String _quotePowerShellArgs(List<String> args) {
  final out = <String>[];
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg.startsWith('-')) {
      out.add(arg);
      continue;
    }
    out.add(_singleQuotePs(arg));
  }
  return out.join(' ');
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
