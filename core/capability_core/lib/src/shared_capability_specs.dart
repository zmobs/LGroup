import 'capability_types.dart';

/// 主终端与 daemon 共用的「聊天能力」spec 定义。
///
/// 这里放的是设备能力表里直接派发的动作 id（`device.info` / `system.power` ...），
/// 不是 canonical `os.*` 目录。两端以前各写一份描述与参数，容易出现「同一 id
/// 两台设备说法不同」；现在 daemon 的 `HostApiCapability` 与 Flutter 的
/// `BotCapabilities` 都从这里取值，parity 由测试直接对比这里。
///
/// 两端的覆盖范围并不相同，改这里之前先看清谁在用：
/// - **两端都接**：`device.info` / `logs.tail` / `system.power` /
///   `system.open_url` / `system.metrics` / `device.runtime.status` /
///   `project.list` / `git.status` / `tasks.list` / `reminder.create`。
/// - **只有 daemon 接**：`system.clipboard.read` / `system.clipboard.write` /
///   `system.input`（主力端没有对应的本机执行器，别在这张表里给它们加
///   Flutter 侧实现以外的参数）；`project.clone`（账号工程克隆落在 daemon
///   自己的工程根目录与账号清单上，主力端下载仍走工程页）、`network.public_ip`。
/// - **语义分叉，故意不共用**：`notify`（daemon 是系统通知、Flutter 是应用内通知）。
class SharedCapabilitySpec {
  const SharedCapabilitySpec({
    required this.id,
    required this.description,
    required this.parameters,
    this.write = false,
    this.risk = CapabilityRisk.standard,
    this.platforms = const <String>{},
  });

  /// 设备上报的动作 id，例如 `device.info`。
  final String id;

  /// 给用户与模型看的说明；两端必须完全一致。
  final String description;

  /// JSON Schema；派发与参数校验共用。
  final Map<String, dynamic> parameters;

  final bool write;
  final CapabilityRisk risk;

  /// 空集表示全平台；否则按平台过滤上报。
  final Set<String> platforms;

  /// 函数调用名，由 id 推导（`device.info` → `device_info`）。
  String get toolName => id.replaceAll('.', '_');

  bool get sensitive => risk == CapabilityRisk.sensitive;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'description': description,
    'write': write,
    'risk': risk == CapabilityRisk.sensitive ? 'sensitive' : 'standard',
    'parameters': parameters,
    'platforms': platforms.toList()..sort(),
  };
}

