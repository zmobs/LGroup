import 'capability_spec.dart';
import 'capability_types.dart';

/// 随程序内置的三个横切模块（提醒中心 / 任务中心 / 数据大盘）的 canonical 能力。
///
/// 这些能力不进 `shared_capability_specs.dart`：那里只放「聊天 / 远端派发」口径的
/// 轻量 spec，而模块能力需要完整的标题、示例、暴露面与审批策略。执行器仍由宿主
/// （agent / Flutter）注入，`module_core` 负责把这里的 spec 组装成描述符。
///
/// 命名规则：canonical id 必须用 `builtin.*` 前缀，因为
/// `CapabilitySpec.validate()` 会校验 id 前缀与命名空间一致；旧聊天 id
/// （`reminder.create`）通过 `aliases` 保留兼容。
final List<CapabilitySpec> kModuleCapabilitySpecs = <CapabilitySpec>[
  CapabilitySpec(
    id: 'builtin.tasks.records',
    namespace: CapabilityNamespace.builtin,
    trust: CapabilityTrust.firstParty,
    title: '任务中心记录',
    summary: '读取任务中心的执行记录与计划定义，按范围裁剪；返回任务契约 JSON。只读。',
    description:
        '读取本机任务中心（tasks.db）最近一次导出的任务快照。'
        'scope 可选 all / running / planned / finished，默认 all；limit 1~200，默认 50。'
        '返回结构与 tasks.list 一致（generatedAt / counts / tasks），'
        'state 是稳定 id，中文文案在 stateLabel。只读，不执行、不取消任务。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'scope': <String, dynamic>{
          'type': 'string',
          'enum': <String>['all', 'running', 'planned', 'finished'],
          'description': '查询范围：全部 / 进行中 / 计划中 / 已完成',
        },
        'limit': <String, dynamic>{
          'type': 'integer',
          'description': '返回条数，1~200，默认 50',
        },
      },
    },
    examples: const <CapabilityExample>[
      CapabilityExample(
        title: '读取最近 20 条任务记录',
        args: <String, dynamic>{'limit': 20},
        cli:
            'dobuilder-agent cap invoke builtin.tasks.records '
            '--args \'{"limit":20}\'',
        script: 'const tasks = await app.tasks.records({"limit":20});',
      ),
    ],
    errors: const <String>[
      CapabilityErrorCodes.invalidArguments,
      CapabilityErrorCodes.notInstalled,
      CapabilityErrorCodes.failed,
    ],
    platforms: const <String>{'windows', 'macos', 'linux'},
    exposures: const <CapabilityExposure>{
      CapabilityExposure.cli,
      CapabilityExposure.script,
      CapabilityExposure.ui,
    },
    scriptPath: const <String>['tasks', 'records'],
  ),
  CapabilitySpec(
    id: 'builtin.tasks.disable',
    namespace: CapabilityNamespace.builtin,
    trust: CapabilityTrust.firstParty,
    title: '停用计划任务',
    summary: '停用本机的一条计划任务，保留定义与执行历史；只影响本机，写操作需要确认。',
    description:
        '把本机 automation_tasks.json 里指定 id 的计划任务置为停用（enabled=false），'
        '清空下次触发时间，调度器不再触发；任务定义与历史记录保留，可用 '
        'builtin.tasks.enable 恢复。计划任务定义只属于本机，不影响其他设备。'
        '写操作，需要本机确认或服务端审批；返回 scope=device 表示只作用本机。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'id': <String, dynamic>{'type': 'string', 'description': '计划任务定义 id'},
      },
      'required': <String>['id'],
    },
    examples: const <CapabilityExample>[
      CapabilityExample(
        title: '停用一条计划任务',
        args: <String, dynamic>{'id': 'check_stock'},
        cli:
            'dobuilder-agent cap invoke builtin.tasks.disable '
            '--args \'{"id":"check_stock"}\' --confirmed',
      ),
    ],
    errors: const <String>[
      CapabilityErrorCodes.invalidArguments,
      CapabilityErrorCodes.notInstalled,
      CapabilityErrorCodes.confirmationRequired,
      CapabilityErrorCodes.denied,
      CapabilityErrorCodes.failed,
    ],
    platforms: const <String>{'windows', 'macos', 'linux'},
    write: true,
    exposures: const <CapabilityExposure>{
      CapabilityExposure.cli,
      CapabilityExposure.remote,
      CapabilityExposure.ui,
    },
    approval: ApprovalPolicy.localOrServer,
  ),
  CapabilitySpec(
    id: 'builtin.tasks.enable',
    namespace: CapabilityNamespace.builtin,
    trust: CapabilityTrust.firstParty,
    title: '启用计划任务',
    summary: '重新启用本机的一条计划任务，按当前时间重算下次触发；只影响本机，写操作需要确认。',
    description:
        '把本机 automation_tasks.json 里指定 id 的计划任务置为启用（enabled=true），'
        '并按当前时间重算 nextRunAt；离线期间错过的时点不补跑。'
        '找不到对应定义（或已删除）时明确失败，不新建任务。'
        '写操作，需要本机确认或服务端审批；返回 scope=device 表示只作用本机。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'id': <String, dynamic>{'type': 'string', 'description': '计划任务定义 id'},
      },
      'required': <String>['id'],
    },
    examples: const <CapabilityExample>[
      CapabilityExample(
        title: '启用一条计划任务',
        args: <String, dynamic>{'id': 'check_stock'},
        cli:
            'dobuilder-agent cap invoke builtin.tasks.enable '
            '--args \'{"id":"check_stock"}\' --confirmed',
      ),
    ],
    errors: const <String>[
      CapabilityErrorCodes.invalidArguments,
      CapabilityErrorCodes.notInstalled,
      CapabilityErrorCodes.confirmationRequired,
      CapabilityErrorCodes.denied,
      CapabilityErrorCodes.failed,
    ],
    platforms: const <String>{'windows', 'macos', 'linux'},
    write: true,
    exposures: const <CapabilityExposure>{
      CapabilityExposure.cli,
      CapabilityExposure.remote,
      CapabilityExposure.ui,
    },
    approval: ApprovalPolicy.localOrServer,
  ),
  CapabilitySpec(
    id: 'builtin.tasks.cancel',
    namespace: CapabilityNamespace.builtin,
    trust: CapabilityTrust.firstParty,
    title: '取消运行中的任务',
    summary: '取消本机正在执行的一次任务运行，记录进入 stopping 后改为 cancelled；只影响本机。',
    description:
        '按 runId 或 taskId（二选一）中断本机登记表里正在运行的一次任务：'
        'runId 精确指定某次运行；taskId 取该任务定义当前唯一的运行，0 个或 '
        '多个都会明确失败。只查当前宿主进程的登记表：别的设备、别的宿主进程里的'
        '运行、或不支持中断的运行（如 QuickJS 脚本）会返回 failed 并说明原因。'
        '历史记录保留，不删除任务定义或其他记录。写操作，需要本机确认或服务端审批。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'runId': <String, dynamic>{
          'type': 'string',
          'description': '运行实例 id（与 taskId 二选一）',
        },
        'taskId': <String, dynamic>{
          'type': 'string',
          'description': '任务定义 id（计划任务 / 快捷入口；与 runId 二选一）',
        },
      },
    },
    examples: const <CapabilityExample>[
      CapabilityExample(
        title: '取消一次运行',
        args: <String, dynamic>{'runId': '1766000000000'},
        cli:
            'dobuilder-agent cap invoke builtin.tasks.cancel '
            '--args \'{"runId":"1766000000000"}\' --confirmed',
      ),
      CapabilityExample(
        title: '按任务定义取消当前唯一运行',
        args: <String, dynamic>{'taskId': 'tool_1766000000000'},
        cli:
            'dobuilder-agent cap invoke builtin.tasks.cancel '
            '--args \'{"taskId":"tool_1766000000000"}\' --confirmed',
      ),
    ],
    errors: const <String>[
      CapabilityErrorCodes.invalidArguments,
      CapabilityErrorCodes.notInstalled,
      CapabilityErrorCodes.confirmationRequired,
      CapabilityErrorCodes.denied,
      CapabilityErrorCodes.failed,
    ],
    platforms: const <String>{'windows', 'macos', 'linux'},
    write: true,
    exposures: const <CapabilityExposure>{
      CapabilityExposure.cli,
      CapabilityExposure.remote,
      CapabilityExposure.ui,
    },
    approval: ApprovalPolicy.localOrServer,
  ),
  CapabilitySpec(
    id: 'builtin.reminder.list',
    namespace: CapabilityNamespace.builtin,
    trust: CapabilityTrust.firstParty,
    title: '列出提醒',
    summary: '列出提醒中心里的到点提醒与事件通知，支持按状态、类型和条数过滤。只读。',
    description:
        '读取与 `remind` CLI 共用同一份 reminders.json 的提醒列表。'
        'status 可选 pending / done / all，默认 pending；kind 可选 timer / notice / condition / all，'
        '默认 all；limit 1~200，默认 50。返回 {generatedAt,count,reminders}，'
        'reminders 的字段与 remind CLI 的 --json 输出一致。只读。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'status': <String, dynamic>{
          'type': 'string',
          'enum': <String>['pending', 'done', 'all'],
          'description': '提醒状态，默认 pending',
        },
        'kind': <String, dynamic>{
          'type': 'string',
          'enum': <String>['timer', 'notice', 'condition', 'all'],
          'description': '提醒类型，默认 all；condition 为条件提醒定义',
        },
        'limit': <String, dynamic>{
          'type': 'integer',
          'description': '返回条数，1~200，默认 50',
        },
      },
    },
    examples: const <CapabilityExample>[
      CapabilityExample(
        title: '读取待处理提醒',
        args: <String, dynamic>{'status': 'pending'},
        cli:
            'dobuilder-agent cap invoke builtin.reminder.list '
            '--args \'{"status":"pending"}\'',
        script: 'const list = await app.reminder.list({"status":"pending"});',
      ),
    ],
    errors: const <String>[
      CapabilityErrorCodes.invalidArguments,
      CapabilityErrorCodes.notInstalled,
      CapabilityErrorCodes.failed,
    ],
    platforms: const <String>{'windows', 'macos', 'linux'},
    exposures: const <CapabilityExposure>{
      CapabilityExposure.cli,
      CapabilityExposure.script,
      CapabilityExposure.ui,
    },
    scriptPath: const <String>['reminder', 'list'],
  ),
  CapabilitySpec(
    id: 'builtin.reminder.create',
    namespace: CapabilityNamespace.builtin,
    trust: CapabilityTrust.firstParty,
    title: '创建提醒',
    summary: '在本机创建一条定时提醒；支持相对时间或 ISO 时间，写操作需要确认。',
    description:
        'message 必填且不超过 64 字；in（相对时间，例如「5 分钟后」）与 scheduledAt'
        '（ISO 8601）二选一。remindDaily 表示是否每天提前提醒；delivery 指定单条'
        '投递方式（缺省跟随全局）；runOn 指定触发范围（缺省绑定创建它的设备）；'
        '提醒不支持标签。写入与 `remind` CLI 共用的 reminders.json。'
        '写操作，需要本机确认或服务端审批；旧 id `reminder.create` 仍可用。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'message': <String, dynamic>{
          'type': 'string',
          'description': '提醒内容，最多 64 字',
        },
        'in': <String, dynamic>{
          'type': 'string',
          'description': '相对时间，例如「5 分钟后」「十分钟后」「2 天后」',
        },
        'scheduledAt': <String, dynamic>{
          'type': 'string',
          'description': 'ISO 8601 绝对时间，例如 2026-12-08T09:30:00',
        },
        'tags': <String, dynamic>{
          'type': 'array',
          'description': '已下线；传入会被拒绝',
          'items': <String, dynamic>{'type': 'string'},
        },
        'remindDaily': <String, dynamic>{
          'type': 'boolean',
          'description': '是否在提醒日期之前每天提前提醒，默认 false',
        },
        'delivery': <String, dynamic>{
          'type': 'string',
          'enum': <String>['toast', 'confirm', 'tray', 'sound', 'silent'],
          'description': '单条投递方式；缺省跟随全局默认',
        },
        'runOn': <String, dynamic>{
          'type': 'object',
          'description':
              '触发范围：{"scope":"all"} 或 '
              '{"scope":"one","deviceId":"dev_..."}；缺省绑定创建它的设备',
          'properties': <String, dynamic>{
            'scope': <String, dynamic>{
              'type': 'string',
              'enum': <String>['all', 'one'],
            },
            'deviceId': <String, dynamic>{'type': 'string'},
          },
          'required': <String>['scope'],
        },
      },
      'required': <String>['message'],
    },
    examples: const <CapabilityExample>[
      CapabilityExample(
        title: '5 分钟后提醒',
        args: <String, dynamic>{'message': '喝水', 'in': '5 分钟后'},
        cli:
            'dobuilder-agent cap invoke builtin.reminder.create '
            '--args \'{"message":"喝水","in":"5 分钟后"}\' --confirmed',
      ),
    ],
    errors: const <String>[
      CapabilityErrorCodes.invalidArguments,
      CapabilityErrorCodes.confirmationRequired,
      CapabilityErrorCodes.denied,
      CapabilityErrorCodes.failed,
    ],
    platforms: const <String>{'windows', 'macos', 'linux'},
    write: true,
    exposures: const <CapabilityExposure>{
      CapabilityExposure.cli,
      CapabilityExposure.remote,
      CapabilityExposure.ui,
    },
    approval: ApprovalPolicy.localOrServer,
    aliases: const <String>['reminder.create'],
  ),
  CapabilitySpec(
    id: 'builtin.reminder.ack',
    namespace: CapabilityNamespace.builtin,
    trust: CapabilityTrust.firstParty,
    title: '确认提醒',
    summary: '确认一条到点提醒或事件通知，标记为已完成；写操作需要确认。',
    description:
        '把指定 id 的提醒标记为完成（status=done）。到点后只是「待确认」，'
        '调用本能力后才算完成；与提醒中心页面的「完成」按钮一致。'
        '写操作，需要本机确认或服务端审批。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'id': <String, dynamic>{'type': 'string', 'description': '提醒 id'},
      },
      'required': <String>['id'],
    },
    examples: const <CapabilityExample>[
      CapabilityExample(
        title: '确认一条提醒',
        args: <String, dynamic>{'id': 'task:demo'},
        cli:
            'dobuilder-agent cap invoke builtin.reminder.ack '
            '--args \'{"id":"task:demo"}\' --confirmed',
      ),
    ],
    errors: const <String>[
      CapabilityErrorCodes.invalidArguments,
      CapabilityErrorCodes.notInstalled,
      CapabilityErrorCodes.confirmationRequired,
      CapabilityErrorCodes.denied,
      CapabilityErrorCodes.failed,
    ],
    platforms: const <String>{'windows', 'macos', 'linux'},
    write: true,
    exposures: const <CapabilityExposure>{
      CapabilityExposure.cli,
      CapabilityExposure.remote,
      CapabilityExposure.ui,
    },
    approval: ApprovalPolicy.localOrServer,
  ),
  CapabilitySpec(
    id: 'builtin.reminder.cancel',
    namespace: CapabilityNamespace.builtin,
    trust: CapabilityTrust.firstParty,
    title: '取消提醒',
    summary: '取消一条尚未完成的提醒；写操作需要确认。',
    description:
        '把指定 id 的提醒取消并从待处理列表中移除；与 `remind cancel` 一致。'
        '写操作，需要本机确认或服务端审批。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'id': <String, dynamic>{'type': 'string', 'description': '提醒 id'},
      },
      'required': <String>['id'],
    },
    examples: const <CapabilityExample>[
      CapabilityExample(
        title: '取消一条提醒',
        args: <String, dynamic>{'id': 'task:demo'},
        cli:
            'dobuilder-agent cap invoke builtin.reminder.cancel '
            '--args \'{"id":"task:demo"}\' --confirmed',
      ),
    ],
    errors: const <String>[
      CapabilityErrorCodes.invalidArguments,
      CapabilityErrorCodes.notInstalled,
      CapabilityErrorCodes.confirmationRequired,
      CapabilityErrorCodes.denied,
      CapabilityErrorCodes.failed,
    ],
    platforms: const <String>{'windows', 'macos', 'linux'},
    write: true,
    exposures: const <CapabilityExposure>{
      CapabilityExposure.cli,
      CapabilityExposure.remote,
      CapabilityExposure.ui,
    },
    approval: ApprovalPolicy.localOrServer,
  ),
  CapabilitySpec(
    id: 'builtin.dashboard.snapshot',
    namespace: CapabilityNamespace.builtin,
    trust: CapabilityTrust.firstParty,
    title: '千里眼快照',
    summary: '读取千里眼最近一次刷新快照（面板、指标、刷新结果与时间戳）。只读。',
    description:
        '读取主力端千里眼最近一次刷新后导出的只读快照。包含面板元数据、'
        '指标、各数据源结果、lastRefresh 与 generatedAt，并附带 staleSeconds。'
        '实时采集仍由主力端 Flutter 插件服务执行，本能力不触发刷新、不联网。只读。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    },
    examples: const <CapabilityExample>[
      CapabilityExample(
        title: '读取最近快照',
        cli: 'dobuilder-agent cap invoke builtin.dashboard.snapshot',
        script: 'const snapshot = await app.dashboard.snapshot();',
      ),
    ],
    errors: const <String>[
      CapabilityErrorCodes.notInstalled,
      CapabilityErrorCodes.failed,
    ],
    platforms: const <String>{'windows', 'macos', 'linux'},
    exposures: const <CapabilityExposure>{
      CapabilityExposure.cli,
      CapabilityExposure.script,
      CapabilityExposure.ui,
    },
    scriptPath: const <String>['dashboard', 'snapshot'],
  ),
];

/// 按 id 查找模块能力 spec。
CapabilitySpec? moduleCapabilitySpec(String id) {
  for (final spec in kModuleCapabilitySpecs) {
    if (spec.id == id) {
      return spec;
    }
  }
  return null;
}
