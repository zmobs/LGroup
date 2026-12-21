import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import 'git_status_service.dart';

class SourceFingerprintException implements Exception {
  const SourceFingerprintException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一次采样得到的源码 Git 指纹。
class SourceFingerprint {
  const SourceFingerprint({
    required this.value,
    required this.treeHash,
    required this.headCommit,
    required this.hasWorkingChanges,
    required this.sampledAt,
  });

  /// 稳定的比对值：内容树 + 工作区状态 + 未提交 diff + 未跟踪文件摘要的
  /// SHA-256。
  final String value;

  /// 当前 HEAD 指向的 tree（`HEAD^{tree}`）。
  ///
  /// 用 tree 而不是 commit 参与指纹：只改提交信息、重新提交同一份内容时
  /// 产物不需要重建。
  final String treeHash;

  /// 当前 HEAD 的短 hash，用于界面展示。
  final String headCommit;

  /// 工作区是否有未提交改动（含未跟踪文件）。
  final bool hasWorkingChanges;

  final DateTime sampledAt;

  String get changeLabel => hasWorkingChanges ? '有未提交改动' : '工作区干净';

  @override
  String toString() => '$headCommit · $changeLabel · ${value.substring(0, 8)}';
}

/// 读取外部源码目录的 Git 指纹，供打包前判断源码是否变化。
///
/// 指纹由四部分组成：
/// 1. `HEAD^{tree}` —— 已提交的内容树（不是 commit hash，提交信息变化不失效）；
/// 2. `git status --porcelain` —— 新增 / 删除 / 重命名的路径；
/// 3. `git diff HEAD` —— 已跟踪文件的未提交内容变化；
/// 4. 未跟踪文件摘要 —— 路径 + 大小 + 内容哈希（大文件退化为大小 + mtime）。
///
/// 四者拼接后取 SHA-256。算法变化时提升 [fingerprintVersion]，旧的本机记录
/// 会因版本不一致被判为「需要重新构建一次」，避免旧指纹偶然命中。
class SourceFingerprintService {
  SourceFingerprintService({GitProcessRunner? runner, this.diffLimit = 500000})
    : _runner = runner ?? const SystemGitProcessRunner();

  /// 指纹算法版本；参与状态比对，升级后旧基线自动失效一次。
  static const int fingerprintVersion = 2;

  /// 单个未跟踪文件参与内容哈希的最大字节数；超过只记大小 + mtime。
  static const int maxUntrackedFileBytes = 256 * 1024;

  /// 单次采样里未跟踪文件内容的哈希预算，避免仓库里混入大文件时拖慢刷新。
  static const int untrackedByteBudget = 2 * 1024 * 1024;

  /// 单次采样最多统计多少个未跟踪文件。
  static const int maxUntrackedFiles = 500;

  final GitProcessRunner _runner;
  final int diffLimit;

  static const String _tag = 'SourceFingerprint';

  /// [excludePrefixes] 用来排除构建产物目录（如 `dist/`）：未跟踪文件里
  /// 混着每次构建都会改写的产物，把它们算进指纹会让「刚构建完」立刻又变
  /// 成过期。
  Future<SourceFingerprint> read(
    String sourceDirectory, {
    List<String> excludePrefixes = const [],
  }) async {
    final directory = Directory(sourceDirectory);
    if (!await directory.exists()) {
      throw SourceFingerprintException('源码目录不存在：$sourceDirectory');
    }

    final headResult = await _run(sourceDirectory, const [
      'rev-parse',
      'HEAD',
      'HEAD^{tree}',
    ]);
    final headLines = headResult.succeeded
        ? headResult.stdout
              .split('\n')
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty)
              .toList(growable: false)
        : const <String>[];
    final commit = headLines.isNotEmpty ? headLines.first : 'no-commits';
    final tree = headLines.length > 1 ? headLines[1] : commit;
    final shortHead = commit.length > 8 ? commit.substring(0, 8) : commit;

    final statusResult = await _run(sourceDirectory, const [
      'status',
      '--porcelain=v1',
      '-z',
      '--untracked-files=normal',
    ]);
    if (!statusResult.succeeded) {
      throw SourceFingerprintException(
        '读取 Git 状态失败：${_messageOf(statusResult)}',
      );
    }
    final hasWorkingChanges = statusResult.stdout.isNotEmpty;

