import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

Map<String, Object?> _validCleanup() {
  return <String, Object?>{
    'schemaVersion': 1,
    'appId': 'opencode',
    'name': 'OpenCode',
    'processNames': <Object?>['opencode', 'opencode.exe'],
    'reinstallCommand': 'npm i -g opencode-ai@latest',
    'targets': <Object?>[
      <String, Object?>{
        'path': r'$HOME/.config/opencode',
        'label': '配置',
        'group': '配置与数据',
        'level': 'data',
      },
      <String, Object?>{
        'path': r'$NPM_ROOT',
        'childrenPrefix': '.opencode-ai-',
        'label': 'npm 临时安装目录',
        'group': '程序安装',
        'level': 'program',
      },
    ],
  };
}

void main() {
  group('parsePluginCleanupSpec', () {
    test('合法清理规则', () {
      final result = parsePluginCleanupSpec(_validCleanup());
      expect(result.hasErrors, isFalse, reason: result.issues.join('\n'));
      final spec = result.value!;
      expect(spec.appId, 'opencode');
      expect(spec.processNames, <String>['opencode', 'opencode.exe']);
      expect(spec.targets, hasLength(2));
      expect(spec.targets[1].level, PluginCleanupLevel.program);
      expect(spec.targets[1].childrenPrefix, '.opencode-ai-');
      expect(spec.toJson()['targets'], hasLength(2));
    });

    test('非法路径模板会被拒绝', () {
      for (final value in <String>[
        'relative/path',
        r'$HOME/../secret',
        r'$HOME/*',
        r'$UNKNOWN/value',
        r'C:\Users\name\opencode',
        r'/$HOME/value',
        r'$HOME/.config$bad',
      ]) {
        final json = _validCleanup();
        (json['targets'] as List)[0] = <String, Object?>{
          'path': value,
          'label': '配置',
          'group': '配置与数据',
        };
        final result = parsePluginCleanupSpec(json);
        expect(result.value, isNull, reason: value);
        expect(result.hasErrors, isTrue, reason: value);
      }
    });

    test('非法 childrenPrefix、level 与进程名会被拒绝', () {
      final badPrefix = _validCleanup();
      (badPrefix['targets'] as List)[1] = <String, Object?>{
        'path': r'$NPM_ROOT',
        'childrenPrefix': '../ok',
        'label': '临时',
        'group': '程序安装',
      };
      expect(parsePluginCleanupSpec(badPrefix).value, isNull);

      final badLevel = _validCleanup();
      (badLevel['targets'] as List)[0] = <String, Object?>{
        'path': r'$HOME/.config/opencode',
        'label': '配置',
        'group': '配置与数据',
        'level': 'system',
      };
      expect(parsePluginCleanupSpec(badLevel).value, isNull);

      final badProcess = _validCleanup();
      badProcess['processNames'] = <Object?>['../opencode'];
      expect(parsePluginCleanupSpec(badProcess).value, isNull);
    });

    test('未知字段只记警告', () {
      final json = _validCleanup()..['extra'] = true;
      final result = parsePluginCleanupSpec(json);
      expect(result.ok, isTrue);
      expect(result.warnings.single.path, 'cleanup.extra');
    });
  });

  group('manifest.cleanup', () {
    test('cleanup 必须是包内 .json 相对路径', () {
      final valid = mottoManifest()..['cleanup'] = 'cleanup.json';
      final parsed = parsePluginManifest(valid);
      expect(parsed.value, isNotNull);
      expect(parsed.value!.cleanupPath, 'cleanup.json');

      for (final value in <String>[
        '../cleanup.json',
        r'C:\cleanup.json',
        'cleanup.txt',
      ]) {
        final json = mottoManifest()..['cleanup'] = value;
        expect(parsePluginManifest(json).value, isNull, reason: value);
      }
    });
  });
}
