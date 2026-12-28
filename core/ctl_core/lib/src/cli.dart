import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_log_reader.dart';
import 'ctl_client.dart';
import 'ctl_data_dir.dart';
import 'ctl_protocol.dart';

const String ctlCliVersion = '0.1.0';

const String _usage = '''
lgctl — LGroup 主终端统一 CLI（命令行优先入口 + 调试工具）

用法：
  lgctl <domain> <action> [--参数 值 ...] [选项]
  lgctl <domain>.<action> [--参数 值 ...] [选项]
  lgctl status [--json]             应用/模块状态（= debug.status）
  lgctl doctor [--json]             自检（主程序未运行时降级为离线基础检查）
  lgctl catalog [domain] [--json]    命令目录与参数说明（需主程序运行）
  lgctl logs [选项]                  查看本机运行日志（离线可用）
  lgctl audit [选项]                 查看 CLI 调用审计（离线可用）
  lgctl version [--json]             CLI 版本
  lgctl help                        显示本帮助

通用选项：
  --json                输出 JSON 信封 {"ok":true,"data":...} / {"ok":false,"error":...}
  --yes                 确认写入类命令（write 必需；destructive 还需 --force）
  --force               高危命令二次确认（destructive 必需）
  --dry-run             预览高危命令计划（命令支持时可用，不需要 --yes）
  --data-dir DIR        数据目录（--data-dir > DOBUILDER_DATA_DIR > config.json > 默认）
  --endpoint-file FILE  覆盖控制端点文件路径（默认 <数据目录>/ctl/endpoint.json）
  --grant TOKEN         保险箱敏感 CLI 授权令牌（vault.* 命令需要）
  --grant-file FILE     从文件读取保险箱授权令牌（默认自动取 <数据目录>/vault/ctl_grants/ 最新 .token）
  -h, --help            显示帮助
  -V, --version         显示版本

退出码：
  0 成功  1 执行失败  2 主程序未运行/端点不可达  3 鉴权/协议失败
  4 需要确认或被拒绝  5 前置条件不满足（保险箱未解锁/未登录/未就绪）  64 用法错误

logs 专用选项：
  --level L[,L]         级别过滤：DEBUG / INFO / WARN / ERROR
  --tag TAG             模块 tag 精确过滤
  --since 10m|ISO8601   起始时间（支持 s/m/h/d 相对时长）
  --until 10m|ISO8601   截止时间
  --grep TEXT           全文子串过滤（不区分大小写）
  -n, --lines N         返回最后 N 条（默认 80，上限 5000）
  --file current|previous|all   读取当前文件/上一份轮转/全部历史（默认 all）
  --follow              持续跟踪当前日志文件的新增内容
  --raw                 按原始多行文本输出（不解析为单行）

audit 专用选项：
  -n, --lines N         返回最后 N 条（默认 50）

说明：
  - 在线命令在主程序进程内执行，与 UI 共用服务与内存态；数据域命令（日记/资料库/
    备份等）遵守与界面相同的保险箱门禁，未解锁返回 vault_locked（退出码 5）。
  - CLI 不提供保险箱解锁；密码只走界面。日志与审计为只读离线命令。
  - catalog 列出所有命令、参数 schema、风险级别与前置条件，新增功能请以 catalog 为准。
''';

const Map<String, String> _topLevelAliases = <String, String>{
  'status': 'debug.status',
  'doctor': 'debug.doctor',
  'catalog': 'catalog',
  'logs': 'logs',
  'audit': 'audit',
};

class _GlobalOptions {
  const _GlobalOptions({
    required this.json,
    required this.yes,
    required this.force,
    required this.dryRun,
    required this.help,
    required this.version,
    required this.dataDir,
    required this.endpointFile,
    required this.grant,
    required this.grantFile,
    required this.rest,
  });

  final bool json;
  final bool yes;
  final bool force;
  final bool dryRun;
  final bool help;
  final bool version;
  final String? dataDir;
  final String? endpointFile;
  final String? grant;
  final String? grantFile;
  final List<String> rest;
}

