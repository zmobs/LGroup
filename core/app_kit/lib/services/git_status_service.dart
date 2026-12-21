import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/process_tree.dart';
import '../models/git_commit.dart';
import '../models/git_status.dart';
import 'github_app_token_service.dart';

class GitProcessResult {
  const GitProcessResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;

  bool get succeeded => exitCode == 0;
}

/// 推送过程中的实时进度，用于在界面上展示当前阶段和百分比。
class GitPushProgress {
  const GitPushProgress({required this.stage, this.percent, this.detail});

  /// 当前阶段的中文描述，例如「正在上传对象」。
  final String stage;

  /// 当前阶段的完成比例（0~1）；Git 没有给出百分比时为 null。
  final double? percent;

  /// Git 输出的原始进度行，便于展示更多细节。
  final String? detail;

  /// 把 Git 的一行进度输出解析成 [GitPushProgress]。
  ///
  /// 无法识别的行返回 null，避免把无关输出也当作进度。
  static GitPushProgress? tryParse(String rawLine) {
    var line = rawLine.trim();
    if (line.isEmpty) {
      return null;
    }

    var isRemote = false;
    if (line.startsWith('remote:')) {
      isRemote = true;
      line = line.substring('remote:'.length).trim();
      if (line.isEmpty) {
        return null;
      }
    }

    final percentMatch = RegExp(r'(\d{1,3})%').firstMatch(line);
    final percent = percentMatch == null
        ? null
        : (int.parse(percentMatch.group(1)!) / 100).clamp(0.0, 1.0);

    final String? stage;
    if (line.startsWith('Enumerating objects')) {
      stage = '正在准备对象';
    } else if (line.startsWith('Counting objects')) {
      stage = '正在统计对象';
    } else if (line.startsWith('Compressing objects')) {
      stage = '正在压缩对象';
    } else if (line.startsWith('Writing objects')) {
      stage = '正在上传对象';
    } else if (line.startsWith('Resolving deltas')) {
      stage = '正在解析差异';
    } else if (line.startsWith('Total ')) {
      stage = '正在完成打包';
    } else if (line.startsWith('To ')) {
      stage = '正在写入远端分支';
    } else if (line.startsWith('* ') || line.startsWith('branch ')) {
      stage = '正在更新分支';
    } else if (line.startsWith('Everything up-to-date')) {
      stage = '远端已是最新';
    } else if (isRemote) {
      stage = '远端处理中';
    } else {
      stage = null;
    }

    if (stage == null) {
      return null;
    }
    return GitPushProgress(stage: stage, percent: percent, detail: line);
  }
}

/// Git 写操作（设置远程地址、推送）的结果。
class GitOperationResult {
  const GitOperationResult({required this.succeeded, required this.message});

  const GitOperationResult.success(this.message) : succeeded = true;

  const GitOperationResult.failure(this.message) : succeeded = false;

  final bool succeeded;

  /// 可直接展示给用户的中文提示。
  final String message;
}

abstract class GitProcessRunner {
  Future<GitProcessResult> run(
    List<String> arguments, {
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 10),
    Map<String, String>? environment,
    void Function(String chunk)? onOutput,
  });
}

class SystemGitProcessRunner implements GitProcessRunner {
  const SystemGitProcessRunner();

