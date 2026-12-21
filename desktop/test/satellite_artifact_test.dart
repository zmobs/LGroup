import 'package:dobuilder_satellite_core/dobuilder_satellite_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// 产物索引的展示口径：解析容错 + 平台卡片那一行文案。
///
/// 这几条把「有产物 / 没产物 / 读不到」三种状态钉死：把服务端不可达显示成
/// 「尚未上传」会让人以为 CI 没出包而去白跑一次构建。
SatelliteArtifact artifact({
  String platform = 'macos',
  String arch = 'arm64',
  String kind = 'agent',
  String sha = 'abcdef1234567890',
  int builtAt = 0,
}) {
  return SatelliteArtifact(
    platform: platform,
    arch: arch,
    kind: kind,
    sha: sha,
    file: kind == 'app'
        ? 'DoBuilder-Agent-macos-$sha.zip'
        : 'DoBuilder-Agent-macos-headless-$sha.zip',
    size: 1024,
    sha256: 'f' * 64,
    builtAt: builtAt,
    runner: 'macos-latest',
  );
}

void main() {
  group('SatelliteArtifact 解析', () {
    test('完整记录能解析，短提交号取前 7 位', () {
      final parsed = SatelliteArtifact.tryParse(<String, dynamic>{
        'platform': 'linux',
        'arch': 'x64',
        'kind': 'agent',
        'sha': '0123456789abcdef0123456789abcdef01234567',
        'file': 'DoBuilder-Agent-linux-0123456.tar.gz',
        'size': 2048,
        'sha256': 'a' * 64,
        'builtAt': 1765600000000,
        'runner': 'ubuntu-22.04',
      });
      expect(parsed, isNotNull);
      expect(parsed!.platform, 'linux');
      expect(parsed.arch, 'x64');
      expect(parsed.isAgent, isTrue);
      expect(parsed.isApp, isFalse);
      expect(parsed.shortSha, '0123456');
      expect(parsed.size, 2048);
      expect(parsed.runner, 'ubuntu-22.04');
      expect(parsed.builtAtTime, isNotNull);
    });

    test('缺字段或类型不符返回 null，不抛错', () {
      expect(SatelliteArtifact.tryParse(null), isNull);
      expect(SatelliteArtifact.tryParse('字符串'), isNull);
      expect(
        SatelliteArtifact.tryParse(const <String, dynamic>{
          'platform': 'macos',
        }),
        isNull,
      );
      expect(
        SatelliteArtifact.tryParse(const <String, dynamic>{
          'platform': 'macos',
          'arch': 'arm64',
          'kind': 'agent',
          'sha': '',
          'file': 'a.zip',
        }),
        isNull,
      );
    });

    test('可选字段缺失时给安全默认值', () {
      final parsed = SatelliteArtifact.tryParse(const <String, dynamic>{
        'platform': 'macos',
        'arch': 'arm64',
        'kind': 'agent',
        'sha': 'abcdef1',
        'file': 'a.zip',
      });
      expect(parsed, isNotNull);
      expect(parsed!.size, 0);
      expect(parsed.sha256, '');
      expect(parsed.builtAt, 0);
      expect(parsed.builtAtTime, isNull);
      expect(parsed.runner, '');
    });
  });

  group('PlatformArtifacts 文案', () {
    test('读不到优先说「未知」，不冒充「尚未上传」', () {
      const summary = PlatformArtifacts(known: false);
      expect(summary.describe(), '产物：未知（没能连上产物服务）');
      expect(summary.hasAny, isFalse);
    });

    test('读到了但确实没有产物', () {
      const summary = PlatformArtifacts();
      expect(summary.describe(), '产物：尚未上传');
    });

    test('只有无头本体：短 SHA · 构建时间 · 架构', () {
      final builtAt = DateTime(2026, 12, 13, 15, 20).millisecondsSinceEpoch;
      final summary = PlatformArtifacts(agent: artifact(builtAt: builtAt));
      expect(summary.describe(), '产物：abcdef1 · 12-13 15:20 · arm64');
      expect(summary.hasAny, isTrue);
    });

    test('同时有界面版时追加「含界面版」', () {
      final builtAt = DateTime(2026, 12, 13, 9, 5).millisecondsSinceEpoch;
      final summary = PlatformArtifacts(
        agent: artifact(builtAt: builtAt),
        app: artifact(kind: 'app', builtAt: builtAt),
      );
      expect(summary.describe(), '产物：abcdef1 · 12-13 09:05 · arm64 · 含界面版');
    });

    test('只有界面版时说明「仅界面版」', () {
      final builtAt = DateTime(2026, 1, 2, 3, 4).millisecondsSinceEpoch;
      final summary = PlatformArtifacts(
        app: artifact(kind: 'app', builtAt: builtAt),
      );
      expect(summary.describe(), '产物：仅界面版 abcdef1 · 01-02 03:04');
    });

    test('构建时间缺失时说「时间未知」，不编造日期', () {
      final summary = PlatformArtifacts(agent: artifact());
      expect(summary.describe(), '产物：abcdef1 · 时间未知 · arm64');
    });
  });

  group('设备版本与产物比对', () {
    test('从版本标签取提交号', () {
      expect(runningCommitOf('0.1.0+abc1234.20261213'), 'abc1234');
      expect(runningCommitOf('0.1.0+abc1234'), 'abc1234');
      expect(runningCommitOf('0.1.0+abc1234.20261213-dirty'), 'abc1234');
      expect(runningCommitOf('0.1.0'), '');
      expect(runningCommitOf(''), '');
      expect(runningCommitOf('0.1.0+'), '');
      expect(runningCommitOf('0.1.0+.20261213'), '');
    });

    test('提交号不同才提示，只说产物是哪个（不说「落后」）', () {
      final latest = artifact(sha: 'def5678abcdef0123');
      expect(
        buildDriftHint(versionLabel: '0.1.0+def5678.20261213', latest: latest),
        '',
      );
      expect(
        buildDriftHint(versionLabel: '0.1.0+abc1234.20261213', latest: latest),
        '产物 def5678',
      );
    });

    test('没有产物、或设备版本不可比时不提示', () {
      expect(buildDriftHint(versionLabel: '0.1.0+abc1234', latest: null), '');
      expect(buildDriftHint(versionLabel: '0.1.0', latest: artifact()), '');
    });

    test('设备报完整 SHA 时按前 7 位比对', () {
      final latest = artifact(sha: 'abcdef1234567890');
      expect(
        buildDriftHint(
          versionLabel: '0.1.0+abcdef1234567890.20261213',
          latest: latest,
        ),
        '',
      );
    });
  });
}
