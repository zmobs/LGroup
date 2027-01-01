import 'app_invoke_spec.dart';
import 'managed_app.dart';

/// 代码侧执行契约：受控调用动作与官方脚本安装渠道。
///
/// 应用展示、检测路径、系统包安装渠道、依赖与订阅关系都来自应用中心定义
/// [AppDefinition]；这里只保留不能交给服务端定义的安全边界：argv 模板、
/// 参数 Schema、会话/工作目录资格，以及 winget/brew/npm 之外必须由代码写死
/// 命令的官方脚本渠道。
///
/// 目录只有一份数据源（离线快照 / 服务端签名定义 / 账号清单），
/// 运行时视图 [ManagedApp] 由定义 + 本契约合成，不再手写第二份目录。
class AppRuntimeContract {
  const AppRuntimeContract({
    required this.id,
    this.invokes = const <AppInvokeSpec>[],
    this.installChannels = const <AppInstallChannel>[],
  });

  final String id;
  final List<AppInvokeSpec> invokes;
  final List<AppInstallChannel> installChannels;

  /// 按动作 id 查找该契约声明的调用规格。
  AppInvokeSpec? invokeSpec(String specId) {
    for (final spec in invokes) {
      if (spec.id == specId) {
        return spec;
      }
    }
    return null;
  }
}

