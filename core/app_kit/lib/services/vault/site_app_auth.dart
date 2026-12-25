import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_site_identity_core/site_identity_core.dart';

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import 'site_sign_request.dart';
import 'vault_site_keys.dart';

/// 回环地址上的「站点身份 · 本机应用通道」。
///
/// 与网页通道（[SiteIdentityServer]）的区别：
/// - 客户端是本机桌面软件，端口临时（不固定）、靠端点文件发现；
/// - 鉴权用端点文件里的 Bearer 令牌，不看 `Origin`（不是浏览器通道、无 CORS）；
/// - 站点密钥的 `kind` 必须是 `app`，网页站点不能走这条通道。
///
/// 安全边界：只绑 `127.0.0.1`；校验 `Host` 头防 DNS rebinding；令牌常量时间比较；
/// 端点文件对同用户可读即可签名（与 `cli_endpoint.json` 一致），因此本机应用站点
/// 默认 `requireConfirm = true`，只有用户显式关闭才静默签名；保险箱未解锁一律 423。
class SiteAppAuthServer {
  SiteAppAuthServer({
    required this.dataDirectory,
    required this.sitesProvider,
    Future<bool> Function(SiteSignRequest request)? confirmer,
    Future<bool> Function(SiteRegisterRequest request)? registerConfirmer,
    String? token,
  }) : _confirmer = confirmer ?? _denySign,
       _registerConfirmer = registerConfirmer ?? _denyRegister,
       token = token ?? generateSiteIdentityAppToken();

  final Directory dataDirectory;

  /// 当前会话的站点密钥仓库；保险箱未解锁时必须返回 null。
  final VaultSiteKeyRepository? Function() sitesProvider;

  final Future<bool> Function(SiteSignRequest request) _confirmer;
  final Future<bool> Function(SiteRegisterRequest request) _registerConfirmer;

  /// 本次会话的接入令牌；每次解锁重新生成。
  final String token;

  HttpServer? _server;

  bool get isRunning => _server != null;

  int? get boundPort => _server?.port;

  File get endpointFile =>
      siteIdentityAppEndpointFileForDataDirectory(dataDirectory);

  static Future<bool> _denySign(SiteSignRequest request) async => false;

  static Future<bool> _denyRegister(SiteRegisterRequest request) async => false;

