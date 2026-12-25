import 'dart:convert';
import 'dart:io';

/// 管理台本机 CLI（adminctl）。
///
/// 不保存任何凭据：端口从 `<数据目录>/plugin_publish/broker.json` 读，一次性口令
/// 从 `<数据目录>/plugin_publish/keypass.txt` 读（管理台「插件 → 发布」里生成）。
/// 请求只发往 `127.0.0.1`，由管理台进程用 owner 登录态代转；退出登录后端点文件
/// 与口令都会被删掉，CLI 会提示先登录。
///
/// 当前能力边界：只做只读查看（密钥状态 / 应用目录 / 插件目录 / 存储 / 工作日）
/// 和「重签存量数据」。管理台没有登记的动作一律不转发，避免把 owner 权限暴露给
/// 本机任意进程。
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
  if (options.command == 'resign' && options.positional.isEmpty) {
    stderr.writeln('用法：adminctl resign <apps|plugin|calendar> [--yes]');
    exitCode = 64;
    return;
  }
  if (!_knownCommands.contains(options.command)) {
    stderr.writeln('未知命令：${options.command}');
    _printUsage();
    exitCode = 64;
    return;
  }

  final dataDirectory = _resolveDataDirectory(options.dataDirectory);
  final broker = await _BrokerEndpoint.load(dataDirectory);
  if (broker == null) {
    stderr.writeln(
      '找不到本机发布代理。请先打开 LGroup 管理台、登录 owner 账号，'
      '并在「插件 → 发布」里生成 CLI 口令。\n'
      '（端点文件：${dataDirectory.path}/plugin_publish/broker.json）',
    );
    exitCode = 2;
    return;
  }

  try {
    switch (options.command) {
      case 'status':
        final response = await broker.get('/v1/health');
        _printKeyValues(_decodeObject(response.body));
        return;
      case 'keys':
        final response = await broker.get('/v1/proxy/api/admin/signing-keys');
        final body = _decodeObject(response.body);
        if (options.json) {
          _printJson(response.body);
          return;
        }
        _printKeys(body);
        return;
      case 'apps':
        final response = await broker.get('/v1/proxy/api/apps/catalog');
        final body = _decodeObject(response.body);
        if (options.json) {
          _printJson(response.body);
          return;
        }
        _printApps(body);
        return;
      case 'plugins':
        final response = await broker.get('/v1/proxy/api/market/plugins');
        final body = _decodeObject(response.body);
        if (options.json) {
          _printJson(response.body);
          return;
        }
        _printPlugins(body);
        return;
      case 'storage':
        final response = await broker.get('/v1/proxy/api/artifacts/storage');
        final body = _decodeObject(response.body);
        if (options.json) {
          _printJson(response.body);
          return;
        }
        _printKeyValues(body);
        return;
      case 'calendar':
        final response = await broker.get('/v1/proxy/api/calendar/cn-workdays');
        final body = _decodeObject(response.body);
        if (options.json) {
          _printJson(response.body);
          return;
        }
        _printCalendar(body);
        return;
      case 'resign':
        final purpose = options.positional.first;
        if (!_resignPurposes.contains(purpose)) {
          stderr.writeln('未知用途：$purpose（可选 apps / plugin / calendar）');
          exitCode = 64;
          return;
        }
        if (!options.yes) {
          stderr.writeln(
            '这会用当前私钥重签全部「$purpose」存量数据。确认后加 --yes 再执行：\n'
            '  adminctl resign $purpose --yes',
          );
          exitCode = 4;
          return;
        }
        final response = await broker.post(
          '/v1/proxy/api/admin/signing-keys/$purpose/resign',
        );
        final body = _decodeObject(response.body);
        if (options.json) {
          _printJson(response.body);
          return;
        }
        _printKeyValues(body);
        return;
      default:
        _printUsage();
        exitCode = 64;
    }
  } on _BrokerError catch (error) {
    stderr.writeln(error.message);
    exitCode = error.code == 401 ? 3 : 1;
  } on Object catch (error) {
    stderr.writeln('请求本机发布代理失败：$error');
    exitCode = 1;
  }
}

const Set<String> _knownCommands = <String>{
  'status',
  'keys',
  'apps',
  'plugins',
  'storage',
  'calendar',
  'resign',
};

const Set<String> _resignPurposes = <String>{'apps', 'plugin', 'calendar'};

class _Options {
  const _Options({
    required this.command,
    required this.positional,
    required this.json,
    required this.yes,
    required this.help,
    required this.dataDirectory,
  });

  final String command;
  final List<String> positional;
  final bool json;
  final bool yes;
  final bool help;
  final String? dataDirectory;

