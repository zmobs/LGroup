import 'dart:io';

/// 读取本地仓库当前的 HEAD 提交号，作为「最新产物」的退路。
///
/// 生产部署的产物索引为空时（例如只用了 GitHub Release、没配 R2 分发），
/// 主终端当前代码就是下一次构建分身的来源；用它兜底比直接报「无产物」有用。
/// 读不到（不在仓库、没装 git、HEAD 异常）返回 null，不抛错。
Future<String?> resolveGitHead({
  String? directory,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final explicit = (directory ?? '').trim();
  final workDir = explicit.isEmpty ? Directory.current.path : explicit;
  try {
    final result = await Process.run('git', <String>[
      '-C',
      workDir,
      'rev-parse',
      'HEAD',
    ]).timeout(timeout);
    if (result.exitCode != 0) {
      return null;
    }
    final sha = '${result.stdout}'.trim().toLowerCase();
    return RegExp(r'^[0-9a-f]{7,40}$').hasMatch(sha) ? sha : null;
  } on Object {
    return null;
  }
}
