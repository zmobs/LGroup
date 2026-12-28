import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'credentials.dart';
import 'git_reference.dart';
import 'version_report.dart';
import 'version_service.dart';

/// 退出码：与 remind CLI 一样「用退出码说话」，便于脚本判断。
const int exitOk = 0;

/// 至少一台分身与最新产物明确不一致。
const int exitDrift = 1;
const int exitUsage = 2;

/// 本机凭据/数据目录不可用或解不开。
const int exitCredentials = 3;

/// 网络失败或服务端拒绝（401 / 403 / 5xx）。
const int exitRemote = 4;

/// 本机状态文件不存在 / 不可读（`lan` 子命令）。
const int exitStatusUnavailable = 5;

const String _usage = '''
dobuilder-version：分身版本巡检 + 本机网络通道状态查询（主终端本机运行）

用法：
  dobuilder-version check [选项]
  dobuilder-version lan [--json] [--data-dir DIR]
  dobuilder-version network [--json] [--data-dir DIR]

选项：
  --json                 输出 JSON 信封（{"ok":true,"data":...}）
  --data-dir DIR         指定主终端数据目录（默认读 config.json / %APPDATA%）
  --server-url URL       显式服务器地址（需与下面两项一起给）
  --terminal-id ID       显式终端 id
  --token TOKEN          显式终端 token
  --room ROOM            显式房间名（默认取凭据里的 room）
  --include-primary      连主终端一起检查（默认只查分身）
  --ref-sha SHA          服务端没有产物索引时，用它作为参考提交
  --repo DIR             --ref-sha 缺省时从这里读 git HEAD（默认当前目录）
  --no-git               不读本地 git HEAD（产物索引为空时报告「无产物」）
  -h, --help             显示本帮助

lan：读取主终端落盘的局域网直连诊断（<数据目录>/lan_direct/status.json），
     查看监听是否可用、收到哪些 beacon（含未匹配 bot 名册的）、是否已建连。

network：读取主终端统一网络通道诊断（<数据目录>/network/status.json），
     查看云端 WS、局域网直连等内置通道的统一状态、最近错误与细节。

凭据优先级：显式参数 → 环境变量（DOBUILDER_SERVER_URL / DOBUILDER_TERMINAL_ID /
DOBUILDER_TERMINAL_TOKEN）→ <数据目录>/chat/credentials.json。

退出码：0 正常；1 有分身与最新产物不一致；2 参数错误；
        3 本机凭据不可用；4 网络失败或服务端拒绝；5 状态文件不存在。
''';

