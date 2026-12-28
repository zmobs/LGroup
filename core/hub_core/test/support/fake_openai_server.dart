import 'dart:async';
import 'dart:convert';
import 'dart:io';

typedef FakeOpenAiHandler = FutureOr<Map<String, dynamic>> Function(
  Map<String, dynamic> request,
  int index,
);

/// Local OpenAI-compatible `/chat/completions` server for Hub LLM tests.
class FakeOpenAiServer {
  FakeOpenAiServer._(this._server, this._requests, this._authHeaders);

  final HttpServer _server;
  final List<Map<String, dynamic>> _requests;
  final List<String?> _authHeaders;

  FakeOpenAiHandler? handler;

  /// Scripted responses, consumed in order; falls back to [handler].
  final List<Map<String, dynamic>> scripted = <Map<String, dynamic>>[];

  int get port => _server.port;

  String get baseUrl => 'http://127.0.0.1:$port/v1';

  List<Map<String, dynamic>> get requests => _requests;

  List<String?> get authHeaders => _authHeaders;

  static Future<FakeOpenAiServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeOpenAiServer._(
      server,
      <Map<String, dynamic>>[],
      <String?>[],
    );
    server.listen((request) => unawaited(fake._handle(request)));
    return fake;
  }

  Future<void> close() async {
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'POST' ||
          !request.uri.path.endsWith('/chat/completions')) {
        response.statusCode = HttpStatus.notFound;
        response.write(jsonEncode(<String, dynamic>{'error': 'not found'}));
        return;
      }
      _authHeaders.add(request.headers.value(HttpHeaders.authorizationHeader));
      final text = await utf8.decoder.bind(request).join();
      final decoded = jsonDecode(text);
      final body = Map<String, dynamic>.from(decoded as Map);
      final index = _requests.length;
      _requests.add(body);
      final Map<String, dynamic> message;
      if (scripted.isNotEmpty) {
        message = scripted.removeAt(0);
      } else if (handler != null) {
        message = await handler!(body, index);
      } else {
        message = textMessage('ok');
      }
      response.statusCode = HttpStatus.ok;
      response.headers.contentType = ContentType.json;
      response.write(
        jsonEncode(<String, dynamic>{
          'id': 'chatcmpl_$index',
          'object': 'chat.completion',
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'index': 0,
              'message': <String, dynamic>{'role': 'assistant', ...message},
              'finish_reason': message.containsKey('tool_calls')
                  ? 'tool_calls'
                  : 'stop',
            },
          ],
        }),
      );
    } on Object catch (error) {
      response.statusCode = 500;
      response.write(jsonEncode(<String, dynamic>{'error': '$error'}));
    } finally {
      await response.close();
    }
  }
}

Map<String, dynamic> textMessage(String content) => <String, dynamic>{
  'content': content,
};

Map<String, dynamic> toolCallsMessage(
  List<({String id, String name, Map<String, dynamic> args})> calls, {
  String content = '',
}) => <String, dynamic>{
  'content': content,
  'tool_calls': <Map<String, dynamic>>[
    for (final call in calls)
      <String, dynamic>{
        'id': call.id,
        'type': 'function',
        'function': <String, dynamic>{
          'name': call.name,
          'arguments': jsonEncode(call.args),
        },
      },
  ],
};
