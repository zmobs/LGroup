import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../core/app_logger.dart';
import 'site_app_auth.dart';
import 'site_identity_store.dart';
import 'site_sign_request.dart';
import 'vault_site_keys.dart';

export 'site_sign_request.dart';

/// 回环地址上的站点身份签名服务。
///
/// 只提供两个端点：
/// - `GET /v1/health`：探活，不需要凭据。
/// - `POST /v1/sign`：站点的网页登录签名，校验 `Origin` 白名单，可用时弹本地确认。
///
/// 网站只拿到对挑战的 Ed25519 签名，拿不到私钥；签名私钥只存在 SQLCipher 加密库中。
/// 安全边界：只绑 `127.0.0.1`；校验 `Host` 头防 DNS rebinding；网页请求只回显
/// 校验通过的 `Origin`，不返回 `Access-Control-Allow-Origin: *`；每次访问写审计日志；
/// 保险箱未解锁时一律 503。
class SiteIdentityServer {
  SiteIdentityServer({
    required this.port,
    required this.sitesProvider,
    Future<bool> Function(SiteSignRequest request)? confirmer,
  }) : _confirmer = confirmer ?? _deny;

  final int port;

  /// 当前会话的站点密钥仓库；保险箱未解锁时必须返回 null。
  final VaultSiteKeyRepository? Function() sitesProvider;

  final Future<bool> Function(SiteSignRequest request) _confirmer;

  static Future<bool> _deny(SiteSignRequest request) async => false;

  HttpServer? _server;

  bool get isRunning => _server != null;

  /// 实际监听端口；[port] 传 0 时由系统分配（测试用）。
  int? get boundPort => _server?.port;

