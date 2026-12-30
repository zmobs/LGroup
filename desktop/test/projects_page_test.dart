import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/data/project_groups_store.dart';
import 'package:lgroup_app_kit/data/project_repository.dart';
import 'package:lgroup_app_kit/models/git_status.dart';
import 'package:lgroup_app_kit/models/project_artifact_status.dart';
import 'package:lgroup_app_kit/models/project_capability.dart';
import 'package:lgroup_app_kit/models/project_record.dart';
import 'package:lgroup/screens/projects_page.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/git_status_service.dart';
import 'package:lgroup_app_kit/services/remote_artifact_service.dart';
import 'package:lgroup_app_kit/services/remote_version_service.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:lgroup_app_kit/widgets/project_status_badges.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeGitStatusService extends GitStatusService {
  _FakeGitStatusService(this.statuses);

  final Map<String, GitStatus> statuses;
  String? remote;
  GitOperationResult pushResult = const GitOperationResult.success(
    '已推送到 origin/main。',
  );
  GitOperationResult fetchResult = const GitOperationResult.success('已获取远端更新。');
  final List<String> savedRemoteUrls = [];
  int reads = 0;
  int forcedReads = 0;
  int pushCount = 0;
  int fetchCount = 0;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<GitStatus?> read(String projectPath, {bool force = false}) async {
    reads++;
    if (force) {
      forcedReads++;
    }
    return statuses[p.normalize(p.absolute(projectPath))];
  }

  @override
  Future<String?> readRemoteUrl(String projectPath) async => remote;

  @override
  Future<GitOperationResult> setRemoteUrl(
    String projectPath,
    String url,
  ) async {
    savedRemoteUrls.add(url);
    remote = url;
    return const GitOperationResult.success('远程仓库地址已保存。');
  }

  @override
  Future<GitOperationResult> push(
    String projectPath, {
    void Function(GitPushProgress progress)? onProgress,
  }) async {
    pushCount++;
    onProgress?.call(
      const GitPushProgress(stage: '正在上传对象', percent: 1, detail: 'done'),
    );
    return pushResult;
  }

  @override
  Future<GitOperationResult> fetch(String projectPath) async {
    fetchCount++;
    return fetchResult;
  }
}

/// 假的线上版本对比服务：不联网，按工程路径返回预设结果。
/// [gate] 非空时，check() 会先等待它完成，用于模拟「对比在途」。
class _FakeRemoteVersionService extends RemoteVersionService {
  _FakeRemoteVersionService(this.results, {this.gate});

  final Map<String, VersionCheck> results;
  final List<String> checked = [];
  final Future<void>? gate;

  @override
  Future<VersionCheck> check(String projectPath, RemoteVersion source) async {
    checked.add(projectPath);
    final gate = this.gate;
    if (gate != null) {
      await gate;
    }
    return results[projectPath] ?? VersionCheck.failure('没有预设结果');
  }
}

/// 测试用的 GitHub 产物声明；清单与预置检查结果都从这里生成，cacheKey 一致。
const ArtifactsLifecycle _artifactSource = ArtifactsLifecycle(
  repo: 'owner/repo',
  workflow: 'build.yml',
  targets: [
    ArtifactTarget(platform: 'windows', artifact: 'agent-windows'),
    ArtifactTarget(platform: 'macos', artifact: 'agent-macos'),
  ],
);

RemoteArtifactCheck _remoteArtifactCheck({
  required List<RemoteArtifactTargetState> states,
  RemoteArtifactRun? run = const RemoteArtifactRun(
    id: '123',
    url: 'https://github.com/owner/repo/actions/runs/123',
    status: 'completed',
    conclusion: 'success',
    event: 'push',
    branch: 'main',
  ),
}) {
  return RemoteArtifactCheck.success(
    sourceKey: _artifactSource.cacheKey,
    headCommit: '0123456789abcdef0123456789abcdef01234567',
    repo: 'owner/repo',
    workflow: 'build.yml',
    run: run,
    targets: [
      for (var index = 0; index < _artifactSource.targets.length; index++)
        RemoteArtifactTargetResult(
          platform: _artifactSource.targets[index].platform,
          artifact: _artifactSource.targets[index].artifact,
          state: states[index],
        ),
    ],
  );
}

/// 假的 GitHub 产物查询服务：不联网，按工程路径返回预设结果。
class _FakeRemoteArtifactService extends RemoteArtifactService {
  _FakeRemoteArtifactService(this.results);

  final Map<String, RemoteArtifactCheck> results;
  final List<String> checked = [];

  @override
  Future<RemoteArtifactCheck> check(
    String projectPath,
    ArtifactsLifecycle source,
  ) async {
    checked.add(projectPath);
    return results[projectPath] ??
        RemoteArtifactCheck.failure(
          error: '没有预设结果',
          sourceKey: source.cacheKey,
        );
  }
}

