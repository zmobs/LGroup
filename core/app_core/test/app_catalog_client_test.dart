import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:dobuilder_app_core/app_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

final _fixture = <String, dynamic>{
  'b': 1,
  'a': <String, dynamic>{
    'z': <dynamic>[
      3,
      <String, dynamic>{'d': 4, 'c': 5},
    ],
    'y': null,
  },
  'c': '中文',
};

const _canonical = '{"a":{"y":null,"z":[3,{"c":5,"d":4}]},"b":1,"c":"中文"}';

String _b64Url(List<int> bytes) => base64Url
    .encode(bytes)
    .replaceAll('+', '-')
    .replaceAll('/', '_')
    .replaceAll(RegExp('=+\$'), '');

List<int> _decodeB64Url(String value) {
  var raw = value.replaceAll('-', '+').replaceAll('_', '/');
  final remainder = raw.length % 4;
  if (remainder != 0) {
    raw = raw.padRight(raw.length + 4 - remainder, '=');
  }
  return base64.decode(raw);
}

Future<Map<String, String>> _keyPair() async {
  final algorithm = Ed25519();
  final pair = await algorithm.newKeyPair();
  final public = await pair.extractPublicKey();
  return <String, String>{
    'public': _b64Url(public.bytes),
    'pair': base64.encode(await pair.extractPrivateKeyBytes()),
  };
}

Future<String> _sign(String message, String seed) async {
  final pair = await Ed25519().newKeyPairFromSeed(base64.decode(seed));
  final signature = await Ed25519().sign(utf8.encode(message), keyPair: pair);
  return _b64Url(signature.bytes);
}

Map<String, dynamic> _definition() => <String, dynamic>{
  'id': 'jdk21',
  'version': '21.0.13.1',
  'name': 'Temurin JDK 21',
  'description': '可再分发的 OpenJDK 构建',
  'source': 'adminPublic',
  'upstream': '',
  'dependencies': <dynamic>[],
  'artifacts': <dynamic>[
    <String, dynamic>{
      'platform': 'windows',
      'arch': 'x64',
      'sha256': 'a' * 64,
      'size': 205447663,
      'format': 'zip',
      'unpackRoot': 'jdk-21.0.13.1+2',
      'executable': 'bin/java.exe',
      'source': 'external',
      'url': 'https://example.com/jdk21.zip',
      'mirrors': <dynamic>[],
      'r2Key': '',
    },
  ],
  'launch': <String, dynamic>{
    'executable': 'bin/java.exe',
    'argvTemplate': <dynamic>['-version'],
    'environment': <String, String>{'JAVA_HOME': '{self.home}'},
  },
  'runtimeDefaults': <String, dynamic>{},
  'license': 'GPL-2.0-with-classpath-exception',
  'licenseUrl': 'https://example.com/LICENSE',
};

