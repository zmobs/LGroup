import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:dobuilder_app_kit/services/server_manager/gsm_client.dart';
import 'package:dobuilder_app_kit/services/server_manager/gsm_config.dart';
import 'package:flutter_test/flutter_test.dart';

final AesGcm _aes = AesGcm.with256bits();

Uint8List _keyBytes() => Uint8List.fromList(List<int>.generate(32, (i) => i));

Future<String> _seal(Uint8List key, String aad, List<int> plaintext) async {
  final nonce = _aes.newNonce();
  final box = await _aes.encrypt(
    plaintext,
    secretKey: SecretKey(key),
    nonce: nonce,
    aad: utf8.encode(aad),
  );
  final builder = BytesBuilder(copy: false)
    ..add(nonce)
    ..add(box.cipherText)
    ..add(box.mac.bytes);
  return base64Encode(builder.takeBytes());
}

Future<Uint8List> _open(Uint8List key, String aad, String token) async {
  final raw = base64Decode(token);
  final nonce = raw.sublist(0, 12);
  final mac = raw.sublist(raw.length - 16);
  final cipherText = raw.sublist(12, raw.length - 16);
  final clear = await _aes.decrypt(
    SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
    secretKey: SecretKey(key),
    aad: utf8.encode(aad),
  );
  return Uint8List.fromList(clear);
}

void main() {
  test('GsmClient 与 Go 协议一致：请求/响应双向 AES-GCM', () async {
    final key = _keyBytes();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((request) async {
      final appId = request.headers.value('X-GSM-App-Id') ?? '';
      final version = request.headers.value('X-GSM-Key-Version') ?? '';
      final timestamp = request.headers.value('X-GSM-Timestamp') ?? '';
      final token = await utf8.decoder.bind(request).join();
      final opened = await _open(
        key,
        '$appId|$version|$timestamp|req',
        token,
      );
      expect(jsonDecode(utf8.decode(opened)), isA<Map<String, dynamic>>());
      final response = await _seal(
        key,
        '$appId|$version|$timestamp|resp',
        utf8.encode('{"ok":true,"data":{"version":"0.1.0"}}'),
      );
      request.response
        ..statusCode = 200
        ..headers.set('X-GSM-App-Id', appId)
        ..headers.set('X-GSM-Key-Version', version)
        ..headers.set('X-GSM-Timestamp', timestamp)
        ..write(response);
      await request.response.close();
    });

    final client = GsmClient(
      config: GsmConfig(
        serverUrl: 'http://127.0.0.1:${server.port}',
        appId: 'admin',
        keyVersion: 1,
        key: base64Encode(key),
        insecureTls: false,
      ),
    );
    final result = await client.call('/v1/status');
    final data = result['data'] as Map<String, dynamic>;
    expect(data['version'], '0.1.0');
  });
}
