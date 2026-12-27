import 'dart:convert';
import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:test/test.dart';

import 'support/fake_ctl_server.dart';

void main() {
  late FakeCtlServer server;

  setUp(() async {
    server = await FakeCtlServer.start();
  });

  tearDown(() async {
    await server.close();
  });

  Future<({int code, String out, String err})> run(
    List<String> args, {
    Map<String, String>? env,
    bool endpoint = true,
  }) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runLgctlCli(
      args,
      out: out,
      err: err,
      environment: env ?? <String, String>{},
      endpointFileOverride: endpoint
          ? server.endpointFile
          : File('/nonexistent-endpoint.json'),
    );
    return (code: code, out: out.toString().trim(), err: err.toString().trim());
  }

  test('status --json invokes debug.status', () async {
    server.onInvoke = (command, body) async => <String, Object?>{
      'command': command,
    };
    final r = await run(<String>['status', '--json']);
    expect(r.code, ctlExitOk);
    final json = jsonDecode(r.out) as Map;
    expect(json['ok'], isTrue);
    expect((json['data'] as Map)['command'], 'debug.status');
  });

  test('missing endpoint returns exit 2', () async {
    final r = await run(<String>['status', '--json'], endpoint: false);
    expect(r.code, ctlExitNotRunning);
    final json = jsonDecode(r.out) as Map;
    expect((json['error'] as Map)['code'], 'app_not_running');
  });

  test('write without --yes returns exit 4', () async {
    server.onInvoke = (command, body) async {
      throw const CtlException(CtlErrorCodes.confirmationRequired, '需要确认');
    };
    final r = await run(<String>[
      'diary',
      'save',
      '--date',
      '2026-12-27',
      '--text',
      'hi',
      '--json',
    ]);
    expect(r.code, ctlExitConfirmation);
  });

  test('vault locked returns exit 5', () async {
    server.onInvoke = (command, body) async {
      throw const CtlException(CtlErrorCodes.vaultLocked, 'locked');
    };
    final r = await run(<String>['diary', 'list', '--json']);
    expect(r.code, ctlExitPrecondition);
  });

  test('catalog lists domain commands', () async {
    final r = await run(<String>['catalog', 'diary', '--json']);
    expect(r.code, ctlExitOk);
    final data = (jsonDecode(r.out) as Map)['data'] as Map;
    expect((data['commands'] as List).length, 2);
  });

  test('vault command resolves nested action and sends grant', () async {
    server.onInvoke = (command, body) async => <String, Object?>{
      'command': command,
      'grant': body['grant'],
    };
    final r = await run(<String>[
      'vault',
      'folders',
      'list',
      '--grant',
      'lgvg_testtoken',
      '--json',
    ]);
    expect(r.code, ctlExitOk);
    final data = (jsonDecode(r.out) as Map)['data'] as Map;
    expect(data['command'], 'vault.folders.list');
    expect(data['grant'], 'lgvg_testtoken');
  });
}
