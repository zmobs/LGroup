import 'dart:convert';
import 'dart:io';

/// 管理台本机 CLI（adminctl）。
///
/// 不保存任何凭据：端口从 `<数据目录>/plugin_publish/broker.json` 读，一次性口令
/// 从 `<数据目录>/plugin_publish/keypass.txt` 读（管理台「插件 → 发布」里生成）。
/// 请求只发往 `127.0.0.1`，由管理台进程用 owner 登录态代转；退出登录后端点文件
/// 与口令都会被删掉，CLI 会提示先登录。
///
/// 只读命令直接返回结果；写命令（生成/轮换密钥、重签、发布定义、发布工作日包、
/// 删除应用）会在管理台窗口弹出确认框，点「确认执行」才真正提交，60 秒不确认
/// 自动拒绝。管理台没有登记的路径一律不转发。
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
    await _dispatch(broker, options);
  } on _BrokerError catch (error) {
    stderr.writeln(error.message);
    exitCode = error.code == 401 ? 3 : (error.code == 403 ? 4 : 1);
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 64;
  } on Object catch (error) {
    stderr.writeln('请求本机发布代理失败：$error');
    exitCode = 1;
  }
}

Future<void> _dispatch(_BrokerEndpoint broker, _Options options) async {
  final sub = options.positional.isEmpty ? '' : options.positional.first;
  switch (options.command) {
    case 'status':
      final response = await broker.get('/v1/health');
      _printKeyValues(_decodeObject(response.body));
      return;
    case 'keys':
      if (sub == 'generate') {
        await _keysGenerate(broker, options);
        return;
      }
      if (sub.isNotEmpty && sub != 'list') {
        throw FormatException('keys 的子命令只有 list（默认）与 generate');
      }
      final response = await broker.get('/v1/proxy/api/admin/signing-keys');
      if (options.json) {
        _printJson(response.body);
        return;
      }
      _printKeys(_decodeObject(response.body));
      return;
    case 'apps':
      switch (sub) {
        case 'publish':
          await _appsPublish(broker, options);
          return;
        case 'delete':
          await _appsDelete(broker, options);
          return;
        case 'revoke':
          await _appsRevoke(broker, options);
          return;
        case '':
        case 'list':
          final response = await broker.get('/v1/proxy/api/apps/catalog');
          if (options.json) {
            _printJson(response.body);
            return;
          }
          _printApps(_decodeObject(response.body));
          return;
        default:
          throw FormatException(
            'apps 的子命令只有 list（默认）、publish、delete、revoke',
          );
      }
    case 'plugins':
      final response = await broker.get('/v1/proxy/api/market/plugins');
      if (options.json) {
        _printJson(response.body);
        return;
      }
      _printPlugins(_decodeObject(response.body));
      return;
    case 'storage':
      final response = await broker.get('/v1/proxy/api/artifacts/storage');
      if (options.json) {
        _printJson(response.body);
        return;
      }
      _printKeyValues(_decodeObject(response.body));
      return;
    case 'calendar':
      if (sub == 'publish') {
        await _calendarPublish(broker, options);
        return;
      }
      if (sub.isNotEmpty && sub != 'show') {
        throw FormatException('calendar 的子命令只有 show（默认）与 publish');
      }
      final response = await broker.get('/v1/proxy/api/calendar/cn-workdays');
      if (options.json) {
        _printJson(response.body);
        return;
      }
      _printCalendar(_decodeObject(response.body));
      return;
    case 'resign':
      await _resign(broker, options);
      return;
    default:
      _printUsage();
      exitCode = 64;
  }
}

