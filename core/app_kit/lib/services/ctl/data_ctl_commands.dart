import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';

import '../../data/app_config.dart';
import '../../data/diary_meta_database.dart';
import '../../data/diary_repository.dart';
import '../../data/diary_search.dart';
import '../../data/diary_tag_repository.dart';
import '../../data/diary_variable_repository.dart';
import '../../data/diary_variables.dart';
import '../../models/backup_models.dart';
import '../../models/diary_reminder.dart';
import '../../models/task_record.dart';
import '../../modules/dashboard/application/reminder_service.dart';
import '../../modules/task/records/task_center_service.dart';
import '../../services/backup/backup_service.dart';
import 'ctl_command_registry.dart';

Map<String, Object?> _schema(
  Map<String, Object?> properties, {
  List<String> required = const <String>[],
}) {
  return <String, Object?>{
    'type': 'object',
    'properties': properties,
    'required': required,
    'additionalProperties': false,
  };
}

Map<String, Object?> _str() => <String, Object?>{'type': 'string'};
Map<String, Object?> _bool() => <String, Object?>{'type': 'boolean'};
Map<String, Object?> _int() => <String, Object?>{'type': 'integer'};
Map<String, Object?> _pos() => <String, Object?>{
  'type': 'array',
  'items': <String, Object?>{'type': 'string'},
};

T _require<T>(T? value, String service) {
  if (value == null) {
    throw CtlException(CtlErrorCodes.notReady, '$service 尚未就绪');
  }
  return value;
}

String _requiredId(CtlInvokeContext context, {String key = 'id'}) {
  final direct = context.stringArg(key);
  if (direct != null && direct.trim().isNotEmpty) {
    return direct.trim();
  }
  final positional = context.positional();
  if (positional.isNotEmpty && positional.first.trim().isNotEmpty) {
    return positional.first.trim();
  }
  throw CtlException(CtlErrorCodes.invalidArgs, '缺少必填参数：$key（或位置参数）');
}

Map<String, Object?> _reminderJson(DiaryReminder item) {
  return <String, Object?>{
    'id': item.id,
    'scheduledAt': item.scheduledAt.toIso8601String(),
    'message': item.message,
    'status': item.status,
    'kind': item.kind.name,
    'source': item.source,
    'remindDaily': item.remindDaily,
    'notifiedAt': item.notifiedAt?.toIso8601String(),
    'createdAt': item.createdAt?.toIso8601String(),
    'completedAt': item.completedAt?.toIso8601String(),
    'isAwaitingAck': item.isAwaitingAck,
  };
}

Map<String, Object?> _variableJson(DiaryVariable variable) {
  return <String, Object?>{
    'id': variable.id,
    'name': variable.name,
    'unit': variable.unit,
    'scale': variable.scale,
    'createdAt': variable.createdAt.toIso8601String(),
    'updatedAt': variable.updatedAt.toIso8601String(),
  };
}