  @override
  Future<GitProcessResult> run(
    List<String> arguments, {
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 10),
    Map<String, String>? environment,
    void Function(String chunk)? onOutput,
  }) async {
    final process = await Process.start(
      'git',
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      runInShell: false,
    );

    const decoder = Utf8Decoder(allowMalformed: true);
    final stdoutBuffer = StringBuffer();
    final stderrBuffer = StringBuffer();
    final stdoutSub = process.stdout.transform(decoder).listen((data) {
      stdoutBuffer.write(data);
      onOutput?.call(data);
    });
    final stderrSub = process.stderr.transform(decoder).listen((data) {
      stderrBuffer.write(data);
      onOutput?.call(data);
    });
    final stdoutDone = stdoutSub.asFuture<void>();
    final stderrDone = stderrSub.asFuture<void>();

    var timedOut = false;
    final exitCode = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        timedOut = true;
        // 只杀 git 主进程会让 git-remote-https/ssh 继续持有输出管道。
        unawaited(killProcessTree(process));
        return -1;
      },
    );

    await stdoutDone
        .catchError((Object _) {})
        .timeout(const Duration(seconds: 3), onTimeout: () {});
    await stderrDone
        .catchError((Object _) {})
        .timeout(const Duration(seconds: 3), onTimeout: () {});
    // 超时路径下强制取消订阅，避免残留的管道或回调一直挂着。
    await stdoutSub.cancel().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
    await stderrSub.cancel().timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );

    return GitProcessResult(
      exitCode: timedOut ? -1 : exitCode,
      stdout: stdoutBuffer.toString(),
      stderr: stderrBuffer.toString(),
    );
  }
}

/// 取出「当前可用的 GitHub 安装令牌」，没有（未解锁 / 没配置 / 换失败）时返回 null。
typedef GitHubTokenProvider = Future<String?> Function();

class GitStatusService {
  GitStatusService({
    GitProcessRunner? runner,
    this.cacheTtl = const Duration(seconds: 8),
    this.githubTokenProvider,
  }) : _runner = runner ?? const SystemGitProcessRunner();

  final GitProcessRunner _runner;
  final Duration cacheTtl;

  /// 注入的令牌来源；为空时走保险箱里的 GitHub App。
  final GitHubTokenProvider? githubTokenProvider;
  GitHubAppTokenService? _appTokens;
  final Map<String, _CacheEntry> _cache = {};
  final Map<String, Future<GitStatus?>> _inflight = {};
  final Map<String, String> _roots = {};
  Future<bool>? _availability;

  static const String _fieldSeparator = '\u001f';
  static const String _recordSeparator = '\u001e';
  static const String _historyFormat =
      '%H%x1f%h%x1f%an%x1f%ae%x1f%aI%x1f%P%x1f%s%x1f%b%x1e';
  static const int maxDiffCharacters = 300000;

  Future<bool> isAvailable() => _availability ??= _probe();

  void resetAvailability() {
    _availability = null;
    _cache.clear();
    _roots.clear();
  }

  Future<GitStatus?> read(String projectPath, {bool force = false}) async {
    if (!await isAvailable()) {
      return null;
    }

    final key = p.normalize(p.absolute(projectPath));
    if (!force) {
      final cached = _cache[key];
      if (cached != null && DateTime.now().difference(cached.time) < cacheTtl) {
        return cached.status;
      }
      final pending = _inflight[key];
      if (pending != null) {
        return pending;
      }
    }

    final future = _read(key);
    _inflight[key] = future;
    try {
      final status = await future;
      _cache[key] = _CacheEntry(status, DateTime.now());
      return status;
    } finally {
      if (identical(_inflight[key], future)) {
        _inflight.remove(key)?.ignore();
      }
    }
  }

  Future<bool> _probe() async {
    final result = await _run(const ['--version']);
    return result.succeeded;
  }

  Future<GitStatus?> _read(String projectPath) async {
    final root = await _resolveRoot(projectPath);
    if (root == null) {
      return null;
    }

    final statusResult = await _run([
      '-C',
      root,
      'status',
      '--porcelain=v2',
      '-z',
      '--branch',
      '--untracked-files=normal',
    ]);
    if (!statusResult.succeeded) {
      return null;
    }

    return parseStatus(statusResult.stdout, root);
  }

  Future<String?> _resolveRoot(String projectPath) async {
    final key = p.normalize(p.absolute(projectPath));
    final cached = _roots[key];
    if (cached != null) {
      return cached;
    }

    final result = await _run(['-C', key, 'rev-parse', '--show-toplevel']);
    if (!result.succeeded) {
      return null;
    }

    final root = result.stdout.trim();
    if (root.isEmpty) {
      return null;
    }

    final resolved = p.normalize(p.absolute(root));
    _roots[key] = resolved;
    return resolved;
  }

