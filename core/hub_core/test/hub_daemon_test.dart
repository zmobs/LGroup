import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

Future<int> _rawStatus(HubControlEndpoint endpoint, String path) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(endpoint.uri(path));
    final response = await request.close();
    await response.drain<void>();
    return response.statusCode;
  } finally {
    client.close(force: true);
  }
}

void main() {
  late Directory temp;
  late HubPaths paths;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_daemon_');
    paths = HubPaths(temp.path);
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('daemon 启动、健康/状态/命令、单实例锁与优雅停止', () async {
    var counter = 0;
    final daemon = HubDaemon(
      paths: paths,
      commands: <String, HubDaemonCommand>{
        'test.counter': (Map<String, dynamic> args, HubControlInvoke invoke) {
          counter++;
          return <String, dynamic>{
            'count': counter,
            'arg': args['x'],
            'principal': invoke.principalId,
          };
        },
      },
    );
    final endpoint = await daemon.start(primaryTerminalId: 'term_primary');
    expect(daemon.isRunning, isTrue);
    expect(endpoint.host, '127.0.0.1');
    expect(endpoint.service, kHubControlService);
    expect(endpoint.pid, pid);
    expect(paths.endpointFile.existsSync(), isTrue);
    expect(paths.portFile.readAsStringSync().trim(), '${endpoint.port}');
    expect(daemon.identity!.primaryTerminalId, 'term_primary');

    // 未鉴权存活探针 200；/v1 无 token 401。
    expect(await _rawStatus(endpoint, '/healthz'), 200);
    expect(await _rawStatus(endpoint, '/v1/status'), 401);
    expect(await _rawStatus(endpoint, '/v1/health'), 401);

    final client = HubControlClient(paths);
    addTearDown(client.close);
    final health = await client.health();
    expect(health['service'], kHubControlService);
    expect(health['hubId'], daemon.identity!.hubId);
    expect(health['schemaVersion'], kHubSchemaVersion);
    expect(health['protocol'], 1);

    final status = await client.status();
    expect(status['alive'], isTrue);
    expect(status['hubId'], daemon.identity!.hubId);
    expect(status['dataDirectory'], paths.dataDirectory.path);
    expect(status['peers'], isEmpty);
    expect(status['backup'], containsPair('enabled', false));

    final pong = await client.invoke('hub.ping');
    expect(pong['pong'], isTrue);
    expect(pong['now'], isA<int>());

    // 带 reqId 的扩展命令幂等：重放不重复执行。
    final first = await client.invoke(
      'test.counter',
      args: <String, dynamic>{'x': 'a'},
      principalId: 'ui:test',
      reqId: 'req-1',
    );
    final replay = await client.invoke(
      'test.counter',
      args: <String, dynamic>{'x': 'b'},
      principalId: 'ui:test',
      reqId: 'req-1',
    );
    expect(first['count'], 1);
    expect(replay['count'], 1);
    expect(replay['arg'], 'a');
    expect(replay['principal'], 'ui:test');
    expect(counter, 1);

    final other = await client.invoke(
      'test.counter',
      args: <String, dynamic>{'x': 'c'},
      principalId: 'ui:test',
      reqId: 'req-2',
    );
    expect(other['count'], 2);
    expect(counter, 2);

    // 未知命令 404 映射为控制异常。
    await expectLater(
      client.invoke('hub.unknown'),
      throwsA(
        isA<HubControlException>().having(
          (HubControlException e) => e.code,
          'code',
          'unknown_command',
        ),
      ),
    );

    // 同数据目录第二个 daemon 被单实例锁拒绝，且不影响第一个。
    final second = HubDaemon(paths: paths);
    await expectLater(
      () => second.start(),
      throwsA(isA<HubAlreadyRunningException>()),
    );
    expect(second.isRunning, isFalse);
    expect((await client.health())['pid'], pid);

    // 优雅停止：端点文件/端口清理，客户端报告未运行。
    await daemon.stop();
    expect(daemon.isRunning, isFalse);
    expect(paths.endpointFile.existsSync(), isFalse);
    expect(paths.portFile.existsSync(), isFalse);
    await expectLater(client.status(), throwsA(isA<HubNotRunningException>()));
    // 可重复 stop。
    await daemon.stop();

    // 重启沿用同一个 hubId（身份持久化）。
    final restarted = await daemon.start();
    expect(restarted.hubId, endpoint.hubId);
    expect((await client.status())['hubId'], endpoint.hubId);
    await daemon.stop();
  });

  test('hub.shutdown 命令停止 daemon 并删除端点文件', () async {
    final daemon = HubDaemon(paths: paths);
    await daemon.start();
    final client = HubControlClient(paths);
    addTearDown(client.close);
    final result = await client.shutdown();
    expect(result['stopping'], isTrue);
    await daemon.done.timeout(const Duration(seconds: 5));
    expect(daemon.isRunning, isFalse);
    expect(paths.endpointFile.existsSync(), isFalse);
  });

  test('残留端点文件（连接被拒）被视为未运行', () async {
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final deadPort = probe.port;
    await probe.close();
    await HubControlEndpoint.write(
      paths.endpointFile,
      HubControlEndpoint(
        service: kHubControlService,
        version: kHubCoreVersion,
        protocol: 1,
        pid: 999999,
        host: '127.0.0.1',
        port: deadPort,
        token: generateControlToken(),
        dataDirectory: paths.dataDirectory.path,
        startedAt: DateTime.utc(2026, 12, 28),
      ),
    );
    final client = HubControlClient(paths);
    addTearDown(client.close);
    await expectLater(client.status(), throwsA(isA<HubNotRunningException>()));
  });

  test('端点文件 JSON 往返与非法字段拒绝', () {
    final endpoint = HubControlEndpoint(
      service: kHubControlService,
      version: kHubCoreVersion,
      protocol: 1,
      pid: pid,
      host: '127.0.0.1',
      port: 12345,
      token: 'tok',
      dataDirectory: '/tmp/data',
      startedAt: DateTime.utc(2026, 12, 28, 1, 2, 3),
      hubId: 'hub_1',
      schemaVersion: 1,
    );
    final decoded = jsonDecode(jsonEncode(endpoint.toJson()));
    final parsed = HubControlEndpoint.fromJson(
      Map<String, dynamic>.from(decoded as Map),
    );
    expect(parsed.port, 12345);
    expect(parsed.hubId, 'hub_1');
    expect(parsed.startedAt, DateTime.utc(2026, 12, 28, 1, 2, 3));
    expect(
      parsed.uri('/v1/status').toString(),
      'http://127.0.0.1:12345/v1/status',
    );

    expect(
      () => HubControlEndpoint.fromJson(<String, dynamic>{
        'service': kHubControlService,
        'version': kHubCoreVersion,
        'protocol': 1,
        'pid': 1,
        'host': '10.0.0.5',
        'port': 1,
        'token': 't',
        'dataDirectory': '/tmp',
        'startedAt': DateTime.utc(2026).toIso8601String(),
      }),
      throwsA(isA<HubControlException>()),
    );
  });

  test('loopback Host 头与常量时间比较辅助函数', () {
    expect(isLoopbackHostHeader('127.0.0.1:48986'), isTrue);
    expect(isLoopbackHostHeader('localhost:1234'), isTrue);
    expect(isLoopbackHostHeader('[::1]:1234'), isTrue);
    expect(isLoopbackHostHeader('evil.example:1234'), isFalse);
    expect(isLoopbackHostHeader(null), isFalse);
    expect(hubConstantTimeEquals('abc', 'abc'), isTrue);
    expect(hubConstantTimeEquals('abc', 'abd'), isFalse);
    expect(hubConstantTimeEquals('abc', 'abcd'), isFalse);
  });
}