  Future<void> start() async {
    if (_server != null) {
      return;
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object error) {
        AppLogger.instance.warn('SiteIdentity', '本机应用通道监听异常：$error');
      },
      cancelOnError: false,
    );
    try {
      await _writeEndpoint(server.port);
    } on Object {
      _server = null;
      await server.close(force: true);
      rethrow;
    }
    AppLogger.instance.info(
      'SiteIdentity',
      '本机应用通道已监听 127.0.0.1:${server.port}',
    );
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } on Object {
        // 端口已经断开也当作停止成功。
      }
      AppLogger.instance.info('SiteIdentity', '本机应用通道已停止');
    }
    await _deleteEndpoint();
  }

  Future<void> _writeEndpoint(int port) async {
    final file = endpointFile;
    await writeStringAtomically(
      file,
      jsonEncode(
        SiteIdentityAppEndpoint(
          port: port,
          protocol: siteIdentityAppProtocolVersion,
          token: token,
          pid: pid,
          startedAt: DateTime.now(),
        ).toJson(),
      ),
    );
    _restrictPermissions(file);
  }

  Future<void> _deleteEndpoint() async {
    try {
      final file = endpointFile;
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'SiteIdentity',
        '删除本机应用通道端点文件失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Unix 上尽量收紧到 0600；Windows 依赖用户目录 ACL。
  static void _restrictPermissions(File file) {
    if (Platform.isWindows) {
      return;
    }
    Process.run('chmod', <String>['600', file.path]).catchError((Object error) {
      AppLogger.instance.warn('SiteIdentity', '设置端点文件权限失败：$error');
      return ProcessResult(0, 0, '', '');
    });
  }

  /// `Host` 头必须是回环地址，否则可能是 DNS rebinding 把外部域名解析到本机。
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
      if (end < 0) {
        return false;
      }
      host = host.substring(1, end);
    } else {
      final colon = host.indexOf(':');
      if (colon >= 0) {
        host = host.substring(0, colon);
      }
    }
    return host == '127.0.0.1' || host == 'localhost' || host == '::1';
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    try {
      await _route(request, response);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'SiteIdentity',
        '处理本机应用通道请求失败 ${request.method} ${request.uri.path}',
        error: error,
        stackTrace: stackTrace,
      );
      try {
        _writeError(
          response,
          HttpStatus.internalServerError,
          'internal',
          '内部错误',
        );
      } on Object {
        // 连接可能已断开。
      }
    } finally {
      try {
        await response.close();
      } on Object {
        // 同上。
      }
    }
  }

  Future<void> _route(HttpRequest request, HttpResponse response) async {
    if (!isAllowedHost(request.headers.value(HttpHeaders.hostHeader))) {
      AppLogger.instance.warn(
        'SiteIdentity',
        '本机应用通道拒绝非法 Host 头：'
            '${request.headers.value(HttpHeaders.hostHeader)}',
      );
      _writeError(
        response,
        HttpStatus.forbidden,
        'host_forbidden',
        'Host 不被允许',
      );
      return;
    }

    final path = request.uri.path;
    if (request.method == 'GET' && path == siteIdentityAppHealthPath) {
      _writeJson(response, <String, Object?>{
        'ok': true,
        'data': <String, Object?>{
          'service': siteIdentityAppServiceName,
          'protocol': siteIdentityAppProtocolVersion,
          'unlocked': sitesProvider() != null,
        },
      });
      return;
    }

    final protocol = request.headers.value(siteIdentityAppProtocolHeader);
    if (protocol != '$siteIdentityAppProtocolVersion') {
      _writeError(
        response,
        HttpStatus.badRequest,
        'protocol_mismatch',
        '协议版本不一致',
      );
      return;
    }

    final presented = _bearerToken(
      request.headers.value(siteIdentityAppAuthorizationHeader),
    );
    if (presented == null) {
      _audit('本机应用通道签名请求缺少令牌');
      _writeError(response, HttpStatus.unauthorized, 'token_missing', '缺少接入令牌');
      return;
    }
    if (!constantTimeEquals(presented, token)) {
      _audit('本机应用通道令牌不匹配');
      _writeError(response, HttpStatus.unauthorized, 'token_invalid', '接入令牌无效');
      return;
    }

    final sites = sitesProvider();
    if (sites == null) {
      _writeError(response, HttpStatus.locked, 'vault_locked', '保险箱尚未解锁');
      return;
    }

    if (request.method == 'POST' && path == siteIdentityAppSignPath) {
      await _handleSign(request, response, sites);
      return;
    }
    if (request.method == 'POST' && path == siteIdentityAppRegisterPath) {
      await _handleRegister(request, response, sites);
      return;
    }

    _writeError(response, HttpStatus.notFound, 'not_found', '接口不存在');
  }

  Future<void> _handleSign(
    HttpRequest request,
    HttpResponse response,
    VaultSiteKeyRepository sites,
  ) async {
    final body = await _readJsonBody(request, response);
    if (body == null) {
      return;
    }
    final siteId = '${body['site'] ?? ''}'.trim();
    final challenge = '${body['challenge'] ?? ''}'.trim();
    if (siteId.isEmpty ||
        challenge.isEmpty ||
        challenge.length > siteIdentityAppMaxChallengeLength) {
      _writeError(
        response,
        HttpStatus.badRequest,
        'bad_request',
        '缺少 site 或 challenge',
      );
      return;
    }

    final site = await sites.find(siteId);
    if (site == null) {
      _audit('本机应用通道签名被拒：未知站点 $siteId');
      _writeError(response, HttpStatus.forbidden, 'site_unknown', '站点未配对');
      return;
    }
    if (!site.isApp) {
      _audit('本机应用通道签名被拒：网页站点 ${site.name} 不能走本机应用通道');
      _writeError(
        response,
        HttpStatus.forbidden,
        'web_site_requires_origin',
        '该站点是网页站点，只能通过浏览器通道签名',
      );
      return;
    }

    if (site.requireConfirm) {
      final approved = await _confirmer(
        SiteSignRequest(
          siteId: site.id,
          siteName: site.name.isEmpty ? '本机应用' : site.name,
          origin: '',
          challenge: challenge,
          channel: 'app',
        ),
      );
      if (!approved) {
        _audit('本机应用通道签名被拒：用户取消（${site.name}）');
        _writeError(response, HttpStatus.forbidden, 'denied', '本地已取消');
        return;
      }
    }

    final signature = await sites.sign(siteId: site.id, challenge: challenge);
    _audit('本机应用通道签名成功：${site.name}');
    _writeJson(response, <String, Object?>{
      'ok': true,
      'data': <String, Object?>{
        'site': site.id,
        'algorithm': 'Ed25519',
        'signature': signature,
        'publicKey': site.publicKey,
        'fingerprint': VaultSiteKeyRepository.fingerprint(site.publicKey),
        'signedAt': DateTime.now().toUtc().toIso8601String(),
      },
    });
  }

  Future<void> _handleRegister(
    HttpRequest request,
    HttpResponse response,
    VaultSiteKeyRepository sites,
  ) async {
    final body = await _readJsonBody(request, response);
    if (body == null) {
      return;
    }
    final name = '${body['name'] ?? ''}'.trim();
    final clientLabel = '${body['clientLabel'] ?? ''}'.trim();
    if (name.isEmpty || name.length > siteIdentityAppMaxNameLength) {
      _writeError(
        response,
        HttpStatus.badRequest,
        'bad_request',
        '站点名称不能为空且不超过 $siteIdentityAppMaxNameLength 字',
      );
      return;
    }
    if (clientLabel.length > siteIdentityAppMaxClientLabelLength) {
      _writeError(response, HttpStatus.badRequest, 'bad_request', '应用标识过长');
      return;
    }

    final approved = await _registerConfirmer(
      SiteRegisterRequest(
        name: name,
        clientLabel: clientLabel.isEmpty ? '未知本机应用' : clientLabel,
      ),
    );
    if (!approved) {
      _audit('本机应用接入被拒：用户取消（$name）');
      _writeError(response, HttpStatus.forbidden, 'denied', '本地已拒绝接入');
      return;
    }

    final site = await sites.create(
      name: name,
      origin: '',
      requireConfirm: true,
      kind: VaultSiteKeyRepository.kindApp,
    );
    _audit('本机应用接入成功：$name（${site.id}）');
    _writeJson(response, <String, Object?>{
      'ok': true,
      'data': <String, Object?>{
        'site': site.id,
        'algorithm': 'Ed25519',
        'publicKey': site.publicKey,
        'fingerprint': VaultSiteKeyRepository.fingerprint(site.publicKey),
      },
    });
  }

  Future<Map<String, Object?>?> _readJsonBody(
    HttpRequest request,
    HttpResponse response,
  ) async {
    final String raw;
    try {
      raw = await utf8.decoder
          .bind(request)
          .join()
          .timeout(const Duration(seconds: 10));
    } on Object {
      _writeError(response, HttpStatus.badRequest, 'bad_request', '请求体读取失败');
      return null;
    }
    if (raw.length > siteIdentityAppMaxRequestBytes) {
      _writeError(
        response,
        HttpStatus.requestEntityTooLarge,
        'too_large',
        '请求体过大',
      );
      return null;
    }
    Object? decoded;
    try {
      decoded = raw.trim().isEmpty ? null : jsonDecode(raw);
    } on FormatException {
      decoded = null;
    }
    if (decoded is! Map) {
      _writeError(
        response,
        HttpStatus.badRequest,
        'bad_request',
        '请求体不是 JSON 对象',
      );
      return null;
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

  void _audit(String message) {
    AppLogger.instance.info('SiteIdentity', message);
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
