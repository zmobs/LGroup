import 'package:dobuilder_satellite_core/dobuilder_satellite_core.dart';
import 'package:test/test.dart';

SatelliteArtifact _agent({
  String platform = 'macos',
  String arch = 'arm64',
  String sha = 'abcdef1234567890',
  int builtAt = 100,
}) {
  return SatelliteArtifact(
    platform: platform,
    arch: arch,
    kind: 'agent',
    sha: sha,
    file: 'agent.zip',
    size: 1,
    sha256: '',
    builtAt: builtAt,
    runner: '',
  );
}

void main() {
  group('ExpectedArtifact extra 读写', () {
    test('写入后能原样读回，并且只替换 artifact.* 键', () {
      const expected = ExpectedArtifact(
        platform: 'linux',
        arch: 'x64',
        sha: '1234567890abcdef',
      );
      final extra = mergeExpectedArtifactExtra(const <String, String>{
        'rustdesk.id': '123456',
        'artifact.sha': 'old',
      }, expected);
      expect(extra['rustdesk.id'], '123456');
      expect(extra[ExpectedArtifact.platformKey], 'linux');
      expect(extra[ExpectedArtifact.archKey], 'x64');
      expect(extra[ExpectedArtifact.shaKey], '1234567890abcdef');
      expect(extra[ExpectedArtifact.kindKey], 'agent');
      final parsed = ExpectedArtifact.fromExtra(extra);
      expect(parsed, isNotNull);
      expect(parsed!.shortSha, '1234567');
      expect(parsed.arch, 'x64');
    });

    test('传 null 会清掉预期产物但保留其他登记信息', () {
      final extra = mergeExpectedArtifactExtra(const <String, String>{
        'rustdesk.id': '123456',
        'artifact.arch': 'arm64',
        'artifact.sha': 'abcdef1',
      }, null);
      expect(extra, const <String, String>{'rustdesk.id': '123456'});
      expect(ExpectedArtifact.fromExtra(extra), isNull);
    });

    test('没有 sha 时视作未指定', () {
      expect(
        ExpectedArtifact.fromExtra(const <String, String>{
          'artifact.arch': 'arm64',
        }),
        isNull,
      );
    });
  });

  group('checkExpectedArtifact', () {
    const expected = ExpectedArtifact(
      platform: 'macos',
      arch: 'arm64',
      sha: 'abcdef1234567890',
    );

    test('未指定时不提示', () {
      final check = checkExpectedArtifact(
        expected: null,
        platform: 'macos',
        artifacts: <SatelliteArtifact>[_agent()],
      );
      expect(check.state, ExpectedArtifactState.unspecified);
      expect(check.message, isEmpty);
      expect(check.isWarning, isFalse);
    });

    test('产物索引未读取时不误报不一致', () {
      final check = checkExpectedArtifact(
        expected: expected,
        platform: 'macos',
        artifacts: const <SatelliteArtifact>[],
      );
      expect(check.state, ExpectedArtifactState.unknown);
      expect(check.isWarning, isFalse);
    });

    test('前 7 位一致判为一致', () {
      final check = checkExpectedArtifact(
        expected: expected,
        platform: 'macos',
        artifacts: <SatelliteArtifact>[
          _agent(sha: 'abcdef1999999999', builtAt: 500),
        ],
      );
      expect(check.state, ExpectedArtifactState.matched);
      expect(check.message, contains('abcdef1'));
      expect(check.isWarning, isFalse);
    });

    test('最新产物换了提交号时给出不一致提示', () {
      final check = checkExpectedArtifact(
        expected: expected,
        platform: 'macos',
        artifacts: <SatelliteArtifact>[
          _agent(sha: 'abcdef1999999999', builtAt: 500),
          _agent(sha: 'fedcba9876543210', builtAt: 900),
        ],
      );
      expect(check.state, ExpectedArtifactState.drifted);
      expect(check.message, '预期产物 abcdef1，服务器当前最新是 fedcba9');
      expect(check.isWarning, isTrue);
    });

    test('只核对同平台同架构的产物', () {
      final check = checkExpectedArtifact(
        expected: expected,
        platform: 'macos',
        artifacts: <SatelliteArtifact>[
          _agent(arch: 'x64', sha: 'fedcba9876543210', builtAt: 900),
        ],
      );
      expect(check.state, ExpectedArtifactState.missing);
      expect(check.isWarning, isTrue);
    });

    test('平台没有 agent 产物时判为缺失', () {
      final check = checkExpectedArtifact(
        expected: expected,
        platform: 'macos',
        artifacts: <SatelliteArtifact>[
          _agent(platform: 'linux', sha: 'abcdef1234567890'),
        ],
      );
      expect(check.state, ExpectedArtifactState.missing);
      expect(check.message, contains('已不在服务器最新列表里'));
    });

    test('预期未记平台时按实例平台兜底', () {
      const legacy = ExpectedArtifact(arch: 'x64', sha: 'abcdef1234567890');
      final check = checkExpectedArtifact(
        expected: legacy,
        platform: 'linux',
        artifacts: <SatelliteArtifact>[
          _agent(platform: 'linux', arch: 'x64', sha: 'abcdef1234567890'),
        ],
      );
      expect(check.state, ExpectedArtifactState.matched);
    });
  });
}
