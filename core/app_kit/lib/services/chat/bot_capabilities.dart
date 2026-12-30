import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_capability_core/capability_core.dart';
import 'package:lgroup_runtime_core/lgroup_runtime_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_feedback.dart';
import '../../core/app_log_tail.dart';
import '../../core/app_logger.dart';
import '../../core/formatters.dart';

import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderArgumentException, ReminderRequest, parseReminderRequest;

import '../capability/flutter_module_backends.dart';
import '../capability/module_capability_service.dart';

import 'package:lgroup_platform_core/platform_core.dart';

import '../../data/diary_repository.dart';
import '../../data/project_repository.dart';

import 'package:lgroup_task_core/lgroup_task_core.dart';

import '../../models/chat_models.dart';
import '../../models/project_record.dart';
import '../apps/app_invocation_service.dart';
import '../automation/task_scheduler.dart';
import '../backup/backup_service.dart';
import '../device_task_registry.dart';
import '../../modules/dashboard/application/reminder_service.dart';
import '../git_status_service.dart';
import '../github_repo_service.dart';
import '../library_service.dart';
import '../plugins/plugin_actions.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../satellite/satellite_data_write_service.dart';
import '../vault/vault_credential_scope.dart';
import '../../modules/task/records/task_center_service.dart';
import 'bot_capability_catalog.dart';
import 'bot_capability_settings.dart';
import 'bot_script_runtime.dart';
import 'bot_shell_runner.dart';
import 'chat_bot_runner.dart';
import 'chat_service.dart';
import 'launch_targets.dart';
import 'system_power.dart';
import 'system_url_open.dart';
import 'workbuddy_auth_service.dart';

/// 远程写操作执行前的本机确认请求。
///
/// 写操作只能在 owner 设备本地确认，触发者与服务端都无法绕过；确认框要显示
/// 「谁触发的」+「要做什么」，见 `doc/cross-device-bot-design.md` 决策 3。
class BotWriteConfirmation {
  const BotWriteConfirmation({
    required this.actionLabel,
    required this.actionId,
    required this.target,
    required this.requesterId,
    required this.requesterName,
    this.taskId = '',
    this.botId = '',
    this.topicId = '',
  });

  /// 动作名称，例如「执行自动化任务」。
  final String actionLabel;

  /// 能力 id，例如 `automation.run`；信任策略按它分级。
  final String actionId;

  /// 具体对象，例如「检测库存（check_stock）」。
  final String target;

  final String requesterId;

  /// 触发者的显示名；拿不到时回退成终端 id。
  final String requesterName;

  /// 本次远程任务 id；远程机器人把确认卡片发回房间时要用它做校验。
  final String taskId;

  /// 发起这次写操作的机器人 id。
  final String botId;

  /// 任务所属会话；远程应用会话用它做「本任务限时免确认」，空串表示大厅/任务群。
  final String topicId;
}

/// 本机确认通道；没有注入时写操作一律拒绝（宁可不可用，也不静默执行）。
typedef BotWriteConfirmer = Future<bool> Function(
  BotWriteConfirmation confirmation,
);