/// `lgctl` CLI 入口；测试可注入输出、环境与端点文件。
Future<int> runLgctlCli(
  List<String> argv, {
  StringSink? out,
  StringSink? err,
  Map<String, String>? environment,
  File? endpointFileOverride,
  Future<String> Function()? stdinReader,
}) async {
  final stdoutSink = out ?? stdout;
  final stderrSink = err ?? stderr;
  final env = environment ?? Platform.environment;

  _GlobalOptions options;
  try {
    options = _parseGlobalOptions(argv);
  } on CtlException catch (error) {
    return _emitError(stdoutSink, stderrSink, false, error);
  }

  if (options.help) {
    stdoutSink.writeln(_usage);
    return ctlExitOk;
  }
  if (options.version) {
    return _emitVersion(stdoutSink, options.json);
  }
  if (options.rest.isEmpty) {
    stdoutSink.writeln(_usage);
    return ctlExitOk;
  }

  final tokens = List<String>.of(options.rest);
  final first = tokens.removeAt(0);
  if (first == 'help') {
    stdoutSink.writeln(_usage);
    return ctlExitOk;
  }
  if (first == 'version') {
    return _emitVersion(stdoutSink, options.json);
  }
  final alias = _topLevelAliases[first];
  if (alias == 'logs') {
    return _runLogs(tokens, stdoutSink, stderrSink, options, env);
  }
  if (alias == 'audit') {
    return _runAudit(tokens, stdoutSink, stderrSink, options, env);
  }
  if (alias == 'version') {
    return _emitVersion(stdoutSink, options.json);
  }
  if (alias == 'help') {
    stdoutSink.writeln(_usage);
    return ctlExitOk;
  }

  // 非点号形式（`lgctl vault folders list`）在在线阶段按 catalog 做最长前缀匹配。
  final String command = alias ?? first;
  final List<String> commandTokens = tokens;

  final dataDirectory = resolveCtlDataDirectory(
    explicit: options.dataDir,
    environment: env,
  );
  final endpointFile = resolveCtlEndpointFile(
    dataDirectory: dataDirectory,
    endpointFileOverride: endpointFileOverride?.path ?? options.endpointFile,
  );
  final client = CtlClient(endpointFile: endpointFile);

  try {
    if (command == 'catalog') {
      final data = await client.catalog();
      final domain = commandTokens.isNotEmpty ? commandTokens.first : null;
      final payload = _filterCatalog(data, domain: domain);
      if (options.json) {
        _writeJson(stdoutSink, ctlOkEnvelope(payload));
      } else {
        _printCatalogHuman(stdoutSink, payload);
      }
      return ctlExitOk;
    }

    if (command == 'debug.doctor') {
      try {
        final data = await _invokeOnline(
          client,
          command: command,
          tokens: commandTokens,
          options: options,
          dataDirectory: dataDirectory,
          environment: env,
        );
        if (options.json) {
          _writeJson(stdoutSink, ctlOkEnvelope(data));
        } else {
          _printDoctorHuman(stdoutSink, data);
        }
        return _doctorExitCode(data);
      } on CtlException catch (error) {
        if (error.code != CtlErrorCodes.appNotRunning) {
          rethrow;
        }
        final data = await _offlineDoctor(dataDirectory, endpointFile);
        if (options.json) {
          _writeJson(stdoutSink, ctlOkEnvelope(data));
        } else {
          stderrSink.writeln('提示：${error.message}；已降级为离线基础自检');
          _printDoctorHuman(stdoutSink, data);
        }
        return _doctorExitCode(data);
      }
    }

    final data = await _invokeOnline(
      client,
      command: command,
      tokens: commandTokens,
      options: options,
      dataDirectory: dataDirectory,
      environment: env,
    );
    if (options.json) {
      _writeJson(stdoutSink, ctlOkEnvelope(data));
    } else {
      _printHuman(stdoutSink, data);
    }
    return ctlExitOk;
  } on CtlException catch (error) {
    return _emitError(stdoutSink, stderrSink, options.json, error);
  } on Object catch (error) {
    return _emitError(
      stdoutSink,
      stderrSink,
      options.json,
      CtlException(CtlErrorCodes.internal, '执行失败：$error'),
    );
  }
}

