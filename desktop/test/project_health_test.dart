import 'package:flutter_test/flutter_test.dart';

import 'package:dobuilder_app_kit/models/git_status.dart';
import 'package:dobuilder_app_kit/models/project_capability.dart';
import 'package:dobuilder_app_kit/models/project_health.dart';
import 'package:dobuilder_app_kit/services/project_capability_service.dart';
import 'package:dobuilder_app_kit/services/remote_version_service.dart';

GitStatus _git({
  int changed = 0,
  int ahead = 0,
  int behind = 0,
  int conflicted = 0,
  bool detached = false,
  bool hasCommits = true,
  String? upstream = 'origin/main',
}) {
  final files = <String, GitFileStatus>{};
  for (var i = 0; i < changed; i++) {
    files['file$i.txt'] = GitFileStatus(
      path: 'file$i.txt',
      state: GitFileState.modified,
      indexStatus: '.',
      worktreeStatus: 'M',
    );
  }
  for (var i = 0; i < conflicted; i++) {
    files['conflict$i.txt'] = GitFileStatus(
      path: 'conflict$i.txt',
      state: GitFileState.conflicted,
      indexStatus: 'U',
      worktreeStatus: 'U',
    );
  }
  return GitStatus(
    rootPath: 'D:/p/demo',
    branch: 'main',
    detached: detached,
    hasCommits: hasCommits,
    upstream: upstream,
    ahead: ahead,
    behind: behind,
    files: files,
    changedDirectories: const {},
  );
}

const CapabilityScript _script = CapabilityScript(path: 'build.sh');

BuildHealth _buildHealth({
  BuildCompletion policy = BuildCompletion.onlyDefault,
  Map<String, BuildEnvReadiness> readiness = const {},
}) {
  final capabilities = ProjectCapabilities(
    const [
      ProjectCapability(
        id: 'build.debug',
        kind: CapabilityKind.build,
        label: 'Debug',
        script: _script,
        environment: 'debug',
      ),
      ProjectCapability(
        id: 'build.release',
        kind: CapabilityKind.build,
        label: 'Release',
        script: _script,
        environment: 'release',
      ),
    ],
    build: BuildLifecycle(
      defaultEnvironment: 'debug',
      completion: policy,
      environments: const {
        'debug': BuildEnvironment(name: 'debug', script: _script),
        'release': BuildEnvironment(name: 'release', script: _script),
      },
    ),
  );
  return BuildHealth.fromCapabilities(
    capabilities,
    CapabilityReadiness(buildEnvs: readiness),
  );
}

const BuildEnvReadiness _ready = BuildEnvReadiness(
  upToDate: true,
  everBuilt: true,
);