/// 远程 bot 在 owner 设备上可执行的领域动作注册表。
///
/// 只开放经过授权的领域动作，不暴露任意 `fs` / `exec`；动作 id 与
/// `BOT_DEFS` 里的 `capabilities` 一一对应，不在列表里的动作不会交给模型。
/// 带 `write` 标记的动作执行前必须经过 [BotWriteConfirmer] 本机确认，
/// 且能力 id 会单独上报给服务端，用于「写操作不排队」的离线策略。
class BotCapabilities {
  BotCapabilities({
    required this.dataDirectory,
    BackupService? Function()? backupServiceProvider,
    GitStatusService? gitStatusService,
    ProjectRepository? projectRepository,
    AutomationTaskScheduler? automationScheduler,
    BotWriteConfirmer? writeConfirmer,
    DiaryRepository? diaryRepository,
    this.reminderService,
    TaskCenterService? taskCenter,
    DeviceTaskRegistry? taskRegistry,
    BotCapabilitySettings? capabilitySettings,
    this._appInvocation,
    AppRegistry? appRegistry,
    Iterable<ManagedApp> Function()? appCatalogProvider,
    Iterable<ManagedApp> Function()? appReportCatalogProvider,
    Set<String>? Function()? disabledAppsProvider,
    Map<String, AppInstallStatus> Function()? installStatusesProvider,
    GitHubRepoService? githubRepos,
    PluginActionRegistry? pluginActions,
    PluginHostEligibility? pluginHostEligibility,
    SystemPowerController? powerController,
    LaunchTargetStore? launchTargets,
    SystemUrlOpener? urlOpener,
    AppLaunchRunner? appLauncher,
    Set<String>? allowedActionIds,
    void Function(String message)? notifier,
    this._activeTaskCountProvider,
  }) : _backupServiceProvider = backupServiceProvider ?? (() => null),
       _githubRepos = githubRepos ?? GitHubRepoService(),
       _power = powerController ?? SystemPowerController(),
       _launchTargets = launchTargets ?? LaunchTargetStore.instance,
       _urlOpener = urlOpener ?? SystemUrlOpener(),
       _launchRunner = appLauncher ?? defaultAppLaunchRunner,
       _gitStatusService = gitStatusService ?? GitStatusService(),
       _projectRepository =
           projectRepository ?? ProjectRepository(dataDirectory),
       _diaryRepository =
           diaryRepository ??
           DiaryRepository(Directory(p.join(dataDirectory.path, 'diary'))),
       _taskCenter = taskCenter ?? TaskCenterService.instance,
       _taskRegistry = taskRegistry ?? DeviceTaskRegistry.instance,
       _capabilitySettings =
           capabilitySettings ?? BotCapabilitySettings.instance,
       // 目录只有一份数据源：调用方注入应用中心已订阅的应用视图。
       // 没有注入时视为「本机没有可用应用」，不再退回手写契约目录。
       _appCatalogProvider = appCatalogProvider ?? (() => const <ManagedApp>[]),
       _appReportCatalogProvider =
           appReportCatalogProvider ??
           appCatalogProvider ??
           (() => const <ManagedApp>[]),
       _disabledAppsProvider = disabledAppsProvider ?? (() => null),
       _installStatusesProvider =
           installStatusesProvider ??
           (() => const <String, AppInstallStatus>{}),
       _appRegistry = appRegistry ?? AppRegistry(),
       _notifier =
           notifier ??
           ((message) {
             showGlobalAppMessage(message);
           }) {
    // 机器人能力面只认应用中心已订阅的应用：个人定义遮蔽的应用整条排除。
    _automationScheduler = automationScheduler;
    _writeConfirmer = writeConfirmer;
    _pluginHostEligibility =
        pluginHostEligibility ?? PluginHostEligibility.current;
    _pluginActions =
        pluginActions ??
        PluginActionRegistry(eligibility: _pluginHostEligibility);
    _moduleCapabilities = ModuleCapabilityService(
      FlutterModuleBackends(
        reminders: reminderService,
        automationTasks: automationScheduler,
      ),
    );
    _actions = <String, _BotAction>{
      'project.list': _sharedAction('project.list', execute: _listProjects),
      'git.status': _sharedAction('git.status', execute: _gitStatus),
      'backup.status': _BotAction(
        id: 'backup.status',
        toolName: 'backup_status',
        description: '查询本机备份服务状态（是否启用、是否连通、待备份数量）。只读。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        execute: _backupStatus,
      ),
      'device.info': _sharedAction('device.info', execute: _deviceInfo),
      'logs.tail': _sharedAction('logs.tail', execute: _tailAppLog),
      'system.metrics': _sharedAction(
        'system.metrics',
        execute: _systemMetrics,
      ),
      'diary.read': _BotAction(
        id: 'diary.read',
        toolName: 'diary_read',
        description: '读取本机日记正文（按日期区间，最多 31 天）。只读。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'from': <String, dynamic>{
              'type': 'string',
              'description': '开始日期，格式 YYYY-MM-DD',
            },
            'to': <String, dynamic>{
              'type': 'string',
              'description': '结束日期，格式 YYYY-MM-DD（含当天）',
            },
          },
          'required': <String>['from', 'to'],
        },
        execute: _diaryRead,
      ),
      'tasks.list': _sharedAction('tasks.list', execute: _tasksList),
      'device.runtime.status': _sharedAction(
        'device.runtime.status',
        execute: _deviceRuntimeStatus,
      ),
      'system.processes': _BotAction(
        id: 'system.processes',
        toolName: 'system_processes',
        description:
            '列出这台设备占用最高的进程（名称、PID、内存、CPU），不包含命令行参数。'
            '只读，属于本机隐私数据，默认关闭。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'limit': <String, dynamic>{
              'type': 'integer',
              'description': '返回条数，1~50，默认 15',
            },
            'sort': <String, dynamic>{
              'type': 'string',
              'enum': <String>['memory', 'cpu'],
              'description': '排序方式，默认按内存',
            },
          },
        },
        execute: _systemProcesses,
      ),
      'network.info': _BotAction(
        id: 'network.info',
        toolName: 'network_info',
        description:
            '读取本机网卡地址、默认网关与 DNS，用来判断这台设备处在什么网络。'
            '不发起公网探测或端口扫描。只读，属于本机隐私数据，默认关闭。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        execute: _networkInfo,
      ),
      'system.software': _BotAction(
        id: 'system.software',
        toolName: 'system_software',
        description:
            '列出本机已安装软件的名称、版本与发布者，可按关键字过滤。'
            '只读，属于本机隐私数据，默认关闭。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'query': <String, dynamic>{
              'type': 'string',
              'description': '按名称/发布者过滤的关键字，可留空',
            },
            'limit': <String, dynamic>{
              'type': 'integer',
              'description': '返回条数，1~200，默认 50',
            },
          },
        },
        execute: _systemSoftware,
      ),
      'notify': _BotAction(
        id: 'notify',
        toolName: 'notify',
        scriptable: false,
        description: '在本机弹出一条应用内通知，用来证明任务确实在目标设备执行。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'message': <String, dynamic>{
              'type': 'string',
              'description': '要展示的通知内容',
            },
          },
          'required': <String>['message'],
        },
        execute: _notify,
      ),
      'reminder.create': _sharedAction(
        'reminder.create',
        scriptable: false,
        execute: _createReminder,
      ),
      'builtin.tasks.records': _moduleAction('builtin.tasks.records'),
      'builtin.reminder.list': _moduleAction('builtin.reminder.list'),
      'builtin.reminder.create': _moduleAction('builtin.reminder.create'),
      'builtin.reminder.ack': _moduleAction('builtin.reminder.ack'),
      'builtin.reminder.cancel': _moduleAction('builtin.reminder.cancel'),
      'builtin.dashboard.snapshot': _moduleAction('builtin.dashboard.snapshot'),
      'automation.run': _BotAction(
        id: 'automation.run',
        toolName: 'automation_run',
        write: true,
        scriptable: false,
        description:
            '触发本机已保存并确认过的自动化任务，不会现场生成脚本。'
            '写操作：执行前必须由本机用户确认。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'taskId': <String, dynamic>{
              'type': 'string',
              'description': '本机已保存任务的 id 或任务名称',
            },
          },
          'required': <String>['taskId'],
        },
        execute: _runAutomation,
      ),
      'project.push': _BotAction(
        id: 'project.push',
        toolName: 'project_push',
        write: true,
        scriptable: false,
        description:
            '把本机工程的本地提交推送到各自的远程仓库，等同界面上的「一键推送」。'
            '用 project 指定单个工程、group 指定分组，或 all=true 推送全部工程，三者只能选一个。'
            '只推送已提交的内容，不会提交工作区改动。'
            '写操作：执行前必须由本机用户确认。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'project': <String, dynamic>{
              'type': 'string',
              'description': '工程名称、别名或绝对路径；只推送这一个工程',
            },
            'group': <String, dynamic>{
              'type': 'string',
              'description': '分组名称；推送该分组下的所有工程',
            },
            'all': <String, dynamic>{
              'type': 'boolean',
              'description': '传 true 表示推送本机全部工程（一键推送）',
            },
          },
        },
        execute: _pushProjects,
      ),
      'github.repo.create': _BotAction(
        id: 'github.repo.create',
        toolName: 'github_repo_create',
        write: true,
        scriptable: false,
        description:
            '用保险箱里的凭据新建仓库：组织走 GitHub App 安装令牌，个人账号走'
            '「user_token」密钥项里的个人令牌；默认私有并初始化 README。'
            '令牌不会离开本机，执行前必须由本机用户确认。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'owner': <String, dynamic>{
              'type': 'string',
              'description': '个人账号名或组织名',
            },
            'name': <String, dynamic>{
              'type': 'string',
              'description': '仓库名，字母 / 数字 / 点 / 下划线 / 短横线，最长 100',
            },
            'private': <String, dynamic>{
              'type': 'boolean',
              'description': '是否私有，默认 true',
            },
            'description': <String, dynamic>{
              'type': 'string',
              'description': '仓库描述，可选，最多 350 字',
            },
          },
          'required': <String>['owner', 'name'],
        },
        execute: _createGitHubRepo,
      ),
      'app.status': _BotAction(
        id: 'app.status',
        toolName: 'app_status',
        platforms: _sortedPlatforms(_botApps.supportedPlatforms),
        description: '查询一个已注册应用的安装状态；只覆盖应用页声明的应用。',
        parameters: _appStatusParameters(),
        execute: _appStatus,
      ),
      'app.invoke': _BotAction(
        id: 'app.invoke',
        toolName: 'app_invoke',
        write: true,
        scriptable: false,
        platforms: _sortedPlatforms(_reportApps.supportedPlatforms),
        description: '',
        parameters: const <String, dynamic>{},
        descriptionBuilder: _buildAppInvokeDescription,
        parametersBuilder: _appInvokeParameters,
        specExtrasBuilder: () => _buildAppReport().toSpecExtras(),
        execute: _invokeApp,
      ),
      'app.open': _BotAction(
        id: 'app.open',
        toolName: 'app_open',
        write: true,
        scriptable: false,
        platforms: _sortedPlatforms(
          AppCatalog.supportedPlatforms(_launchableApps),
        ),
        description: _buildAppOpenDescription(),
        parameters: _appOpenParameters(),
        execute: _openApp,
      ),
      'app.launch': _BotAction(
        id: 'app.launch',
        toolName: 'app_launch',
        write: true,
        scriptable: false,
        description:
            '启动本机「可启动程序」清单里的程序。只能传 target（程序 id 或名称），'
            '不能传路径或命令行；路径与参数由 owner 预先设置。'
            '写操作：每次执行前必须由本机用户确认。',
        descriptionBuilder: _buildAppLaunchDescription,
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'target': <String, dynamic>{
              'type': 'string',
              'description': '要启动的程序 id 或名称，必须来自工具说明里的可用程序',
            },
          },
          'required': <String>['target'],
        },
        parametersBuilder: _appLaunchParameters,
        execute: _launchTarget,
      ),
      'system.power': _sharedAction(
        'system.power',
        scriptable: false,
        execute: _systemPower,
      ),
      'system.open_url': _sharedAction(
        'system.open_url',
        scriptable: false,
        execute: _openUrl,
      ),
      'plugin.invoke': _BotAction(
        id: 'plugin.invoke',
        toolName: 'plugin_invoke',
        description: _buildPluginInvokeDescription(),
        parameters: _pluginInvokeParameters(),
        subActions: _pluginInvokeActions,
        execute: _invokePlugin,
      ),
      'script.run': _BotAction(
        id: 'script.run',
        toolName: 'script_run',
        scriptable: false,
        description:
            '在只读沙箱里执行 JavaScript，现场把多个只读能力组合成一次查询。'
            '脚本里用 `const r = await app.call(op, args)` 调用能力，'
            '成功返回 {ok:true,data}，失败返回 {ok:false,error}；'
            '最后 return 结果（对象会自动 JSON 化）。'
            '可用 op：device.info、system.metrics、project.list、git.status、'
            'backup.status、diary.read、tasks.list，以及本机已开启的进程/网络/软件查询；'
            '未开启的能力调用会失败。'
            '沙箱没有网络、文件、进程和写操作。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'script': <String, dynamic>{
              'type': 'string',
              'description': 'JavaScript 源码，可 await app.call(op, args)',
            },
          },
          'required': <String>['script'],
        },
        execute: _runScript,
      ),
      'runtime.shell': _BotAction(
        id: 'runtime.shell',
        toolName: 'runtime_shell',
        write: true,
        scriptable: false,
        description:
            '在这台主终端 / 分身设备上执行一段 shell 脚本（Linux/macOS 为 '
            'bash/sh/zsh，Windows 为 PowerShell，回退 cmd）。'
            '是否放行由主终端实例审批策略决定：人工确认、LLM 复核自动放行或完全信任；'
            '以当前应用的系统用户身份运行，不提供提权。'
            'cwd 必须是主题绑定工程目录或实例数据目录，脚本内仍可 cd。'
            '返回 exitCode / stdout / stderr（各最多 64 KB）。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'script': <String, dynamic>{
              'type': 'string',
              'description': '要执行的 shell 源码，最大 64 KB',
            },
            'cwd': <String, dynamic>{
              'type': 'string',
              'description':
                  '工作目录；必须是主题绑定工程目录或实例数据目录下的绝对路径。'
                  '省略时使用主题绑定工程目录。',
            },
            'interpreter': <String, dynamic>{
              'type': 'string',
              'description':
                  '解释器；必须在本平台白名单内。'
                  '省略时按平台默认（Linux: bash，macOS: zsh，Windows: pwsh→powershell→cmd）。',
            },
            'timeoutMs': <String, dynamic>{
              'type': 'integer',
              'description': '执行超时，1000–1800000 毫秒，默认 180000',
            },
          },
          'required': <String>['script'],
        },
        execute: _runShell,
      ),
      'vault.entry.create': _sharedAction(
        'vault.entry.create',
        execute: _createVaultEntry,
        scriptable: false,
      ),
      'library.import': _sharedAction(
        'library.import',
        execute: _importLibrary,
        scriptable: false,
      ),
    };
    // 分身端用白名单裁剪：不在表里的动作根本不存在，也就不会上报给服务端、
    // 不会出现在工具列表里，比运行期再判断更难漏。
    final allowlist = allowedActionIds;
    if (allowlist != null) {
      _actions.removeWhere((id, _) => !allowlist.contains(id));
    }
  }

  final Directory dataDirectory;

  /// 由 [RemoteBotAgent] 注入：当前正在执行的任务数，供 [_powerPreflight] 用。
  ///
  /// 为 null 时 `_powerPreflight` 返回空串（不阻断），这样构造测试不需要 RemoteBotAgent。
  final int Function()? _activeTaskCountProvider;
  final BackupService? Function() _backupServiceProvider;

  final GitStatusService _gitStatusService;
  final ProjectRepository _projectRepository;
  final DiaryRepository _diaryRepository;
  final DiaryReminderService? reminderService;
  final TaskCenterService _taskCenter;
  final DeviceTaskRegistry _taskRegistry;
  final BotCapabilitySettings _capabilitySettings;
  final AppInvocationService? _appInvocation;

  /// 机器人可见的应用白名单：由应用中心已订阅列表 + [AppRegistry] 过滤。
  final Iterable<ManagedApp> Function() _appCatalogProvider;

  /// 上报投影用的完整应用目录（含未订阅应用，用于输出 `disabledByAccount`）。
  final Iterable<ManagedApp> Function() _appReportCatalogProvider;

  /// 账号显式停用的应用 id；缺省 = 全部启用。
  final Set<String>? Function() _disabledAppsProvider;

  /// 本机安装探测缓存（id → 结果）；为空时按已安装处理。
  final Map<String, AppInstallStatus> Function() _installStatusesProvider;
  final AppRegistry _appRegistry;

  /// 每次调用按当前订阅重新构建，订阅/取消后无需重建能力注册表。
  BotAppCatalog get _botApps =>
      BotAppCatalog(apps: _appCatalogProvider(), registry: _appRegistry);

  /// 上报投影的应用目录：完整目录（含未订阅应用），个人定义遮挡仍排除。
  BotAppCatalog get _reportApps =>
      BotAppCatalog(apps: _appReportCatalogProvider(), registry: _appRegistry);

  /// `app.open` 的可启动应用同样受订阅与个人定义遮蔽约束。
  List<ManagedApp> get _launchableApps =>
      _botApps.filterVisible(AppCatalog.launchableApps(_botApps.apps));
  final GitHubRepoService _githubRepos;
  final SystemPowerController _power;
  final LaunchTargetStore _launchTargets;
  final SystemUrlOpener _urlOpener;
  final AppLaunchRunner _launchRunner;
  late final PluginActionRegistry _pluginActions;
  late final PluginHostEligibility _pluginHostEligibility;
  late final AutomationTaskScheduler? _automationScheduler;
  late final BotWriteConfirmer? _writeConfirmer;
  final void Function(String message) _notifier;

  late final Map<String, _BotAction> _actions;

  /// 与 CLI 共用同一套 `builtin.*` 描述符；执行器走 Flutter service。
  late final ModuleCapabilityService _moduleCapabilities;

  /// 能力开关：关闭的能力既不上报给服务端，也不会出现在给模型的工具里。
  bool _isEnabled(String id) => _capabilitySettings.isEnabled(id);

  /// 供同进程的远程代理/中继复用同一套能力开关判断。
  bool isEnabled(String id) => _isEnabled(id);

  /// 用 module_core 的 canonical spec 构造动作；写确认仍由外层统一处理。
  _BotAction _moduleAction(String id) {
    final spec = moduleCapabilitySpec(id);
    if (spec == null) {
      throw StateError('缺少模块能力定义：$id');
    }
    return _BotAction(
      id: spec.id,
      toolName: spec.toolName,
      description: spec.description,
      parameters: spec.parameters,
      write: spec.write,
      scriptable: spec.isScriptable,
      platforms: _sortedPlatforms(spec.platforms),
      execute: (args, _) => _invokeModule(id, args),
    );
  }

  Future<String> _invokeModule(String id, Map<String, dynamic> args) async {
    final result = await _moduleCapabilities.invoke(
      id,
      args,
      // 外层 _BotAction.write 已经走过本机确认；这里只执行。
      confirmed: true,
    );
    return jsonEncode(result.toJson());
  }

  /// 本机愿意接、且当前已开启的领域动作 id，随 agent 上线上报给服务端。
  List<String> get actionIds => List<String>.unmodifiable(
    _actions.keys.where(_isEnabled).map(canonicalCapabilityId),
  );

  /// 本机声明的写操作能力 id；服务端据此在 owner 离线时直接回绝而不是排队。
  List<String> get writeActionIds => List<String>.unmodifiable(
    _actions.values
        .where((action) => action.write && _isEnabled(action.id))
        .map((action) => canonicalCapabilityId(action.id)),
  );

  /// 能力元数据（说明、参数 Schema、是否写操作），随设备档案上报。
  ///
  /// 主力端据此生成派发表单与决策工具 schema，不必在客户端重复维护一份定义。
  /// 元动作（app.invoke / plugin.invoke）额外带上子动作清单：它们的子参数没法
  /// 塞进自己的 Schema，只能靠这份清单传给主力端的解析提示词。
  List<Map<String, dynamic>> get specs => <Map<String, dynamic>>[
    for (final capability in toRuntimeCapabilities()) capability.spec,
  ];

  /// 投影到 `runtime_core` 的能力契约（[AgentCapability]）。
  ///
  /// 说明、参数、写标记与 [specs] 同源，执行器仍是本机 [_BotAction]：内核只负责
  /// 双重白名单与分发，写确认、敏感能力规则、工作目录解析都留在本机。
  /// [writeConfirmer] 按任务注入（远程代理传「发聊天确认卡片」的实现）。
  List<AgentCapability> toRuntimeCapabilities({
    BotWriteConfirmer? writeConfirmer,
  }) {
    return <AgentCapability>[
      for (final action in _actions.values)
        if (_isEnabled(action.id))
          AgentCapability(
            id: action.id,
            description: action.resolvedDescription,
            write: action.write,
            risk:
                botCapabilityInfo(action.id)?.risk ==
                    BotCapabilityRisk.sensitive
                ? 'sensitive'
                : 'standard',
            parameters: action.resolvedParameters,
            platforms: action.platforms.toSet(),
            actions:
                action.subActions?.call() ?? const <Map<String, dynamic>>[],
            specExtras:
                action.specExtrasBuilder?.call() ?? const <String, dynamic>{},
            // 分发时内核优先用 runWithContext；这里只是缺少上下文时的兜底。
            run: (_) async => throw const CapabilityException('这条能力需要任务上下文'),
            runWithContext: (args, context) => executeAction(
              action.id,
              args: args,
              requesterId: context.requesterId,
              requesterName: context.requesterName,
              taskId: context.taskId,
              botId: context.botId,
              topicId: context.topicId,
              sessionId: context.sessionId,
              allowedCapabilities: context.allowedCapabilities,
              writeConfirmer: writeConfirmer,
              workingDirectory: context.workingDirectory,
              onPhase: context.onPhase,
              isCanceled: context.isCanceled,
            ),
          ),
    ];
  }

  /// 按 bot 声明的 `capabilities` 过滤动作，顺序与声明一致并去重。
  ///
  /// [requesterId] / [requesterName] 是本次任务的触发者，写操作的确认框要显示它们。
  /// [taskId] / [botId] 由 owner 代理传入，写操作确认卡片发回房间时要用；
  /// [writeConfirmer] 覆盖构造时的默认确认通道（远程代理用它走聊天确认卡片）。
  List<BotTool> toolsFor(
    ChatBotDef bot, {
    String requesterId = '',
    String requesterName = '',
    String taskId = '',
    String botId = '',
    BotWriteConfirmer? writeConfirmer,
    AppInvokePhaseSink? onPhase,
    AppInvokeCancelProbe? isCanceled,
  }) {
    final tools = <BotTool>[];
    final seen = <String>{};
    final allowed = bot.capabilities.toSet();
    for (final id in bot.capabilities) {
      final action = _actions[id];
      if (action == null || !seen.add(id) || !_isEnabled(id)) {
        continue;
      }
      tools.add(
        _CapabilityTool(
          action,
          requesterId: requesterId,
          requesterName: requesterName,
          taskId: taskId,
          botId: botId,
          confirmer: writeConfirmer,
          allowedCapabilities: allowed,
          onPhase: onPhase,
          isCanceled: isCanceled,
          // 执行时再查一次开关：任务在途时 owner 关掉能力，也要立即拒绝。
          isEnabled: () => _isEnabled(action.id),
        ),
      );
    }
    return tools;
  }

  /// 按动作 id 直接执行一次动作，供结构化远程任务使用。
  ///
  /// 主力端拆解任务时已经选定动作，分身端不再经过模型选择；这里仍然按本机
  /// 能力开关与白名单兜底：不在表里（分身端白名单裁剪过）或已关闭的能力直接抛错。
  Future<String> executeAction(
    String actionId, {
    Map<String, dynamic> args = const <String, dynamic>{},
    String requesterId = '',
    String requesterName = '',
    String taskId = '',
    String botId = '',
    String topicId = '',
    String sessionId = '',
    Set<String> allowedCapabilities = const <String>{},
    BotWriteConfirmer? writeConfirmer,
    String workingDirectory = '',
    AppInvokePhaseSink? onPhase,
    AppInvokeCancelProbe? isCanceled,
  }) {
    final action = _actions[actionId];
    if (action == null) {
      throw StateError('本机不支持的能力：$actionId');
    }
    if (!_isEnabled(actionId)) {
      throw StateError('这项能力已在本机关闭：$actionId');
    }
    return action.execute(
      args,
      _BotActionContext(
        requesterId: requesterId,
        requesterName: requesterName,
        taskId: taskId,
        botId: botId,
        topicId: topicId,
        sessionId: sessionId,
        confirmer: writeConfirmer,
        allowedCapabilities: allowedCapabilities,
        workingDirectory: workingDirectory,
        onPhase: onPhase,
        isCanceled: isCanceled,
      ),
    );
  }

  /// 下发前的参数校验：解析结果必须满足目标动作的契约，否则不派发。
  ///
  /// 主终端解析出的任务在这里兜底，避免「模型漏填 → 设备执行才报错」的往返。
  /// [spec] 来自服务端下发的解析清单（目标设备的能力），只够校验顶层必填项；
  /// 元动作的内层参数用本机同一份应用目录 / 插件注册表校验。两端版本可能不同，
  /// 所以这里只拦「明显缺参数」，最终仍以设备执行时的校验为准。
  ///
  /// 返回给用户看的错误；null 表示通过。
  String? validateParsedTask(
    ChatCapabilitySpec? spec,
    Map<String, dynamic> args, {
    String targetPlatform = '',
  }) {
    if (spec == null) {
      return '这条指令要执行的动作没有列在目标设备的能力清单里，请换一种说法或先确认设备在线。';
    }
    if (!spec.supportsPlatform(targetPlatform)) {
      return '${spec.id} 不支持目标平台 ${targetPlatform.isEmpty ? '未知' : targetPlatform}。';
    }
    final missing = _missingRequired(spec.parameters, args);
    if (missing != null) {
      return '${spec.id} 缺少必填参数：$missing';
    }
    return switch (spec.id) {
      'app.invoke' => _validateAppInvokeArgs(args),
      'plugin.invoke' => _validatePluginInvokeArgs(args),
      _ => null,
    };
  }

  /// 元动作 app.invoke 的内层校验：与执行端共用 [AppInvocationService]。
  String? _validateAppInvokeArgs(Map<String, dynamic> args) {
    final invocation = _appInvocation;
    if (invocation == null) {
      // 主终端没接应用调用服务时无法预检，交给目标设备执行时判定。
      return null;
    }
    final appId = '${args['app'] ?? ''}'.trim();
    final actionId = '${args['action'] ?? ''}'.trim();
    if (appId == dialogAppId && actionId == dialogDispatchActionId) {
      if (!dialogDefaultEngineEnabled) {
        return '默认对话能力已关闭（dialog.defaultEngine.enabled=false）；'
            '请在能力设置中重新开启。';
      }
      final instruction = '${_normalizeArgs(args['args'])['instruction'] ?? ''}'
          .trim();
      if (instruction.isEmpty) {
        return '默认对话缺少必填参数：instruction。请把要它做的事说清楚再发一次。';
      }
      return null;
    }
    final app = _botApps.findApp(appId);
    final spec = app?.invokeSpec(actionId);
    if (app == null || spec == null) {
      return '应用 $appId 没有动作 $actionId，请确认动作 id 后再发一次。';
    }
    final error = invocation.validate(spec, _normalizeArgs(args['args']));
    if (error == null) {
      return null;
    }
    return '${app.name} · ${spec.label}：$error。请把要它做的事说清楚再发一次。';
  }

  /// 元动作 plugin.invoke 的内层校验：插件动作没有独立校验器，按必填项判断。
  String? _validatePluginInvokeArgs(Map<String, dynamic> args) {
    if (!_pluginHostEligibility.allowed) {
      return '${_pluginHostEligibility.message}，不能远程调用插件动作。';
    }
    final pluginId = '${args['plugin'] ?? ''}'.trim();
    final actionId = '${args['action'] ?? ''}'.trim();
    final spec = _pluginActions.find(pluginId, actionId);
    if (spec == null) {
      return '插件 $pluginId 没有动作 $actionId。';
    }
    final missing = _missingRequired(
      spec.parameters,
      _normalizeArgs(args['args']),
    );
    if (missing == null) {
      return null;
    }
    return '${spec.label} 缺少必填参数：$missing。';
  }

  /// 内层参数统一转成字符串键的动态 Map，非 Map 一律当空对象。
  static Map<String, dynamic> _normalizeArgs(Object? raw) {
    if (raw is! Map) {
      return const <String, dynamic>{};
    }
    return <String, dynamic>{
      for (final entry in raw.entries) '${entry.key}': entry.value,
    };
  }

  /// 参数 Schema 里声明了但调用方没给的必填项；null 表示齐全。
  static String? _missingRequired(
    Map<String, dynamic> parameters,
    Map<String, dynamic> args,
  ) {
    final required = parameters['required'];
    if (required is! List) {
      return null;
    }
    for (final key in required) {
      if (key is String && !args.containsKey(key)) {
        return key;
      }
    }
    return null;
  }

  /// 只读脚本沙箱：把当前 bot 已声明且允许脚本调用的动作交给 QuickJS。
  ///
  /// 写操作、通知、脚本本身都不会进入沙箱；模型无法借脚本绕过能力白名单。
  /// 只读脚本沙箱会注入的能力 id：既要开启，也要在本次 bot 的白名单里。
  ///
  /// 单独暴露出来是为了能在单测里验证过滤规则（QuickJS 原生库在单测环境
  /// 不可用），执行时也用同一份结果构建 ops，避免两处规则漂移。
  List<String> scriptableActionIds(Set<String> allowedCapabilities) => [
    for (final action in _actions.values)
      if (action.scriptable &&
          _isEnabled(action.id) &&
          allowedCapabilities.contains(action.id))
        action.id,
  ];

  Map<String, dynamic> _appStatusParameters() {
    return <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'app': <String, dynamic>{
          'type': 'string',
          'enum': <String>[for (final app in _botApps.apps) app.id],
          'description': '应用 id，见「应用」页',
        },
      },
      'required': <String>['app'],
    };
  }

  Future<String> _appStatus(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final invocation = _appInvocation;
    if (invocation == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'unavailable',
        'message': '本机应用调用服务未就绪',
      });
    }
    final appId = (args['app'] as String? ?? '').trim();
    final app = _botApps.findApp(appId);
    if (app == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'unknown_app',
        'message': '未注册的应用：$appId',
      });
    }
    final status = await invocation.status(app);
    return jsonEncode(<String, dynamic>{
      'ok': true,
      'app': app.id,
      'installed': status.installed,
      'unsupported': status.unsupported,
      if (status.location != null) 'location': status.location!,
    });
  }

  /// 调用文档由 spec 注册表生成，不另写一份手写清单。
  ///
  /// 第一行必须是「动作 → 必填参数」紧凑索引：服务端把描述截到 240 字再投给
  /// 解析模型（见 `server/src/room.ts` 的 capabilitySpecsFor），索引放在最前面
  /// 才能整段活下来；详细散文放后面，被截掉也不影响模型填必填项。
  /// 改这段要同步跑 test/bot_capabilities_test.dart 里的 240 字预算用例。
  /// 当前终端平台可见的 app.invoke 应用。
  ///
  /// app.invoke 上报的是「本机可执行」的子动作；Windows 主终端不应把
  /// Linux 专属的 server-manager 混进模型提示词，Linux 分身也不该上报
  /// Windows/macOS 应用。平台键由 [AppCatalog.platformKey] 提供。
  /// 当前设备应用投影：状态判定与动作清单一律来自共享生成器。
  AppCapabilityReport _buildAppReport() {
    final platformId = currentTerminalPlatform()?.id ?? '';
    return buildAppCapabilityReportFromStatuses(
      catalog: _reportApps.apps,
      platform: platformId,
      disabledAppIds: _disabledAppsProvider(),
      dialogEnabled: dialogDefaultEngineEnabled,
      installStatuses: _installStatusesProvider(),
    );
  }

  String _buildAppInvokeDescription() =>
      buildAppInvokeDescription(_buildAppReport());

  /// `app.invoke` 的子动作清单：由动态注册表过滤后的应用目录生成，随能力上报。
  ///
  /// 个人定义遮蔽的应用不在这里出现，主终端与服务端的解析提示词也就看不到它。
  ///
  /// 远程应用会话的资格（`remoteSession` / `sessionResume` / `projectDirectory`）
  /// 一起上报，主终端和服务端只认执行端的这份声明，不再读本地应用目录猜测。
  ///
  /// 准入先看应用类型：普通应用即使动作定义里误写了远程与会话标志，也不上报，
  /// 保证「远程分身对话只搭配智能应用」在执行端就收口。`kind` 来自签名的应用
  /// 定义，客户端不提供修改入口。
  /// 默认对话子动作：不受应用订阅清单过滤，订阅清单只决定能选哪些引擎。
  static const String dialogAppId = 'dialog';
  static const String dialogDispatchActionId = 'dialog.dispatch';

  /// 默认对话回滚开关（方案 §9）：关闭时不上报、不执行 `dialog.dispatch`。
  bool get dialogDefaultEngineEnabled =>
      _capabilitySettings.dialogDefaultEngineEnabled;

  /// 「必填参数 → 动作」紧凑索引：同必填项的动作合并声明，无必填项直接列名。
  /// 确保必填项与动作 id 都落在服务端 240 字描述预算内（新增默认对话动作后更紧）。
  static String _compactActionIndex(List<Map<String, dynamic>> actions) {
    final groups = <String, List<String>>{};
    for (final action in actions) {
      final required = _requiredKeysOf(action['parameters']);
      groups.putIfAbsent(required, () => <String>[]).add('${action['id']}');
    }
    return <String>[
      for (final entry in groups.entries)
        entry.key.isEmpty
            ? entry.value.join(' ')
            : '${entry.key}→${entry.value.join(' ')}',
    ].join('；');
  }

  /// 从参数 Schema 里取必填键，按 `a,b` 拼接；没有必填项返回空串。
  static String _requiredKeysOf(Object? parameters) {
    if (parameters is! Map) {
      return '';
    }
    final required = parameters['required'];
    if (required is! List) {
      return '';
    }
    return <String>[
      for (final item in required)
        if (item is String && item.isNotEmpty) item,
    ].join(',');
  }

  Map<String, dynamic> _appInvokeParameters() =>
      buildAppInvokeParameters(_buildAppReport());

  /// `app.open` 的说明由应用目录里 launchable 的条目生成。
  String _buildAppOpenDescription() {
    final apps = _launchableApps;
    final lines = <String>[
      '在本机启动一个已登记且允许启动的应用。只能传 app id，'
          '不能传路径或命令行；每次执行前必须由本机用户确认。'
          '应用未安装时返回失败，不会自动安装。',
      '可用应用：',
    ];
    for (final app in apps) {
      lines.add('- ${app.id}（${app.name}）：${app.description}');
    }
    if (apps.isEmpty) {
      lines.add('（本机当前平台没有可启动应用）');
    }
    return lines.join('\n');
  }

  Map<String, dynamic> _appOpenParameters() {
    return <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'app': <String, dynamic>{
          'type': 'string',
          'enum': <String>[for (final app in _launchableApps) app.id],
          'description': '要启动的应用 id，必须是工具说明里列出的可启动应用',
        },
      },
      'required': <String>['app'],
    };
  }

  /// 受控启动应用：只接受白名单 id，路径与启动方式由本机应用目录决定。
  Future<String> _openApp(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final appId = (args['app'] as String? ?? '').trim();
    final app = _botApps.findApp(appId);
    if (app == null || !app.launchable) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'unknownAction',
        'message': '应用不在可启动白名单：$appId',
      });
    }
    final confirmer = context.confirmer ?? _writeConfirmer;
    if (confirmer == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'denied',
        'message': '本机未启用远程执行确认，已拒绝启动应用',
      });
    }
    final confirmed = await confirmer(
      BotWriteConfirmation(
        actionLabel: '启动应用',
        actionId: 'app.open',
        target: '${app.name}（${app.id}）',
        requesterId: context.requesterId,
        requesterName: context.requesterName.isEmpty
            ? context.requesterId
            : context.requesterName,
        taskId: context.taskId,
        botId: context.botId,
      ),
    );
    if (!confirmed) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'denied',
        'message': '用户拒绝启动应用',
      });
    }
    final result = await AppCatalog.open(app);
    return jsonEncode(<String, dynamic>{
      'ok': result.ok,
      'app': app.id,
      'message': result.message,
    });
  }

  /// `app.launch` 的说明：可用程序清单随 owner 的配置变化，按上报那一刻生成。
  String _buildAppLaunchDescription() {
    final targets = _launchTargets.forPlatform();
    final available = targets.isEmpty
        ? '（还没有添加，先在「本机助手 → 可启动程序」里添加）'
        : targets.map((target) => '${target.id}（${target.name}）').join('、');
    return '在本机启动 owner 添加的可启动程序，只能传 target，不能传路径或命令行。'
        '可用程序：$available。'
        '写操作：每次执行前必须由本机用户确认。';
  }

  Map<String, dynamic> _appLaunchParameters() {
    final targets = _launchTargets.forPlatform();
    final hint = targets.isEmpty
        ? '还没有登记可启动程序，请先让 owner 在「本机助手 → 可启动程序」里添加'
        : '可用程序：${targets.map((target) => '${target.id}（${target.name}）').join('、')}';
    return <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'target': <String, dynamic>{'type': 'string', 'description': hint},
      },
      'required': <String>['target'],
    };
  }

  /// 启动 owner 登记的程序：id/名称 → 本机路径，路径与参数都不来自模型。
  Future<String> _launchTarget(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final query = (args['target'] as String? ?? '').trim();
    if (query.isEmpty) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'invalidArguments',
        'message': '请提供要启动的程序 id 或名称',
      });
    }
    final target = _launchTargets.find(query);
    if (target == null) {
      final available = _launchTargets
          .forPlatform()
          .map((item) => '${item.id}（${item.name}）')
          .join('、');
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'unknownTarget',
        'message': available.isEmpty
            ? '本机还没有登记任何可启动程序'
            : '没有这个可启动程序：$query。可用：$available',
      });
    }
    if (!File(target.path).existsSync() &&
        !Directory(target.path).existsSync()) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'notInstalled',
        'message': '${target.name} 的路径不存在，可能已被移动或卸载',
      });
    }
    final confirmer = context.confirmer ?? _writeConfirmer;
    if (confirmer == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'denied',
        'message': '本机未启用远程执行确认，已拒绝启动程序',
      });
    }
    final confirmed = await confirmer(
      BotWriteConfirmation(
        actionLabel: '启动程序',
        actionId: 'app.launch',
        target: '${target.name}（${target.path}）',
        requesterId: context.requesterId,
        requesterName: context.requesterName.isEmpty
            ? context.requesterId
            : context.requesterName,
        taskId: context.taskId,
        botId: context.botId,
        topicId: context.topicId,
      ),
    );
    if (!confirmed) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'denied',
        'message': '用户拒绝启动程序',
      });
    }
    final result = await _launchRunner(target.path, target.args);
    AppLogger.instance.info(
      'RemoteBot',
      '启动程序 ${target.id}：${result.ok ? '成功' : '失败'}（${result.message}）',
    );
    return jsonEncode(<String, dynamic>{
      'ok': result.ok,
      'target': target.id,
      'name': target.name,
      'message': result.message,
      if (result.pid != null) 'pid': result.pid,
    });
  }

  /// 打开网址：先按协议白名单校验，再确认，最后交给平台命令。
  Future<String> _openUrl(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final url = (args['url'] as String? ?? '').trim();
    final validationError = SystemUrlOpener.validate(url);
    if (validationError != null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'invalidArguments',
        'message': validationError,
      });
    }
    final confirmer = context.confirmer ?? _writeConfirmer;
    if (confirmer == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'denied',
        'message': '本机未启用远程执行确认，已拒绝打开网址',
      });
    }
    final confirmed = await confirmer(
      BotWriteConfirmation(
        actionLabel: '打开网址',
        actionId: 'system.open_url',
        target: '用默认浏览器打开：${_shorten(url, maxLength: 200)}',
        requesterId: context.requesterId,
        requesterName: context.requesterName.isEmpty
            ? context.requesterId
            : context.requesterName,
        taskId: context.taskId,
        botId: context.botId,
        topicId: context.topicId,
      ),
    );
    if (!confirmed) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'denied',
        'message': '用户拒绝打开网址',
      });
    }
    final result = await _urlOpener.open(url);
    AppLogger.instance.info(
      'RemoteBot',
      '打开网址：${result.ok ? '已交给浏览器' : '失败'}（${result.message}）',
    );
    return jsonEncode(result.toJson());
  }

  /// 电源与会话控制：本机确认后交给 [SystemPowerController] 执行。
  ///
  /// 关机/重启会让设备直接离线，注销会丢未保存内容，因此：
  /// - 每次都要本机确认（`BotWritePolicy.everyTimeConfirmActionIds`）；
  /// - 需要 `cancel` 时走同一条确认路径，确认后调用系统撤销命令；
  /// - 关机/重启默认延迟 5 秒执行，工具回执先发回聊天室，用户还有机会反悔。
  Future<String> _systemPower(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final rawAction = (args['action'] as String? ?? '').trim().toLowerCase();
    final action = switch (rawAction) {
      'shutdown' => SystemPowerAction.shutdown,
      'restart' => SystemPowerAction.restart,
      'lock' => SystemPowerAction.lock,
      'logout' => SystemPowerAction.logout,
      'cancel' => SystemPowerAction.cancel,
      _ => null,
    };
    if (action == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'invalidArguments',
        'message': 'action 必须是 shutdown / restart / lock / logout / cancel',
      });
    }

    final rawDelay = args['delaySeconds'];
    final requestedDelay = rawDelay is int
        ? rawDelay
        : SystemPowerController.defaultDelaySeconds;
    final delay = requestedDelay < SystemPowerController.minDelaySeconds
        ? SystemPowerController.minDelaySeconds
        : (requestedDelay > SystemPowerController.maxDelaySeconds
              ? SystemPowerController.maxDelaySeconds
              : requestedDelay);

    final actionLabel = switch (action) {
      SystemPowerAction.shutdown => '关闭设备',
      SystemPowerAction.restart => '重启设备',
      SystemPowerAction.lock => '锁定屏幕',
      SystemPowerAction.logout => '注销当前用户',
      SystemPowerAction.cancel => '撤销电源操作',
    };
    final shuttingDown = action == SystemPowerAction.shutdown;
    final target = switch (action) {
      SystemPowerAction.shutdown || SystemPowerAction.restart =>
        '这台设备将在 $delay 秒后${shuttingDown ? '关机' : '重启'}'
            '（倒计时内可用 cancel 撤销）',
      SystemPowerAction.lock => '锁定这台设备的屏幕',
      SystemPowerAction.logout => '注销当前用户；未保存的内容可能会丢失',
      SystemPowerAction.cancel => '撤销这台设备上已排期的关机/重启',
    };

    final confirmer = context.confirmer ?? _writeConfirmer;
    if (confirmer == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'denied',
        'message': '本机未启用远程执行确认，已拒绝电源操作',
      });
    }
    final confirmed = await confirmer(
      BotWriteConfirmation(
        actionLabel: actionLabel,
        actionId: 'system.power',
        target: target,
        requesterId: context.requesterId,
        requesterName: context.requesterName.isEmpty
            ? context.requesterId
            : context.requesterName,
        taskId: context.taskId,
        botId: context.botId,
        topicId: context.topicId,
      ),
    );
    if (!confirmed) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'denied',
        'message': '用户拒绝$actionLabel',
      });
    }

    final result = action == SystemPowerAction.cancel
        ? await _power.cancel()
        : await _power.execute(action: action, delaySeconds: delay);
    AppLogger.instance.info(
      'RemoteBot',
      '电源操作 ${action.name}：${result.ok ? '已受理' : '失败'}'
          '（${result.message}）；触发者 ${context.requesterId}',
    );
    // P1-4：关机前占用检查 —— 有其他写操作在排队时拒绝，避免强杀。
    final preflight = _powerPreflight();
    if (preflight.isNotEmpty && result.ok) {
      AppLogger.instance.warn('RemoteBot', '关机前占用检查：$preflight');
    }
    await BotActionAuditor.instance.write(
      dataDirectory: dataDirectory,
      actionId: 'system.power',
      action: action.name,
      args: <String, dynamic>{'action': action.name, 'delaySeconds': delay},
      ok: result.ok,
      code: result.code,
      message: result.message,
      command: result.command,
      requesterId: context.requesterId,
      requesterName: context.requesterName,
    );
    return jsonEncode(<String, dynamic>{
      'action': action.name,
      ...result.toJson(),
    });
  }

  /// 关机前占用检查：返回非空字符串时表示有风险（例如仍有 in-flight 任务）。
  ///
  /// 目前 `BotCapabilities` 不直接持有执行器状态，这个钩子先返回空串，由
  /// [RemoteBotAgent] 在构造 `BotCapabilities` 时注入 [_activeTaskCountProvider]
  /// 后生效。这样在构造前测试也能跑通。
  String _powerPreflight() {
    final count = _activeTaskCountProvider?.call() ?? 0;
    if (count > 0) {
      return '有 $count 个任务正在执行中，强制关机可能丢失状态';
    }
    return '';
  }

  /// 受控调用外部应用：与自动化 API 共用 [AppInvocationService]，规则不写两遍。
  Future<String> _invokeApp(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final invocation = _appInvocation;
    if (invocation == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'unavailable',
        'message': '本机应用调用服务未就绪',
      });
    }

    final appId = (args['app'] as String? ?? '').trim();
    final actionId = (args['action'] as String? ?? '').trim();
    if (appId == dialogAppId && actionId == dialogDispatchActionId) {
      if (!dialogDefaultEngineEnabled) {
        return jsonEncode(<String, dynamic>{
          'ok': false,
          'reason': 'disabled',
          'message': '默认对话能力已关闭（dialog.defaultEngine.enabled=false）',
        });
      }
      return _invokeDialogDispatch(args, context);
    }
    final rawArgs = args['args'];
    if (appId.isEmpty || actionId.isEmpty) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'invalidArguments',
        'message': '请提供 app 与 action',
      });
    }
    if (rawArgs != null && rawArgs is! Map) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'invalidArguments',
        'message': 'args 必须是对象',
      });
    }

    // 归属校验：动作必须登记在所选应用名下，且该应用没被个人定义遮蔽。
    final app = _botApps.findApp(appId);
    final spec = app?.invokeSpec(actionId);
    if (app == null || spec == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'unknownAction',
        'message': '应用 $appId 没有动作 $actionId',
      });
    }

    final invokeArgs = <String, dynamic>{
      for (final entry
          in (rawArgs as Map? ?? const <dynamic, dynamic>{}).entries)
        '${entry.key}': entry.value,
    };
    final validationError = invocation.validate(spec, invokeArgs);
    if (validationError != null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'invalidArguments',
        'message': validationError,
      });
    }

    // 分身任务里已经明确选定「分身 + 智能应用」，消息就是与应用的直接对话，
    // 不再为每次调用外部应用弹确认；大厅/任务群以外的单次调用仍走本机确认。
    if (context.topicId.trim().isNotEmpty) {
      AppLogger.instance.info(
        'RemoteBot',
        '分身任务对话免确认调用外部应用：${app.id}/${spec.id}（${context.topicId}）',
      );
    } else {
      final confirmer = context.confirmer ?? _writeConfirmer;
      if (confirmer == null) {
        return jsonEncode(<String, dynamic>{
          'ok': false,
          'reason': 'denied',
          'message': '本机未启用远程执行确认，已拒绝调用外部应用',
        });
      }
      // 确认卡片只显示参数摘要，不把整段 prompt 原样展示/广播。
      final paramSummary = invokeArgs.isEmpty
          ? ''
          : '（参数：${_shorten(jsonEncode(invokeArgs), maxLength: 160)}）';
      final confirmed = await confirmer(
        BotWriteConfirmation(
          actionLabel: '调用外部应用',
          actionId: 'app.invoke',
          target: '${app.name} · ${spec.label}$paramSummary',
          requesterId: context.requesterId,
          requesterName: context.requesterName.isEmpty
              ? context.requesterId
              : context.requesterName,
          taskId: context.taskId,
          botId: context.botId,
          // 远程应用会话据此做「首次确认 + 本任务限时免确认」。
          topicId: context.topicId,
        ),
      );
      if (!confirmed) {
        return jsonEncode(<String, dynamic>{
          'ok': false,
          'reason': 'denied',
          'message': '用户拒绝调用外部应用',
        });
      }
    }

    var result = await _invokeAppOnce(
      invocation,
      app,
      spec,
      invokeArgs,
      context,
    );
    // 分身任务里首次遇到 WorkBuddy CLI 未登录：直接走官方外部链接授权流程
    //（打开浏览器 → 轮询 token → 写入 CLI 认证文件），成功后自动重试本次调用。
    if (!result.ok &&
        context.topicId.isNotEmpty &&
        app.id == 'workbuddy' &&
        _isWorkBuddyAuthError(result.message)) {
      AppLogger.instance.info('RemoteBot', 'WorkBuddy CLI 未登录，发起浏览器授权并自动重试任务');
      final auth = await WorkBuddyAuthService().ensureLoggedIn(force: true);
      if (auth.ok) {
        AppLogger.instance.info('RemoteBot', 'WorkBuddy CLI 授权完成，重试调用');
        result = await _invokeAppOnce(
          invocation,
          app,
          spec,
          invokeArgs,
          context,
        );
      } else {
        AppLogger.instance.warn(
          'RemoteBot',
          'WorkBuddy CLI 授权失败：${auth.message}',
        );
        return jsonEncode(<String, dynamic>{
          'ok': false,
          'reason': 'authRequired',
          'message': auth.message,
        });
      }
    }
    return jsonEncode(<String, dynamic>{
      'ok': result.ok,
      'reason': result.outcome.name,
      'message': result.message,
      'app': app.id,
      'action': spec.id,
      if (result.stdout.isNotEmpty) 'stdout': result.stdout,
      if (result.stderr.isNotEmpty) 'stderr': result.stderr,
      if (result.exitCode != null) 'exitCode': result.exitCode,
      // 远程应用会话续接用：新会话 id 由服务端写回主题。
      if (result.sessionId.isNotEmpty) 'sessionId': result.sessionId,
      // 面向会话的回复文本（按动作声明的输出格式提取）；提取不到不回传。
      if (result.reply.isNotEmpty) 'reply': result.reply,
    });
  }

  Future<AppInvokeResult> _invokeAppOnce(
    AppInvocationService invocation,
    ManagedApp app,
    AppInvokeSpec spec,
    Map<String, dynamic> invokeArgs,
    _BotActionContext context,
  ) {
    return invocation.invoke(
      app,
      spec,
      invokeArgs,
      workingDirectory: context.workingDirectory,
      resumeSessionId: context.sessionId,
      // 远程应用会话（带 topicId）由服务端保管会话：没有 sessionId 时也要开新会话，
      // 不能续上「应用页」里按应用记的那条全局会话。
      sessionScoped: context.topicId.isNotEmpty,
      // §6.1：流式动作逐行上报 phase；收到取消帧时由 invoker 终止进程树。
      onPhase: context.onPhase,
      isCanceled: context.isCanceled,
    );
  }

  static bool _isWorkBuddyAuthError(String message) {
    final lower = message.toLowerCase();
    return message.contains('CLI 未登录') ||
        lower.contains('authentication required') ||
        lower.contains('please use /login') ||
        lower.contains('please log in');
  }

  /// 默认对话执行：从已订阅的智能应用里择优，未订阅时返回结构化原因。
  ///
  /// 与 daemon 侧 `AppInvokeService._invokeDialogDispatch` 同源：订阅清单只决定
  /// 「能选哪些引擎」，不决定「有没有对话能力」；确认卡片仍走 `app.invoke` 红线。
  Future<String> _invokeDialogDispatch(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final inner = _normalizeArgs(args['args']);
    final instruction = '${inner['instruction'] ?? ''}'.trim();
    if (instruction.isEmpty) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'invalidArguments',
        'message': '请提供 instruction',
      });
    }
    final requestedEngine = '${inner['engine'] ?? ''}'.trim();
    final report = _buildAppReport();
    final engines = <ManagedApp>[
      for (final app in _reportApps.apps)
        if (app.kind.supportsSatelliteDialog &&
            app.invokes.isNotEmpty &&
            report.appById(app.id)?.status != AppReportStatus.disabledByAccount)
          app,
    ];
    final availableEngines = <String>[for (final app in engines) app.id];
    ManagedApp? chosen;
    if (requestedEngine.isNotEmpty) {
      for (final app in engines) {
        if (app.id == requestedEngine) {
          chosen = app;
          break;
        }
      }
      if (chosen == null) {
        return jsonEncode(<String, dynamic>{
          'ok': false,
          'reason': 'noDialogEngine',
          'message': '账号未启用对话引擎 $requestedEngine；请在「应用」页启用后再试',
          'engines': availableEngines,
        });
      }
    } else if (engines.isNotEmpty) {
      chosen = engines.first;
    }
    if (chosen == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'noDialogEngine',
        'message':
            '本机未启用任何对话引擎；请在「应用」页启用一个智能应用'
            '（${availableEngines.join(' / ')}）后再试',
        'engines': availableEngines,
      });
    }
    final spec = chosen.invokes.firstWhere((item) {
      final required = item.parameters['required'];
      return required is List && required.contains('instruction');
    }, orElse: () => chosen!.invokes.first);
    return _invokeApp(<String, dynamic>{
      'app': chosen.id,
      'action': spec.id,
      'args': <String, dynamic>{'instruction': instruction},
    }, context);
  }

  /// 插件动作说明由注册表生成：新增动作只改一处，不会出现「说明里有、实现里没有」。
  ///
  /// 与 app.invoke 一样，必填索引放在最前面，散文说明随后，防止描述被服务端
  /// 截断后模型看不到必填项。
  String _buildPluginInvokeDescription() {
    if (!_pluginHostEligibility.allowed) {
      return '${_pluginHostEligibility.message}，本机没有可调用的插件动作。';
    }
    return <String>[
      '在本机执行一个已登记的只读插件动作，只能传 plugin + action + args，'
          '不能传脚本或路径；未登记或当前终端不支持的动作一律拒绝。',
      '必填参数：${_compactActionIndex(_pluginInvokeActions())}',
      _pluginActions.describe(
        role: currentTerminalRole(),
        platformId: currentTerminalPlatform()?.id,
      ),
    ].join('\n');
  }

  /// `plugin.invoke` 的子动作清单：只列当前终端能执行的动作。
  List<Map<String, dynamic>> _pluginInvokeActions() {
    if (!_pluginHostEligibility.allowed) {
      return const <Map<String, dynamic>>[];
    }
    final available = _pluginActions.actionsFor(
      currentTerminalRole(),
      currentTerminalPlatform()?.id,
    );
    return <Map<String, dynamic>>[
      for (final action in available)
        <String, dynamic>{
          'id': action.actionId,
          'description':
              '插件 ${action.pluginId} · ${action.label}：${action.description}',
          'parameters': action.parameters,
        },
    ];
  }

  Map<String, dynamic> _pluginInvokeParameters() {
    if (!_pluginHostEligibility.allowed) {
      return const <String, dynamic>{'type': 'object'};
    }
    final available = _pluginActions.actionsFor(
      currentTerminalRole(),
      currentTerminalPlatform()?.id,
    );
    return <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'plugin': <String, dynamic>{
          'type': 'string',
          'enum': <String>[for (final action in available) action.pluginId],
          'description': '插件 id，见工具说明中的可用动作',
        },
        'action': <String, dynamic>{
          'type': 'string',
          'enum': <String>[for (final action in available) action.actionId],
          'description': '动作 id，必须属于上面选的插件',
        },
        'args': <String, dynamic>{
          'type': 'object',
          'description': '按动作参数定义填写；无参数时省略',
        },
      },
      'required': <String>['plugin', 'action'],
    };
  }

  /// 受控插件调用：白名单 → 归属校验 → 参数校验 → 执行。
  ///
  /// 输出长度受限，避免把整份本地日志倒回聊天室。
  Future<String> _invokePlugin(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    if (!_pluginHostEligibility.allowed) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'hostUnsupported',
        'message': _pluginHostEligibility.message,
      });
    }
    final pluginId = (args['plugin'] as String? ?? '').trim();
    final actionId = (args['action'] as String? ?? '').trim();
    if (pluginId.isEmpty || actionId.isEmpty) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'invalidArguments',
        'message': '请提供 plugin 与 action',
      });
    }
    final spec = _pluginActions.find(pluginId, actionId);
    if (spec == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'unknownAction',
        'message': '插件 $pluginId 没有动作 $actionId',
      });
    }
    if (!spec.supports(currentTerminalRole(), currentTerminalPlatform()?.id)) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'unsupportedTerminal',
        'message': '插件动作 ${spec.id} 不支持当前终端或平台',
      });
    }
    final rawArgs = args['args'];
    if (rawArgs != null && rawArgs is! Map) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'invalidArguments',
        'message': 'args 必须是对象',
      });
    }
    final callArgs = <String, dynamic>{
      for (final entry
          in (rawArgs as Map? ?? const <dynamic, dynamic>{}).entries)
        '${entry.key}': entry.value,
    };
    try {
      final output = await spec.execute(callArgs);
      return output.length <= _maxPluginOutputChars
          ? output
          : '${output.substring(0, _maxPluginOutputChars)}'
                '…（输出已截断，共 ${output.length} 字符）';
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '插件动作执行失败：${spec.id}',
        error: error,
        stackTrace: stackTrace,
      );
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'failed',
        'message': '插件动作执行失败：$error',
      });
    }
  }

  /// 单次插件输出上限：够看结果，又不至于把聊天室和上下文撑爆。
  static const int _maxPluginOutputChars = 12000;

  Future<String> _runScript(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final script = (args['script'] as String? ?? '').trim();
    if (script.isEmpty) {
      return '错误：script 不能为空';
    }
    final allowed = scriptableActionIds(context.allowedCapabilities).toSet();
    final ops = <String, Future<String> Function(Map<String, dynamic> args)>{};
    for (final action in _actions.values) {
      if (!allowed.contains(action.id)) {
        continue;
      }
      ops[action.id] = (callArgs) => action.execute(callArgs, context);
    }
    if (ops.isEmpty) {
      return '错误：本机没有可用的只读能力';
    }
    return BotScriptRuntime(ops: ops).run(script);
  }

  /// 在桌面主终端 / 分身模式执行 shell。审批由服务端名额策略与本机
  /// [BotWriteConfirmer] 共同决定：手动确认时弹卡，LLM / 完全信任时由
  /// `RemoteBotAgent` 注入「直接放行」的确认通道。
  Future<String> _runShell(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final script = (args['script'] as String? ?? '').trim();
    if (script.isEmpty) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'invalid_argument',
        'message': 'script 不能为空',
      });
    }
    final confirmer = context.confirmer ?? _writeConfirmer;
    if (confirmer == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'denied',
        'message': '本机未启用远程执行确认，已拒绝执行 shell',
      });
    }
    final firstLine = script.split(RegExp(r'\r?\n')).first.trim();
    final confirmed = await confirmer(
      BotWriteConfirmation(
        actionLabel: '执行 shell 命令',
        actionId: 'runtime.shell',
        target: firstLine.length <= 120
            ? firstLine
            : '${firstLine.substring(0, 120)}…',
        requesterId: context.requesterId,
        requesterName: context.requesterName.isEmpty
            ? context.requesterId
            : context.requesterName,
        taskId: context.taskId,
        botId: context.botId,
        topicId: context.topicId,
      ),
    );
    if (!confirmed) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'reason': 'denied',
        'message': '用户拒绝执行 shell',
      });
    }

    final workingDirectory = context.workingDirectory.trim();
    final roots = <String>[
      dataDirectory.path,
      if (workingDirectory.isNotEmpty) workingDirectory,
    ];
    final rawTimeout = args['timeoutMs'];
    return runBotShell(
      script: script,
      defaultCwd: workingDirectory.isNotEmpty
          ? workingDirectory
          : dataDirectory.path,
      allowedRoots: roots,
      requestedCwd: '${args['cwd'] ?? ''}',
      requestedInterpreter: '${args['interpreter'] ?? ''}',
      timeoutMs: rawTimeout is num ? rawTimeout.toInt() : null,
    );
  }

  /// 创建提醒：相对时间只在设备端解析成绝对时刻，落库与 UI 添加共用同一条路径。
  ///
  /// 这是写操作：没有本机确认通道、用户拒绝或提醒服务未就绪时都不会创建。
  Future<String> _createReminder(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final service = reminderService;
    if (service == null) {
      return '错误：本机提醒服务未就绪，已拒绝创建提醒';
    }

    final now = DateTime.now();
    final ReminderRequest request;
    try {
      // 参数解析统一走 reminder_core，与 CLI、daemon、builtin.reminder.create 同口径。
      request = parseReminderRequest(args, now: now);
    } on ReminderArgumentException catch (error) {
      return '错误：${error.message}';
    }

    // `delay` 是给模型的兼容别名，正式参数名是 `in`；仅用于确认文案与回执。
    final incoming = args['in'];
    final rawRelative = incoming is String && incoming.trim().isNotEmpty
        ? incoming
        : args['delay'];
    final relativeLabel = rawRelative is String ? rawRelative.trim() : '';

    final confirmer = context.confirmer ?? _writeConfirmer;
    if (confirmer == null) {
      return '错误：本机未启用远程执行确认，已拒绝创建提醒';
    }
    final timeText = relativeLabel.isEmpty
        ? formatDateTime(request.scheduledAt)
        : '$relativeLabel（${formatDateTime(request.scheduledAt)}）';
    final confirmed = await confirmer(
      BotWriteConfirmation(
        actionLabel: '创建提醒',
        actionId: 'reminder.create',
        target: '「${request.message}」，$timeText',
        requesterId: context.requesterId,
        requesterName: context.requesterName.isEmpty
            ? context.requesterId
            : context.requesterName,
        taskId: context.taskId,
        botId: context.botId,
      ),
    );
    if (!confirmed) {
      return '用户拒绝创建提醒';
    }

    try {
      final reminder = await service.addReminder(
        scheduledAt: request.scheduledAt,
        message: request.message,
        remindDaily: request.remindDaily,
        runOn: request.runOn,
        delivery: request.delivery,
      );
      return jsonEncode(<String, dynamic>{
        'ok': true,
        'id': reminder.id,
        'message': reminder.message,
        'scheduledAt': reminder.scheduledAt.toIso8601String(),
        if (relativeLabel.isNotEmpty) 'in': relativeLabel,
        'remindDaily': request.remindDaily,
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '远程创建提醒失败：${request.message}',
        error: error,
        stackTrace: stackTrace,
      );
      return '错误：创建提醒失败：$error';
    }
  }

  Future<String> _runAutomation(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final query = (args['taskId'] as String? ?? '').trim();
    if (query.isEmpty) {
      return '错误：请提供要执行的任务 id 或名称';
    }
    final scheduler = _automationScheduler ?? AutomationTaskScheduler.instance;
    // 归属校验：只允许触发本机已保存的任务，模型无法凭空构造一个任务。
    final records = scheduler.records;
    AutomationTask? task;
    for (final record in records) {
      if (record.task.id == query) {
        task = record.task;
        break;
      }
    }
    if (task == null) {
      for (final record in records) {
        if (record.task.name.trim() == query) {
          task = record.task;
          break;
        }
      }
    }
    if (task == null) {
      final available = records
          .map((record) => '${record.task.name}（${record.task.id}）')
          .join('、');
      return available.isEmpty
          ? '错误：本机没有可执行的自动化任务'
          : '错误：本机没有任务「$query」。可执行的任务：$available';
    }
    final confirmer = context.confirmer ?? _writeConfirmer;
    if (confirmer == null) {
      return '错误：本机未启用远程执行确认，已拒绝执行';
    }
    final confirmed = await confirmer(
      BotWriteConfirmation(
        actionLabel: '执行自动化任务',
        actionId: 'automation.run',
        target: '${task.name}（${task.id}）',
        requesterId: context.requesterId,
        requesterName: context.requesterName.isEmpty
            ? context.requesterId
            : context.requesterName,
        taskId: context.taskId,
        botId: context.botId,
      ),
    );
    if (!confirmed) {
      return '用户拒绝执行该任务';
    }
    final result = await scheduler.runNow(task.id);
    if (result == null) {
      return '错误：任务已不存在，可能已被删除';
    }
    return jsonEncode(<String, dynamic>{
      'ok': !result.isError,
      'taskId': task.id,
      'taskName': task.name,
      'result': result.text,
    });
  }

  /// 推送工程：单工程 / 分组 / 全部，三种范围互斥。
  ///
  /// 与界面上的「一键推送」保持一致：只推已提交内容，不提交工作区改动；
  /// 整批只弹一次本机确认，确认后按顺序逐个推送并汇报每个工程的结果。
  Future<String> _pushProjects(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final projectQuery = (args['project'] as String? ?? '').trim();
    final groupQuery = (args['group'] as String? ?? '').trim();
    final all = args['all'] == true;
    final selectors = <String>[
      if (projectQuery.isNotEmpty) 'project',
      if (groupQuery.isNotEmpty) 'group',
      if (all) 'all',
    ];
    if (selectors.length > 1) {
      return '错误：project、group、all 只能指定一个';
    }
    if (selectors.isEmpty) {
      return '错误：请用 project 指定工程、group 指定分组，或 all=true 推送全部工程';
    }

    final records = await _projectRepository.load();
    if (records.isEmpty) {
      return '错误：本机还没有打开过的工程';
    }

    final List<ProjectRecord> selected;
    final String scope;
    if (all) {
      selected = records;
      scope = '全部工程';
    } else if (groupQuery.isNotEmpty) {
      selected = records
          .where((record) => record.group == groupQuery)
          .toList(growable: false);
      if (selected.isEmpty) {
        final groups = <String>{
          for (final record in records)
            if (record.group.trim().isNotEmpty) record.group,
        };
        return groups.isEmpty
            ? '错误：本机工程都没有设置分组'
            : '错误：没有分组「$groupQuery」。可用分组：${groups.join('、')}';
      }
      scope = '分组「$groupQuery」';
    } else {
      final record = await _findProject(projectQuery);
      if (record == null) {
        return '错误：本机没有工程「$projectQuery」';
      }
      selected = <ProjectRecord>[record];
      scope = '工程「${record.displayName}」';
    }

    final ready = <ProjectRecord>[];
    final dirty = <String>[];
    final skipped = <Map<String, String>>[];
    for (final record in selected) {
      final status = await _gitStatusService.read(record.path);
      if (status == null) {
        skipped.add(<String, String>{
          'project': record.displayName,
          'reason': '不是 Git 仓库或本机未安装 Git',
        });
        continue;
      }
      if (!status.canPush) {
        skipped.add(<String, String>{
          'project': record.displayName,
          'reason': '没有待推送的提交',
        });
        continue;
      }
      if (await _gitStatusService.readRemoteUrl(record.path) == null) {
        skipped.add(<String, String>{
          'project': record.displayName,
          'reason': '未设置远程仓库地址',
        });
        continue;
      }
      if (status.isDirty) {
        dirty.add(record.displayName);
      }
      ready.add(record);
    }
    if (ready.isEmpty) {
      return jsonEncode(<String, dynamic>{
        'ok': true,
        'pushed': const <Object?>[],
        'skipped': skipped,
        'note': '没有需要推送的工程',
      });
    }

    final confirmer = context.confirmer ?? _writeConfirmer;
    if (confirmer == null) {
      return '错误：本机未启用远程执行确认，已拒绝执行';
    }
    final names = ready.map((record) => record.displayName).join('、');
    final confirmed = await confirmer(
      BotWriteConfirmation(
        actionLabel: '推送工程代码',
        actionId: 'project.push',
        target:
            '$scope：$names'
            '${dirty.isEmpty ? '' : '（${dirty.join('、')} 有未提交改动，只推送已提交内容）'}',
        requesterId: context.requesterId,
        requesterName: context.requesterName.isEmpty
            ? context.requesterId
            : context.requesterName,
        taskId: context.taskId,
        botId: context.botId,
      ),
    );
    if (!confirmed) {
      return '用户拒绝执行推送';
    }

    final pushed = <Map<String, dynamic>>[];
    var failed = 0;
    for (final record in ready) {
      final result = await _gitStatusService.push(record.path);
      if (!result.succeeded) {
        failed++;
      }
      pushed.add(<String, dynamic>{
        'project': record.displayName,
        'ok': result.succeeded,
        'message': result.message,
      });
    }
    return jsonEncode(<String, dynamic>{
      'ok': failed == 0,
      'scope': scope,
      'pushed': pushed,
      'skipped': skipped,
    });
  }

  Future<String> _listProjects(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final records = await _projectRepository.load();
    return jsonEncode(<String, dynamic>{
      'projects': <Map<String, dynamic>>[
        for (final record in records)
          <String, dynamic>{
            'name': record.displayName,
            'path': record.path,
            'group': record.group,
          },
      ],
    });
  }

  Future<String> _gitStatus(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final query = (args['project'] as String? ?? '').trim();
    if (query.isEmpty) {
      return '错误：请提供工程名称或路径';
    }
    final record = await _findProject(query);
    final path = record?.path ?? query;
    final status = await _gitStatusService.read(path);
    if (status == null) {
      return jsonEncode(<String, dynamic>{
        'project': path,
        'isGitRepository': false,
        'note': '不是 Git 仓库，或本机未安装 Git',
      });
    }
    return jsonEncode(<String, dynamic>{
      'project': path,
      'isGitRepository': true,
      'branch': status.branchLabel,
      'ahead': status.ahead,
      'behind': status.behind,
      'changedCount': status.changedCount,
      'stagedCount': status.stagedCount,
      'unstagedCount': status.unstagedCount,
      'untrackedCount': status.untrackedCount,
      'conflictedCount': status.conflictedCount,
    });
  }

  Future<ProjectRecord?> _findProject(String query) async {
    final normalized = p.normalize(query);
    final records = await _projectRepository.load();
    for (final record in records) {
      if (record.path == query ||
          p.normalize(record.path) == normalized ||
          record.name == query ||
          record.displayName == query ||
          p.basename(record.path) == query) {
        return record;
      }
    }
    return null;
  }

  Future<String> _backupStatus(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final service = _backupServiceProvider();
    if (service == null) {
      return jsonEncode(<String, dynamic>{
        'available': false,
        'note': '保险箱尚未解锁，或备份服务未就绪',
      });
    }
    final summary = service.summary;
    return jsonEncode(<String, dynamic>{
      'available': true,
      'enabled': service.config.hasEnabledDestination,
      'connected': service.isConnected,
      'pendingCount': service.pendingCount,
      'trashCount': service.trashCount,
      'fileCount': summary.totalCount,
      'diaryCount': summary.diaryCount,
      'attachmentCount': summary.attachmentCount,
    });
  }

  /// 用保险箱里的 GitHub App 安装令牌建仓库。
  ///
  /// 令牌只在服务内部过一遍：模型与远端都拿不到它，只能拿到建好的仓库地址。
  /// 参数先做本地校验（不发请求），再走本机确认，最后才真正建仓。
  Future<String> _createGitHubRepo(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final owner = (args['owner'] as String? ?? '').trim();
    final name = (args['name'] as String? ?? '').trim();
    final privateRepo = args['private'] is bool
        ? args['private'] as bool
        : true;
    final description = (args['description'] as String? ?? '').trim();

    final problem = GitHubRepoService.describeProblem(
      owner: owner,
      name: name,
      description: description,
    );
    if (problem != null) {
      return '错误：$problem';
    }

    final confirmer = context.confirmer ?? _writeConfirmer;
    if (confirmer == null) {
      return '错误：本机未启用远程执行确认，已拒绝创建仓库';
    }
    // 让人在确认框里看到这次会用哪把凭据：个人账号用个人令牌，组织用 App 令牌。
    final credential = await _githubRepos.describeCredential(owner);
    final confirmed = await confirmer(
      BotWriteConfirmation(
        actionLabel: '创建仓库',
        actionId: 'github.repo.create',
        target:
            '$owner/$name（${privateRepo ? '私有' : '公开'}），凭据：$credential'
            '${description.isEmpty ? '' : '，$description'}',
        requesterId: context.requesterId,
        requesterName: context.requesterName.isEmpty
            ? context.requesterId
            : context.requesterName,
        taskId: context.taskId,
        botId: context.botId,
      ),
    );
    if (!confirmed) {
      return '用户拒绝创建仓库';
    }

    try {
      final repo = await _githubRepos.create(
        owner: owner,
        name: name,
        privateRepo: privateRepo,
        description: description,
      );
      return jsonEncode(<String, dynamic>{'ok': true, ...repo.toJson()});
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '远程创建仓库失败：$owner/$name',
        error: error,
        stackTrace: stackTrace,
      );
      return '错误：创建仓库失败：$error';
    }
  }

  Future<String> _deviceInfo(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final info = <String, dynamic>{
      'hostname': Platform.localHostname,
      'platform': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'processorCount': Platform.numberOfProcessors,
    };
    final cpuModel = await _readCpuModel();
    if (cpuModel != null && cpuModel.isNotEmpty) {
      info['cpuModel'] = cpuModel;
    }
    final memory = await _readMemory();
    if (memory != null) {
      info.addAll(memory);
    }
    final disks = await _readDisks();
    if (disks.isNotEmpty) {
      info['disks'] = disks;
    }
    final gpus = await _readGpus();
    if (gpus.isNotEmpty) {
      info['gpus'] = gpus;
    }
    // 执行前提（P0-3）：电源 helper、锁屏状态、活动任务数。
    // macOS helper 在 worker 仓，Flutter 侧先给默认值；worker 仓改好后
    // 会在这里返回真实 helperInstalled / helperPath / screenLocked。
    info['powerRuntime'] = <String, dynamic>{
      'activeTaskCount': _activeTaskCountProvider?.call() ?? 0,
      'helperInstalled': await _probePowerHelper(),
      'helperPath': kMacOsPowerHelperPath,
      'screenLocked': false, // worker 仓改好后由执行器注入真实值。
    };
    return jsonEncode(info);
  }

  Future<bool> _probePowerHelper() async {
    // 先看文件在不在，再看能不能被 sudo -n 调起。
    try {
      if (!File(kMacOsPowerHelperPath).existsSync()) {
        return false;
      }
      final result = await Process.run('sudo', <String>[
        '-n',
        kMacOsPowerHelperPath,
        'status',
      ], runInShell: true).timeout(const Duration(seconds: 5));
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// 本机运行日志尾部；日志路径由 AppLogger 自己解析，不开放任意文件读取。
  Future<String> _tailAppLog(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final rawLines = args['lines'];
    final lines = rawLines is num ? rawLines.round() : 80;
    return jsonEncode(await readAppLogTail(lines: lines));
  }

  /// 显卡型号、驱动与显存。
  ///
  /// Windows 的 `Win32_VideoController.AdapterRAM` 是 32 位字段，显存超过 4 GB
  /// 会截断（实测 RX 6750 XT 报 4 GB，实际 12 GB），所以优先用显示适配器
  /// 注册表里的 `HardwareInformation.qwMemorySize` 兜底。
  Future<List<Map<String, dynamic>>> _readGpus() async {
    try {
      if (Platform.isWindows) {
        final script = <String>[
          r'$controllers = Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue;',
          r"$class = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}';",
          r'$mem = @{};',
          r'Get-ChildItem $class -ErrorAction SilentlyContinue | ForEach-Object {',
          r'  $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue;',
          r"  if ($p.DriverDesc -and $p.'HardwareInformation.qwMemorySize') {",
          r"    $mem[$p.DriverDesc] = [int64]$p.'HardwareInformation.qwMemorySize'",
          r'  }',
          r'};',
          r'$controllers | ForEach-Object {',
          r'  [pscustomobject]@{',
          r'    name = $_.Name;',
          r'    driverVersion = $_.DriverVersion;',
          r'    processor = $_.VideoProcessor;',
          r'    memoryBytes = $(if ($mem.ContainsKey($_.Name)) { $mem[$_.Name] } else { [int64]$_.AdapterRAM })',
          r'  }',
          r'} | ConvertTo-Json -Compress',
        ].join(' ');
        final result = await Process.run('powershell.exe', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          script,
        ]).timeout(const Duration(seconds: 8));
        if (result.exitCode != 0) {
          return const <Map<String, dynamic>>[];
        }
        final text = '${result.stdout}'.trim();
        if (text.isEmpty) {
          return const <Map<String, dynamic>>[];
        }
        final decoded = jsonDecode(text);
        final items = decoded is List ? decoded : <Object?>[decoded];
        final gpus = <Map<String, dynamic>>[];
        for (final item in items) {
          if (item is! Map) {
            continue;
          }
          final name = item['name'];
          if (name is! String || name.trim().isEmpty) {
            continue;
          }
          final memory = (item['memoryBytes'] as num?)?.toInt();
          final driver = item['driverVersion'];
          final processor = item['processor'];
          gpus.add(<String, dynamic>{
            'name': name.trim(),
            if (memory != null && memory > 0) 'memoryBytes': memory,
            if (driver is String && driver.trim().isNotEmpty)
              'driverVersion': driver.trim(),
            if (processor is String && processor.trim().isNotEmpty)
              'processor': processor.trim(),
          });
          if (gpus.length >= 4) {
            break;
          }
        }
        return gpus;
      }
      if (Platform.isMacOS) {
        // system_profiler 的文本输出跨版本差异大，这里只取稳定的两行。
        final result = await Process.run('system_profiler', const <String>[
          'SPDisplaysDataType',
        ]).timeout(const Duration(seconds: 8));
        final gpus = <Map<String, dynamic>>[];
        String? name;
        for (final line in const LineSplitter().convert('${result.stdout}')) {
          final trimmed = line.trim();
          if (trimmed.startsWith('Chipset Model:')) {
            name = trimmed.substring('Chipset Model:'.length).trim();
          } else if (name != null && trimmed.startsWith('VRAM')) {
            final match = RegExp(r'(\d+)\s*(GB|MB)').firstMatch(trimmed);
            if (match != null) {
              final value = int.tryParse(match.group(1) ?? '');
              if (value != null) {
                gpus.add(<String, dynamic>{
                  'name': name,
                  'memoryBytes':
                      value *
                      (match.group(2) == 'GB'
                          ? 1024 * 1024 * 1024
                          : 1024 * 1024),
                });
              }
            }
          }
        }
        if (gpus.isEmpty && name != null) {
          gpus.add(<String, dynamic>{'name': name});
        }
        return gpus;
      }
      if (Platform.isLinux) {
        final result = await Process.run(
          'lspci',
          const <String>[],
        ).timeout(const Duration(seconds: 5));
        final gpus = <Map<String, dynamic>>[];
        for (final line in const LineSplitter().convert('${result.stdout}')) {
          if (!line.contains('VGA compatible controller') &&
              !line.contains('3D controller')) {
            continue;
          }
          final index = line.indexOf(':');
          final name = index >= 0
              ? line.substring(index + 1).trim()
              : line.trim();
          if (name.isEmpty) {
            continue;
          }
          gpus.add(<String, dynamic>{'name': name});
          if (gpus.length >= 4) {
            break;
          }
        }
        return gpus;
      }
    } catch (_) {
      // 显卡信息读不到不影响其他字段。
    }
    return const <Map<String, dynamic>>[];
  }

  /// 当前 GPU 占用与显存使用（字节）；读不到时返回 null。
  ///
  /// Windows 走性能计数器：`GPU Engine(*engtype_3D)` 求和后截断到 100%，
  /// 显存取 `GPU Adapter Memory(*)\Dedicated Usage`。计数器被系统禁用或
  /// 本地化导致取不到时直接跳过，不编造数值。
  Future<Map<String, dynamic>?> _readGpuMetrics() async {
    if (!Platform.isWindows) {
      return null;
    }
    try {
      const script =
          r"$load = (Get-Counter '\GPU Engine(*engtype_3D)\Utilization Percentage' -ErrorAction SilentlyContinue).CounterSamples | Measure-Object CookedValue -Sum; "
          r"$used = (Get-Counter '\GPU Adapter Memory(*)\Dedicated Usage' -ErrorAction SilentlyContinue).CounterSamples | Measure-Object CookedValue -Sum; "
          r"@{ gpuPercent = $(if ($null -eq $load.Sum) { -1 } else { [math]::Round($load.Sum, 1) }); gpuMemoryUsedBytes = $(if ($null -eq $used.Sum) { -1 } else { [int64]$used.Sum }) } | ConvertTo-Json -Compress";
      final result = await Process.run('powershell.exe', <String>[
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
      ]).timeout(const Duration(seconds: 10));
      if (result.exitCode != 0) {
        return null;
      }
      final text = '${result.stdout}'.trim();
      if (text.isEmpty) {
        return null;
      }
      final decoded = jsonDecode(text);
      if (decoded is! Map) {
        return null;
      }
      final info = <String, dynamic>{};
      final percent = _normalizePercent(
        (decoded['gpuPercent'] as num?)?.toDouble(),
      );
      if (percent != null) {
        info['gpuPercent'] = percent;
      }
      final bytes = (decoded['gpuMemoryUsedBytes'] as num?)?.toInt();
      if (bytes != null && bytes > 0) {
        info['gpuMemoryUsedBytes'] = bytes;
      }
      return info.isEmpty ? null : info;
    } catch (_) {
      // GPU 指标属于可选信息。
      return null;
    }
  }

  /// 本机固定磁盘的容量与剩余空间（字节）。
  ///
  /// 只报固定磁盘：U 盘、网络盘、光驱对「这台设备还剩多少空间」没有意义，
  /// 混进来反而会让模型把可移动盘当成数据盘来建议。读不到就返回空列表。
  Future<List<Map<String, dynamic>>> _readDisks() async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('powershell.exe', const <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | '
              r'Select-Object DeviceID,Size,FreeSpace | '
              r'ConvertTo-Json -Compress',
        ]).timeout(const Duration(seconds: 8));
        if (result.exitCode != 0) {
          return const <Map<String, dynamic>>[];
        }
        final text = '${result.stdout}'.trim();
        if (text.isEmpty) {
          return const <Map<String, dynamic>>[];
        }
        final decoded = jsonDecode(text);
        final items = decoded is List ? decoded : <Object?>[decoded];
        final disks = <Map<String, dynamic>>[];
        for (final item in items) {
          if (item is! Map) {
            continue;
          }
          final deviceId = item['DeviceID'];
          final total = (item['Size'] as num?)?.toInt();
          if (deviceId is! String || total == null || total <= 0) {
            continue;
          }
          final free = (item['FreeSpace'] as num?)?.toInt();
          disks.add(<String, dynamic>{
            'mount': '$deviceId\\',
            'totalBytes': total,
            if (free != null && free >= 0) 'freeBytes': free,
          });
          if (disks.length >= 8) {
            break;
          }
        }
        return disks;
      }
      // macOS / Linux 走 df：-k 的单位是 1024 字节，-P 保证一行一个文件系统。
      final result = await Process.run('df', const <String>[
        '-kP',
      ]).timeout(const Duration(seconds: 8));
      if (result.exitCode != 0) {
        return const <Map<String, dynamic>>[];
      }
      final lines = const LineSplitter().convert('${result.stdout}');
      final disks = <Map<String, dynamic>>[];
      for (final line in lines.skip(1)) {
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length < 6) {
          continue;
        }
        final mount = parts.sublist(5).join(' ');
        // 跳过内存盘、系统只读卷等虚拟文件系统，只留真实挂载点。
        if (!mount.startsWith('/') ||
            mount.startsWith('/dev') ||
            mount.startsWith('/proc') ||
            mount.startsWith('/sys')) {
          continue;
        }
        final totalKb = int.tryParse(parts[1]);
        final freeKb = int.tryParse(parts[3]);
        if (totalKb == null || totalKb <= 0) {
          continue;
        }
        disks.add(<String, dynamic>{
          'mount': mount,
          'totalBytes': totalKb * 1024,
          if (freeKb != null && freeKb >= 0) 'freeBytes': freeKb * 1024,
        });
        if (disks.length >= 8) {
          break;
        }
      }
      return disks;
    } catch (_) {
      // 磁盘信息读不到不影响其他字段，交给模型按「未知」处理。
      return const <Map<String, dynamic>>[];
    }
  }

  /// CPU 型号：Windows 读系统环境变量，macOS 走 sysctl，Linux 读 /proc/cpuinfo。
  Future<String?> _readCpuModel() async {
    try {
      if (Platform.isWindows) {
        final identifier = Platform.environment['PROCESSOR_IDENTIFIER']?.trim();
        return identifier == null || identifier.isEmpty ? null : identifier;
      }
      if (Platform.isMacOS) {
        final result = await Process.run('sysctl', const <String>[
          '-n',
          'machdep.cpu.brand_string',
        ]).timeout(const Duration(seconds: 5));
        if (result.exitCode != 0) {
          return null;
        }
        final value = '${result.stdout}'.trim();
        return value.isEmpty ? null : value;
      }
      if (Platform.isLinux) {
        final lines = const LineSplitter().convert(
          await File('/proc/cpuinfo').readAsString(),
        );
        for (final line in lines) {
          if (line.startsWith('model name')) {
            final index = line.indexOf(':');
            if (index >= 0) {
              return line.substring(index + 1).trim();
            }
          }
        }
      }
    } catch (_) {
      // 读不到就当作这项信息不可用，不影响其他字段。
    }
    return null;
  }

  /// 物理内存信息（字节）；拿不到的部分直接省略。
  Future<Map<String, int>?> _readMemory() async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('powershell.exe', const <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'(Get-CimInstance Win32_OperatingSystem | '
              r'Select-Object TotalVisibleMemorySize,FreePhysicalMemory | '
              r'ConvertTo-Json -Compress)',
        ]).timeout(const Duration(seconds: 8));
        if (result.exitCode != 0) {
          return null;
        }
        final text = '${result.stdout}'.trim();
        if (text.isEmpty) {
          return null;
        }
        final decoded = jsonDecode(text);
        if (decoded is! Map) {
          return null;
        }
        // Win32_OperatingSystem 的内存单位是 KB。
        final total = (decoded['TotalVisibleMemorySize'] as num?)?.toInt();
        final free = (decoded['FreePhysicalMemory'] as num?)?.toInt();
        final info = <String, int>{};
        if (total != null && total > 0) {
          info['memoryTotalBytes'] = total * 1024;
        }
        if (free != null && free > 0) {
          info['memoryFreeBytes'] = free * 1024;
        }
        return info.isEmpty ? null : info;
      }
      if (Platform.isMacOS) {
        final result = await Process.run('sysctl', const <String>[
          '-n',
          'hw.memsize',
        ]).timeout(const Duration(seconds: 5));
        final total = int.tryParse('${result.stdout}'.trim());
        if (total == null || total <= 0) {
          return null;
        }
        final info = <String, int>{'memoryTotalBytes': total};
        // vm_stat 的页大小写在表头，空闲页 + 可回收页算作可用内存。
        final stats = await Process.run(
          'vm_stat',
          const <String>[],
        ).timeout(const Duration(seconds: 5));
        final output = '${stats.stdout}';
        final pageSize = int.tryParse(
          RegExp(r'page size of (\d+) bytes').firstMatch(output)?.group(1) ??
              '',
        );
        if (pageSize != null && pageSize > 0) {
          int pages(String label) {
            final match = RegExp('${RegExp.escape(label)}:\\s+(\\d+)')
                .firstMatch(output);
            return int.tryParse(match?.group(1) ?? '') ?? 0;
          }

          final freePages = pages('Pages free') + pages('Pages speculative');
          if (freePages > 0) {
            info['memoryFreeBytes'] = freePages * pageSize;
          }
        }
        return info;
      }
      if (Platform.isLinux) {
        final lines = const LineSplitter().convert(
          await File('/proc/meminfo').readAsString(),
        );
        final info = <String, int>{};
        for (final line in lines) {
          if (line.startsWith('MemTotal:')) {
            info['memoryTotalBytes'] = _parseMeminfoBytes(line) ?? 0;
          } else if (line.startsWith('MemAvailable:')) {
            info['memoryFreeBytes'] = _parseMeminfoBytes(line) ?? 0;
          }
        }
        info.removeWhere((_, value) => value <= 0);
        return info.isEmpty ? null : info;
      }
    } catch (_) {
      // 同 CPU：失败只代表内存信息不可用。
    }
    return null;
  }

  /// `/proc/meminfo` 里每行是「键: 数值 kB」，这里换算成字节。
  static int? _parseMeminfoBytes(String line) {
    final match = RegExp(r'(\d+)').firstMatch(line);
    final kb = match == null ? null : int.tryParse(match.group(1)!);
    return kb == null ? null : kb * 1024;
  }

  Future<String> _systemMetrics(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final info = <String, dynamic>{
      'sampledAt': DateTime.now().toIso8601String(),
    };
    final cpuPercent = await _readCpuPercent();
    if (cpuPercent != null) {
      info['cpuPercent'] = cpuPercent;
    }
    final memory = await _readMemory();
    if (memory != null) {
      info.addAll(memory);
      final total = memory['memoryTotalBytes'];
      final free = memory['memoryFreeBytes'];
      if (total != null && free != null && total > 0) {
        info['memoryUsedBytes'] = total - free;
        info['memoryPercent'] = ((total - free) * 100 / total).clamp(0, 100);
      }
    }
    final gpu = await _readGpuMetrics();
    if (gpu != null) {
      info.addAll(gpu);
    }
    return jsonEncode(info);
  }

  /// 当前 CPU 占用（0~100）；拿不到返回 null。
  Future<double?> _readCpuPercent() async {
    try {
      if (Platform.isWindows) {
        final result = await Process.run('powershell.exe', const <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'$load = (Get-CimInstance Win32_Processor | '
              r'Measure-Object -Property LoadPercentage -Average).Average; '
              r'if ($null -eq $load) { -1 } else { [math]::Round($load, 1) }',
        ]).timeout(const Duration(seconds: 8));
        if (result.exitCode != 0) {
          return null;
        }
        return _normalizePercent(double.tryParse('${result.stdout}'.trim()));
      }
      if (Platform.isMacOS) {
        final result = await Process.run('top', const <String>[
          '-l',
          '1',
          '-n',
          '0',
        ]).timeout(const Duration(seconds: 8));
        final match = RegExp(
          r'CPU usage:\s*[\d.]+%\s*user,\s*[\d.]+%\s*sys,\s*([\d.]+)%\s*idle',
        ).firstMatch('${result.stdout}');
        final idle = double.tryParse(match?.group(1) ?? '');
        return idle == null ? null : _normalizePercent(100 - idle);
      }
      if (Platform.isLinux) {
        final first = await _readProcStat();
        if (first == null) {
          return null;
        }
        // /proc/stat 是累计值，间隔一小段时间再读一次才有占比。
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final second = await _readProcStat();
        if (second == null) {
          return null;
        }
        final total = second.total - first.total;
        final idle = second.idle - first.idle;
        if (total <= 0) {
          return null;
        }
        return _normalizePercent((total - idle) * 100 / total);
      }
    } catch (_) {
      // 实时指标允许部分缺失。
    }
    return null;
  }

  static double? _normalizePercent(double? value) {
    if (value == null || value.isNaN || value.isInfinite) {
      return null;
    }
    if (value < 0) {
      return null;
    }
    return value > 100 ? 100 : value;
  }

  /// 读取 `/proc/stat` 第一行：total 是全部时间片，idle 是空闲时间片。
  static Future<({int total, int idle})?> _readProcStat() async {
    try {
      final line = (await File('/proc/stat').readAsLines()).first;
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 5 || parts.first != 'cpu') {
        return null;
      }
      final values = <int>[];
      for (final part in parts.skip(1)) {
        final value = int.tryParse(part);
        if (value == null) {
          break;
        }
        values.add(value);
      }
      if (values.length < 4) {
        return null;
      }
      final total = values.fold<int>(0, (sum, value) => sum + value);
      final idle = values[3] + (values.length > 4 ? values[4] : 0);
      return (total: total, idle: idle);
    } catch (_) {
      return null;
    }
  }

  Future<String> _diaryRead(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final fromKey = _requireDateKey(args['from'], field: 'from');
    final toKey = _requireDateKey(args['to'], field: 'to');
    if (fromKey == null || toKey == null) {
      return '错误：from / to 必须是 YYYY-MM-DD';
    }
    final from = DateTime.parse(fromKey);
    final to = DateTime.parse(toKey);
    if (to.isBefore(from)) {
      return '错误：to 不能早于 from';
    }
    if (to.difference(from).inDays + 1 > 31) {
      return '错误：一次最多读取 31 天，请分段读取';
    }
    final days = <Map<String, dynamic>>[];
    var usedChars = 0;
    var truncated = false;
    for (
      var day = from;
      !day.isAfter(to);
      day = DateTime(day.year, day.month, day.day + 1)
    ) {
      final dateKey = _formatDateKey(day);
      final content = await _diaryRepository.contentFor(dateKey);
      if (content.isEmpty) {
        continue;
      }
      final limited = content.length > 20000
          ? content.substring(0, 20000)
          : content;
      if (limited.length != content.length) {
        truncated = true;
      }
      if (usedChars + limited.length > 100000) {
        truncated = true;
        break;
      }
      usedChars += limited.length;
      days.add(<String, dynamic>{'date': dateKey, 'content': limited});
    }
    return jsonEncode(<String, dynamic>{
      'from': fromKey,
      'to': toKey,
      'days': days,
      'truncated': truncated,
    });
  }

  static String? _requireDateKey(Object? value, {required String field}) {
    if (value is! String) {
      return null;
    }
    final text = value.trim();
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text) ||
        DateTime.tryParse(text) == null) {
      return null;
    }
    return text;
  }

  static String _formatDateKey(DateTime day) {
    return '${day.year.toString().padLeft(4, '0')}-'
        '${day.month.toString().padLeft(2, '0')}-'
        '${day.day.toString().padLeft(2, '0')}';
  }

  Future<String> _tasksList(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final rawLimit = args['limit'];
    var limit = 20;
    if (rawLimit is num) {
      limit = rawLimit.round().clamp(1, 50);
    }
    final scope = TaskScope.fromId(args['scope']);
    // 保持旧行为：首刷前先确保任务中心加载完成，避免空列表误判。
    await _taskCenter.load();
    final snapshot = await _taskRegistry.snapshot(scope: scope, limit: limit);
    return jsonEncode(snapshot.toJson());
  }

  Future<String> _deviceRuntimeStatus(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final status = _taskRegistry.runtimeStatus().toJson();
    // 电源权限就绪度：主力端据此在下发 system.power 前就知道目标端是否具备
    // 免 TCC 的关机能力，避免「下发→失败」的往返。只读探测，不执行任何动作。
    final powerState = await _power.probePowerPermission();
    status['power'] = <String, Object?>{
      'state': powerState.code,
      'helperPath': kMacOsPowerHelperPath,
      'ready': powerState == MacOsPowerPermissionState.ready,
    };
    return jsonEncode(status);
  }

  static String _shorten(String text, {int maxLength = 300}) {
    return text.length <= maxLength ? text : '${text.substring(0, maxLength)}…';
  }

  Future<String> _systemProcesses(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final rawLimit = args['limit'];
    var limit = 15;
    if (rawLimit is num) {
      limit = rawLimit.round().clamp(1, 50);
    }
    final sort = (args['sort'] as String? ?? '').trim().toLowerCase();
    final snapshot = await _readProcesses(
      limit: limit,
      sortByCpu: sort == 'cpu',
    );
    return jsonEncode(snapshot);
  }

  /// 进程快照：只取名称、PID、内存与 CPU，不读命令行，避免把密钥参数带出去。
  Future<Map<String, dynamic>> _readProcesses({
    required int limit,
    required bool sortByCpu,
  }) async {
    try {
      if (Platform.isWindows) {
        final script = <String>[
          r'$all = Get-Process -ErrorAction SilentlyContinue;',
          r'$top = $all | Sort-Object -Property ' +
              (sortByCpu ? 'CPU' : 'WorkingSet64') +
              r' -Descending |',
          'Select-Object -First $limit ProcessName,Id,WorkingSet64,CPU;',
          r'@{ total = $all.Count; processes = @($top) } | ConvertTo-Json -Compress -Depth 4',
        ].join(' ');
        final result = await Process.run('powershell.exe', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          script,
        ]).timeout(const Duration(seconds: 10));
        if (result.exitCode != 0) {
          return const <String, dynamic>{'total': 0, 'processes': <Object?>[]};
        }
        final text = '${result.stdout}'.trim();
        if (text.isEmpty) {
          return const <String, dynamic>{'total': 0, 'processes': <Object?>[]};
        }
        final decoded = jsonDecode(text);
        final map = decoded is Map ? decoded : const <String, dynamic>{};
        final raw = map['processes'];
        final items = raw is List
            ? raw
            : (raw is Map ? <Object?>[raw] : const <Object?>[]);
        final processes = <Map<String, dynamic>>[];
        for (final item in items) {
          if (item is! Map) {
            continue;
          }
          final name = item['ProcessName'];
          if (name is! String || name.trim().isEmpty) {
            continue;
          }
          final pid = (item['Id'] as num?)?.toInt();
          final memory = (item['WorkingSet64'] as num?)?.toInt();
          final cpuSeconds = (item['CPU'] as num?)?.toDouble();
          processes.add(<String, dynamic>{
            'name': name.trim(),
            'pid': ?pid,
            if (memory != null && memory > 0) 'memoryBytes': memory,
            if (cpuSeconds != null && cpuSeconds >= 0)
              'cpuSeconds': double.parse(cpuSeconds.toStringAsFixed(1)),
          });
        }
        return <String, dynamic>{
          'total': (map['total'] as num?)?.toInt() ?? processes.length,
          'processes': processes,
        };
      }
      // macOS / Linux 统一走 ps，排序在 Dart 侧做，避免依赖各平台的 sort 参数。
      final result = await Process.run('ps', const <String>[
        '-Ao',
        'pid=,comm=,%cpu=,rss=',
      ]).timeout(const Duration(seconds: 8));
      final entries = <Map<String, dynamic>>[];
      final pattern = RegExp(r'^(\d+)\s+(.+?)\s+([\d.]+)\s+(\d+)$');
      for (final line in const LineSplitter().convert('${result.stdout}')) {
        final match = pattern.firstMatch(line.trim());
        if (match == null) {
          continue;
        }
        final pid = int.tryParse(match.group(1)!);
        final name = match.group(2)!.trim();
        final cpuPercent = double.tryParse(match.group(3)!);
        final rssKb = int.tryParse(match.group(4)!);
        if (name.isEmpty) {
          continue;
        }
        entries.add(<String, dynamic>{
          'name': name,
          'pid': ?pid,
          if (rssKb != null && rssKb > 0) 'memoryBytes': rssKb * 1024,
          if (cpuPercent != null && cpuPercent >= 0) 'cpuPercent': cpuPercent,
        });
      }
      double sortValue(Map<String, dynamic> entry) {
        final value = sortByCpu ? entry['cpuPercent'] : entry['memoryBytes'];
        return value is num ? value.toDouble() : 0;
      }

      entries.sort((a, b) => sortValue(b).compareTo(sortValue(a)));
      return <String, dynamic>{
        'total': entries.length,
        'processes': entries.take(limit).toList(),
      };
    } catch (_) {
      return const <String, dynamic>{
        'total': 0,
        'processes': <Object?>[],
        'note': '读取进程列表失败',
      };
    }
  }

  Future<String> _networkInfo(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final interfaces = <Map<String, dynamic>>[];
    try {
      final list = await NetworkInterface.list(
        includeLoopback: false,
        includeLinkLocal: false,
      );
      for (final interface in list) {
        final addresses = <String>[
          for (final address in interface.addresses.take(8))
            if (!address.isLoopback) address.address,
        ];
        if (addresses.isEmpty) {
          continue;
        }
        interfaces.add(<String, dynamic>{
          'name': interface.name,
          'addresses': addresses,
        });
        if (interfaces.length >= 8) {
          break;
        }
      }
    } catch (_) {
      // 网卡枚举失败时下面仍会返回主机名与说明。
    }
    String? gateway;
    final dns = <String>[];
    if (Platform.isWindows) {
      try {
        const script =
            r"$gw = (Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1 -ExpandProperty NextHop); "
            r"$dns = @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { $_.ServerAddresses } | Where-Object { $_ } | Select-Object -Unique); "
            r'@{ gateway = $gw; dns = $dns } | ConvertTo-Json -Compress';
        final result = await Process.run('powershell.exe', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          script,
        ]).timeout(const Duration(seconds: 8));
        final text = '${result.stdout}'.trim();
        if (text.isNotEmpty) {
          final decoded = jsonDecode(text);
          if (decoded is Map) {
            final rawGateway = decoded['gateway'];
            if (rawGateway is String && rawGateway.trim().isNotEmpty) {
              gateway = rawGateway.trim();
            }
            final rawDns = decoded['dns'];
            if (rawDns is List) {
              for (final item in rawDns) {
                if (item is String && item.trim().isNotEmpty) {
                  dns.add(item.trim());
                }
              }
            } else if (rawDns is String && rawDns.trim().isNotEmpty) {
              dns.add(rawDns.trim());
            }
          }
        }
      } catch (_) {
        // 网关/DNS 属于补充信息，失败不影响网卡地址。
      }
    }
    return jsonEncode(<String, dynamic>{
      'hostname': Platform.localHostname,
      'platform': Platform.operatingSystem,
      'interfaces': interfaces,
      'gateway': ?gateway,
      if (dns.isNotEmpty) 'dns': dns,
      'note': '仅本机网卡与路由信息，不发起公网探测或端口扫描',
    });
  }

  Future<String> _systemSoftware(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final query = (args['query'] as String? ?? '').trim().toLowerCase();
    final rawLimit = args['limit'];
    var limit = 50;
    if (rawLimit is num) {
      limit = rawLimit.round().clamp(1, 200);
    }
    final all = await _readInstalledSoftware();
    final filtered = query.isEmpty
        ? all
        : <Map<String, dynamic>>[
            for (final item in all)
              if ('${item['name']} ${item['publisher'] ?? ''}'
                  .toLowerCase()
                  .contains(query))
                item,
          ];
    final items = filtered.take(limit).toList();
    return jsonEncode(<String, dynamic>{
      'installedTotal': all.length,
      'matched': filtered.length,
      'truncated': filtered.length > items.length,
      'items': items,
      if (all.isEmpty) 'note': '本机未读取到已安装软件列表',
    });
  }

  /// 已安装软件清单（名称 / 版本 / 发布者），按名称排序。
  Future<List<Map<String, dynamic>>> _readInstalledSoftware() async {
    try {
      if (Platform.isWindows) {
        const script =
            r"$paths = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*','HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'); "
            r'Get-ItemProperty $paths -ErrorAction SilentlyContinue | '
            r'Where-Object { $_.DisplayName } | '
            r'Select-Object DisplayName,DisplayVersion,Publisher | '
            r'Sort-Object DisplayName | ConvertTo-Json -Compress -Depth 3';
        final result = await Process.run('powershell.exe', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          script,
        ]).timeout(const Duration(seconds: 12));
        if (result.exitCode != 0) {
          return const <Map<String, dynamic>>[];
        }
        final text = '${result.stdout}'.trim();
        if (text.isEmpty) {
          return const <Map<String, dynamic>>[];
        }
        final decoded = jsonDecode(text);
        final items = decoded is List ? decoded : <Object?>[decoded];
        final apps = <Map<String, dynamic>>[];
        for (final item in items) {
          if (item is! Map) {
            continue;
          }
          final name = item['DisplayName'];
          if (name is! String || name.trim().isEmpty) {
            continue;
          }
          final version = item['DisplayVersion'];
          final publisher = item['Publisher'];
          apps.add(<String, dynamic>{
            'name': name.trim(),
            if (version is String && version.trim().isNotEmpty)
              'version': version.trim(),
            if (publisher is String && publisher.trim().isNotEmpty)
              'publisher': publisher.trim(),
          });
        }
        return apps;
      }
      if (Platform.isMacOS) {
        final directory = Directory('/Applications');
        if (!await directory.exists()) {
          return const <Map<String, dynamic>>[];
        }
        final apps = <Map<String, dynamic>>[];
        await for (final entity in directory.list(followLinks: false)) {
          final name = p.basename(entity.path);
          if (name.endsWith('.app')) {
            apps.add(<String, dynamic>{
              'name': name.substring(0, name.length - 4),
            });
          }
        }
        apps.sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
        return apps;
      }
      if (Platform.isLinux) {
        final result = await Process.run('dpkg-query', const <String>[
          '-W',
          r'-f=${Package}\t${Version}\n',
        ]).timeout(const Duration(seconds: 10));
        final apps = <Map<String, dynamic>>[];
        for (final line in const LineSplitter().convert('${result.stdout}')) {
          final parts = line.split('\t');
          if (parts.isEmpty || parts.first.trim().isEmpty) {
            continue;
          }
          apps.add(<String, dynamic>{
            'name': parts.first.trim(),
            if (parts.length > 1 && parts[1].trim().isNotEmpty)
              'version': parts[1].trim(),
          });
        }
        apps.sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
        return apps;
      }
    } catch (_) {
      // 读不到就返回空列表，由调用方在 note 里说明。
    }
    return const <Map<String, dynamic>>[];
  }

  Future<String> _notify(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final message = (args['message'] as String? ?? '').trim();
    if (message.isEmpty) {
      return '错误：通知内容不能为空';
    }
    _notifier(message);
    return jsonEncode(<String, dynamic>{'ok': true, 'message': message});
  }

  Future<String> _createVaultEntry(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final result = await _satelliteWriterFor(context).execute(
      capabilityId: kVaultEntryCreateCapability,
      args: args,
      requesterTerminalId: context.requesterId,
      requesterName: context.requesterName,
      transport: 'delegated',
    );
    return result.toJsonText();
  }

  Future<String> _importLibrary(
    Map<String, dynamic> args,
    _BotActionContext context,
  ) async {
    final result = await _satelliteWriterFor(context).execute(
      capabilityId: kLibraryImportCapability,
      args: args,
      requesterTerminalId: context.requesterId,
      requesterName: context.requesterName,
      transport: 'delegated',
    );
    return result.toJsonText();
  }

  /// 每次调用构造一个带当前确认上下文的作用域实例；依赖仍复用既有仓库。
  SatelliteDataWriteService _satelliteWriterFor(_BotActionContext context) {
    return SatelliteDataWriteService(
      dataDirectory: dataDirectory,
      vaultRepositoryProvider: () => VaultCredentialScope.instance.repository,
      libraryServiceProvider: () => LibraryService.sharedFor(dataDirectory),
      enabledCheck: _isEnabled,
      confirmer: (confirmation) async {
        final confirmer = context.confirmer ?? _writeConfirmer;
        if (confirmer == null) {
          return false;
        }
        return confirmer(
          BotWriteConfirmation(
            actionLabel: confirmation.actionLabel,
            actionId: confirmation.capabilityId,
            target: confirmation.target,
            requesterId: confirmation.requesterTerminalId,
            requesterName: confirmation.requesterName.isEmpty
                ? confirmation.requesterTerminalId
                : confirmation.requesterName,
            taskId: context.taskId,
            botId: context.botId,
            topicId: context.topicId,
          ),
        );
      },
    );
  }
}