_GlobalOptions _parseGlobalOptions(List<String> argv) {
  var json = false;
  var yes = false;
  var force = false;
  var dryRun = false;
  var help = false;
  var version = false;
  String? dataDir;
  String? endpointFile;
  String? grant;
  String? grantFile;
  final rest = <String>[];
  for (var index = 0; index < argv.length; index++) {
    final arg = argv[index];
    if (arg == '--json') {
      json = true;
      continue;
    }
    if (arg == '--yes' || arg == '-y') {
      yes = true;
      continue;
    }
    if (arg == '--force') {
      force = true;
      continue;
    }
    if (arg == '--dry-run') {
      dryRun = true;
      continue;
    }
    if (arg == '--help' || arg == '-h') {
      help = true;
      continue;
    }
    if (arg == '--version' || arg == '-V') {
      version = true;
      continue;
    }
    if (arg == '--data-dir' || arg.startsWith('--data-dir=')) {
      final inline = arg.startsWith('--data-dir=');
      if (inline) {
        dataDir = arg.substring('--data-dir='.length);
      } else {
        if (index + 1 >= argv.length) {
          throw const CtlException(CtlErrorCodes.usage, '--data-dir 缺少参数值');
        }
        dataDir = argv[++index];
      }
      continue;
    }
    if (arg == '--endpoint-file' || arg.startsWith('--endpoint-file=')) {
      final inline = arg.startsWith('--endpoint-file=');
      if (inline) {
        endpointFile = arg.substring('--endpoint-file='.length);
      } else {
        if (index + 1 >= argv.length) {
          throw const CtlException(
            CtlErrorCodes.usage,
            '--endpoint-file 缺少参数值',
          );
        }
        endpointFile = argv[++index];
      }
      continue;
    }
    if (arg == '--grant' || arg.startsWith('--grant=')) {
      if (arg.startsWith('--grant=')) {
        grant = arg.substring('--grant='.length);
      } else {
        if (index + 1 >= argv.length) {
          throw const CtlException(CtlErrorCodes.usage, '--grant 缺少参数值');
        }
        grant = argv[++index];
      }
      continue;
    }
    if (arg == '--grant-file' || arg.startsWith('--grant-file=')) {
      if (arg.startsWith('--grant-file=')) {
        grantFile = arg.substring('--grant-file='.length);
      } else {
        if (index + 1 >= argv.length) {
          throw const CtlException(CtlErrorCodes.usage, '--grant-file 缺少参数值');
        }
        grantFile = argv[++index];
      }
      continue;
    }
    rest.add(arg);
  }
  return _GlobalOptions(
    json: json,
    yes: yes,
    force: force,
    dryRun: dryRun,
    help: help,
    version: version,
    dataDir: dataDir,
    endpointFile: endpointFile,
    grant: grant,
    grantFile: grantFile,
    rest: rest,
  );
}

int _emitVersion(StringSink stdoutSink, bool json) {
  if (json) {
    _writeJson(
      stdoutSink,
      ctlOkEnvelope(<String, Object?>{
        'name': 'lgctl',
        'version': ctlCliVersion,
        'protocol': ctlProtocolVersion,
      }),
    );
  } else {
    stdoutSink.writeln('lgctl $ctlCliVersion (protocol $ctlProtocolVersion)');
  }
  return ctlExitOk;
}

Future<Map<String, Object?>> _invokeOnline(
  CtlClient client, {
  required String command,
  required List<String> tokens,
  required _GlobalOptions options,
  required Directory dataDirectory,
  required Map<String, String> environment,
}) async {
  final catalog = await client.catalog();
  final commandsRaw = catalog['commands'];
  final descriptors = <String, CtlCommandDescriptor>{};
  if (commandsRaw is List) {
    for (final item in commandsRaw) {
      if (item is! Map) {
        continue;
      }
      final descriptor = CtlCommandDescriptor.fromJson(
        item.cast<String, Object?>(),
      );
      descriptors[descriptor.name] = descriptor;
    }
  }
  String resolvedCommand = command;
  var effectiveTokens = tokens;
  CtlCommandDescriptor? descriptor;
  if (command.contains('.')) {
    descriptor = descriptors[command];
  } else {
    final leading = <String>[];
    for (final token in tokens) {
      if (token.startsWith('-')) {
        break;
      }
      leading.add(token);
    }
    for (var count = leading.length; count >= 1; count--) {
      final candidate = '$command.${leading.take(count).join('.')}';
      final found = descriptors[candidate];
      if (found != null) {
        descriptor = found;
        resolvedCommand = candidate;
        effectiveTokens = tokens.sublist(count);
        break;
      }
    }
  }
  if (descriptor == null) {
    final actionTokens = tokens
        .where((token) => !token.startsWith('-'))
        .take(2)
        .toList();
    final label = command.contains('.')
        ? command
        : '$command ${actionTokens.join(' ')}'.trim();
    throw CtlException(
      CtlErrorCodes.unknownCommand,
      '未知命令：$label',
      hint:
          '运行 lgctl catalog ${command.contains('.') ? command.split('.').first : command} 查看可用命令',
    );
  }
  final args = _parseCommandArgs(
    effectiveTokens,
    schema: descriptor.params,
    command: resolvedCommand,
  );
  String? grantToken;
  if (descriptor.requiresVaultGrant) {
    grantToken = await _resolveVaultGrantToken(
      options: options,
      dataDirectory: dataDirectory,
      environment: environment,
    );
  }
  final data = await client.invoke(
    command: resolvedCommand,
    args: args,
    confirmed: options.yes,
    force: options.force,
    dryRun: options.dryRun,
    grantToken: grantToken,
  );
  return data;
}