  /// 读取提交历史；不是 Git 仓库或 Git 不可用时返回 null。
  ///
  /// 仓库还没有任何提交时返回空列表的 [GitHistory]。
  Future<GitHistory?> readHistory(String projectPath, {int limit = 100}) async {
    if (!await isAvailable()) {
      return null;
    }

    final root = await _resolveRoot(projectPath);
    if (root == null) {
      return null;
    }

    final maxCount = limit <= 0 ? 1 : limit;
    final result = await _run([
      '-C',
      root,
      'log',
      '--max-count=$maxCount',
      '--pretty=format:$_historyFormat',
    ]);

    if (!result.succeeded) {
      return GitHistory(rootPath: root, commits: const []);
    }

    return GitHistory(rootPath: root, commits: parseHistory(result.stdout));
  }

  /// 读取某次提交涉及的文件；失败时返回 null。
  Future<List<GitCommitFile>?> readCommitFiles(
    String projectPath,
    String commitHash,
  ) async {
    if (!await isAvailable()) {
      return null;
    }

    final root = await _resolveRoot(projectPath);
    if (root == null) {
      return null;
    }

    final result = await _run([
      '-C',
      root,
      'show',
      '--name-status',
      '-z',
      '--format=',
      commitHash,
    ]);
    if (!result.succeeded) {
      return null;
    }

    return parseCommitFiles(result.stdout);
  }

  /// 读取工作区中某个文件的差异。
  ///
  /// [staged] 为 true 时读取暂存区相对 HEAD 的差异，
  /// 否则读取工作区相对暂存区的差异。
  Future<String?> readWorkingDiff(
    String projectPath,
    String filePath, {
    bool staged = false,
  }) async {
    if (!await isAvailable()) {
      return null;
    }

    final root = await _resolveRoot(projectPath);
    if (root == null) {
      return null;
    }

    final result = await _run([
      '-C',
      root,
      'diff',
      if (staged) '--cached',
      '--no-color',
      '--no-ext-diff',
      '--',
      _gitPath(root, filePath),
    ]);
    if (!result.succeeded) {
      return null;
    }

    return _limitDiff(result.stdout);
  }

  /// 读取某次提交中单个文件的差异。
  Future<String?> readCommitDiff(
    String projectPath,
    String commitHash,
    String filePath,
  ) async {
    if (!await isAvailable()) {
      return null;
    }

    final root = await _resolveRoot(projectPath);
    if (root == null) {
      return null;
    }

    final result = await _run([
      '-C',
      root,
      'show',
      '--no-color',
      '--no-ext-diff',
      '--format=',
      commitHash,
      '--',
      _gitPath(root, filePath),
    ]);
    if (!result.succeeded) {
      return null;
    }

    return _limitDiff(result.stdout);
  }

  /// 读取单个文件的提交历史（跟随重命名）。
  Future<GitHistory?> readFileHistory(
    String projectPath,
    String filePath, {
    int limit = 50,
  }) async {
    if (!await isAvailable()) {
      return null;
    }

    final root = await _resolveRoot(projectPath);
    if (root == null) {
      return null;
    }

    final maxCount = limit <= 0 ? 1 : limit;
    final result = await _run([
      '-C',
      root,
      'log',
      '--follow',
      '--max-count=$maxCount',
      '--pretty=format:$_historyFormat',
      '--',
      _gitPath(root, filePath),
    ]);
    if (!result.succeeded) {
      return GitHistory(rootPath: root, commits: const []);
    }

    return GitHistory(rootPath: root, commits: parseHistory(result.stdout));
  }

  static String _gitPath(String root, String filePath) {
    final normalized = p.normalize(filePath);
    final relative = p.isAbsolute(normalized)
        ? p.relative(normalized, from: root)
        : normalized;
    return relative.replaceAll('\\', '/');
  }

  static String _limitDiff(String diff) {
    if (diff.length <= maxDiffCharacters) {
      return diff;
    }
    return '${diff.substring(0, maxDiffCharacters)}\n\n'
        '… 差异内容过大，已截断，仅显示前 ${maxDiffCharacters ~/ 1000} 千字符 …\n';
  }

