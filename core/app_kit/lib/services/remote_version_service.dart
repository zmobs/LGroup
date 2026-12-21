import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/app_logger.dart';
import '../models/project_capability.dart';
import '../models/remote_version.dart';
import 'git_status_service.dart';

export '../models/remote_version.dart';

/// 从远端读到的版本信息。
class RemoteVersionInfo {
  const RemoteVersionInfo({
    required this.commit,
    this.branch,
    this.builtAt,
    this.dirty,
  });

  /// 归一化后的 commit（小写、去空白）。
  final String commit;
  final String? branch;
  final DateTime? builtAt;

  /// 构建时工作区是否脏；远端未提供时为 null。
  final bool? dirty;
}

/// 取远端版本失败（网络、状态码、解析、字段缺失）。
class RemoteVersionFetchException implements Exception {
  const RemoteVersionFetchException(this.message, {this.notDeployed = false});

  final String message;

  /// 远端确认不存在版本信息（HTTP 404 / 410），按「未部署」而不是「出错」处理。
  ///
  /// 只有服务端明确回了「这个地址没有内容」才算未部署；DNS 解析失败、断网、
  /// 超时等无法区分「没部署」和「暂时连不上」，仍按失败处理并保留原因。
  final bool notDeployed;

  @override
  String toString() => message;
}

/// commit 短/长 hash 前缀比对。
///
/// 归一化小写后，取较短者作前缀比较；过短（< 6）视为不可靠返回 false。
bool commitMatches(String a, String b) {
  final left = a.trim().toLowerCase();
  final right = b.trim().toLowerCase();
  if (left.isEmpty || right.isEmpty) {
    return false;
  }
  final shorter = left.length <= right.length ? left : right;
  if (shorter.length < 6) {
    return false;
  }
  return left.startsWith(right) || right.startsWith(left);
}

/// 按点路径从已解码的 JSON 取值，支持嵌套对象（如 `build.commit`）。
///
/// 路径为空、任一层不是对象或键缺失时返回 null。单层键（如 `commit`）
/// 等价于 `root[key]`，保持对顶层 `version.json` 的兼容。
Object? lookupJsonField(Map root, String path) {
  final keys = path.split('.');
  if (keys.isEmpty || keys.any((key) => key.isEmpty)) {
    return null;
  }
  Object? current = root;
  for (final key in keys) {
    if (current is! Map || !current.containsKey(key)) {
      return null;
    }
    current = current[key];
  }
  return current;
}

/// 只读地对比「远端部署版本」与「本地代码」。
///
/// 与 [SourceFingerprintService] 同层，不做任何 Git 写操作，也不 fetch；
/// 远端 commit 不在本地仓库时只给出该状态，由工程列表的「获取远端更新」
/// （或外部工具）去取引用。
class RemoteVersionService {
  RemoteVersionService({
    GitProcessRunner? runner,
    http.Client? client,
    this.timeout = const Duration(seconds: 8),
  }) : _runner = runner ?? const SystemGitProcessRunner(),
       _client = client ?? http.Client();

  final GitProcessRunner _runner;
  final http.Client _client;
  final Duration timeout;

  static const String _tag = 'RemoteVersion';

  /// 执行一次对比：取本地 HEAD → 拉远端版本 → 比对。
  Future<VersionCheck> check(String projectPath, RemoteVersion source) async {
    try {
      final head = await _run([
        '-C',
        projectPath,
        'rev-parse',
        '--verify',
        'HEAD',
      ]);
      if (!head.succeeded || head.stdout.trim().isEmpty) {
        return VersionCheck.failure('当前工程不是 Git 仓库或还没有提交，无法对比。');
      }
      final localCommit = head.stdout.trim();

      final statusResult = await _run([
        '-C',
        projectPath,
        'status',
        '--porcelain',
        '--untracked-files=no',
      ]);
      final localDirty =
          statusResult.succeeded && statusResult.stdout.trim().isNotEmpty;

      final remote = await fetchRemote(source);

      final equal = commitMatches(localCommit, remote.commit);
      var remoteOnly = 0;
      var localOnly = 0;
      var remoteResolvable = false;
      if (!equal) {
        final catFile = await _run([
          '-C',
          projectPath,
          'cat-file',
          '-e',
          '${remote.commit}^{commit}',
        ]);
        remoteResolvable = catFile.succeeded;
        if (remoteResolvable) {
          final counts = await _run([
            '-C',
            projectPath,
            'rev-list',
            '--left-right',
            '--count',
            '${remote.commit}...HEAD',
          ]);
          final parsed = _parseCounts(counts.stdout);
          if (counts.succeeded && parsed != null) {
            remoteOnly = parsed.$1;
            localOnly = parsed.$2;
          } else {
            // 计数读取失败：保守标为不可解析，降级到 remoteNotInLocal 提示。
            remoteResolvable = false;
          }
        }
      }

      final status = resolveVersionStatus(
        commitsEqual: equal,
        remoteResolvable: remoteResolvable,
        remoteOnly: remoteOnly,
        localOnly: localOnly,
      );
      AppLogger.instance.debug(
        _tag,
        '对比 ${source.url} → ${status.name}（remote $remoteOnly / local $localOnly）',
      );
      return VersionCheck.success(
        status: status,
        remoteCommit: remote.commit,
        localCommit: localCommit,
        remoteOnly: remoteOnly,
        localOnly: localOnly,
        localDirty: localDirty,
        remoteDirty: remote.dirty,
        branch: remote.branch,
        builtAt: remote.builtAt,
      );
    } on RemoteVersionFetchException catch (error) {
      return VersionCheck.failure(
        error.message,
        notDeployed: error.notDeployed,
      );
    } on Object catch (error) {
      AppLogger.instance.error(_tag, '版本对比失败：${source.url}', error: error);
      return VersionCheck.failure('版本对比失败：$error');
    }
  }