  static _Options parse(List<String> args) {
    final positional = <String>[];
    var json = false;
    var yes = false;
    var help = false;
    String? dataDirectory;
    for (var index = 0; index < args.length; index++) {
      final arg = args[index];
      if (arg == '--json') {
        json = true;
      } else if (arg == '--yes' || arg == '-y') {
        yes = true;
      } else if (arg == '--data-dir') {
        if (index + 1 >= args.length) {
          throw const FormatException('缺少参数值：--data-dir');
        }
        index++;
        dataDirectory = args[index];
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
      json: json,
      yes: yes,
      help: help,
      dataDirectory: dataDirectory,
    );
  }
}

/// 发布代理端点：`broker.json` 给端口，`keypass.txt` 给一次性口令。
class _BrokerEndpoint {
  const _BrokerEndpoint({required this.port, required this.token});

  final int port;
  final String token;

  static Future<_BrokerEndpoint?> load(Directory dataDirectory) async {
    final dir = Directory(
      '${dataDirectory.path}${Platform.pathSeparator}plugin_publish',
    );
    final endpointFile = File(
      '${dir.path}${Platform.pathSeparator}broker.json',
    );
    final keypassFile = File(
      '${dir.path}${Platform.pathSeparator}keypass.txt',
    );
    if (!await endpointFile.exists() || !await keypassFile.exists()) {
      return null;
    }
    try {
      final decoded = jsonDecode(await endpointFile.readAsString());
      if (decoded is! Map) {
        return null;
      }
      final port = decoded['port'];
      final token = (await keypassFile.readAsString()).trim();
      if (port is! num || token.isEmpty) {
        return null;
      }
      return _BrokerEndpoint(port: port.toInt(), token: token);
    } on Object {
      return null;
    }
  }

  Future<_BrokerResponse> get(String path) => _send('GET', path);

  Future<_BrokerResponse> post(String path) => _send('POST', path);

  Future<_BrokerResponse> _send(String method, String path) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final uri = Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: port,
        path: path,
      );
      final request = await client.openUrl(method, uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.contentLength = 0;
      final response = await request.close().timeout(
        const Duration(minutes: 5),
      );
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode == 401) {
        throw const _BrokerError(
          401,
          '管理台未登录或 CLI 口令已失效：请打开管理台登录 owner 账号，'
          '并在「插件 → 发布」重新生成 CLI 口令。',
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _BrokerError(
          response.statusCode,
          '管理台返回 HTTP ${response.statusCode}：${_errorText(body)}',
        );
      }
      return _BrokerResponse(statusCode: response.statusCode, body: body);
    } on SocketException {
      throw const _BrokerError(1, '连不上本机发布代理：管理台可能已关闭。');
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

String _errorText(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map && decoded['error'] is String) {
      return (decoded['error']! as String).trim();
    }
  } on FormatException {
    // 落回原文。
  }
  return body.trim();
}

Map<String, Object?> _decodeObject(String body) {
  final decoded = jsonDecode(body);
  if (decoded is Map) {
    return decoded.cast<String, Object?>();
  }
  throw const FormatException('代理返回的不是 JSON 对象');
}

void _printKeys(Map<String, Object?> body) {
  final keys = body['keys'];
  if (keys is! List || keys.isEmpty) {
    stdout.writeln('服务端还没有签名密钥记录。');
    return;
  }
  for (final item in keys) {
    if (item is! Map) {
      continue;
    }
    final map = item.cast<String, Object?>();
    final configured = map['configured'] == true;
    final title = _text(map['title']);
    final purpose = _text(map['purpose']);
    stdout.writeln('$title（$purpose）');
    if (!configured) {
      stdout.writeln('  未配置：客户端对应链路会报「未配置签名密钥」');
      stdout.writeln('');
      continue;
    }
    stdout.writeln('  keyId      ${_text(map['keyId'])}');
    stdout.writeln('  公钥       ${_text(map['publicKey'])}');
    final created = _time(map['createdAt']);
    if (created != null) {
      stdout.writeln('  生成时间   $created');
    }
    final rotated = _time(map['rotatedAt']);
    if (rotated != null) {
      stdout.writeln('  最近轮换   $rotated');
    }
    stdout.writeln('');
  }
}

void _printApps(Map<String, Object?> body) {
  final apps = body['apps'];
  if (apps is! List || apps.isEmpty) {
    stdout.writeln('应用目录为空。');
    return;
  }
  _printTable(
    <String>['ID', '名称', '版本', '更新时间'],
    <List<String>>[
      for (final item in apps)
        if (item is Map)
          <String>[
            _text(item['id']),
            _clip(_text(item['name']), 28),
            _versionsText(item['versions']),
            _time(item['updatedAt']) ?? '-',
          ],
    ],
  );
}

