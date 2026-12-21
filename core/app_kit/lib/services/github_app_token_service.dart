import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../core/app_logger.dart';
import '../data/password_repository.dart';
import 'github_app_jwt.dart';
import 'vault/vault_credential_scope.dart';

/// 从保险箱里读到的一份 GitHub App 配置。
///
/// 约定（写在密码凭据的自定义选项里，一条凭据一套）：
/// - `app_id`：GitHub App 的 App ID（必填，纯数字）；
/// - `installation_id`：安装实例 ID（可空，空时按 `/app/installations` 自动解析）；
/// - 任意一个**密钥项**里带 `PRIVATE KEY` 的 PEM：App 的私钥。
class GitHubAppCredential {
  const GitHubAppCredential({
    required this.appId,
    required this.installationId,
    required this.privateKeyPem,
  });

  final String appId;
  final String installationId;
  final String privateKeyPem;

  /// 缓存键：换了私钥就换一把令牌，不等过期。
  String get cacheKey {
    final fingerprint = sha256
        .convert(utf8.encode(privateKeyPem))
        .toString()
        .substring(0, 12);
    return '$appId:${installationId.isEmpty ? 'auto' : installationId}:$fingerprint';
  }
}

/// 换取到的安装令牌。持有期间只放内存，不写日志、不落盘。
class GitHubAppToken {
  const GitHubAppToken({
    required this.token,
    required this.expiresAt,
    required this.installationId,
  });

  final String token;
  final DateTime expiresAt;
  final String installationId;
}

/// 换取或校验 GitHub App 令牌失败。
class GitHubAppAuthException implements Exception {
  const GitHubAppAuthException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 在保险箱里找一份可用的 GitHub App 配置。
///
/// 判据是「有 app_id 选项」+「有带 PRIVATE KEY 的密钥项」，与凭据标题无关，
/// 用户把这条凭据叫什么名字都不影响。
Future<GitHubAppCredential?> loadGitHubAppCredential(
  PasswordRepository repository,
) async {
  final entries = await repository.list();
  for (final entry in entries) {
    var appId = '';
    var installationId = '';
    var pem = '';
    for (final option in entry.options) {
      final key = option.key.trim().toLowerCase();
      if (key == 'app_id') {
        appId = option.value.trim();
      } else if (key == 'installation_id') {
        installationId = option.value.trim();
      } else if (option.secret && option.value.contains('PRIVATE KEY')) {
        pem = option.value;
      }
    }
    if (pem.isEmpty) {
      continue;
    }
    if (appId.isEmpty) {
      AppLogger.instance.warn(
        'GitHubApp',
        '「${entry.title}」里有私钥，但缺少 app_id 选项，跳过这条凭据',
      );
      continue;
    }
    return GitHubAppCredential(
      appId: appId,
      installationId: installationId,
      privateKeyPem: pem,
    );
  }
  return null;
}

/// 个人账号建仓用的用户令牌（细粒度 PAT）。
///
/// 和私钥一样**必须**是密钥项（`secret: true`）：安装令牌建不了个人账号下的
/// 仓库（`POST /user/repos` 只收用户身份），这一步只能用用户令牌，但它仍然
/// 不出机——只在本进程里用来发一次请求。
Future<String?> loadGitHubUserToken(PasswordRepository repository) async {
  for (final entry in await repository.list()) {
    for (final option in entry.options) {
      if (!option.secret) {
        continue;
      }
      final key = option.key.trim().toLowerCase();
      if (key != 'user_token' && key != 'personal_token') {
        continue;
      }
      final value = option.value.trim();
      if (value.isNotEmpty) {
        return value;
      }
    }
  }
  return null;
}

/// 用保险箱里的 App 私钥换取 1 小时有效的安装令牌。
///
/// 令牌缓存到 `expiresAt - refreshSkew`，并发调用共用同一个请求；任何失败都
/// 返回 null（只写日志），让调用方继续走别的凭据来源，不因为 App 没配好就整条
/// 链路不可用。
class GitHubAppTokenService {
  GitHubAppTokenService({
    http.Client? client,
    DateTime Function()? clock,
    this.apiBase = 'https://api.github.com',
    this.refreshSkew = const Duration(minutes: 5),
    this.timeout = const Duration(seconds: 20),
  }) : _client = client ?? http.Client(),
       _clock = clock ?? DateTime.now;