/// 保险箱 CLI 授权令牌来源：`--grant` → `--grant-file` → 环境变量 → 授权目录最新 .token。
Future<String?> _resolveVaultGrantToken({
  required _GlobalOptions options,
  required Directory dataDirectory,
  required Map<String, String> environment,
}) async {
  final direct = options.grant?.trim() ?? '';
  if (direct.isNotEmpty) {
    return direct;
  }
  final fromFile = options.grantFile?.trim() ?? '';
  if (fromFile.isNotEmpty) {
    final file = File(fromFile);
    if (!await file.exists()) {
      throw CtlException(
        CtlErrorCodes.grantInvalid,
        '授权文件不存在：$fromFile',
        hint: '在 LGroup 账号面板 →「授权管理」生成授权后再重试',
      );
    }
    final value = (await file.readAsString()).trim();
    if (value.isEmpty) {
      throw CtlException(CtlErrorCodes.grantInvalid, '授权文件为空：$fromFile');
    }
    return value;
  }
  for (final key in const <String>[
    'LGROUP_VAULT_GRANT',
    'DOBUILDER_VAULT_GRANT',
  ]) {
    final value = environment[key]?.trim() ?? '';
    if (value.isNotEmpty) {
      return value;
    }
  }
  final grantDirectory = Directory(
    '${dataDirectory.path}${Platform.pathSeparator}vault'
    '${Platform.pathSeparator}ctl_grants',
  );
  if (!await grantDirectory.exists()) {
    return null;
  }
  File? latest;
  DateTime? latestModified;
  await for (final entity in grantDirectory.list(followLinks: false)) {
    if (entity is! File || !entity.path.endsWith('.token')) {
      continue;
    }
    final stat = await entity.stat();
    if (latestModified == null || stat.modified.isAfter(latestModified)) {
      latest = entity;
      latestModified = stat.modified;
    }
  }
  if (latest == null) {
    return null;
  }
  final value = (await latest.readAsString()).trim();
  return value.isEmpty ? null : value;
}

Map<String, Object?> _parseCommandArgs(
  List<String> tokens, {
  required Map<String, Object?> schema,
  required String command,
}) {
  final propertiesRaw = schema['properties'];
  final properties = propertiesRaw is Map
      ? propertiesRaw.cast<String, Object?>()
      : const <String, Object?>{};
  final positional = <String>[];
  final args = <String, Object?>{};
  for (var index = 0; index < tokens.length; index++) {
    final token = tokens[index];
    if (!token.startsWith('-')) {
      positional.add(token);
      continue;
    }
    if (!token.startsWith('--') || token == '--') {
      throw CtlException(
        CtlErrorCodes.usage,
        '未知参数：$token（命令 $command 只接受 --name 形式）',
      );
    }
    final eq = token.indexOf('=');
    final rawName = eq >= 0 ? token.substring(2, eq) : token.substring(2);
    final name = _kebabToCamel(rawName);
    final explicitValue = eq >= 0 ? token.substring(eq + 1) : null;
    final propRaw = properties[name];
    final prop = propRaw is Map ? propRaw.cast<String, Object?>() : null;
    if (prop == null) {
      throw CtlException(
        CtlErrorCodes.usage,
        '命令 $command 不支持参数 --$rawName',
        hint: '可用参数：${_describeAvailableParams(properties)}',
      );
    }
    final type = prop['type'] is String ? prop['type']! as String : null;
    if (type == 'boolean') {
      final value = explicitValue == null
          ? true
          : _coerceBool(explicitValue, rawName);
      args[name] = value;
      continue;
    }
    String? rawValue = explicitValue;
    if (rawValue == null) {
      if (index + 1 < tokens.length && !tokens[index + 1].startsWith('-')) {
        rawValue = tokens[++index];
      } else {
        throw CtlException(
          CtlErrorCodes.usage,
          '参数 --$rawName 缺少值',
          hint: '用法：--$rawName <值>',
        );
      }
    }
    args[name] = _coerceValue(type, rawValue, rawName);
  }
  if (positional.isNotEmpty) {
    final positionalPropRaw = properties['positional'];
    if (positionalPropRaw is! Map) {
      throw CtlException(
        CtlErrorCodes.usage,
        '命令 $command 不接受位置参数：${positional.join(' ')}',
      );
    }
    args['positional'] = positional;
  }
  return args;
}