  /// 读取 `origin` 远程地址；未配置远程或不是 Git 仓库时返回 null。
  Future<String?> readRemoteUrl(String projectPath) async {
    if (!await isAvailable()) {
      return null;
    }

    final root = await _resolveRoot(projectPath);
    if (root == null) {
      return null;
    }

    final result = await _run(['-C', root, 'remote', 'get-url', 'origin']);
    if (!result.succeeded) {
      return null;
    }

    final url = result.stdout.trim();
    return url.isEmpty ? null : url;
  }

  /// 设置 `origin` 远程地址：不存在时新增，已存在时改写。
  Future<GitOperationResult> setRemoteUrl(
    String projectPath,
    String url,
  ) async {
    if (!await isAvailable()) {
      return const GitOperationResult.failure(
        '未检测到 Git，请先安装 Git 并确保它在 PATH 中。',
      );
    }

    final trimmed = url.trim();
    final invalid = _validateRemoteUrl(trimmed);
    if (invalid != null) {
      return GitOperationResult.failure(invalid);
    }

    final root = await _resolveRoot(projectPath);
    if (root == null) {
      return const GitOperationResult.failure('当前工程不是 Git 仓库，无法设置远程地址。');
    }

    final existing = await _run(['-C', root, 'remote', 'get-url', 'origin']);
    final hasRemote = existing.succeeded && existing.stdout.trim().isNotEmpty;
    final result = await _run([
      '-C',
      root,
      'remote',
      hasRemote ? 'set-url' : 'add',
      'origin',
      trimmed,
    ]);
    if (!result.succeeded) {
      final detail = _firstLine(
        result.stderr.trim().isEmpty ? result.stdout : result.stderr,
      );
      return GitOperationResult.failure(
        detail.isEmpty ? '保存远程仓库地址失败。' : '保存远程仓库地址失败：$detail',
      );
    }

    return const GitOperationResult.success('远程仓库地址已保存。');
  }

  /// 推送当前分支到 `origin`。
  ///
  /// 没有 upstream 时使用 `--set-upstream` 自动建立跟踪关系。
  /// [onProgress] 会收到 Git 输出的实时进度，用于展示推送过程。
  Future<GitOperationResult> push(
    String projectPath, {
    void Function(GitPushProgress progress)? onProgress,
  }) async {
    if (!await isAvailable()) {
      return const GitOperationResult.failure(
        '未检测到 Git，请先安装 Git 并确保它在 PATH 中。',
      );
    }

    final root = await _resolveRoot(projectPath);
    if (root == null) {
      return const GitOperationResult.failure('当前工程不是 Git 仓库，无法推送。');
    }

    final status = await read(projectPath, force: true);
    if (status == null) {
      return const GitOperationResult.failure('无法读取当前 Git 状态，请稍后重试。');
    }
    if (status.detached) {
      return const GitOperationResult.failure('当前处于分离 HEAD 状态，请先切换到分支后再推送。');
    }
    if (!status.hasCommits) {
      return const GitOperationResult.failure('当前分支还没有任何提交，无法推送。');
    }

    final remote = await _run(['-C', root, 'remote', 'get-url', 'origin']);
    if (!remote.succeeded || remote.stdout.trim().isEmpty) {
      return const GitOperationResult.failure('尚未设置远程仓库地址，请先设置后再推送。');
    }

    final upstream = status.upstream?.trim() ?? '';
    final arguments = <String>[
      '-C',
      root,
      'push',
      '--progress',
      if (upstream.isEmpty) ...['--set-upstream', 'origin', status.branch],
    ];

    // Git 的进度输出用 \r 分隔，这里缓存未结束的行，跨数据块也能正确拼接。
    final lineBuffer = StringBuffer();
    void handleOutput(String chunk) {
      final listener = onProgress;
      if (listener == null) {
        return;
      }
      lineBuffer.write(chunk);
      final text = lineBuffer.toString();
      final parts = text.split(RegExp(r'[\r\n]'));
      lineBuffer
        ..clear()
        ..write(parts.removeLast());
      for (final line in parts) {
        final progress = GitPushProgress.tryParse(line);
        if (progress != null) {
          listener(progress);
        }
      }
    }

    final authEnvironment = await _githubAuthEnvironment(remote.stdout.trim());
    const baseEnvironment = <String, String>{'GIT_TERMINAL_PROMPT': '0'};
    var result = await _run(
      arguments,
      timeout: const Duration(minutes: 2),
      environment: authEnvironment == null
          ? baseEnvironment
          : <String, String>{...baseEnvironment, ...authEnvironment},
      onOutput: onProgress == null ? null : handleOutput,
    );
    if (!result.succeeded &&
        authEnvironment != null &&
        _looksLikeAuthFailure(result)) {
      // 保险箱里的令牌未必有这个仓库的权限（比如安装时没选它）。
      // 退回系统 Git 凭据再试一次，别让「配了 App」反而把原本能推的推不动。
      AppLogger.instance.warn('Git', '保险箱 GitHub App 令牌推送失败，回退系统 Git 凭据重试');
      result = await _run(
        arguments,
        timeout: const Duration(minutes: 2),
        environment: baseEnvironment,
        onOutput: onProgress == null ? null : handleOutput,
      );
    }
    if (!result.succeeded) {
      return GitOperationResult.failure(_describePushFailure(result));
    }

    onProgress?.call(
      const GitPushProgress(stage: '推送完成', percent: 1, detail: '远端分支已更新。'),
    );
    final target = upstream.isEmpty ? 'origin/${status.branch}' : upstream;
    return GitOperationResult.success('已推送到 $target。');
  }