List<CtlCommand> buildReminderCtlCommands(
  ReminderService? Function() provider,
) {
  return <CtlCommand>[
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'reminders.list',
        domain: 'reminders',
        action: 'list',
        summary: '列出提醒与待确认通知',
        params: _schema(<String, Object?>{
          'status': <String, Object?>{
            'type': 'string',
            'enum': <String>['pending', 'done'],
          },
        }),
        risk: CtlRisk.read,
      ),
      handler: (context) async {
        final service = _require(provider(), '提醒服务');
        final status = context.stringArg('status');
        final items = service.reminders
            .where((item) => status == null || item.status == status)
            .map(_reminderJson)
            .toList();
        final notices = <Object?>[
          for (final notice in service.notices)
            <String, Object?>{
              'id': notice.id,
              'reminderId': notice.reminder.id,
              'daysAhead': notice.daysAhead,
              'summaryCount': notice.summaryCount,
            },
        ];
        return <String, Object?>{
          'reminders': items,
          'notices': notices,
          'unconfirmedCount': service.unconfirmedCount,
        };
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'reminders.stats',
        domain: 'reminders',
        action: 'stats',
        summary: '提醒统计（待办/完成/待确认）',
        params: _schema(const <String, Object?>{}),
        risk: CtlRisk.read,
      ),
      handler: (context) async {
        final service = _require(provider(), '提醒服务');
        final stats = await service.stats();
        return <String, Object?>{
          'pending': stats.pending,
          'done': stats.done,
          'unconfirmedCount': service.unconfirmedCount,
        };
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'reminders.add',
        domain: 'reminders',
        action: 'add',
        summary: '新建提醒（绝对时间 at 或相对时间 in，如 10m/2h）',
        params: _schema(
          <String, Object?>{
            'message': _str(),
            'at': _str(),
            'in': _str(),
            'remindDaily': _bool(),
          },
          required: <String>['message'],
        ),
        risk: CtlRisk.write,
      ),
      handler: (context) async {
        final service = _require(provider(), '提醒服务');
        final message = context.stringArg('message') ?? '';
        final at = context.stringArg('at');
        final inValue = context.stringArg('in');
        final remindDaily = context.boolArg('remindDaily');
        final DiaryReminder created;
        if (inValue != null && inValue.trim().isNotEmpty) {
          created = await service.addReminderIn(
            relative: inValue.trim(),
            message: message,
            remindDaily: remindDaily,
          );
        } else if (at != null && at.trim().isNotEmpty) {
          final scheduledAt = DateTime.tryParse(at.trim());
          if (scheduledAt == null) {
            throw const CtlException(
              CtlErrorCodes.invalidArgs,
              'at 必须是 ISO8601 时间（或改用 in）',
            );
          }
          created = await service.addReminder(
            scheduledAt: scheduledAt,
            message: message,
            remindDaily: remindDaily,
          );
        } else {
          throw const CtlException(CtlErrorCodes.invalidArgs, '需要提供 at 或 in');
        }
        return _reminderJson(created);
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'reminders.cancel',
        domain: 'reminders',
        action: 'cancel',
        summary: '删除一条提醒（reminders.cancel <id>）',
        params: _schema(<String, Object?>{'id': _str(), 'positional': _pos()}),
        risk: CtlRisk.write,
      ),
      handler: (context) async {
        final service = _require(provider(), '提醒服务');
        final id = _requiredId(context);
        await service.removeReminder(id);
        return <String, Object?>{'id': id, 'cancelled': true};
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'reminders.ack',
        domain: 'reminders',
        action: 'ack',
        summary: '确认完成一条提醒（reminders.ack <id>）',
        params: _schema(<String, Object?>{'id': _str(), 'positional': _pos()}),
        risk: CtlRisk.write,
      ),
      handler: (context) async {
        final service = _require(provider(), '提醒服务');
        final id = _requiredId(context);
        final updated = await service.markDone(id);
        if (updated == null) {
          throw CtlException(CtlErrorCodes.notFound, '提醒不存在：$id');
        }
        return _reminderJson(updated);
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'reminders.snooze',
        domain: 'reminders',
        action: 'snooze',
        summary: '稍后提醒（默认 10 分钟后）',
        params: _schema(<String, Object?>{
          'id': _str(),
          'minutes': _int(),
          'positional': _pos(),
        }),
        risk: CtlRisk.write,
      ),
      handler: (context) async {
        final service = _require(provider(), '提醒服务');
        final id = _requiredId(context);
        final minutes = context.intArg('minutes') ?? 10;
        final updated = await service.snooze(
          id,
          delay: Duration(minutes: minutes),
        );
        if (updated == null) {
          throw CtlException(CtlErrorCodes.notFound, '提醒不存在：$id');
        }
        return _reminderJson(updated);
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'reminders.postpone',
        domain: 'reminders',
        action: 'postpone',
        summary: '顺延提醒（默认 1 天，基于原计划时间）',
        params: _schema(<String, Object?>{
          'id': _str(),
          'days': _int(),
          'positional': _pos(),
        }),
        risk: CtlRisk.write,
      ),
      handler: (context) async {
        final service = _require(provider(), '提醒服务');
        final id = _requiredId(context);
        final days = context.intArg('days') ?? 1;
        final updated = await service.postpone(id, days: days);
        if (updated == null) {
          throw CtlException(CtlErrorCodes.notFound, '提醒不存在：$id');
        }
        return _reminderJson(updated);
      },
    ),
  ];
}