  /// GET 远端地址并解析版本字段；失败抛 [RemoteVersionFetchException]。
  Future<RemoteVersionInfo> fetchRemote(RemoteVersion source) async {
    final uri = Uri.tryParse(source.url);
    if (uri == null) {
      throw const RemoteVersionFetchException('远端地址无法解析。');
    }
    final headers = <String, String>{
      'accept': 'application/json',
      'user-agent': 'DoBuilder/1.0',
      ...source.headers,
    };
    http.Response response;
    try {
      response = await _client.get(uri, headers: headers).timeout(timeout);
    } on TimeoutException {
      throw RemoteVersionFetchException(
        '获取远端版本超时（${timeout.inSeconds}s），请检查网络与地址。',
      );
    } on SocketException catch (error) {
      throw RemoteVersionFetchException('无法连接远端：${error.message}');
    } on http.ClientException catch (error) {
      throw RemoteVersionFetchException('无法连接远端：${error.message}');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      // 404 / 410 代表服务端明确表示「这里没有版本信息」，按未部署处理。
      final notDeployed =
          response.statusCode == 404 || response.statusCode == 410;
      throw RemoteVersionFetchException(
        notDeployed
            ? '远端没有版本信息（HTTP ${response.statusCode}），可能尚未部署：${source.url}'
            : '远端返回 HTTP ${response.statusCode}（${source.url}）',
        notDeployed: notDeployed,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
    } on FormatException {
      throw const RemoteVersionFetchException('远端版本不是合法的 JSON。');
    }
    if (decoded is! Map) {
      throw const RemoteVersionFetchException('远端版本返回的不是 JSON 对象。');
    }
    // 绑定为具名 Map 局部：闭包内引用局部变量会丢失上面的 `is! Map` 提升，
    // 直接用 decoded 会被当作 Object? 而报类型错。
    final Map body = decoded;

    final rawCommit = lookupJsonField(body, source.commitField);
    final commit = rawCommit is String ? rawCommit.trim().toLowerCase() : '';
    if (commit.isEmpty) {
      throw RemoteVersionFetchException('远端版本缺少「${source.commitField}」字段，或为空。');
    }
    // 附带字段优先与 commit 同层取值（如 commitField=build.commit 时读
    // build.dirty），取不到再回落到顶层键——既支持 InputStoryServer 的
    // `{ build: { commit, dirty, ... } }` 结构，也兼容顶层 version.json。
    final lastDot = source.commitField.lastIndexOf('.');
    final prefix = lastDot < 0
        ? ''
        : source.commitField.substring(0, lastDot + 1);
    Object? sibling(String name) {
      if (prefix.isNotEmpty) {
        final nested = lookupJsonField(body, '$prefix$name');
        if (nested != null) {
          return nested;
        }
      }
      return body[name];
    }

    final rawBranch = sibling('branch');
    final rawBuiltAt = sibling('builtAt');
    final rawDirty = sibling('dirty');
    return RemoteVersionInfo(
      commit: commit,
      branch: rawBranch is String && rawBranch.trim().isNotEmpty
          ? rawBranch.trim()
          : null,
      builtAt: rawBuiltAt is String ? DateTime.tryParse(rawBuiltAt) : null,
      dirty: rawDirty is bool ? rawDirty : null,
    );
  }

  Future<GitProcessResult> _run(List<String> arguments) async {
    try {
      return await _runner.run(arguments);
    } on ProcessException catch (error) {
      throw RemoteVersionFetchException('无法执行 git：${error.message}');
    }
  }

  /// 解析 `git rev-list --left-right --count` 输出的两个计数。
  static (int, int)? _parseCounts(String output) {
    final match = RegExp(r'(-?\d+)\s+(-?\d+)').firstMatch(output.trim());
    if (match == null) {
      return null;
    }
    final left = int.tryParse(match.group(1) ?? '');
    final right = int.tryParse(match.group(2) ?? '');
    if (left == null || right == null) {
      return null;
    }
    return (left, right);
  }
}