void main() {
  group('代码维度是主状态', () {
    test('冲突优先于待推送与改动', () {
      final code = CodeHealth.fromGitStatus(
        _git(changed: 3, conflicted: 2, ahead: 4),
      );
      expect(code.state, CodeState.conflicts);
      expect(code.tone, HealthTone.error);
      expect(code.summary, contains('冲突 2'));
    });

    test('领先上游为待推送', () {
      final code = CodeHealth.fromGitStatus(_git(ahead: 2));
      expect(code.state, CodeState.unpushed);
      expect(code.tone, HealthTone.push);
      expect(code.summary, contains('↑2'));
    });

    test('没有上游单独成态，不再永远显示待推送', () {
      final code = CodeHealth.fromGitStatus(_git(upstream: null));
      expect(code.state, CodeState.noUpstream);
      expect(code.tone, HealthTone.neutral);
      expect(code.summary, contains('未关联远程'));
      // 首次推送仍允许。
      expect(code.canPush, isTrue);
    });

    test('有改动为 attention，干净为 success', () {
      expect(
        CodeHealth.fromGitStatus(_git(changed: 2)).tone,
        HealthTone.attention,
      );
      expect(CodeHealth.fromGitStatus(_git()).tone, HealthTone.success);
    });

    test('未读取 Git 时保持未知', () {
      expect(CodeHealth.unknown.state, CodeState.unknown);
      expect(CodeHealth.unknown.summary, isEmpty);
    });
  });

  group('构建维度', () {
    test('默认策略只看默认环境', () {
      final build = _buildHealth(readiness: {'build.release': _ready});
      expect(build.completed, isFalse);
      expect(build.readyCount, 0);

      final ready = _buildHealth(readiness: {'build.debug': _ready});
      expect(ready.completed, isTrue);
      expect(ready.tone, HealthTone.success);
    });

    test('任一策略下任一环境就绪即完成', () {
      final build = _buildHealth(
        policy: BuildCompletion.any,
        readiness: {'build.release': _ready},
      );
      expect(build.completed, isTrue);
      expect(build.readyCount, 1);
    });

    test('全部策略下必须每个环境都就绪', () {
      final partial = _buildHealth(
        policy: BuildCompletion.all,
        readiness: {'build.debug': _ready},
      );
      expect(partial.completed, isFalse);
      expect(partial.tone, HealthTone.attention);
      expect(partial.readyCount, 1);

      final all = _buildHealth(
        policy: BuildCompletion.all,
        readiness: {'build.debug': _ready, 'build.release': _ready},
      );
      expect(all.completed, isTrue);
    });

    test('未声明构建环境时为中性', () {
      final build = BuildHealth.fromCapabilities(
        ProjectCapabilities.empty,
        CapabilityReadiness.empty,
      );
      expect(build.isConfigured, isFalse);
      expect(build.tone, HealthTone.neutral);
    });

    test('构建过但源码已变时标记为待重新构建', () {
      final build = _buildHealth(
        readiness: {
          'build.debug': const BuildEnvReadiness(
            upToDate: false,
            everBuilt: true,
          ),
        },
      );
      expect(build.environments.first.state, BuildEnvState.stale);
    });
  });

  group('部署维度', () {
    test('未启用时恒为成功且不显示标签', () {
      final deploy = DeployHealth.fromCheck(null, enabled: false);
      expect(deploy.state, RemoteDeployState.notConfigured);
      expect(deploy.tone, HealthTone.success);
      expect(deploy.chipLabel, isEmpty);
    });

    test('一致为成功，超前后给出提交数', () {
      final synced = DeployHealth.fromCheck(
        VersionCheck.success(
          status: VersionStatus.synced,
          remoteCommit: 'aaaaaaa1111111',
          localCommit: 'aaaaaaa1111111',
        ),
      );
      expect(synced.tone, HealthTone.success);
      expect(synced.chipLabel, isEmpty);

      final ahead = DeployHealth.fromCheck(
        VersionCheck.success(
          status: VersionStatus.localAhead,
          remoteCommit: 'bbbbbbb2222222',
          localCommit: 'aaaaaaa1111111',
          localOnly: 3,
        ),
      );
      expect(ahead.tone, HealthTone.attention);
      expect(ahead.chipLabel, '本地超前 3');
      expect(ahead.detail, contains('3 个提交'));
    });

    test('未部署与检查失败分别归入提醒与错误', () {
      final notDeployed = DeployHealth.fromCheck(
        VersionCheck.failure('404', notDeployed: true),
      );
      expect(notDeployed.state, RemoteDeployState.notDeployed);
      expect(notDeployed.tone, HealthTone.attention);

      final failed = DeployHealth.fromCheck(VersionCheck.failure('超时'));
      expect(failed.state, RemoteDeployState.failed);
      expect(failed.tone, HealthTone.error);
    });

    test('还没有结果时按检查中展示', () {
      final checking = DeployHealth.fromCheck(null);
      expect(checking.state, RemoteDeployState.checking);
      expect(checking.tone, HealthTone.info);
    });
  });

  group('打开维度', () {
    test('运行入口只看产物存在，源码过期默认仍可运行', () {
      const capabilities = ProjectCapabilities([
        ProjectCapability(
          id: 'run_debug',
          kind: CapabilityKind.run,
          label: '运行调试版',
          buildId: 'build.debug',
          artifacts: ['dist/*.exe'],
        ),
      ]);
      // 指纹一致：就绪，不算过期。
      final ready = OpenHealth.fromCapabilities(
        capabilities,
        const CapabilityReadiness(
          upToDateBuilds: {'build.debug'},
          availableTargets: {'run_debug'},
        ),
      );
      expect(ready.entries.single.canRun, isTrue);
      expect(ready.entries.single.stale, isFalse);

      // 产物还在、源码已改：默认策略仍可运行，只是标记为过期。
      final stale = OpenHealth.fromCapabilities(
        capabilities,
        const CapabilityReadiness(availableTargets: {'run_debug'}),
      );
      expect(stale.entries.single.canRun, isTrue);
      expect(stale.entries.single.stale, isTrue);
      expect(stale.entries.single.blocked, isFalse);

      // 没有产物：不可运行。
      final missing = OpenHealth.fromCapabilities(
        capabilities,
        CapabilityReadiness.empty,
      );
      expect(missing.entries.single.canRun, isFalse);
    });

    test('block 策略下源码过期禁止运行，并带上上次构建时间', () {
      const capabilities = ProjectCapabilities([
        ProjectCapability(
          id: 'verify_release',
          kind: CapabilityKind.run,
          label: '验证发布包',
          buildId: 'build.release',
          artifacts: ['dist/release/*.exe'],
          stale: RunStalePolicy.block,
        ),
      ]);
      final completedAt = DateTime(2026, 12, 11, 9, 30);
      final blocked = OpenHealth.fromCapabilities(
        capabilities,
        CapabilityReadiness(
          availableTargets: const {'verify_release'},
          buildEnvs: {
            'build.release': BuildEnvReadiness(
              everBuilt: true,
              completedAt: completedAt,
            ),
          },
        ),
      );
      final entry = blocked.entries.single;
      expect(entry.blocked, isTrue);
      expect(entry.canRun, isFalse);
      expect(entry.stale, isTrue);
      expect(entry.builtAt, completedAt);
    });

    test('build 策略下过期仍可运行，但标记为将先构建', () {
      const capabilities = ProjectCapabilities([
        ProjectCapability(
          id: 'run_fresh',
          kind: CapabilityKind.run,
          label: '构建后运行',
          buildId: 'build.debug',
          artifacts: ['dist/*.exe'],
          stale: RunStalePolicy.build,
        ),
      ]);
      final open = OpenHealth.fromCapabilities(
        capabilities,
        const CapabilityReadiness(availableTargets: {'run_fresh'}),
      );
      final entry = open.entries.single;
      expect(entry.canRun, isTrue);
      expect(entry.stale, isTrue);
      expect(entry.buildsBeforeRun, isTrue);
      expect(entry.blocked, isFalse);
    });

    test('open 关闭时隐藏所有入口', () {
      final capabilities = ProjectCapabilities(const [
        ProjectCapability(
          id: 'run_debug',
          kind: CapabilityKind.run,
          label: '打开调试版',
          environment: 'debug',
          artifacts: ['dist/*.exe'],
        ),
      ], openEnabled: false);
      final open = OpenHealth.fromCapabilities(
        capabilities,
        CapabilityReadiness.empty,
      );
      expect(open.entries, hasLength(1));
      expect(open.visible, isFalse);
    });

    test('按环境列出可打开的入口', () {
      final capabilities = ProjectCapabilities(const [
        ProjectCapability(
          id: 'run_debug',
          kind: CapabilityKind.run,
          label: '打开调试版',
          environment: 'debug',
          artifacts: ['dist/*.exe'],
        ),
        ProjectCapability(
          id: 'run_release',
          kind: CapabilityKind.run,
          label: '打开正式版',
          environment: 'release',
          artifacts: ['dist/*.exe'],
        ),
      ]);
      final open = OpenHealth.fromCapabilities(
        capabilities,
        const CapabilityReadiness(availableTargets: {'run_release'}),
      );
      expect(open.visible, isTrue);
      expect(open.entries.map((entry) => entry.environment), [
        'debug',
        'release',
      ]);
      expect(open.entries.last.available, isTrue);
    });
  });

  group('整卡主状态只看代码', () {
    test('部署出错不会改变卡片底色语义', () {
      const health = ProjectHealth(
        code: CodeHealth(state: CodeState.clean),
        deploy: DeployHealth(state: RemoteDeployState.failed),
      );
      expect(health.tone, HealthTone.success);
      expect(health.showBar, isFalse);
    });

    test('有冲突时即便构建与部署都正常也标红', () {
      const health = ProjectHealth(
        code: CodeHealth(state: CodeState.conflicts, conflictedCount: 1),
      );
      expect(health.tone, HealthTone.error);
      expect(health.emphasize, isTrue);
      expect(health.showBar, isTrue);
    });

    test('目录失效压过代码状态', () {
      const health = ProjectHealth(
        code: CodeHealth(state: CodeState.clean),
        missing: true,
      );
      expect(health.tone, HealthTone.error);
    });
  });
}