  /// 获取远端引用（`git fetch`），只更新本地的 remote-tracking ref。
  ///
  /// 不合并、不切换分支、不改工作区 —— 工作区文件一个字节都不会动，这是它
  /// 与 `git pull` 的边界。成功后 ahead / behind 与线上版本对比才拿得到新的
  /// 远端 commit。网络与凭据的代价由用户显式点击承担，所以它不挂在列表刷新里。
  Future<GitOperationResult> fetch(String projectPath) async {
    if (!await isAvailable()) {
      return const GitOperationResult.failure(
        '未检测到 Git，请先安装 Git 并确保它在 PATH 中。',
      );
    }

    final root = await _resolveRoot(projectPath);
    if (root == null) {
      return const GitOperationResult.failure('当前工程不是 Git 仓库，无法获取远端更新。');
    }

    final remote = await _run(['-C', root, 'remote', 'get-url', 'origin']);
    if (!remote.succeeded || remote.stdout.trim().isEmpty) {
      return const GitOperationResult.failure('尚未设置远程仓库地址，请先设置后再获取。');
    }

    final authEnvironment = await _githubAuthEnvironment(remote.stdout.trim());
    const baseEnvironment = <String, String>{'GIT_TERMINAL_PROMPT': '0'};
    final result = await _run(
      ['-C', root, 'fetch', 'origin'],
      timeout: const Duration(minutes: 2),
      // 与推送一致：没有终端可交互，凭证缺失时立即失败，不要卡在弹窗上。
      environment: authEnvironment == null
          ? baseEnvironment
          : <String, String>{...baseEnvironment, ...authEnvironment},
    );
    if (!result.succeeded) {
      return GitOperationResult.failure(
        _describeRemoteFailure(result, action: '获取'),
      );
    }

    // 远端引用变了，缓存里的状态已经过期。
    _cache.remove(p.normalize(p.absolute(projectPath)));
    return const GitOperationResult.success('已获取远端更新。');
  }

  static String? _validateRemoteUrl(String url) {
    if (url.isEmpty) {
      return '远程仓库地址不能为空。';
    }
    if (url.length > 2048) {
      return '远程仓库地址过长。';
    }
    if (url.startsWith('-')) {
      return '远程仓库地址不能以「-」开头。';
    }
    if (url.contains(RegExp(r'[\u0000-\u001f\u007f]'))) {
      return '远程仓库地址包含非法字符。';
    }
    return null;
  }

