import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/app_logger.dart';
import '../data/password_repository.dart';
import 'github_app_token_service.dart';
import 'vault/vault_credential_scope.dart';

/// 一次建仓的结果（不含任何凭据）。
class GitHubRepoResult {
  const GitHubRepoResult({
    required this.fullName,
    required this.htmlUrl,
    required this.privateRepo,
  });

  final String fullName;
  final String htmlUrl;
  final bool privateRepo;

  Map<String, Object?> toJson() => <String, Object?>{
    'fullName': fullName,
    'htmlUrl': htmlUrl,
    'private': privateRepo,
  };
}

/// 建仓失败，[message] 已经是可以直接给用户看的中文说明。
class GitHubRepoException implements Exception {
  const GitHubRepoException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 这次建仓打算用哪个端点、哪把凭据。
class _RepoPlan {
  const _RepoPlan({
    required this.path,
    required this.token,
    required this.personal,
    required this.credentialLabel,
  });

  final String path;
  final String token;
  final bool personal;
  final String credentialLabel;
}

/// 用保险箱里的凭据建仓库。
///
/// 两条路，取决于 owner 是谁：
/// - **组织**：App 安装令牌 + `POST /orgs/{org}/repos`（App 需要
///   `Administration: write`）；
/// - **个人账号**：安装令牌做不到（`POST /user/repos` 只收用户身份），改用保险箱
///   里名为 `user_token` 的**密钥项**（细粒度 PAT，`Administration: write` +
///   All repositories）。令牌同样只在本进程里过一遍，调用方拿不到。
class GitHubRepoService {
  GitHubRepoService({
    http.Client? client,
    GitHubAppTokenService? tokens,
    PasswordRepository? Function()? passwordProvider,
    this.apiBase = 'https://api.github.com',
    this.timeout = const Duration(seconds: 20),
  }) : _client = client ?? http.Client(),
       _tokens = tokens ?? GitHubAppTokenService(),
       _passwordProvider = passwordProvider ?? _vaultPasswords;

  final http.Client _client;
  final GitHubAppTokenService _tokens;
  final PasswordRepository? Function() _passwordProvider;
  final String apiBase;
  final Duration timeout;

  static const String _tag = 'GitHubRepo';

  static PasswordRepository? _vaultPasswords() =>
      VaultCredentialScope.instance.repository;

  static final RegExp _ownerPattern = RegExp(
    r'^[A-Za-z0-9]([A-Za-z0-9-]{0,38})$',
  );
  static final RegExp _namePattern = RegExp(r'^[A-Za-z0-9._-]{1,100}$');

  /// 在 [owner] 下新建仓库，默认私有并初始化 README。
  Future<GitHubRepoResult> create({
    required String owner,
    required String name,
    bool privateRepo = true,
    String description = '',
  }) async {
    final cleanOwner = owner.trim();
    final cleanName = name.trim();
    final problem = describeProblem(
      owner: cleanOwner,
      name: cleanName,
      description: description,
    );
    if (problem != null) {
      throw GitHubRepoException(problem);
    }

    final plan = await _plan(cleanOwner);
    final http.Response response;
    try {
      response = await _client
          .post(
            Uri.parse('$apiBase${plan.path}'),
            headers: <String, String>{
              'accept': 'application/vnd.github+json',
              'authorization': 'Bearer ${plan.token}',
              'content-type': 'application/json',
              'user-agent': 'DoBuilder/1.0',
              'x-github-api-version': '2022-11-28',
            },
            body: jsonEncode(<String, Object?>{
              'name': cleanName,
              'private': privateRepo,
              if (description.trim().isNotEmpty)
                'description': description.trim(),
              'auto_init': true,
            }),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const GitHubRepoException('创建仓库超时，请检查网络后重试');
    } on Object catch (error) {
      throw GitHubRepoException('无法连接 GitHub：$error');
    }

    if (response.statusCode == 201) {
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        throw const GitHubRepoException('创建成功但返回格式异常，请到 GitHub 确认');
      }
      final fullName = '${decoded['full_name'] ?? '$cleanOwner/$cleanName'}';
      final htmlUrl = '${decoded['html_url'] ?? ''}';
      AppLogger.instance.info(_tag, '已创建仓库 $fullName（${plan.credentialLabel}）');
      return GitHubRepoResult(
        fullName: fullName,
        htmlUrl: htmlUrl,
        privateRepo: decoded['private'] == true || privateRepo,
      );
    }

    throw GitHubRepoException(
      describeFailure(
        response.statusCode,
        cleanOwner,
        _redact(response.body),
        personal: plan.personal,
      ),
    );
  }

