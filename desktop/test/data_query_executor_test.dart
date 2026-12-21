import 'package:dobuilder_app_kit/services/data_query/data_query_executor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('领域名单与帧类型反解一致，未知领域不路由', () {
    expect(
      kPrimaryDataQueryDomains,
      containsAll(<String>['diary', 'music', 'library']),
    );
    expect(primaryDataQueryDomain('vault.query'), isEmpty);
    expect(primaryDataQueryDomain('diary.query'), 'diary');
    expect(primaryDataQueryDomain('music.query'), 'music');
    expect(primaryDataQueryDomain('diary.query.result'), isEmpty);
    expect(primaryDataQueryDomain('bot_task'), isEmpty);
  });

  test('未注册领域与未声明操作收敛成稳定错误码', () async {
    final registry = DataQueryRegistry();
    expect(
      await registry.execute(
        domain: 'diary',
        op: 'list',
        requesterTerminalId: 't1',
      ),
      <String, Object?>{'ok': false, 'code': DataQueryErrorCodes.unavailable},
    );

    registry.register(
      DelegatedDataQueryExecutor(
        domain: 'diary',
        ops: const <String>{'list'},
        handler: (op, terminalId, args) async => <String, Object?>{
          'ok': true,
          'entries': <String>['a'],
        },
      ),
    );
    expect(
      await registry.execute(
        domain: 'diary',
        op: 'read', // 未声明
        requesterTerminalId: 't1',
      ),
      <String, Object?>{'ok': false, 'code': DataQueryErrorCodes.invalidOp},
    );
  });

  test('执行器异常不外泄，收敛成 unavailable', () async {
    final registry = DataQueryRegistry()
      ..register(
        DelegatedDataQueryExecutor(
          domain: 'music',
          ops: const <String>{'get'},
          handler: (op, terminalId, args) =>
              throw StateError('secret path /Users/me/secret'),
        ),
      );
    final result = await registry.execute(
      domain: 'music',
      op: 'get',
      requesterTerminalId: 't1',
    );
    expect(result, <String, Object?>{'ok': false, 'code': 'unavailable'});
    expect(result.toString(), isNot(contains('/Users/me/secret')));
  });

  test('只允许约定的参数字段透传，不携带票据与自填身份', () {
    final args = dataQueryArgsFromFrame(<String, dynamic>{
      'grant': 'local-token',
      'id': 'd_1',
      'limit': 5,
      'requesterTerminalId': 'forged',
      'type': 'diary.query',
    });
    expect(args, <String, dynamic>{'id': 'd_1', 'limit': 5});
    expect(args.containsKey('grant'), isFalse);
    expect(args.containsKey('requesterTerminalId'), isFalse);
  });

  test('注册表按领域隔离，后注册的同名执行器覆盖旧实现', () async {
    final registry = DataQueryRegistry()
      ..register(
        DelegatedDataQueryExecutor(
          domain: 'library',
          ops: const <String>{'list'},
          handler: (op, terminalId, args) async => <String, Object?>{
            'ok': true,
            'who': 'first',
          },
        ),
      )
      ..register(
        DelegatedDataQueryExecutor(
          domain: 'library',
          ops: const <String>{'list'},
          handler: (op, terminalId, args) async => <String, Object?>{
            'ok': true,
            'who': 'second',
          },
        ),
      );
    expect(registry.domains(), <String>{'library'});
    final result = await registry.execute(
      domain: 'library',
      op: 'list',
      requesterTerminalId: 't1',
    );
    expect(result['who'], 'second');
  });
}
