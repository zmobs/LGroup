import 'package:flutter_test/flutter_test.dart';

import 'package:dobuilder_app_kit/models/serve_runner.dart';

void main() {
  group('运行器注册表', () {
    test('内置 flutter-web / go / java / flutter-windows', () {
      expect(ServeRunnerSpec.isKnown('flutter-web'), isTrue);
      expect(ServeRunnerSpec.isKnown('go'), isTrue);
      expect(ServeRunnerSpec.isKnown('java'), isTrue);
      expect(ServeRunnerSpec.isKnown('flutter-windows'), isTrue);
      expect(ServeRunnerSpec.isKnown('nexus'), isFalse);
    });

    test('id 忽略大小写与首尾空白', () {
      expect(ServeRunnerSpec.find(' Flutter-WEB ')?.id, 'flutter-web');
    });

    test('需要端口的运行器都声明了 {port} 占位符', () {
      for (final spec in kServeRunnerSpecs.values) {
        if (spec.requiresPort) {
          expect(
            spec.commandTemplate.contains('{port}') ||
                spec.id == 'go' ||
                spec.id == 'java',
            isTrue,
            reason: '${spec.id} 需要端口时应有明确注入方式',
          );
        }
      }
    });
  });

  group('expandRunnerCommand', () {
    test('替换端口', () {
      expect(
        expandRunnerCommand(
          'flutter run -d web-server --web-port {port}',
          port: 8123,
        ),
        'flutter run -d web-server --web-port 8123',
      );
    });

    test('产物路径加引号，容纳空格', () {
      expect(
        expandRunnerCommand(
          'java -jar {artifact}',
          artifact: r'C:\a b\app.jar',
        ),
        r'java -jar "C:\a b\app.jar"',
      );
    });

    test('缺产物时直接报错，不生成错误命令', () {
      expect(
        () => expandRunnerCommand('java -jar {artifact}'),
        throwsA(isA<StateError>()),
      );
    });

    test('没有端口时不残留占位符', () {
      expect(expandRunnerCommand('run --port {port}'), 'run --port');
    });
  });

  group('tcpListenerPid', () {
    const sample = '''
活动连接

  协议  本地地址          外部地址        状态           PID
  TCP    0.0.0.0:52396          0.0.0.0:0              LISTENING       33276
  TCP    127.0.0.1:52396        127.0.0.1:52410        ESTABLISHED     33276
  TCP    0.0.0.0:8080           0.0.0.0:0              LISTENING       1200
''';

    test('只认 LISTENING 的 TCP 行', () {
      expect(tcpListenerPid(sample, 52396), 33276);
      expect(tcpListenerPid(sample, 8080), 1200);
    });

    test('端口未被监听时返回 null', () {
      expect(tcpListenerPid(sample, 9999), isNull);
    });

    test('不会把 5239 误判成 52396', () {
      expect(tcpListenerPid(sample, 5239), isNull);
    });

    test('空输出返回 null', () {
      expect(tcpListenerPid('', 8080), isNull);
    });
  });

  group('lsofListenerPid', () {
    test('取第一行数字', () {
      expect(lsofListenerPid('4321\n5678\n'), 4321);
      expect(lsofListenerPid(''), isNull);
    });
  });

  group('resolveRunnerUrl', () {
    test('固定端口时保留清单里写的地址', () {
      expect(
        resolveRunnerUrl('http://127.0.0.1:8080/', 8080),
        'http://127.0.0.1:8080/',
      );
    });

    test('自动分配端口时改写端口', () {
      expect(
        resolveRunnerUrl('http://127.0.0.1:8080/app', 45123),
        'http://127.0.0.1:45123/app',
      );
    });

    test('没有配置地址时按端口兜底', () {
      expect(resolveRunnerUrl('', 45123), 'http://127.0.0.1:45123');
      expect(resolveRunnerUrl('', null), '');
    });
  });

  group('resolveHealthUrl', () {
    test('相对路径按服务地址解析', () {
      expect(
        resolveHealthUrl('http://127.0.0.1:8080', '/healthz'),
        'http://127.0.0.1:8080/healthz',
      );
    });

    test('绝对地址原样使用', () {
      expect(
        resolveHealthUrl('http://127.0.0.1:8080', 'http://127.0.0.1:9000/ping'),
        'http://127.0.0.1:9000/ping',
      );
    });

    test('没有配置健康检查时为空', () {
      expect(resolveHealthUrl('http://127.0.0.1:8080', '  '), '');
    });
  });
}