  static String _describePushFailure(GitProcessResult result) =>
      _describeRemoteFailure(result, action: '推送', hintRejected: true);

  /// 把 `git push` / `git fetch` 的失败输出翻译成可展示的中文。
  ///
  /// [action] 是动词（「推送」/「获取」），拼进提示里让用户知道是哪个动作失败；
  /// [hintRejected] 为 true 时额外解释 non-fast-forward（只有推送会遇到）。
  static String _describeRemoteFailure(
    GitProcessResult result, {
    required String action,
    bool hintRejected = false,
  }) {
    final output = '${result.stdout}\n${result.stderr}'.toLowerCase();
    if (result.exitCode == -1) {
      return '$action失败：操作超时或 Git 进程被中断，请检查网络后重试。';
    }
    if (output.contains('terminal prompts disabled') ||
        output.contains('authentication failed') ||
        output.contains('could not read username') ||
        output.contains('could not read password') ||
        output.contains('permission denied') ||
        output.contains('invalid username or password') ||
        output.contains('support for password authentication was removed')) {
      return '$action失败：远程仓库认证未通过。请先在系统中配置 Git 凭据（SSH 密钥或凭据管理器）后重试。';
    }
    if (output.contains('repository not found') ||
        output.contains('does not appear to be a git repository') ||
        output.contains('not found')) {
      return '$action失败：远程仓库不存在或没有访问权限，请检查远程仓库地址。';
    }
    if (hintRejected &&
        (output.contains('non-fast-forward') ||
            output.contains('fetch first') ||
            output.contains('updates were rejected') ||
            output.contains('[rejected]'))) {
      return '推送失败：远程分支有新的提交，请先拉取合并后再推送。';
    }
    if (output.contains('could not resolve host') ||
        output.contains('failed to connect') ||
        output.contains('could not connect') ||
        output.contains('connection timed out') ||
        output.contains('connection refused') ||
        output.contains('unable to access') ||
        output.contains('network is unreachable') ||
        output.contains('operation timed out')) {
      return '$action失败：无法连接到远程仓库，请检查网络或代理设置。';
    }

    final detail = _firstLine(
      result.stderr.trim().isEmpty ? result.stdout : result.stderr,
    );
    return detail.isEmpty
        ? '$action失败（git 退出码 ${result.exitCode}）。'
        : '$action失败：$detail';
  }

