/// 一键安装命令生成（纯函数，无 Flutter 依赖）。
///
/// 命令里的配对码只作为引导凭据：目标机器执行命令后会向服务端换取下载票据、
/// 校验并解压构建产物、调用包内安装脚本、写入配对凭据并启动常驻服务。
library;

/// 支持一键安装的平台（与构建产物白名单一致）。
const Set<String> kInstallCommandPlatforms = <String>{
  'linux',
  'macos',
  'windows',
};

String _singleQuoteSh(String value) => "'${value.replaceAll("'", r"'\''")}'";

String _singleQuotePs(String value) => "'${value.replaceAll("'", "''")}'";

/// 生成目标平台的一键安装命令；平台不支持或参数缺失时返回空串。
///
/// - Linux / macOS：`curl ... install.sh | bash -s -- --server ... --code ...`
/// - Windows：PowerShell 拉取 `install.ps1` 并以脚本块执行。
///
/// [arch] 为实例记录的预期产物架构；传入时脚本会校验本机架构是否一致。
String buildInstallCommand({
  required String serverUrl,
  required String platform,
  required String code,
  String arch = '',
}) {
  final server = serverUrl.trim().replaceFirst(RegExp(r'/+$'), '');
  final normalizedCode = code.trim();
  final normalizedPlatform = platform.trim();
  final normalizedArch = arch.trim();
  if (server.isEmpty ||
      normalizedCode.isEmpty ||
      !kInstallCommandPlatforms.contains(normalizedPlatform)) {
    return '';
  }
  final scriptUrl = '$server/api/artifacts/install.sh';
  if (normalizedPlatform == 'windows') {
    final archArg = normalizedArch.isEmpty
        ? ''
        : " -Arch ${_singleQuotePs(normalizedArch)}";
    final psUrl = '$server/api/artifacts/install.ps1';
    return 'powershell -NoProfile -ExecutionPolicy Bypass -Command '
        '"& ([scriptblock]::Create((irm ${_singleQuotePs(psUrl)}))) '
        "-Server ${_singleQuotePs(server)} "
        "-Code ${_singleQuotePs(normalizedCode)} "
        "-Platform ${_singleQuotePs(normalizedPlatform)}$archArg\"";
  }
  final archArg = normalizedArch.isEmpty
      ? ''
      : ' --arch ${_singleQuoteSh(normalizedArch)}';
  return 'curl -fsSL ${_singleQuoteSh(scriptUrl)} | bash -s -- '
      '--server ${_singleQuoteSh(server)} '
      '--code ${_singleQuoteSh(normalizedCode)} '
      '--platform ${_singleQuoteSh(normalizedPlatform)}$archArg';
}

/// 生成短链邀请命令：主终端生成一次性 `/j/<code>` 短链后，目标机器手敲执行。
///
/// 脚本会自报主机名 / 系统 / 架构，等待主终端确认（或自动通过），再复用
/// [buildInstallCommand] 背后的同一套安装链路；[wget] 为 true 时给没有 curl
/// 的 Debian 机器用。
String buildJoinCommand({
  required String serverUrl,
  required String code,
  bool wget = false,
}) {
  final server = serverUrl.trim().replaceFirst(RegExp(r'/+$'), '');
  final normalizedCode = code.trim();
  if (server.isEmpty || normalizedCode.isEmpty) {
    return '';
  }
  final url = '$server/j/$normalizedCode';
  return wget
      ? 'wget -qO- ${_singleQuoteSh(url)} | sh'
      : 'curl -fsSL ${_singleQuoteSh(url)} | sh';
}