  final http.Client _client;
  final DateTime Function() _clock;
  final String apiBase;

  /// 提前多久换新令牌，避免拿着临界过期的令牌去调接口。
  final Duration refreshSkew;
  final Duration timeout;

  static const String _tag = 'GitHubApp';

  final Map<String, GitHubAppToken> _cache = <String, GitHubAppToken>{};
  final Map<String, Future<GitHubAppToken?>> _inflight =
      <String, Future<GitHubAppToken?>>{};

  /// installationId → 账号名（个人账号或组织），换令牌时顺手缓存。
  final Map<String, String> _installationLogins = <String, String>{};

  /// 当前解锁会话里如果配好了 GitHub App，就返回一枚可用的安装令牌。
  ///
  /// 保险箱锁着、没配、或者换令牌失败都返回 null。
  Future<GitHubAppToken?> tryToken() async {
    final repository = VaultCredentialScope.instance.repository;
    if (repository == null) {
      return null;
    }
    final credential = await loadGitHubAppCredential(repository);
    if (credential == null) {
      return null;
    }
    return tokenFor(credential);
  }

  /// 取一枚令牌：命中缓存直接返回，否则换一枚（并发调用只发一次请求）。
  Future<GitHubAppToken?> tokenFor(GitHubAppCredential credential) {
    final key = credential.cacheKey;
    final cached = _cache[key];
    if (cached != null &&
        _clock().isBefore(cached.expiresAt.subtract(refreshSkew))) {
      return Future<GitHubAppToken?>.value(cached);
    }
    final pending = _inflight[key];
    if (pending != null) {
      return pending;
    }
    final future = _refresh(credential, key);
    _inflight[key] = future;
    return future;
  }

  /// 清掉缓存（换私钥、切换账号或测试时用）。
  void clearCache() => _cache.clear();

  /// 当前 App 安装到哪个账号（个人账号名或组织名）。
  ///
  /// 用来判断「这个 owner 是个人账号还是组织」：个人账号只能用用户令牌建仓。
  /// 保险箱锁着、没配 App、查询失败都返回 null（调用方按「不是个人账号」处理）。
  Future<String?> tryAccountLogin() async {
    final repository = VaultCredentialScope.instance.repository;
    if (repository == null) {
      return null;
    }
    final credential = await loadGitHubAppCredential(repository);
    if (credential == null) {
      return null;
    }
    return accountLoginFor(credential);
  }

  /// 查出（并缓存）某份配置对应的安装账号。
  Future<String?> accountLoginFor(GitHubAppCredential credential) async {
    final installationId = credential.installationId;
    if (installationId.isNotEmpty) {
      final cached = _installationLogins[installationId];
      if (cached != null) {
        return cached;
      }
    }
    try {
      final jwt = GitHubAppJwt.sign(
        appId: credential.appId,
        privateKeyPem: credential.privateKeyPem,
        issuedAt: GitHubAppJwt.recommendedIssuedAt(_clock()),
      );
      final response = await _client
          .get(Uri.parse('$apiBase/app/installations'), headers: _headers(jwt))
          .timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! List) {
        return null;
      }
      String? matched;
      for (final item in decoded) {
        if (item is! Map) {
          continue;
        }
        final id = '${item['id'] ?? ''}'.trim();
        final account = item['account'];
        final login = account is Map ? '${account['login'] ?? ''}'.trim() : '';
        if (id.isEmpty || login.isEmpty) {
          continue;
        }
        _installationLogins[id] = login;
        if (installationId.isNotEmpty && id == installationId) {
          matched = login;
        }
      }
      if (installationId.isEmpty && decoded.length == 1) {
        final only = decoded.first;
        final account = only is Map ? only['account'] : null;
        return account is Map ? '${account['login'] ?? ''}'.trim() : null;
      }
      return matched;
    } on Object catch (error) {
      AppLogger.instance.warn(_tag, '查询安装账号失败：$error');
      return null;
    }
  }

