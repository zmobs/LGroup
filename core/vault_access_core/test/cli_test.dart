import 'dart:convert';

import 'package:dobuilder_vault_access_core/vault_access_core.dart';
import 'package:test/test.dart';

import 'support/fake_vault_server.dart';

void main() {
  late FakeVaultServer server;

  setUp(() async {
    server = await FakeVaultServer.start();
  });

  tearDown(() async {
    await server.close();
  });

  Future<({int code, Map<String, Object?> json, String err})> run(
    List<String> args, {
    String? keypass,
  }) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runVaultCli(
      args,
      out: out,
      err: err,
      environment: const <String, String>{},
      keypassOverride: keypass ?? server.token,
      endpointFileOverride: server.endpointFile,
    );
    final text = out.toString().trim();
    final errorText = err.toString().trim();
    final jsonText = text.startsWith('{')
        ? text
        : (errorText.startsWith('{') ? errorText : '');
    final decoded = jsonText.isEmpty
        ? <String, Object?>{}
        : (jsonDecode(jsonText) as Map).cast<String, Object?>();
    return (code: code, json: decoded, err: errorText);
  }

  test('status --json', () async {
    final result = await run(<String>['status', '--json']);
    expect(result.code, vaultExitOk);
    expect(result.json['ok'], isTrue);
    final data = result.json['data']! as Map;
    expect(data['unlocked'], isTrue);
    expect(data['keypassLabel'], '测试 keypass');
  });

  test('list --json 返回已开放选项', () async {
    final result = await run(<String>['list', '--json']);
    expect(result.code, vaultExitOk);
    final data = result.json['data']! as Map;
    final shares = data['shares']! as List;
    expect(shares, hasLength(2));
    final first = shares.first as Map;
    expect(first['shareId'], server.apiShareId);
    expect(first.containsKey('entryId'), isFalse);
    expect(first.containsKey('key'), isFalse);
  });

  test('get --json 与人类可读输出', () async {
    final jsonResult = await run(<String>['get', server.apiShareId, '--json']);
    expect(jsonResult.code, vaultExitOk);
    final data = jsonResult.json['data']! as Map;
    expect(data['value'], 'tok-1');

    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runVaultCli(
      <String>['get', server.keyShareId],
      out: out,
      err: err,
      environment: const <String, String>{},
      keypassOverride: server.token,
      endpointFileOverride: server.endpointFile,
    );
    expect(code, vaultExitOk);
    expect(out.toString(), contains('BEGIN KEY'));
    expect(err.toString(), isEmpty);
  });

  test('缺少 keypass 返回 3', () async {
    final result = await run(<String>['status', '--json'], keypass: '');
    expect(result.code, vaultExitAuth);
    final error = result.json['error']! as Map;
    expect(error['code'], 'keypass_missing');
  });

  test('锁箱返回 4', () async {
    server.locked = true;
    final result = await run(<String>['list', '--json']);
    expect(result.code, vaultExitUnavailable);
    final error = result.json['error']! as Map;
    expect(error['code'], 'vault_locked');
  });

  test('未知参数返回 2', () async {
    final result = await run(<String>['status', '--nope', '--json']);
    expect(result.code, vaultExitUsage);
    final error = result.json['error']! as Map;
    expect(error['code'], 'usage');
  });
}