  Future<void> start() async {
    if (_server != null) {
      return;
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server = server;
    server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object error) {
        AppLogger.instance.warn('SiteIdentity', '本地签名服务监听异常：$error');
      },
      cancelOnError: false,
    );
    AppLogger.instance.info(
      'SiteIdentity',
      '本地站点身份服务已监听 127.0.0.1:${server.port}',
    );
  }

  Future<void> stop() async {
    final server = _server;
    if (server == null) {
      return;
    }
    _server = null;
    try {
      await server.close(force: true);
    } on Object {
      // 端口已经断开也当作停止成功。
    }
    AppLogger.instance.info('SiteIdentity', '本地站点身份服务已停止');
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
    try {
      await _route(request, response);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'SiteIdentity',
        '处理请求失败 ${request.method} ${request.uri.path}',
        error: error,
        stackTrace: stackTrace,
      );
      try {
        response.statusCode = HttpStatus.internalServerError;
        _writeJson(response, <String, Object?>{'error': '内部错误'});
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
        '拒绝非法 Host 头：${request.headers.value(HttpHeaders.hostHeader)}',
      );
      response.statusCode = HttpStatus.forbidden;
      _writeJson(response, <String, Object?>{'error': 'Host 不被允许'});
      return;
    }

    final path = request.uri.path;
    final method = request.method;

    if (method == 'OPTIONS') {
      await _applyPreflight(request, response);
      response.statusCode = HttpStatus.noContent;
      return;
    }

    if (method == 'GET' && path == '/v1/health') {
      _writeJson(response, <String, Object?>{
        'ok': true,
        'service': 'dobuilder-site-identity',
        'unlocked': sitesProvider() != null,
      });
      return;
    }

    if (method == 'POST' && path == '/v1/sign') {
      await _handleSign(request, response);
      return;
    }

    response.statusCode = HttpStatus.notFound;
    _writeJson(response, <String, Object?>{'error': '接口不存在'});
  }

  Future<void> _handleSign(HttpRequest request, HttpResponse response) async {
    final origin = request.headers.value('origin');
    if (origin == null || origin.trim().isEmpty) {
      _audit('签名被拒：缺少 Origin 头');
      response.statusCode = HttpStatus.forbidden;
      _writeJson(response, <String, Object?>{'error': '缺少 Origin 头'});
      return;
    }

    final String rawBody;
    try {
      rawBody = await utf8.decoder
          .bind(request)
          .join()
          .timeout(const Duration(seconds: 10));
    } on Object {
      response.statusCode = HttpStatus.badRequest;
      _writeJson(response, <String, Object?>{'error': '请求体读取失败'});
      return;
    }
    if (rawBody.length > 8 * 1024) {
      response.statusCode = HttpStatus.requestEntityTooLarge;
      _writeJson(response, <String, Object?>{'error': '请求体过大'});
      return;
    }

    Object? decoded;
    try {
      decoded = rawBody.trim().isEmpty ? null : jsonDecode(rawBody);
    } on FormatException {
      decoded = null;
    }
    if (decoded is! Map) {
      response.statusCode = HttpStatus.badRequest;
      _writeJson(response, <String, Object?>{'error': '请求体不是 JSON 对象'});
      return;
    }
    final siteId = '${decoded['site'] ?? ''}'.trim();
    final challenge = '${decoded['challenge'] ?? ''}'.trim();
    if (siteId.isEmpty || challenge.isEmpty || challenge.length > 512) {
      response.statusCode = HttpStatus.badRequest;
      _writeJson(response, <String, Object?>{'error': '缺少 site 或 challenge'});
      return;
    }

    final sites = sitesProvider();
    if (sites == null) {
      response.statusCode = HttpStatus.serviceUnavailable;
      _writeJson(response, <String, Object?>{'error': '保险箱尚未解锁'});
      return;
    }
    final site = await sites.find(siteId);
    final normalized = VaultSiteKeyRepository.normalizeOrigin(origin);
    if (site == null) {
      _audit('签名被拒：未知站点 $siteId（Origin $origin）');
      response.statusCode = HttpStatus.forbidden;
      _writeJson(response, <String, Object?>{'error': '站点未配对'});
      return;
    }
    if (site.isApp) {
      _audit('签名被拒：本机应用站点 ${site.name} 不能走浏览器通道');
      response.statusCode = HttpStatus.forbidden;
      _writeJson(response, <String, Object?>{'error': '该站点只能通过本机应用通道签名'});
      return;
    }
    if (site.origin.isEmpty || site.origin != normalized) {
      _audit('签名被拒：Origin 不匹配 ${site.name}（$origin）');
      response.statusCode = HttpStatus.forbidden;
      _writeJson(response, <String, Object?>{'error': 'Origin 不在白名单'});
      return;
    }

    _applyCors(response, normalized);
    if (site.requireConfirm) {
      final approved = await _confirmer(
        SiteSignRequest(
          siteId: site.id,
          siteName: site.name.isEmpty ? site.origin : site.name,
          origin: normalized,
          challenge: challenge,
        ),
      );
      if (!approved) {
        _audit('签名被拒：用户取消（${site.name}）');
        response.statusCode = HttpStatus.forbidden;
        _writeJson(response, <String, Object?>{'error': '本地已取消'});
        return;
      }
    }

    final signature = await sites.sign(siteId: site.id, challenge: challenge);
    _audit('签名成功：${site.name}');
    _writeJson(response, <String, Object?>{
      'site': site.id,
      'algorithm': 'Ed25519',
      'signature': signature,
      'publicKey': site.publicKey,
      'fingerprint': VaultSiteKeyRepository.fingerprint(site.publicKey),
      'signedAt': DateTime.now().toUtc().toIso8601String(),
    });
  }

  /// 预检：只回显已配对的站点 Origin，并允许 Chrome 的本地网络访问探测。
  Future<void> _applyPreflight(
    HttpRequest request,
    HttpResponse response,
  ) async {
    final origin = request.headers.value('origin');
    if (origin == null) {
      return;
    }
    final sites = sitesProvider();
    if (sites == null) {
      return;
    }
    final normalized = VaultSiteKeyRepository.normalizeOrigin(origin);
    final list = await sites.list();
    if (list.any((site) => site.origin == normalized)) {
      _applyCors(response, normalized);
      response.headers.set('Access-Control-Allow-Private-Network', 'true');
    }
  }

  void _applyCors(HttpResponse response, String origin) {
    response.headers.set('Access-Control-Allow-Origin', origin);
    response.headers.set('Vary', 'Origin');
    response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    response.headers.set('Access-Control-Allow-Headers', 'content-type');
    response.headers.set('Access-Control-Max-Age', '600');
  }

  void _audit(String message) {
    AppLogger.instance.info('SiteIdentity', message);
  }

  static void _writeJson(HttpResponse response, Object? body) {
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
  }
}

