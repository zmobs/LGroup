import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'center.dart';
import 'reminder.dart';
import 'sender.dart';
import 'store.dart';

/// CLI 退出码：与 agent 控制面的"用退出码说话"保持一致。
const int exitOk = 0;
const int exitUnexpected = 1;
const int exitUsage = 2;
const int exitStore = 3;
const int exitNotFound = 4;

/// `remind` 命令入口。CLI 只是 [ReminderCenter] 的一层壳：
/// 参数解析、数据目录解析、JSON 信封与退出码，不含业务规则。
///
/// [out]/[err] 可注入，测试里用 StringBuffer 抓输出。
Future<int> runReminderCli(
  List<String> argv, {
  required StringSink out,
  required StringSink err,
  Map<String, String>? environment,
  String? dataDirectory,
  String? storePath,
}) async {
  final env = environment ?? Platform.environment;
  final parsed = _parseArgs(argv);
  final json = parsed.flags.contains('json');

  void emitOk(Object? data) {
    if (json) {
      out.writeln(jsonEncode(<String, Object?>{'ok': true, 'data': data}));
    } else {
      _humanOk(parsed.command, data, out);
    }
  }

  int emitError(String code, String message, int exitCode) {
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

  final command = parsed.command;
  if (command == null || command.isEmpty) {
    out.writeln(_usage);
    return exitUsage;
  }
  if (command == 'help' || parsed.flags.contains('help')) {
    out.writeln(_usage);
    return exitOk;
  }

  try {
    final root = _resolveRootDirectory(env);
    final resolvedDataDirectory =
        dataDirectory ??
        await _resolveDataDirectory(root, parsed.options['data-dir']);
    final storeFile = storePath == null
        ? ReminderStore.defaultFile(resolvedDataDirectory)
        : File(storePath);
    final center = ReminderCenter(store: ReminderStore(storeFile));
    final now = DateTime.now();

    switch (command) {
      case 'add':
        final title = parsed.options['title'] ?? '';
        DateTime? scheduledAt;
        final rawAt = parsed.options['at'];
        if (rawAt != null) {
          final parsedAt = DateTime.tryParse(rawAt);
          if (parsedAt == null) {
            return emitError(
              'invalid_argument',
              '--at 需要 ISO 8601 时间，例如 2026-12-13T20:00:00+08:00',
              exitUsage,
            );
          }
          scheduledAt = parsedAt.toLocal();
        }
        final rawIn = parsed.options['in'];
        if (rawIn != null) {
          try {
            scheduledAt = now.add(parseRelativeDuration(rawIn));
          } on FormatException catch (error) {
            return emitError('invalid_argument', error.message, exitUsage);
          }
        }
        final kind =
            _kindFromOption(parsed.options['kind']) ??
            (scheduledAt != null ? ReminderKind.timer : ReminderKind.notice);
        ReminderCondition? condition;
        if (kind == ReminderKind.condition) {
          final panelId = (parsed.options['panel'] ?? '').trim();
          final metricId = (parsed.options['metric'] ?? '').trim();
          final threshold = num.tryParse(parsed.options['threshold'] ?? '');
          if (panelId.isEmpty || metricId.isEmpty || threshold == null) {
            throw const ReminderValidationException(
              '条件提醒需要 --panel / --metric / --threshold',
            );
          }
          condition = ReminderCondition(
            panelId: panelId,
            metricId: metricId,
            comparator:
                _comparatorFromOption(parsed.options['op']) ??
                ReminderComparator.gte,
            threshold: threshold,
            enabled: !parsed.flags.contains('disabled'),
          );
        }
        final reminder = await center.add(
          id: parsed.options['dedupe'] ?? parsed.options['id'],
          title: title,
          body: parsed.options['body'] ?? '',
          url: parsed.options['url'],
          kind: kind,
          severity:
              _severityFromOption(parsed.options['severity']) ??
              ReminderSeverity.info,
          source: parsed.options['source'] ?? 'cli',
          sender: _senderFromOptions(parsed.options),
          scheduledAt: scheduledAt,
          remindDaily: parsed.flags.contains('daily'),
          delivery: _deliveryFromOption(parsed.options['delivery']),
          condition: condition,
        );
        emitOk(reminder.toJson());
        return exitOk;

      case 'list':
        final status = _statusFromOption(parsed.options['status']);
        final reminders = await center.list(
          status: status,
          source: parsed.options['source'],
          senderId: parsed.options['sender'],
          kind: _kindFromOption(parsed.options['kind']),
          limit: int.tryParse(parsed.options['limit'] ?? ''),
        );
        emitOk(<String, Object?>{
          'count': reminders.length,
          'reminders': <Object?>[
            for (final reminder in reminders) reminder.toJson(),
          ],
        });
        return exitOk;

      case 'show':
      case 'ack':
      case 'cancel':
        final id = parsed.positional.isEmpty ? '' : parsed.positional.first;
        if (id.isEmpty) {
          return emitError('invalid_argument', '$command 需要提醒 id', exitUsage);
        }
        if (command == 'show') {
          final reminder = await center.get(id);
          if (reminder == null) {
            return emitError('not_found', '找不到提醒：$id', exitNotFound);
          }
          emitOk(reminder.toJson());
          return exitOk;
        }
        if (command == 'ack') {
          final reminder = await center.ack(id);
          emitOk(<String, Object?>{'id': reminder.id, 'status': 'done'});
          return exitOk;
        }
        final cancelled = await center.cancel(id);
        if (!cancelled) {
          return emitError('not_found', '找不到提醒：$id', exitNotFound);
        }
        emitOk(<String, Object?>{'id': id, 'cancelled': true});
        return exitOk;

      case 'import':
        final target = parsed.positional.isEmpty
            ? p.join(resolvedDataDirectory, 'reminder_inbox')
            : parsed.positional.first;
        final result = await center.importInbox(Directory(target));
        emitOk(<String, Object?>{
          'imported': result.imported,
          'skipped': result.skipped,
          'quarantined': result.quarantined,
        });
        return exitOk;

      case 'dirs':
        emitOk(<String, Object?>{
          'root': root,
          'dataDirectory': resolvedDataDirectory,
          'store': storeFile.path,
          'legacyInbox': p.join(resolvedDataDirectory, 'reminder_inbox'),
        });
        return exitOk;

      default:
        return emitError('invalid_argument', '未知命令：$command', exitUsage);
    }
  } on ReminderValidationException catch (error) {
    return emitError('invalid_argument', error.message, exitUsage);
  } on ReminderNotFoundException catch (error) {
    return emitError('not_found', error.toString(), exitNotFound);
  } on ReminderStoreException catch (error) {
    return emitError('store_error', error.message, exitStore);
  } on FileSystemException catch (error) {
    return emitError('store_error', '$error', exitStore);
  } on Object catch (error) {
    return emitError('internal', '$error', exitUnexpected);
  }
}

/// 相对时间：`30s` / `10m` / `2h` / `1d`，也接受 `1h30m`。
Duration parseRelativeDuration(String text) {
  final matches = RegExp(
    r'(\d+)\s*(d|h|m|s)',
    caseSensitive: false,
  ).allMatches(text.trim());
  if (matches.isEmpty) {
    throw const FormatException('相对时间格式不对，例如 10m / 2h / 1d');
  }
  var duration = Duration.zero;
  for (final match in matches) {
    final value = int.parse(match.group(1)!);
    duration += switch (match.group(2)!.toLowerCase()) {
      'd' => Duration(days: value),
      'h' => Duration(hours: value),
      'm' => Duration(minutes: value),
      _ => Duration(seconds: value),
    };
  }
  return duration;
}

// ---------------------------------------------------------------- 内部

const Set<String> _booleanFlags = <String>{'json', 'help', 'daily', 'disabled'};

class _ParsedArgs {
  _ParsedArgs({
    required this.command,
    required this.positional,
    required this.options,
    required this.flags,
  });

  final String? command;
  final List<String> positional;
  final Map<String, String> options;
  final Set<String> flags;
}

_ParsedArgs _parseArgs(List<String> argv) {
  final positional = <String>[];
  final options = <String, String>{};
  final flags = <String>{};
  String? command;
  for (var index = 0; index < argv.length; index++) {
    final argument = argv[index];
    if (argument.startsWith('--')) {
      final body = argument.substring(2);
      final equals = body.indexOf('=');
      if (equals >= 0) {
        options[body.substring(0, equals)] = body.substring(equals + 1);
        continue;
      }
      if (_booleanFlags.contains(body)) {
        flags.add(body);
        continue;
      }
      final hasValue =
          index + 1 < argv.length && !argv[index + 1].startsWith('--');
      if (hasValue) {
        options[body] = argv[++index];
      } else {
        flags.add(body);
      }
      continue;
    }
    if (command == null) {
      command = argument;
    } else {
      positional.add(argument);
    }
  }
  return _ParsedArgs(
    command: command,
    positional: positional,
    options: options,
    flags: flags,
  );
}

String _resolveRootDirectory(Map<String, String> env) {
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

/// 与 Flutter 端 `AppConfig` 一致：`config.json` 里配过数据目录就用配置值。
Future<String> _resolveDataDirectory(String root, String? override) async {
  if (override != null && override.trim().isNotEmpty) {
    return override.trim();
  }
  final config = File(p.join(root, 'config.json'));
  if (await config.exists()) {
    try {
      final decoded = jsonDecode(await config.readAsString());
      if (decoded is Map) {
        final configured = '${decoded['dataDirectory'] ?? ''}'.trim();
        if (configured.isNotEmpty) {
          return configured;
        }
      }
    } on FormatException {
      // 配置读坏了按默认目录走；`remind dirs` 能看到最终解析结果。
    } on FileSystemException {
      // 同上。
    }
  }
  return p.join(root, 'data');
}

ReminderSender? _senderFromOptions(Map<String, String?> options) {
  final name = (options['from'] ?? '').trim();
  if (name.isEmpty) {
    return null;
  }
  final source = (options['source'] ?? 'cli').trim();
  final id = source.isEmpty ? 'cli' : source;
  return ReminderSender(kind: ReminderSenderKind.cli, id: id, name: name);
}

ReminderKind? _kindFromOption(String? value) {
  switch (value) {
    case null:
    case '':
    case 'all':
      return null;
    case 'timer':
      return ReminderKind.timer;
    case 'notice':
      return ReminderKind.notice;
    case 'condition':
      return ReminderKind.condition;
    default:
      throw ReminderValidationException(
        '--kind 只能是 timer / notice / condition',
      );
  }
}

ReminderComparator? _comparatorFromOption(String? value) {
  switch (value) {
    case null:
    case '':
      return null;
    default:
      for (final comparator in ReminderComparator.values) {
        if (comparator.name == value) {
          return comparator;
        }
      }
      throw ReminderValidationException('--op 只能是 gte / gt / lte / lt');
  }
}

ReminderDelivery? _deliveryFromOption(String? value) {
  if (value == null || value.isEmpty) {
    return null;
  }
  for (final delivery in ReminderDelivery.values) {
    if (delivery.name == value) {
      return delivery;
    }
  }
  throw ReminderValidationException(
    '--delivery 只能是 toast / confirm / tray / sound / silent',
  );
}

ReminderSeverity? _severityFromOption(String? value) {
  if (value == null || value.isEmpty) {
    return null;
  }
  for (final severity in ReminderSeverity.values) {
    if (severity.name == value) {
      return severity;
    }
  }
  throw ReminderValidationException('--severity 只能是 info / warn / error');
}

ReminderStatus? _statusFromOption(String? value) {
  switch (value) {
    case null:
    case '':
    case 'all':
      return null;
    case 'pending':
      return ReminderStatus.pending;
    case 'done':
      return ReminderStatus.done;
    default:
      throw ReminderValidationException('--status 只能是 pending / done / all');
  }
}

/// 人读模式下的时间：UTC 存的时间转成本地，精确到分钟。
String _formatMoment(String raw) {
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) {
    return raw;
  }
  final local = parsed.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

void _humanOk(String? command, Object? data, StringSink out) {
  switch (command) {
    case 'add':
      final map = data as Map<String, Object?>;
      out.writeln(
        '已添加 #${map['id']}  ${map['title']}'
        '（${map['kind'] == 'timer' ? '定时' : '通知'}）',
      );
      return;
    case 'list':
      final map = data as Map<String, Object?>;
      final reminders = (map['reminders'] as List).cast<Map<String, Object?>>();
      if (reminders.isEmpty) {
        out.writeln('没有提醒');
        return;
      }
      for (final item in reminders) {
        final mark = item['status'] == 'done' ? '✓' : '·';
        final when = _formatMoment('${item['scheduledAt']}');
        final sender = item['sender'];
        final senderName =
            sender is Map && '${sender['name'] ?? ''}'.trim().isNotEmpty
            ? '${sender['name']}'.trim()
            : '${item['source']}';
        out.writeln(
          '$mark [$when] ${item['title']}'
          '（$senderName · ${item['severity']}）',
        );
      }
      out.writeln('共 ${reminders.length} 条');
      return;
    case 'show':
      final map = data as Map<String, Object?>;
      for (final entry in map.entries) {
        out.writeln('${entry.key}: ${entry.value ?? ''}');
      }
      return;
    case 'ack':
      out.writeln('已确认 #${(data as Map<String, Object?>)['id']}');
      return;
    case 'cancel':
      out.writeln('已删除 #${(data as Map<String, Object?>)['id']}');
      return;
    case 'import':
      final map = data as Map<String, Object?>;
      out.writeln(
        '导入 ${map['imported']} 条（跳过 ${map['skipped']}，'
        '坏文件 ${map['quarantined']}）',
      );
      return;
    case 'dirs':
      final map = data as Map<String, Object?>;
      for (final entry in map.entries) {
        out.writeln('${entry.key}: ${entry.value}');
      }
      return;
    default:
      out.writeln(data);
      return;
  }
}

const String _usage =
    '''
提醒中心 CLI（纯 Dart，Flutter 界面只是它的一个客户端）

用法：remind <命令> [选项]

命令：
  add      新增一条提醒/通知
  list     列出提醒（默认全部，按创建时间从新到旧）
  show     查看一条（remind show <id>）
  ack      确认/完成一条（remind ack <id>）
  cancel   删除一条（remind cancel <id>）
  import   导入旧格式收件箱目录（默认 <数据目录>/reminder_inbox）
  dirs     打印解析出的数据目录与存储路径

add 选项：
  --title <文本>        必填，最多 ${ReminderLimits.titleMaxLength} 字
  --body <文本>         正文/详情，最多 ${ReminderLimits.bodyMaxLength} 字
  --url <http(s)://…>   相关链接
    --kind timer|notice|condition
                          默认：给了 --at/--in 就是 timer，否则 notice
    --panel <id>          条件提醒：数据面板 id
    --metric <id>         条件提醒：指标 id
    --op gte|gt|lte|lt    条件提醒：比较方式，默认 gte
    --threshold <数值>    条件提醒：阈值
    --disabled            条件提醒：创建后先停用
  --severity info|warn|error
    --source <标识>       来源应用，默认 cli
    --from <名称>         发信人展示名（默认同来源标识）
    --delivery toast|confirm|tray|sound|silent
                          单条投递方式；省略表示跟随全局默认
    --at <ISO 时间>       定时提醒的到点时间
  --in <相对时间>       例如 10m / 2h / 1d，与 --at 二选一
  --dedupe <键>         幂等键；同键重复投递只保留第一条
  --daily               定时提醒「每天提前提醒」（与界面上的开关一致）
  --json                输出机器可读的 JSON 信封

  list 选项：
    --status pending|done|all   --source <标识>   --sender <发信人 id>
    --kind timer|notice|condition
  --limit <n>                 --json

全局选项：
  --data-dir <目录>      覆盖数据目录（默认按平台 + config.json 解析）
  --store <文件>         覆盖存储文件路径
  --json                 机器可读输出：{"ok":true,"data":…} / {"ok":false,"code":…}

退出码：0 成功、2 参数错误、3 存储错误、4 找不到、1 其它。
''';