/// 宿主 API 已经实现、两端都上报的聊天能力（P5 首批收口范围）。
///
/// 只读/写标记、风险与平台必须与实现一致：daemon 用它构造 `HostApiCapability`，
/// Flutter 用它构造同名 `_BotAction`（执行器仍是各自的本地实现）。
const Map<String, SharedCapabilitySpec>
kSharedCapabilitySpecs = <String, SharedCapabilitySpec>{
  'device.info': SharedCapabilitySpec(
    id: 'device.info',
    description:
        '读取这台设备的基础信息：主机名、操作系统与版本、CPU 核心数、内存总量、'
        '根分区容量、非回环 IP；不返回绝对路径与进程信息。'
        'CPU/内存占用见 system.metrics。只读。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    },
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'logs.tail': SharedCapabilitySpec(
    id: 'logs.tail',
    description:
        '读取这台设备自己的应用运行日志尾部，用于排查执行失败的原因。'
        '只读；不读取其他终端或服务器的日志。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'lines': <String, dynamic>{
          'type': 'integer',
          'description': '返回末尾多少行，1~500，默认 80',
        },
      },
    },
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'network.public_ip': SharedCapabilitySpec(
    id: 'network.public_ip',
    description: '查询这台设备的公网出口 IP、地区与运营商；需要联网。只读。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    },
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'notify': SharedCapabilitySpec(
    id: 'notify',
    description:
        '在这台设备上弹一条系统通知（macOS 通知中心 / Linux notify-send），'
        '用来验证任务确实在本机执行。只读侧效应，不写文件、不进脚本。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'message': <String, dynamic>{
          'type': 'string',
          'description': '通知正文，最多 500 字',
        },
        'title': <String, dynamic>{
          'type': 'string',
          'description': '可选标题，最多 80 字，默认 LGroup',
        },
      },
      'required': <String>['message'],
    },
    platforms: <String>{'linux', 'macos'},
  ),
  'system.power': SharedCapabilitySpec(
    id: 'system.power',
    description:
        '让这台设备关机、重启、锁屏或注销，或撤销已排期的关机/重启。'
        '写操作：由服务端审批后执行；关机/重启默认延迟 5 秒（5~600 秒可调），'
        'Windows / Linux 可用 cancel 撤销，macOS 没有系统级撤销命令。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'action': <String, dynamic>{
          'type': 'string',
          'enum': <String>['shutdown', 'restart', 'lock', 'logout', 'cancel'],
          'description':
              'shutdown 关机、restart 重启、lock 锁屏、logout 注销、cancel 撤销已排期的关机/重启',
        },
        'delaySeconds': <String, dynamic>{
          'type': 'integer',
          'description': '延迟秒数，5~600，默认 5；lock/logout/cancel 时忽略',
        },
      },
      'required': <String>['action'],
    },
    write: true,
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'system.open_url': SharedCapabilitySpec(
    id: 'system.open_url',
    description:
        '用默认浏览器打开一个网址。只接受 http / https / mailto，'
        '不能打开本地文件或在浏览器里执行脚本；写操作，由服务端审批后执行。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'url': <String, dynamic>{
          'type': 'string',
          'description': '完整网址，例如 https://example.com 或 mailto:a@b.com',
        },
      },
      'required': <String>['url'],
    },
    write: true,
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'system.clipboard.read': SharedCapabilitySpec(
    id: 'system.clipboard.read',
    description:
        '读取本机剪贴板的文本（最多 20000 字，超长会标注截断）。'
        '属于本机隐私数据：敏感能力，默认关闭，替身持有时服务端会拒绝。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    },
    risk: CapabilityRisk.sensitive,
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'system.clipboard.write': SharedCapabilitySpec(
    id: 'system.clipboard.write',
    description:
        '把一段文本写入本机剪贴板（最多 20000 字）。写操作，由服务端审批后执行；'
        '会覆盖用户当前的剪贴板内容。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'text': <String, dynamic>{
          'type': 'string',
          'description': '要写入剪贴板的文本，最多 20000 字；传空串会清空剪贴板',
        },
      },
      'required': <String>['text'],
    },
    write: true,
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'system.input': SharedCapabilitySpec(
    id: 'system.input',
    description:
        '把文本键入这台设备当前的前台窗口，可选随后按一次回车。'
        'Windows 走 SendInput（支持中文），macOS 需要辅助功能权限，'
        'Linux 需要 xdotool；不能指定窗口，输入会落到当前焦点。'
        '写操作，由服务端审批后执行；也不进运行时脚本。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'text': <String, dynamic>{
          'type': 'string',
          'description': '要键入的文本，最多 2000 字，不能包含换行或控制字符',
        },
        'submit': <String, dynamic>{
          'type': 'boolean',
          'description': '输入完成后是否按一次回车，默认 false',
        },
      },
      'required': <String>['text'],
    },
    write: true,
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'project.list': SharedCapabilitySpec(
    id: 'project.list',
    description: '列出本机最近打开过的工程（名称、路径、分组）。只读。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    },
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'project.clone': SharedCapabilitySpec(
    id: 'project.clone',
    description:
        '把账号里的工程克隆到这台设备（默认落在 ~/DoBuilder/projects/<工程名>，'
        '可用本机策略 projectClone.root 覆盖）。传 projectId 或工程名从本机账号清单'
        '解析仓库地址，也可直接用 remoteUrl 指定 https / ssh / git@ 地址。'
        '写操作，由服务端审批后执行；已下载的同一仓库不会重复克隆，'
        '不覆盖已存在的目录，不初始化子模块。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'projectId': <String, dynamic>{
          'type': 'string',
          'description': '账号工程 id（来自账号工程清单）；与 project / remoteUrl 三选一',
        },
        'project': <String, dynamic>{
          'type': 'string',
          'description': '账号工程名称（精确匹配）；与 projectId / remoteUrl 三选一',
        },
        'remoteUrl': <String, dynamic>{
          'type': 'string',
          'description': '可选：直接指定 Git 远程地址，仅支持 https://、ssh://、git@host:path',
        },
        'alias': <String, dynamic>{
          'type': 'string',
          'description': '可选：注册到本机的显示别名；不改变目录名',
        },
        'depth': <String, dynamic>{
          'type': 'integer',
          'description': '可选：浅克隆深度（1 及以上）；默认完整克隆',
        },
      },
    },
    write: true,
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'project.group.list': SharedCapabilitySpec(
    id: 'project.group.list',
    description: '列出账号里的工程分组及成员，并标注每个工程在本机的下载状态与路径。只读。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'groupId': <String, dynamic>{
          'type': 'string',
          'description': '账号工程分组 id；省略时列出全部分组',
        },
      },
    },
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'project.group.clone': SharedCapabilitySpec(
    id: 'project.group.clone',
    description:
        '下载账号工程分组中的全部缺失工程。已存在工程幂等跳过，单个失败不阻断其他工程；'
        '写操作，由服务端审批后执行，不覆盖已有目录。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'groupId': <String, dynamic>{
          'type': 'string',
          'description': '账号工程分组 id',
        },
        'depth': <String, dynamic>{
          'type': 'integer',
          'description': '可选：浅克隆深度（1 及以上）；默认完整克隆',
        },
      },
      'required': <String>['groupId'],
    },
    write: true,
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'git.status': SharedCapabilitySpec(
    id: 'git.status',
    description: '读取本机某个工程的 Git 状态（分支、领先/落后、改动数量）。只读。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'project': <String, dynamic>{
          'type': 'string',
          'description': '工程名称、别名或绝对路径',
        },
      },
      'required': <String>['project'],
    },
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'system.metrics': SharedCapabilitySpec(
    id: 'system.metrics',
    description:
        '读取这台设备当前的 CPU 与内存占用（以及能读到的 GPU / 运行时长）；'
        '不执行命令、不读进程命令行。只读。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    },
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'device.runtime.status': SharedCapabilitySpec(
    id: 'device.runtime.status',
    description:
        '读取这台设备的运行时状态（进程生命周期、版本与各子系统是否就绪）；'
        '没有的子系统会明确标记为空，不谎报。只读。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{},
    },
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'tasks.list': SharedCapabilitySpec(
    id: 'tasks.list',
    description:
        '读取本机任务快照（任务名、状态、下次触发时间、结果摘要）。'
        'scope 可选 running/planned/finished/all，默认 all。'
        'state 是稳定 id（running / succeeded / failed 等），中文文案在 stateLabel。只读。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'limit': <String, dynamic>{
          'type': 'integer',
          'description': '返回条数，1~50，默认 20',
        },
        'scope': <String, dynamic>{
          'type': 'string',
          'enum': <String>['running', 'planned', 'finished', 'all'],
          'description': '查询范围：进行中/计划中/已完成/全部执行记录',
        },
      },
    },
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'vault.entry.create': SharedCapabilitySpec(
    id: 'vault.entry.create',
    description:
        '向这台设备的保险箱新增一条密码凭据（只新增，不修改、不删除）；'
        '写操作，需保险箱已解锁并经本机确认；不返回密码或密钥值。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'title': <String, dynamic>{'type': 'string', 'description': '凭据标题（必填）'},
        'username': <String, dynamic>{'type': 'string'},
        'password': <String, dynamic>{'type': 'string'},
        'website': <String, dynamic>{'type': 'string'},
        'notes': <String, dynamic>{'type': 'string'},
        'group': <String, dynamic>{'type': 'string'},
        'options': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'key': <String, dynamic>{'type': 'string'},
              'value': <String, dynamic>{'type': 'string'},
              'secret': <String, dynamic>{'type': 'boolean'},
            },
            'required': <String>['key', 'value'],
          },
        },
      },
      'required': <String>['title'],
    },
    write: true,
    risk: CapabilityRisk.sensitive,
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'library.import': SharedCapabilitySpec(
    id: 'library.import',
    description:
        '把文件导入这台设备的资料库（按后缀规则落桶、按内容去重）；'
        '写操作，需经本机确认；不返回本地路径。'
        '同机委托模式直接传本机路径，独立分身模式按 256 KB 分片加密上传，'
        '主终端只收到文件名与密文。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'paths': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{'type': 'string'},
          'description': '待导入的绝对路径列表',
        },
      },
      'required': <String>['paths'],
    },
    write: true,
    risk: CapabilityRisk.standard,
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
  'reminder.create': SharedCapabilitySpec(
    id: 'reminder.create',
    description:
        '在本机创建一条定时提醒。message 是提醒内容（最多 64 字）；in 传相对时间，'
        '例如「5 分钟后」「十分钟后」「2 天后」「1 小时 30 分钟后」；'
        '也可用 scheduledAt 传 ISO 8601 时间，二者只能选一个；'
        'delivery 可选单条投递方式，runOn 可选触发范围。写操作，需要审批。',
    parameters: <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'message': <String, dynamic>{
          'type': 'string',
          'description': '提醒内容，最多 64 个字',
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
    write: true,
    platforms: <String>{'windows', 'macos', 'linux'},
  ),
};

SharedCapabilitySpec? sharedCapabilitySpec(String id) =>
    kSharedCapabilitySpecs[id];
