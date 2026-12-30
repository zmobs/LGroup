import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 一次授权登录的结果；[ok] 为 true 时表示 CLI 认证文件已写入。
class WorkBuddyAuthResult {
  const WorkBuddyAuthResult.success() : ok = true, message = '', loginUrl = '';

  const WorkBuddyAuthResult.failure(this.message, {this.loginUrl = ''})
    : ok = false;

  final bool ok;
  final String message;
  final String loginUrl;
}

/// WorkBuddy 授权登录时的一条 HTTP 请求/响应；单测用它替身。
typedef WorkBuddyAuthRequest = Future<WorkBuddyAuthResponse> Function(
  String method,
  Uri uri, {
  Map<String, String> headers,
  String? body,
});

class WorkBuddyAuthResponse {
  const WorkBuddyAuthResponse(this.statusCode, this.body);

  final int statusCode;
  final String body;
}

/// 需要用户在浏览器完成的登录链接回调。
///
/// 主终端跑在桌面端时直接把链接交给系统浏览器；远端无头分身跑在别处时
/// 不自己开浏览器，而是把链接发给主终端展示，token 轮询与认证文件写入仍留在
/// 执行端本机，凭证不经过云端。
typedef WorkBuddyLoginUrlHandler = FutureOr<void> Function(Uri uri);

/// WorkBuddy 内置 CLI 的账号授权服务（纯 Dart，Flutter 与无头 worker 共用）。
///
/// WorkBuddy 桌面端的登录态存放在加密的 auth 文件里，解密密钥只交给桌面端
/// 自己的子进程（credential bootstrap）；独立 CLI 读不了桌面密文，只能使用
/// 自己的登录态。这里复用 WorkBuddy 官方 CLI 的外部链接登录流程：
/// 请求 auth state → 回调登录链接 → 轮询 token → 取账号 → 写入 CLI 明文
/// 认证文件（独立 CLI 的 at-rest 加密默认关闭，可直接读取该文件）。
class WorkBuddyAuthClient {
  WorkBuddyAuthClient({
    WorkBuddyAuthRequest? request,
    this.onLoginUrl,
    this.homeDirectory,
    this.pollInterval = const Duration(seconds: 1),
    this.timeout = const Duration(minutes: 3),
    this.renotifyInterval,
  }) : _request = request ?? _defaultRequest;

  static const String _endpoint = 'https://www.workbuddy.cn';
  static const String _prefixPath = '/plugin';
  static const String _platform = 'workbuddy';
  static const int _pendingTokenCode = 11217;

  final WorkBuddyAuthRequest _request;
  final WorkBuddyLoginUrlHandler? onLoginUrl;
  final String? homeDirectory;
  final Duration pollInterval;
  final Duration timeout;

  /// 等待授权期间重复通知登录链接的间隔；远端场景用它补发给重连/后到的界面。
  final Duration? renotifyInterval;

  String get configDir => p.join(
    homeDirectory ?? _defaultHomeDirectory(),
    '.lgroup',
    'workbuddy-cli',
  );

  String get authFilePath =>
      p.join(configDir, 'auth', 'workbuddy-desktop.info');