String _describeAvailableParams(Map<String, Object?> properties) {
  if (properties.isEmpty) {
    return '（无参数）';
  }
  return properties.entries
      .map((entry) => '--${_camelToKebab(entry.key)}')
      .join(' ');
}

bool _coerceBool(String raw, String name) {
  final normalized = raw.trim().toLowerCase();
  if (normalized == 'true' || normalized == '1') {
    return true;
  }
  if (normalized == 'false' || normalized == '0') {
    return false;
  }
  throw CtlException(CtlErrorCodes.usage, '参数 --$name 需要 true 或 false');
}

Object _coerceValue(String? type, String raw, String name) {
  switch (type) {
    case 'integer':
      final parsed = int.tryParse(raw.trim());
      if (parsed == null) {
        throw CtlException(CtlErrorCodes.usage, '参数 --$name 需要整数：$raw');
      }
      return parsed;
    case 'number':
      final parsed = num.tryParse(raw.trim());
      if (parsed == null) {
        throw CtlException(CtlErrorCodes.usage, '参数 --$name 需要数字：$raw');
      }
      return parsed;
    case 'array':
      final trimmed = raw.trim();
      if (trimmed.startsWith('[')) {
        try {
          final decoded = jsonDecode(trimmed);
          if (decoded is List) {
            return decoded;
          }
        } on FormatException {
          // 回落为逗号分隔。
        }
      }
      return trimmed
          .split(',')
          .map((item) => item.trim())
          .where((item) => item.isNotEmpty)
          .toList();
    case 'string':
    default:
      return raw;
  }
}

String _kebabToCamel(String value) {
  final parts = value.split('-');
  if (parts.length == 1) {
    return value;
  }
  final buffer = StringBuffer(parts.first);
  for (final part in parts.skip(1)) {
    if (part.isEmpty) {
      continue;
    }
    buffer
      ..write(part[0].toUpperCase())
      ..write(part.substring(1));
  }
  return buffer.toString();
}

String _camelToKebab(String value) {
  final buffer = StringBuffer();
  for (final rune in value.runes) {
    final char = String.fromCharCode(rune);
    if (char.toUpperCase() == char && char.toLowerCase() != char) {
      buffer
        ..write('-')
        ..write(char.toLowerCase());
    } else {
      buffer.write(char);
    }
  }
  return buffer.toString();
}

Map<String, Object?> _filterCatalog(
  Map<String, Object?> catalog, {
  String? domain,
}) {
  final commandsRaw = catalog['commands'];
  final commands = <Object?>[];
  if (commandsRaw is List) {
    for (final item in commandsRaw) {
      if (item is Map) {
        final map = item.cast<String, Object?>();
        if (domain == null || map['domain'] == domain) {
          commands.add(map);
        }
      }
    }
  }
  return <String, Object?>{
    'protocol': catalog['protocol'] ?? ctlProtocolVersion,
    'commands': commands,
    'offlineCommands': catalog['offlineCommands'] ?? kCtlOfflineCommands,
  };
}