/// 远程写操作的持久审计器。
///
/// 追加 `<数据目录>/chat/device_action_audit.jsonl`，超过 1 MiB 轮转一份历史文件。
/// 所有写动作（`system.power` / `app.invoke` / `runtime.run` / `vault.credential.read`
/// 等）在返回前必须经过这里：审计记录本身不决定 ok/fail，但 `ok:true` 必须在审计里
/// 能找到对应 entry。见 [doc/architecture.md §远程动作回执硬规则]。
class BotActionAuditor {
  BotActionAuditor._();
  static final BotActionAuditor instance = BotActionAuditor._();

  static const int _maxBytes = 1024 * 1024;

  Future<void> write({
    required Directory dataDirectory,
    required String actionId,
    required String action,
    Map<String, dynamic>? args,
    required bool ok,
    required String code,
    required String message,
    String? command,
    required String requesterId,
    String? requesterName,
  }) async {
    try {
      final directory = Directory(p.join(dataDirectory.path, 'chat'));
      await directory.create(recursive: true);
      final file = File(p.join(directory.path, 'device_action_audit.jsonl'));
      if (await file.exists() && await file.length() > _maxBytes) {
        await file.rename(
          p.join(directory.path, 'device_action_audit.previous.jsonl'),
        );
      }
      final line = jsonEncode(<String, dynamic>{
        'at': DateTime.now().toIso8601String(),
        'actionId': actionId,
        'action': action,
        if (args != null && args.isNotEmpty) 'args': args,
        'ok': ok,
        if (code.isNotEmpty) 'code': code,
        'message': message,
        if (command != null && command.isNotEmpty) 'command': command,
        'requesterId': requesterId,
        if (requesterName != null && requesterName.isNotEmpty)
          'requesterName': requesterName,
      });
      await file.writeAsString('$line\n', mode: FileMode.append, flush: true);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '写远程动作审计失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}

/// 一次工具调用的上下文：动作实现只读触发者信息与本次允许的能力集合，
/// 不直接依赖聊天服务。
class _BotActionContext {
  const _BotActionContext({
    required this.requesterId,
    required this.requesterName,
    required this.allowedCapabilities,
    this.taskId = '',
    this.botId = '',
    this.topicId = '',
    this.sessionId = '',
    this.confirmer,
    this.workingDirectory = '',
    this.onPhase,
    this.isCanceled,
  });

  final String requesterId;
  final String requesterName;

  /// 本次远程任务 id / 机器人 id；写操作确认卡片回传服务端时用于校验归属。
  final String taskId;
  final String botId;

  /// 任务所属会话；远程应用会话据此做「本任务限时免确认」。
  final String topicId;

  /// 要续接的应用会话 id；空串表示新会话。
  final String sessionId;

  /// 主题绑定项目在本机的目录；只由执行端解析，模型参数里没有路径。
  final String workingDirectory;

  /// 行式进度上报（§6.1）；只有流式动作（如 OpenCode 远程会话）会消费。
  final AppInvokePhaseSink? onPhase;

  /// 取消探针：执行端收到 `bot_task_cancel` 后返回 true，能力终止在途进程。
  final AppInvokeCancelProbe? isCanceled;

  /// 覆盖机器人默认写操作确认通道；远程代理传入「发聊天确认卡片」的实现。
  final BotWriteConfirmer? confirmer;

  /// 本次 bot 声明的能力白名单；脚本沙箱据此过滤可调用的只读动作。
  final Set<String> allowedCapabilities;
}

/// 桌面三平台：仓库内其余能力执行器都面向 Windows / macOS / Linux。
const List<String> _desktopPlatforms = <String>['linux', 'macos', 'windows'];

List<String> _sortedPlatforms(Iterable<String> values) =>
    values.toSet().toList()..sort();

/// 与 daemon 共用同一份 spec 的动作：说明 / 参数 / 写标记都来自
/// `capability_core`，两端的设备能力清单不会再各写一份。
///
/// `notify` 是已知例外：同名 id 在 daemon 是系统通知、在这里是应用内通知，
/// 语义不同，暂不共用（见 doc/capability-module-plan.md P5）。
_BotAction _sharedAction(
  String id, {
  required Future<String> Function(
    Map<String, dynamic> args,
    _BotActionContext context,
  )
  execute,
  bool scriptable = true,
}) {
  final spec = sharedCapabilitySpec(id);
  if (spec == null) {
    throw StateError('缺少共享能力定义：$id');
  }
  return _BotAction(
    id: spec.id,
    toolName: spec.toolName,
    description: spec.description,
    parameters: spec.parameters,
    write: spec.write,
    scriptable: scriptable,
    platforms: _sortedPlatforms(spec.platforms),
    execute: execute,
  );
}

class _BotAction {
  const _BotAction({
    required this.id,
    required this.toolName,
    required this.description,
    required this.parameters,
    required this.execute,
    this.descriptionBuilder,
    this.parametersBuilder,
    this.write = false,
    this.scriptable = true,
    this.subActions,
    this.specExtrasBuilder,
    this.platforms = _desktopPlatforms,
  });

  final String id;
  final String toolName;

  final String description;
  final Map<String, dynamic> parameters;

  /// 动态说明与参数：可启动程序清单会变，工具 Schema 必须按上报那一刻生成。
  final String Function()? descriptionBuilder;
  final Map<String, dynamic> Function()? parametersBuilder;

  String get resolvedDescription => descriptionBuilder?.call() ?? description;

  Map<String, dynamic> get resolvedParameters =>
      parametersBuilder?.call() ?? parameters;

  /// 元动作下面的子动作清单（id / 说明 / 参数 Schema），惰性求值：插件动作
  /// 依赖当前终端角色与平台，必须取上报那一刻的可用集合。
  final List<Map<String, dynamic>> Function()? subActions;

  /// 额外随 spec 上报的协议字段（例如 `app.invoke` 的应用投影 extras）。
  final Map<String, dynamic> Function()? specExtrasBuilder;

  /// 支持的终端平台 id；空列表表示不限制平台。
  final List<String> platforms;

  /// 是否会改动本机状态。写操作必须经过本机确认，且离线时不排队。
  final bool write;

  /// 是否允许被只读脚本沙箱通过 `app.call` 调用；通知、写操作和脚本自身为 false。
  final bool scriptable;

  final Future<String> Function(
    Map<String, dynamic> args,
    _BotActionContext context,
  )
  execute;
}

class _CapabilityTool implements BotTool {
  const _CapabilityTool(
    this.action, {
    this.requesterId = '',
    this.requesterName = '',
    this.taskId = '',
    this.botId = '',
    this.confirmer,
    this.allowedCapabilities = const <String>{},
    this.onPhase,
    this.isCanceled,
    this.isEnabled,
  });

  final _BotAction action;
  final String requesterId;
  final String requesterName;
  final String taskId;
  final String botId;
  final BotWriteConfirmer? confirmer;
  final Set<String> allowedCapabilities;
  final AppInvokePhaseSink? onPhase;
  final AppInvokeCancelProbe? isCanceled;

  /// 执行时的开关快照；null 表示调用方没有接开关（只在测试或内部使用）。
  final bool Function()? isEnabled;

  @override
  String get name => action.toolName;

  @override
  String get description => action.resolvedDescription;

  @override
  Map<String, dynamic> get parameters => action.resolvedParameters;

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) {
    final check = isEnabled;
    if (check != null && !check()) {
      return Future<String>.value('错误：这项能力已在本机关闭');
    }
    return action.execute(
      args,
      _BotActionContext(
        requesterId: requesterId,
        requesterName: requesterName,
        taskId: taskId,
        botId: botId,
        confirmer: confirmer,
        allowedCapabilities: allowedCapabilities,
        onPhase: onPhase,
        isCanceled: isCanceled,
      ),
    );
  }
}