List<CtlCommand> buildDiaryCtlCommands(
  DiaryRepository? Function() diaryProvider,
  DiaryMetaDatabase? Function() metaProvider,
) {
  return <CtlCommand>[
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'diary.list',
        domain: 'diary',
        action: 'list',
        summary: '列出日记日期（可按 from/to 过滤）',
        params: _schema(<String, Object?>{
          'from': _str(),
          'to': _str(),
          'limit': _int(),
        }),
        risk: CtlRisk.read,
        requiresUnlock: true,
      ),
      handler: (context) async {
        final repository = _require(diaryProvider(), '日记服务');
        final from = context.stringArg('from');
        final to = context.stringArg('to');
        final limit = context.intArg('limit') ?? 200;
        final dates = (await repository.entryDates()).toList()..sort();
        final filtered = dates
            .where((date) => (from == null || date.compareTo(from) >= 0))
            .where((date) => (to == null || date.compareTo(to) <= 0))
            .toList();
        final limited = filtered.length > limit
            ? filtered.sublist(filtered.length - limit)
            : filtered;
        return <String, Object?>{
          'dates': limited,
          'total': filtered.length,
          'truncated': filtered.length > limited.length,
        };
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'diary.get',
        domain: 'diary',
        action: 'get',
        summary: '读取某天日记正文（YYYY-MM-DD）',
        params: _schema(<String, Object?>{
          'date': _str(),
          'positional': _pos(),
        }),
        risk: CtlRisk.read,
        requiresUnlock: true,
      ),
      handler: (context) async {
        final repository = _require(diaryProvider(), '日记服务');
        final date = _requiredId(context, key: 'date');
        final content = await repository.contentFor(date);
        return <String, Object?>{'date': date, 'content': content};
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'diary.save',
        domain: 'diary',
        action: 'save',
        summary: '保存某天日记正文（替换当天主文件内容）',
        params: _schema(
          <String, Object?>{'date': _str(), 'text': _str()},
          required: <String>['date', 'text'],
        ),
        risk: CtlRisk.write,
        requiresUnlock: true,
      ),
      handler: (context) async {
        final repository = _require(diaryProvider(), '日记服务');
        final date = context.stringArg('date') ?? '';
        final text = context.stringArg('text') ?? '';
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'date': date,
            'length': text.length,
          };
        }
        await repository.save(date, text);
        return <String, Object?>{'date': date, 'saved': true};
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'diary.search',
        domain: 'diary',
        action: 'search',
        summary: '跨天搜索日记正文与资料文档',
        params: _schema(<String, Object?>{
          'keyword': _str(),
          'positional': _pos(),
        }),
        risk: CtlRisk.read,
        requiresUnlock: true,
      ),
      handler: (context) async {
        final repository = _require(diaryProvider(), '日记服务');
        final keyword = _requiredId(context, key: 'keyword');
        final hits = await DiarySearchService(repository: repository)
            .search(keyword);
        return <String, Object?>{
          'keyword': keyword,
          'hits': <Object?>[for (final hit in hits) hit.toJson()],
        };
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'diary.variables.list',
        domain: 'diary',
        action: 'variables.list',
        summary: '列出日记变量及当前累计值',
        params: _schema(const <String, Object?>{}),
        risk: CtlRisk.read,
        requiresUnlock: true,
      ),
      handler: (context) async {
        final meta = _require(metaProvider(), '日记元数据');
        final variables = await DiaryVariableRepository(meta).list();
        final totals = await DiaryVariableRecordRepository(meta)
            .totalsByVariable();
        return <String, Object?>{
          'variables': <Object?>[
            for (final variable in variables)
              <String, Object?>{
                ..._variableJson(variable),
                'totalMicros': totals[variable.id] ?? 0,
                'totalText': DiaryVariables.formatMicros(
                  totals[variable.id] ?? 0,
                  variable.scale,
                  unit: variable.unit,
                ),
              },
          ],
        };
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'diary.variables.create',
        domain: 'diary',
        action: 'variables.create',
        summary: '声明一个日记变量',
        params: _schema(
          <String, Object?>{'name': _str(), 'unit': _str(), 'scale': _int()},
          required: <String>['name'],
        ),
        risk: CtlRisk.write,
        requiresUnlock: true,
      ),
      handler: (context) async {
        final meta = _require(metaProvider(), '日记元数据');
        final name = context.stringArg('name') ?? '';
        final unit = context.stringArg('unit') ?? '';
        final scale = context.intArg('scale') ?? 0;
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'name': name,
            'unit': unit,
            'scale': scale,
          };
        }
        try {
          final variable = await DiaryVariableRepository(meta)
              .create(name: name, unit: unit, scale: scale);
          return _variableJson(variable);
        } on ArgumentError catch (error) {
          throw CtlException(CtlErrorCodes.invalidArgs, '${error.message}');
        }
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'diary.tags.list',
        domain: 'diary',
        action: 'tags.list',
        summary: '列出标签目录',
        params: _schema(const <String, Object?>{}),
        risk: CtlRisk.read,
        requiresUnlock: true,
      ),
      handler: (context) async {
        final meta = _require(metaProvider(), '日记元数据');
        final tags = await DiaryTagRepository(meta).listTags();
        return <String, Object?>{
          'tags': <Object?>[
            for (final tag in tags)
              <String, Object?>{
                'id': tag.id,
                'name': tag.name,
                'createdAt': tag.createdAt.toIso8601String(),
              },
          ],
        };
      },
    ),
  ];
}