  Future<GitHubAppToken?> _refresh(
    GitHubAppCredential credential,
    String key,
  ) async {
    try {
      final token = await _exchange(credential);
      _cache[key] = token;
      AppLogger.instance.info(
        _tag,
        '已换取安装令牌（installation ${token.installationId}），'
        '有效期到 ${token.expiresAt.toLocal()}',
      );
      return token;
    } on Object catch (error) {
      AppLogger.instance.warn(_tag, '换取安装令牌失败：$error', error: error);
      return null;
    } finally {
      // 结果已经返回给调用方，这里只是把 in-flight 记录摘掉。
      _inflight.remove(key)?.ignore();
    }
  }

  Future<GitHubAppToken> _exchange(GitHubAppCredential credential) async {
    final jwt = GitHubAppJwt.sign(
      appId: credential.appId,
      privateKeyPem: credential.privateKeyPem,
      issuedAt: GitHubAppJwt.recommendedIssuedAt(_clock()),
    );
    final installationId = credential.installationId.isNotEmpty
        ? credential.installationId
        : await _resolveInstallationId(jwt);
    final response = await _client
        .post(
          Uri.parse('$apiBase/app/installations/$installationId/access_tokens'),
          headers: _headers(jwt),
        )
        .timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GitHubAppAuthException(
        'HTTP ${response.statusCode}：${_redact(response.body)}',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) {
      throw const GitHubAppAuthException('令牌返回不是 JSON 对象');
    }
    final token = '${decoded['token'] ?? ''}'.trim();
    final expiresAt = DateTime.tryParse('${decoded['expires_at'] ?? ''}');
    if (token.isEmpty || expiresAt == null) {
      throw const GitHubAppAuthException('令牌返回缺少 token 或 expires_at');
    }
    return GitHubAppToken(
      token: token,
      expiresAt: expiresAt.toUtc(),
      installationId: installationId,
    );
  }

  /// 凭据里没填 installation_id 时，按 App 的安装列表自动取。
  Future<String> _resolveInstallationId(String jwt) async {
    final response = await _client
        .get(Uri.parse('$apiBase/app/installations'), headers: _headers(jwt))
        .timeout(timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GitHubAppAuthException(
        '查询安装列表失败（HTTP ${response.statusCode}）：${_redact(response.body)}',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! List || decoded.isEmpty) {
      throw const GitHubAppAuthException(
        '这个 App 还没有安装到任何账号：请先在 GitHub 上点 Install App',
      );
    }
    if (decoded.length > 1) {
      throw GitHubAppAuthException(
        '这个 App 装在 ${decoded.length} 个账号上，请在凭据里补 installation_id 选项',
      );
    }
    final first = decoded.first;
    final id = first is Map ? '${first['id'] ?? ''}'.trim() : '';
    if (id.isEmpty) {
      throw const GitHubAppAuthException('安装列表里没有可用的 id');
    }
    return id;
  }

  Map<String, String> _headers(String jwt) => <String, String>{
    'accept': 'application/vnd.github+json',
    'authorization': 'Bearer $jwt',
    'user-agent': 'DoBuilder/1.0',
    'x-github-api-version': '2022-11-28',
  };

  /// 错误摘要里不留令牌：GitHub 有时会把收到的凭据回显在 message 里。
  static String _redact(String body) {
    final text = body.length > 200 ? body.substring(0, 200) : body;
    return text.replaceAll(
      RegExp(r'gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+'),
      '[redacted]',
    );
  }
}