Future<int> _runLogs(
  List<String> tokens,
  StringSink stdoutSink,
  StringSink stderrSink,
  _GlobalOptions options,
  Map<String, String> env,
) async {
  var levels = const <String>[];
  String? tag;
  DateTime? since;
  DateTime? until;
  String? grep;
  var lines = 80;
  var file = 'all';
  var follow = false;
  var raw = false;
  try {
    for (var index = 0; index < tokens.length; index++) {
      final token = tokens[index];
      String next() {
        if (index + 1 >= tokens.length) {
          throw CtlException(CtlErrorCodes.usage, '$token 缺少参数值');
        }
        return tokens[++index];
      }

      if (token == '--level') {
        levels = next()
            .split(',')
            .map((item) => item.trim().toUpperCase())
            .where((item) => item.isNotEmpty)
            .toList();
      } else if (token == '--tag') {
        tag = next();
      } else if (token == '--since') {
        since = parseCtlTimeBoundary(next());
      } else if (token == '--until') {
        until = parseCtlTimeBoundary(next());
      } else if (token == '--grep') {
        grep = next();
      } else if (token == '-n' || token == '--lines') {
        final parsed = int.tryParse(next());
        if (parsed == null || parsed < 1) {
          throw const CtlException(CtlErrorCodes.usage, '--lines 需要正整数');
        }
        lines = parsed > 5000 ? 5000 : parsed;
      } else if (token == '--file') {
        final value = next();
        if (value != 'current' && value != 'previous' && value != 'all') {
          throw const CtlException(
            CtlErrorCodes.usage,
            '--file 只支持 current / previous / all',
          );
        }
        file = value;
      } else if (token == '--follow') {
        follow = true;
      } else if (token == '--raw') {
        raw = true;
      } else if (!token.startsWith('-')) {
        throw CtlException(CtlErrorCodes.usage, 'logs 不接受位置参数：$token');
      } else {
        throw CtlException(CtlErrorCodes.usage, 'logs 未知参数：$token');
      }
    }
  } on CtlException catch (error) {
    return _emitError(stdoutSink, stderrSink, options.json, error);
  }

  final dataDirectory = resolveCtlDataDirectory(
    explicit: options.dataDir,
    environment: env,
  );
  final query = AppLogQuery(
    levels: levels,
    tag: tag,
    since: since,
    until: until,
    grep: grep,
    lines: lines,
    file: file,
    raw: raw,
  );
  try {
    final result = await readAppLogs(dataDirectory, query: query);
    if (result.filesRead.isEmpty) {
      return _emitError(
        stdoutSink,
        stderrSink,
        options.json,
        CtlException(
          CtlErrorCodes.notFound,
          '未找到日志文件：${p.join(dataDirectory.path, 'logs')}',
          hint: '确认数据目录正确（--data-dir），或启动一次 LGroup 生成日志',
        ),
      );
    }
    for (final entry in result.entries) {
      _writeLogEntry(stdoutSink, entry, json: options.json, raw: raw);
    }
    if (!options.json && result.entries.isEmpty) {
      stdoutSink.writeln('（无匹配日志）');
    }
    if (result.truncated && !options.json) {
      stderrSink.writeln(
        '提示：匹配 ${result.matchedEntries} 条，仅显示最后 ${result.entries.length} 条（用 -n 调整）',
      );
    }
    if (follow) {
      await _followAppLogs(
        dataDirectory,
        query: query,
        stdoutSink: stdoutSink,
        json: options.json,
        raw: raw,
      );
    }
    return ctlExitOk;
  } on CtlException catch (error) {
    return _emitError(stdoutSink, stderrSink, options.json, error);
  } on Object catch (error) {
    return _emitError(
      stdoutSink,
      stderrSink,
      options.json,
      CtlException(CtlErrorCodes.internal, '读取日志失败：$error'),
    );
  }
}

void _writeLogEntry(
  StringSink sink,
  AppLogEntry entry, {
  required bool json,
  required bool raw,
}) {
  if (json) {
    sink.writeln(jsonEncode(entry.toJson()));
  } else if (raw) {
    sink.writeln(formatAppLogEntryRaw(entry));
  } else {
    sink.writeln(
      '${entry.timestamp.toIso8601String()} [${entry.level}] [${entry.tag}] ${entry.message}',
    );
    if (entry.rawLines.length > 1) {
      sink.writeln(entry.detail);
    }
  }
}

Future<void> _followAppLogs(
  Directory dataDirectory, {
  required AppLogQuery query,
  required StringSink stdoutSink,
  required bool json,
  required bool raw,
}) async {
  final current = appLogFiles(dataDirectory, file: 'current').first;
  var processedLines = 0;
  var lastLength = -1;
  var first = true;
  while (true) {
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (!await current.exists()) {
      continue;
    }
    final length = await current.length();
    if (first) {
      first = false;
      lastLength = length;
      final existing = await _readExistingLineCount(current);
      processedLines = existing.lineCount;
      final pending = existing.pending;
      if (pending.isNotEmpty) {
        for (final entry in parseAppLogLines(<String>[pending])) {
          if (query.matches(entry)) {
            _writeLogEntry(stdoutSink, entry, json: json, raw: raw);
          }
        }
      }
      continue;
    }
    if (length < lastLength) {
      // 轮转后新文件从头开始。
      lastLength = length;
      processedLines = 0;
      continue;
    }
    if (length == lastLength) {
      continue;
    }
    lastLength = length;
    try {
      final lines = await current.readAsLines();
      if (lines.length < processedLines) {
        processedLines = 0;
      }
      final fresh = lines.skip(processedLines).toList();
      processedLines = lines.length;
      for (final entry in parseAppLogLines(fresh)) {
        if (query.matches(entry)) {
          _writeLogEntry(stdoutSink, entry, json: json, raw: raw);
        }
      }
    } on Object {
      // 读取与写入竞争时下一轮重试。
    }
  }
}

Future<({int lineCount, String pending})> _readExistingLineCount(
  File file,
) async {
  try {
    final lines = await file.readAsLines();
    if (lines.isEmpty) {
      return (lineCount: 0, pending: '');
    }
    return (lineCount: lines.length, pending: '');
  } on Object {
    return (lineCount: 0, pending: '');
  }
}