/// `dobuilder-version` 入口。
///
/// 只做参数解析、凭据解析、调用巡检服务与渲染；业务判定都在
/// [SatelliteVersionService] 与 `version_report.dart` 里，便于单测。
Future<int> runVersionCli(
  List<String> argv, {
  required StringSink out,
  required StringSink err,
  Map<String, String>? environment,
  String? dataDirectory,
  http.Client? client,
  DateTime Function()? clock,
  bool? isWindows,
}) async {
  final parsed = _parseArgs(argv);
  final json = parsed.flags.contains('json');

  if (parsed.flags.contains('help') || parsed.command == 'help') {
    out.writeln(_usage);
    return exitOk;
  }
  if (parsed.command.isEmpty) {
    out.writeln(_usage);
    return exitUsage;
  }
  if (parsed.command != 'check' &&
      parsed.command != 'lan' &&
      parsed.command != 'network') {
    return _emitError(
      json: json,
      out: out,
      err: err,
      code: 'unknown_command',
      message: '未知命令：${parsed.command}（可用 check / lan / network / help）',
      exitCode: exitUsage,
    );
  }
  if (parsed.error != null) {
    return _emitError(
      json: json,
      out: out,
      err: err,
      code: 'invalid_arguments',
      message: parsed.error!,
      exitCode: exitUsage,
    );
  }
  if (parsed.command == 'lan') {
    return _runLanCli(
      json: json,
      out: out,
      err: err,
      environment: environment,
      dataDirectory: dataDirectory ?? parsed.options['data-dir'],
      clock: clock,
    );
  }
  if (parsed.command == 'network') {
    return _runNetworkCli(
      json: json,
      out: out,
      err: err,
      environment: environment,
      dataDirectory: dataDirectory ?? parsed.options['data-dir'],
      clock: clock,
    );
  }

  final ResolvedSatelliteCredentials resolved;
  try {
    resolved = await resolveSatelliteCredentials(
      dataDirectory: dataDirectory ?? parsed.options['data-dir'],
      serverUrl: parsed.options['server-url'],
      terminalId: parsed.options['terminal-id'],
      token: parsed.options['token'],
      room: parsed.options['room'],
      environment: environment,
      isWindows: isWindows,
    );
  } on SatelliteCredentialException catch (error) {
    return _emitError(
      json: json,
      out: out,
      err: err,
      code: error.code,
      message: error.message,
      exitCode: exitCredentials,
    );
  }

  // 产物索引为空时用主终端当前提交兜底：本机在仓库里跑时零配置生效。
  var fallbackSha = (parsed.options['ref-sha'] ?? '').trim();
  var fallbackLabel = '指定提交';
  if (fallbackSha.isEmpty && !parsed.flags.contains('no-git')) {
    final env = environment ?? Platform.environment;
    fallbackSha =
        (await resolveGitHead(
          directory: parsed.options['repo'] ?? env['DOBUILDER_REPO_DIR'],
        )) ??
        '';
    fallbackLabel = '主终端代码';
  }

  final SatelliteVersionReport report;
  try {
    report = await SatelliteVersionService(client: client).check(
      credentials: resolved.credentials,
      includePrimary: parsed.flags.contains('include-primary'),
      clock: clock,
      fallbackSha: fallbackSha,
      fallbackLabel: fallbackLabel,
    );
  } on SatelliteRequestException catch (error) {
    return _emitError(
      json: json,
      out: out,
      err: err,
      code: error.code,
      message: error.message,
      exitCode: exitRemote,
    );
  }

  if (json) {
    out.writeln(
      jsonEncode(<String, Object?>{'ok': true, 'data': report.toJson()}),
    );
  } else {
    _renderHuman(report, out, source: resolved.source);
  }
  return report.driftCount > 0 ? exitDrift : exitOk;
}

int _emitError({
  required bool json,
  required StringSink out,
  required StringSink err,
  required String code,
  required String message,
  required int exitCode,
}) {
  if (json) {
    out.writeln(
      jsonEncode(<String, Object?>{
        'ok': false,
        'code': code,
        'error': message,
      }),
    );
  } else {
    err.writeln('错误：$message');
  }
  return exitCode;
}

Future<int> _runLanCli({
  required bool json,
  required StringSink out,
  required StringSink err,
  Map<String, String>? environment,
  String? dataDirectory,
  DateTime Function()? clock,
}) async {
  final resolvedDir = await resolveDataDirectory(
    explicit: dataDirectory,
    environment: environment,
  );
  final file = File(
    '$resolvedDir${Platform.pathSeparator}lan_direct${Platform.pathSeparator}status.json',
  );
  if (!await file.exists()) {
    return _emitError(
      json: json,
      out: out,
      err: err,
      code: 'lan_status_missing',
      message:
          '找不到局域网直连状态文件：${file.path}'
          '（LGroup 主终端是否在运行？打开「分身」页后会自动刷新）',
      exitCode: exitStatusUnavailable,
    );
  }
  Map<String, dynamic>? payload;
  try {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is Map) {
      payload = Map<String, dynamic>.from(decoded);
    }
  } on Object catch (error) {
    return _emitError(
      json: json,
      out: out,
      err: err,
      code: 'lan_status_corrupt',
      message: '局域网直连状态文件无法解析（${file.path}）：$error',
      exitCode: exitStatusUnavailable,
    );
  }
  if (payload == null) {
    return _emitError(
      json: json,
      out: out,
      err: err,
      code: 'lan_status_corrupt',
      message: '局域网直连状态文件不是 JSON 对象：${file.path}',
      exitCode: exitStatusUnavailable,
    );
  }
  final now = clock?.call() ?? DateTime.now();
  final updatedAtRaw = payload['updatedAt'];
  DateTime? updatedAt;
  if (updatedAtRaw is String && updatedAtRaw.isNotEmpty) {
    updatedAt = DateTime.tryParse(updatedAtRaw);
  }
  final ageSeconds = updatedAt == null
      ? null
      : now.difference(updatedAt.toLocal()).inMilliseconds ~/ 1000;
  final fresh = ageSeconds != null && ageSeconds >= -5 && ageSeconds <= 30;
  final alive = payload['alive'] == true;
  if (json) {
    out.writeln(
      jsonEncode(<String, Object?>{
        'ok': true,
        'data': <String, Object?>{
          ...payload,
          'file': file.path,
          'fresh': fresh,
          'ageSeconds': ageSeconds,
        },
      }),
    );
  } else {
    _renderLanHuman(
      payload,
      out,
      filePath: file.path,
      fresh: fresh,
      alive: alive,
      ageSeconds: ageSeconds,
    );
  }
  return exitOk;
}

