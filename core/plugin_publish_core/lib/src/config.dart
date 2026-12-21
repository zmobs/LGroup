import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'errors.dart';

/// 与客户端 `kDefaultChatServerUrl` 保持一致；CLI 不依赖 Flutter 包。
const String defaultMarketServerUrl = 'https://chat.laizutuan.com';

/// GitHub REST API 默认地址。
const String defaultGitHubApiBase = 'https://api.github.com';

/// 把用户填的 Worker 地址归一化：允许省略 scheme，去掉尾部斜杠与查询串。
String normalizeServerUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  var candidate = trimmed;
  if (!candidate.contains('://')) {
    candidate = 'https://$candidate';
  }
  final uri = Uri.tryParse(candidate);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return '';
  }
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  return uri.replace(path: path, query: null, fragment: null).toString();
}

/// `pluginctl` 的运行配置：数据目录、市场地址、令牌与超时。
///
/// 令牌只从环境变量或 `~/.config/dobuilder/` 下的单行文件读，不接受命令行参数
/// （会进进程列表与 shell 历史）。Flutter 端另有保险箱/DPAPI 路径，CLI 不复用。
final class PublishConfig {
  const PublishConfig({
    required this.dataDirectory,
    required this.marketServerUrl,
    required this.githubApiBase,
    this.githubToken,
    this.marketAdminToken,
    this.homeDirectory,
    this.requestTimeout = const Duration(seconds: 30),
    this.pollInterval = const Duration(seconds: 10),
    this.buildTimeout = const Duration(minutes: 30),
  });

  final Directory dataDirectory;
  final String marketServerUrl;
  final String githubApiBase;
  final String? githubToken;
  final String? marketAdminToken;
  final Directory? homeDirectory;
  final Duration requestTimeout;
  final Duration pollInterval;
  final Duration buildTimeout;

  File get registryFile =>
      File(p.join(dataDirectory.path, 'plugin_repos.json'));

  PublishConfig copyWith({
    Directory? dataDirectory,
    String? marketServerUrl,
    String? githubApiBase,
    String? githubToken,
    String? marketAdminToken,
    Duration? requestTimeout,
    Duration? pollInterval,
    Duration? buildTimeout,
  }) {
    return PublishConfig(
      dataDirectory: dataDirectory ?? this.dataDirectory,
      marketServerUrl: marketServerUrl ?? this.marketServerUrl,
      githubApiBase: githubApiBase ?? this.githubApiBase,
      githubToken: githubToken ?? this.githubToken,
      marketAdminToken: marketAdminToken ?? this.marketAdminToken,
      homeDirectory: homeDirectory,
      requestTimeout: requestTimeout ?? this.requestTimeout,
      pollInterval: pollInterval ?? this.pollInterval,
      buildTimeout: buildTimeout ?? this.buildTimeout,
    );
  }

  bool get hasGitHubToken => (githubToken ?? '').trim().isNotEmpty;
  bool get hasMarketAdminToken => (marketAdminToken ?? '').trim().isNotEmpty;

  /// 按「显式参数 → 环境变量 → `~/.config/dobuilder/` 文件 → 默认值」解析。
  ///
  /// 数据目录的规则与 `remind` / Flutter 的 `AppConfig` 一致：`config.json` 里
  /// 配过 `dataDirectory` 就用配置值，否则 `<root>/data`。
  static Future<PublishConfig> resolve({
    Map<String, String>? environment,
    String? rootDirectory,
    String? dataDirectory,
    String? serverUrl,
    String? githubApiBase,
    String? githubToken,
    String? marketAdminToken,
    Directory? homeDirectory,
    bool useGitCredential = true,
  }) async {
    final env = environment ?? Platform.environment;
    final root = rootDirectory ?? _defaultRoot(env);
    final home =
        homeDirectory ??
        Directory(env['USERPROFILE'] ?? env['HOME'] ?? Directory.current.path);

    final data = Directory(
      (dataDirectory ?? '').trim().isNotEmpty
          ? dataDirectory!.trim()
          : await _dataDirectoryFrom(root),
    );

    final resolvedServer = normalizeServerUrl(
      (serverUrl ?? '').trim().isNotEmpty
          ? serverUrl!.trim()
          : (env['DOBUILDER_SERVER_URL'] ?? '').trim().isNotEmpty
          ? env['DOBUILDER_SERVER_URL']!.trim()
          : await _serverUrlFromConfig(root),
    );
    if (resolvedServer.isEmpty) {
      throw const PluginPublishException(
        '市场服务器地址无效：用 --server、DOBUILDER_SERVER_URL 或'
        ' config.json 的 plugins.cloudflare_chat.serverUrl 指定 http(s) 地址',
        code: 'usage',
        exitCode: 2,
      );
    }

    final api = normalizeServerUrl(
      (githubApiBase ?? '').trim().isNotEmpty
          ? githubApiBase!.trim()
          : (env['DOBUILDER_GITHUB_API'] ?? '').trim().isNotEmpty
          ? env['DOBUILDER_GITHUB_API']!.trim()
          : defaultGitHubApiBase,
    );
    if (api.isEmpty) {
      throw const PluginPublishException(
        'GitHub API 地址无效',
        code: 'usage',
        exitCode: 2,
      );
    }

    final ghToken = (githubToken ?? '').trim().isNotEmpty
        ? githubToken!.trim()
        : _firstNonEmpty(<String>[
                env['DOBUILDER_GITHUB_TOKEN'] ?? '',
                env['GH_TOKEN'] ?? '',
              ]) ??
              await _readTokenFile(home, 'github_token') ??
              (useGitCredential ? await _gitCredentialToken() : null);
    final adminToken = (marketAdminToken ?? '').trim().isNotEmpty
        ? marketAdminToken!.trim()
        : (env['DOBUILDER_MARKET_ADMIN_TOKEN'] ?? '').trim().isNotEmpty
        ? env['DOBUILDER_MARKET_ADMIN_TOKEN']!.trim()
        : await _readTokenFile(home, 'market_token');

    return PublishConfig(
      dataDirectory: data,
      marketServerUrl: resolvedServer,
      githubApiBase: api,
      githubToken: ghToken,
      marketAdminToken: adminToken,
      homeDirectory: home,
    );
  }

