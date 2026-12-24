import 'dart:convert';
import 'dart:io';

/// 本机日志查询 CLI：复用管理台登录后挂载的本机日志代理。
///
/// 不用再登录：读取 `<数据目录>/log_broker/broker.json` 里的回环端口与短期令牌，
/// 只访问 `127.0.0.1`。管理台未登录 / 已退出时端点文件不存在，直接提示。
Future<void> main(List<String> args) async {
  final _Options options;
  try {
    options = _Options.parse(args);
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    _printUsage();
    exitCode = 64;
    return;
  }
  if (options.help || options.command.isEmpty) {
    _printUsage();
    return;
  }
  final dataDirectory = _resolveDataDirectory(options.dataDirectory);
  final broker = await _BrokerEndpoint.load(dataDirectory);
  if (broker == null) {
    stderr.writeln(
      '找不到本机日志代理。请先打开 LGroup 管理台并登录 owner 账号，再重试。\n'
      '（端点文件：${dataDirectory.path}/log_broker/broker.json）',
    );
    exitCode = 2;
    return;
  }

  try {
    switch (options.command) {
      case 'status':
        final health = await broker.get('/v1/health');
        _printJson(health.body);
        return;
      case 'list':
        final query = <String, String>{
          if (options.source.isNotEmpty) 'source': options.source,
          if (options.level.isNotEmpty) 'level': options.level,
          if (options.terminal.isNotEmpty) 'terminalId': options.terminal,
          if (options.device.isNotEmpty) 'device': options.device,
          if (options.since > 0) 'since': '${options.since}',
          'limit': '${options.limit}',
        };
        final response = await broker.get(
          '/v1/logs',
          query: query.isEmpty ? null : query,
        );
        if (options.json) {
          _printJson(response.body);
          return;
        }
        _printList(response.body);
        return;
      case 'show':
        final id = options.positional.isEmpty ? '' : options.positional.first;
        if (id.isEmpty) {
          stderr.writeln('用法：logctl show <id>');
          exitCode = 64;
          return;
        }
        final response = await broker.get(
          '/v1/logs/${Uri.encodeComponent(id)}',
        );
        stdout.write(response.body);
        if (!response.body.endsWith('\n')) {
          stdout.writeln();
        }
        return;
      default:
        stderr.writeln('未知命令：${options.command}');
        _printUsage();
        exitCode = 64;
    }
  } on _BrokerError catch (error) {
    stderr.writeln(error.message);
    exitCode = error.code == 401 ? 3 : 1;
  } on Object catch (error) {
    stderr.writeln('请求本机日志代理失败：$error');
    exitCode = 1;
  }
}

class _Options {
  const _Options({
    required this.command,
    required this.positional,
    required this.source,
    required this.level,
    required this.terminal,
    required this.device,
    required this.since,
    required this.limit,
    required this.json,
    required this.help,
    required this.dataDirectory,
  });

  final String command;
  final List<String> positional;
  final String source;
  final String level;
  final String terminal;
  final String device;
  final int since;
  final int limit;
  final bool json;
  final bool help;
  final String? dataDirectory;

  static _Options parse(List<String> args) {
    final positional = <String>[];
    var source = '';
    var level = '';
    var terminal = '';
    var device = '';
    var since = 0;
    var limit = 50;
    var json = false;
    var help = false;
    String? dataDirectory;
    for (var index = 0; index < args.length; index++) {
      final arg = args[index];
      String value() {
        if (index + 1 >= args.length) {
          throw const FormatException('缺少参数值');
        }
        index++;
        return args[index];
      }

      if (arg == '--source') {
        source = value();
      } else if (arg == '--level') {
        level = value();
      } else if (arg == '--terminal') {
        terminal = value();
      } else if (arg == '--device') {
        device = value();
      } else if (arg == '--since') {
        since = _parseSince(value());
      } else if (arg == '--limit') {
        limit = int.tryParse(value()) ?? limit;
      } else if (arg == '--json') {
        json = true;
      } else if (arg == '--data-dir') {
        dataDirectory = value();
      } else if (arg == '-h' || arg == '--help') {
        help = true;
      } else if (arg.startsWith('-')) {
        throw FormatException('未知参数：$arg');
      } else {
        positional.add(arg);
      }
    }
    final command = positional.isEmpty ? '' : positional.removeAt(0);
    return _Options(
      command: command,
      positional: positional,
      source: source,
      level: level,
      terminal: terminal,
      device: device,
      since: since,
      limit: limit,
      json: json,
      help: help,
      dataDirectory: dataDirectory,
    );
  }

  static int _parseSince(String raw) {
    final value = raw.trim().toLowerCase();
    final match = RegExp(r'^(\d+)([smhd])$').firstMatch(value);
    if (match == null) {
      return int.tryParse(value) ?? 0;
    }
    final amount = int.tryParse(match.group(1) ?? '') ?? 0;
    final unit = match.group(2);
    final seconds = switch (unit) {
      's' => amount,
      'm' => amount * 60,
      'h' => amount * 3600,
      'd' => amount * 86400,
      _ => 0,
    };
    return DateTime.now().millisecondsSinceEpoch - seconds * 1000;
  }
}

class _BrokerEndpoint {
  const _BrokerEndpoint({required this.port, required this.token});

  final int port;
  final String token;

