import 'dart:io';

import 'package:dobuilder_app_kit/models/agent_task_record.dart';
import 'package:dobuilder_app_kit/services/agent/agent_daemon_bridge.dart';
import 'package:dobuilder_app_kit/services/agent/agent_runtime.dart';
import 'package:dobuilder_app_kit/services/agent/agent_settings.dart';
import 'package:dobuilder_app_kit/services/chat/bot_capability_settings.dart';
import 'package:dobuilder_app_kit/services/chat/chat_service.dart';
import 'package:dobuilder_app_kit/services/chat/daemon_chat_controller.dart';
import 'package:dobuilder_app_kit/services/chat/pairing_service.dart'
    show PairingLink;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

/// 假的 daemon 控制面：只回 UI 控制台需要的快照。
class _FakeDaemonBridge extends AgentDaemonBridge {
  _FakeDaemonBridge({this.claimedLink})
    : super(socketPath: '/tmp/fake-worker.sock');

  /// 记录转交过来的配对串；为 null 时 claimPairing 返回不支持。
  final String? claimedLink;

  @override
  Future<Map<String, dynamic>> status() async => <String, dynamic>{
    'connected': true,
    'terminalId': 'term_daemon',
    'serverUrl': 'https://worker.example',
    'displayName': '常驻助手',
    'capabilities': <String>['runtime.run'],
  };

  @override
  Future<List<AgentTaskRecord>> tasks({
    String scope = 'all',
    int limit = 20,
  }) async => <AgentTaskRecord>[
    AgentTaskRecord.fromControlPlane(<String, dynamic>{
      'id': 'task_1',
      'sourceId': 'runtime.run',
      'status': '运行中',
      'detail': 'run_1',
    }),
  ];

  @override
  Future<List<String>> logLines({int limit = 100}) async => <String>[
    '20:00 [INFO] daemon 已连接',
  ];

  @override
  Future<Map<String, dynamic>> claimPairing(String link) async {
    if (claimedLink == null) {
      throw StateError('测试 daemon 未配置配对');
    }
    return <String, dynamic>{
      'terminalId': 'term_daemon_new',
      'displayName': '常驻助手',
      'restartRequired': true,
    };
  }

  /// 事件订阅在测试里不需要真连接：抛错会被组合根吞掉并降级成手动刷新。
  @override
  Future<AgentDaemonSubscription> subscribe() async {
    throw const SocketException('测试不建真实控制面连接');
  }
}

