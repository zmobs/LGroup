import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_chat_core/chat_models.dart';
import 'package:path/path.dart' as p;

import 'secret_unprotect.dart';

/// 凭据解析失败。[code] 给 CLI 的 JSON 信封用，[message] 直接给人看。
class SatelliteCredentialException implements Exception {
  const SatelliteCredentialException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 解析完成的主终端凭据。
class ResolvedSatelliteCredentials {
  const ResolvedSatelliteCredentials({
    required this.credentials,
    required this.dataDirectory,
    required this.source,
  });

  final ChatCredentials credentials;

  /// 实际使用的数据目录；显式传入凭据时为空串。
  final String dataDirectory;

  /// `flags` / `environment` / `file`，仅用于诊断输出。
  final String source;
}

const String kEnvServerUrl = 'DOBUILDER_SERVER_URL';
const String kEnvTerminalId = 'DOBUILDER_TERMINAL_ID';
const String kEnvTerminalToken = 'DOBUILDER_TERMINAL_TOKEN';
const String kEnvTerminalRoom = 'DOBUILDER_TERMINAL_ROOM';
const String kEnvDataDirectory = 'DOBUILDER_DATA_DIR';

const String _appFolderName = 'DoBuilder';
const String _configFileName = 'config.json';

/// 解析主终端凭据。
///
/// 优先级：显式参数（CLI flags）→ 环境变量 → `<数据目录>/chat/credentials.json`。
/// 显式参数必须三个一起给，避免半个凭据拼出误导性的 401。
Future<ResolvedSatelliteCredentials> resolveSatelliteCredentials({
  String? dataDirectory,
  String? serverUrl,
  String? terminalId,
  String? token,
  String? room,
  Map<String, String>? environment,
  bool? isWindows,
  bool? isMacOS,
}) async {
  final env = environment ?? Platform.environment;

  final flagServer = (serverUrl ?? '').trim();
  final flagTerminal = (terminalId ?? '').trim();
  final flagToken = (token ?? '').trim();
  final anyFlag =
      flagServer.isNotEmpty || flagTerminal.isNotEmpty || flagToken.isNotEmpty;
  final direct = _directCredentials(
    serverUrl: anyFlag ? flagServer : (env[kEnvServerUrl] ?? '').trim(),
    terminalId: anyFlag ? flagTerminal : (env[kEnvTerminalId] ?? '').trim(),
    token: anyFlag ? flagToken : (env[kEnvTerminalToken] ?? '').trim(),
    room: (room ?? env[kEnvTerminalRoom] ?? '').trim(),
    source: anyFlag ? 'flags' : 'environment',
    required: anyFlag || _hasAnyEnv(env),
  );
  if (direct != null) {
    return direct;
  }

  final resolvedDataDirectory = await resolveDataDirectory(
    explicit: dataDirectory,
    environment: env,
    isWindows: isWindows,
    isMacOS: isMacOS,
  );
  final file = File(p.join(resolvedDataDirectory, 'chat', 'credentials.json'));
  if (!await file.exists()) {
    throw SatelliteCredentialException(
      'missing_credentials',
      '没有找到主终端凭据：$file。请先在这台机器登录并配对，'
          '或用 --server-url / --terminal-id / --token 显式传入',
    );
  }

  Object? decoded;
  try {
    final raw = await file.readAsString();
    if (raw.trim().isEmpty) {
      throw const FormatException('凭据文件是空的');
    }
    decoded = jsonDecode(raw);
  } on Object catch (error) {
    throw SatelliteCredentialException(
      'unreadable_credentials',
      '读取主终端凭据失败：$error',
    );
  }
  if (decoded is! Map) {
    throw const SatelliteCredentialException(
      'unreadable_credentials',
      '主终端凭据文件不是 JSON 对象',
    );
  }

  final map = Map<String, dynamic>.from(decoded);
  final rawToken = map['token'];
  if (rawToken is String && rawToken.isNotEmpty) {
    try {
      map['token'] = unprotectSecretValue(rawToken, isWindows: isWindows);
    } on SecretUnprotectException catch (error) {
      throw SatelliteCredentialException(
        'unreadable_credentials',
        error.message,
      );
    }
  }
  final credentials = ChatCredentials.tryParse(map);
  if (credentials == null) {
    throw const SatelliteCredentialException(
      'unreadable_credentials',
      '主终端凭据缺少 serverUrl / terminalId / token，请重新配对',
    );
  }
  return ResolvedSatelliteCredentials(
    credentials: credentials,
    dataDirectory: resolvedDataDirectory,
    source: 'file',
  );
}

/// 数据目录优先级：显式参数 → 环境变量 → `config.json` 的 `dataDirectory` → 平台默认。
Future<String> resolveDataDirectory({
  String? explicit,
  Map<String, String>? environment,
  bool? isWindows,
  bool? isMacOS,
}) async {
  final env = environment ?? Platform.environment;
  final direct = (explicit ?? '').trim().isNotEmpty
      ? (explicit ?? '').trim()
      : (env[kEnvDataDirectory] ?? '').trim();
  if (direct.isNotEmpty) {
    return p.normalize(p.absolute(direct));
  }

  final root = defaultRootDirectory(
    environment: env,
    isWindows: isWindows,
    isMacOS: isMacOS,
  );
  final configured = await _readConfiguredDataDirectory(
    File(p.join(root, _configFileName)),
  );
  if (configured != null && configured.trim().isNotEmpty) {
    return p.normalize(p.absolute(configured));
  }
  return p.join(root, 'data');
}

/// 与根包 `AppConfig._defaultRootDirectory` 同口径。
String defaultRootDirectory({
  Map<String, String>? environment,
  bool? isWindows,
  bool? isMacOS,
}) {
  final env = environment ?? Platform.environment;
  final mac = isMacOS ?? Platform.isMacOS;
  if (mac) {
    final home = (env['HOME'] ?? '').trim();
    if (home.isNotEmpty) {
      return p.join(home, 'Library', 'Application Support', _appFolderName);
    }
  }
  final appData = (env['APPDATA'] ?? '').trim();
  if (appData.isNotEmpty) {
    return p.join(appData, _appFolderName);
  }
  final home = (env['USERPROFILE'] ?? env['HOME'] ?? '').trim();
  if (home.isNotEmpty) {
    return p.join(home, '.do_builder');
  }
  return p.join(Directory.current.path, _appFolderName);
}

Future<String?> _readConfiguredDataDirectory(File configFile) async {
  try {
    if (!await configFile.exists()) {
      return null;
    }
    final raw = await configFile.readAsString();
    if (raw.trim().isEmpty) {
      return null;
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      return null;
    }
    final value = decoded['dataDirectory'];
    return value is String && value.trim().isNotEmpty ? value : null;
  } on Object {
    // 配置损坏时退回默认目录，不影响凭据读取；应用自己的配置页会提示修复。
    return null;
  }
}

bool _hasAnyEnv(Map<String, String> env) {
  return (env[kEnvServerUrl] ?? '').trim().isNotEmpty ||
      (env[kEnvTerminalId] ?? '').trim().isNotEmpty ||
      (env[kEnvTerminalToken] ?? '').trim().isNotEmpty;
}

ResolvedSatelliteCredentials? _directCredentials({
  required String serverUrl,
  required String terminalId,
  required String token,
  required String room,
  required String source,
  required bool required,
}) {
  if (!required) {
    return null;
  }
  if (serverUrl.isEmpty || terminalId.isEmpty || token.isEmpty) {
    throw const SatelliteCredentialException(
      'missing_arguments',
      '显式凭据必须同时提供 serverUrl / terminalId / token（或三个环境变量）',
    );
  }
  final normalized = normalizeChatServerUrl(serverUrl);
  if (normalized.isEmpty) {
    throw SatelliteCredentialException(
      'invalid_arguments',
      '服务器地址不合法：$serverUrl',
    );
  }
  return ResolvedSatelliteCredentials(
    credentials: ChatCredentials(
      serverUrl: normalized,
      terminalId: terminalId,
      token: token,
      room: room.isEmpty ? kChatDefaultRoom : room,
    ),
    dataDirectory: '',
    source: source,
  );
}