Future<void> _keysGenerate(_BrokerEndpoint broker, _Options options) async {
  final purpose = _purposeAt(options, 1, 'apps|plugin|calendar');
  _noteConfirm('生成 / 轮换「${_purposeLabel(purpose)}」签名密钥');
  final response = await broker.post(
    '/v1/proxy/api/admin/signing-keys/$purpose',
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printKeyValues(_decodeObject(response.body));
}

Future<void> _resign(_BrokerEndpoint broker, _Options options) async {
  final purpose = _purposeAt(options, 0, 'apps|plugin|calendar');
  if (!options.yes) {
    stderr.writeln(
      '这会用当前私钥重签全部「$purpose」存量数据。确认后加 --yes 再执行：\n'
      '  adminctl resign $purpose --yes',
    );
    exitCode = 4;
    return;
  }
  _noteConfirm('用当前密钥重签「${_purposeLabel(purpose)}」存量数据');
  final response = await broker.post(
    '/v1/proxy/api/admin/signing-keys/$purpose/resign',
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printKeyValues(_decodeObject(response.body));
}

Future<void> _appsPublish(_BrokerEndpoint broker, _Options options) async {
  final body = _readJsonFile(options, '应用定义');
  _noteConfirm('发布 / 覆盖一份应用中心定义');
  final response = await broker.post(
    '/v1/proxy/api/apps/admin/definitions',
    body: utf8.encode(jsonEncode(body)),
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printKeyValues(_decodeObject(response.body));
}

Future<void> _appsDelete(_BrokerEndpoint broker, _Options options) async {
  final id = _positionalAt(options, 1, '用法：adminctl apps delete <应用ID> [版本] --yes');
  final version = options.positional.length > 2 ? options.positional[2] : '';
  if (!options.yes) {
    stderr.writeln(
      '删除${version.isEmpty ? '应用「$id」（含全部版本）' : '版本「$id@$version」'}'
      '不可撤销。确认后加 --yes 再执行。',
    );
    exitCode = 4;
    return;
  }
  _noteConfirm(version.isEmpty ? '删除应用「$id」' : '删除版本「$id@$version」');
  final path = version.isEmpty
      ? '/v1/proxy/api/apps/admin/apps/${Uri.encodeComponent(id)}'
      : '/v1/proxy/api/apps/admin/definitions/'
            '${Uri.encodeComponent(id)}/${Uri.encodeComponent(version)}';
  final response = await broker.delete(path);
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printKeyValues(_decodeObject(response.body));
}

Future<void> _appsRevoke(_BrokerEndpoint broker, _Options options) async {
  final id = _positionalAt(
    options,
    1,
    '用法：adminctl apps revoke <应用ID> <版本> [--reason 原因]',
  );
  final version = _positionalAt(
    options,
    2,
    '用法：adminctl apps revoke <应用ID> <版本> [--reason 原因]',
  );
  _noteConfirm('撤销版本「$id@$version」');
  // 服务端路由是 /versions/<版本>/revoke，应用 ID 放在请求体里。
  final response = await broker.post(
    '/v1/proxy/api/apps/admin/versions/${Uri.encodeComponent(version)}/revoke',
    body: utf8.encode(
      jsonEncode(<String, Object?>{
        'appId': id,
        'reason': options.reason,
      }),
    ),
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printKeyValues(_decodeObject(response.body));
}

Future<void> _calendarPublish(
  _BrokerEndpoint broker,
  _Options options,
) async {
  final body = _readJsonFile(options, '法定工作日数据包');
  _noteConfirm('发布法定工作日数据包');
  final response = await broker.put(
    '/v1/proxy/api/calendar/cn-workdays',
    body: utf8.encode(jsonEncode(body)),
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printCalendar(_decodeObject(response.body));
}

void _noteConfirm(String what) {
  stderr.writeln('已请求管理台确认：$what（60 秒内点「确认执行」）…');
}

String _purposeAt(_Options options, int index, String hint) {
  final purpose = _positionalAt(
    options,
    index,
    '用法：adminctl ${options.command} <$hint>',
  );
  if (!_resignPurposes.contains(purpose)) {
    throw FormatException('未知用途：$purpose（可选 apps / plugin / calendar）');
  }
  return purpose;
}

String _purposeLabel(String purpose) {
  switch (purpose) {
    case 'apps':
      return '应用中心';
    case 'plugin':
      return '插件市场';
    default:
      return '法定工作日';
  }
}

String _positionalAt(_Options options, int index, String usage) {
  if (options.positional.length <= index) {
    throw FormatException(usage);
  }
  final value = options.positional[index];
  if (value.trim().isEmpty) {
    throw FormatException(usage);
  }
  return value;
}

Object? _readJsonFile(_Options options, String label) {
  final path = options.file;
  if (path == null || path.isEmpty) {
    throw FormatException('缺少 --file <JSON 文件>（$label）');
  }
  final file = File(_expandHome(path));
  if (!file.existsSync()) {
    throw FormatException('找不到文件：${file.path}');
  }
  final text = file.readAsStringSync();
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    throw FormatException('${file.path} 不是合法 JSON');
  }
  if (decoded is! Map) {
    throw FormatException('${file.path} 顶层必须是 JSON 对象');
  }
  return decoded;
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
    required this.file,
    required this.reason,
  });

  final String command;
  final List<String> positional;
  final bool json;
  final bool yes;
  final bool help;
  final String? dataDirectory;
  final String? file;
  final String reason;

  static _Options parse(List<String> args) {
    final positional = <String>[];
    var json = false;
    var yes = false;
    var help = false;
    String? dataDirectory;
    String? file;
    var reason = '命令行发起';
    for (var index = 0; index < args.length; index++) {
      final arg = args[index];
      String value(String flag) {
        if (index + 1 >= args.length) {
          throw FormatException('缺少参数值：$flag');
        }
        index++;
        return args[index];
      }

      if (arg == '--json') {
        json = true;
      } else if (arg == '--yes' || arg == '-y') {
        yes = true;
      } else if (arg == '--data-dir') {
        dataDirectory = value('--data-dir');
      } else if (arg == '--file') {
        file = value('--file');
      } else if (arg == '--reason') {
        reason = value('--reason');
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
      file: file,
      reason: reason,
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

  Future<_BrokerResponse> post(String path, {List<int>? body}) =>
      _send('POST', path, body: body);

  Future<_BrokerResponse> put(String path, {List<int>? body}) =>
      _send('PUT', path, body: body);

  Future<_BrokerResponse> delete(String path) => _send('DELETE', path);

  Future<_BrokerResponse> _send(
    String method,
    String path, {
    List<int>? body,
  }) async {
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
      final payload = body ?? const <int>[];
      if (payload.isEmpty) {
        request.headers.contentLength = 0;
      } else {
        request.headers.contentType = ContentType.json;
        request.headers.contentLength = payload.length;
        request.add(payload);
      }
      // 敏感动作要等人点确认，留足 60 秒确认 + 转发余量。
      final response = await request.close().timeout(
        const Duration(minutes: 5),
      );
      final text = await response.transform(utf8.decoder).join();
      if (response.statusCode == 401) {
        throw const _BrokerError(
          401,
          '管理台未登录或 CLI 口令已失效：请打开管理台登录 owner 账号，'
          '并在「插件 → 发布」重新生成 CLI 口令。',
        );
      }
      if (response.statusCode == 403) {
        throw _BrokerError(
          403,
          '管理台拒绝了该操作：${_errorText(text)}',
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _BrokerError(
          response.statusCode,
          '管理台返回 HTTP ${response.statusCode}：${_errorText(text)}',
        );
      }
      return _BrokerResponse(statusCode: response.statusCode, body: text);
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
        (max, row) =>
            row.length > i && row[i].length > max ? row[i].length : max,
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

只读：
  adminctl status                     本机代理与登录状态
  adminctl keys [list] [--json]       签名密钥状态（应用中心 / 插件市场 / 工作日）
  adminctl apps [list] [--json]       应用中心目录
  adminctl plugins [--json]           插件市场目录
  adminctl storage [--json]           产物存储配置（COS 开关，密钥脱敏）
  adminctl calendar [show] [--json]   当前法定工作日数据包

写入（管理台会弹窗确认，60 秒不确认自动拒绝）：
  adminctl keys generate <用途>             生成 / 轮换密钥
  adminctl resign <用途> --yes              用当前密钥重签存量数据
  adminctl apps publish --file <定义.json>   发布 / 覆盖应用中心定义
  adminctl apps revoke <应用ID> <版本> [--reason 原因]
  adminctl apps delete <应用ID> [版本] --yes 删除应用或单个版本
  adminctl calendar publish --file <数据包.json>
                                           发布法定工作日数据包

  用途：apps / plugin / calendar

选项：
  --data-dir <路径>   指定 LGroup 数据目录（默认读 config.json / 系统默认）
  --json              输出原始 JSON
  --file <路径>       写命令的 JSON 请求体
  --reason <文本>     撤销原因（默认「命令行发起」）
  --yes, -y           不可撤销操作必须显式确认
  -h, --help          显示帮助

退出码：0 成功、1 请求失败、2 找不到本机代理、3 未登录或口令失效、
        4 被拒绝 / 缺少确认、64 用法错误。

说明：
  端口读自 <数据目录>/plugin_publish/broker.json，一次性口令读自同目录
  keypass.txt；管理台退出登录后两者都会被删除，CLI 会提示先登录。
  命令只能访问管理台登记过的代理路径，其余管理动作（账号重置、COS 修改等）
  一律拒绝。
''');
}