/// 分身组合根的装配守卫。
///
/// 文档 §11 要求断言「Agent 装配不出现主力端数据服务」，并在此之外补上
/// 工程能力的隔离约束：工程记录只能落在 agent 自己的 projects/ 子目录。
void main() {
  late Directory directory;
  late AgentRuntime runtime;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('agent_runtime_test');
    runtime = AgentRuntime(settings: AgentSettings(directory));
  });

  tearDown(() async {
    await runtime.dispose();
    await deleteTempDirectory(directory);
  });

  test('探测到 daemon 时不再自建 role=agent，状态/任务/日志都走控制面', () async {
    // start() 会初始化提醒库（sqflite）与任务调度，测试里用 ffi 实现。
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final bridge = _FakeDaemonBridge();
    final consoleRuntime = AgentRuntime(
      settings: AgentSettings(directory),
      probeDaemon: () async => bridge,
    );
    addTearDown(consoleRuntime.dispose);
    await consoleRuntime.start();

    expect(consoleRuntime.isDaemonConsole, isTrue);
    // 关键：没有创建 RemoteBotAgent，本机不会出现第二条 role=agent。
    expect(consoleRuntime.isRunning, isFalse);
    expect(consoleRuntime.canControlTasks, isFalse);
    // 聊天也交给 daemon：UI 用控制面控制器，进程内会话根本不建（不读本机 chat 凭据）。
    expect(consoleRuntime.chatController, isA<DaemonChatController>());
    expect(consoleRuntime.hasLocalChatSession, isFalse);

    final status = await consoleRuntime.status();
    expect(status.terminalId, 'term_daemon');
    expect(status.connected, isTrue);
    expect(status.capabilities, contains('runtime.run'));
    // 控制台显示的能力只认 daemon 快照：UI 本地能力表不是权威源，不能把
    // 尚未迁移的执行类动作伪装成 daemon 已具备的能力。
    for (final id in <String>[
      'project.push',
      'reminder.create',
      'automation.run',
      'app.invoke',
      'plugin.invoke',
    ]) {
      expect(status.capabilities, isNot(contains(id)));
    }

    expect(consoleRuntime.tasks.value, hasLength(1));
    expect(consoleRuntime.tasks.value.single.actionId, 'runtime.run');
    expect(await consoleRuntime.consoleLogs(), <String>[
      '20:00 [INFO] daemon 已连接',
    ]);

    // 控制台模式：UI 的 pair() 不再自己认领（避免第二条身份）。
    final link = PairingLink.tryParse(
      'dobuilder://pair?u=https%3A%2F%2Fworker.example&c=123456',
    );
    expect(link, isNotNull);
    await expectLater(consoleRuntime.pair(link!), throwsA(isA<StateError>()));
  });

  test('控制台模式配对转交 daemon，返回摘要并提示需重启', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final bridge = _FakeDaemonBridge(claimedLink: 'any');
    final consoleRuntime = AgentRuntime(
      settings: AgentSettings(directory),
      probeDaemon: () async => bridge,
    );
    addTearDown(consoleRuntime.dispose);
    await consoleRuntime.start();

    final link = PairingLink.tryParse(
      'dobuilder://pair?u=https%3A%2F%2Fworker.example&c=654321',
    );
    final result = await consoleRuntime.pairViaDaemon(link!);
    expect(result.terminalId, 'term_daemon_new');
    expect(result.restartRequired, isTrue);
  });

  test('内嵌执行关闭且无 daemon 时为执行暂停形态：不建 role=agent、不宣称能力', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final pausedRuntime = AgentRuntime(
      settings: AgentSettings(directory),
      probeDaemon: () async => null,
      embeddedExecutionEnabled: false,
    );
    addTearDown(pausedRuntime.dispose);
    await pausedRuntime.start();

    expect(pausedRuntime.isExecutionPaused, isTrue);
    expect(pausedRuntime.isDaemonUnavailable, isTrue);
    expect(pausedRuntime.isDaemonConsole, isFalse);
    // daemon 硬依赖：聊天也必须有 daemon，不能退回进程内会话。
    expect(pausedRuntime.chatController, isNull);
    expect(pausedRuntime.hasLocalChatSession, isFalse);
    expect(pausedRuntime.daemonErrorCode, 'AGENT_DAEMON_NOT_RUNNING');
    // 收敛形态没有执行宿主：不建 RemoteBotAgent、不假装在线。
    expect(pausedRuntime.isRunning, isFalse);
    final status = await pausedRuntime.status();
    expect(status.connected, isFalse);
    expect(status.terminalId, isEmpty);
    expect(status.capabilities, isEmpty);
    expect(pausedRuntime.tasks.value, isEmpty);
  });

  test('控制面地址存在但握手失败时给出独立错误码，不当作「没启动」', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final unreachableRuntime = AgentRuntime(
      settings: AgentSettings(directory),
      probeDaemonState: () async => const AgentDaemonProbe.unreachable(
        endpoint: '/tmp/worker.sock',
        detail: 'SocketException: Connection refused',
        candidates: <String>['/tmp/worker.sock'],
      ),
    );
    addTearDown(unreachableRuntime.dispose);
    await unreachableRuntime.start();

    expect(unreachableRuntime.isDaemonUnavailable, isTrue);
    expect(unreachableRuntime.daemonErrorCode, 'AGENT_DAEMON_UNREACHABLE');
    expect(unreachableRuntime.chatController, isNull);
    expect(unreachableRuntime.daemonProbe.endpoint, '/tmp/worker.sock');
    expect(
      unreachableRuntime.daemonProbe.detail,
      contains('Connection refused'),
    );
  });

  test('内嵌执行默认关闭：无 daemon 时不建 role=agent', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final localRuntime = AgentRuntime(
      settings: AgentSettings(directory),
      probeDaemon: () async => null,
    );
    addTearDown(localRuntime.dispose);
    await localRuntime.start();

    // 默认形态：UI 只是 daemon 的界面，不能自己再起一条执行通道。
    expect(localRuntime.embeddedExecutionEnabled, isFalse);
    expect(localRuntime.isExecutionPaused, isTrue);
    expect(localRuntime.isRunning, isFalse);
  });

  test('显式开启内嵌执行仍可作为逃生路径', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final localRuntime = AgentRuntime(
      settings: AgentSettings(directory),
      probeDaemon: () async => null,
      embeddedExecutionEnabled: true,
    );
    addTearDown(localRuntime.dispose);
    await localRuntime.start();

    expect(localRuntime.isExecutionPaused, isFalse);
    expect(localRuntime.isRunning, isTrue);
    // 没有 daemon 时聊天仍是进程内会话。
    expect(localRuntime.chatController, isA<ChatService>());
  });

  test('内嵌执行期间发现 daemon 会降级成控制台（UI 先启动的场景）', () async {
    AgentDaemonBridge? detected;
    final watchRuntime = AgentRuntime(
      settings: AgentSettings(directory),
      probeDaemon: () async => detected,
    );
    addTearDown(watchRuntime.dispose);

    expect(await watchRuntime.refreshDaemonPresence(), isFalse);
    expect(watchRuntime.isDaemonConsole, isFalse);

    // daemon 在 UI 之后才起来：下一次轮询就应该停掉内嵌执行。
    detected = _FakeDaemonBridge();
    expect(await watchRuntime.refreshDaemonPresence(), isTrue);
    expect(watchRuntime.isDaemonConsole, isTrue);
    expect(watchRuntime.isRunning, isFalse);
    expect(watchRuntime.tasks.value.single.actionId, 'runtime.run');
    expect(await watchRuntime.consoleLogs(), isNotEmpty);

    // 已在控制台：只是一次快照刷新，不会重复降级。
    expect(await watchRuntime.refreshDaemonPresence(), isTrue);
  });

  test('工程服务共享同一组实例，且全部指向 agent 的 projects/ 子目录', () {
    expect(
      runtime.projectDataDirectory.path,
      p.join(directory.path, 'projects'),
    );
    expect(
      runtime.projectRepository.dataDirectory,
      same(runtime.projectDataDirectory),
    );
    expect(
      runtime.projectCapabilities.repository,
      same(runtime.projectRepository),
    );

    // 没打开工程页也能安全释放：组合根在构造时就建好了全部工程服务。
    expect(runtime.projectQuickTools, isNotNull);
    expect(runtime.projectGitStatus, isNotNull);
    expect(runtime.projectRemoteVersions, isNotNull);
  });

  test('分身数据目录不出现主力端的数据分区', () {
    for (final name in <String>[
      'do_builder.db',
      'diary',
      'album',
      'vault_folders',
      'backup_config.json',
      'backup_state.json',
    ]) {
      expect(
        File(p.join(directory.path, name)).existsSync(),
        isFalse,
        reason: 'agent 目录不应出现主力端文件 $name',
      );
      expect(
        Directory(p.join(directory.path, name)).existsSync(),
        isFalse,
        reason: 'agent 目录不应出现主力端目录 $name',
      );
    }
  });

  test('分身端只强制普通能力，敏感能力仍默认关闭', () async {
    final settings = BotCapabilitySettings(forceAll: true);
    await settings.init(directory);
    expect(settings.isEnabled('app.invoke'), isTrue);
    expect(settings.isEnabled('device.info'), isTrue);
    expect(settings.isEnabled('system.processes'), isFalse);

    // 显式打开仍可覆盖默认值：forceAll 只是不改写 sensitive 的默认。
    await settings.setEnabled('system.processes', true);
    expect(settings.isEnabled('system.processes'), isTrue);
  });
}