    final diffResult = await _run(sourceDirectory, const [
      'diff',
      '--no-color',
      '--no-ext-diff',
      'HEAD',
    ]);
    final rawDiff = diffResult.succeeded ? diffResult.stdout : '';
    final truncated = rawDiff.length > diffLimit;
    if (truncated) {
      AppLogger.instance.warn(
        _tag,
        '未提交 diff 超过 $diffLimit 字符，指纹只覆盖前半段：$sourceDirectory',
      );
    }
    final diff = truncated ? rawDiff.substring(0, diffLimit) : rawDiff;

    final untracked = await _untrackedSignature(
      sourceDirectory,
      excludePrefixes,
    );

    final payload = <int>[
      ...utf8.encode(tree),
      ...utf8.encode('\u001f'),
      ...utf8.encode(statusResult.stdout),
      ...utf8.encode('\u001f'),
      ...utf8.encode(diff),
      ...utf8.encode('\u001f'),
      ...utf8.encode(untracked),
    ];
    final value = sha256.convert(payload).toString();

    AppLogger.instance.debug(
      _tag,
      '采样 $sourceDirectory → $shortHead · ${hasWorkingChanges ? 'dirty' : 'clean'}',
    );
    return SourceFingerprint(
      value: value,
      treeHash: tree,
      headCommit: shortHead,
      hasWorkingChanges: hasWorkingChanges,
      sampledAt: DateTime.now(),
    );
  }

  /// 未跟踪文件的稳定摘要：路径 + 大小 + 内容哈希（或 mtime 兜底）。
  ///
  /// 只覆盖 `git ls-files --others --exclude-standard` 的结果，已被 .gitignore
  /// 忽略的构建缓存不会参与；构建产物目录再由调用方通过 [excludePrefixes] 排除。
  Future<String> _untrackedSignature(
    String directory,
    List<String> excludePrefixes,
  ) async {
    final listing = await _run(directory, const [
      'ls-files',
      '--others',
      '--exclude-standard',
      '-z',
    ]);
    if (!listing.succeeded || listing.stdout.isEmpty) {
      return '';
    }
    final paths =
        listing.stdout.split('\u0000').where((path) => path.isNotEmpty).toList()
          ..sort();
    final buffer = StringBuffer();
    var budget = untrackedByteBudget;
    var collected = 0;
    for (final relative in paths) {
      if (collected >= maxUntrackedFiles) {
        AppLogger.instance.warn(
          _tag,
          '未跟踪文件超过 $maxUntrackedFiles 个，指纹只覆盖前 $maxUntrackedFiles 个：$directory',
        );
        break;
      }
      final absolute = p.normalize(p.join(directory, relative));
      if (_isExcluded(absolute, excludePrefixes)) {
        continue;
      }
      final file = File(absolute);
      final FileStat stat;
      try {
        stat = await file.stat();
      } on Object {
        continue;
      }
      if (stat.type != FileSystemEntityType.file) {
        continue;
      }
      collected++;
      buffer
        ..write(relative)
        ..write('\u0000')
        ..write(stat.size)
        ..write('\u0000');
      if (stat.size <= maxUntrackedFileBytes && budget >= stat.size) {
        try {
          final bytes = await file.readAsBytes();
          budget -= bytes.length;
          buffer.write(sha256.convert(bytes).toString());
        } on Object {
          buffer.write('unreadable');
        }
      } else {
        // 大文件或超预算：改内容通常会改 mtime，用大小 + 修改时间兜底。
        buffer.write('mtime:${stat.modified.millisecondsSinceEpoch}');
      }
      buffer.write('\u001e');
    }
    return buffer.toString();
  }

  bool _isExcluded(String absolute, List<String> prefixes) {
    if (prefixes.isEmpty) {
      return false;
    }
    String fold(String value) =>
        Platform.isWindows ? value.toLowerCase() : value;
    final target = fold(p.normalize(absolute));
    for (final prefix in prefixes) {
      final normalized = fold(p.normalize(prefix));
      if (target == normalized ||
          target.startsWith('$normalized${p.separator}')) {
        return true;
      }
    }
    return false;
  }

  Future<GitProcessResult> _run(
    String directory,
    List<String> arguments,
  ) async {
    try {
      return await _runner.run(arguments, workingDirectory: directory);
    } on ProcessException catch (error) {
      throw SourceFingerprintException('无法执行 git：${error.message}');
    }
  }

  String _messageOf(GitProcessResult result) {
    final stderr = result.stderr.trim();
    final stdout = result.stdout.trim();
    final detail = stderr.isNotEmpty ? stderr : stdout;
    return detail.isEmpty ? '退出码 ${result.exitCode}' : detail;
  }
}
