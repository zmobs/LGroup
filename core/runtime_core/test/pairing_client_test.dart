import 'dart:convert';

import 'package:dobuilder_runtime_core/dobuilder_runtime_core.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

class _FakeClient extends http.BaseClient {
  _FakeClient(this.statusCode, this.body);

  final int statusCode;
  final String body;
  http.BaseRequest? captured;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    captured = request;
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(body)),
      statusCode,
      headers: <String, String>{'content-type': 'application/json'},
    );
  }
}

void main() {
  test('配对请求带码与设备名，并解析 slotId', () async {
    final fake = _FakeClient(
      200,
      jsonEncode(<String, dynamic>{
        'id': 'term_1',
        'token': 'tok',
        'room': 'lobby',
        'slotId': 'slot_1',
      }),
    );
    final service = PairingClient(client: fake);
    final credentials = await service.claim(
      serverUrl: 'https://chat.test.dev/',
      code: '123456',
      displayName: 'debian',
    );
    expect(credentials.terminalId, 'term_1');
    expect(credentials.slotId, 'slot_1');
    expect(
      fake.captured!.url.toString(),
      'https://chat.test.dev/api/pair/claim',
    );
    final body = jsonDecode(
      (fake.captured! as http.Request).body,
    ) as Map<String, dynamic>;
    expect(body['code'], '123456');
    expect(body['displayName'], 'debian');
  });

  test('user-agent 由宿主注入', () async {
    final fake = _FakeClient(
      200,
      jsonEncode(<String, dynamic>{
        'id': 'term_1',
        'token': 'tok',
        'room': 'lobby',
        'slotId': 'slot_1',
      }),
    );
    await PairingClient(client: fake, userAgent: 'DoBuilderAgent/9.9.9').claim(
      serverUrl: 'https://chat.test.dev',
      code: '123456',
      displayName: 'debian',
    );
    expect(fake.captured!.headers['user-agent'], 'DoBuilderAgent/9.9.9');
  });

  test('服务端错误原样透出', () async {
    final fake = _FakeClient(
      409,
      jsonEncode(<String, dynamic>{'error': '名额已被占用或已停用'}),
    );
    final service = PairingClient(client: fake);
    expect(
      () => service.claim(
        serverUrl: 'https://chat.test.dev',
        code: '123456',
        displayName: 'debian',
      ),
      throwsA(
        isA<PairingException>().having(
          (error) => error.message,
          'message',
          contains('名额已被占用'),
        ),
      ),
    );
  });
}
