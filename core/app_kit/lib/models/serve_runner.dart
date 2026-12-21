/// 工程内置运行器：把「怎么起一个开发服务器 / 桌面程序」从各工程手写的脚本
/// 里收回来，由 DoBuilder 统一检测工具链、构造命令、等待就绪。
///
/// 只描述命令形状，不持有进程；进程生命周期仍由
/// `ProjectCapabilityService` 负责（与内置静态服务器同一模式）。
///
/// 声明方式：capabilities.json 里 `serve` / `run` 能力的 `runner` 字段，
/// 与 `script` 互斥（同时出现时运行器优先，清单校验会记一条警告）。
library;

import 'dart:convert';

/// 一个内置运行器的静态描述。
class ServeRunnerSpec {
  const ServeRunnerSpec({
    required this.id,
    required this.label,
    required this.commandTemplate,
    this.detectCommands = const [],
    this.detectHint = '',
    this.requiresPort = false,
    this.directExec = false,
  });

  /// 清单里 `runner` 的取值（小写，如 `flutter-web`）。
  final String id;

  /// 面板与日志里显示的名字。
  final String label;

  /// 用来检测工具链的命令，按顺序尝试，任一成功即视为可用。
  final List<List<String>> detectCommands;

  /// 检测失败时的安装指引，直接拼进错误信息。
  final String detectHint;

  /// 启动命令模板；占位符 `{port}` `{artifact}`。
  ///
  /// 只含 `{artifact}` 的模板要求能力声明了 `artifacts`（如 `java -jar`）。
  final String commandTemplate;

  /// 是否需要端口。需要时清单可固定端口，留空则自动分配。
  final bool requiresPort;

  /// 直接以命令本身作为可执行文件启动（不经过 shell）。
  ///
  /// 用于 Windows 桌面程序的产物 exe：走 shell 会让参数与引号多绕一层。
  final bool directExec;

  /// 按 id 查运行器；未知 id 返回 null。
  static ServeRunnerSpec? find(String id) =>
      kServeRunnerSpecs[id.trim().toLowerCase()];

  /// 声明过 `runner` 的能力是否合法：运行器必须存在。
  static bool isKnown(String id) => find(id) != null;
}

/// 内置运行器表。新增类型只需在这里加一项，清单与 UI 自动跟随。
const Map<String, ServeRunnerSpec> kServeRunnerSpecs = {
  'flutter-web': ServeRunnerSpec(
    id: 'flutter-web',
    label: 'Flutter Web 开发服务器',
    detectCommands: [
      ['flutter', '--version'],
    ],
    detectHint: '没有找到 Flutter：请把 flutter 加入 PATH（或先运行一次 flutter doctor）后重试。',
    commandTemplate:
        'flutter run -d web-server --web-hostname 127.0.0.1 --web-port {port}',
    requiresPort: true,
  ),
  'go': ServeRunnerSpec(
    id: 'go',
    label: 'Go 服务',
    detectCommands: [
      ['go', 'version'],
    ],
    detectHint: '没有找到 Go：请安装 Go 并把 bin 目录加入 PATH 后重试。',
    commandTemplate: 'go run .',
    requiresPort: true,
  ),
  'java': ServeRunnerSpec(
    id: 'java',
    label: 'Java 服务',
    detectCommands: [
      ['java', '-version'],
    ],
    detectHint: '没有找到 Java：请安装 JDK 并把 bin 目录加入 PATH 后重试。',
    commandTemplate: 'java -jar {artifact}',
    requiresPort: true,
  ),
  'flutter-windows': ServeRunnerSpec(
    id: 'flutter-windows',
    label: 'Flutter Windows 程序',
    commandTemplate: '{artifact}',
    directExec: true,
  ),
};

/// 展开启动命令模板。
///
/// `{port}` 为空时替换成空串（命令里不应残留占位符）；`{artifact}` 会加双引号
/// 以容纳含空格的路径，缺产物时直接抛错，避免启动一个错误的命令。
String expandRunnerCommand(String template, {int? port, String artifact = ''}) {
  var command = template.trim();
  if (command.contains('{artifact}')) {
    if (artifact.trim().isEmpty) {
      throw StateError('运行器需要产物路径（{artifact}），但没有找到可用的构建产物');
    }
    command = command.replaceAll('{artifact}', '"${artifact.trim()}"');
  }
  command = command.replaceAll('{port}', port == null ? '' : '$port');
  return command.trim();
}

/// Windows `netstat -ano` 输出里监听 `port` 的进程号；找不到返回 null。
///
/// 只认 `LISTENING` 的 TCP 行，避免把已建立的连接当成占用者。
int? tcpListenerPid(String netstatOutput, int port) {
  final suffix = ':$port';
  for (final line in const LineSplitter().convert(netstatOutput)) {
    final fields = line.trim().split(RegExp(r'\s+'));
    if (fields.length < 5) {
      continue;
    }
    if (!fields.first.toUpperCase().startsWith('TCP')) {
      continue;
    }
    if (!fields[1].endsWith(suffix)) {
      continue;
    }
    if (fields[3].toUpperCase() != 'LISTENING') {
      continue;
    }
    final pid = int.tryParse(fields[4]);
    if (pid != null && pid > 0) {
      return pid;
    }
  }
  return null;
}

/// macOS / Linux `lsof -nP -iTCP:<port> -sTCP:LISTEN -t` 输出里的进程号。
int? lsofListenerPid(String lsofOutput) {
  for (final line in const LineSplitter().convert(lsofOutput)) {
    final pid = int.tryParse(line.trim());
    if (pid != null && pid > 0) {
      return pid;
    }
  }
  return null;
}

/// 运行器实际要打开的地址。
///
/// 清单写了 `url` 就用它；自动分配端口时把端口改成实际值；两者都没有时
/// 按 `http://127.0.0.1:<port>` 兜底。
String resolveRunnerUrl(String configured, int? port) {
  final raw = configured.trim();
  final uri = raw.isEmpty ? null : Uri.tryParse(raw);
  if (uri == null || uri.host.isEmpty) {
    return port == null ? '' : 'http://127.0.0.1:$port';
  }
  if (port == null || uri.port == port) {
    return raw;
  }
  return uri.replace(port: port).toString();
}

/// 健康检查地址：绝对 URL 直接用，`/healthz` 这类相对路径按服务地址解析。
String resolveHealthUrl(String baseUrl, String health) {
  final raw = health.trim();
  if (raw.isEmpty) {
    return '';
  }
  final parsed = Uri.tryParse(raw);
  if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
    return raw;
  }
  final base = Uri.tryParse(baseUrl.trim());
  if (base == null || base.host.isEmpty) {
    return '';
  }
  return base.resolve(raw).toString();
}