  static String _defaultRoot(Map<String, String> env) {
    if (Platform.isWindows) {
      return p.join(env['APPDATA'] ?? env['USERPROFILE'] ?? '.', 'DoBuilder');
    }
    if (Platform.isMacOS) {
      return p.join(
        env['HOME'] ?? '.',
        'Library',
        'Application Support',
        'DoBuilder',
      );
    }
    return p.join(env['HOME'] ?? '.', '.do_builder');
  }

  static Future<String> _dataDirectoryFrom(String root) async {
    final config = File(p.join(root, 'config.json'));
    final values = await _readJsonMap(config);
    final configured = values?['dataDirectory'];
    if (configured is String && configured.trim().isNotEmpty) {
      return configured.trim();
    }
    return p.join(root, 'data');
  }

  static Future<String> _serverUrlFromConfig(String root) async {
    final values = await _readJsonMap(File(p.join(root, 'config.json')));
    final plugins = values?['plugins'];
    if (plugins is! Map) {
      return defaultMarketServerUrl;
    }
    final chat = plugins['cloudflare_chat'];
    if (chat is! Map) {
      return defaultMarketServerUrl;
    }
    final raw = chat['serverUrl'];
    final trimmed = raw is String ? raw.trim() : '';
    return trimmed.isEmpty ? defaultMarketServerUrl : trimmed;
  }

  static Future<String?> _readTokenFile(Directory home, String name) async {
    final file = File(p.join(home.path, '.config', 'dobuilder', name));
    try {
      if (!await file.exists()) {
        return null;
      }
      final text = (await file.readAsString()).trim();
      return text.isEmpty ? null : text;
    } on FileSystemException {
      return null;
    }
  }

  /// 兜底复用系统 Git 凭据（与 `GitHubActionsService` 的最后一档一致）。
  ///
  /// 只在本机读，不落盘、不打印；`GIT_TERMINAL_PROMPT=0` 避免无凭据时卡在
  /// 交互提示。没有凭据就返回 null，让具体命令报可读的凭据错误。
  static Future<String?> _gitCredentialToken() async {
    Process? process;
    try {
      process = await Process.start(
        'git',
        <String>['credential', 'fill'],
        environment: <String, String>{'GIT_TERMINAL_PROMPT': '0'},
        includeParentEnvironment: true,
      );
      process.stdin.write('protocol=https\nhost=github.com\n\n');
      await process.stdin.close();
      final output = await process.stdout
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 10));
      final code = await process.exitCode.timeout(const Duration(seconds: 2));
      if (code != 0) {
        return null;
      }
      return parseGitCredentialOutput(output);
    } on Object {
      process?.kill();
      return null;
    }
  }

  /// 从 `git credential fill` 的输出里取 `password=`，其余行忽略。
  static String? parseGitCredentialOutput(String text) {
    for (final line in const LineSplitter().convert(text)) {
      if (!line.startsWith('password=')) {
        continue;
      }
      final value = line.substring('password='.length).trim();
      return value.isEmpty ? null : value;
    }
    return null;
  }

  static Future<Map<String, Object?>?> _readJsonMap(File file) async {
    try {
      if (!await file.exists()) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      return _asStringMap(decoded);
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }
}

String? _firstNonEmpty(List<String> values) {
  for (final value in values) {
    final trimmed = value.trim();
    if (trimmed.isNotEmpty) {
      return trimmed;
    }
  }
  return null;
}

Map<String, Object?>? _asStringMap(Object? value) {
  if (value is! Map) {
    return null;
  }
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is String) {
      result[key] = entry.value;
    }
  }
  return result;
}