void main() {
  test('规范化 JSON 与服务端 canonicalJson 逐字节一致', () {
    expect(canonicalAppJson(_fixture), _canonical);
  });

  test('Ed25519 验签：正确签名通过，篡改定义或签名被拒', () async {
    final keys = await _keyPair();
    final definition = _definition();
    final canonical = canonicalAppJson(definition);
    final signature = await _sign(canonical, keys['pair']!);

    expect(
      await verifyAppDefinitionSignature(
        definition: definition,
        signature: signature,
        publicKey: keys['public']!,
      ),
      isTrue,
    );

    final tampered = Map<String, dynamic>.from(definition)..['name'] = '恶意定义';
    expect(
      await verifyAppDefinitionSignature(
        definition: tampered,
        signature: signature,
        publicKey: keys['public']!,
      ),
      isFalse,
    );

    final corrupted = Uint8List.fromList(_decodeB64Url(signature));
    corrupted[0] ^= 0xff;
    expect(
      await verifyAppDefinitionSignature(
        definition: definition,
        signature: _b64Url(corrupted),
        publicKey: keys['public']!,
      ),
      isFalse,
    );
  });

  test('客户端拉取目录、验签定义、解析产物元数据', () async {
    final keys = await _keyPair();
    final definition = _definition();
    final signature = await _sign(canonicalAppJson(definition), keys['pair']!);

    var keyFetches = 0;
    final client = AppCatalogClient(
      baseUrl: 'https://chat.example.com/',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/apps/public-key') {
          keyFetches++;
          return http.Response(
            jsonEncode(<String, dynamic>{
              'algorithm': 'Ed25519',
              'publicKey': keys['public'],
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        if (path == '/api/apps/catalog') {
          expect(request.headers['authorization'], 'Bearer token-1');
          return http.Response(
            jsonEncode(<String, dynamic>{
              'apps': <dynamic>[
                <String, dynamic>{
                  'id': 'jdk21',
                  'name': 'Temurin JDK 21',
                  'description': '',
                  'license': 'GPL-2.0-with-classpath-exception',
                  'versions': <dynamic>['21.0.13.1'],
                  'updatedAt': 123,
                },
              ],
              'revocations': <dynamic>[
                <String, dynamic>{
                  'appId': 'jdk17',
                  'version': '17.0.1',
                  'reason': '已被替代',
                  'revokedAt': 456,
                },
              ],
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        if (path == '/api/apps/jdk21/21.0.13.1') {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'definition': definition,
              'signature': signature,
              'revoked': false,
              'revokedReason': '',
              'revokedAt': null,
              'updatedAt': 123,
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        if (path == '/api/apps/jdk21/21.0.13.1/artifact') {
          expect(request.url.queryParameters['platform'], 'windows');
          expect(request.url.queryParameters['arch'], 'x64');
          return http.Response(
            jsonEncode(<String, dynamic>{
              'source': 'external',
              'sha256': 'a' * 64,
              'size': 205447663,
              'urls': <dynamic>['https://example.com/jdk21.zip'],
              'downloadUrl': '',
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response('not found', 404);
      }),
      bearerToken: 'token-1',
    );

    final catalog = await client.fetchCatalog();
    expect(catalog.apps.single.id, 'jdk21');
    expect(catalog.isRevoked('jdk17', '17.0.1'), isTrue);

    final signed = await client.fetchDefinition('jdk21', '21.0.13.1');
    expect(signed.definition.id, 'jdk21');
    expect(signed.definition.source, AppSource.adminPublic);
    expect(signed.revoked, isFalse);
    expect(keyFetches, 1);

    // 公钥已缓存，第二次拉定义不再请求公钥。
    await client.fetchDefinition('jdk21', '21.0.13.1');
    expect(keyFetches, 1);

    final artifact = await client.fetchArtifact(
      'jdk21',
      '21.0.13.1',
      'windows',
      'x64',
    );
    expect(artifact.urls.single, 'https://example.com/jdk21.zip');
    expect(artifact.isManaged, isFalse);
  });

  test('验签失败时拒绝使用定义', () async {
    final keys = await _keyPair();
    final client = AppCatalogClient(
      baseUrl: 'https://chat.example.com',
      httpClient: MockClient((request) async {
        if (request.url.path == '/api/apps/public-key') {
          return http.Response(
            jsonEncode(<String, dynamic>{'publicKey': keys['public']}),
            200,
          );
        }
        final definition = _definition()..['name'] = '被篡改的定义';
        return http.Response(
          jsonEncode(<String, dynamic>{
            'definition': definition,
            'signature': 'A' * 86,
          }),
          200,
          headers: <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      }),
      bearerToken: 'token-1',
    );
    await expectLater(
      client.fetchDefinition('jdk21', '21.0.13.1'),
      throwsA(
        isA<AppCatalogException>().having(
          (error) => error.reason,
          'reason',
          contains('签名校验失败'),
        ),
      ),
    );
  });
}