  static Future<_BrokerEndpoint?> load(Directory dataDirectory) async {
    final file = File(
      '${dataDirectory.path}${Platform.pathSeparator}log_broker'
      '${Platform.pathSeparator}broker.json',
    );
    if (!await file.exists()) {
      return null;
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return null;
      }
      final port = decoded['port'];
      final token = decoded['token'];
      if (port is! num || token is! String || token.isEmpty) {
        return null;
      }
      return _BrokerEndpoint(port: port.toInt(), token: token);
    } on Object {
      return null;
    }
  }

  Future<_BrokerResponse> get(
    String path, {
    Map<String, String>? query,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final uri = Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: port,
        path: path,
        queryParameters: query,
      );
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode == 401) {
        throw _BrokerError(
          401,
          '管理台未登录或日志令牌已失效：请打开管理台登录 owner 账号后重试。',
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _BrokerError(
          response.statusCode,
          '日志代理返回 HTTP ${response.statusCode}：$body',
        );
      }
      return _BrokerResponse(statusCode: response.statusCode, body: body);
    } on SocketException {
      throw const _BrokerError(1, '连不上本机日志代理：管理台可能已关闭。');
    } finally {
      client.close(force: true);
    }
  }
}

class _BrokerResponse {
  const _BrokerResponse({required this.statusCode, required this.body});

  final int statusCode;
  final String body;
}

class _BrokerError implements Exception {
  const _BrokerError(this.code, this.message);

  final int code;
  final String message;
}

void _printList(String body) {
  final decoded = jsonDecode(body);
  final logs = decoded is Map && decoded['logs'] is List
      ? decoded['logs']! as List
      : const <Object?>[];
  if (logs.isEmpty) {
    stdout.writeln('没有匹配的日志。');
    return;
  }
  stdout.writeln(
    '${'ID'.padRight(34)} ${'时间'.padRight(17)} ${'来源'.padRight(16)} '
    '${'设备'.padRight(22)} ${'级别'.padRight(6)} 大小',
  );
  for (final item in logs) {
    if (item is! Map) {
      continue;
    }
    final id = '${item['id'] ?? ''}';
    final created = item['createdAt'] is num
        ? DateTime.fromMillisecondsSinceEpoch(
            (item['createdAt']! as num).toInt(),
          )
        : null;
    final time = created == null
        ? '-'
        : '${created.year}-${_two(created.month)}-${_two(created.day)} '
              '${_two(created.hour)}:${_two(created.minute)}';
    final source = '${item['source'] ?? ''}';
    final device = '${item['device'] ?? ''}';
    final level = '${item['level'] ?? ''}';
    final size = item['size'] is num ? (item['size']! as num).toInt() : 0;
    stdout.writeln(
      '${id.padRight(34)} ${time.padRight(17)} ${source.padRight(16)} '
      '${_clip(device, 22).padRight(22)} ${level.padRight(6)} ${_bytes(size)}',
    );
  }
}

String _clip(String value, int max) {
  if (value.length <= max) {
    return value;
  }
  return '${value.substring(0, max - 1)}…';
}

String _two(int value) => value.toString().padLeft(2, '0');

String _bytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

void _printJson(String body) {
  try {
    final decoded = jsonDecode(body);
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(decoded));
  } on FormatException {
    stdout.writeln(body);
  }
}

Directory _resolveDataDirectory(String? explicit) {
  if (explicit != null && explicit.trim().isNotEmpty) {
    return Directory(_expandHome(explicit.trim()));
  }
  final env = Platform.environment['DOBUILDER_DATA_DIR'];
  if (env != null && env.trim().isNotEmpty) {
    return Directory(_expandHome(env.trim()));
  }
  final root = _defaultRootDirectory();
  final configFile = File(
    '${root.path}${Platform.pathSeparator}config.json',
  );
  try {
    if (configFile.existsSync()) {
      final decoded = jsonDecode(configFile.readAsStringSync());
      if (decoded is Map && decoded['dataDirectory'] is String) {
        final value = (decoded['dataDirectory']! as String).trim();
        if (value.isNotEmpty) {
          return Directory(_expandHome(value));
        }
      }
    }
  } on Object {
    // 配置读不出来时回落默认数据目录。
  }
  return Directory('${root.path}${Platform.pathSeparator}data');
}

Directory _defaultRootDirectory() {
  if (Platform.isMacOS) {
    final home = Platform.environment['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return Directory('$home/Library/Application Support/DoBuilder');
    }
  }
  final appData = Platform.environment['APPDATA'];
  if (appData != null && appData.trim().isNotEmpty) {
    return Directory('$appData\\DoBuilder');
  }
  final home =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
  if (home != null && home.trim().isNotEmpty) {
    return Directory('$home/.do_builder');
  }
  return Directory('${Directory.current.path}/DoBuilder');
}

String _expandHome(String value) {
  if (!value.startsWith('~')) {
    return value;
  }
  final home =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
  if (home == null || home.isEmpty) {
    return value;
  }
  return '$home${value.substring(1)}';
}

void _printUsage() {
  stdout.writeln('''
logctl - LGroup 本机日志查询（需要管理台已登录）

用法：
  logctl status
  logctl list [--source install|agent-runtime] [--level error|warn|info]
              [--terminal <terminalId>] [--device <名称片段>] [--since 30m|2h|7d] [--limit 50] [--json]
  logctl show <id>

选项：
  --data-dir <路径>   指定 LGroup 数据目录（默认读 config.json / 系统默认）
  -h, --help          显示帮助

说明：
  端点文件：<数据目录>/log_broker/broker.json（管理台登录后自动生成并限本机 0600）。
  管理台退出登录后端点文件会被删除，CLI 会提示先登录。
''');
}