List<CtlCommand> buildTaskCtlCommands(TaskCenterService? Function() provider) {
  Map<String, Object?> json(TaskRecord record) {
    return <String, Object?>{
      'id': record.id,
      'label': record.label,
      'source': record.source.id,
      'status': record.status.name,
      'finished': record.status.isFinished,
      'detail': record.detail,
      'startedAt': record.startedAt.toIso8601String(),
      if (record.finishedAt != null)
        'finishedAt': record.finishedAt!.toIso8601String(),
      if (record.runId != null) 'runId': record.runId,
      if (record.progressCompleted != null)
        'progressCompleted': record.progressCompleted,
      if (record.progressTotal != null) 'progressTotal': record.progressTotal,
      if (record.appId != null) 'appId': record.appId,
      if (record.targetName != null) 'targetName': record.targetName,
      if (record.resultPreview != null) 'resultPreview': record.resultPreview,
    };
  }

  return <CtlCommand>[
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'tasks.list',
        domain: 'tasks',
        action: 'list',
        summary: '列出任务记录（可按 bucket=active|finished 过滤）',
        params: _schema(<String, Object?>{
          'bucket': <String, Object?>{
            'type': 'string',
            'enum': <String>['active', 'finished'],
          },
          'limit': _int(),
        }),
        risk: CtlRisk.read,
      ),
      handler: (context) async {
        final service = _require(provider(), '任务中心');
        if (!service.loaded) {
          await service.load();
        }
        final bucket = context.stringArg('bucket');
        final limit = context.intArg('limit') ?? 50;
        Iterable<TaskRecord> records = service.records;
        if (bucket == 'active') {
          records = records.where((record) => !record.status.isFinished);
        } else if (bucket == 'finished') {
          records = records.where((record) => record.status.isFinished);
        }
        final list = records.take(limit).toList();
        return <String, Object?>{
          'runningCount': service.runningCount,
          'records': <Object?>[for (final record in list) json(record)],
        };
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'tasks.show',
        domain: 'tasks',
        action: 'show',
        summary: '查看单条任务记录（tasks.show <id>）',
        params: _schema(<String, Object?>{'id': _str(), 'positional': _pos()}),
        risk: CtlRisk.read,
      ),
      handler: (context) async {
        final service = _require(provider(), '任务中心');
        if (!service.loaded) {
          await service.load();
        }
        final id = _requiredId(context);
        for (final record in service.records) {
          if (record.id == id) {
            return json(record);
          }
        }
        throw CtlException(CtlErrorCodes.notFound, '任务不存在：$id');
      },
    ),
  ];
}

