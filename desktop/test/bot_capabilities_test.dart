import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/data/automation_task_storage_store.dart';
import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_app_kit/models/project_record.dart';
import 'package:lgroup_app_kit/models/task_record.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';
import 'package:lgroup_app_kit/services/automation/automation_engine.dart';
import 'package:lgroup_app_kit/services/automation/task_runner.dart';
import 'package:lgroup_app_kit/services/apps/app_invocation_service.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:lgroup_app_kit/services/automation/task_scheduler.dart';
import 'package:lgroup_app_kit/services/backup/backup_service.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_catalog.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_settings.dart';
import 'package:lgroup_app_kit/services/chat/bot_capabilities.dart';
import 'package:lgroup_app_kit/services/chat/bot_write_policy.dart';
import 'package:lgroup_platform_core/platform_core.dart';
import 'package:lgroup_capability_core/capability_core.dart';
import 'package:lgroup_app_kit/services/chat/chat_bot_runner.dart';
import 'package:lgroup_app_kit/services/device_task_registry.dart';
import 'package:lgroup_app_kit/services/chat/chat_service.dart';
import 'package:lgroup_app_kit/services/chat/launch_targets.dart';
import 'package:lgroup_app_kit/services/chat/system_power.dart';
import 'package:lgroup_app_kit/services/chat/system_url_open.dart';
import 'package:lgroup_app_kit/services/github_app_token_service.dart';
import 'package:lgroup_app_kit/services/github_repo_service.dart';
import 'package:lgroup_app_kit/services/vault/vault_credential_scope.dart';
import 'package:lgroup_app_kit/modules/task/records/task_center_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/github_app_test_key.dart';
import 'support/app_catalog_fixture.dart';

