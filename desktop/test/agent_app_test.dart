import 'dart:io';

import 'package:do_builder/screens/agent/agent_app.dart';
import 'package:do_builder/screens/chat_page.dart';
import 'package:do_builder/screens/projects_page.dart';
import 'package:dobuilder_app_kit/services/agent/agent_daemon_bridge.dart';
import 'package:dobuilder_app_kit/services/agent/agent_runtime.dart';
import 'package:dobuilder_app_kit/services/agent/agent_settings.dart';
import 'package:dobuilder_app_kit/services/chat/chat_controller.dart';
import 'package:dobuilder_app_kit/services/git_status_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/temp_dir.dart';

/// 分身端外壳的渲染守卫。
///
/// 这里不启动任何服务：`AgentRuntime` 未 start 时 `status()` 只读配置，
/// 因此可以纯界面验证「该出现的分区都在、不该出现的入口都没有」。
class _DisabledGitRunner implements GitProcessRunner {
  const _DisabledGitRunner();

  @override
  Future<GitProcessResult> run(
    List<String> arguments, {
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 10),
    Map<String, String>? environment,
    void Function(String chunk)? onOutput,
  }) async {
    return const GitProcessResult(exitCode: 1, stdout: '', stderr: 'disabled');
  }
}

/// 已探测到「daemon 不可用」的假组合根：只摆状态，不起任何真实服务。
class _UnavailableRuntime extends AgentRuntime {
  _UnavailableRuntime({required super.settings});

  @override
  AgentDaemonProbe get daemonProbe => const AgentDaemonProbe.notRunning(
    candidates: <String>['/tmp/worker.sock'],
  );

  @override
  bool get isDaemonUnavailable => true;

  @override
  ChatController? get chatController => null;

  @override
  Future<bool> refreshDaemonPresence() async => false;
}

void main() {
  late Directory directory;
  late AgentSettings settings;
  late AgentRuntime runtime;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('agent_app_test');
    settings = AgentSettings(directory);
    runtime = AgentRuntime(
      settings: settings,
      projectGitStatus: GitStatusService(runner: const _DisabledGitRunner()),
    );
  });

  tearDown(() async {
    // Windows 上句柄关闭比 tearDown 慢几拍，重试删除才不会随机失败。
    await deleteTempDirectory(directory);
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    String? warning,
    AgentRuntime? runtimeOverride,
  }) async {
    // 默认测试视口太矮，侧栏与页面会被压扁；放大到一屏放得下整页。
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      AgentApp(
        runtime: runtimeOverride ?? runtime,
        settings: settings,
        startupWarning: warning,
      ),
    );
    // 云端页要异步读配置文件与凭据才决定显示哪个占位。真实文件 I/O 在
    // 假异步时钟下不会推进，必须借 runAsync 放行一次再继续推帧。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('分身端外壳只有分身对话、工程、任务中心、应用、插件五个分区', (tester) async {
    await pumpApp(tester);

    // 五项都在：侧栏图标与页面标题可能各出现一次。
    for (final title in <String>['分身对话', '工程', '任务中心', '应用', '插件']) {
      expect(find.text(title), findsWidgets, reason: '分身端缺少「$title」分区');
    }

    // 主力端的数据分区一个都不能出现。
    for (final forbidden in <String>[
      '日记',
      '备份',
      '保险箱',
      '相册',
      '数据大盘',
      '提醒中心',
      '音乐',
    ]) {
      expect(
        find.text(forbidden),
        findsNothing,
        reason: '分身端不应出现「$forbidden」分区',
      );
    }

    // 云端页由 ChatPage 承载：这里只断言它挂上了，具体空态/消息渲染由
    // chat_page_test 覆盖，避免在壳层测试里重复依赖聊天页的异步初始化。
    expect(find.byType(ChatPage), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('daemon 不可用时整窗进入错误态：不显示聊天页，给出错误码', (tester) async {
    // 用假 runtime 直接摆出「已探测且不可用」的终态：真 start() 会开数据库、
    // 起轮询 Timer，在 testWidgets 的假异步 zone 里既慢又容易挂住。
    final gatedRuntime = _UnavailableRuntime(settings: settings);

    await pumpApp(tester, runtimeOverride: gatedRuntime);

    // 聊天与执行都经 daemon：没有 daemon 就不给任何本地降级入口。
    expect(find.byType(ChatPage), findsNothing);
    expect(find.text('分身不可用：未连接到本机 daemon'), findsOneWidget);
    expect(find.text('AGENT_DAEMON_NOT_RUNNING'), findsOneWidget);
    expect(find.text('重新检测'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('点侧栏工程进入本机工程页，复用主力端页面但用分身自己的服务', (tester) async {
    await pumpApp(tester);

    await tester.tap(find.widgetWithText(InkWell, '工程'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();

    expect(find.byType(ProjectsPage), findsOneWidget);
    // 页面与服务都由组合根注入，数据目录落在 agent 的 projects/ 子目录。
    final page = tester.widget<ProjectsPage>(find.byType(ProjectsPage));
    expect(page.repository, same(runtime.projectRepository));
    expect(page.capabilityService, same(runtime.projectCapabilities));
    expect(page.quickTools, same(runtime.projectQuickTools));
    expect(
      page.dataDirectory,
      same(runtime.projectDataDirectory),
      reason: '工程页不得写入主力端数据目录',
    );

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('设置页从侧栏齿轮进入，只保留状态、任务与边界', (tester) async {
    await pumpApp(tester);

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    expect(find.text('DoBuilder 分身'), findsOneWidget);
    expect(find.text('运行状态'), findsOneWidget);
    expect(find.text('边界'), findsOneWidget);

    // 分身只走主终端配对：不得再出现 Worker 地址与自申领入口。
    expect(find.text('云端接入'), findsNothing);
    expect(find.text('申领并连接'), findsNothing);
    expect(find.text('重新申领终端'), findsNothing);
    expect(find.text('Worker 地址'), findsNothing);

    // 服务端只允许主终端向分身派发，「允许其他终端派发」对分身无效，不应展示。
    expect(find.text('允许其他终端派发任务'), findsNothing);

    // 分身端不再装配大模型：配置入口整块消失。
    expect(find.text('保存大模型配置'), findsNothing);
    expect(find.textContaining('Base URL'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('启动降级时在外壳顶部提示，不阻断界面', (tester) async {
    await pumpApp(tester, warning: '钥匙串主密钥不可用，终端凭据暂时无法加密保存或解密');

    expect(find.textContaining('钥匙串主密钥不可用'), findsOneWidget);
    expect(find.text('分身对话'), findsWidgets);

    await tester.pumpWidget(const SizedBox());
  });
}
