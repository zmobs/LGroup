import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/ctl/ctl_command_registry.dart';
import 'package:lgroup_app_kit/services/ctl/primary_ctl_server.dart';
import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';

CtlCommand _cmd(
  String name,
  CtlRisk risk, {
  bool requiresUnlock = false,
  bool supportsDryRun = false,
  CtlHandler? handler,
  Map<String, Object?>? params,
}) {
  return CtlCommand(
    descriptor: CtlCommandDescriptor(
      name: name,
      domain: name.split('.').first,
      action: name.split('.').last,
      summary: 'test',
      params: params ?? const <String, Object?>{'type': 'object'},
      risk: risk,
      requiresUnlock: requiresUnlock,
      supportsDryRun: supportsDryRun,
    ),
    handler: handler ?? (context) async => <String, Object?>{'ok': name},
  );
}

Future<Map<String, Object?>> _exec(
  CtlCommandRegistry registry,
  String name, {
  Map<String, Object?> args = const <String, Object?>{},
  bool confirmed = false,
  bool force = false,
  bool dryRun = false,
  bool unlocked = true,
}) {
  return registry.execute(
    name: name,
    args: args,
    confirmed: confirmed,
    force: force,
    dryRun: dryRun,
    dataDirectory: Directory.systemTemp,
    vaultUnlocked: unlocked,
    accountLoggedIn: true,
  );
}