void _renderLanHuman(
  Map<String, dynamic> payload,
  StringSink out, {
  required String filePath,
  required bool fresh,
  required bool alive,
  required int? ageSeconds,
}) {
  out.writeln('局域网直连状态（主终端）');
  out.writeln('状态文件：$filePath');
  final updatedAtRaw = payload['updatedAt'];
  out.writeln(
    '更新时间：${updatedAtRaw is String && updatedAtRaw.isNotEmpty ? updatedAtRaw : '-'}'
    '${ageSeconds == null ? '' : '（${ageSeconds}s 前）'}'
    '${fresh ? '' : '  [已过期：主终端可能已退出，或协调器未运行]'}',
  );
  out.writeln('进程存活：${alive ? '是' : '否（协调器已停止）'}');
  final listenerRaw = payload['listener'];
  final listener = listenerRaw is Map
      ? Map<String, dynamic>.from(listenerRaw)
      : <String, dynamic>{};
  final active = listener['active'] == true;
  final error = listener['error'];
  final localAddressesRaw = listener['localAddresses'];
  final localAddresses = localAddressesRaw is List
      ? localAddressesRaw.whereType<Object>().map((value) => '$value').toList()
      : const <String>[];
  out.writeln(
    'beacon 监听：${active ? '正常' : '不可用'}'
    '${error is String && error.isNotEmpty ? '（$error）' : ''}',
  );
  out.writeln(
    '本机地址：${localAddresses.isEmpty ? '-' : localAddresses.join('、')}',
  );
  out.writeln(
    '收包：${listener['packetsReceived'] ?? 0} 个；'
    '最后收包：${listener['lastPacketAt'] ?? '-'} '
    '来源=${listener['lastPacketFrom'] ?? '-'} '
    'device=${listener['lastPacketTerminalId'] ?? '-'}',
  );
  final ownersRaw = payload['botOwners'];
  final owners = ownersRaw is List
      ? ownersRaw.whereType<Object>().map((value) => '$value').toList()
      : const <String>[];
  out.writeln('名册 bot 归属：${owners.isEmpty ? '(空)' : owners.join('、')}');
  final beaconsRaw = payload['beacons'];
  final beacons = beaconsRaw is List
      ? beaconsRaw
            .whereType<Map>()
            .map((raw) => Map<String, dynamic>.from(raw))
            .toList()
      : const <Map<String, dynamic>>[];
  if (beacons.isEmpty) {
    out.writeln('已收 beacon：无（同网段没有任何 daemon 广播，或本机未收到多播）');
  } else {
    out.writeln('已收 beacon（${beacons.length} 台）：');
    for (final beacon in beacons) {
      out.writeln(
        '  device=${beacon['terminalId'] ?? '-'} name=${beacon['name'] ?? '-'} '
        '来源=${beacon['address'] ?? '-'}:${beacon['port'] ?? '-'} '
        '匹配=${beacon['matched'] == true ? '是' : '否'} '
        '最后收到=${beacon['lastSeenAt'] ?? '-'}',
      );
    }
  }
  final connected = payload['connectedTerminalId'];
  out.writeln(
    '已建连：${connected is String && connected.isNotEmpty ? connected : '无'}',
  );
  final ticketRaw = payload['ticket'];
  final ticket = ticketRaw is Map
      ? Map<String, dynamic>.from(ticketRaw)
      : <String, dynamic>{};
  out.writeln(
    '直连票据：${ticket['present'] == true ? '已持有（botId=${ticket['botId'] ?? '-'}）' : '无'}',
  );
  out.writeln(
    'beacon 超时：${payload['beaconTimeoutSeconds'] ?? '-'}s；'
    '状态文件 30s 内刷新视为实时。',
  );
}