  static String _firstLine(String output) {
    for (final line in output.split(RegExp(r'[\r\n]+'))) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) {
        return trimmed;
      }
    }
    return '';
  }

  /// 远程是 GitHub 的 HTTPS 地址时，返回把安装令牌交给 git 的环境变量。
  ///
  /// 用 `GIT_CONFIG_*` 而不是 `-c http.extraheader=...`：令牌只出现在子进程环境里，
  /// 不进命令行（进程列表、误打的日志都看不到），也不写进 `.git/config`。
  /// 拿不到令牌时返回 null，调用方按原来的系统凭据走。
  Future<Map<String, String>?> _githubAuthEnvironment(String remoteUrl) async {
    final host = _httpsRemoteHost(remoteUrl);
    if (host == null || host != 'github.com') {
      return null;
    }
    final token = await _githubToken();
    if (token == null || token.isEmpty) {
      return null;
    }
    final basic = base64Encode(utf8.encode('x-access-token:$token'));
    return <String, String>{
      'GIT_CONFIG_COUNT': '1',
      'GIT_CONFIG_KEY_0': 'http.https://$host/.extraheader',
      'GIT_CONFIG_VALUE_0': 'Authorization: Basic $basic',
    };
  }

  Future<String?> _githubToken() async {
    final provider = githubTokenProvider;
    if (provider != null) {
      return provider();
    }
    final service = _appTokens ??= GitHubAppTokenService();
    final token = await service.tryToken();
    return token?.token;
  }

  /// 只认 HTTPS 远程：SSH 走公钥，令牌帮不上忙。
  static String? _httpsRemoteHost(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return null;
    }
    final host = uri.host.toLowerCase();
    return host.isEmpty ? null : host;
  }

  /// 认证类失败：值得拿掉令牌、退回系统凭据再试一次。
  static bool _looksLikeAuthFailure(GitProcessResult result) {
    final output = '${result.stdout}\n${result.stderr}'.toLowerCase();
    return output.contains('authentication failed') ||
        output.contains('could not read username') ||
        output.contains('could not read password') ||
        output.contains('invalid username or password') ||
        output.contains('permission denied') ||
        output.contains('terminal prompts disabled') ||
        output.contains('repository not found');
  }

  Future<GitProcessResult> _run(
    List<String> arguments, {
    Duration timeout = const Duration(seconds: 10),
    Map<String, String>? environment,
    void Function(String chunk)? onOutput,
  }) async {
    try {
      return await _runner.run(
        arguments,
        timeout: timeout,
        environment: environment,
        onOutput: onOutput,
      );
    } catch (_) {
      return const GitProcessResult(
        exitCode: -1,
        stdout: '',
        stderr: 'git unavailable',
      );
    }
  }

  static List<GitCommit> parseHistory(String output) {
    final commits = <GitCommit>[];
    for (final rawRecord in output.split(_recordSeparator)) {
      final record = rawRecord
          .replaceFirst(RegExp(r'^[\r\n]+'), '')
          .trimRight();
      if (record.isEmpty) {
        continue;
      }

      final fields = record.split(_fieldSeparator);
      if (fields.length < 8) {
        continue;
      }

      final parentField = fields[5].trim();
      commits.add(
        GitCommit(
          hash: fields[0].trim(),
          shortHash: fields[1].trim(),
          authorName: fields[2].trim(),
          authorEmail: fields[3].trim(),
          authoredAt: DateTime.tryParse(fields[4].trim()),
          parents: parentField.isEmpty
              ? const []
              : parentField.split(RegExp(r'\s+')),
          subject: fields[6].trim(),
          body: fields.sublist(7).join(_fieldSeparator),
        ),
      );
    }
    return commits;
  }

  static List<GitCommitFile> parseCommitFiles(String output) {
    final values = output.split('\u0000');
    final files = <GitCommitFile>[];

    var index = 0;
    while (index < values.length) {
      final status = values[index].trim();
      index++;
      if (status.isEmpty) {
        continue;
      }
      if (index >= values.length) {
        break;
      }

      final code = status[0];
      final firstPath = values[index];
      index++;
      if (firstPath.isEmpty) {
        continue;
      }

      if (code == 'R' || code == 'C') {
        if (index >= values.length) {
          break;
        }
        final newPath = values[index];
        index++;
        files.add(
          GitCommitFile(
            path: newPath,
            state: GitFileState.renamed,
            originalPath: firstPath,
          ),
        );
      } else {
        files.add(
          GitCommitFile(path: firstPath, state: _stateFromCommitStatus(code)),
        );
      }
    }

    return files;
  }

  static GitFileState _stateFromCommitStatus(String code) {
    return switch (code) {
      'A' => GitFileState.added,
      'D' => GitFileState.deleted,
      'R' || 'C' => GitFileState.renamed,
      'T' => GitFileState.typeChanged,
      'U' => GitFileState.conflicted,
      _ => GitFileState.modified,
    };
  }

  static GitStatus parseStatus(String output, String rootPath) {
    var branch = '';
    var detached = false;
    var hasCommits = true;
    String? upstream;
    var ahead = 0;
    var behind = 0;
    final files = <String, GitFileStatus>{};
    final directories = <String>{};

    final records = output.split('\u0000');
    for (var index = 0; index < records.length; index++) {
      final record = records[index];
      if (record.isEmpty) {
        continue;
      }

      if (record.startsWith('# ')) {
        final line = record.substring(2);
        if (line.startsWith('branch.oid ')) {
          hasCommits =
              line.substring('branch.oid '.length).trim() != '(initial)';
        } else if (line.startsWith('branch.head ')) {
          final value = line.substring('branch.head '.length).trim();
          detached = value == '(detached)';
          branch = detached ? 'HEAD' : value;
        } else if (line.startsWith('branch.upstream ')) {
          upstream = line.substring('branch.upstream '.length).trim();
        } else if (line.startsWith('branch.ab ')) {
          final match = RegExp(r'\+(\d+)\s+-(\d+)').firstMatch(line);
          if (match != null) {
            ahead = int.parse(match.group(1)!);
            behind = int.parse(match.group(2)!);
          }
        }
        continue;
      }

      if (record.startsWith('? ')) {
        _addFile(
          files,
          directories,
          record.substring(2),
          GitFileState.untracked,
          indexStatus: '?',
          worktreeStatus: '?',
        );
        continue;
      }

      if (record.startsWith('! ')) {
        continue;
      }

      if (record.startsWith('1 ')) {
        final parts = record.split(' ');
        if (parts.length < 9) {
          continue;
        }
        final xy = parts[1];
        final path = parts.sublist(8).join(' ');
        _addFile(
          files,
          directories,
          path,
          _stateFor(xy),
          indexStatus: _charAt(xy, 0),
          worktreeStatus: _charAt(xy, 1),
        );
        continue;
      }

      if (record.startsWith('2 ')) {
        final parts = record.split(' ');
        if (parts.length < 10) {
          continue;
        }
        final xy = parts[1];
        final path = parts.sublist(9).join(' ');
        String? originalPath;
        if (index + 1 < records.length) {
          originalPath = records[++index];
        }
        _addFile(
          files,
          directories,
          path,
          GitFileState.renamed,
          indexStatus: _charAt(xy, 0),
          worktreeStatus: _charAt(xy, 1),
          originalPath: originalPath,
        );
        continue;
      }

      if (record.startsWith('u ')) {
        final parts = record.split(' ');
        if (parts.length < 11) {
          continue;
        }
        final xy = parts[1];
        final path = parts.sublist(10).join(' ');
        _addFile(
          files,
          directories,
          path,
          GitFileState.conflicted,
          indexStatus: _charAt(xy, 0),
          worktreeStatus: _charAt(xy, 1),
        );
      }
    }

    return GitStatus(
      rootPath: rootPath,
      branch: branch.isEmpty ? 'HEAD' : branch,
      detached: detached,
      hasCommits: hasCommits,
      upstream: upstream,
      ahead: ahead,
      behind: behind,
      files: files,
      changedDirectories: directories,
    );
  }

  static GitFileState _stateFor(String xy) {
    final x = _charAt(xy, 0);
    final y = _charAt(xy, 1);
    if (x == 'U' || y == 'U') {
      return GitFileState.conflicted;
    }
    if (x == 'R' || y == 'R' || x == 'C' || y == 'C') {
      return GitFileState.renamed;
    }
    if (x == 'D' || y == 'D') {
      return GitFileState.deleted;
    }
    if (x == 'A') {
      return GitFileState.added;
    }
    if (x == 'T' || y == 'T') {
      return GitFileState.typeChanged;
    }
    return GitFileState.modified;
  }

  static String _charAt(String value, int index) =>
      index < value.length ? value[index] : '.';

  static void _addFile(
    Map<String, GitFileStatus> files,
    Set<String> directories,
    String path,
    GitFileState state, {
    required String indexStatus,
    required String worktreeStatus,
    String? originalPath,
  }) {
    final normalizedPath = path.replaceAll('\\', '/');
    files[normalizedPath.toLowerCase()] = GitFileStatus(
      path: normalizedPath,
      state: state,
      indexStatus: indexStatus,
      worktreeStatus: worktreeStatus,
      originalPath: originalPath,
    );

    directories.add('');
    var directory = normalizedPath;
    while (true) {
      final separator = directory.lastIndexOf('/');
      if (separator < 0) {
        break;
      }
      directory = directory.substring(0, separator);
      directories.add(directory.toLowerCase());
    }
  }
}

class _CacheEntry {
  const _CacheEntry(this.status, this.time);

  final GitStatus? status;
  final DateTime time;
}
