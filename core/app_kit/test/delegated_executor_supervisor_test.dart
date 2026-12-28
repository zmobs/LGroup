import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:lgroup_app_kit/services/agent/delegated_executor_supervisor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  group('worker 校验', () {
    late Directory dir;
    late File agent;
    late File manifest;
    final agentName = Platform.isWindows
        ? 'dobuilder-agent.exe'
        : 'dobuilder-agent';

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('delegated_worker_');
      agent = File(p.join(dir.path, agentName));
      await agent.writeAsBytes(<int>[1, 2, 3]);
      manifest = File(p.join(dir.path, 'manifest.json'));
    });

    tearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    test('文件与哈希匹配时通过，构建标签回填', () async {
      final digest = crypto.sha256
          .convert(await agent.readAsBytes())
          .toString();
      await manifest.writeAsString(
        jsonEncode(<String, Object?>{
          'version': '0.1.0+abc1234.20261220',
          'files': <String, String>{agentName: digest},
        }),
      );
      final supervisor = DelegatedExecutorSupervisor(
        dataDirectory: dir,
        workerDirectory: dir,
      );
      expect(await supervisor.validateWorker(), isNull);
      expect(supervisor.workerVersion.value, contains('abc1234'));
      await supervisor.dispose();
    });

    test('哈希不匹配或文件缺失时拒绝启动', () async {
      await manifest.writeAsString(
        jsonEncode(<String, Object?>{
          'files': <String, String>{
            agentName: List<String>.filled(64, '0').join(),
          },
        }),
      );
      final supervisor = DelegatedExecutorSupervisor(
        dataDirectory: dir,
        workerDirectory: dir,
      );
      expect(
        await supervisor.validateWorker(),
        startsWith('worker_hash_mismatch'),
      );
      await agent.delete();
      expect(await supervisor.validateWorker(), startsWith('worker_missing'));
      await supervisor.dispose();
    });
  });

  test('委托实例目录固定在数据目录下的 delegated-worker', () async {
    final dir = Directory(p.join(Directory.systemTemp.path, 'delegated_root'));
    final supervisor = DelegatedExecutorSupervisor(dataDirectory: dir);
    expect(
      supervisor.instanceDirectory.path,
      p.join(dir.path, 'delegated-worker'),
    );
    await supervisor.dispose();
  });

  test('续签排期：长票据提前 5 分钟，短票据留一半，过期不排', () {
    const now = 1_700_000_000_000;
    expect(
      delegationRenewalDelay(now + 12 * 60 * 60 * 1000, now),
      const Duration(hours: 11, minutes: 55),
    );
    expect(
      delegationRenewalDelay(now + 4 * 60 * 1000, now),
      const Duration(minutes: 2),
    );
    expect(delegationRenewalDelay(now, now), isNull);
    expect(delegationRenewalDelay(now - 1, now), isNull);
    expect(delegationRenewalDelay(0, now), isNull);
  });

  test('申请委托票据解析响应，非 200 抛错', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/api/terminals/self/delegation');
      expect(request.headers['x-terminal-id'], 'term_1');
      expect(request.headers['x-terminal-token'], 'token_1');
      return http.Response(
        jsonEncode(<String, Object?>{
          'delegationId': 'dlg_1',
          'ticket': 'ticket_1',
          'expiresAt': 123,
        }),
        200,
      );
    });
    final ticket = await DelegatedExecutorSupervisor.requestTicket(
      serverUrl: 'https://example.com/',
      terminalId: 'term_1',
      terminalToken: 'token_1',
      client: client,
    );
    expect(ticket.delegationId, 'dlg_1');
    expect(ticket.ticket, 'ticket_1');
    expect(ticket.expiresAt, 123);

    final failing = MockClient((_) async => http.Response('denied', 403));
    await expectLater(
      DelegatedExecutorSupervisor.requestTicket(
        serverUrl: 'https://example.com',
        terminalId: 'term_1',
        terminalToken: 'token_1',
        client: failing,
      ),
      throwsStateError,
    );
  });
}
