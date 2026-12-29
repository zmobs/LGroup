import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/apps/register_component.dart';

Map<String, Object?> _readConfig(String name) {
  final file = File('config/apps/$name.json');
  expect(file.existsSync(), isTrue, reason: '缺少 ${file.path}');
  return Map<String, Object?>.from(jsonDecode(file.readAsStringSync()) as Map);
}

void main() {
  test('ffmpeg 定义是可选组件：不可启动、带许可与非空说明', () {
    final json = _readConfig('ffmpeg');
    final definition = AppDefinition.tryParse(json);
    expect(definition, isNotNull);
    expect(definition!.isComponent, isTrue);
    expect(definition.launchable, isFalse);
    expect(definition.hasGuiSurface, isFalse);
    expect(definition.instructions.trim(), isNotEmpty);
    expect(definition.license.toLowerCase(), contains('lgpl'));
    expect(definition.license.toLowerCase(), isNot(contains('gpl-2.0-only')));
  });

  test('cef 定义是可选组件：不可启动、tar.bz2 制品带 sha256 与入口', () {
    final json = _readConfig('cef');
    final definition = AppDefinition.tryParse(json);
    expect(definition, isNotNull);
    expect(definition!.id, 'cef');
    expect(definition.isComponent, isTrue);
    expect(definition.launchable, isFalse);
    expect(definition.instructions.trim(), isNotEmpty);
    expect(definition.license, 'BSD-3-Clause');
    expect(definition.artifacts, isNotEmpty);
    for (final artifact in definition.artifacts) {
      expect(artifact.format, ArtifactFormat.tarBz2);
      expect(artifact.sha256, hasLength(64));
      expect(artifact.url, startsWith('https://'));
      expect(artifact.executable, isNotEmpty);
    }
    final windows = definition.artifactFor(
      AppArtifactTargets.windows,
      AppArtifactTargets.x64,
    );
    expect(windows?.executable, 'Release/libcef.dll');
    // 原生宿主目前只实现 Windows x64，组件暂只登记该平台制品。
    expect(definition.artifacts, hasLength(1));
    expect(windows?.platform, AppArtifactTargets.windows);
    expect(windows?.arch, AppArtifactTargets.x64);
    expect(
      definition.hasInstallSourceFor(AppArtifactTargets.macos, arch: 'arm64'),
      isFalse,
    );
    expect(
      definition.hasInstallSourceFor(AppArtifactTargets.linux, arch: 'x64'),
      isFalse,
    );
  });

  test('登记制品：同平台/架构覆盖，其它平台保留', () {
    final base = _readConfig('ffmpeg');
    final once = registerComponentArtifact(
      definitionJson: base,
      platform: 'windows',
      arch: 'x64',
      sha256: 'a' * 64,
      size: 1024,
      url: 'https://cdn.test/ffmpeg-win-x64.zip',
    );
    final twice = registerComponentArtifact(
      definitionJson: once,
      platform: 'windows',
      arch: 'x64',
      sha256: 'b' * 64,
      size: 2048,
      url: 'https://cdn.test/ffmpeg-win-x64-v2.zip',
    );
    final mac = registerComponentArtifact(
      definitionJson: twice,
      platform: 'macos',
      arch: 'arm64',
      sha256: 'c' * 64,
      size: 4096,
      url: 'https://cdn.test/ffmpeg-mac-arm64.zip',
    );

    final artifacts = mac['artifacts'] as List<Object?>;
    expect(artifacts, hasLength(2));
    final windows = artifacts.cast<Map<String, Object?>>().firstWhere(
      (item) => item['platform'] == 'windows',
    );
    expect(windows['sha256'], 'b' * 64);
    expect(windows['size'], 2048);
    expect(mac['launchable'], isFalse);

    final definition = AppDefinition.tryParse(mac);
    expect(definition, isNotNull);
    expect(
      definition!
          .artifactFor(AppArtifactTargets.windows, AppArtifactTargets.x64)
          ?.sha256,
      'b' * 64,
    );
  });

  test('登记制品时拒绝非组件定义与非法参数', () {
    final notComponent = Map<String, Object?>.from(_readConfig('git'));
    expect(
      () => registerComponentArtifact(
        definitionJson: notComponent,
        platform: 'windows',
        arch: 'x64',
        sha256: 'a' * 64,
        size: 1,
        url: 'https://cdn.test/x.zip',
      ),
      throwsArgumentError,
    );
    final component = _readConfig('ffmpeg');
    expect(
      () => registerComponentArtifact(
        definitionJson: component,
        platform: 'windows',
        arch: 'x64',
        sha256: 'not-a-sha',
        size: 1,
        url: 'https://cdn.test/x.zip',
      ),
      throwsArgumentError,
    );
    expect(
      () => registerComponentArtifact(
        definitionJson: component,
        platform: 'windows',
        arch: 'x64',
        sha256: 'a' * 64,
        size: 0,
        url: 'https://cdn.test/x.zip',
      ),
      throwsArgumentError,
    );
  });
}
