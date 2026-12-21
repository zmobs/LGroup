import 'dart:io';

import 'package:dobuilder_agent_protocol/dobuilder_agent_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('控制面地址解析', () {
    test('带前缀的地址按前缀选传输', () {
      final unix = controlEndpointFor('unix:/tmp/worker.sock');
      expect(unix, isA<UnixControlEndpoint>());
      expect(unix.markerPath, '/tmp/worker.sock');

      final tcp = controlEndpointFor('tcp:/tmp/worker.port');
      expect(tcp, isA<LoopbackControlEndpoint>());
      expect(tcp.markerPath, '/tmp/worker.port');
    });

    test('裸地址按宿主平台兜底', () {
      expect(
        controlEndpointFor('/tmp/worker.port', platform: 'windows'),
        isA<LoopbackControlEndpoint>(),
      );
      expect(
        controlEndpointFor('/tmp/worker.sock', platform: 'linux'),
        isA<UnixControlEndpoint>(),
      );
    });

    test('令牌文件路径就是标记文件加后缀', () {
      final endpoint = controlEndpointFor('unix:/tmp/x/worker.sock');
      expect(endpoint.tokenPath, '/tmp/x/worker.sock$kControlTokenSuffix');
    });

    test('平台默认标记文件名两者不同', () {
      final root = Directory(p.join(Directory.systemTemp.path, 'apx'));
      final windows = defaultControlMarkerPath(root, platform: 'windows');
      final linux = defaultControlMarkerPath(root, platform: 'linux');
      expect(p.basename(windows), kControlPortFileName);
      expect(p.basename(linux), kControlSocketFileName);
      expect(usesLoopbackControl('win32'), isTrue);
      expect(usesLoopbackControl('macos'), isFalse);
    });
  });

  group('实例目录解析', () {
    test('显式 config-dir 就是基础目录', () {
      final base = p.join(Directory.systemTemp.path, 'apx-base');
      final instance = resolveAgentInstance(
        environment: const <String, String>{},
        configDirectory: base,
      );
      expect(instance.root.path, base);
      expect(instance.isNamed, isFalse);
      expect(instance.label, 'default');
    });

    test('实例名在基础目录下多一层 instances/<名称>', () {
      final base = p.join(Directory.systemTemp.path, 'apx-base');
      final instance = resolveAgentInstance(
        environment: const <String, String>{},
        configDirectory: base,
        instance: 'work',
      );
      expect(instance.root.path, p.join(base, 'instances', 'work'));
      expect(instance.label, 'work');
      expect(
        instance.socketFile.path,
        p.join(instance.root.path, 'worker.sock'),
      );
    });

    test('环境变量与显式参数同义，非法实例名抛 FormatException', () {
      final base = p.join(Directory.systemTemp.path, 'apx-env');
      final fromEnv = resolveAgentInstance(
        environment: <String, String>{
          kConfigDirEnvVar: base,
          kInstanceEnvVar: 'a1',
        },
      );
      expect(fromEnv.root.path, p.join(base, 'instances', 'a1'));

      expect(
        () => resolveAgentInstance(
          environment: <String, String>{kConfigDirEnvVar: base},
          instance: 'Bad Name',
        ),
        throwsFormatException,
      );
    });

    test('没有任何覆盖时落到平台默认目录', () {
      final env = <String, String>{
        kConfigDirEnvVar: p.join(Directory.systemTemp.path, 'apx-default'),
      };
      expect(
        resolveAgentInstance(environment: env).root.path,
        env[kConfigDirEnvVar],
      );
    });
  });

  group('事件序号丢帧检测', () {
    test('首次事件与旧 daemon 的缺 seq 都不误报', () {
      expect(detectSequenceGap(null, 1), isNull);
      expect(detectSequenceGap(3, null), isNull);
      expect(detectSequenceGap(null, null), isNull);
    });

    test('连续序号不报 gap', () {
      expect(detectSequenceGap(1, 2), isNull);
      expect(detectSequenceGap(41, 42), isNull);
    });

    test('跳号与倒退都报 gap，并给出期望值', () {
      final skipped = detectSequenceGap(3, 5);
      expect(skipped?.expected, 4);
      expect(skipped?.actual, 5);

      final backward = detectSequenceGap(5, 3);
      expect(backward?.expected, 6);
      expect(backward?.actual, 3);
    });
  });
}
