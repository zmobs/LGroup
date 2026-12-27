import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:path/path.dart' as p;

typedef FakeInvokeHandler = Future<Map<String, Object?>> Function(
  String command,
  Map<String, Object?> body,
);

class FakeCtlServer {
  FakeCtlServer._(this._server, this.directory, this.token);

  final HttpServer _server;
  final Directory directory;
  final String token;

  FakeInvokeHandler? onInvoke;
  List<CtlCommandDescriptor> commands = <CtlCommandDescriptor>[
    const CtlCommandDescriptor(
      name: 'debug.status',
      domain: 'debug',
      action: 'status',
      summary: '应用状态',
      params: <String, Object?>{},
      risk: CtlRisk.read,
    ),
    const CtlCommandDescriptor(
      name: 'debug.doctor',
      domain: 'debug',
      action: 'doctor',
      summary: '自检',
      params: <String, Object?>{},
      risk: CtlRisk.read,
    ),
    const CtlCommandDescriptor(
      name: 'diary.save',
      domain: 'diary',
      action: 'save',
      summary: '写日记',
      params: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'date': <String, Object?>{'type': 'string'},
          'text': <String, Object?>{'type': 'string'},
        },
        'required': <String>['date', 'text'],
        'additionalProperties': false,
      },
      risk: CtlRisk.write,
      requiresUnlock: true,
    ),
    const CtlCommandDescriptor(
      name: 'diary.list',
      domain: 'diary',
      action: 'list',
      summary: '列出日记',
      params: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      },
      risk: CtlRisk.read,
      requiresUnlock: true,
    ),
    const CtlCommandDescriptor(
      name: 'vault.folders.list',
      domain: 'vault',
      action: 'folders.list',
      summary: '列出文件夹凭据',
      params: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
        'additionalProperties': false,
      },
      risk: CtlRisk.read,
      requiresUnlock: true,
      requiresAccount: true,
      requiresVaultGrant: true,
    ),
  ];

  int invokeCount = 0;
  Map<String, Object?>? lastInvokeBody;

  Directory get dataDirectory => Directory(p.join(directory.path, 'data'));

  File get endpointFile => ctlEndpointFileForDataDirectory(dataDirectory);

  static Future<FakeCtlServer> start() async {
    final directory = await Directory.systemTemp.createTemp('lgroup_ctl_test_');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeCtlServer._(server, directory, generateCtlToken());
    final dataDir = fake.dataDirectory;
    await Directory(p.join(dataDir.path, 'ctl')).create(recursive: true);
    await ctlEndpointFileForDataDirectory(dataDir).writeAsString(
      jsonEncode(
        CtlEndpoint(
          protocol: ctlProtocolVersion,
          port: server.port,
          pid: pid,
          startedAt: DateTime.now(),
          token: fake.token,
          appVersion: '0.1.0+test',
        ).toJson(),
      ),
    );
    server.listen((request) => unawaited(fake._handle(request)));
    return fake;
  }

  Future<void> close() async {
    await _server.close(force: true);
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    try {
      if (!ctlIsLoopbackHost(request.headers.value(HttpHeaders.hostHeader))) {
        _json(
          response,
          403,
          ctlErrorEnvelope(CtlErrorCodes.hostForbidden, 'Host 不被允许'),
        );
        return;
      }
      if (request.method == 'GET' && request.uri.path == ctlHealthPath) {
        _json(
          response,
          200,
          ctlOkEnvelope(<String, Object?>{
            'service': ctlServiceName,
            'protocol': ctlProtocolVersion,
            'pid': pid,
            'appVersion': '0.1.0+test',
          }),
        );
        return;
      }
      final protocol = request.headers.value(ctlProtocolHeader);
      if (protocol != '$ctlProtocolVersion') {
        _json(
          response,
          400,
          ctlErrorEnvelope(CtlErrorCodes.protocolMismatch, '协议版本不一致'),
        );
        return;
      }
      final auth = request.headers.value(ctlAuthorizationHeader);
      if (auth == null || !auth.startsWith('Bearer ')) {
        _json(
          response,
          401,
          ctlErrorEnvelope(CtlErrorCodes.authRequired, '缺少令牌'),
        );
        return;
      }
      final provided = auth.substring('Bearer '.length);
      if (!ctlConstantTimeEquals(provided, token)) {
        _json(
          response,
          401,
          ctlErrorEnvelope(CtlErrorCodes.authInvalid, '令牌无效'),
        );
        return;
      }
      if (request.method == 'GET' && request.uri.path == ctlCatalogPath) {
        _json(
          response,
          200,
          ctlOkEnvelope(<String, Object?>{
            'protocol': ctlProtocolVersion,
            'commands': <Object?>[
              for (final command in commands) command.toJson(),
            ],
            'offlineCommands': kCtlOfflineCommands,
          }),
        );
        return;
      }
      if (request.method == 'POST' && request.uri.path == ctlInvokePath) {
        invokeCount++;
        final text = await utf8.decoder.bind(request).join();
        final decoded = jsonDecode(text);
        final body = (decoded as Map).cast<String, Object?>();
        lastInvokeBody = body;
        final command = body['command'];
        if (command is! String) {
          _json(
            response,
            400,
            ctlErrorEnvelope(CtlErrorCodes.badRequest, '缺少 command'),
          );
          return;
        }
        final handler = onInvoke;
        if (handler != null) {
          final data = await handler(command, body);
          _json(response, 200, ctlOkEnvelope(data));
          return;
        }
        _json(
          response,
          200,
          ctlOkEnvelope(<String, Object?>{'command': command}),
        );
        return;
      }
      _json(response, 404, ctlErrorEnvelope(CtlErrorCodes.notFound, '接口不存在'));
    } on CtlException catch (error) {
      _json(response, 400, ctlErrorEnvelope(error.code, error.message));
    } finally {
      await response.close();
    }
  }

  void _json(HttpResponse response, int status, Map<String, Object?> payload) {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(payload));
  }
}