Future<int> _runNetworkCli({
  required bool json,
  required StringSink out,
  required StringSink err,
  Map<String, String>? environment,
  String? dataDirectory,
  DateTime Function()? clock,
}) async {
  final resolvedDir = await resolveDataDirectory(
    explicit: dataDirectory,
    environment: environment,
  );
  final file = File(
    '$resolvedDir${Platform.pathSeparator}network${Platform.pathSeparator}status.json',
  );
  if (!await file.exists()) {
    return _emitError(
      json: json,
      out: out,
      err: err,
      code: 'network_status_missing',
      message:
          '找不到网络通道状态文件：${file.path}'
          '（LGroup 主终端是否在运行？主终端启动后会自动写入）',
      exitCode: exitStatusUnavailable,
    );
  }
  Map<String, dynamic>? payload;
  try {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is Map) {
      payload = Map<String, dynamic>.from(decoded);
    }
  } on Object catch (error) {
    return _emitError(
      json: json,
      out: out,
      err: err,
      code: 'network_status_corrupt',
      message: '网络通道状态文件无法解析（${file.path}）：$error',
      exitCode: exitStatusUnavailable,
    );
  }
  if (payload == null || payload['channels'] is! List) {
    return _emitError(
      json: json,
      out: out,
      err: err,
      code: 'network_status_corrupt',
      message: '网络通道状态文件缺少 channels 列表：${file.path}',
      exitCode: exitStatusUnavailable,
    );
  }
  final now = clock?.call() ?? DateTime.now();
  final updatedAtRaw = payload['updatedAt'];
  DateTime? updatedAt;
  if (updatedAtRaw is String && updatedAtRaw.isNotEmpty) {
    updatedAt = DateTime.tryParse(updatedAtRaw);
  }
  final ageSeconds = updatedAt == null
      ? null
      : now.difference(updatedAt.toLocal()).inMilliseconds ~/ 1000;
  // 监督器状态稳定时至少每 30s 刷新一次文件，这里留出余量避免误报过期。
  final fresh = ageSeconds != null && ageSeconds >= -5 && ageSeconds <= 45;
  final alive = payload['alive'] == true;
  if (json) {
    out.writeln(
      jsonEncode(<String, Object?>{
        'ok': true,
        'data': <String, Object?>{
          ...payload,
          'file': file.path,
          'fresh': fresh,
          'ageSeconds': ageSeconds,
        },
      }),
    );
  } else {
    _renderNetworkHuman(
      payload,
      out,
      filePath: file.path,
      fresh: fresh,
      alive: alive,
      ageSeconds: ageSeconds,
    );
  }
  return exitOk;
}

void _renderNetworkHuman(
  Map<String, dynamic> payload,
  StringSink out, {
  required String filePath,
  required bool fresh,
  required bool alive,
  required int? ageSeconds,
}) {
  out.writeln('网络通道状态（主终端）');
  out.writeln('状态文件：$filePath');
  final updatedAtRaw = payload['updatedAt'];
  out.writeln(
    '更新时间：${updatedAtRaw is String && updatedAtRaw.isNotEmpty ? updatedAtRaw : '-'}'
    '${ageSeconds == null ? '' : '（${ageSeconds}s 前）'}'
    '${fresh ? '' : '  [已过期：主终端可能已退出，或监督器未运行]'}',
  );
  out.writeln('进程存活：${alive ? '是' : '否（监督器已停止）'}');
  final channels = (payload['channels'] as List<Object?>)
      .whereType<Map>()
      .map((raw) => Map<String, dynamic>.from(raw))
      .toList();
  if (channels.isEmpty) {
    out.writeln('通道：无');
    return;
  }
  out.writeln('通道（${channels.length} 条）：');
  for (final channel in channels) {
    final id = channel['id'] ?? '-';
    final kind = channel['kind'] ?? '-';
    final state = channel['state'] ?? '-';
    final error = channel['lastError'] is String
        ? channel['lastError'] as String
        : '';
    final activity = channel['lastActivityAt'];
    final detailsRaw = channel['details'];
    final details = detailsRaw is Map
        ? detailsRaw.entries
              .map((entry) => '${entry.key}=${entry.value}')
              .join(', ')
        : '';
    final statsRaw = channel['stats'];
    final stats = statsRaw is Map ? statsRaw : null;
    final statsText = stats == null
        ? ''
        : ' 切换=${stats['stateChanges'] ?? 0}'
              ' 错误=${stats['errorTransitions'] ?? 0}';
    out.writeln(
      '  $id ($kind) 状态=$state'
      '${error.isEmpty ? '' : ' 错误=$error'}'
      '$statsText'
      '${activity is String && activity.isNotEmpty ? ' 最后活动=$activity' : ''}'
      '${details.isEmpty ? '' : ' [$details]'}',
    );
  }
  out.writeln('状态文件 45s 内刷新视为实时。');
}

