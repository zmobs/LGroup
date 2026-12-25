import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/widgets/satellite_version_bar.dart';
import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';

SatelliteArtifact _artifact({
  String platform = 'linux',
  String arch = 'x64',
  required String sha,
  required int builtAt,
}) {
  return SatelliteArtifact(
    platform: platform,
    arch: arch,
    kind: 'agent',
    sha: sha,
    file: 'agent.tar.gz',
    size: 1024,
    sha256: '',
    builtAt: builtAt,
    runner: 'ubuntu-22.04',
  );
}

Widget _wrap(Widget child) {
  return MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  testWidgets('展示最新产物、构建时间与版本分布', (tester) async {
    final rollups = rollupPlatformVersions(
      artifacts: <SatelliteArtifact>[
        _artifact(
          sha: 'abc1234deadbeef',
          builtAt: DateTime(2026, 12, 13, 8, 30).millisecondsSinceEpoch,
        ),
      ],
      devices: const <SatelliteVersionEntry>[
        (platform: 'linux', versionLabel: '0.1.0+abc1234.20261213'),
        (platform: 'linux', versionLabel: '0.1.0+def5678.20261101'),
      ],
    );
    await tester.pumpWidget(
      _wrap(SatelliteVersionBar(rollups: rollups, artifactsAvailable: true)),
    );

    expect(find.text('分身版本'), findsOneWidget);
    expect(
      find.textContaining('最新 abc1234 · x64 · 构建 12-13 08:30'),
      findsOneWidget,
    );
    expect(find.textContaining('1 台一致'), findsOneWidget);
    // 顶部徽标与行内统计各一处。
    expect(find.textContaining('1 台待升级'), findsNWidgets(2));
    expect(find.textContaining('运行 1×abc1234 / 1×def5678'), findsOneWidget);
  });

  testWidgets('索引不可用时只提示无法判断，不给落后结论', (tester) async {
    final rollups = rollupPlatformVersions(
      artifacts: const <SatelliteArtifact>[],
      devices: const <SatelliteVersionEntry>[
        (platform: 'linux', versionLabel: '0.1.0+abc1234.20261213'),
      ],
    );
    await tester.pumpWidget(
      _wrap(SatelliteVersionBar(rollups: rollups, artifactsAvailable: false)),
    );

    expect(find.text('产物索引不可用'), findsOneWidget);
    expect(find.textContaining('读不到产物索引'), findsOneWidget);
    expect(find.textContaining('台待升级'), findsNothing);
    expect(find.textContaining('最新 未知'), findsOneWidget);
  });
}