List<CtlCommand> buildBackupCtlCommands(BackupService? Function() provider) {
  return <CtlCommand>[
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'backup.status',
        domain: 'backup',
        action: 'status',
        summary: '备份状态：连接、目的地、最近同步与待备份数量',
        params: _schema(const <String, Object?>{}),
        risk: CtlRisk.read,
        requiresUnlock: true,
      ),
      handler: (context) async {
        final service = _require(provider(), '备份服务');
        final config = service.config;
        return <String, Object?>{
          'connected': service.isConnected,
          'busy': service.isBusy,
          'hasEnabledDestination': service.hasEnabledDestination,
          'destinations': service.destinations.length,
          'items': service.items.length,
          'trashEntries': service.trashEntries.length,
          'lastSyncAt': config.lastSyncAt?.toIso8601String(),
          'lastError': config.lastError,
          'localTargets': <Object?>[
            for (final LocalBackupTarget target in config.localTargets)
              <String, Object?>{
                'id': target.id,
                'path': target.path,
                'enabled': target.enabled,
              },
          ],
        };
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'backup.list',
        domain: 'backup',
        action: 'list',
        summary: '列出待备份/已变更文件条目',
        params: _schema(<String, Object?>{'limit': _int()}),
        risk: CtlRisk.read,
        requiresUnlock: true,
      ),
      handler: (context) async {
        final service = _require(provider(), '备份服务');
        final limit = context.intArg('limit') ?? 50;
        final items = service.items.take(limit).toList();
        return <String, Object?>{
          'total': service.items.length,
          'items': <Object?>[
            for (final BackupItem item in items)
              <String, Object?>{
                'key': item.key,
                'kind': item.kind.name,
                'size': item.size,
                'modifiedAt': item.modifiedAt.toIso8601String(),
                if (item.dateKey != null) 'date': item.dateKey,
              },
          ],
        };
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'backup.run',
        domain: 'backup',
        action: 'run',
        summary: '立即同步备份到已启用的目的地',
        params: _schema(const <String, Object?>{}),
        risk: CtlRisk.write,
        requiresUnlock: true,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final service = _require(provider(), '备份服务');
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'connected': service.isConnected,
            'hasEnabledDestination': service.hasEnabledDestination,
            'items': service.items.length,
          };
        }
        if (!service.hasEnabledDestination) {
          throw const CtlException(CtlErrorCodes.notReady, '没有启用的备份目的地');
        }
        final synced = await service.syncNow();
        return <String, Object?>{'synced': synced};
      },
    ),
  ];
}