void _renderHuman(
  SatelliteVersionReport report,
  StringSink out, {
  required String source,
}) {
  out.writeln('分身版本检查');
  out.writeln('服务器：${report.serverUrl}');
  if (report.reference == 'git') {
    out.writeln(
      '参考版本：主终端代码 ${_shortSha(report.referenceSha)}'
      '（服务端没有产物索引，退回本机提交）',
    );
  }
  out.writeln('检查时间：${_formatTime(report.checkedAt)}（凭据来源：$source）');
  if (report.devices.isEmpty) {
    out.writeln('没有已认领的分身名额（或本账号下还没有分身）。');
    return;
  }

  final rows = <List<String>>[
    <String>['设备', '平台', '在线', '运行版本', '构建日期', '参考', '结论'],
    for (final device in report.devices)
      <String>[
        device.device.displayName,
        device.device.platform.isEmpty ? '-' : device.device.platform,
        device.device.online ? '是' : '否',
        device.device.version.trim().isEmpty
            ? '-'
            : device.device.version.trim(),
        device.builtAtLabel,
        device.shortLatest.isEmpty ? '-' : device.shortLatest,
        device.message,
      ],
  ];
  final widths = List<int>.filled(rows.first.length, 0);
  for (final row in rows) {
    for (var index = 0; index < row.length; index++) {
      final width = _displayWidth(row[index]);
      if (width > widths[index]) {
        widths[index] = width;
      }
    }
  }
  for (final row in rows) {
    out.writeln(
      <String>[
        for (var index = 0; index < row.length; index++)
          _padRight(row[index], widths[index]),
      ].join('  ').trimRight(),
    );
  }

  out.writeln(
    '汇总：${report.devices.length} 台；一致 ${report.consistent}，'
    '不一致 ${report.mismatch}，产物不唯一 ${report.ambiguous}，'
    '不可比 ${report.uncomparable}，未知 ${report.unknown}，无产物 ${report.noArtifact}',
  );
  if (report.driftCount > 0) {
    out.writeln('存在版本不一致的分身：先升级对应分身后重试。');
  }
}

String _shortSha(String sha) => sha.length <= 7 ? sha : sha.substring(0, 7);

String _formatTime(DateTime time) {
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}

/// 粗略显示宽度：中文按 2 列算，够用即可，不引入额外依赖。
int _displayWidth(String value) {
  var width = 0;
  for (final rune in value.runes) {
    width += rune > 0x2e80 ? 2 : 1;
  }
  return width;
}

String _padRight(String value, int width) {
  final padding = width - _displayWidth(value);
  return padding <= 0 ? value : '$value${' ' * padding}';
}

class _ParsedArgs {
  _ParsedArgs({
    required this.command,
    required this.flags,
    required this.options,
    this.error,
  });

  final String command;
  final Set<String> flags;
  final Map<String, String> options;
  final String? error;
}

_ParsedArgs _parseArgs(List<String> argv) {
  final flags = <String>{};
  final options = <String, String>{};
  var command = '';
  String? error;
  const valueOptions = <String>{
    'data-dir',
    'server-url',
    'terminal-id',
    'token',
    'room',
    'ref-sha',
    'repo',
  };

  for (var index = 0; index < argv.length; index++) {
    final arg = argv[index];
    if (arg == '-h' || arg == '--help') {
      flags.add('help');
      continue;
    }
    if (arg.startsWith('--')) {
      final name = arg.substring(2);
      if (name == 'json' || name == 'include-primary' || name == 'no-git') {
        flags.add(name);
        continue;
      }
      if (!valueOptions.contains(name)) {
        error ??= '未知选项：$arg';
        continue;
      }
      if (index + 1 >= argv.length) {
        error ??= '选项 $arg 缺少值';
        continue;
      }
      options[name] = argv[++index];
      continue;
    }
    if (arg.startsWith('-')) {
      error ??= '未知选项：$arg';
      continue;
    }
    if (command.isEmpty) {
      command = arg;
    } else {
      error ??= '多余的参数：$arg';
    }
  }
  return _ParsedArgs(
    command: command,
    flags: flags,
    options: options,
    error: error,
  );
}