/// 站点身份服务的进程级生命周期：解锁后启动，锁箱后停止。
///
/// 同时编排两条通道：
/// - [SiteIdentityServer]：浏览器通道，固定端口 + `Origin` 白名单；
/// - [SiteAppAuthServer]：本机应用通道，临时端口 + 端点文件令牌。
///
/// 任一通道启动失败只影响它自己，另一条照常工作；错误合并进 [lastError]。
class SiteIdentityService {
  SiteIdentityService._();

  static final SiteIdentityService instance = SiteIdentityService._();

  SiteIdentityStore get store => SiteIdentityStore.instance;

  Database? _database;
  Directory? _dataDirectory;
  SiteIdentityServer? _server;
  SiteAppAuthServer? _appServer;
  Future<bool> Function(SiteSignRequest request)? _confirmer;
  Future<bool> Function(SiteRegisterRequest request)? _registerConfirmer;
  String? _lastError;

  bool get isRunning => _server?.isRunning ?? false;

  int? get boundPort => _server?.boundPort;

  bool get appRunning => _appServer?.isRunning ?? false;

  int? get appBoundPort => _appServer?.boundPort;

  /// 本机应用通道端点文件路径；服务未启动时为 null。
  String? get appEndpointPath => _appServer?.endpointFile.path;

  /// 最近一次启动失败的原因（例如端口被占用），供界面提示。
  String? get lastError => _lastError;

  /// 当前保险箱的站点密钥仓库；未解锁时为 null。
  VaultSiteKeyRepository? get siteKeys {
    final database = _database;
    return database == null ? null : VaultSiteKeyRepository(database);
  }

  VaultSiteKeyRepository? _sites() {
    final database = _database;
    return database == null ? null : VaultSiteKeyRepository(database);
  }

  /// 解锁成功后调用：读取配置并按需启动监听。
  Future<String?> attach({
    required Database database,
    required Directory dataDirectory,
    Future<bool> Function(SiteSignRequest request)? confirmer,
    Future<bool> Function(SiteRegisterRequest request)? registerConfirmer,
  }) async {
    _database = database;
    _dataDirectory = dataDirectory;
    if (confirmer != null) {
      _confirmer = confirmer;
    }
    if (registerConfirmer != null) {
      _registerConfirmer = registerConfirmer;
    }
    await store.init(dataDirectory);
    return applySettings();
  }

  /// 按当前配置重启监听；返回错误提示，成功时返回 null。
  Future<String?> applySettings() async {
    await _stop();
    _lastError = null;
    if (!store.enabled) {
      return null;
    }
    if (_database == null) {
      return null;
    }
    final dataDirectory = _dataDirectory;
    if (dataDirectory == null) {
      return null;
    }

    final errors = <String>[];

    final server = SiteIdentityServer(
      port: store.port,
      sitesProvider: _sites,
      confirmer: _confirmer,
    );
    try {
      await server.start();
      _server = server;
    } on SocketException catch (error, stackTrace) {
      errors.add('网页通道端口 ${store.port} 无法监听，可能已被其他程序占用');
      AppLogger.instance.error(
        'SiteIdentity',
        errors.last,
        error: error,
        stackTrace: stackTrace,
      );
    }

    final appServer = SiteAppAuthServer(
      dataDirectory: dataDirectory,
      sitesProvider: _sites,
      confirmer: _confirmer,
      registerConfirmer: _registerConfirmer,
    );
    try {
      await appServer.start();
      _appServer = appServer;
    } on Object catch (error, stackTrace) {
      errors.add('本机应用通道启动失败：$error');
      AppLogger.instance.error(
        'SiteIdentity',
        errors.last,
        error: error,
        stackTrace: stackTrace,
      );
      await appServer.stop();
    }

    if (errors.isEmpty) {
      return null;
    }
    _lastError = errors.join('；');
    return _lastError;
  }

  /// 锁箱 / 退出时调用：先停监听，再断开仓库引用。
  Future<void> detach() async {
    await _stop();
    _database = null;
    _dataDirectory = null;
    _confirmer = null;
    _registerConfirmer = null;
  }

  Future<void> _stop() async {
    final server = _server;
    _server = null;
    await server?.stop();
    final appServer = _appServer;
    _appServer = null;
    await appServer?.stop();
  }
}