Future<int> _runAudit(
  List<String> tokens,
  StringSink stdoutSink,
  StringSink stderrSink,
  _GlobalOptions options,
  Map<String, String> env,
) async {
  var lines = 50;
  try {
    for (var index = 0; index < tokens.length; index++) {
      final token = tokens[index];
      if (token == '-n' || token == '--lines') {
        if (index + 1 >= tokens.length) {
          throw CtlException(CtlErrorCodes.usage, '$token 缺少参数值');
        }
        final parsed = int.tryParse(tokens[++index]);
        if (parsed == null || parsed < 1) {
          throw const CtlException(CtlErrorCodes.usage, '--lines 需要正整数');
        }
        lines = parsed > 5000 ? 5000 : parsed;
      } else {
        throw CtlException(CtlErrorCodes.usage, 'audit 未知参数：$token');
      }
    }
  } on CtlException catch (error) {
    return _emitError(stdoutSink, stderrSink, options.json, error);
  }
  final dataDirectory = resolveCtlDataDirectory(
    explicit: options.dataDir,
    environment: env,
  );
  final auditFile = ctlAuditFileForDataDirectory(dataDirectory);
  if (!await auditFile.exists()) {
    final data = <String, Object?>{
      'file': auditFile.path,
      'entries': <Object?>[],
      'message': '暂无 CLI 调用审计记录',
    };
    if (options.json) {
      _writeJson(stdoutSink, ctlOkEnvelope(data));
    } else {
      stdoutSink.writeln('暂无 CLI 调用审计记录（${auditFile.path}）');
    }
    return ctlExitOk;
  }
  final allLines = await auditFile.readAsLines();
  final tail = allLines.length > lines
      ? allLines.sublist(allLines.length - lines)
      : allLines;
  if (options.json) {
    _writeJson(
      stdoutSink,
      ctlOkEnvelope(<String, Object?>{'file': auditFile.path, 'entries': tail}),
    );
  } else if (tail.isEmpty) {
    stdoutSink.writeln('（暂无审计记录）');
  } else {
    for (final line in tail) {
      stdoutSink.writeln(line);
    }
  }
  return ctlExitOk;
}

Future<Map<String, Object?>> _offlineDoctor(
  Directory dataDirectory,
  File endpointFile,
) async {
  final checks = <Map<String, Object?>>[];
  void add(String name, String status, String detail) {
    checks.add(<String, Object?>{
      'name': name,
      'status': status,
      'detail': detail,
    });
  }

  if (await dataDirectory.exists()) {
    add('data_dir', 'ok', dataDirectory.path);
  } else {
    add('data_dir', 'fail', '数据目录不存在：${dataDirectory.path}');
  }
  final logsDir = Directory(p.join(dataDirectory.path, 'logs'));
  if (await logsDir.exists()) {
    final files = await logsDir
        .list()
        .where((entity) => entity is File)
        .map((entity) => p.basename(entity.path))
        .where((name) => name.startsWith('dobuilder'))
        .toList();
    add(
      'logs',
      files.isEmpty ? 'warn' : 'ok',
      files.isEmpty
          ? '日志目录为空：${logsDir.path}'
          : '日志文件 ${files.length} 份：${files.join(', ')}',
    );
  } else {
    add('logs', 'warn', '日志目录不存在：${logsDir.path}（主程序可能从未启动）');
  }
  if (await endpointFile.exists()) {
    try {
      await CtlEndpoint.read(endpointFile);
      add(
        'ctl_endpoint',
        'warn',
        '端点文件存在但主程序不可达（陈旧端点或正在退出）：${endpointFile.path}',
      );
    } on CtlException catch (error) {
      add('ctl_endpoint', 'fail', error.message);
    }
  } else {
    add('ctl_endpoint', 'warn', '主程序未运行（无端点文件）');
  }
  final auditFile = ctlAuditFileForDataDirectory(dataDirectory);
  if (await auditFile.exists()) {
    final size = await auditFile.length();
    add('audit_log', 'ok', '${auditFile.path}（${size}B）');
  } else {
    add('audit_log', 'ok', '尚未产生 CLI 调用审计');
  }
  final configFile = File(
    p.join(defaultCtlConfigRoot().path, AppConfigFiles.configFileName),
  );
  if (await configFile.exists()) {
    try {
      final decoded = jsonDecode(await configFile.readAsString());
      add(
        'config',
        decoded is Map ? 'ok' : 'warn',
        decoded is Map ? configFile.path : 'config.json 不是 JSON 对象',
      );
    } on Object catch (error) {
      add('config', 'warn', 'config.json 解析失败：$error');
    }
  } else {
    add('config', 'ok', '使用默认配置（未找到 ${configFile.path}）');
  }
  return <String, Object?>{
    'degraded': true,
    'appRunning': false,
    'dataDirectory': dataDirectory.path,
    'checks': checks,
  };
}

