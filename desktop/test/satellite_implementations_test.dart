import 'package:lgroup_app_kit/core/satellite_implementations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';

SatelliteArtifact _artifact(String platform, String arch, String kind) {
  return SatelliteArtifact(
    platform: platform,
    arch: arch,
    kind: kind,
    sha: 'a1b2c3d4e5f6a7b8',
    file: 'dobuilder-agent.zip',
    size: 1024,
    sha256: 'ff' * 32,
    builtAt: 0,
    runner: '',
  );
}

void main() {
  test('官方实现只覆盖桌面三平台，且平台与架构按产物矩阵解析', () {
    final official = satelliteImplementationById('official');
    expect(official, isNotNull);
    expect(official!.platforms, <String>{'windows', 'macos', 'linux'});
    expect(official.supports('macos'), isTrue);
    expect(official.supports('macos', arch: 'arm64'), isTrue);
    expect(official.supports('windows', arch: 'arm64'), isFalse);
    expect(official.archesFor('windows'), <String>['x64']);
    expect(official.archesFor('linux'), <String>['x64', 'arm64']);
    // 移动与鸿蒙是主终端形态，分身实现不声明支持。
    expect(official.supports('android'), isFalse);
    expect(official.supports('harmonyos'), isFalse);
  });

  test('未知或空实现 id 按官方实现兜底展示，不静默改写实例', () {
    expect(satelliteImplementationById(''), isNotNull);
    expect(satelliteImplementationLabel(''), '官方分身');
    expect(satelliteImplementationLabel('official'), '官方分身');
    expect(satelliteImplementationLabel('third-party-x'), contains('未知实现'));
    expect(satelliteImplementationById('third-party-x'), isNull);
  });

  test('实例 extra：写实现与架构，清掉旧版预期产物键，保留其它登记信息', () {
    final extra = satelliteSlotExtra(
      <String, String>{
        'rustdesk.id': '123456',
        'artifact.sha': 'abcdef1234567890',
        'artifact.arch': 'arm64',
        'artifact.platform': 'macos',
      },
      implId: 'official',
      arch: 'x64',
    );
    expect(extra['impl'], 'official');
    expect(extra['arch'], 'x64');
    expect(extra['rustdesk.id'], '123456');
    expect(extra.containsKey('artifact.sha'), isFalse);
    expect(extra.containsKey('artifact.arch'), isFalse);
    expect(extra.containsKey('artifact.platform'), isFalse);

    // 架构为空表示「自动」：不落 arch 键，避免把自动误当成固定架构。
    final auto = satelliteSlotExtra(extra, implId: '');
    expect(auto['impl'], 'official');
    expect(auto.containsKey('arch'), isFalse);
  });

  test('索引派生矩阵：agent 决定平台与架构，app 只进 kinds', () {
    final matrix = satelliteMatrixFromArtifacts(<SatelliteArtifact>[
      _artifact('macos', 'arm64', 'agent'),
      _artifact('macos', 'x64', 'agent'),
      _artifact('macos', 'arm64', 'app'),
      _artifact('linux', 'x64', 'agent'),
      _artifact('windows', 'x64', 'agent'),
    ]);
    expect(matrix.keys.toSet(), <String>{'macos', 'linux', 'windows'});
    expect(matrix['macos']!.arches, <String>['arm64', 'x64']);
    expect(matrix['macos']!.hasApp, isTrue);
    expect(matrix['linux']!.arches, <String>['x64']);
    expect(matrix['linux']!.hasApp, isFalse);
    expect(matrix['windows']!.arches, <String>['x64']);
  });

  test('空索引派生为空矩阵，实现回退静态三平台目录', () {
    final matrix = satelliteMatrixFromArtifacts(const <SatelliteArtifact>[]);
    expect(matrix, isEmpty);
    final official = satelliteImplementationById('official')!;
    expect(official.platforms, <String>{'windows', 'macos', 'linux'});
    expect(official.archesFor('linux'), <String>['x64', 'arm64']);
    // 兜底目录与 COMBOS 对齐（平台级聚合）：三平台都有 app 形态标记。
    expect(official.hasAppFor('macos'), isTrue);
    expect(official.hasAppFor('linux'), isTrue);
    expect(official.hasAppFor('windows'), isTrue);
  });

  test('生效实现：派生矩阵收窄支持面并标注 app', () {
    final matrix = satelliteMatrixFromArtifacts(<SatelliteArtifact>[
      _artifact('macos', 'arm64', 'agent'),
      _artifact('macos', 'x64', 'agent'),
      _artifact('macos', 'arm64', 'app'),
    ]);
    final derived = satelliteImplementationById('official')!
        .withIndexMatrix(matrix);
    expect(derived.platforms, <String>{'macos'});
    expect(derived.supports('windows'), isFalse);
    expect(derived.archesFor('macos'), <String>['arm64', 'x64']);
    expect(derived.hasAppFor('macos'), isTrue);
    expect(derived.hasAppFor('linux'), isFalse);
  });

  test('自注册实现多架构引用聚合为同一矩阵', () {
    const impl = SatelliteImplementation(
      id: 'acme',
      name: 'Acme 分身',
      vendor: 'Acme',
      source: SatelliteImplementationSource.registered,
      artifactRefs: <SatelliteArtifactRef>[
        SatelliteArtifactRef(
          platform: 'linux',
          arch: 'x64',
          url: 'https://example.com/f',
          sha256: 'aa',
          sizeBytes: 1,
        ),
        SatelliteArtifactRef(
          platform: 'linux',
          arch: 'arm64',
          url: 'https://example.com/f2',
          sha256: 'bb',
          sizeBytes: 2,
        ),
      ],
    );
    expect(impl.effectiveMatrix['linux']!.arches, <String>['x64', 'arm64']);
    expect(impl.supports('linux'), isTrue);
    expect(impl.supports('linux', arch: 'arm64'), isTrue);
  });
}
