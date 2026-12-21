import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_vault_access_core/vault_access_core.dart';

class FakeVaultServer {
  FakeVaultServer._(this._server, this._dataDirectory, this.token);

  final HttpServer _server;
  final Directory _dataDirectory;
  final String token;
  final String apiShareId = generateVaultShareId();
  final String keyShareId = generateVaultShareId();

  bool locked = false;
  bool allowSecret = true;

  int get port => _server.port;

  File get endpointFile => vaultCliEndpointFileForDataDirectory(_dataDirectory);

  static Future<FakeVaultServer> start({String? token}) async {
    final dataDirectory = await Directory.systemTemp.createTemp(
      'vault_access_test_',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeVaultServer._(
      server,
      dataDirectory,
      token ?? generateVaultKeypass(),
    );
    server.listen((request) => fake._handle(request));
    await fake._writeEndpoint();
    return fake;
  }

  Future<void> _writeEndpoint() async {
    await endpointFile.parent.create(recursive: true);
    await endpointFile.writeAsString(
      jsonEncode(<String, Object?>{
        'protocol': vaultAccessProtocolVersion,
        'port': port,
        'pid': 1,
        'startedAt': DateTime.now().toIso8601String(),
      }),
    );
  }

  Future<void> close() async {
    await _server.close(force: true);
    try {
      await _dataDirectory.delete(recursive: true);
    } on FileSystemException {
      // 临时目录清理失败不影响测试结论。
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.uri.path == vaultHealthPath) {
        _json(response, <String, Object?>{
          'ok': true,
          'data': <String, Object?>{
            'service': vaultAccessServiceName,
            'protocol': vaultAccessProtocolVersion,
          },
        });
        return;
      }
      final auth = request.headers.value(vaultAuthorizationHeader);
      if (auth != 'Bearer $token') {
        _error(response, 401, 'keypass_invalid', 'keypass 不正确');
        return;
      }
      final protocol = request.headers.value(vaultProtocolHeader);
      if (protocol != '$vaultAccessProtocolVersion') {
        _error(response, 400, 'protocol_mismatch', '协议版本不一致');
        return;
      }
      if (locked) {
        _error(response, 423, 'vault_locked', '保险箱尚未解锁');
        return;
      }
      switch (request.uri.path) {
        case vaultStatusPath:
          _json(response, <String, Object?>{
            'ok': true,
            'data': VaultStatus(
              unlocked: true,
              keypassLabel: '测试 keypass',
              allowSecret: allowSecret,
              secretReadsRemaining: allowSecret ? 20 : 0,
            ).toJson(),
          });
        case vaultOptionsPath:
          final shares = <VaultPublicShare>[
            VaultPublicShare(
              shareId: apiShareId,
              label: 'GitHub · api_token',
              secret: false,
            ),
            VaultPublicShare(
              shareId: keyShareId,
              label: 'GitHub · private_key',
              secret: true,
            ),
          ];
          _json(response, <String, Object?>{
            'ok': true,
            'data': <String, Object?>{
              'shares': <Object?>[for (final share in shares) share.toJson()],
            },
          });
        case vaultReadPath:
          final raw = await utf8.decoder.bind(request).join();
          final decoded = jsonDecode(raw);
          if (decoded is! Map) {
            _error(response, 400, 'bad_request', '请求体不是 JSON 对象');
            return;
          }
          final shareId = '${decoded['shareId'] ?? ''}';
          if (shareId != apiShareId && shareId != keyShareId) {
            _error(response, 404, 'not_found', '分享项不存在');
            return;
          }
          final secret = shareId == keyShareId;
          if (secret && !allowSecret) {
            _error(response, 403, 'secret_scope_required', '需要 secret 权限');
            return;
          }
          _json(response, <String, Object?>{
            'ok': true,
            'data': VaultReadResult(
              shareId: shareId,
              label: secret ? 'GitHub · private_key' : 'GitHub · api_token',
              secret: secret,
              value: secret
                  ? '-----BEGIN KEY-----\nabc\n-----END KEY-----'
                  : 'tok-1',
            ).toJson(),
          });
        default:
          _error(response, 404, 'not_found', '接口不存在');
      }
    } on Object catch (error) {
      _error(response, 500, 'bad_response', '$error');
    } finally {
      try {
        await response.close();
      } on Object {
        // 连接可能已断开。
      }
    }
  }

  void _json(HttpResponse response, Map<String, Object?> payload) {
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(payload));
  }

  void _error(HttpResponse response, int status, String code, String message) {
    response.statusCode = status;
    _json(response, <String, Object?>{
      'ok': false,
      'error': <String, Object?>{'code': code, 'message': message},
    });
  }
}