abstract final class AppConfigFiles {
  static const String configFileName = 'config.json';
}

int _doctorExitCode(Map<String, Object?> data) {
  final checks = data['checks'];
  if (checks is List) {
    for (final item in checks) {
      if (item is Map && item['status'] == 'fail') {
        return ctlExitFailure;
      }
    }
  }
  return ctlExitOk;
}

void _printDoctorHuman(StringSink out, Map<String, Object?> data) {
  if (data['degraded'] == true) {
    out.writeln('自检（离线基础模式：主程序未运行）');
  } else {
    out.writeln('自检结果');
  }
  final checks = data['checks'];
  if (checks is List) {
    for (final item in checks) {
      if (item is! Map) {
        continue;
      }
      final map = item.cast<String, Object?>();
      out.writeln(
        '[${map['status'] ?? 'warn'}] ${map['name'] ?? ''}: ${map['detail'] ?? ''}',
      );
    }
  }
}

void _printCatalogHuman(StringSink out, Map<String, Object?> data) {
  final commands = data['commands'];
  if (commands is! List || commands.isEmpty) {
    out.writeln('（没有匹配的命令）');
    return;
  }
  String? currentDomain;
  for (final item in commands) {
    if (item is! Map) {
      continue;
    }
    final map = item.cast<String, Object?>();
    final domain = '${map['domain'] ?? ''}';
    if (domain != currentDomain) {
      if (currentDomain != null) {
        out.writeln('');
      }
      currentDomain = domain;
      out.writeln('[$domain]');
    }
    final risk = '${map['risk'] ?? 'read'}';
    final flags = <String>[
      if (map['requiresUnlock'] == true) '需解锁',
      if (map['requiresAccount'] == true) '需登录',
      if (map['supportsDryRun'] == true) '支持 --dry-run',
    ];
    out.writeln(
      '  ${map['name']}  [$risk${flags.isEmpty ? '' : ' · ${flags.join(' · ')}'}]  ${map['summary'] ?? ''}',
    );
  }
  final offline = data['offlineCommands'];
  if (offline is List && offline.isNotEmpty) {
    out.writeln('');
    out.writeln('[offline 离线可用]');
    out.writeln('  ${offline.join(' / ')}');
  }
}

void _printHuman(StringSink out, Object? data) {
  if (data is Map) {
    _printMapLines(out, data.cast<String, Object?>(), 0);
    return;
  }
  if (data is List) {
    for (final item in data) {
      if (item is Map) {
        out.writeln('- ${jsonEncode(item)}');
      } else {
        out.writeln('- $item');
      }
    }
    return;
  }
  out.writeln(data ?? '（无返回）');
}

void _printMapLines(StringSink out, Map<String, Object?> map, int indent) {
  final prefix = ' ' * indent;
  for (final entry in map.entries) {
    final value = entry.value;
    if (value is Map) {
      out.writeln('$prefix${entry.key}:');
      _printMapLines(out, value.cast<String, Object?>(), indent + 2);
    } else if (value is List) {
      out.writeln('$prefix${entry.key}:');
      for (final item in value) {
        if (item is Map) {
          out.writeln('$prefix  -');
          _printMapLines(out, item.cast<String, Object?>(), indent + 4);
        } else {
          out.writeln('$prefix  - $item');
        }
      }
    } else if (value == null) {
      out.writeln('$prefix${entry.key}: -');
    } else {
      out.writeln('$prefix${entry.key}: $value');
    }
  }
}

int _emitError(
  StringSink stdoutSink,
  StringSink stderrSink,
  bool json,
  CtlException error,
) {
  if (json) {
    _writeJson(
      stdoutSink,
      ctlErrorEnvelope(error.code, error.message, hint: error.hint),
    );
  } else {
    stderrSink.writeln('错误：${error.message}');
    if (error.hint != null && error.hint!.isNotEmpty) {
      stderrSink.writeln('提示：${error.hint}');
    }
  }
  return ctlExitCodeForError(error.code);
}

void _writeJson(StringSink sink, Map<String, Object?> payload) {
  sink.writeln(jsonEncode(payload));
}