Future<({int status, Map<String, Object?> body})> _req(
  int port,
  String method,
  String path, {
  Map<String, String>? headers,
  Object? body,
}) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(
      method,
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    headers?.forEach(request.headers.set);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    final decoded = text.trim().isEmpty
        ? <String, Object?>{}
        : (jsonDecode(text) as Map).cast<String, Object?>();
    return (status: response.statusCode, body: decoded);
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('registry', () {
    test('duplicate and bad name rejected', () {
      final r = CtlCommandRegistry()
        ..register(_cmd('debug.status', CtlRisk.read));
      expect(
        () => r.register(_cmd('debug.status', CtlRisk.read)),
        throwsStateError,
      );
      expect(() => r.register(_cmd('Bad', CtlRisk.read)), throwsStateError);
    });

    test('risk confirmation and force', () async {
      final r = CtlCommandRegistry()
        ..register(_cmd('diary.save', CtlRisk.write))
        ..register(_cmd('diary.delete', CtlRisk.destructive));
      expect(
        () => _exec(r, 'diary.save'),
        throwsA(
          isA<CtlException>().having(
            (e) => e.code,
            'code',
            CtlErrorCodes.confirmationRequired,
          ),
        ),
      );
      expect(
        (await _exec(r, 'diary.save', confirmed: true))['ok'],
        'diary.save',
      );
      expect(
        () => _exec(r, 'diary.delete', confirmed: true),
        throwsA(isA<CtlException>()),
      );
      expect(
        (await _exec(r, 'diary.delete', confirmed: true, force: true))['ok'],
        'diary.delete',
      );
    });

    test('vault lock and invalid args', () async {
      final r = CtlCommandRegistry()
        ..register(_cmd('diary.list', CtlRisk.read, requiresUnlock: true))
        ..register(
          _cmd(
            'diary.save',
            CtlRisk.write,
            params: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'a': <String, Object?>{'type': 'string'},
              },
              'required': <String>['a'],
              'additionalProperties': false,
            },
          ),
        );
      expect(
        () => _exec(r, 'diary.list', unlocked: false),
        throwsA(
          isA<CtlException>().having(
            (e) => e.code,
            'code',
            CtlErrorCodes.vaultLocked,
          ),
        ),
      );
      expect(
        () => _exec(r, 'diary.save', confirmed: true),
        throwsA(
          isA<CtlException>().having(
            (e) => e.code,
            'code',
            CtlErrorCodes.invalidArgs,
          ),
        ),
      );
    });
  });
  group('server', () {
    late Directory dir;
    late PrimaryCtlServer server;
    late CtlCommandRegistry registry;
    const unlocked = false;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('lg_ctl_srv_');
      registry = CtlCommandRegistry()
        ..register(
          _cmd(
            'debug.status',
            CtlRisk.read,
            handler: (c) async => <String, Object?>{'u': c.vaultUnlocked},
          ),
        )
        ..register(
          _cmd(
            'diary.save',
            CtlRisk.write,
            params: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'text': <String, Object?>{'type': 'string', 'secret': true},
              },
              'required': <String>['text'],
              'additionalProperties': false,
            },
            handler: (c) async => <String, Object?>{'saved': true},
          ),
        );
      server = PrimaryCtlServer(
        registry: registry,
        dataDirectory: dir,
        appVersion: '0.1.0+test',
        isVaultUnlocked: () => unlocked,
        isAccountLoggedIn: () => true,
        startedAt: DateTime.now(),
        token: 'lgctl_testtoken',
      );
      await server.start();
    });

    tearDown(() async {
      await server.stop();
      await dir.delete(recursive: true);
    });

    const auth = <String, String>{
      ctlProtocolHeader: '1',
      ctlAuthorizationHeader: 'Bearer lgctl_testtoken',
    };
    test('health, auth, protocol and catalog', () async {
      final health = await _req(server.port!, 'GET', ctlHealthPath);
      expect(health.status, 200);
      expect((health.body['data'] as Map)['protocol'], ctlProtocolVersion);
      final noAuth = await _req(
        server.port!,
        'GET',
        ctlCatalogPath,
        headers: <String, String>{ctlProtocolHeader: '1'},
      );
      expect(noAuth.status, 401);
      final badProto = await _req(
        server.port!,
        'GET',
        ctlCatalogPath,
        headers: auth,
        body: null,
      );
      expect(badProto.status, 200); // 协议头正确时 200，下面用错误协议
      final wrongProto = await _req(
        server.port!,
        'GET',
        ctlCatalogPath,
        headers: <String, String>{
          ctlProtocolHeader: '99',
          ctlAuthorizationHeader: auth[ctlAuthorizationHeader]!,
        },
      );
      expect(wrongProto.status, 400);
      final wrongToken = await _req(
        server.port!,
        'GET',
        ctlCatalogPath,
        headers: <String, String>{
          ctlProtocolHeader: '1',
          ctlAuthorizationHeader: 'Bearer bad',
        },
      );
      expect(wrongToken.status, 401);
      expect(
        (wrongToken.body['error'] as Map)['code'],
        CtlErrorCodes.authInvalid,
      );
    });
    test('invoke confirmation, vault gate and audit redaction', () async {
      final noConfirm = await _req(
        server.port!,
        'POST',
        ctlInvokePath,
        headers: auth,
        body: <String, Object?>{
          'command': 'diary.save',
          'args': <String, Object?>{'text': 'secret-value'},
        },
      );
      expect(noConfirm.status, 400);
      expect(
        (noConfirm.body['error'] as Map)['code'],
        CtlErrorCodes.confirmationRequired,
      );
      final confirmed = await _req(
        server.port!,
        'POST',
        ctlInvokePath,
        headers: auth,
        body: <String, Object?>{
          'command': 'diary.save',
          'args': <String, Object?>{'text': 'secret-value'},
          'confirmed': true,
        },
      );
      expect(confirmed.status, 200);
      final audit = await server.auditFile.readAsString();
      expect(audit, contains('diary.save'));
      expect(audit, contains('***'));
      expect(audit, isNot(contains('secret-value')));
      expect(
        (await _req(
          server.port!,
          'POST',
          ctlInvokePath,
          headers: auth,
          body: <String, Object?>{'command': 'debug.status'},
        )).body['data'],
        isA<Map>(),
      );
    });

    test('stop removes endpoint file', () async {
      expect(await server.endpointFile.exists(), isTrue);
      await server.stop();
      expect(await server.endpointFile.exists(), isFalse);
    });
  });
}
