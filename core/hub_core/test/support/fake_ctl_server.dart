import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';

typedef FakeCtlHandler = FutureOr<Map<String, Object?>> Function(
  String command,
  Map<String, Object?> args,
  bool confirmed,
);

/// Minimal desktop `PrimaryCtlService` loopback endpoint for Hub bridge tests.
class FakeCtlServer {
  FakeCtlServer._(this._server, this.dataDirectory, this.token);

  final HttpServer _server;
  final Directory dataDirectory;
  final String token;

  FakeCtlHandler? handler;
  int invokeCount = 0;
  Map<String, Object?>? lastBody;

  File get endpointFile => ctlEndpointFileForDataDirectory(dataDirectory);

  static Future<FakeCtlServer> start({
    required Directory dataDirectory,
    FakeCtlHandler? handler,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeCtlServer._(server, dataDirectory, generateCtlToken());
    fake.handler = handler;
    final endpoint = CtlEndpoint(
      protocol: ctlProtocolVersion,
      port: server.port,
      pid: pid,
      startedAt: DateTime.now(),
      token: fake.token,
      appVersion: '0.1.0+hubtest',
    );
    await fake.endpointFile.parent.create(recursive: true);
    await fake.endpointFile.writeAsString(jsonEncode(endpoint.toJson()));
    server.listen((request) => unawaited(fake._handle(request)));
    return fake;
  }

  Future<void> close({bool deleteEndpoint = true}) async {
    await _server.close(force: true);
    if (deleteEndpoint && endpointFile.existsSync()) {
      endpointFile.deleteSync();
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.contentType = ContentType.json;
    try {
      if (request.method == 'GET' && request.uri.path == ctlHealthPath) {
        response.write(
          jsonEncode(
            ctlOkEnvelope(<String, Object?>{
              'service': ctlServiceName,
              'protocol': ctlProtocolVersion,
              'pid': pid,
              'appVersion': '0.1.0+hubtest',
            }),
          ),
        );
        return;
      }
      if (request.method != 'POST' || request.uri.path != ctlInvokePath) {
        response.statusCode = HttpStatus.notFound;
        response.write(
          jsonEncode(ctlErrorEnvelope(CtlErrorCodes.notFound, 'not found')),
        );
        return;
      }
      invokeCount++;
      final decoded = jsonDecode(await utf8.decoder.bind(request).join());
      final body = Map<String, Object?>.from(decoded as Map);
      lastBody = body;
      final command = '${body['command'] ?? ''}';
      final rawArgs = body['args'];
      final args = rawArgs is Map
          ? rawArgs.map(
              (Object? key, Object? value) =>
                  MapEntry<String, Object?>('$key', value),
            )
          : const <String, Object?>{};
      final confirmed = body['confirmed'] == true;
      final handle = handler;
      if (handle == null) {
        response.write(
          jsonEncode(
            ctlOkEnvelope(<String, Object?>{'command': command, 'args': args}),
          ),
        );
        return;
      }
      try {
        final data = await handle(command, args, confirmed);
        response.write(jsonEncode(ctlOkEnvelope(data)));
      } on CtlException catch (error) {
        response.statusCode = HttpStatus.badRequest;
        response.write(
          jsonEncode(
            ctlErrorEnvelope(error.code, error.message, hint: error.hint),
          ),
        );
      }
    } on Object catch (error) {
      response.statusCode = HttpStatus.internalServerError;
      response.write(
        jsonEncode(ctlErrorEnvelope(CtlErrorCodes.badResponse, '$error')),
      );
    } finally {
      await response.close();
    }
  }
}
