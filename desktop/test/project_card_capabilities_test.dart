import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/models/project_capability.dart';
import 'package:lgroup_app_kit/models/project_health.dart';
import 'package:lgroup_app_kit/models/project_record.dart';
import 'package:lgroup_app_kit/services/project_capability_service.dart';
import 'package:lgroup_app_kit/services/remote_version_service.dart';
import 'package:lgroup_app_kit/widgets/project_card.dart';
import 'package:lgroup_app_kit/widgets/project_status_badges.dart';

const CapabilityScript _buildScript = CapabilityScript(
  path: '.dobuilder/pack.dart',
);
const ProjectCapability _pack = ProjectCapability(
  id: 'pack',
  kind: CapabilityKind.build,
  label: '打包调试版',
  script: _buildScript,
  artifacts: ['dist/*.exe'],
);
const ProjectCapability _runDebug = ProjectCapability(
  id: 'run_debug',
  kind: CapabilityKind.run,
  label: '运行调试版',
  buildId: 'pack',
  environment: 'debug',
  artifacts: ['dist/*.exe'],
);

/// 严格模式：源码过期就不许运行，用于「验证包」这类入口。
const ProjectCapability _runBlocked = ProjectCapability(
  id: 'verify_release',
  kind: CapabilityKind.run,
  label: '验证发布包',
  buildId: 'pack',
  artifacts: ['dist/*.exe'],
  stale: RunStalePolicy.block,
);

final ProjectRecord _record = ProjectRecord(
  path: 'D:/projects/demo',
  name: 'demo',
  lastOpenedAt: DateTime(2026, 1, 1),
);

const CodeHealth _cleanCode = CodeHealth(
  state: CodeState.clean,
  branch: 'main',
  upstream: 'origin/main',
);

BuildHealth _buildHealth({
  bool ready = true,
  bool builtBefore = true,
  int envCount = 1,
}) {
  final environments = <BuildEnvHealth>[
    for (var index = 0; index < envCount; index++)
      BuildEnvHealth(
        id: index == 0 ? 'pack' : 'build.env$index',
        label: index == 0 ? '打包调试版' : '环境 $index',
        state: ready
            ? BuildEnvState.ready
            : builtBefore
            ? BuildEnvState.stale
            : BuildEnvState.never,
      ),
  ];
  return BuildHealth(environments: environments, defaultEnvironment: 'pack');
}

