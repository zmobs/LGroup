import 'package:dobuilder_app_kit/models/project_artifact_status.dart';
import 'package:dobuilder_app_kit/models/project_health.dart';
import 'package:flutter_test/flutter_test.dart';

RemoteArtifactCheck _check({
  required List<RemoteArtifactTargetState> targets,
  RemoteArtifactRun? run,
}) {
  return RemoteArtifactCheck.success(
    sourceKey: 'key',
    headCommit: '0123456789abcdef0123456789abcdef01234567',
    repo: 'owner/repo',
    workflow: 'build.yml',
    run: run,
    targets: [
      for (var index = 0; index < targets.length; index++)
        RemoteArtifactTargetResult(
          platform: 'platform$index',
          artifact: 'artifact$index',
          state: targets[index],
        ),
    ],
    checkedAt: DateTime(2026, 12, 16, 10, 30),
  );
}

void main() {
  test('未配置时不显示徽标，配置后还没结果视为检查中', () {
    const none = RemoteArtifactHealth.none;
    expect(none.state, RemoteArtifactState.notConfigured);
    expect(none.chipLabel, isEmpty);

    const checking = RemoteArtifactHealth(configured: true);
    expect(checking.state, RemoteArtifactState.checking);
    expect(checking.chipLabel, '…');
    expect(checking.tone, HealthTone.info);
    expect(checking.detail, contains('正在检查'));
  });

  test('产物齐全时绿、部分缺失时琥珀、检查失败为中性', () {
    final ready = RemoteArtifactHealth.fromCheck(
      _check(
        targets: const [
          RemoteArtifactTargetState.ready,
          RemoteArtifactTargetState.ready,
        ],
      ),
      configured: true,
    );
    expect(ready.state, RemoteArtifactState.ready);
    expect(ready.chipLabel, '2/2');
    expect(ready.tone, HealthTone.success);

    final partial = RemoteArtifactHealth.fromCheck(
      _check(
        targets: const [
          RemoteArtifactTargetState.ready,
          RemoteArtifactTargetState.missing,
        ],
      ),
      configured: true,
    );
    expect(partial.state, RemoteArtifactState.partial);
    expect(partial.chipLabel, '1/2');
    expect(partial.tone, HealthTone.attention);
    expect(partial.detail, contains('platform1 缺少产物'));

    final failed = RemoteArtifactHealth.fromCheck(
      RemoteArtifactCheck.failure(error: 'GitHub 令牌无效或已过期'),
      configured: true,
    );
    expect(failed.state, RemoteArtifactState.unavailable);
    expect(failed.chipLabel, '!');
    expect(failed.tone, HealthTone.neutral);
    expect(failed.detail, contains('令牌无效'));
  });

  test('本地 HEAD 未推送且没有运行时的提示', () {
    final health = RemoteArtifactHealth.fromCheck(
      _check(targets: const [RemoteArtifactTargetState.noRun]),
      configured: true,
      localHeadUnpushed: true,
    );

    expect(health.detail, contains('本地提交 0123456'));
    expect(health.detail, contains('尚未推送'));
    expect(health.detail, contains('platform0 未构建'));
  });

  test('ProjectHealth 详情只有在声明了远端产物时才追加一行', () {
    final without = const ProjectHealth().detailText;
    expect(without, isNot(contains('GitHub 产物：')));

    final withArtifacts = ProjectHealth(
      artifacts: RemoteArtifactHealth.fromCheck(
        _check(targets: const [RemoteArtifactTargetState.ready]),
        configured: true,
      ),
    ).detailText;
    expect(withArtifacts, contains('GitHub 产物：'));
    expect(withArtifacts, contains('platform0 已构建'));
  });
}