void main() {
  late Directory dataDirectory;
  late ChatService service;
  late List<String> notifications;
  late TaskCenterService taskCenter;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_caps_');
    service = ChatService(role: 'chat');
    notifications = <String>[];
    taskCenter = TaskCenterService(storageDirectory: dataDirectory);
    await taskCenter.load();
  });

  tearDown(() async {
    service.dispose();
    await taskCenter.idle;
    await dataDirectory.delete(recursive: true);
  });

  BotCapabilities build({
    BackupService? Function()? backup,
    AutomationTaskScheduler? scheduler,
    BotWriteConfirmer? writeConfirmer,
    BotCapabilitySettings? settings,
    DiaryReminderService? reminders,
    AppInvocationService? appInvocation,
    AppRegistry? appRegistry,
    DeviceTaskRegistry? registry,
    GitHubRepoService? githubRepos,
    SystemPowerController? powerController,
    LaunchTargetStore? launchTargets,
    SystemUrlOpener? urlOpener,
    AppLaunchRunner? appLauncher,
    Iterable<ManagedApp> Function()? appCatalogProvider,
  }) => BotCapabilities(
    dataDirectory: dataDirectory,
    backupServiceProvider: backup,
    automationScheduler: scheduler,
    writeConfirmer: writeConfirmer,
    capabilitySettings: settings,
    reminderService: reminders,
    taskRegistry: registry ?? DeviceTaskRegistry(taskCenter: taskCenter),
    appInvocation: appInvocation,
    appRegistry: appRegistry,
    appCatalogProvider: appCatalogProvider ?? (() => testCatalog()),
    githubRepos: githubRepos,
    powerController: powerController,
    launchTargets: launchTargets,
    urlOpener: urlOpener,
    appLauncher: appLauncher,
    notifier: notifications.add,
  );

  /// 假的应用调用服务：不扫描磁盘、不启动真进程，可记录传给进程的 argv。
  AppInvocationService invocationService({
    ProcessInvoker? invoker,
    ExecutableResolver? resolver,
  }) => AppInvocationService(
    AppManagerService(dataDirectory),
    catalogProvider: () => testCatalog(),
    invoker:
        invoker ??
        (
          executable,
          arguments, {
          timeout = const Duration(seconds: 120),
          workingDirectory,
        }) async => ProcessResult(0, 0, '', ''),
    resolver: resolver ?? ((app, {configuredPath}) async => '/fake/${app.id}'),
    probe: (app) async => const AppInstallStatus(installed: true),
  );

  Future<BotCapabilitySettings> appInvokeEnabled() async {
    final settings = BotCapabilitySettings();
    await settings.setEnabled('app.invoke', true);
    return settings;
  }

  ChatBotDef appInvokeBot() => const ChatBotDef(
    id: 'bot_win',
    name: 'Win助手',
    type: ChatBotType.remote,
    ownerTerminalId: 'term_win',
    capabilities: ['app.invoke'],
  );

  Future<BotCapabilitySettings> appOpenEnabled() async {
    final settings = BotCapabilitySettings();
    await settings.setEnabled('app.open', true);
    return settings;
  }

  ChatBotDef appOpenBot() => const ChatBotDef(
    id: 'bot_win',
    name: 'Win助手',
    type: ChatBotType.remote,
    ownerTerminalId: 'term_win',
    capabilities: ['app.open'],
  );

  Future<DiaryReminderService> reminderService() async {
    final directory = Directory(p.join(dataDirectory.path, 'diary'));
    await directory.create(recursive: true);
    final reminders = DiaryReminderService(
      directory: directory,
      checkInterval: const Duration(hours: 1),
      taskCenter: TaskCenterService(storageDirectory: dataDirectory),
    );
    addTearDown(() async {
      await reminders.close();
      reminders.dispose();
    });
    await reminders.initialize();
    return reminders;
  }

  /// 建一个只含一条已保存任务的调度器；执行器走真实 runner，验证任务中心落库。
  Future<AutomationTaskScheduler> automationScheduler({
    String resultText = '库存 3',
  }) async {
    final scheduler = AutomationTaskScheduler(
      store: AutomationTaskStore(rootDirectory: dataDirectory),
      executor: AutomationTaskRunner(
        taskCenter: taskCenter,
        storageStore: AutomationTaskStorageStore(rootDirectory: dataDirectory),
        engineFactory: (_) =>
            _FakeEngine(AutomationRunResult(text: resultText)),
      ).run,
    );
    addTearDown(scheduler.dispose);
    await scheduler.upsertTask(
      AutomationTask(
        id: 'check_stock',
        name: '检测库存',
        script: 'return 1;',
        enabled: false,
      ),
    );
    return scheduler;
  }

  ChatBotDef automationBot() => const ChatBotDef(
    id: 'bot_mac',
    name: 'Mac助手',
    type: ChatBotType.remote,
    ownerTerminalId: 'term_mac',
    capabilities: ['automation.run'],
  );

  test('只暴露 bot 声明且已实现的能力，顺序一致并去重', () {
    final capabilities = build();
    final bot = ChatBotDef(
      id: 'bot_mac',
      name: 'Mac助手',
      type: ChatBotType.remote,
      ownerTerminalId: 'term_mac',
      capabilities: const [
        'notify',
        'project.list',
        'notify',
        'unknown.capability',
      ],
    );

    final tools = capabilities.toolsFor(bot);

    expect(tools.map((tool) => tool.name), ['notify', 'project_list']);
    expect(tools.every((tool) => tool.parameters['type'] == 'object'), isTrue);
  });

  test('project.list 返回本机最近工程，不泄漏能力状态', () async {
    final project = p.join(dataDirectory.path, 'demo');
    await File(p.join(dataDirectory.path, 'recent_projects.json'))
        .writeAsString(
          jsonEncode([
            ProjectRecord(
              path: project,
              name: 'demo',
              lastOpenedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
              group: '工作',
              alias: '演示工程',
            ).toJson(),
          ]),
        );

    final tool = build()
        .toolsFor(
          const ChatBotDef(id: 'b', name: 'B', capabilities: ['project.list']),
        )
        .single;

    final decoded = jsonDecode(await tool.execute(const {}, service)) as Map;

    expect(decoded['projects'], hasLength(1));
    final first = (decoded['projects'] as List).single as Map;
    expect(first['name'], '演示工程');
    expect(first['path'], project);
    expect(first['group'], '工作');
  });

  test('notify 调用本机通知并拒绝空内容', () async {
    final tool = build()
        .toolsFor(
          const ChatBotDef(id: 'b', name: 'B', capabilities: ['notify']),
        )
        .single;

    final ok = jsonDecode(
      await tool.execute({'message': '任务已在目标设备执行'}, service),
    ) as Map;
    expect(ok['ok'], isTrue);
    expect(notifications, ['任务已在目标设备执行']);

    expect(await tool.execute({'message': '   '}, service), startsWith('错误'));
    expect(notifications, hasLength(1));
  });

  test('backup.status 在保险箱未解锁时返回 available=false', () async {
    final tool = build()
        .toolsFor(
          const ChatBotDef(id: 'b', name: 'B', capabilities: ['backup.status']),
        )
        .single;

    final decoded = jsonDecode(await tool.execute(const {}, service)) as Map;

    expect(decoded['available'], isFalse);
    expect(decoded['note'], isNotEmpty);
  });

  test('git.status 缺少工程参数时直接报错，不碰本机 Git', () async {
    final tool = build()
        .toolsFor(
          const ChatBotDef(id: 'b', name: 'B', capabilities: ['git.status']),
        )
        .single;

    expect(await tool.execute(const {}, service), startsWith('错误'));
  });

  test('device_info 真的读到本机主机名与操作系统', () async {
    final tool = build()
        .toolsFor(
          const ChatBotDef(id: 'b', name: 'B', capabilities: ['device.info']),
        )
        .single;

    final decoded = jsonDecode(
      await tool.execute(const <String, dynamic>{}, service),
    ) as Map<String, dynamic>;
    expect('${decoded['hostname']}'.trim(), isNotEmpty);
    expect(decoded['platform'], Platform.operatingSystem);
    expect(decoded['processorCount'], isA<int>());
    // 内存与磁盘依赖系统命令，拿不到时字段缺省，但不能是错误字符串。
    if (decoded.containsKey('disks')) {
      expect(decoded['disks'], isA<List<dynamic>>());
    }
    // 显卡：能读到就必须有型号；读不到时字段缺省。
    if (decoded.containsKey('gpus')) {
      final gpus = decoded['gpus'] as List<dynamic>;
      expect(gpus, isNotEmpty);
      expect('${(gpus.first as Map)['name']}'.trim(), isNotEmpty);
    }
  });

  test('logs.tail 只读返回本机日志尾部结构', () async {
    final tool = build()
        .toolsFor(
          const ChatBotDef(id: 'b', name: 'B', capabilities: ['logs.tail']),
        )
        .single;

    final decoded = jsonDecode(
      await tool.execute(const <String, dynamic>{'lines': 20}, service),
    ) as Map<String, dynamic>;
    expect(decoded['ok'], isA<bool>());
    if (decoded['ok'] == true) {
      expect(decoded['file'], isA<String>());
      expect(decoded['lines'], isA<List<dynamic>>());
    } else {
      expect(decoded['reason'], isA<String>());
    }
  });

  test('能力目录覆盖所有已注册动作，隐私能力默认关闭', () {
    final capabilities = build();
    final catalogIds = <String>{
      for (final info in kBotCapabilityCatalog) info.id,
    };
    final disabledByDefault = <String>{
      for (final info in kBotCapabilityCatalog)
        if (!info.enabledByDefault) info.id,
    };

    // 注册表里的每个动作都要在目录里，否则界面上没法开关它。
    expect(
      capabilities.actionIds.toSet(),
      catalogIds
          .difference(disabledByDefault)
          .map(canonicalCapabilityId)
          .toSet(),
    );
    expect(disabledByDefault, <String>{
      'system.processes',
      'network.info',
      'system.software',
      'app.open',
      'app.launch',
      'app.install',
      'app.update',
      'app.uninstall',
      'github.repo.create',
      'system.power',
      'system.open_url',
      'vault.entry.create',
      'library.import',
      'runtime.shell',
    });
  });

  test('关闭的能力不会出现在工具与上报清单里', () async {
    final settings = BotCapabilitySettings();
    await settings.setEnabled('device.info', false);
    final capabilities = build(settings: settings);
    const bot = ChatBotDef(
      id: 'b',
      name: 'B',
      capabilities: ['device.info', 'system.metrics'],
    );

    expect(capabilities.toolsFor(bot).map((tool) => tool.name), [
      'system_metrics',
    ]);
    expect(capabilities.actionIds, isNot(contains('os.info')));
    expect(capabilities.actionIds, contains('device.metrics'));
  });

  test('任务在途时关闭能力，执行阶段也会拒绝', () async {
    final settings = BotCapabilitySettings();
    final capabilities = build(settings: settings);
    const bot = ChatBotDef(id: 'b', name: 'B', capabilities: ['device.info']);
    final tool = capabilities.toolsFor(bot).single;

    // 工具已经交给模型，但 owner 在任务执行途中关掉了这项能力。
    await settings.setEnabled('device.info', false);

    expect(
      await tool.execute(const <String, dynamic>{}, service),
      contains('已在本机关闭'),
    );
  });

  test('开启隐私能力后才交给模型，并能正常执行', () async {
    final settings = BotCapabilitySettings();
    final capabilities = build(settings: settings);
    const bot = ChatBotDef(
      id: 'b',
      name: 'B',
      capabilities: ['system.processes', 'network.info', 'system.software'],
    );

    expect(capabilities.toolsFor(bot), isEmpty);

    for (final id in bot.capabilities) {
      await settings.setEnabled(id, true);
    }
    final tools = <String, BotTool>{
      for (final tool in capabilities.toolsFor(bot)) tool.name: tool,
    };
    expect(
      tools.keys,
      containsAll(<String>['system_processes', 'network_info']),
    );

    final processes = jsonDecode(
      await tools['system_processes']!.execute(const <String, dynamic>{
        'limit': 3,
      }, service),
    ) as Map<String, dynamic>;
    expect(processes['processes'], isA<List<dynamic>>());

    final network = jsonDecode(
      await tools['network_info']!.execute(const <String, dynamic>{}, service),
    ) as Map<String, dynamic>;
    expect(network['hostname'], isNotEmpty);

    final software = jsonDecode(
      await tools['system_software']!.execute(const <String, dynamic>{
        'limit': 5,
      }, service),
    ) as Map<String, dynamic>;
    expect(software['installedTotal'], isA<int>());
  });

  test('只读脚本只注入已开启的能力', () async {
    final settings = BotCapabilitySettings();
    await settings.setEnabled('project.list', false);
    final capabilities = build(settings: settings);

    final ids = capabilities.scriptableActionIds(<String>{
      'script.run',
      'device.info',
      'project.list',
      'notify',
      'automation.run',
      'app.invoke',
    });

    expect(ids, contains('device.info'));
    expect(ids, isNot(contains('project.list')));
    // 脚本自身、通知、写操作与外部应用调用永远不进入沙箱。
    expect(ids, isNot(contains('script.run')));
    expect(ids, isNot(contains('notify')));
    expect(ids, isNot(contains('automation.run')));
    expect(ids, isNot(contains('app.invoke')));
  });

  test('写能力单独声明：自动化任务与工程推送', () {
    final capabilities = build();

    expect(capabilities.actionIds, contains('builtin.automation.run'));
    expect(capabilities.actionIds, contains('runtime.project.push'));
    expect(capabilities.writeActionIds, [
      'builtin.reminder.create',
      'builtin.reminder.create',
      'builtin.reminder.ack',
      'builtin.reminder.cancel',
      'builtin.automation.run',
      'runtime.project.push',
      'app.invoke',
    ]);
  });

  test('设备信息与只读脚本能力已注册，且不属于写操作', () {
    final capabilities = build();

    expect(
      capabilities.actionIds,
      containsAll(<String>[
        'os.info',
        'device.metrics',
        'data.diary.read',
        'device.tasks.list',
        'device.runtime.status',
        'builtin.script.run',
      ]),
    );
    expect(capabilities.writeActionIds, [
      'builtin.reminder.create',
      'builtin.reminder.create',
      'builtin.reminder.ack',
      'builtin.reminder.cancel',
      'builtin.automation.run',
      'runtime.project.push',
      'app.invoke',
    ]);

    final tools = capabilities.toolsFor(
      const ChatBotDef(
        id: 'b',
        name: 'B',
        capabilities: [
          'device.info',
          'system.metrics',
          'diary.read',
          'tasks.list',
          'device.runtime.status',
          'script.run',
        ],
      ),
    );
    expect(tools.map((tool) => tool.name), [
      'device_info',
      'system_metrics',
      'diary_read',
      'tasks_list',
      'device_runtime_status',
      'script_run',
    ]);
  });

  test('tasks.list 支持 scope，device.runtime.status 返回运行时字段', () async {
    taskCenter.recordFinished(
      source: TaskRecordSource.quickTool,
      label: '打包完成',
      status: TaskStatus.succeeded,
    );
    await taskCenter.idle;

    // 注入非 macOS 的电源控制器：探测恒为 unsupported，不跑真 sudo，
    // 让断言稳定且不受本机 helper 安装状态影响。
    final capabilities = build(
      powerController: SystemPowerController(platform: 'test'),
    );
    const bot = ChatBotDef(
      id: 'status_bot',
      name: '状态机器人',
      capabilities: ['tasks.list', 'device.runtime.status'],
    );
    final tools = <String, BotTool>{
      for (final tool in capabilities.toolsFor(bot)) tool.name: tool,
    };

    final listed = jsonDecode(
      await tools['tasks_list']!.execute(<String, Object?>{
        'scope': 'finished',
      }, service),
    ) as Map<String, dynamic>;
    expect((listed['counts'] as Map<String, dynamic>)['finished'], 1);
    expect(
      ((listed['tasks'] as List<dynamic>).single
          as Map<String, dynamic>)['label'],
      '打包完成',
    );

    final status = jsonDecode(
      await tools['device_runtime_status']!.execute(
        <String, Object?>{},
        service,
      ),
    ) as Map<String, dynamic>;
    expect(status['processRunning'], isTrue);
    expect(status['automation'], isA<Map<String, dynamic>>());
    expect(status['vaultUnlocked'], isA<bool>());
    final power = status['power'] as Map<String, dynamic>;
    expect(power['state'], 'unsupported');
    expect(power['ready'], isFalse);
    expect(power['helperPath'], kMacOsPowerHelperPath);
  });

  test('automation.run 找不到本机任务时回绝，不做任何执行', () async {
    final scheduler = await automationScheduler();
    var confirmed = 0;
    final tool = build(
      scheduler: scheduler,
      writeConfirmer: (_) async {
        confirmed++;
        return true;
      },
    ).toolsFor(automationBot(), requesterId: 'term_win').single;

    final reply = await tool.execute({'taskId': '不存在'}, service);

    expect(reply, contains('本机没有任务'));
    expect(reply, contains('检测库存'));
    expect(confirmed, 0);
    await taskCenter.idle;
    expect(taskCenter.records, isEmpty);
  });

  test('automation.run 被用户拒绝时不执行，也不写任务中心', () async {
    final scheduler = await automationScheduler();
    final requests = <BotWriteConfirmation>[];
    final tool =
        build(
              scheduler: scheduler,
              writeConfirmer: (request) async {
                requests.add(request);
                return false;
              },
            )
            .toolsFor(
              automationBot(),
              requesterId: 'term_win',
              requesterName: 'Win',
            )
            .single;

    final reply = await tool.execute({'taskId': '检测库存'}, service);

    expect(reply, contains('拒绝'));
    expect(requests.single.requesterId, 'term_win');
    expect(requests.single.requesterName, 'Win');
    expect(requests.single.actionLabel, '执行自动化任务');
    expect(requests.single.target, contains('检测库存'));
    await taskCenter.idle;
    expect(taskCenter.records, isEmpty);
  });

  test('远程代理传入的 writeConfirmer 覆盖默认确认并带上任务信息', () async {
    final scheduler = await automationScheduler();
    final fallback = <BotWriteConfirmation>[];
    final requests = <BotWriteConfirmation>[];
    final bot = automationBot();
    final tool =
        build(
              scheduler: scheduler,
              writeConfirmer: (request) async {
                fallback.add(request);
                return true;
              },
            )
            .toolsFor(
              bot,
              requesterId: 'term_win',
              requesterName: 'Win',
              taskId: 'task_99',
              botId: bot.id,
              writeConfirmer: (request) async {
                requests.add(request);
                return false;
              },
            )
            .single;

    final reply = await tool.execute({'taskId': '检测库存'}, service);

    expect(reply, contains('拒绝'));
    expect(fallback, isEmpty);
    expect(requests.single.taskId, 'task_99');
    expect(requests.single.botId, bot.id);
  });

  test('automation.run 确认后执行任务，结果按 automation 来源写任务中心', () async {
    final scheduler = await automationScheduler();
    final tool = build(
      scheduler: scheduler,
      writeConfirmer: (_) async => true,
    ).toolsFor(automationBot(), requesterId: 'term_win').single;

    final decoded = jsonDecode(
      await tool.execute({'taskId': 'check_stock'}, service),
    ) as Map;

    expect(decoded['ok'], isTrue);
    expect(decoded['taskName'], '检测库存');
    expect(decoded['result'], '库存 3');
    await taskCenter.idle;
    final record = taskCenter.records.single;
    expect(record.source, TaskRecordSource.automation);
    expect(record.label, '检测库存');
  });

  test('project.push 必须明确指定范围，不猜测要推哪些工程', () async {
    final tool = build()
        .toolsFor(
          const ChatBotDef(id: 'b', name: 'B', capabilities: ['project.push']),
        )
        .single;

    expect(tool.name, 'project_push');
    expect(
      await tool.execute(const <String, dynamic>{}, service),
      contains('project'),
    );
    expect(
      await tool.execute(const <String, dynamic>{
        'all': true,
        'project': 'LGroup',
      }, service),
      contains('只能指定一个'),
    );
  });

  test('reminder_create 解析相对时间，确认后创建提醒', () async {
    final reminders = await reminderService();
    final confirmations = <BotWriteConfirmation>[];
    final capabilities = build(
      reminders: reminders,
      writeConfirmer: (confirmation) async {
        confirmations.add(confirmation);
        return true;
      },
    );
    const bot = ChatBotDef(
      id: 'b',
      name: 'B',
      capabilities: ['reminder.create'],
    );
    final tool = capabilities
        .toolsFor(bot, requesterId: 'term_x', requesterName: '小明')
        .single;

    final before = DateTime.now();
    final decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'message': '喝水',
        'in': '5 分钟后',
      }, service),
    ) as Map;

    expect(decoded['ok'], isTrue);
    expect(decoded['in'], '5 分钟后');
    final scheduledAt = DateTime.parse(decoded['scheduledAt'] as String)
        .toLocal();
    expect(scheduledAt.isAfter(before.add(const Duration(minutes: 4))), isTrue);
    expect(
      scheduledAt.isBefore(before.add(const Duration(minutes: 6))),
      isTrue,
    );
    expect(reminders.reminders.single.message, '喝水');
    expect(reminders.reminders.single.scheduledAt, scheduledAt);
    expect(confirmations, hasLength(1));
    expect(confirmations.single.actionLabel, '创建提醒');
    expect(confirmations.single.requesterName, '小明');
    expect(confirmations.single.target, contains('5 分钟后'));
  });

  test('reminder_create 校验参数，拒绝确认时不写库', () async {
    final reminders = await reminderService();
    var confirmations = 0;
    final tool =
        build(
              reminders: reminders,
              writeConfirmer: (confirmation) async {
                confirmations++;
                return false;
              },
            )
            .toolsFor(
              const ChatBotDef(
                id: 'b',
                name: 'B',
                capabilities: ['reminder.create'],
              ),
            )
            .single;

    expect(
      await tool.execute(<String, dynamic>{
        'message': '喝水',
        'in': '5 分钟',
      }, service),
      startsWith('错误'),
    );
    expect(
      await tool.execute(<String, dynamic>{'message': '喝水'}, service),
      contains('只能选一个'),
    );
    expect(
      await tool.execute(<String, dynamic>{
        'message': '喝水',
        'scheduledAt': '2000-01-01T00:00:00',
      }, service),
      contains('晚于当前时间'),
    );
    expect(
      await tool.execute(<String, dynamic>{
        'message': '喝水',
        'in': '5 分钟后',
        'tags': ['生活'],
      }, service),
      contains('不再支持标签'),
    );
    expect(
      await tool.execute(<String, dynamic>{
        'message': '喝水',
        'in': '十分钟后',
      }, service),
      contains('用户拒绝'),
    );

    expect(confirmations, 1);
    expect(reminders.reminders, isEmpty);
  });

  test('没有确认通道时写操作一律拒绝', () async {
    final scheduler = await automationScheduler();
    final tool = build(scheduler: scheduler).toolsFor(automationBot()).single;

    expect(
      await tool.execute({'taskId': 'check_stock'}, service),
      contains('未启用'),
    );
    await taskCenter.idle;
    expect(taskCenter.records, isEmpty);
  });

  test('app.status 默认开启、只读且只查 catalog 内应用', () async {
    final capabilities = build(appInvocation: invocationService());
    expect(capabilities.actionIds, contains('app.status'));
    expect(capabilities.writeActionIds, isNot(contains('app.status')));

    final tool = capabilities
        .toolsFor(
          const ChatBotDef(id: 'b', name: 'B', capabilities: ['app.status']),
        )
        .single;
    expect(tool.name, 'app_status');
    expect(
      (tool.parameters['properties'] as Map).keys,
      containsAll(<String>['app']),
    );

    final decoded = jsonDecode(
      await tool.execute(<String, dynamic>{'app': 'workbuddy'}, service),
    ) as Map;
    expect(decoded['ok'], isTrue);
    expect(decoded['installed'], isTrue);

    final unknown = jsonDecode(
      await tool.execute(<String, dynamic>{'app': 'ghost'}, service),
    ) as Map;
    expect(unknown['reason'], 'unknown_app');
  });

  test('app.invoke 默认开启并作为写能力上报，工具说明来自 spec', () async {
    final capabilities = build();
    final info = botCapabilityInfo('app.invoke')!;
    expect(info.risk, BotCapabilityRisk.write);
    expect(info.enabledByDefault, isTrue);
    expect(capabilities.actionIds, contains('app.invoke'));
    expect(capabilities.writeActionIds, contains('app.invoke'));
    expect(BotWritePolicy.alwaysConfirmActionIds, contains('app.invoke'));

    final tool = capabilities.toolsFor(appInvokeBot()).single;
    expect(tool.name, 'app_invoke');
    expect(
      (tool.parameters['properties'] as Map).keys,
      containsAll(<String>['app', 'action', 'args']),
    );
    expect(tool.description, contains('rustdesk.connect'));
    expect(tool.description, contains('workbuddy.run'));
    expect(capabilities.scriptableActionIds(<String>{'app.invoke'}), isEmpty);
  });

  test('app.open 默认关闭，开启后只接受目录内 launchable 应用', () async {
    final capabilities = build();
    final info = botCapabilityInfo('app.open')!;
    expect(info.risk, BotCapabilityRisk.write);
    expect(info.enabledByDefault, isFalse);
    expect(capabilities.actionIds, isNot(contains('app.open')));
    expect(BotWritePolicy.alwaysConfirmActionIds, contains('app.open'));

    final enabled = build(settings: await appOpenEnabled());
    expect(enabled.actionIds, contains('app.open'));
    expect(enabled.writeActionIds, contains('app.open'));

    final tool = enabled.toolsFor(appOpenBot()).single;
    expect(tool.name, 'app_open');
    final appEnum = (tool.parameters['properties'] as Map)['app'] as Map;
    expect((appEnum['enum'] as List).cast<String>(), contains('wechat'));
    expect(tool.description, contains('微信'));
    expect(enabled.scriptableActionIds(<String>{'app.open'}), isEmpty);
  });

  test('app.open 拒绝目录外应用与用户拒绝，不触碰进程', () async {
    final settings = await appOpenEnabled();
    final requests = <BotWriteConfirmation>[];
    final tool = build(
      settings: settings,
      writeConfirmer: (request) async {
        requests.add(request);
        return false;
      },
    ).toolsFor(appOpenBot(), requesterId: 'term_win').single;

    var decoded = jsonDecode(
      await tool.execute(<String, dynamic>{'app': 'ghost'}, service),
    ) as Map;
    expect(decoded['reason'], 'unknownAction');
    expect(requests, isEmpty);

    decoded = jsonDecode(
      await tool.execute(<String, dynamic>{'app': 'wechat'}, service),
    ) as Map;
    expect(decoded['reason'], 'denied');
    expect(requests, hasLength(1));
    expect(requests.single.actionId, 'app.open');
    expect(requests.single.target, contains('微信'));
  });

  test('runtime.shell 默认关闭，开启后需确认并实际执行', () async {
    final info = botCapabilityInfo('runtime.shell')!;
    expect(info.risk, BotCapabilityRisk.write);
    expect(info.enabledByDefault, isFalse);

    final off = build();
    expect(off.actionIds, isNot(contains('runtime.shell')));

    final settings = BotCapabilitySettings();
    await settings.setEnabled('runtime.shell', true);
    final requests = <BotWriteConfirmation>[];
    final capabilities = build(
      settings: settings,
      writeConfirmer: (request) async {
        requests.add(request);
        return true;
      },
    );
    expect(capabilities.actionIds, contains('runtime.shell'));
    expect(capabilities.writeActionIds, contains('runtime.shell'));
    expect(
      capabilities.scriptableActionIds(<String>{'runtime.shell'}),
      isEmpty,
    );

    final text = await capabilities.executeAction(
      'runtime.shell',
      args: <String, dynamic>{
        'script': 'echo shell-ok',
        'cwd': dataDirectory.path,
      },
      requesterId: 'term_win',
      requesterName: 'Admin',
    );
    final decoded = jsonDecode(text) as Map<String, dynamic>;
    expect(decoded['exitCode'], 0);
    expect(decoded['stdout'].toString(), contains('shell-ok'));
    expect(requests.single.actionId, 'runtime.shell');
  });

  test('runtime.shell 用户拒绝与 cwd 越界都不会启动进程', () async {
    final settings = BotCapabilitySettings();
    await settings.setEnabled('runtime.shell', true);

    final denied = build(
      settings: settings,
      writeConfirmer: (_) async => false,
    );
    final deniedText = await denied.executeAction(
      'runtime.shell',
      args: <String, dynamic>{'script': 'echo nope'},
    );
    final deniedPayload = jsonDecode(deniedText) as Map<String, dynamic>;
    expect(deniedPayload['ok'], isFalse);
    expect(deniedPayload['reason'], 'denied');

    final allowed = build(
      settings: settings,
      writeConfirmer: (_) async => true,
    );
    final outside = await allowed.executeAction(
      'runtime.shell',
      args: <String, dynamic>{
        'script': 'echo nope',
        'cwd': Directory.systemTemp.path,
      },
    );
    final outsidePayload = jsonDecode(outside) as Map<String, dynamic>;
    expect(outsidePayload['ok'], isFalse);
    expect(outsidePayload['reason'], 'policy_denied');
  });

  test('system.power 默认关闭，开启后必须本机确认，确认后才执行系统命令', () async {
    final info = botCapabilityInfo('system.power')!;
    expect(info.risk, BotCapabilityRisk.write);
    expect(info.enabledByDefault, isFalse);
    expect(BotWritePolicy.alwaysConfirmActionIds, contains('system.power'));
    expect(BotWritePolicy.everyTimeConfirmActionIds, contains('system.power'));

    final settings = BotCapabilitySettings();
    await settings.setEnabled('system.power', true);
    final calls = <String>[];
    final requests = <BotWriteConfirmation>[];
    var approved = false;
    final capabilities = build(
      settings: settings,
      powerController: SystemPowerController(
        platform: 'windows',
        windowsShutdownPath: r'C:\Windows\System32\shutdown.exe',
        runner: (executable, arguments) async {
          calls.add('$executable ${arguments.join(' ')}');
          return ProcessResult(0, 0, '', '');
        },
      ),
      writeConfirmer: (request) async {
        requests.add(request);
        return approved;
      },
    );

    expect(capabilities.actionIds, contains('os.power'));
    expect(capabilities.writeActionIds, contains('os.power'));
    expect(capabilities.scriptableActionIds(<String>{'system.power'}), isEmpty);

    const bot = ChatBotDef(id: 'b', name: 'B', capabilities: ['system.power']);
    final tool = capabilities
        .toolsFor(
          bot,
          requesterId: 'term_win',
          botId: 'bot_1',
          taskId: 'task_1',
        )
        .single;
    expect(tool.name, 'system_power');
    expect(
      ((tool.parameters['properties'] as Map)['action'] as Map)['enum'],
      <String>['shutdown', 'restart', 'lock', 'logout', 'cancel'],
    );

    var decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'action': 'shutdown',
        'delaySeconds': 30,
      }, service),
    ) as Map;
    expect(decoded['reason'], 'denied');
    expect(requests.single.actionId, 'system.power');
    expect(requests.single.target, contains('30 秒'));
    expect(calls, isEmpty);

    approved = true;
    decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'action': 'shutdown',
        'delaySeconds': 30,
      }, service),
    ) as Map;
    expect(decoded['ok'], isTrue);
    expect(decoded['action'], 'shutdown');
    expect(decoded['cancellable'], isTrue);
    expect(calls.single, contains('/s'));
    expect(calls.single, contains('/t 30'));

    decoded = jsonDecode(
      await tool.execute(<String, dynamic>{'action': 'sleep'}, service),
    ) as Map;
    expect(decoded['reason'], 'invalidArguments');
  });

  test('system.open_url 校验协议，确认后才交给浏览器', () async {
    final info = botCapabilityInfo('system.open_url')!;
    expect(info.risk, BotCapabilityRisk.write);
    expect(info.enabledByDefault, isFalse);
    expect(BotWritePolicy.alwaysConfirmActionIds, contains('system.open_url'));

    final settings = BotCapabilitySettings();
    await settings.setEnabled('system.open_url', true);
    final calls = <String>[];
    final requests = <BotWriteConfirmation>[];
    var approved = false;
    final capabilities = build(
      settings: settings,
      urlOpener: SystemUrlOpener(
        platform: 'windows',
        runner: (executable, arguments) async {
          calls.add('$executable ${arguments.join(' ')}');
          return ProcessResult(0, 0, '', '');
        },
      ),
      writeConfirmer: (request) async {
        requests.add(request);
        return approved;
      },
    );
    const bot = ChatBotDef(
      id: 'b',
      name: 'B',
      capabilities: ['system.open_url'],
    );
    final tool = capabilities.toolsFor(bot, requesterId: 'term_win').single;
    expect(tool.name, 'system_open_url');

    var decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'url': 'file:///C:/secret.txt',
      }, service),
    ) as Map;
    expect(decoded['reason'], 'invalidArguments');
    expect(requests, isEmpty);
    expect(calls, isEmpty);

    decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'url': 'https://example.com/docs',
      }, service),
    ) as Map;
    expect(decoded['reason'], 'denied');
    expect(requests.single.actionId, 'system.open_url');
    expect(requests.single.target, contains('https://example.com/docs'));

    approved = true;
    decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'url': 'https://example.com/docs',
      }, service),
    ) as Map;
    expect(decoded['ok'], isTrue);
    expect(calls.single, contains('rundll32.exe'));
  });

  test('app.launch 只认清单里的程序，拒绝路径与未知名称', () async {
    final info = botCapabilityInfo('app.launch')!;
    expect(info.risk, BotCapabilityRisk.write);
    expect(info.enabledByDefault, isFalse);
    expect(BotWritePolicy.alwaysConfirmActionIds, contains('app.launch'));

    final program = File(p.join(dataDirectory.path, 'demo.exe'));
    await program.writeAsString('binary');
    final targets = LaunchTargetStore();
    await targets.init(dataDirectory);
    await targets.add(name: 'Demo', path: program.path);

    final settings = BotCapabilitySettings();
    await settings.setEnabled('app.launch', true);
    final launched = <String>[];
    final requests = <BotWriteConfirmation>[];
    var approved = false;
    final capabilities = build(
      settings: settings,
      launchTargets: targets,
      appLauncher: (executable, arguments) async {
        launched.add(executable);
        return const AppLaunchResult(ok: true, message: '已启动', pid: 42);
      },
      writeConfirmer: (request) async {
        requests.add(request);
        return approved;
      },
    );
    const bot = ChatBotDef(id: 'b', name: 'B', capabilities: ['app.launch']);
    final tool = capabilities.toolsFor(bot, requesterId: 'term_win').single;

    expect(tool.name, 'app_launch');
    expect(
      ((tool.parameters['properties'] as Map)['target'] as Map)['description'],
      contains('demo'),
    );
    expect(tool.description, contains('Demo'));

    var decoded = jsonDecode(
      await tool.execute(<String, dynamic>{'target': program.path}, service),
    ) as Map;
    expect(decoded['reason'], 'unknownTarget');
    expect(requests, isEmpty);
    expect(launched, isEmpty);

    decoded = jsonDecode(
      await tool.execute(<String, dynamic>{'target': 'Demo'}, service),
    ) as Map;
    expect(decoded['reason'], 'denied');
    expect(requests.single.actionId, 'app.launch');
    expect(launched, isEmpty);

    approved = true;
    decoded = jsonDecode(
      await tool.execute(<String, dynamic>{'target': 'demo'}, service),
    ) as Map;
    expect(decoded['ok'], isTrue);
    expect(decoded['pid'], 42);
    expect(launched.single, program.path);
  });

  test('app.invoke 无确认通道或用户拒绝时不启动进程', () async {
    var starts = 0;
    final requests = <BotWriteConfirmation>[];
    final args = <String, dynamic>{
      'app': 'rustdesk',
      'action': 'rustdesk.connect',
      'args': <String, dynamic>{'peerId': '12345678'},
    };
    final invocation = invocationService(
      invoker:
          (
            executable,
            arguments, {
            timeout = const Duration(seconds: 120),
            workingDirectory,
          }) async {
            starts++;
            return ProcessResult(0, 0, '', '');
          },
    );
    final settings = await appInvokeEnabled();

    final noChannel = build(
      settings: settings,
      appInvocation: invocation,
    ).toolsFor(appInvokeBot(), requesterId: 'term_win').single;
    var decoded = jsonDecode(await noChannel.execute(args, service)) as Map;
    expect(decoded['reason'], 'denied');

    final rejected =
        build(
              settings: settings,
              appInvocation: invocation,
              writeConfirmer: (request) async {
                requests.add(request);
                return false;
              },
            )
            .toolsFor(
              appInvokeBot(),
              requesterId: 'term_win',
              requesterName: '小明',
            )
            .single;
    decoded = jsonDecode(await rejected.execute(args, service)) as Map;
    expect(decoded['reason'], 'denied');
    expect(starts, 0);
    expect(requests, hasLength(1));
    expect(requests.single.actionId, 'app.invoke');
    expect(requests.single.target, contains('RustDesk'));
    expect(requests.single.target, contains('12345678'));
    expect(requests.single.requesterName, '小明');
  });

  test('app.invoke 确认后走调用服务，argv 与 spec 模板一致', () async {
    List<String>? argv;
    final invocation = invocationService(
      invoker:
          (
            executable,
            arguments, {
            timeout = const Duration(seconds: 120),
            workingDirectory,
          }) async {
            argv = arguments;
            return ProcessResult(0, 0, '', '');
          },
    );
    final tool = build(
      settings: await appInvokeEnabled(),
      appInvocation: invocation,
      writeConfirmer: (_) async => true,
    ).toolsFor(appInvokeBot(), requesterId: 'term_win').single;

    final decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'app': 'rustdesk',
        'action': 'rustdesk.connect',
        'args': <String, dynamic>{'peerId': '12345678'},
      }, service),
    ) as Map;

    expect(decoded['ok'], isTrue);
    expect(decoded['reason'], 'launched');
    expect(decoded['app'], 'rustdesk');
    expect(decoded['action'], 'rustdesk.connect');
    expect(argv, <String>['--connect', '12345678']);
  });

  test('分身任务对话（带 topicId）调用外部应用免确认，无 topicId 仍需本机确认', () async {
    var starts = 0;
    final invocation = invocationService(
      invoker:
          (
            executable,
            arguments, {
            timeout = const Duration(seconds: 120),
            workingDirectory,
          }) async {
            starts++;
            return ProcessResult(0, 0, '', '');
          },
    );
    final capabilities = build(
      settings: await appInvokeEnabled(),
      appInvocation: invocation,
    );
    final args = <String, dynamic>{
      'app': 'rustdesk',
      'action': 'rustdesk.connect',
      'args': <String, dynamic>{'peerId': '12345678'},
    };

    final inTopic = jsonDecode(
      await capabilities.executeAction(
        'app.invoke',
        args: args,
        requesterId: 'term_win',
        taskId: 'tsk_1',
        topicId: 'tp_1',
      ),
    ) as Map;
    expect(inTopic['ok'], isTrue);
    expect(starts, 1);

    final outsideTopic = jsonDecode(
      await capabilities.executeAction(
        'app.invoke',
        args: args,
        requesterId: 'term_win',
        taskId: 'tsk_2',
      ),
    ) as Map;
    expect(outsideTopic['reason'], 'denied');
    expect(starts, 1);
  });

  test('app.invoke 未安装是正常失败，不抛异常也不自动安装', () async {
    var starts = 0;
    final invocation = invocationService(
      resolver: (app, {configuredPath}) async => null,
      invoker:
          (
            executable,
            arguments, {
            timeout = const Duration(seconds: 120),
            workingDirectory,
          }) async {
            starts++;
            return ProcessResult(0, 0, '', '');
          },
    );
    final tool = build(
      settings: await appInvokeEnabled(),
      appInvocation: invocation,
      writeConfirmer: (_) async => true,
    ).toolsFor(appInvokeBot()).single;

    final decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'app': 'rustdesk',
        'action': 'rustdesk.connect',
        'args': <String, dynamic>{'peerId': '12345678'},
      }, service),
    ) as Map;

    expect(decoded['ok'], isFalse);
    expect(decoded['reason'], 'notInstalled');
    expect(decoded['message'], contains('未安装'));
    expect(starts, 0);
  });

  test('app.invoke 拒绝跨应用动作与 schema 外参数，不弹确认', () async {
    var confirms = 0;
    var starts = 0;
    final tool = build(
      settings: await appInvokeEnabled(),
      appInvocation: invocationService(
        invoker:
            (
              executable,
              arguments, {
              timeout = const Duration(seconds: 120),
              workingDirectory,
            }) async {
              starts++;
              return ProcessResult(0, 0, '', '');
            },
      ),
      writeConfirmer: (_) async {
        confirms++;
        return true;
      },
    ).toolsFor(appInvokeBot()).single;

    var decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'app': 'rustdesk',
        'action': 'workbuddy.run',
        'args': <String, dynamic>{'instruction': '跨应用'},
      }, service),
    ) as Map;
    expect(decoded['reason'], 'unknownAction');

    decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'app': 'workbuddy',
        'action': 'workbuddy.run',
        'args': <String, dynamic>{
          'instruction': '任务',
          'allowedTools': <String>['Bash'],
        },
      }, service),
    ) as Map;
    expect(decoded['reason'], 'invalidArguments');

    decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'app': 'rustdesk',
        'action': 'rustdesk.connect',
        'args': <String, dynamic>{'peerId': '12345678', 'path': r'C:\Windows'},
      }, service),
    ) as Map;
    expect(decoded['reason'], 'invalidArguments');
    expect(confirms, 0);
    expect(starts, 0);
  });

  test('app.invoke 说明在前 240 字内给出每个子动作的必填参数', () async {
    final capabilities = build(settings: await appInvokeEnabled());
    final spec = capabilities.specs.firstWhere(
      (item) => item['id'] == 'app.invoke',
    );
    final description = '${spec['description']}';
    // 服务端把描述截到 240 字再投给解析模型（server/src/room.ts）；
    // 必填项必须落在这段预算里，否则模型只能瞎猜。
    final head = description.length <= 240
        ? description
        : description.substring(0, 240);
    expect(head, contains('必填参数：'));
    final platformId = currentTerminalPlatform()?.id;
    for (final app in testCatalog()) {
      if (platformId != null &&
          app.supportedPlatforms.isNotEmpty &&
          !app.supportedPlatforms.contains(platformId)) {
        continue;
      }
      for (final invoke in app.invokes) {
        expect(head, contains(invoke.id), reason: '${invoke.id} 没进前 240 字');
        final required = invoke.parameters['required'];
        if (required is List) {
          for (final key in required.whereType<String>()) {
            expect(
              head,
              contains(key),
              reason: '${invoke.id} 的必填项 $key 没进前 240 字',
            );
          }
        }
      }
    }
  });

  test('app.invoke 上报 v2 应用投影：每个应用带 status 与动作清单', () async {
    final capabilities = build(settings: await appInvokeEnabled());
    final appInvoke = capabilities.specs.firstWhere(
      (item) => item['id'] == 'app.invoke',
    );
    expect(appInvoke['reportVersion'], 2);
    final apps = (appInvoke['apps'] as List).cast<Map>();
    final appIds = <String>[for (final app in apps) '${app['appId']}'];
    expect(appIds, contains('workbuddy'));
    expect(appIds, contains('opencode'));
    final workbuddy = apps.firstWhere((app) => app['appId'] == 'workbuddy');
    expect(workbuddy['kind'], 'smart');
    expect(<String>[
      'ready',
      'disabledByAccount',
      'notInstalled',
      'unsupportedPlatform',
      'notSmart',
      'noSessionAction',
    ], contains(workbuddy['status']));
    final actions = (workbuddy['actions'] as List).cast<Map>();
    expect(actions.map((item) => item['id']), contains('workbuddy.run'));
    // 描述索引仍包含全部可对话动作的必填项。
    final description = '${appInvoke['description']}';
    expect(description, contains('workbuddy.run'));
    expect(description, contains('instruction'));
  });

  test('默认对话作为 fallbackEngine 上报，不混进 apps 列表', () async {
    final capabilities = build(
      settings: await appInvokeEnabled(),
      appCatalogProvider: () => const <ManagedApp>[],
    );
    final appInvoke = capabilities.specs.firstWhere(
      (item) => item['id'] == 'app.invoke',
    );
    final fallback = appInvoke['fallbackEngine'] as Map;
    expect(fallback['appId'], 'dialog');
    expect(fallback['actionId'], 'dialog.dispatch');
    expect(fallback['enabled'], isTrue);
    expect((fallback['parameters'] as Map)['required'], <String>[
      'instruction',
    ]);
    final apps = (appInvoke['apps'] as List?)?.cast<Map>() ?? const <Map>[];
    expect(apps.map((app) => app['appId']), isNot(contains('dialog')));
  });

  test('默认对话按已订阅智能应用择优执行，无引擎时返回 noDialogEngine', () async {
    final tool = build(
      settings: await appInvokeEnabled(),
      appInvocation: invocationService(
        invoker:
            (
              executable,
              arguments, {
              timeout = const Duration(seconds: 120),
              workingDirectory,
            }) async => ProcessResult(
              0,
              0,
              '{"result":"完成","type":"text","text":"完成"}',
              '',
            ),
      ),
      writeConfirmer: (_) async => true,
    ).toolsFor(appInvokeBot(), requesterId: 'term_win').single;

    final invalid = jsonDecode(
      await tool.execute(<String, dynamic>{
        'app': 'dialog',
        'action': 'dialog.dispatch',
        'args': <String, dynamic>{},
      }, service),
    ) as Map;
    expect(invalid['reason'], 'invalidArguments');

    final decoded = jsonDecode(
      await tool.execute(<String, dynamic>{
        'app': 'dialog',
        'action': 'dialog.dispatch',
        'args': <String, dynamic>{'instruction': '总结当前工程'},
      }, service),
    ) as Map;
    expect(decoded['ok'], isTrue);
    expect(<String>[
      'opencode',
      'workbuddy',
      'qodercn',
      'traecli',
    ], contains(decoded['app']));

    final emptyCatalogTool = build(
      settings: await appInvokeEnabled(),
      appInvocation: invocationService(),
      appCatalogProvider: () => const <ManagedApp>[],
      writeConfirmer: (_) async => true,
    ).toolsFor(appInvokeBot()).single;
    final noEngine = jsonDecode(
      await emptyCatalogTool.execute(<String, dynamic>{
        'app': 'dialog',
        'action': 'dialog.dispatch',
        'args': <String, dynamic>{'instruction': '总结当前工程'},
      }, service),
    ) as Map;
    expect(noEngine['ok'], isFalse);
    expect(noEngine['reason'], 'noDialogEngine');
    expect(noEngine['engines'], <String>[]);
  });

  test(
    'dialog.defaultEngine.enabled=false 时不上报也不执行默认对话，forceAll 也尊重',
    () async {
      final settings = BotCapabilitySettings(forceAll: true);
      await settings.setEnabled('app.invoke', true);
      await settings.setEnabled(
        BotCapabilitySettings.dialogDefaultEngineKey,
        false,
      );
      expect(settings.dialogDefaultEngineEnabled, isFalse);

      final capabilities = build(
        settings: settings,
        appInvocation: invocationService(),
        appCatalogProvider: () => const <ManagedApp>[],
      );
      final appInvoke = capabilities.specs.firstWhere(
        (item) => item['id'] == 'app.invoke',
      );
      expect(appInvoke['fallbackEngine'], isNull);
      final properties = (appInvoke['parameters'] as Map)['properties'] as Map;
      expect((properties['app'] as Map)['enum'], isNot(contains('dialog')));
      expect(
        (properties['action'] as Map)['enum'],
        isNot(contains('dialog.dispatch')),
      );

      final tool = capabilities
          .toolsFor(appInvokeBot(), requesterId: 'term_win')
          .single;
      final result = jsonDecode(
        await tool.execute(<String, dynamic>{
          'app': 'dialog',
          'action': 'dialog.dispatch',
          'args': <String, dynamic>{'instruction': '总结当前工程'},
        }, service),
      ) as Map;
      expect(result['ok'], isFalse);
      expect(result['reason'], 'disabled');
    },
  );

  test('app.invoke 与 plugin.invoke 上报子动作清单，参数仍以 Schema 为准', () async {
    final settings = BotCapabilitySettings();
    await settings.setEnabled('app.invoke', true);
    await settings.setEnabled('plugin.invoke', true);
    final capabilities = build(settings: settings);

    final appInvoke = capabilities.specs.firstWhere(
      (item) => item['id'] == 'app.invoke',
    );
    final apps = (appInvoke['apps'] as List).cast<Map>();
    final workbuddyApp = apps.firstWhere((app) => app['appId'] == 'workbuddy');
    final workbuddyActions = (workbuddyApp['actions'] as List).cast<Map>();
    final workbuddy = workbuddyActions.firstWhere(
      (item) => item['id'] == 'workbuddy.run',
    );
    expect((workbuddy['parameters'] as Map)['required'], <String>[
      'instruction',
    ]);

    // 投影要能原样穿过协议模型，解析提示词才看得到必填项。
    final parsed = ChatCapabilitySpec.tryParse(appInvoke);
    final parsedApp = parsed?.appById('workbuddy');
    expect(parsed?.hasAppProjection, isTrue);
    final parsedAction = parsedApp?.actions.firstWhere(
      (item) => item.id == 'workbuddy.run',
    );
    expect(parsedAction?.required, <String>['instruction']);
    expect(parsedAction?.isSessionEligible, isTrue);

    final pluginInvoke = capabilities.specs.firstWhere(
      (item) => item['id'] == 'plugin.invoke',
    );
    expect(pluginInvoke['actions'], isNotEmpty);
  });

  test('个人定义遮蔽的应用不出现在机器人工具说明与子动作清单', () async {
    final registry = AppRegistry(
      builtin: <AppDefinition>[
        AppDefinition(
          id: 'jdk21',
          version: '21.0.13.1',
          name: 'JDK 21',
          description: '',
          source: AppSource.builtin,
        ),
      ],
      personal: <AppDefinition>[
        AppDefinition(
          id: 'workbuddy',
          version: '1',
          name: '我的 WorkBuddy',
          description: '',
          source: AppSource.personal,
        ),
        AppDefinition(
          id: 'private_tool',
          version: '1',
          name: '私人工具',
          description: '',
          source: AppSource.personal,
        ),
      ],
    );
    final capabilities = build(
      settings: await appInvokeEnabled(),
      appRegistry: registry,
    );
    final spec = capabilities.specs.firstWhere(
      (item) => item['id'] == 'app.invoke',
    );
    final description = '${spec['description']}';
    final apps = (spec['apps'] as List).cast<Map>();
    final actionIds = <String>[
      for (final app in apps)
        for (final action in (app['actions'] as List? ?? const <dynamic>[]))
          '${(action as Map)['id']}',
    ];
    expect(actionIds, isNot(contains('workbuddy.run')));
    expect(actionIds, contains('opencode.run'));
    expect(description, isNot(contains('workbuddy.run')));
    expect(description, isNot(contains('private_tool')));

    final properties = (spec['parameters'] as Map)['properties'] as Map;
    expect((properties['app'] as Map)['enum'], isNot(contains('workbuddy')));
    expect(
      (properties['action'] as Map)['enum'],
      isNot(contains('workbuddy.run')),
    );

    final tool = capabilities.toolsFor(appInvokeBot()).single;
    expect(tool.description, isNot(contains('workbuddy.run')));
  });

  test('个人定义遮蔽后 app.status / app.open 一并收窄，调用直接拒绝', () async {
    final registry = AppRegistry(
      personal: <AppDefinition>[
        AppDefinition(
          id: 'workbuddy',
          version: '1',
          name: '我的 WorkBuddy',
          description: '',
          source: AppSource.personal,
        ),
      ],
    );
    final settings = await appInvokeEnabled();
    await settings.setEnabled('app.open', true);
    final confirms = <BotWriteConfirmation>[];
    final capabilities = build(
      settings: settings,
      appRegistry: registry,
      appInvocation: invocationService(),
      writeConfirmer: (request) async {
        confirms.add(request);
        return true;
      },
    );

    final statusSpec = capabilities.specs.firstWhere(
      (item) => item['id'] == 'app.status',
    );
    final statusProperties =
        (statusSpec['parameters'] as Map)['properties'] as Map;
    expect(
      (statusProperties['app'] as Map)['enum'],
      isNot(contains('workbuddy')),
    );
    final openSpec = capabilities.specs.firstWhere(
      (item) => item['id'] == 'app.open',
    );
    final openProperties = (openSpec['parameters'] as Map)['properties'] as Map;
    expect(
      (openProperties['app'] as Map)['enum'],
      isNot(contains('workbuddy')),
    );

    final invokeTool = capabilities.toolsFor(appInvokeBot()).single;
    var decoded = jsonDecode(
      await invokeTool.execute(<String, dynamic>{
        'app': 'workbuddy',
        'action': 'workbuddy.run',
        'args': <String, dynamic>{'instruction': '总结周报'},
      }, service),
    ) as Map;
    expect(decoded['reason'], 'unknownAction');

    final openTool = capabilities.toolsFor(appOpenBot()).single;
    decoded = jsonDecode(
      await openTool.execute(<String, dynamic>{'app': 'workbuddy'}, service),
    ) as Map;
    expect(decoded['reason'], 'unknownAction');
    expect(confirms, isEmpty);
  });

  test('解析结果缺元动作内层必填参数时不派发，补齐后放行', () async {
    final capabilities = build(
      settings: await appInvokeEnabled(),
      appInvocation: invocationService(),
    );
    final spec = ChatCapabilitySpec(
      id: 'app.invoke',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'app': <String, dynamic>{'type': 'string'},
          'action': <String, dynamic>{'type': 'string'},
          'args': <String, dynamic>{'type': 'object'},
        },
        'required': <String>['app', 'action'],
      },
    );

    final missing = capabilities.validateParsedTask(spec, <String, dynamic>{
      'app': 'workbuddy',
      'action': 'workbuddy.run',
    });
    expect(missing, contains('instruction'));

    final ok = capabilities.validateParsedTask(spec, <String, dynamic>{
      'app': 'workbuddy',
      'action': 'workbuddy.run',
      'args': <String, dynamic>{'instruction': '整理本周周报'},
    });
    expect(ok, isNull);

    // 顶层必填项缺失、目标设备没有该能力、跨应用动作都要拦下。
    expect(
      capabilities.validateParsedTask(spec, <String, dynamic>{
        'app': 'workbuddy',
      }),
      contains('action'),
    );
    expect(
      capabilities.validateParsedTask(spec, <String, dynamic>{
        'app': 'rustdesk',
        'action': 'workbuddy.run',
        'args': <String, dynamic>{'instruction': '跨应用'},
      }),
      isNotNull,
    );
    expect(
      capabilities.validateParsedTask(null, <String, dynamic>{}),
      isNotNull,
    );
  });

  test('github.repo.create 建仓前要本机确认，令牌不出机', () async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await AppDatabase.createSchema(db);
    final repository = PasswordRepository(db);
    await repository.insert(
      PasswordEntry(
        title: 'GitHub App',
        username: 'LGroup2',
        password: '',
        notes: '',
        options: const <PasswordOption>[
          PasswordOption(key: 'app_id', value: '123456'),
          PasswordOption(key: 'installation_id', value: '42'),
          PasswordOption(key: 'private_key', value: pkcs1TestKey, secret: true),
        ],
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      ),
    );
    VaultCredentialScope.instance.attach(repository);
    addTearDown(VaultCredentialScope.instance.detach);

    final seen = <String, Object?>{};
    final client = MockClient((request) async {
      if (request.url.path == '/app/installations/42/access_tokens') {
        return http.Response(
          '{"token":"ghs_install","expires_at":"2027-01-01T00:00:00Z"}',
          200,
        );
      }
      if (request.url.path == '/orgs/acme/repos') {
        seen['body'] = jsonDecode(request.body) as Map<String, dynamic>;
        seen['authorization'] = request.headers['authorization'];
        return http.Response(
          '{"full_name":"acme/tools","html_url":"https://github.com/acme/tools",'
          '"private":true}',
          201,
        );
      }
      return http.Response('{"message":"Not Found"}', 404);
    });

    final settings = BotCapabilitySettings();
    await settings.setEnabled('github.repo.create', true);
    final confirmations = <BotWriteConfirmation>[];
    final capabilities = build(
      settings: settings,
      githubRepos: GitHubRepoService(
        client: client,
        tokens: GitHubAppTokenService(client: client),
      ),
      writeConfirmer: (confirmation) async {
        confirmations.add(confirmation);
        return true;
      },
    );
    final tool = capabilities
        .toolsFor(
          const ChatBotDef(
            id: 'b',
            name: 'B',
            capabilities: ['github.repo.create'],
          ),
        )
        .single;

    final decoded = jsonDecode(
      await tool.execute(const <String, dynamic>{
        'owner': 'acme',
        'name': 'tools',
      }, service),
    ) as Map;

    expect(decoded['ok'], isTrue);
    expect(decoded['fullName'], 'acme/tools');
    expect(confirmations.single.target, contains('acme/tools'));
    // 令牌只出现在请求头里，不进返回给模型的内容。
    expect(jsonEncode(decoded), isNot(contains('ghs_install')));
    expect(seen['authorization'], 'Bearer ghs_install');
    expect((seen['body'] as Map)['private'], isTrue);

    // 用户拒绝时一个请求都不发。
    final rejecting = build(
      settings: settings,
      githubRepos: GitHubRepoService(
        client: MockClient((request) async {
          fail('用户拒绝后不应发请求：${request.url}');
        }),
      ),
      writeConfirmer: (confirmation) async => false,
    );
    final rejected = await rejecting
        .toolsFor(
          const ChatBotDef(
            id: 'b',
            name: 'B',
            capabilities: ['github.repo.create'],
          ),
        )
        .single
        .execute(const <String, dynamic>{
          'owner': 'acme',
          'name': 'tools',
        }, service);
    expect(rejected, contains('拒绝'));
  });

  test('共享能力 spec 与 capability_core 定义一致（daemon 同源）', () async {
    final settings = BotCapabilitySettings();
    await settings.setEnabled('system.power', true);
    await settings.setEnabled('system.open_url', true);
    final capabilities = build(settings: settings);
    final reported = <String, Map<String, dynamic>>{
      for (final spec in capabilities.specs) '${spec['id']}': spec,
    };

    // notify 是已知例外：daemon 是系统通知、这里是应用内通知，语义不同。
    // system.clipboard.read/write 与 system.input 目前只有 daemon 有执行器，
    // 主力端没有对应动作，所以不在这张清单里（见 shared_capability_specs.dart
    // 顶部的两端覆盖范围说明）。
    for (final id in const <String>[
      'device.info',
      'logs.tail',
      'system.power',
      'system.open_url',
      'system.metrics',
      'device.runtime.status',
      'project.list',
      'git.status',
      'tasks.list',
    ]) {
      final shared = sharedCapabilitySpec(id)!;
      final spec = reported[canonicalCapabilityId(id)];
      expect(spec, isNotNull, reason: 'Flutter 没有上报 $id');
      expect(spec!['description'], shared.description, reason: id);
      expect(spec['parameters'], shared.parameters, reason: id);
      expect(spec['write'], shared.write, reason: id);
      expect(
        spec['risk'],
        shared.sensitive ? 'sensitive' : 'standard',
        reason: id,
      );
      expect(spec['platforms'], shared.platforms.toList()..sort(), reason: id);
    }
  });

  test('目标平台不匹配时解析结果校验直接拦下', () {
    final capabilities = build();
    final spec = ChatCapabilitySpec(
      id: 'system.metrics',
      platforms: const <String>['windows'],
      parameters: const <String, dynamic>{'type': 'object'},
    );
    expect(
      capabilities.validateParsedTask(
        spec,
        const <String, dynamic>{},
        targetPlatform: 'linux',
      ),
      contains('不支持目标平台 linux'),
    );
    expect(
      capabilities.validateParsedTask(
        spec,
        const <String, dynamic>{},
        targetPlatform: 'windows',
      ),
      isNull,
    );
    expect(
      capabilities.validateParsedTask(spec, const <String, dynamic>{}),
      isNull,
      reason: '目标平台未知时按清单放行，保持旧服务端兼容',
    );
  });
}

class _FakeEngine implements AutomationEngine {
  _FakeEngine(this.result);

  final AutomationRunResult result;

  @override
  Future<AutomationRunResult> run(String source, {Duration? timeout}) async =>
      result;

  @override
  void dispose() {}
}