  /// 是否已有可用的 CLI 登录态（存在且 accessToken 非空）。
  bool hasSession() {
    try {
      final file = File(authFilePath);
      if (!file.existsSync()) {
        return false;
      }
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) {
        return false;
      }
      final auth = decoded['auth'];
      return auth is Map &&
          auth['accessToken'] is String &&
          (auth['accessToken'] as String).trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// 确保 CLI 已登录；已有登录态且 [force] 为 false 时直接返回成功。
  Future<WorkBuddyAuthResult> ensureLoggedIn({
    bool force = false,
    WorkBuddyLoginUrlHandler? onLoginUrlOverride,
    bool Function()? isCanceled,
  }) async {
    if (!force && hasSession()) {
      return const WorkBuddyAuthResult.success();
    }
    return login(
      onLoginUrlOverride: onLoginUrlOverride,
      isCanceled: isCanceled,
    );
  }

  /// 发起一次外部链接授权登录并写入 CLI 认证文件。
  ///
  /// [onLoginUrlOverride] 非空时优先于构造时的 [onLoginUrl]；都没有时不打开
  /// 浏览器，仅等待调用方通过 [loginUrl] 之外的途径完成授权。
  Future<WorkBuddyAuthResult> login({
    WorkBuddyLoginUrlHandler? onLoginUrlOverride,
    bool Function()? isCanceled,
  }) async {
    var loginUrl = '';
    try {
      if (isCanceled?.call() ?? false) {
        return const WorkBuddyAuthResult.failure('任务已取消');
      }
      final stateResponse = await _request(
        'POST',
        Uri.parse('$_endpoint/v2$_prefixPath/auth/state?platform=$_platform'),
        headers: <String, String>{
          'Content-Type': 'application/json',
          ..._noAuthHeaders,
        },
        body: '{}',
      );
      final stateJson = _decodeBody(stateResponse.body);
      final stateData = stateJson is Map ? stateJson['data'] : null;
      final state = stateData is Map ? stateData['state'] : null;
      loginUrl = stateData is Map ? '${stateData['authUrl'] ?? ''}'.trim() : '';
      if (stateResponse.statusCode != 200 ||
          state is! String ||
          state.trim().isEmpty ||
          loginUrl.isEmpty) {
        return WorkBuddyAuthResult.failure(
          '获取 WorkBuddy 登录地址失败（HTTP ${stateResponse.statusCode}）',
        );
      }
      final loginHandler = onLoginUrlOverride ?? onLoginUrl;
      Future<void> notifyLoginUrl() async {
        if (loginHandler == null) {
          return;
        }
        await Future<void>.sync(() => loginHandler(Uri.parse(loginUrl)));
      }

      try {
        await notifyLoginUrl();
      } catch (error) {
        return WorkBuddyAuthResult.failure(
          '无法打开浏览器：$error\n请手动访问：$loginUrl',
          loginUrl: loginUrl,
        );
      }

      final deadline = DateTime.now().add(timeout);
      final renotify = renotifyInterval;
      var lastNotifiedAt = DateTime.now();
      Map<String, dynamic>? token;
      while (DateTime.now().isBefore(deadline)) {
        if (isCanceled?.call() ?? false) {
          return WorkBuddyAuthResult.failure('任务已取消', loginUrl: loginUrl);
        }
        await Future<void>.delayed(pollInterval);
        final now = DateTime.now();
        if (renotify != null && now.difference(lastNotifiedAt) >= renotify) {
          lastNotifiedAt = now;
          try {
            await notifyLoginUrl();
          } catch (_) {
            // 补发失败不打断轮询；用户仍可用上一次拿到的链接。
          }
        }
        final tokenResponse = await _request(
          'GET',
          Uri.parse(
            '$_endpoint/v2$_prefixPath/auth/token?state=${Uri.encodeQueryComponent(state)}',
          ),
          headers: _noAuthHeaders,
        );
        final tokenJson = _decodeBody(tokenResponse.body);
        if (tokenJson is Map) {
          final data = tokenJson['data'];
          if (data is Map &&
              data['accessToken'] is String &&
              (data['accessToken'] as String).trim().isNotEmpty) {
            token = <String, dynamic>{...data.cast<String, dynamic>()};
            break;
          }
          if (tokenJson['code'] == _pendingTokenCode) {
            continue;
          }
          if (tokenResponse.statusCode != 200 || tokenJson['code'] != 0) {
            return WorkBuddyAuthResult.failure(
              'WorkBuddy 登录失败：${tokenJson['msg'] ?? 'HTTP ${tokenResponse.statusCode}'}',
              loginUrl: loginUrl,
            );
          }
        }
      }
      if (token == null) {
        return WorkBuddyAuthResult.failure(
          '等待 WorkBuddy 授权超时，请在浏览器完成登录后重试',
          loginUrl: loginUrl,
        );
      }
      _fillExpiry(token, 'expiresIn', 'expiresAt');
      _fillExpiry(token, 'refreshExpiresIn', 'refreshExpiresAt');
      token['lastRefreshTime'] = DateTime.now().millisecondsSinceEpoch;

      final accountResponse = await _request(
        'GET',
        Uri.parse('$_endpoint/v2$_prefixPath/account'),
        headers: <String, String>{
          'Authorization': 'Bearer ${token['accessToken']}',
          ..._noIdentityHeaders,
        },
      );
      final accountJson = _decodeBody(accountResponse.body);
      final accountData = accountJson is Map ? accountJson['data'] : null;
      if (accountResponse.statusCode != 200 || accountData is! Map) {
        return WorkBuddyAuthResult.failure(
          'WorkBuddy 登录成功，但读取账号信息失败（HTTP ${accountResponse.statusCode}）',
          loginUrl: loginUrl,
        );
      }
      final account = <String, dynamic>{...accountData.cast<String, dynamic>()};
      final session = <String, dynamic>{
        'auth': token,
        'account': account,
        'accounts': <dynamic>[account],
        'allAccounts': <dynamic>[account],
      };
      _writeSession(session);
      return const WorkBuddyAuthResult.success();
    } catch (error) {
      return WorkBuddyAuthResult.failure(
        'WorkBuddy 授权登录失败：$error',
        loginUrl: loginUrl,
      );
    }
  }

  static const Map<String, String> _noAuthHeaders = <String, String>{
    'X-No-Authorization': 'true',
    'X-No-User-Id': 'true',
    'X-No-Enterprise-Id': 'true',
    'X-No-Department-Info': 'true',
    'X-No-Tenant-Id': 'true',
  };

  static const Map<String, String> _noIdentityHeaders = <String, String>{
    'X-No-User-Id': 'true',
    'X-No-Enterprise-Id': 'true',
    'X-No-Department-Info': 'true',
    'X-No-Tenant-Id': 'true',
  };

  static String _defaultHomeDirectory() {
    final env = Platform.environment;
    if (Platform.isWindows) {
      return env['USERPROFILE'] ?? env['HOME'] ?? '';
    }
    return env['HOME'] ?? '';
  }

  static Future<WorkBuddyAuthResponse> _defaultRequest(
    String method,
    Uri uri, {
    Map<String, String> headers = const <String, String>{},
    String? body,
  }) async {
    final client = HttpClient();
    try {
      final request = await client.openUrl(method, uri);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      for (final entry in headers.entries) {
        request.headers.set(entry.key, entry.value);
      }
      if (body != null) {
        request.add(utf8.encode(body));
      }
      final response = await request.close();
      final text = await utf8.decodeStream(response);
      return WorkBuddyAuthResponse(response.statusCode, text);
    } finally {
      client.close(force: true);
    }
  }

  static Object? _decodeBody(String body) {
    try {
      return jsonDecode(body);
    } catch (_) {
      return null;
    }
  }

  static void _fillExpiry(
    Map<String, dynamic> target,
    String secondsKey,
    String expiresAtKey,
  ) {
    if (target[expiresAtKey] != null) {
      return;
    }
    final seconds = target[secondsKey];
    if (seconds is num && seconds > 0) {
      target[expiresAtKey] =
          DateTime.now().millisecondsSinceEpoch + seconds.toInt() * 1000;
    }
  }

  void _writeSession(Map<String, dynamic> session) {
    final file = File(authFilePath);
    file.parent.createSync(recursive: true);
    final temp = File('${file.path}.tmp');
    temp.writeAsStringSync(jsonEncode(session), flush: true);
    if (file.existsSync()) {
      file.deleteSync();
    }
    temp.renameSync(file.path);
  }
}