void _printPlugins(Map<String, Object?> body) {
  final plugins = body['plugins'];
  if (plugins is! List || plugins.isEmpty) {
    stdout.writeln('插件市场为空。');
    return;
  }
  _printTable(
    <String>['ID', '名称', '状态', '更新时间'],
    <List<String>>[
      for (final item in plugins)
        if (item is Map)
          <String>[
            _text(item['id']),
            _clip(_text(item['name']), 28),
            _text(item['status']),
            _time(item['updatedAt']) ?? '-',
          ],
    ],
  );
}

void _printCalendar(Map<String, Object?> body) {
  final payload = body['payload'];
  if (payload is! Map) {
    _printKeyValues(body);
    return;
  }
  _printTable(
    <String>['字段', '值'],
    <List<String>>[
      <String>['版本', _text(payload['version'])],
      <String>['覆盖开始', _text(payload['coverageStart'])],
      <String>['覆盖结束', _text(payload['coverageEnd'])],
      <String>['checksum', _text(body['checksum'])],
      <String>['发布时间', _time(body['publishedAt']) ?? '-'],
      <String>['签名', _text(body['signature']).isEmpty ? '无' : '已签名'],
    ],
  );
}

void _printKeyValues(Map<String, Object?> body) {
  _printTable(
    <String>['字段', '值'],
    <List<String>>[
      for (final entry in body.entries)
        <String>[_text(entry.key), _valueText(entry.value)],
    ],
  );
}

void _printTable(List<String> headers, List<List<String>> rows) {
  final widths = <int>[
    for (var i = 0; i < headers.length; i++)
      rows.fold<int>(
        headers[i].length,
        (max, row) => row.length > i && row[i].length > max ? row[i].length : max,
      ),
  ];
  String line(List<String> cells) {
    final buffer = StringBuffer();
    for (var i = 0; i < cells.length; i++) {
      if (i > 0) {
        buffer.write('  ');
      }
      buffer.write(cells[i].padRight(widths[i]));
    }
    return buffer.toString().trimRight();
  }

  stdout.writeln(line(headers));
  stdout.writeln(line(<String>[for (final width in widths) '-' * width]));
  for (final row in rows) {
    stdout.writeln(line(row));
  }
}

String _valueText(Object? value) {
  if (value == null) {
    return '-';
  }
  if (value is String) {
    return value.isEmpty ? '-' : value;
  }
  if (value is num || value is bool) {
    return '$value';
  }
  if (value is List) {
    return value.isEmpty ? '-' : '${value.length} 项';
  }
  if (value is Map) {
    return '<对象>';
  }
  return '$value';
}

String _versionsText(Object? raw) {
  if (raw is! List || raw.isEmpty) {
    return '-';
  }
  final versions = <String>[for (final item in raw) '$item'];
  return versions.length <= 3
      ? versions.join(', ')
      : '${versions.take(2).join(', ')} … (+${versions.length - 2})';
}

String _text(Object? raw) => raw is String ? raw.trim() : '';

String? _time(Object? raw) {
  if (raw is! num || raw <= 0) {
    return null;
  }
  final value = DateTime.fromMillisecondsSinceEpoch(raw.toInt()).toLocal();
  return '${value.year}-${_two(value.month)}-${_two(value.day)} '
      '${_two(value.hour)}:${_two(value.minute)}';
}

String _two(int value) => value.toString().padLeft(2, '0');

String _clip(String value, int max) {
  if (value.length <= max) {
    return value;
  }
  return '${value.substring(0, max - 1)}…';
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
  final configFile = File('${root.path}${Platform.pathSeparator}config.json');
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
adminctl - LGroup 管理台本机 CLI（需要管理台已登录并生成 CLI 口令）

用法：
  adminctl status                     本机代理与登录状态
  adminctl keys [--json]              签名密钥状态（应用中心 / 插件市场 / 工作日）
  adminctl apps [--json]              应用中心目录
  adminctl plugins [--json]           插件市场目录
  adminctl storage [--json]           产物存储配置（COS 开关，密钥脱敏）
  adminctl calendar [--json]          当前法定工作日数据包
  adminctl resign <用途> --yes        用当前密钥重签存量数据
                                      （用途：apps / plugin / calendar）

选项：
  --data-dir <路径>   指定 LGroup 数据目录（默认读 config.json / 系统默认）
  --json              输出原始 JSON
  --yes, -y           写操作确认（resign 必填）
  -h, --help          显示帮助

说明：
  端口读自 <数据目录>/plugin_publish/broker.json，一次性口令读自同目录
  keypass.txt；管理台退出登录后两者都会被删除，CLI 会提示先登录。
  命令只能访问管理台登记过的代理路径，其余管理动作（账号重置、COS 修改等）
  一律拒绝。
''');
}