Future<void> _pumpCard(
  WidgetTester tester, {
  required CapabilityReadiness readiness,
  required void Function(ProjectCapability capability, {bool force}) onInvoke,
  void Function(ProjectCapability capability)? onOpenArtifact,
  void Function(ProjectCapability capability)? onStopCapability,
  ProjectHealth? health,
  ProjectRecord? record,
  ProjectCapabilities capabilities = const ProjectCapabilities([_pack]),
  Set<String> runningCapabilities = const <String>{},
  VoidCallback? onCheckRemoteVersion,
  double width = 1280,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: ProjectCard(
          record: record ?? _record,
          health:
              health ?? ProjectHealth(code: _cleanCode, build: _buildHealth()),
          capabilities: capabilities,
          readiness: readiness,
          runningCapabilities: runningCapabilities,
          onInvokeCapability: onInvoke,
          onOpenArtifact: onOpenArtifact,
          onStopCapability: onStopCapability,
          onCheckRemoteVersion: onCheckRemoteVersion,
          onTap: () {},
          onRemove: () {},
          onOpenTerminal: () {},
          onReveal: () {},
          onEditRemote: () {},
          onPush: () {},
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('构建已是最新时菜单提供打开产物与重新构建', (tester) async {
    await _pumpCard(
      tester,
      readiness: const CapabilityReadiness(upToDateBuilds: {'pack'}),
      onInvoke: (_, {force = false}) {},
    );

    await tester.tap(find.byIcon(Icons.handyman_outlined));
    await tester.pumpAndSettle();

    expect(find.text('打开打包调试版产物'), findsOneWidget);
    expect(find.text('重新打包调试版'), findsOneWidget);
  });

  testWidgets('构建过期时菜单只显示构建入口', (tester) async {
    await _pumpCard(
      tester,
      readiness: CapabilityReadiness.empty,
      onInvoke: (_, {force = false}) {},
    );

    await tester.tap(find.byIcon(Icons.handyman_outlined));
    await tester.pumpAndSettle();

    expect(find.text('打包调试版'), findsOneWidget);
    expect(find.text('重新打包调试版'), findsNothing);
  });

  testWidgets('产物还在但已过期时，菜单仍提供打开产物与构建', (tester) async {
    final opened = <String>[];
    await _pumpCard(
      tester,
      readiness: const CapabilityReadiness(availableBuilds: {'pack'}),
      onInvoke: (_, {force = false}) {},
      onOpenArtifact: (capability) => opened.add(capability.id),
    );

    await tester.tap(find.byIcon(Icons.handyman_outlined));
    await tester.pumpAndSettle();

    expect(find.text('打开打包调试版产物'), findsOneWidget);
    expect(find.text('打包调试版'), findsOneWidget);
    expect(find.text('重新打包调试版'), findsNothing);

    await tester.tap(find.text('打开打包调试版产物'));
    await tester.pumpAndSettle();
    expect(opened, ['pack']);
  });

  testWidgets('打开产物走独立回调，不触发重新构建', (tester) async {
    final invoked = <({String id, bool force})>[];
    final opened = <String>[];
    await _pumpCard(
      tester,
      readiness: const CapabilityReadiness(upToDateBuilds: {'pack'}),
      onInvoke: (capability, {force = false}) {
        invoked.add((id: capability.id, force: force));
      },
      onOpenArtifact: (capability) => opened.add(capability.id),
    );

    await tester.tap(find.byIcon(Icons.handyman_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开打包调试版产物'));
    await tester.pumpAndSettle();

    expect(opened, ['pack']);
    expect(invoked, isEmpty);
  });

  testWidgets('重新构建会带上 force 标记回调', (tester) async {
    final calls = <({String id, bool force})>[];
    await _pumpCard(
      tester,
      readiness: const CapabilityReadiness(upToDateBuilds: {'pack'}),
      onInvoke: (capability, {force = false}) {
        calls.add((id: capability.id, force: force));
      },
    );

    await tester.tap(find.byIcon(Icons.handyman_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新打包调试版'));
    await tester.pumpAndSettle();

    expect(calls, hasLength(1));
    expect(calls.single.id, 'pack');
    expect(calls.single.force, isTrue);
  });

  testWidgets('执行中的能力把构建图标换成进度并禁用菜单', (tester) async {
    await _pumpCard(
      tester,
      readiness: CapabilityReadiness.empty,
      onInvoke: (_, {force = false}) {},
      runningCapabilities: const {'pack'},
    );

    expect(find.byType(ProjectActionGroup), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('本地调试运行时进度图标可打开停止入口', (tester) async {
    final stopped = <String>[];
    await _pumpCard(
      tester,
      readiness: CapabilityReadiness.empty,
      capabilities: const ProjectCapabilities([
        _pack,
        ProjectCapability(
          id: 'serve_web',
          kind: CapabilityKind.run,
          mode: RunMode.server,
          label: '本地调试',
          script: CapabilityScript(path: '.dobuilder/serve.dart'),
          url: 'http://127.0.0.1:8081',
        ),
      ]),
      runningCapabilities: const {'serve_web'},
      onInvoke: (_, {force = false}) {},
      onStopCapability: (capability) => stopped.add(capability.id),
    );

    await tester.tap(find.byType(CircularProgressIndicator));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('停止本地调试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(stopped, ['serve_web']);
  });

  testWidgets('构建与运行是两个独立图标，源码过期不再关掉运行', (tester) async {
    await _pumpCard(
      tester,
      readiness: const CapabilityReadiness(
        upToDateBuilds: {'pack'},
        availableTargets: {'run_debug'},
      ),
      capabilities: const ProjectCapabilities([_pack, _runDebug]),
      health: ProjectHealth(
        code: _cleanCode,
        build: _buildHealth(),
        open: OpenHealth.fromCapabilities(
          const ProjectCapabilities([_pack, _runDebug]),
          const CapabilityReadiness(
            upToDateBuilds: {'pack'},
            availableTargets: {'run_debug'},
          ),
        ),
      ),
      onInvoke: (_, {force = false}) {},
    );

    final group = find.byType(ProjectActionGroup);
    expect(group, findsOneWidget);
    expect(
      find.descendant(
        of: group,
        matching: find.byIcon(Icons.handyman_outlined),
      ),
      findsOneWidget,
    );

    final runButton = tester.widget<IconButton>(
      find.byKey(const Key('project-run-button')),
    );
    expect(runButton.onPressed, isNotNull);
    expect(runButton.tooltip, '运行');
  });

  testWidgets('源码变了但产物还在，运行按钮默认可点并标注有改动', (tester) async {
    const capabilities = ProjectCapabilities([_pack, _runDebug]);
    const readiness = CapabilityReadiness(availableTargets: {'run_debug'});
    await _pumpCard(
      tester,
      readiness: readiness,
      capabilities: capabilities,
      health: ProjectHealth(
        code: _cleanCode,
        build: _buildHealth(ready: false),
        // 产物还在，但当前指纹没有重新构建。
        open: OpenHealth.fromCapabilities(capabilities, readiness),
      ),
      onInvoke: (_, {force = false}) {},
    );

    final runButton = tester.widget<IconButton>(
      find.byKey(const Key('project-run-button')),
    );
    expect(runButton.onPressed, isNotNull);
    expect(runButton.tooltip, contains('有改动'));
  });

  testWidgets('block 策略下源码过期才把运行按钮置灰', (tester) async {
    const capabilities = ProjectCapabilities([_pack, _runBlocked]);
    const readiness = CapabilityReadiness(availableTargets: {'verify_release'});
    await _pumpCard(
      tester,
      readiness: readiness,
      capabilities: capabilities,
      health: ProjectHealth(
        code: _cleanCode,
        build: _buildHealth(ready: false),
        open: OpenHealth.fromCapabilities(capabilities, readiness),
      ),
      onInvoke: (_, {force = false}) {},
    );

    final runButton = tester.widget<IconButton>(
      find.byKey(const Key('project-run-button')),
    );
    expect(runButton.onPressed, isNull);
    expect(runButton.tooltip, contains('先构建'));
  });

  testWidgets('没有产物时运行按钮置灰', (tester) async {
    const capabilities = ProjectCapabilities([_pack, _runDebug]);
    const readiness = CapabilityReadiness();
    await _pumpCard(
      tester,
      readiness: readiness,
      capabilities: capabilities,
      health: ProjectHealth(
        code: _cleanCode,
        build: _buildHealth(ready: false),
        open: OpenHealth.fromCapabilities(capabilities, readiness),
      ),
      onInvoke: (_, {force = false}) {},
    );

    final runButton = tester.widget<IconButton>(
      find.byKey(const Key('project-run-button')),
    );
    expect(runButton.onPressed, isNull);
    expect(runButton.tooltip, contains('产物尚未生成'));
  });

  testWidgets('部署启用时标题后显示部署图标并可查看详情', (tester) async {
    await _pumpCard(
      tester,
      readiness: const CapabilityReadiness(upToDateBuilds: {'pack'}),
      onInvoke: (_, {force = false}) {},
      health: ProjectHealth(
        code: _cleanCode,
        build: _buildHealth(),
        deploy: const DeployHealth(
          state: RemoteDeployState.localAhead,
          localOnly: 3,
        ),
      ),
      onCheckRemoteVersion: () {},
    );

    expect(find.byType(DeployStatusChip), findsOneWidget);
    final tooltip = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .map((tip) => tip.message ?? '')
        .firstWhere((message) => message.startsWith('部署：'));
    expect(tooltip, contains('线上落后本地 3 个提交'));
  });

  testWidgets('未启用部署时不画部署图标', (tester) async {
    await _pumpCard(
      tester,
      readiness: const CapabilityReadiness(upToDateBuilds: {'pack'}),
      onInvoke: (_, {force = false}) {},
    );

    expect(find.byType(DeployStatusChip), findsNothing);
  });

  testWidgets('窄窗口下别名、构建图标与部署图标不溢出', (tester) async {
    await _pumpCard(
      tester,
      width: 560,
      record: _record.copyWith(alias: '一个很长很长的工程别名用来验证省略效果'),
      readiness: const CapabilityReadiness(upToDateBuilds: {'pack'}),
      onInvoke: (_, {force = false}) {},
      capabilities: const ProjectCapabilities([
        _pack,
        ProjectCapability(
          id: 'run',
          kind: CapabilityKind.run,
          label: '运行',
          artifacts: ['dist/*.exe'],
        ),
        ProjectCapability(
          id: 'publish',
          kind: CapabilityKind.publish,
          label: '发布',
          script: CapabilityScript(path: '.dobuilder/publish.bat'),
        ),
      ]),
      health: ProjectHealth(
        code: _cleanCode,
        build: _buildHealth(),
        artifacts: RemoteArtifactHealth.fromCheck(null, configured: true),
        deploy: const DeployHealth(state: RemoteDeployState.notDeployed),
      ),
    );

    expect(tester.takeException(), isNull);
  });
}