GitStatus _gitStatus(
  String root, {
  int changed = 0,
  int ahead = 0,
  int behind = 0,
  int conflicted = 0,
}) {
  return GitStatus(
    rootPath: root,
    branch: 'main',
    detached: false,
    hasCommits: true,
    upstream: 'origin/main',
    ahead: ahead,
    behind: behind,
    files: {
      for (var index = 0; index < changed; index++)
        'file$index.txt': GitFileStatus(
          path: 'file$index.txt',
          state: GitFileState.modified,
          indexStatus: '.',
          worktreeStatus: 'M',
        ),
      for (var index = 0; index < conflicted; index++)
        'conflict$index.txt': GitFileStatus(
          path: 'conflict$index.txt',
          state: GitFileState.conflicted,
          indexStatus: 'U',
          worktreeStatus: 'U',
        ),
    },
    changedDirectories: const {},
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
  }
}

Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40; i++) {
    if (finder.evaluate().isNotEmpty) {
      return;
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}

/// 定位某个工程卡片上的图标按钮，避免多个卡片共用同一 tooltip 时点错。
Finder _cardAction(String projectName, String tooltip) {
  final card = find
      .ancestor(of: find.text(projectName), matching: find.byType(Material))
      .first;
  return find.descendant(of: card, matching: find.byTooltip(tooltip));
}

/// 卡片上的推送按钮，便于断言是否被置灰。
IconButton _cardPushButton(WidgetTester tester, String projectName) {
  final card = find
      .ancestor(of: find.text(projectName), matching: find.byType(Material))
      .first;
  return tester.widget<IconButton>(
    find.descendant(
      of: card,
      matching: find.widgetWithIcon(IconButton, Icons.cloud_upload_outlined),
    ),
  );
}

/// 读取某张卡片上部署图标的 hover 详情，用于断言线上对比结论。
String _deployTooltipFor(WidgetTester tester, String projectName) {
  final card = find
      .ancestor(of: find.text(projectName), matching: find.byType(Material))
      .first;
  final chip = find.descendant(
    of: card,
    matching: find.byType(DeployStatusChip),
  );
  final tooltips = tester.widgetList<Tooltip>(
    find.descendant(of: chip, matching: find.byType(Tooltip)),
  );
  return tooltips.first.message ?? '';
}

String _artifactTooltipFor(WidgetTester tester, String projectName) {
  final card = find
      .ancestor(of: find.text(projectName), matching: find.byType(Material))
      .first;
  final chip = find.descendant(
    of: card,
    matching: find.byType(RemoteArtifactChip),
  );
  final tooltips = tester.widgetList<Tooltip>(
    find.descendant(of: chip, matching: find.byType(Tooltip)),
  );
  return tooltips.first.message ?? '';
}

void main() {
  late Directory temp;
  late Directory cleanDir;
  late Directory dirtyDir;
  late String ghostPath;
  late ProjectRepository repository;
  late _FakeGitStatusService git;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('do_builder_projects_page_');
    cleanDir = await Directory(p.join(temp.path, 'clean')).create();
    dirtyDir = await Directory(p.join(temp.path, 'dirty')).create();
    // 指向一个从来不存在的目录，模拟被外部删除的工程。
    ghostPath = p.join(temp.path, 'ghost');
    repository = ProjectRepository(Directory(p.join(temp.path, 'data')));
    await repository.replaceAll([
      ProjectRecord(
        path: cleanDir.path,
        name: 'clean',
        lastOpenedAt: DateTime(2026, 10, 29),
      ),
      ProjectRecord(
        path: dirtyDir.path,
        name: 'dirty',
        lastOpenedAt: DateTime(2026, 10, 28),
      ),
    ]);
    git = _FakeGitStatusService({
      cleanDir.path: _gitStatus(cleanDir.path),
      dirtyDir.path: _gitStatus(dirtyDir.path, changed: 2),
    });
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    bool isActive = true,
    RemoteVersionService? remoteVersionService,
    RemoteArtifactService? remoteArtifactService,
    AccountController? account,
    Size size = const Size(1280, 900),
    PaneRole? paneRole,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final page = ProjectsPage(
      repository: repository,
      gitStatusService: git,
      isActive: isActive,
      account: account,
      remoteVersionService: remoteVersionService,
      remoteArtifactService: remoteArtifactService,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: paneRole == null
              ? page
              : PaneViewport(paneRole: paneRole, child: page),
        ),
      ),
    );
    // 分组默认收起，卡片可能不在树上；等顶部副标题从「0 个工程」变成真实数量，
    // 确保列表与分组都已完成首次加载。
    await _pumpUntil(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            (widget.data?.contains('个工程') ?? false) &&
            !(widget.data?.startsWith('0 ') ?? false),
      ),
    );
  }

  testWidgets('工程页在副屏窄栏（360/420/460）无溢出且工程可见', (tester) async {
    await pumpPage(tester, size: const Size(360, 720), paneRole: PaneRole.side);
    expect(find.text('工程'), findsOneWidget);
    expect(find.text('clean'), findsOneWidget);
    expect(tester.takeException(), isNull);

    for (final width in <double>[420, 460]) {
      tester.view.physicalSize = Size(width, 720);
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '副屏宽度 $width 下出现布局异常');
    }
  });

  testWidgets('renders projects under saved groups, including empty ones', (
    tester,
  ) async {
    // 真实文件 IO 必须放进 runAsync，否则会卡在 testWidgets 的假时钟里。
    await tester.runAsync(() async {
      await ProjectGroupsStore(repository.dataDirectory)
          .save(['Story', 'Empty']);
      await repository.replaceAll([
        ProjectRecord(
          path: cleanDir.path,
          name: 'clean',
          lastOpenedAt: DateTime(2026, 10, 29),
          group: 'Story',
        ),
        ProjectRecord(
          path: dirtyDir.path,
          name: 'dirty',
          lastOpenedAt: DateTime(2026, 10, 28),
          group: 'Story',
        ),
      ]);
    });

    await pumpPage(tester);

    expect(find.text('Story'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Empty'), findsOneWidget);
    expect(find.text('未分组'), findsNothing);
  });

  testWidgets('expands the first group by default and toggles on tap', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await ProjectGroupsStore(repository.dataDirectory).save(['Story']);
      await repository.replaceAll([
        ProjectRecord(
          path: cleanDir.path,
          name: 'clean',
          lastOpenedAt: DateTime(2026, 10, 29),
          group: 'Story',
        ),
        ProjectRecord(
          path: dirtyDir.path,
          name: 'dirty',
          lastOpenedAt: DateTime(2026, 10, 28),
          group: 'Story',
        ),
      ]);
    });

    await pumpPage(tester);

    // 第一个分组默认展开，组内卡片直接可见。
    expect(find.text('Story'), findsOneWidget);
    expect(find.text('clean'), findsOneWidget);
    expect(find.text('dirty'), findsOneWidget);

    // 点一次收起。
    await tester.tap(find.text('Story'));
    await tester.pumpAndSettle();

    expect(find.text('clean'), findsNothing);
    expect(find.text('dirty'), findsNothing);

    // 再点一次重新展开。
    await tester.tap(find.text('Story'));
    await tester.pumpAndSettle();

    expect(find.text('clean'), findsOneWidget);
    expect(find.text('dirty'), findsOneWidget);
  });

  testWidgets('collapses the ungrouped bucket like any other group', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await ProjectGroupsStore(repository.dataDirectory).save(['Story']);
      await repository.replaceAll([
        ProjectRecord(
          path: cleanDir.path,
          name: 'clean',
          lastOpenedAt: DateTime(2026, 10, 29),
          group: 'Story',
        ),
        ProjectRecord(
          path: dirtyDir.path,
          name: 'dirty',
          lastOpenedAt: DateTime(2026, 10, 28),
        ),
      ]);
    });

    await pumpPage(tester);

    expect(find.text('未分组'), findsOneWidget);
    expect(find.text('dirty'), findsNothing);

    await tester.tap(find.text('未分组'));
    await tester.pumpAndSettle();

    expect(find.text('dirty'), findsOneWidget);
  });

  testWidgets('keeps projects flat when no group is defined', (tester) async {
    await pumpPage(tester);

    // 没有分组时列表没有标题行，工程直接铺开。
    expect(find.text('未分组'), findsNothing);
    expect(find.text('clean'), findsOneWidget);
    expect(find.text('dirty'), findsOneWidget);
  });

  testWidgets('工程卡片展示远程地址对应的 Git 服务商标识', (tester) async {
    git.remote = 'git@github.com:acme/demo.git';
    await pumpPage(tester);
    await _settle(tester);

    expect(find.text('GitHub'), findsWidgets);
  });

  group('分组内打开与拖放工程', () {
    Future<void> seedGroups(WidgetTester tester) async {
      await tester.runAsync(() async {
        await ProjectGroupsStore(repository.dataDirectory).save(['Story']);
        await repository.replaceAll([
          ProjectRecord(
            path: cleanDir.path,
            name: 'clean',
            lastOpenedAt: DateTime(2026, 10, 29),
            group: 'Story',
          ),
          ProjectRecord(
            path: dirtyDir.path,
            name: 'dirty',
            lastOpenedAt: DateTime(2026, 10, 28),
          ),
        ]);
      });
    }

    /// 等真实文件 IO 把 [name] 的分组写成 [expected]。
    ///
    /// 放置后改分组要落盘：必须放进 runAsync 轮询，否则会卡在 testWidgets 的
    /// 假时钟里，断言读到的还是旧记录。
    Future<void> waitForGroup(
      WidgetTester tester,
      String name,
      String expected,
    ) async {
      final done = await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (DateTime.now().isBefore(deadline)) {
          final latest = await repository.load();
          if (latest.firstWhere((item) => item.name == name).group ==
              expected) {
            return true;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        return false;
      });
      expect(done, isTrue, reason: '等待「$name」移入「$expected」超时');
    }

    /// 直接触发目标分组的放置回调，等价于把工程卡片拖到该分组上。
    Future<void> dropRecordIntoGroup(
      WidgetTester tester,
      String name,
      int targetIndex,
    ) async {
      final records = await tester.runAsync(() => repository.load());
      final record = records!.firstWhere((item) => item.name == name);
      final target = tester.widget<DragTarget<ProjectDragData>>(
        find.byType(DragTarget<ProjectDragData>).at(targetIndex),
      );
      await tester.runAsync(() async {
        target.onAcceptWithDetails?.call(
          DragTargetDetails<ProjectDragData>(
            data: ProjectDragData.local(record),
            offset: Offset.zero,
          ),
        );
      });
      await tester.pumpAndSettle();
    }

    testWidgets('每个分组都提供「在此分组打开工程」入口', (tester) async {
      await seedGroups(tester);
      await pumpPage(tester);

      // Story 与未分组各一个入口。
      expect(find.byTooltip('在此分组打开工程'), findsNWidgets(2));
      // 卡片可拖动；默认只展开第一个分组。
      expect(find.byType(Draggable<ProjectDragData>), findsOneWidget);
      await tester.tap(find.text('未分组'));
      await tester.pumpAndSettle();
      expect(find.byType(Draggable<ProjectDragData>), findsNWidgets(2));
    });

    testWidgets('拖动工程到已有分组需二次确认后改归属', (tester) async {
      await seedGroups(tester);
      await pumpPage(tester);
      await tester.tap(find.text('未分组'));
      await tester.pumpAndSettle();

      await dropRecordIntoGroup(tester, 'dirty', 0);
      expect(find.text('移动工程分组？'), findsOneWidget);
      expect(find.textContaining('从「未分组」移动到「Story」'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, '移动'));
      await tester.pumpAndSettle();
      await waitForGroup(tester, 'dirty', 'Story');

      final records = await tester.runAsync(() => repository.load());
      expect(
        records!.firstWhere((item) => item.name == 'dirty').group,
        'Story',
      );
    });

    testWidgets('取消拖动确认框不改变工程分组', (tester) async {
      await seedGroups(tester);
      await pumpPage(tester);
      await tester.tap(find.text('未分组'));
      await tester.pumpAndSettle();

      await dropRecordIntoGroup(tester, 'dirty', 0);
      expect(find.text('移动工程分组？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      final records = await tester.runAsync(() => repository.load());
      expect(records!.firstWhere((item) => item.name == 'dirty').group, '');
    });

    testWidgets('鼠标把卡片拖到分组标题上就改归属', (tester) async {
      await seedGroups(tester);
      await pumpPage(tester);
      await tester.tap(find.text('未分组'));
      await tester.pumpAndSettle();

      // 桌面端按下即拖：一次指针拖拽把「dirty」拖到 Story 分组标题上。
      final from = tester.getCenter(find.text('dirty'));
      final to = tester.getCenter(find.text('Story'));
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveTo(to);
      await tester.pump();
      // 抬手会触发落盘，放进 runAsync 让真实文件 IO 能跑完。
      await tester.runAsync(() async {
        await gesture.up();
      });
      await tester.pumpAndSettle();
      expect(find.text('移动工程分组？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '移动'));
      await tester.pumpAndSettle();

      await waitForGroup(tester, 'dirty', 'Story');
    });

    testWidgets('收起的分组也能接住拖放', (tester) async {
      await seedGroups(tester);
      await pumpPage(tester);

      // 未分组默认收起，拖放目标是第 2 个；落入后工程回到未分组。
      await dropRecordIntoGroup(tester, 'clean', 1);
      expect(find.text('移动工程分组？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '移动'));
      await tester.pumpAndSettle();
      await waitForGroup(tester, 'clean', '');

      // 落入收起的分组后自动展开，工程不会「看起来消失」。
      await tester.pumpAndSettle();
      expect(find.text('clean'), findsOneWidget);

      final records = await tester.runAsync(() => repository.load());
      expect(records!.firstWhere((item) => item.name == 'clean').group, '');
    });
  });

  testWidgets('代码状态是主状态：冲突压过待推送与改动', (tester) async {
    git.statuses[dirtyDir.path] = _gitStatus(
      dirtyDir.path,
      changed: 2,
      conflicted: 1,
      ahead: 2,
    );
    await pumpPage(tester);

    // 冲突文件也计入改动，但结论优先报冲突。
    expect(find.textContaining('冲突 1'), findsOneWidget);
    // 冲突不影响推送入口本身。
    expect(_cardPushButton(tester, 'dirty').onPressed, isNotNull);
  });

  testWidgets('refreshes the git statuses when the button is pressed', (
    tester,
  ) async {
    await pumpPage(tester);
    final before = git.forcedReads;

    await tester.tap(find.byTooltip('刷新：Git 状态、构建能力、GitHub 产物与线上版本对比'));
    await _settle(tester);

    expect(git.forcedReads, greaterThan(before));
    // 摘要行里带出改动数。
    expect(find.textContaining('2 处更改'), findsOneWidget);
  });

  testWidgets('refreshes once when the projects tab becomes visible', (
    tester,
  ) async {
    await pumpPage(tester, isActive: false);
    final before = git.forcedReads;

    await pumpPage(tester, isActive: true);
    await _settle(tester);

    expect(git.forcedReads, greaterThan(before));
  });

  testWidgets('shows push and more actions on each git project', (
    tester,
  ) async {
    await pumpPage(tester);

    // 顶部操作栏也各有一个同名图标，断言必须限定在卡片内部。
    for (final name in ['clean', 'dirty']) {
      final card = find
          .ancestor(of: find.text(name), matching: find.byType(Material))
          .first;
      expect(
        find.descendant(
          of: card,
          matching: find.byIcon(Icons.more_horiz_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: card,
          matching: find.byIcon(Icons.cloud_upload_outlined),
        ),
        findsOneWidget,
      );
    }
    expect(find.text('一键推送'), findsNothing);
  });

  testWidgets('offers only the external terminal action', (tester) async {
    await pumpPage(tester);

    final card = find
        .ancestor(of: find.text('clean'), matching: find.byType(Material))
        .first;
    await tester.tap(
      find.descendant(
        of: card,
        matching: find.byIcon(Icons.more_horiz_rounded),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('在外部终端中打开'), findsOneWidget);
    expect(find.text('在内置终端中打开'), findsNothing);
  });

  testWidgets('disables push when there is nothing to push', (tester) async {
    git.statuses[dirtyDir.path] = _gitStatus(
      dirtyDir.path,
      changed: 2,
      ahead: 1,
    );
    await pumpPage(tester);

    expect(_cardPushButton(tester, 'clean').onPressed, isNull);
    expect(_cardPushButton(tester, 'dirty').onPressed, isNotNull);
  });

  testWidgets('领先与落后提交数并入状态摘要文本', (tester) async {
    git.statuses[dirtyDir.path] = _gitStatus(
      dirtyDir.path,
      changed: 2,
      ahead: 3,
      behind: 1,
    );
    await pumpPage(tester);

    // 不再单独画同步徽标，而是把 ↑3 ↓1 收进状态行摘要。
    expect(find.textContaining('↑3'), findsOneWidget);
    expect(find.textContaining('↓1'), findsOneWidget);
  });

  testWidgets('shows a batch push hint and pushes every pending project', (
    tester,
  ) async {
    git
      ..remote = 'https://example.com/repo.git'
      ..statuses[cleanDir.path] = _gitStatus(cleanDir.path, ahead: 1)
      ..statuses[dirtyDir.path] = _gitStatus(
        dirtyDir.path,
        changed: 2,
        ahead: 2,
      );
    await pumpPage(tester);

    expect(find.text('2 个工程有未推送的提交'), findsOneWidget);

    await tester.tap(find.text('一键推送'));
    await _pumpUntil(tester, find.text('部分工程有未提交的更改'));

    await tester.tap(find.text('继续推送'));
    await _pumpUntil(tester, find.text('已推送 2 个工程。'));

    expect(git.pushCount, 2);
  });

  testWidgets('saves the origin url from the project list', (tester) async {
    git.remote = 'https://old.example.com/a.git';
    await pumpPage(tester);

    final card = find
        .ancestor(of: find.text('clean'), matching: find.byType(Material))
        .first;
    await tester.tap(
      find.descendant(
        of: card,
        matching: find.byIcon(Icons.more_horiz_rounded),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置远程仓库'));
    await _pumpUntil(tester, find.text('远程仓库'));

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, 'https://old.example.com/a.git');

    await tester.enterText(
      find.byType(TextField),
      'git@example.com:team/repo.git',
    );
    await tester.tap(find.text('保存'));
    await _pumpUntil(tester, find.text('远程仓库地址已保存。'));

    expect(git.savedRemoteUrls, ['git@example.com:team/repo.git']);
  });

  testWidgets('opens the remote dialog before pushing without a remote', (
    tester,
  ) async {
    git.statuses[cleanDir.path] = _gitStatus(cleanDir.path, ahead: 1);
    await pumpPage(tester);

    await tester.tap(_cardAction('clean', '推送'));
    await _pumpUntil(tester, find.text('远程仓库'));

    expect(git.pushCount, 0);
    expect(find.text('尚未设置远程仓库地址，请先设置。'), findsOneWidget);
  });

  testWidgets('pushes a clean project from the list', (tester) async {
    git
      ..remote = 'https://example.com/repo.git'
      ..statuses[cleanDir.path] = _gitStatus(cleanDir.path, ahead: 1);
    await pumpPage(tester);

    await tester.tap(_cardAction('clean', '推送'));
    await _pumpUntil(tester, find.text('已推送到 origin/main。'));

    expect(git.pushCount, 1);
  });

  testWidgets('shows the push failure message', (tester) async {
    git
      ..remote = 'https://example.com/repo.git'
      ..statuses[cleanDir.path] = _gitStatus(cleanDir.path, ahead: 1)
      ..pushResult = const GitOperationResult.failure('推送失败：远程仓库认证未通过。');
    await pumpPage(tester);

    await tester.tap(_cardAction('clean', '推送'));
    await _pumpUntil(tester, find.text('推送失败：远程仓库认证未通过。'));

    expect(git.pushCount, 1);
  });

  group('获取远端更新', () {
    testWidgets('从卡片菜单获取远端更新，成功后重读该工程的状态', (tester) async {
      git.remote = 'https://example.com/repo.git';
      await pumpPage(tester);
      await _settle(tester);
      final before = git.forcedReads;

      await tester.tap(_cardAction('clean', '更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('获取远端更新'));
      await _pumpUntil(tester, find.text('已获取远端更新。'));

      expect(git.fetchCount, 1);
      expect(git.forcedReads, greaterThan(before));
    });

    testWidgets('获取失败时给出失败原因', (tester) async {
      git
        ..remote = 'https://example.com/repo.git'
        ..fetchResult = const GitOperationResult.failure('获取失败：远程仓库认证未通过。');
      await pumpPage(tester);
      await _settle(tester);

      await tester.tap(_cardAction('clean', '更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('获取远端更新'));
      await _pumpUntil(tester, find.text('获取失败：远程仓库认证未通过。'));

      expect(git.fetchCount, 1);
    });
  });

  testWidgets('asks before pushing a dirty project', (tester) async {
    git
      ..remote = 'https://example.com/repo.git'
      ..statuses[dirtyDir.path] = _gitStatus(
        dirtyDir.path,
        changed: 2,
        ahead: 1,
      );
    await pumpPage(tester);

    await tester.tap(_cardAction('dirty', '推送'));
    await _pumpUntil(tester, find.text('工作区有未提交的更改'));

    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(git.pushCount, 0);

    await tester.tap(_cardAction('dirty', '推送'));
    await _pumpUntil(tester, find.text('继续推送'));
    await tester.tap(find.text('继续推送'));
    await _pumpUntil(tester, find.text('已推送到 origin/main。'));

    expect(git.pushCount, 1);
  });

  group('工程别名', () {
    testWidgets('从卡片菜单设置别名，列表展示别名与原目录名', (tester) async {
      await pumpPage(tester);

      await tester.tap(_cardAction('clean', '更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置别名…'));
      await tester.pumpAndSettle();

      expect(find.text('设置工程别名'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '示例别名');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('设置工程别名'), findsNothing);

      // 等列表刷新出别名（对话框里的同名输入框已被移除，不会提前命中）。
      await _pumpUntil(tester, find.textContaining('示例别名'));

      // 标题换成别名，原目录名以灰色小字紧跟其后，和标题左对齐。
      final title = tester.widget<Text>(find.textContaining('示例别名'));
      final plain = title.textSpan?.toPlainText() ?? title.data ?? '';
      expect(plain, contains('示例别名'));
      expect(plain, contains('clean'));

      final aliases = <String, String>{};
      await tester.runAsync(() async {
        for (final record in await repository.load()) {
          aliases[record.path] = record.alias;
        }
      });
      expect(aliases[cleanDir.path], '示例别名');
    });

    testWidgets('打开工程后工作区标题显示别名', (tester) async {
      await tester.runAsync(() async {
        await repository.replaceAll([
          ProjectRecord(
            path: cleanDir.path,
            name: 'clean',
            lastOpenedAt: DateTime(2026, 10, 29),
            alias: '示例别名',
          ),
        ]);
      });

      await pumpPage(tester);

      await tester.tap(find.textContaining('示例别名'));
      await _pumpUntil(tester, find.byTooltip('返回工程列表'));

      expect(find.text('示例别名'), findsOneWidget);
    });
  });

  group('目录被外部删除的工程', () {
    /// 造一个指向不存在目录的记录。
    Future<void> seedGhost(WidgetTester tester) async {
      await tester.runAsync(() async {
        await repository.replaceAll([
          ProjectRecord(
            path: cleanDir.path,
            name: 'clean',
            lastOpenedAt: DateTime(2026, 10, 29),
          ),
          ProjectRecord(
            path: ghostPath,
            name: 'ghost',
            lastOpenedAt: DateTime(2026, 10, 28),
          ),
        ]);
      });
    }

    Future<List<String>> storedPaths(WidgetTester tester) async {
      final paths = <String>[];
      await tester.runAsync(() async {
        paths.addAll((await repository.load()).map((record) => record.path));
      });
      return paths;
    }

    testWidgets('提示用户清理，并移除失效记录', (tester) async {
      await seedGhost(tester);
      await pumpPage(tester);
      await _settle(tester);

      await _pumpUntil(tester, find.text('有 1 个工程目录已不存在'));
      expect(find.text('移除记录'), findsOneWidget);
      expect(find.text('移除记录只会清理应用里的历史记录，不会删除磁盘上的任何文件。'), findsOneWidget);

      await tester.tap(find.text('移除记录'));
      // 等到提示条出现，说明移除动作已经落盘，再断言记录内容。
      await _pumpUntil(tester, find.text('已移除 1 条失效的工程记录。'));

      expect(await storedPaths(tester), isNot(contains(ghostPath)));
      expect(await storedPaths(tester), contains(cleanDir.path));
    });

    testWidgets('选择稍后处理时保留记录', (tester) async {
      await seedGhost(tester);
      await pumpPage(tester);
      await _settle(tester);

      await _pumpUntil(tester, find.text('有 1 个工程目录已不存在'));
      await tester.tap(find.text('稍后处理'));
      await _settle(tester);

      expect(find.text('有 1 个工程目录已不存在'), findsNothing);
      expect(await storedPaths(tester), contains(ghostPath));
    });

    testWidgets('卡片标记目录失效，点击卡片时询问而不是直接删记录', (tester) async {
      await seedGhost(tester);
      await pumpPage(tester);
      await _settle(tester);

      // 先关掉加载时的自动提示。
      await _pumpUntil(tester, find.text('有 1 个工程目录已不存在'));
      await tester.tap(find.text('稍后处理'));
      await _settle(tester);

      expect(find.text('目录不存在，可能已被删除或移动'), findsOneWidget);

      await tester.tap(find.text('ghost'));
      await _settle(tester);

      await _pumpUntil(tester, find.text('有 1 个工程目录已不存在'));
      await tester.tap(find.text('稍后处理'));
      await _settle(tester);

      // 记录还在，没有被悄悄删掉。
      expect(await storedPaths(tester), contains(ghostPath));
    });
  });

  group('从卡片移除工程记录', () {
    Future<List<String>> storedPaths(WidgetTester tester) async {
      final paths = <String>[];
      await tester.runAsync(() async {
        paths.addAll((await repository.load()).map((record) => record.path));
      });
      return paths;
    }

    testWidgets('先确认再移除，取消时保留记录', (tester) async {
      await pumpPage(tester);
      await _settle(tester);

      await tester.tap(_cardAction('clean', '更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从记录中移除'));
      await tester.pumpAndSettle();

      // 弹窗写明只解除本机绑定、不动磁盘上的文件。
      expect(find.text('从本机移除这个工程？'), findsOneWidget);
      expect(find.textContaining('磁盘上的文件不会被删除'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();

      expect(find.text('从本机移除这个工程？'), findsNothing);
      expect(await storedPaths(tester), contains(cleanDir.path));

      // 再来一次并确认，记录才会被移除。
      await tester.tap(_cardAction('clean', '更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从记录中移除'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '移除'));
      await _pumpUntil(tester, find.text('已解除「clean」的本地关联'));

      expect(await storedPaths(tester), isNot(contains(cleanDir.path)));
    });
  });

  group('线上版本对比', () {
    Future<void> writeManifest(
      WidgetTester tester,
      Directory project, {
      required bool withRemote,
    }) async {
      await tester.runAsync(() async {
        final dir = Directory(p.join(project.path, '.dobuilder'));
        await dir.create(recursive: true);
        await File(p.join(dir.path, 'capabilities.json')).writeAsString(
          jsonEncode({
            'version': 1,
            if (withRemote)
              'remoteVersion': {
                'scheme': 'file',
                'url': 'https://example.com/version.json',
              },
            'capabilities': [
              {
                'id': 'run_debug',
                'kind': 'run',
                'label': '运行调试版',
                'artifacts': ['dist/*.exe'],
              },
            ],
          }),
        );
      });
    }

    testWidgets('加载列表后自动对比，一致时部署图标给出已一致结论', (tester) async {
      await writeManifest(tester, cleanDir, withRemote: true);
      final remote = _FakeRemoteVersionService({
        cleanDir.path: VersionCheck.success(
          status: VersionStatus.synced,
          remoteCommit: 'aaaaaaa1111111',
          localCommit: 'aaaaaaa1111111',
        ),
      });

      await pumpPage(tester, remoteVersionService: remote);

      // clean 卡片在未对比前也已是「已就绪」，不能用它当对比完成的信号，
      // 这里轮询直到线上对比真正发生。
      for (var i = 0; i < 40 && !remote.checked.contains(cleanDir.path); i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pump();
      }

      // 对比确实发生了，结论收在部署图标的 hover 里。
      expect(remote.checked, contains(cleanDir.path));
      expect(_deployTooltipFor(tester, 'clean'), contains('本地 commit 一致'));
    });

    testWidgets('远端没有版本信息时部署图标标出未部署', (tester) async {
      await writeManifest(tester, cleanDir, withRemote: true);
      final remote = _FakeRemoteVersionService({
        cleanDir.path: VersionCheck.failure(
          '远端没有版本信息（HTTP 404），可能尚未部署。',
          notDeployed: true,
        ),
      });

      await pumpPage(tester, remoteVersionService: remote);
      await _pumpUntil(tester, find.byType(DeployStatusChip));

      expect(_deployTooltipFor(tester, 'clean'), contains('可能尚未部署'));
    });

    testWidgets('没有声明 remoteVersion 的工程不参与对比', (tester) async {
      await writeManifest(tester, cleanDir, withRemote: false);
      final remote = _FakeRemoteVersionService(const {});

      await pumpPage(tester, remoteVersionService: remote);
      await _settle(tester);

      expect(remote.checked, isEmpty);
      expect(find.byType(DeployStatusChip), findsNothing);
    });

    testWidgets('刷新按钮的转圈覆盖线上对比，对比在途时保持刷新中', (tester) async {
      await writeManifest(tester, cleanDir, withRemote: true);
      final gate = Completer<void>();
      final remote = _FakeRemoteVersionService({
        cleanDir.path: VersionCheck.success(
          status: VersionStatus.synced,
          remoteCommit: 'aaaaaaa1111111',
          localCommit: 'aaaaaaa1111111',
        ),
      }, gate: gate.future);

      await pumpPage(tester, remoteVersionService: remote);

      // 首轮自动对比已在途（卡在 gate 上）。
      for (var i = 0; i < 40 && !remote.checked.contains(cleanDir.path); i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pump();
      }
      expect(remote.checked, contains(cleanDir.path));

      // 点击刷新：即便 Git 早已读完，只要线上对比还没结束，按钮必须仍在转圈。
      final refreshButton = find.byTooltip('刷新：Git 状态、构建能力、GitHub 产物与线上版本对比');
      await tester.tap(refreshButton);
      await tester.pump();
      expect(
        find.descendant(
          of: refreshButton,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.refresh_rounded), findsNothing);

      // 放行对比后，转圈才结束、按钮恢复可点。
      gate.complete();
      for (
        var i = 0;
        i < 40 &&
            find
                .descendant(
                  of: refreshButton,
                  matching: find.byType(CircularProgressIndicator),
                )
                .evaluate()
                .isNotEmpty;
        i++
      ) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pump();
      }

      expect(
        find.descendant(
          of: refreshButton,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
      );
      expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
    });

    testWidgets('待 fetch 时弹窗里可直接获取远端更新并重新对比', (tester) async {
      await writeManifest(tester, cleanDir, withRemote: true);
      final remote = _FakeRemoteVersionService({
        cleanDir.path: VersionCheck.success(
          status: VersionStatus.remoteNotInLocal,
          remoteCommit: 'bbbbbbb2222222',
          localCommit: 'aaaaaaa1111111',
        ),
      });
      git.remote = 'https://example.com/repo.git';

      await pumpPage(tester, remoteVersionService: remote);
      // 部署图标加载完才可点；它同时也是「能力清单与线上对比都就绪」的信号。
      await _pumpUntil(tester, find.byType(DeployStatusChip));

      await tester.tap(find.byType(DeployStatusChip));
      await _pumpUntil(tester, find.text('「clean」线上版本'));

      // 「待 fetch」的弹窗里直接给修复入口，不要求用户去外部工具。
      expect(find.textContaining('点「获取远端更新」后重试'), findsOneWidget);
      final checksBefore = remote.checked.length;
      await tester.tap(find.text('获取远端更新'));

      await _pumpUntil(tester, find.text('已获取远端更新。'));
      // fetch 后重新对比并再次打开弹窗，徽标与弹窗都不再停留在旧结论。
      await _pumpUntil(tester, find.text('「clean」线上版本'));

      expect(git.fetchCount, 1);
      expect(remote.checked.length, greaterThan(checksBefore));
    });
  });

  group('GitHub 产物', () {
    Future<void> writeArtifactManifest(
      WidgetTester tester,
      Directory project,
    ) async {
      await tester.runAsync(() async {
        final dir = Directory(p.join(project.path, '.dobuilder'));
        await dir.create(recursive: true);
        await File(p.join(dir.path, 'capabilities.json')).writeAsString(
          jsonEncode({
            'version': 3,
            'lifecycle': {'artifacts': _artifactSource.toJson()},
          }),
        );
      });
    }

    Future<void> waitForArtifactCheck(
      WidgetTester tester,
      _FakeRemoteArtifactService remote,
      String path,
    ) async {
      for (var i = 0; i < 40 && !remote.checked.contains(path); i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pump();
      }
      expect(remote.checked, contains(path));
    }

    Future<void> waitForArtifactTooltip(
      WidgetTester tester,
      _FakeRemoteArtifactService remote,
      String projectName,
      String path,
      String expected,
    ) async {
      await _pumpUntil(tester, find.byType(RemoteArtifactChip));
      await waitForArtifactCheck(tester, remote, path);
      var tooltip = _artifactTooltipFor(tester, projectName);
      for (var i = 0; i < 40 && !tooltip.contains(expected); i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pump();
        tooltip = _artifactTooltipFor(tester, projectName);
      }
      expect(tooltip, contains(expected));
    }

    testWidgets('加载列表后后台检查，卡片徽标显示多平台齐全度', (tester) async {
      await writeArtifactManifest(tester, cleanDir);
      final remote = _FakeRemoteArtifactService({
        cleanDir.path: _remoteArtifactCheck(
          states: const [
            RemoteArtifactTargetState.ready,
            RemoteArtifactTargetState.ready,
          ],
        ),
      });

      await pumpPage(tester, remoteArtifactService: remote);
      await waitForArtifactTooltip(
        tester,
        remote,
        'clean',
        cleanDir.path,
        '已构建',
      );

      final tooltip = _artifactTooltipFor(tester, 'clean');
      expect(remote.checked, [cleanDir.path]);
      expect(tooltip, contains('GitHub 产物：'));
      expect(tooltip, contains('windows 已构建'));
      expect(tooltip, contains('macos 已构建'));
      final chip = tester.widget<RemoteArtifactChip>(
        find.byType(RemoteArtifactChip),
      );
      expect(chip.artifacts.chipLabel, '2/2');
    });

    testWidgets('没有声明 lifecycle.artifacts 的工程不触发检查', (tester) async {
      final remote = _FakeRemoteArtifactService(const {});

      await pumpPage(tester, remoteArtifactService: remote);
      await _settle(tester);

      expect(remote.checked, isEmpty);
      expect(find.byType(RemoteArtifactChip), findsNothing);
    });

    testWidgets('点击卡片徽标打开详情弹窗，列出每个平台状态', (tester) async {
      await writeArtifactManifest(tester, cleanDir);
      final remote = _FakeRemoteArtifactService({
        cleanDir.path: _remoteArtifactCheck(
          states: const [
            RemoteArtifactTargetState.ready,
            RemoteArtifactTargetState.missing,
          ],
        ),
      });

      await pumpPage(tester, remoteArtifactService: remote);
      await waitForArtifactTooltip(
        tester,
        remote,
        'clean',
        cleanDir.path,
        '缺少产物',
      );
      await tester.tap(find.byType(RemoteArtifactChip));
      await tester.pumpAndSettle();

      expect(find.text('「clean」GitHub 产物'), findsOneWidget);
      expect(find.text('windows'), findsOneWidget);
      expect(find.text('已构建'), findsOneWidget);
      expect(find.text('macos'), findsOneWidget);
      expect(find.text('缺少产物'), findsOneWidget);
      expect(find.text('刷新'), findsOneWidget);
      expect(find.text('关闭'), findsOneWidget);
    });

    testWidgets('手动刷新会强制重查 GitHub 产物', (tester) async {
      await writeArtifactManifest(tester, cleanDir);
      final remote = _FakeRemoteArtifactService({
        cleanDir.path: _remoteArtifactCheck(
          states: const [
            RemoteArtifactTargetState.ready,
            RemoteArtifactTargetState.ready,
          ],
        ),
      });

      await pumpPage(tester, remoteArtifactService: remote);
      await waitForArtifactTooltip(
        tester,
        remote,
        'clean',
        cleanDir.path,
        '已构建',
      );
      await _settle(tester);
      final before = remote.checked.length;

      await tester.tap(find.byTooltip('刷新：Git 状态、构建能力、GitHub 产物与线上版本对比'));
      await tester.pump();
      for (var i = 0; i < 40 && remote.checked.length <= before; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pump();
      }

      expect(remote.checked.length, greaterThan(before));
    });
  });

  group('账号工程清单', () {
    Future<void> writeInventory(
      WidgetTester tester, {
      required List<Map<String, Object?>> projects,
      List<String> groups = const <String>[],
    }) async {
      await tester.runAsync(() async {
        await repository.dataDirectory.create(recursive: true);
        await File(
          p.join(repository.dataDirectory.path, 'cloud_inventory.json'),
        ).writeAsString(
          jsonEncode(<String, Object?>{
            'rev': 1,
            'projects': projects,
            'projectGroups': <Map<String, Object?>>[
              for (var index = 0; index < groups.length; index++)
                <String, Object?>{'name': groups[index], 'sort': index + 1},
            ],
          }),
        );
      });
    }

    testWidgets('未登录时不展示本机工程，只给登录引导', (tester) async {
      final account = AccountController(
        dataDirectory: repository.dataDirectory,
      );
      addTearDown(account.dispose);
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: ProjectsPage(
              repository: repository,
              gitStatusService: git,
              account: account,
            ),
          ),
        ),
      );
      await _settle(tester);

      expect(account.signedIn, isFalse);
      expect(find.text('登录后查看工程'), findsOneWidget);
      expect(find.text('打开工程'), findsNothing);
      expect(find.text('clean'), findsNothing);
      expect(find.text('dirty'), findsNothing);
    });

    testWidgets('账号里有、本机没有的工程显示为未下载', (tester) async {
      await writeInventory(
        tester,
        groups: const <String>['Story'],
        projects: <Map<String, Object?>>[
          <String, Object?>{
            'id': 'pj_cloud',
            'name': 'cloudOnly',
            'remoteUrl': 'https://example.com/cloud-only.git',
            'grp': 'Story',
            'sort': 1,
            'cloneable': true,
            'presence': <Map<String, Object?>>[],
          },
        ],
      );

      await pumpPage(tester);
      await _settle(tester);
      expect(find.text('Story'), findsOneWidget);
      // 缓存里的账号分组顺序决定首帧，Story 是第一个分组，默认已展开。
      await _pumpUntil(tester, find.text('cloudOnly'));

      expect(find.text('Story'), findsOneWidget);
      expect(find.text('未下载'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '下载'), findsOneWidget);
    });
  });
}
