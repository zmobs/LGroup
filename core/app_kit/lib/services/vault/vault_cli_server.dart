import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_vault_access_core/vault_access_core.dart';

import '../../core/app_logger.dart';
import '../../data/password_repository.dart';
import '../../models/password_entry.dart';
import 'vault_cli_keypass_store.dart';

/// 本机 CLI 的 loopback 只读服务。
///
/// 安全边界：
/// - 只绑 127.0.0.1；Host 必须是回环地址；
/// - 每个数据接口都要 `Authorization: Bearer <keypass>`；
/// - 只返回 `PasswordOption.cliReadable` 的字段，密码字段永不返回；
/// - 密钥项还要求 keypass 带 `allowSecret`；
/// - 保险箱未解锁时返回 423；
/// - 审计只记元数据，不记值。
class VaultCliServer {
  VaultCliServer({
    required this.keypasses,
    required this.repositoryProvider,
    this.audit,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final VaultCliKeypassStore keypasses;
  final PasswordRepository? Function() repositoryProvider;
  final void Function(String message)? audit;
  final DateTime Function() _clock;

  HttpServer? _server;

  bool get isRunning => _server != null;

  int? get boundPort => _server?.port;

  Future<void> start({int port = 0}) async {
    if (_server != null) {
      return;
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server = server;
    server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object error, StackTrace stackTrace) {
        _audit('服务监听异常：$error');
        AppLogger.instance.warn(
          'VaultCli',
          'loopback 服务监听异常',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
    _audit('服务已监听 127.0.0.1:${server.port}');
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    try {
      await _route(request, response);
    } on VaultAccessException catch (error) {
      _writeError(response, _statusFor(error.code), error.code, error.message);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'VaultCli',
        '处理请求失败 ${request.method} ${request.uri.path}',
        error: error,
        stackTrace: stackTrace,
      );
      try {
        _writeError(response, 500, 'bad_response', '内部错误');
      } on Object {
        // 连接可能已断开。
      }
    } finally {
      try {
        await response.close();
      } on Object {
        // 连接可能已断开。
      }
    }
  }

  Future<void> _route(HttpRequest request, HttpResponse response) async {
    if (!isAllowedHost(request.headers.value(HttpHeaders.hostHeader))) {
      _audit('拒绝非法 Host 头：${request.headers.value(HttpHeaders.hostHeader)}');
      _writeError(response, 403, 'host_forbidden', 'Host 不被允许');
      return;
    }

    if (request.method == 'GET' && request.uri.path == vaultHealthPath) {
      _writeJson(response, <String, Object?>{
        'ok': true,
        'data': <String, Object?>{
          'service': vaultAccessServiceName,
          'protocol': vaultAccessProtocolVersion,
        },
      });
      return;
    }

    final protocol = request.headers.value(vaultProtocolHeader);
    if (protocol != '$vaultAccessProtocolVersion') {
      _writeError(response, 400, 'protocol_mismatch', '协议版本不一致');
      return;
    }

    final token = _bearerToken(request.headers.value(vaultAuthorizationHeader));
    if (token == null) {
      _writeError(response, 401, 'keypass_missing', '缺少 keypass');
      return;
    }
    final record = keypasses.validate(token);

    final path = request.uri.path;
    if (request.method == 'GET' && path == vaultStatusPath) {
      _handleStatus(response, record);
      return;
    }
    if (request.method == 'GET' && path == vaultOptionsPath) {
      await _handleList(response, record);
      return;
    }
    if (request.method == 'POST' && path == vaultReadPath) {
      await _handleRead(request, response, record);
      return;
    }

    _writeError(response, 404, 'not_found', '接口不存在');
  }

  void _handleStatus(HttpResponse response, VaultKeypass record) {
    final status = VaultStatus(
      unlocked: repositoryProvider() != null,
      keypassLabel: record.label,
      allowSecret: record.allowSecret,
      secretReadsRemaining: record.remainingSecretReads(_clock()),
      expiresAt: record.expiresAt,
    );
    _writeJson(response, <String, Object?>{
      'ok': true,
      'data': status.toJson(),
    });
  }

  Future<void> _handleList(HttpResponse response, VaultKeypass record) async {
    final repository = repositoryProvider();
    if (repository == null) {
      _writeError(response, 423, 'vault_locked', '保险箱尚未解锁');
      return;
    }
    final visible = <VaultPublicShare>[
      for (final share in record.shares)
        if (!share.secret || record.allowSecret)
          VaultPublicShare(
            shareId: share.id,
            label: share.label,
            secret: share.secret,
          ),
    ];
    _audit('list token=${record.id} result=ok count=${visible.length}');
    _writeJson(response, <String, Object?>{
      'ok': true,
      'data': <String, Object?>{
        'shares': <Object?>[for (final share in visible) share.toJson()],
      },
    });
  }

  Future<void> _handleRead(
    HttpRequest request,
    HttpResponse response,
    VaultKeypass record,
  ) async {
    final body = await _readJsonBody(request);
    final rawShareId = body['shareId'];
    if (rawShareId is! String) {
      _writeError(response, 400, 'bad_request', '缺少 shareId');
      return;
    }
    final shareId = rawShareId.trim();
    if (!isVaultShareIdFormat(shareId)) {
      _writeError(response, 400, 'bad_request', 'shareId 格式不正确');
      return;
    }

    VaultShare? share;
    for (final item in record.shares) {
      if (item.id == shareId) {
        share = item;
        break;
      }
    }
    if (share == null) {
      _audit('read token=${record.id} share=$shareId result=not_found');
      _writeError(response, 404, 'not_found', '分享项不存在或不属于这个 keypass');
      return;
    }
    if (share.secret && !record.allowSecret) {
      _audit(
        'read token=${record.id} share=$shareId '
        'secret=true result=secret_scope_required',
      );
      _writeError(
        response,
        403,
        'secret_scope_required',
        '这个 keypass 没有读取密钥项的权限',
      );
      return;
    }
    if (share.secret && record.secretReads >= record.secretReadLimit) {
      _audit(
        'read token=${record.id} share=$shareId '
        'secret=true result=secret_limit_reached',
      );
      _writeError(
        response,
        403,
        'secret_limit_reached',
        '这个 keypass 的 secret 读取次数已用完',
      );
      return;
    }

    final repository = repositoryProvider();
    if (repository == null) {
      _writeError(response, 423, 'vault_locked', '保险箱尚未解锁');
      return;
    }
    final entry = await repository.findById(share.entryId);
    if (entry == null) {
      _audit('read token=${record.id} share=$shareId result=not_found');
      _writeError(response, 404, 'not_found', '凭据不存在');
      return;
    }
    PasswordOption? matched;
    for (final option in entry.options) {
      if (option.key == share.key) {
        matched = option;
        break;
      }
    }
    if (matched == null || !matched.cliReadable) {
      _audit('read token=${record.id} share=$shareId result=not_found');
      _writeError(response, 404, 'not_found', '字段不存在或未开放');
      return;
    }

    final bytes = utf8.encode(matched.value);
    if (bytes.length > vaultMaxValueBytes) {
      _audit('read token=${record.id} share=$shareId result=too_large');
      _writeError(response, 413, 'too_large', '字段内容超过 256 KiB');
      return;
    }

    await keypasses.noteRead(record, secret: matched.secret);
    _audit(
      'read token=${record.id} share=$shareId '
      'secret=${matched.secret} result=ok',
    );
    _writeJson(response, <String, Object?>{
      'ok': true,
      'data': VaultReadResult(
        shareId: share.id,
        label: share.label,
        secret: matched.secret,
        value: matched.value,
      ).toJson(),
    });
  }

  Future<Map<String, Object?>> _readJsonBody(HttpRequest request) async {
    final raw = await utf8.decoder
        .bind(request)
        .join()
        .timeout(const Duration(seconds: 10));
    if (raw.length > vaultMaxRequestBytes) {
      throw const VaultAccessException('too_large', '请求体超过 8 KiB');
    }
    final Object? decoded;
    try {
      decoded = raw.trim().isEmpty ? null : jsonDecode(raw);
    } on FormatException {
      throw const VaultAccessException('bad_request', '请求体不是有效 JSON');
    }
    if (decoded is! Map) {
      throw const VaultAccessException('bad_request', '请求体不是 JSON 对象');
    }
    return decoded.cast<String, Object?>();
  }

  static String? _bearerToken(String? header) {
    if (header == null) {
      return null;
    }
    final value = header.trim();
    if (!value.toLowerCase().startsWith('bearer ')) {
      return null;
    }
    final token = value.substring(7).trim();
    return token.isEmpty ? null : token;
  }

  /// `Host` 必须是回环地址，防止 DNS rebinding 把外部域名解析到本机。
  static bool isAllowedHost(String? value) {
    if (value == null) {
      return false;
    }
    var host = value.trim().toLowerCase();
    if (host.isEmpty) {
      return false;
    }
    if (host.startsWith('[')) {
      final end = host.indexOf(']');
      if (end <= 0) {
        return false;
      }
      host = host.substring(0, end + 1);
      return host == '[::1]';
    }
    final colon = host.indexOf(':');
    if (colon >= 0) {
      host = host.substring(0, colon);
    }
    return host == '127.0.0.1' || host == 'localhost' || host == '::1';
  }

  static int _statusFor(String code) {
    return switch (code) {
      'keypass_missing' ||
      'keypass_invalid' ||
      'keypass_revoked' ||
      'keypass_expired' => 401,
      'secret_scope_required' || 'secret_limit_reached' => 403,
      'vault_locked' => 423,
      'not_found' => 404,
      'too_large' => 413,
      'protocol_mismatch' || 'bad_request' => 400,
      _ => 500,
    };
  }

  void _audit(String message) {
    final writer = audit;
    if (writer != null) {
      writer(message);
      return;
    }
    AppLogger.instance.info('VaultCli', message);
  }

  static void _writeJson(HttpResponse response, Object? body) {
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
  }

  static void _writeError(
    HttpResponse response,
    int status,
    String code,
    String message,
  ) {
    response.statusCode = status;
    _writeJson(response, <String, Object?>{
      'ok': false,
      'error': <String, Object?>{'code': code, 'message': message},
    });
  }
}