  /// 确认框里展示「这次会用哪把凭据」，让人知道令牌要交给谁。
  Future<String> describeCredential(String owner) async {
    try {
      final account = await _tokens.tryAccountLogin();
      final repository = _passwordProvider();
      final userToken = repository == null
          ? null
          : await loadGitHubUserToken(repository);
      final personal =
          account != null &&
          account.toLowerCase() == owner.trim().toLowerCase();
      if (personal) {
        return userToken == null ? '缺少个人令牌' : '保险箱个人令牌';
      }
      if (account != null) {
        return '保险箱 GitHub App 安装令牌';
      }
      return userToken == null ? '未找到可用凭据' : '保险箱个人令牌';
    } on Object {
      return '按可用凭据尝试';
    }
  }

  /// 选凭据：个人账号走用户令牌，组织走安装令牌。
  Future<_RepoPlan> _plan(String owner) async {
    final account = await _tokens.tryAccountLogin();
    final repository = _passwordProvider();
    final userToken = repository == null
        ? null
        : await loadGitHubUserToken(repository);
    final personal =
        account != null && account.toLowerCase() == owner.toLowerCase();

    if (personal) {
      if (userToken == null) {
        throw GitHubRepoException(
          '「$owner」是个人账号，App 安装令牌建不了它下面的仓库。'
          '请在这条凭据里加一个「user_token」密钥项：细粒度 PAT，'
          'Administration: Read and write + All repositories。',
        );
      }
      return _RepoPlan(
        path: '/user/repos',
        token: userToken,
        personal: true,
        credentialLabel: '保险箱个人令牌',
      );
    }

    final appToken = await _tokens.tryToken();
    if (appToken != null) {
      return _RepoPlan(
        path: '/orgs/$owner/repos',
        token: appToken.token,
        personal: false,
        credentialLabel: '保险箱 GitHub App 安装令牌',
      );
    }

    if (userToken != null) {
      // 没有 App 配置时，个人令牌也能建自己名下的仓库（owner 不是自己会 404）。
      return _RepoPlan(
        path: '/user/repos',
        token: userToken,
        personal: true,
        credentialLabel: '保险箱个人令牌',
      );
    }

    throw const GitHubRepoException(
      '保险箱里没有可用的 GitHub 凭据：请解锁保险箱，并配置 '
      'app_id / installation_id / 私钥；建个人账号下的仓库还需要 user_token',
    );
  }

  /// 参数校验：碰到不合规的名字在发请求前就拦下来。
  static String? describeProblem({
    required String owner,
    required String name,
    String description = '',
  }) {
    if (owner.isEmpty) {
      return '缺少 owner：填个人账号名或组织名';
    }
    if (!_ownerPattern.hasMatch(owner)) {
      return 'owner 不合法：只能是账号名或组织名，不能带斜杠或空格';
    }
    if (name.isEmpty) {
      return '缺少仓库名';
    }
    if (!_namePattern.hasMatch(name)) {
      return '仓库名不合法：只能用字母、数字、点、下划线与短横线，最长 100 字符';
    }
    if (description.length > 350) {
      return '仓库描述最多 350 个字符';
    }
    return null;
  }

  /// 把 GitHub 的失败状态翻译成能直接照着改的中文。
  static String describeFailure(
    int status,
    String owner,
    String body, {
    bool personal = false,
  }) {
    final detail = body.trim().isEmpty ? '' : '（$body）';
    if (personal) {
      if (status == 404) {
        return '创建失败：个人令牌对应的账号可能不是「$owner」$detail';
      }
      if (status == 403) {
        return '个人令牌权限不足：需要 Administration: Read and write，'
            '并且仓库范围要选 All repositories（建新仓库时还不能按仓库授权）$detail';
      }
      if (status == 422) {
        return '创建被拒绝：仓库名可能已被占用、与保留名冲突或描述不合规$detail';
      }
      return '创建仓库失败（HTTP $status）$detail';
    }
    if (status == 404) {
      return '找不到组织 $owner：安装令牌只能建组织仓库，'
          '个人账号下的 POST /user/repos 不接受安装令牌$detail';
    }
    if (status == 403) {
      return '没有建仓权限：确认 App 已安装到 $owner，并授予 '
          'Administration: write；改过权限后要回安装页接受新权限$detail';
    }
    if (status == 422) {
      return '创建被拒绝：仓库名可能已被占用、与保留名冲突或描述不合规$detail';
    }
    return '创建仓库失败（HTTP $status）$detail';
  }

  static String _redact(String body) {
    final text = body.length > 200 ? body.substring(0, 200) : body;
    return text.replaceAll(
      RegExp(r'gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+'),
      '[redacted]',
    );
  }
}
