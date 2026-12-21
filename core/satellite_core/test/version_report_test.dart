import 'package:dobuilder_satellite_core/dobuilder_satellite_core.dart';
import 'package:test/test.dart';

SatelliteDevice device({
  String version = '0.1.0+aef88ee.20261217',
  String platform = 'macos',
  String status = 'online',
  String terminalId = 'term_1',
}) {
  return SatelliteDevice(
    id: 'slot_1',
    label: 'Mac mini',
    platform: platform,
    isPrimary: false,
    status: status,
    online: status == 'online',
    version: version,
    terminalId: terminalId,
    hostname: 'mac-mini.local',
  );
}

SatelliteArtifact artifact({
  String platform = 'macos',
  String arch = 'arm64',
  String sha = 'aef88ee1234567890',
  String kind = 'agent',
  int builtAt = 100,
}) {
  return SatelliteArtifact(
    platform: platform,
    arch: arch,
    kind: kind,
    sha: sha,
    file: 'DoBuilder-Agent-$platform-$arch.zip',
    size: 1024,
    sha256: 'f' * 64,
    builtAt: builtAt,
    runner: 'macos-latest',
  );
}

void main() {
  test('一致：任一架构 SHA 前 7 位相同即一致', () {
    final result = resolveDeviceDrift(
      device: device(),
      artifacts: <SatelliteArtifact>[
        artifact(),
        artifact(arch: 'x64', sha: 'fffffff999999'),
      ],
    );
    expect(result.state, SatelliteVersionState.consistent);
    expect(result.latestSha, 'aef88ee1234567890');
    expect(result.message, contains('一致'));
  });

  test('不一致：唯一产物 SHA 与运行版本不同', () {
    final result = resolveDeviceDrift(
      device: device(version: '0.1.0+1234567.20261217'),
      artifacts: <SatelliteArtifact>[artifact()],
    );
    expect(result.state, SatelliteVersionState.mismatch);
    expect(result.latestSha, 'aef88ee1234567890');
    expect(result.message, '最新产物是 aef88ee');
  });

  test('产物不唯一：多架构 SHA 不同且都不匹配，不武断判错', () {
    final result = resolveDeviceDrift(
      device: device(version: '0.1.0+1234567.20261217'),
      artifacts: <SatelliteArtifact>[
        artifact(),
        artifact(arch: 'x64', sha: 'fffffff999999'),
      ],
    );
    expect(result.state, SatelliteVersionState.ambiguous);
    expect(result.latestSha, '');
    expect(result.message, contains('arm64 aef88ee'));
    expect(result.message, contains('x64 fffffff'));
  });

  test('不可比：旧构建只报 0.1.0', () {
    final result = resolveDeviceDrift(
      device: device(version: '0.1.0'),
      artifacts: <SatelliteArtifact>[artifact()],
    );
    expect(result.state, SatelliteVersionState.uncomparable);
  });

  test('未知：设备没上报版本', () {
    final result = resolveDeviceDrift(
      device: device(version: ''),
      artifacts: <SatelliteArtifact>[artifact()],
    );
    expect(result.state, SatelliteVersionState.unknown);
  });

  test('无产物：该平台没有 agent 产物', () {
    final result = resolveDeviceDrift(
      device: device(platform: 'linux'),
      artifacts: <SatelliteArtifact>[artifact()],
    );
    expect(result.state, SatelliteVersionState.noArtifact);
  });

  test('latestArtifactForPlatform 只挑 agent 且取构建时间最新的一条', () {
    final latest = latestArtifactForPlatform(<SatelliteArtifact>[
      artifact(builtAt: 100),
      artifact(arch: 'x64', builtAt: 300),
      artifact(kind: 'app', arch: 'arm64', builtAt: 999),
    ], 'macos');
    expect(latest?.arch, 'x64');
    expect(latest?.builtAt, 300);
  });

  test('报告 JSON 带稳定 state id 与计数', () {
    final report = SatelliteVersionReport(
      checkedAt: DateTime.utc(2026, 12, 18),
      serverUrl: 'https://chat.test.dev',
      devices: <DeviceVersionCheck>[
        resolveDeviceDrift(
          device: device(),
          artifacts: <SatelliteArtifact>[artifact()],
        ),
        resolveDeviceDrift(
          device: device(version: '0.1.0+1234567.20261217'),
          artifacts: <SatelliteArtifact>[artifact()],
        ),
      ],
    );
    final json = report.toJson();
    expect(json['counts'], containsPair('mismatch', 1));
    expect(json['devices'], hasLength(2));
    final first =
        (json['devices']! as List<Object?>).first as Map<String, Object?>;
    expect(first['state'], 'consistent');
    expect(first['stateLabel'], '一致');
    expect(report.driftCount, 1);
    expect(report.attentionCount, 1);
  });

  test('resolvePlatformDrift 与 device 入口同口径', () {
    final result = resolvePlatformDrift(
      label: '按版本标签查',
      platform: 'macos',
      versionLabel: '0.1.0+aef88ee.20261217',
      artifacts: <SatelliteArtifact>[artifact()],
    );
    expect(result.state, SatelliteVersionState.consistent);
  });
}