List<CtlCommand> buildSettingsCtlCommands({AppConfig? config}) {
  AppConfig cfg() => config ?? AppConfig.instance;
  const keys = <String>[
    'themeMode',
    'dataDirectory',
    'workspaceDirectory',
    'filesDirectory',
    'editorFontSize',
    'showLineNumbers',
    'fileAssociationEnabled',
    'textFileExtensions',
  ];

  Future<Object?> readKey(String key) async {
    final app = cfg();
    return switch (key) {
      'themeMode' => await app.readThemeMode(),
      'dataDirectory' => await app.readDataDirectory(),
      'workspaceDirectory' => await app.readWorkspaceDirectory(),
      'filesDirectory' => await app.readFilesPageDirectory(),
      'editorFontSize' => await app.readEditorFontSize(),
      'showLineNumbers' => await app.readShowLineNumbers(),
      'fileAssociationEnabled' => await app.readFileAssociationEnabled(),
      'textFileExtensions' => await app.readTextFileExtensions(),
      _ => throw CtlException(CtlErrorCodes.invalidArgs, '不支持的设置项：$key'),
    };
  }

  return <CtlCommand>[
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'settings.get',
        domain: 'settings',
        action: 'get',
        summary: '读取设置值（不传 key 返回全部安全项）',
        params: _schema(<String, Object?>{
          'key': <String, Object?>{'type': 'string', 'enum': keys},
        }),
        risk: CtlRisk.read,
      ),
      handler: (context) async {
        final key = context.stringArg('key');
        if (key != null && key.trim().isNotEmpty) {
          return <String, Object?>{key: await readKey(key.trim())};
        }
        final values = <String, Object?>{};
        for (final item in keys) {
          values[item] = await readKey(item);
        }
        return values;
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'settings.set',
        domain: 'settings',
        action: 'set',
        summary: '修改安全设置项（value 为字符串；布尔用 true/false；列表用逗号分隔）',
        params: _schema(
          <String, Object?>{
            'key': <String, Object?>{
              'type': 'string',
              'enum': <String>[
                'themeMode',
                'workspaceDirectory',
                'filesDirectory',
                'editorFontSize',
                'showLineNumbers',
                'fileAssociationEnabled',
                'textFileExtensions',
              ],
            },
            'value': _str(),
          },
          required: <String>['key', 'value'],
        ),
        risk: CtlRisk.write,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final app = cfg();
        final key = context.stringArg('key') ?? '';
        final value = context.stringArg('value') ?? '';
        if (context.dryRun) {
          return <String, Object?>{'dryRun': true, 'key': key, 'value': value};
        }
        switch (key) {
          case 'themeMode':
            if (!const <String>['light', 'dark', 'system'].contains(value)) {
              throw const CtlException(
                CtlErrorCodes.invalidArgs,
                'themeMode 只支持 light/dark/system',
              );
            }
            await app.writeThemeMode(value);
          case 'workspaceDirectory':
            await app.writeWorkspaceDirectory(value);
          case 'filesDirectory':
            await app.writeFilesPageDirectory(value);
          case 'editorFontSize':
            final size = double.tryParse(value);
            if (size == null || size < 8 || size > 48) {
              throw const CtlException(
                CtlErrorCodes.invalidArgs,
                'editorFontSize 需要 8–48 的数字',
              );
            }
            await app.writeEditorFontSize(size);
          case 'showLineNumbers':
            await app.writeShowLineNumbers(_parseBool(value, key));
          case 'fileAssociationEnabled':
            await app.writeFileAssociationEnabled(_parseBool(value, key));
          case 'textFileExtensions':
            await app.writeTextFileExtensions(
              value
                  .split(',')
                  .map((item) => item.trim())
                  .where((item) => item.isNotEmpty)
                  .toList(),
            );
          default:
            throw CtlException(CtlErrorCodes.invalidArgs, '不支持的设置项：$key');
        }
        return <String, Object?>{'key': key, 'saved': true};
      },
    ),
  ];
}

bool _parseBool(String raw, String key) {
  final normalized = raw.trim().toLowerCase();
  if (normalized == 'true' || normalized == '1') {
    return true;
  }
  if (normalized == 'false' || normalized == '0') {
    return false;
  }
  throw CtlException(CtlErrorCodes.invalidArgs, '$key 需要 true 或 false');
}