const List<AppRuntimeContract> kAppRuntimeContracts = <AppRuntimeContract>[
  AppRuntimeContract(
    id: 'rustdesk',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'rustdesk.connect',
        label: '连接远程设备',
        description: '在本机启动 RustDesk 并连接到指定设备号；只负责启动，不等待退出。设备号未安装时不会自动安装。设备号可由主终端在「终端平台」页登记，或由目标设备自报。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'peerId': <String, dynamic>{
              'type': 'string',
              'description': '对端设备号，4–64 位数字、字母、下划线、点或短横线',
              'pattern': r'^[0-9A-Za-z_.-]{4,64}$',
              'maxLength': 64,
            },
          },
          'required': <String>['peerId'],
          'additionalProperties': false,
        },
        argvTemplate: <String>['--connect', '{peerId}'],
        waitForExit: false,
        captureOutput: false,
        maxArgLength: 64,
        timeout: Duration(seconds: 30),
        maxOutputBytes: 2048,
      ),
    ],
  ),
  AppRuntimeContract(
    id: 'deskflow',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'deskflow.client',
        label: '启动 Deskflow 被控',
        description:
            '以被控端（client）启动 Deskflow，让主端的键盘鼠标可以进入这台分身。'
            '由主端分身网格的「被控」复选框自动下发 remoteHost / slotId，'
            '宿主代写隔离配置后启动；enabled=false 时停止被控。'
            '未安装 Deskflow 时直接返回未安装。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'remoteHost': <String, dynamic>{
              'type': 'string',
              'description': '主控机局域网 IP 或主机名',
              'maxLength': 253,
            },
            'slotId': <String, dynamic>{
              'type': 'string',
              'description': '名额 id，用来生成稳定的屏幕名',
              'maxLength': 64,
            },
            'enabled': <String, dynamic>{
              'type': 'boolean',
              'description': 'true 启动被控，false 停止被控',
            },
          },
          'required': <String>[],
          'additionalProperties': false,
        },
        argvTemplate: <String>['client'],
        waitForExit: false,
        captureOutput: false,
        maxOutputBytes: 2048,
        timeout: Duration(seconds: 30),
      ),
    ],
  ),
  AppRuntimeContract(
    id: 'opencode',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'opencode.run',
        label: '执行 OpenCode 任务',
        description:
            '在本机调用 OpenCode 命令行执行一条受控任务，输出 JSON 事件。'
            '可作为远程应用会话：可选 model / agent / variant，目录由绑定工程提供；'
            '不能传路径或任意开关，未安装时直接返回未安装。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'instruction': <String, dynamic>{
              'type': 'string',
              'description': '要执行的任务指令',
              'minLength': 1,
              'maxLength': 4000,
            },
            'model': <String, dynamic>{
              'type': 'string',
              'title': '模型',
              'description': '模型（provider/model）；不填沿用本机默认',
              'minLength': 1,
              'maxLength': 200,
              'pattern': r'^[A-Za-z0-9._:/@+-]+$',
              'x-lgroup': <String, dynamic>{'group': '模型', 'order': 1},
            },
            'agent': <String, dynamic>{
              'type': 'string',
              'title': 'Agent',
              'description': '要使用的 agent 名称；不填沿用默认 agent',
              'minLength': 1,
              'maxLength': 80,
              'pattern': r'^[A-Za-z0-9._-]+$',
              'x-lgroup': <String, dynamic>{'group': '模型', 'order': 2},
            },
            'variant': <String, dynamic>{
              'type': 'string',
              'title': '推理强度',
              'description': '推理强度/变体（如 high、max）；不填沿用模型默认',
              'minLength': 1,
              'maxLength': 80,
              'pattern': r'^[A-Za-z0-9._-]+$',
              'x-lgroup': <String, dynamic>{'group': '模型', 'order': 3},
            },
            'title': <String, dynamic>{
              'type': 'string',
              'title': '会话标题',
              'description': '给这段会话起个标题；不填由 OpenCode 截取指令生成',
              'minLength': 1,
              'maxLength': 120,
              'x-lgroup': <String, dynamic>{
                'group': '高级',
                'advanced': true,
                'order': 1,
              },
            },
            'auto': <String, dynamic>{
              'type': 'boolean',
              'title': '自动批准权限',
              'description': '追加 --auto，自动批准未显式拒绝的权限（危险）',
              'default': false,
              'x-lgroup': <String, dynamic>{
                'group': '权限',
                'risk': 'high',
                'requiresConfirm': true,
                'order': 1,
              },
            },
          },
          'required': <String>['instruction'],
          'additionalProperties': false,
        },
        argvTemplate: <String>['run', '{instruction}', '--format', 'json'],
        optionalArgvGroups: <List<String>>[
          <String>['-m', '{model}'],
          <String>['--agent', '{agent}'],
          <String>['--variant', '{variant}'],
          <String>['--title', '{title}'],
        ],
        flagArgvGroups: <String, List<String>>{
          'auto': <String>['--auto'],
        },
        // 附件由执行端下载到工作区后经 `-f <path>` 交给 OpenCode。
        attachmentArgv: <String>['-f', '{path}'],
        supportsSessionResume: true,
        resumeFlag: '--session',
        supportsProjectDirectory: true,
        remoteSession: true,
        // OpenCode 1.19.5 实测：`--format json` 是逐行事件（step_start /
        // tool_use / step_finish / session.idle），可归一成 phase 进度。
        streaming: true,
        outputFormat: AppInvokeOutputFormat.opencodeEvents,
        timeout: Duration(seconds: 120),
        maxOutputBytes: 8192,
      ),
    ],
    installChannels: const <AppInstallChannel>[
      AppInstallChannel(
        id: 'script',
        label: '官方脚本',
        description: 'opencode.ai 的官方安装脚本，不依赖 Node.js。',
        commands: <String, List<String>>{
          AppPlatforms.win64: <String>[
            'powershell',
            '-NoProfile',
            '-ExecutionPolicy',
            'Bypass',
            '-Command',
            'irm https://opencode.ai/install | iex',
          ],
          AppPlatforms.mac64: <String>[
            'bash',
            '-c',
            'curl -fsSL https://opencode.ai/install | bash',
          ],
        },
      ),
    ],
  ),
  AppRuntimeContract(
    id: 'workbuddy',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'workbuddy.run',
        label: '执行 WorkBuddy 任务',
        description: '在本机调用 WorkBuddy 命令行入口执行一条受控任务，输出 JSON 结果。只能使用只读工具集，不能传路径或任意开关；未安装时直接返回未安装。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'instruction': <String, dynamic>{
              'type': 'string',
              'description': '要执行的任务指令',
              'minLength': 1,
              'maxLength': 4000,
            },
            'allowedTools': <String, dynamic>{
              'type': 'array',
              'title': '允许的工具',
              'description': '允许使用的只读工具集，默认 Read、Grep、WebSearch',
              'default': <String>['Read', 'Grep', 'WebSearch'],
              'items': <String, dynamic>{
                'type': 'string',
                'enum': <String>['Read', 'Grep', 'Glob', 'WebSearch'],
              },
              'maxItems': 4,
              'x-lgroup': <String, dynamic>{
                'group': '工具',
                'widget': 'multiSelect',
                'order': 1,
              },
            },
            'skipPermissions': <String, dynamic>{
              'type': 'boolean',
              'title': '跳过权限确认',
              'description': '追加 -y，自动批准所有工具调用（高风险）',
              'default': false,
              'x-lgroup': <String, dynamic>{
                'group': '权限',
                'risk': 'high',
                'requiresConfirm': true,
                'order': 1,
              },
            },
          },
          'required': <String>['instruction'],
          'additionalProperties': false,
        },
        argvTemplate: <String>[
          '-p',
          '{instruction}',
          '--output-format',
          'stream-json',
          '--allowedTools',
          '{allowedTools}',
          '--permission-mode',
          'acceptEdits',
        ],
        flagArgvGroups: <String, List<String>>{
          'skipPermissions': <String>['-y'],
        },
        // 内置 CLI 是无扩展名的 Node 脚本：用 node 启动，并强制命中 WorkBuddy
        // 自带的 lite-wb 产物；登录态由 CLI 自己持久化，不复用桌面端登录文件
        //（置空 CODEBUDDY_AUTH_FILE_PATH，避免宿主机继承桌面端注入的覆盖路径）。
        interpreter: 'node',
        environment: <String, String>{
          'CODEBUDDY_FORCE_LITE_WB_BUNDLE': '1',
          'CODEBUDDY_SKIP_GIT_BASH_CHECK': '1',
          // 独立 CLI 不复用桌面端加密登录态；由分身任务授权流程把官方登录
          // 结果写入 LGroup 自己的 CLI 认证文件，`{home}` 启动前展开。
          'CODEBUDDY_CONFIG_DIR': '{home}/.lgroup/workbuddy-cli',
          'CODEBUDDY_AUTH_FILE_PATH':
              '{home}/.lgroup/workbuddy-cli/auth/workbuddy-desktop.info',
        },
        // owner 级 -y 默认值仍由「应用」页的运行选项提供；任务级开关走上面的
        // 结构化参数 skipPermissions，两者都只会追加同一个字面量 -y。
        supportsOwnerSkipPermissions: true,
        supportsSessionResume: true,
        supportsProjectDirectory: true,
        remoteSession: true,
        streaming: true,
        outputFormat: AppInvokeOutputFormat.jsonEvents,
        timeout: Duration(seconds: 120),
        maxOutputBytes: 8192,
      ),
    ],
  ),
  AppRuntimeContract(
    id: 'qodercn',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'qodercn.run',
        label: '执行 Qoder CN 任务',
        description:
            '在本机调用 Qoder CN 命令行以非交互模式执行一条受控任务，输出 JSON 结果。'
            '默认只允许只读工具集，可选模型；可作为远程应用会话，目录由绑定工程提供；'
            '不能传路径或任意开关，未安装时直接返回未安装。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'instruction': <String, dynamic>{
              'type': 'string',
              'description': '要执行的任务指令',
              'minLength': 1,
              'maxLength': 4000,
            },
            'allowedTools': <String, dynamic>{
              'type': 'array',
              'title': '允许的工具',
              'description': '允许使用的只读工具集，默认 Read、Grep、WebSearch',
              'default': <String>['Read', 'Grep', 'WebSearch'],
              'items': <String, dynamic>{
                'type': 'string',
                'enum': <String>['Read', 'Grep', 'Glob', 'WebSearch'],
              },
              'maxItems': 4,
              'x-lgroup': <String, dynamic>{
                'group': '工具',
                'widget': 'multiSelect',
                'order': 1,
              },
            },
            'model': <String, dynamic>{
              'type': 'string',
              'title': '模型',
              'description': '模型名称；不填沿用本机默认',
              'minLength': 1,
              'maxLength': 200,
              'pattern': r'^[A-Za-z0-9._:/@+-]+$',
              'x-lgroup': <String, dynamic>{'group': '模型', 'order': 1},
            },
            'agent': <String, dynamic>{
              'type': 'string',
              'title': 'Agent',
              'description': '要使用的 agent 名称；不填沿用默认',
              'minLength': 1,
              'maxLength': 80,
              'pattern': r'^[A-Za-z0-9._-]+$',
              'x-lgroup': <String, dynamic>{'group': '模型', 'order': 2},
            },
            'permissionMode': <String, dynamic>{
              'type': 'string',
              'title': '权限模式',
              'description': '工具权限审批策略；默认 dont_ask',
              'enum': <String>[
                'default',
                'accept_edits',
                'bypass_permissions',
                'dont_ask',
                'auto',
              ],
              'default': 'dont_ask',
              'x-lgroup': <String, dynamic>{
                'group': '权限',
                'widget': 'select',
                'order': 1,
                'riskyValues': <String>['bypass_permissions', 'auto'],
                'optionLabels': <String, String>{
                  'default': '默认（逐项询问）',
                  'accept_edits': '接受编辑',
                  'bypass_permissions': '跳过权限检查（危险）',
                  'dont_ask': '不询问（dont_ask）',
                  'auto': '自动（危险）',
                },
              },
            },
            'maxOutputTokens': <String, dynamic>{
              'type': 'integer',
              'title': '最大输出 Token',
              'description': '模型单次最大输出 token；不填沿用 CLI 默认',
              'minimum': 64,
              'maximum': 200000,
              'x-lgroup': <String, dynamic>{
                'group': '高级',
                'advanced': true,
                'order': 1,
              },
            },
            'appendSystemPrompt': <String, dynamic>{
              'type': 'string',
              'title': '追加系统提示',
              'description': '追加到默认系统提示之后，影响模型行为',
              'minLength': 1,
              'maxLength': 2000,
              'x-lgroup': <String, dynamic>{
                'group': '高级',
                'advanced': true,
                'order': 2,
              },
            },
          },
          'required': <String>['instruction'],
          'additionalProperties': false,
        },
        argvTemplate: <String>[
          '-p',
          '--output-format',
          'json',
          '--permission-mode',
          '{permissionMode}',
          '--allowed-tools',
          '{allowedTools}',
          '{instruction}',
        ],
        optionalArgvGroups: <List<String>>[
          <String>['-m', '{model}'],
          <String>['--agent', '{agent}'],
          <String>['--max-output-tokens', '{maxOutputTokens}'],
          <String>['--append-system-prompt', '{appendSystemPrompt}'],
        ],
        // 附件由执行端下载到工作区后经 `--attachment <path>` 交给 Qoder CN。
        attachmentArgv: <String>['--attachment', '{path}'],
        // --resume 只能在 owner 设置里打开，由执行端追加，模型不能传参。
        supportsSessionResume: true,
        resumeFlag: '--resume',
        supportsProjectDirectory: true,
        remoteSession: true,
        outputFormat: AppInvokeOutputFormat.jsonObject,
        timeout: Duration(seconds: 120),
        maxOutputBytes: 8192,
      ),
    ],
    installChannels: const <AppInstallChannel>[
      AppInstallChannel(
        id: 'script',
        label: '官方脚本',
        description: 'Qoder CN 官方安装脚本，Windows 装到 %USERPROFILE%\\.qoder-cn，macOS 默认装到 ~/.local/bin 与 ~/.qoder-cn。',
        commands: <String, List<String>>{
          AppPlatforms.win64: <String>[
            'powershell',
            '-NoProfile',
            '-ExecutionPolicy',
            'Bypass',
            '-Command',
            'irm https://static.qoder.com.cn/qoder-cli-cn/install.ps1 | iex',
          ],
          AppPlatforms.mac64: <String>[
            'bash',
            '-c',
            'curl -fsSL https://static.qoder.com.cn/qoder-cli-cn/install.sh | bash',
          ],
        },
      ),
    ],
  ),
  AppRuntimeContract(
    id: 'wrangler',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'wrangler.whoami',
        label: '查询 Cloudflare 账号',
        description:
            '运行 wrangler whoami 查看当前登录的账号与权限范围；只读查询，'
            '未登录或未联网时返回明确失败。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
          'additionalProperties': false,
        },
        argvTemplate: <String>['whoami'],
        timeout: Duration(seconds: 30),
        maxOutputBytes: 4096,
      ),
      AppInvokeSpec(
        id: 'wrangler.deploy',
        label: '部署 Workers 项目',
        description:
            '在 owner 指定的项目目录运行 wrangler deploy，把 wrangler.toml '
            '声明的 Worker 部署到 Cloudflare。目录只能在「应用」页的运行选项里设置，'
            '模型不能传路径；未设置或目录不存在时直接拒绝。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
          'additionalProperties': false,
        },
        argvTemplate: <String>['deploy'],
        supportsWorkingDirectory: true,
        timeout: Duration(minutes: 5),
        maxOutputBytes: 8192,
      ),
    ],
  ),
  AppRuntimeContract(
    id: 'git',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'git.version',
        label: '查询 Git 版本',
        description: '运行 git --version 确认本机 Git 可用与版本；只读查询，未安装时返回未安装。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
          'additionalProperties': false,
        },
        argvTemplate: <String>['--version'],
        timeout: Duration(seconds: 30),
        maxOutputBytes: 2048,
      ),
      AppInvokeSpec(
        id: 'git.status',
        label: '查看仓库状态',
        description:
            '在 owner 指定的仓库目录运行 git status --short --branch，返回分支与改动清单；'
            '目录只能在「应用」页的运行选项里设置，模型不能传路径。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
          'additionalProperties': false,
        },
        argvTemplate: <String>['status', '--short', '--branch'],
        supportsWorkingDirectory: true,
        timeout: Duration(seconds: 30),
        maxOutputBytes: 4096,
      ),
    ],
  ),
  AppRuntimeContract(
    id: 'traecli',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'traecli.run',
        label: '执行 TRAE CLI 任务',
        description:
            '在本机调用 traecli exec 以只读沙箱执行一条受控任务，输出 JSON 结果；'
            '目录只能由 owner 或协作项目设置，模型不能传路径，未安装时直接返回未安装。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'instruction': <String, dynamic>{
              'type': 'string',
              'description': '要执行的任务指令',
              'minLength': 1,
              'maxLength': 4000,
            },
          },
          'required': <String>['instruction'],
          'additionalProperties': false,
        },
        argvTemplate: <String>[
          'exec',
          '--json',
          '--sandbox',
          'read-only',
          '--ask-for-approval',
          'never',
          '--skip-git-repo-check',
          '{instruction}',
        ],
        supportsProjectDirectory: true,
        timeout: Duration(seconds: 120),
        maxOutputBytes: 8192,
      ),
    ],
    installChannels: const <AppInstallChannel>[
      AppInstallChannel(
        id: 'script',
        label: '官方脚本',
        description: 'TRAE 官方安装脚本，Windows 装到 %LOCALAPPDATA%\\Programs\\TraeCLI，macOS 默认装到 ~/.local/bin。',
        commands: <String, List<String>>{
          AppPlatforms.win64: <String>[
            'powershell',
            '-NoProfile',
            '-ExecutionPolicy',
            'Bypass',
            '-Command',
            'irm https://trae.cn/trae-cli/install_v2.ps1 | iex',
          ],
          AppPlatforms.mac64: <String>[
            'sh',
            '-c',
            'curl -fsSL https://trae.cn/trae-cli/install_v2.sh | sh',
          ],
        },
      ),
    ],
  ),
  AppRuntimeContract(
    id: 'traecli_intl',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'traecli_intl.run',
        label: '执行 TRAE CLI（国际版）任务',
        description:
            '在本机调用 TRAE CLI 国际版 exec 以只读沙箱执行一条受控任务，输出 JSON 结果；'
            '目录只能由 owner 或协作项目设置，模型不能传路径，未安装时直接返回未安装。',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'instruction': <String, dynamic>{
              'type': 'string',
              'description': '要执行的任务指令',
              'minLength': 1,
              'maxLength': 4000,
            },
          },
          'required': <String>['instruction'],
          'additionalProperties': false,
        },
        argvTemplate: <String>[
          'exec',
          '--json',
          '--sandbox',
          'read-only',
          '--ask-for-approval',
          'never',
          '--skip-git-repo-check',
          '{instruction}',
        ],
        supportsProjectDirectory: true,
        timeout: Duration(seconds: 120),
        maxOutputBytes: 8192,
      ),
    ],
  ),
  AppRuntimeContract(
    id: 'server_manager',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'server_manager.version',
        label: '版本',
        description: '读取 server-manager 版本。只读。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
          'additionalProperties': false,
        },
        argvTemplate: <String>['version', '--json'],
        write: false,
        timeout: Duration(seconds: 30),
        maxOutputBytes: 4096,
      ),
      AppInvokeSpec(
        id: 'server_manager.env',
        label: '环境信息',
        description: '读取 Debian 主机的系统、CPU、内存、磁盘、端口与部署数量。只读。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
          'additionalProperties': false,
        },
        argvTemplate: <String>['env', '--json'],
        write: false,
        timeout: Duration(seconds: 60),
        maxOutputBytes: 16384,
      ),
      AppInvokeSpec(
        id: 'server_manager.apps_list',
        label: '部署列表',
        description: '列出 server-manager 管理的全部部署及当前版本。只读。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
          'additionalProperties': false,
        },
        argvTemplate: <String>['apps', 'list', '--json'],
        write: false,
        timeout: Duration(seconds: 60),
        maxOutputBytes: 65536,
      ),
      AppInvokeSpec(
        id: 'server_manager.apps_health',
        label: '部署健康',
        description: '对指定部署执行一次健康检查。只读。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'id': <String, dynamic>{
              'type': 'string',
              'description': '部署 id，例如 billing',
              'pattern': r'^[a-z][a-z0-9_-]{1,40}$',
              'maxLength': 41,
            },
          },
          'required': <String>['id'],
          'additionalProperties': false,
        },
        argvTemplate: <String>['apps', 'health', '{id}', '--json'],
        write: false,
        timeout: Duration(minutes: 2),
        maxOutputBytes: 8192,
      ),
      AppInvokeSpec(
        id: 'server_manager.apps_logs',
        label: '部署日志',
        description: '读取指定部署最近 N 行 journal 日志。只读。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'id': <String, dynamic>{
              'type': 'string',
              'description': '部署 id，例如 billing',
              'pattern': r'^[a-z][a-z0-9_-]{1,40}$',
              'maxLength': 41,
            },
            'lines': <String, dynamic>{
              'type': 'integer',
              'description': '行数，1-2000',
              'minimum': 1,
              'maximum': 2000,
              'default': 200,
            },
          },
          'required': <String>['id'],
          'additionalProperties': false,
        },
        argvTemplate: <String>[
          'apps',
          'logs',
          '{id}',
          '--lines',
          '{lines}',
          '--json',
        ],
        write: false,
        timeout: Duration(minutes: 2),
        maxOutputBytes: 65536,
      ),
      AppInvokeSpec(
        id: 'server_manager.apps_deploy',
        label: '部署应用',
        description:
            '按版本部署一个应用：下载制品、校验 SHA256、切换 current、重启并健康检查；'
            '失败会自动回滚。写操作，执行前需要本机确认。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'id': <String, dynamic>{
              'type': 'string',
              'description': '部署 id，例如 billing',
              'pattern': r'^[a-z][a-z0-9_-]{1,40}$',
              'maxLength': 41,
            },
            'version': <String, dynamic>{
              'type': 'string',
              'description': '目标版本，例如 1.2.0',
              'pattern': r'^[0-9]+\.[0-9]+\.[0-9]+([.+-][0-9A-Za-z.-]+)?$',
              'maxLength': 64,
            },
          },
          'required': <String>['id', 'version'],
          'additionalProperties': false,
        },
        argvTemplate: <String>[
          'apps',
          'deploy',
          '{id}',
          '--version',
          '{version}',
          '--json',
        ],
        timeout: Duration(minutes: 10),
        maxOutputBytes: 16384,
      ),
      AppInvokeSpec(
        id: 'server_manager.apps_start',
        label: '启动部署',
        description: '启动指定部署；写操作，执行前需要本机确认。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'id': <String, dynamic>{
              'type': 'string',
              'description': '部署 id，例如 billing',
              'pattern': r'^[a-z][a-z0-9_-]{1,40}$',
              'maxLength': 41,
            },
          },
          'required': <String>['id'],
          'additionalProperties': false,
        },
        argvTemplate: <String>['apps', 'start', '{id}', '--json'],
        timeout: Duration(minutes: 5),
        maxOutputBytes: 16384,
      ),
      AppInvokeSpec(
        id: 'server_manager.apps_stop',
        label: '停止部署',
        description: '停止指定部署；写操作，执行前需要本机确认。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'id': <String, dynamic>{
              'type': 'string',
              'description': '部署 id，例如 billing',
              'pattern': r'^[a-z][a-z0-9_-]{1,40}$',
              'maxLength': 41,
            },
          },
          'required': <String>['id'],
          'additionalProperties': false,
        },
        argvTemplate: <String>['apps', 'stop', '{id}', '--json'],
        timeout: Duration(minutes: 5),
        maxOutputBytes: 16384,
      ),
      AppInvokeSpec(
        id: 'server_manager.apps_restart',
        label: '重启部署',
        description: '重启指定部署并做健康检查；写操作，执行前需要本机确认。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'id': <String, dynamic>{
              'type': 'string',
              'description': '部署 id，例如 billing',
              'pattern': r'^[a-z][a-z0-9_-]{1,40}$',
              'maxLength': 41,
            },
          },
          'required': <String>['id'],
          'additionalProperties': false,
        },
        argvTemplate: <String>['apps', 'restart', '{id}', '--json'],
        timeout: Duration(minutes: 5),
        maxOutputBytes: 16384,
      ),
      AppInvokeSpec(
        id: 'server_manager.apps_rollback',
        label: '回滚部署',
        description: '切回上一个已安装版本并重启；写操作，执行前需要本机确认。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'id': <String, dynamic>{
              'type': 'string',
              'description': '部署 id，例如 billing',
              'pattern': r'^[a-z][a-z0-9_-]{1,40}$',
              'maxLength': 41,
            },
          },
          'required': <String>['id'],
          'additionalProperties': false,
        },
        argvTemplate: <String>['apps', 'rollback', '{id}', '--json'],
        timeout: Duration(minutes: 10),
        maxOutputBytes: 16384,
      ),
    ],
  ),
  AppRuntimeContract(
    id: 'rsync',
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: 'rsync.version',
        label: '查询 rsync 版本',
        description:
            '查询本机 rsync 的版本信息（不修改本机文件，但外部应用动作仍按写操作确认）；'
            '未安装时返回 notInstalled，不会自动安装。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
          'additionalProperties': false,
        },
        argvTemplate: <String>['--version'],
        timeout: Duration(seconds: 15),
        maxOutputBytes: 2048,
      ),
      AppInvokeSpec(
        id: 'rsync.sync',
        label: '同步本机目录',
        description:
            '用 rsync 把本机绝对路径 source 同步到本机绝对路径 destination；'
            '固定归档参数，delete 会删除目标端多余文件（不可逆，执行前需本机确认），'
            'dryRun 只预览不改动。仅支持本机路径，不支持 host:path 远端目标。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'source': <String, dynamic>{
              'type': 'string',
              'description': '源路径，必须是本机绝对路径（如 /data/src 或 C:\\data\\src）',
              'pattern': r'^([A-Za-z]:[\\/]|/|\\\\)',
              'maxLength': 1024,
            },
            'destination': <String, dynamic>{
              'type': 'string',
              'description': '目标路径，必须是本机绝对路径',
              'pattern': r'^([A-Za-z]:[\\/]|/|\\\\)',
              'maxLength': 1024,
            },
            'delete': <String, dynamic>{
              'type': 'boolean',
              'description': 'true 时追加 --delete，删除目标端多余文件（高风险）',
              'x-lgroup': <String, dynamic>{
                'risk': 'high',
                'requiresConfirm': true,
              },
            },
            'dryRun': <String, dynamic>{
              'type': 'boolean',
              'description': 'true 时追加 --dry-run，只预览不改动文件',
              'x-lgroup': <String, dynamic>{
                'risk': 'medium',
                'requiresConfirm': true,
              },
            },
          },
          'required': <String>['source', 'destination'],
          'additionalProperties': false,
        },
        argvTemplate: <String>[
          '-a',
          '--itemize-changes',
          '{source}',
          '{destination}',
        ],
        flagArgvGroups: <String, List<String>>{
          'delete': <String>['--delete'],
          'dryRun': <String>['--dry-run'],
        },
        maxArgLength: 1024,
        timeout: Duration(minutes: 10),
        maxOutputBytes: 8192,
      ),
    ],
  ),
];
