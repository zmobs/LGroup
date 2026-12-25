import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';
import 'package:test/test.dart';

SatelliteArtifact artifact({
  String platform = 'linux',
  String arch = 'x64',
  String kind = 'agent',
  required String sha,
  int builtAt = 0,
}) {
  return SatelliteArtifact(
    platform: platform,
    arch: arch,
    kind: kind,
    sha: sha,
    file: 'agent.tar.gz',
    size: 1024,
    sha256: '',
    builtAt: builtAt,
    runner: 'ubuntu-22.04',
  );
}

void main() {
  group('rollupPlatformVersions', () {
    test('按平台汇总一致 / 待升级 / 未上报，并给出运行版本分布', () {
      final rollups = rollupPlatformVersions(
        artifacts: <SatelliteArtifact>[
          artifact(sha: 'abc1234deadbeef', builtAt: 200),
          artifact(arch: 'arm64', sha: 'abc1234deadbeef', builtAt: 100),
        ],
        devices: const <SatelliteVersionEntry>[
          (platform: 'linux', versionLabel: '0.1.0+abc1234.20261213'),
          (platform: 'linux', versionLabel: '0.1.0+def5678.20261101'),
          (platform: 'linux', versionLabel: ''),
        ],
      );

      expect(rollups, hasLength(1));
      final linux = rollups.single;
      expect(linux.platform, 'linux');
      expect(linux.slotCount, 3);
      expect(linux.consistent, 1);
      expect(linux.outdated, 1);
      expect(linux.unknown, 1);
      expect(linux.hasDrift, isTrue);
      expect(linux.runningCounts, <String, int>{
        'abc1234': 1,
        'def5678': 1,
        '未上报': 1,
      });
      expect(linux.runningLabel, '1×abc1234 / 1×def5678 / 1×未上报');
      expect(linux.latest!.shortSha, 'abc1234');
      expect(linux.latestLabel, 'abc1234 · x64');
    });

    test('多架构 SHA 不一致时不算「待升级」，只记未上报（与 drift 判定一致）', () {
      final rollups = rollupPlatformVersions(
        artifacts: <SatelliteArtifact>[
          artifact(sha: 'abc1234', builtAt: 200),
          artifact(arch: 'arm64', sha: 'fedcba9', builtAt: 100),
        ],
        devices: const <SatelliteVersionEntry>[
          (platform: 'linux', versionLabel: '0.1.0+1234567.20261213'),
        ],
      );

      expect(rollups.single.outdated, 0);
      expect(rollups.single.unknown, 1);
      expect(rollups.single.hasDrift, isFalse);
    });

    test('没有产物的平台：latest 为空、设备全部归到未上报', () {
      final rollups = rollupPlatformVersions(
        artifacts: const <SatelliteArtifact>[],
        devices: const <SatelliteVersionEntry>[
          (platform: 'windows', versionLabel: '0.1.0+abc1234.20261213'),
        ],
      );

      expect(rollups, hasLength(1));
      expect(rollups.single.platform, 'windows');
      expect(rollups.single.latest, isNull);
      expect(rollups.single.unknown, 1);
      expect(rollups.single.consistent, 0);
    });

    test('平台顺序先按产物、再补只出现在设备里的平台', () {
      final rollups = rollupPlatformVersions(
        artifacts: <SatelliteArtifact>[
          artifact(platform: 'macos', arch: 'arm64', sha: 'aaa1111'),
          artifact(platform: 'linux', sha: 'bbb2222'),
        ],
        devices: const <SatelliteVersionEntry>[
          (platform: 'windows', versionLabel: '0.1.0+ccc3333.20261213'),
        ],
      );

      expect(rollups.map((item) => item.platform).toList(), <String>[
        'macos',
        'linux',
        'windows',
      ]);
    });

    test('空输入返回空列表', () {
      expect(
        rollupPlatformVersions(
          artifacts: const <SatelliteArtifact>[],
          devices: const <SatelliteVersionEntry>[],
        ),
        isEmpty,
      );
    });
  });
}
