import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/services/agent/satellite_paths.dart';
import 'package:dobuilder_agent_protocol/dobuilder_agent_protocol.dart'
    show kConfigDirEnvVar, kInstanceEnvVar;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('分身 UI 的目录解析', () {
    late AppConfig previous;
    late Directory root;

    setUp(() {
      previous = AppConfig.instance;
      root = Directory.systemTemp.createTempSync('dobuilder-satellite-paths-');
      AppConfig.instance = AppConfig(rootDirectory: root);
    });

    tearDown(() {
      AppConfig.instance = previous;
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    });

    test('默认仍是 <主数据目录>/agent，不碰 worker 的身份文件', () {
      final resolved = resolveSatelliteRoot(
        environment: const <String, String>{},
      );
      expect(p.equals(resolved.path, p.join(root.path, 'agent')), isTrue);
    });

    test('显式 config-dir 时跟着走（UI 与 worker 可以共用一个实例根）', () {
      final configured = p.join(root.path, 'instance');
      final resolved = resolveSatelliteRoot(
        environment: <String, String>{kConfigDirEnvVar: configured},
      );
      expect(p.equals(resolved.path, configured), isTrue);
    });

    test('实例名在基础目录下多一层 instances/<名称>', () {
      final configured = p.join(root.path, 'instance');
      final resolved = resolveSatelliteRoot(
        environment: <String, String>{
          kConfigDirEnvVar: configured,
          kInstanceEnvVar: 'ops',
        },
      );
      expect(
        p.equals(resolved.path, p.join(configured, 'instances', 'ops')),
        isTrue,
      );
    });

    test('实例名非法时退回默认目录，不把 UI 卡在启动阶段', () {
      final resolved = resolveSatelliteRoot(
        environment: const <String, String>{kInstanceEnvVar: 'Bad Name'},
      );
      expect(p.equals(resolved.path, p.join(root.path, 'agent')), isTrue);
    });
  });
}
