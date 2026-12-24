import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_invoke_spec.dart';
import 'managed_app.dart';

/// 启动一次应用进程；测试可注入替身，避免真的打开 GUI。
typedef AppProcessLauncher = Future<void> Function(
  String executable,
  List<String> arguments,
);

/// 一次受控启动的结果。
class AppOpenResult {
  const AppOpenResult({required this.ok, required this.message});

  final bool ok;
  final String message;
}

/// 应用目录的查询、检测与受控启动。
///
/// 这里只做「读目录 + 看本机 + 启动」三件事，不碰安装包归档与 UI；
/// 因此可以被 Flutter 宿主与无头 agent 共用。
abstract final class AppCatalog {
  /// 当前设备平台键；不在 Windows / macOS / Linux 上时返回 null。
  static String? get platformKey {
    if (Platform.isWindows) {
      return AppPlatforms.win64;
    }
    if (Platform.isMacOS) {
      return AppPlatforms.mac64;
    }
    if (Platform.isLinux) {
      return AppPlatforms.linux64;
    }
    return null;
  }

  static ManagedApp? findApp(Iterable<ManagedApp> apps, String appId) {
    final id = appId.trim();
    if (id.isEmpty) {
      return null;
    }
    for (final app in apps) {
      if (app.id == id) {
        return app;
      }
    }
    return null;
  }

  /// 给定应用集合声明的平台并集；空集合表示没有可用的平台声明。
  static Set<String> supportedPlatforms(Iterable<ManagedApp> selected) {
    return <String>{for (final app in selected) ...app.supportedPlatforms};
  }

  static AppInvokeSpec? findSpec(Iterable<ManagedApp> apps, String specId) {
    final id = specId.trim();
    if (id.isEmpty) {
      return null;
    }
    for (final app in apps) {
      final spec = app.invokeSpec(id);
      if (spec != null) {
        return spec;
      }
    }
    return null;
  }

  /// 当前平台允许 `app.open` 启动的应用；未声明 launchable 的应用不出现。
  static List<ManagedApp> launchableApps(
    Iterable<ManagedApp> apps, {
    String? platform,
  }) {
    final key = platform ?? platformKey;
    if (key == null) {
      return const <ManagedApp>[];
    }
    return <ManagedApp>[
      for (final app in apps)
        if (app.launchable && app.specFor(key) != null) app,
    ];
  }

  /// 按「手动指定路径 → 定义里的路径 → PATH」探测是否已安装。
  ///
  /// 口径必须与 [resolveExecutable] 一致：调用能跑起来的应用，检测就得算已安装。
  /// 否则 npm/nvm、非默认 Homebrew 前缀这类只出现在 PATH 里的安装会被误报未安装。
  /// 未适配当前平台时返回 unsupported。
  static Future<AppInstallStatus> detect(
    ManagedApp app, {
    String? platform,
    String? configuredPath,
  }) async {
    final key = platform ?? platformKey;
    final spec = key == null ? null : app.specFor(key);
    if (spec == null) {
      return const AppInstallStatus(installed: false, unsupported: true);
    }
    final explicit = (configuredPath ?? '').trim();
    if (explicit.isNotEmpty) {
      final path = _expandPath(explicit);
      if (path.isNotEmpty &&
          (File(path).existsSync() || Directory(path).existsSync())) {
        return AppInstallStatus(installed: true, location: path);
      }
    }
    for (final raw in spec.detectPaths) {
      final path = _expandPath(raw);
      if (path.isEmpty) {
        continue;
      }
      if (File(path).existsSync() || Directory(path).existsSync()) {
        return AppInstallStatus(installed: true, location: path);
      }
    }
    if (app.pathCommand.isNotEmpty) {
      final found = await _fromPath(app.pathCommand);
      if (found != null && found.isNotEmpty) {
        return AppInstallStatus(installed: true, location: found);
      }
    }
    return const AppInstallStatus(installed: false);
  }

  /// 解析可直接启动的可执行文件：手动路径 → 定义里的安装位置 → PATH。
  ///
  /// 这是全项目唯一的第三方应用定位入口，远程协助等页面都复用它，避免各处
  /// 各自维护一份「常见安装路径」。
  static Future<String?> resolveExecutable(
    ManagedApp app, {
    String? configuredPath,
    String? platform,
  }) async {
    final explicit = (configuredPath ?? '').trim();
    if (explicit.isNotEmpty) {
      final resolved = await _executableAt(explicit, app.name);
      if (resolved != null) {
        return resolved;
      }
    }
    final key = platform ?? platformKey;
    final spec = key == null ? null : app.specFor(key);
    for (final raw in spec?.detectPaths ?? const <String>[]) {
      final path = _expandPath(raw);
      if (path.isEmpty) {
        continue;
      }
      final resolved = await _executableAt(path, app.name);
      if (resolved != null) {
        return resolved;
      }
    }
    if (app.pathCommand.isNotEmpty) {
      return _fromPath(app.pathCommand);
    }
    return null;
  }

  /// 启动一个已声明 `launchable` 的应用；只接受应用 id，不接受路径或命令。
  ///
  /// 执行方式由平台决定：macOS 优先 `open -a`（.app 目录），Windows 直接启动
  /// 可执行文件；不经过 shell。失败返回规范结果，不抛异常给能力层。
  static Future<AppOpenResult> open(
    ManagedApp app, {
    String? platform,
    AppProcessLauncher? launcher,
  }) async {
    if (!app.launchable) {
      return const AppOpenResult(ok: false, message: '这个应用没有开放启动动作');
    }
    final key = platform ?? platformKey;
    final spec = key == null ? null : app.specFor(key);
    if (spec == null) {
      return AppOpenResult(ok: false, message: '${app.name} 不支持当前系统');
    }
    final target = await _launchTarget(app, spec);
    if (target == null) {
      return AppOpenResult(ok: false, message: '本机未找到 ${app.name}，请先安装后再试');
    }
    try {
      final start = launcher ?? _defaultLauncher;
      if (key == AppPlatforms.mac64) {
        final isBundle =
            target.toLowerCase().endsWith('.app') ||
            Directory(target).existsSync();
        await start(
          'open',
          isBundle ? <String>['-a', target] : <String>[target],
        );
      } else {
        await start(target, const <String>[]);
      }
      return AppOpenResult(ok: true, message: '已启动 ${app.name}');
    } catch (error) {
      return AppOpenResult(ok: false, message: '启动 ${app.name} 失败：$error');
    }
  }

  static Future<String?> _launchTarget(
    ManagedApp app,
    AppPlatformSpec spec,
  ) async {
    for (final raw in spec.detectPaths) {
      final path = _expandPath(raw);
      if (path.isEmpty) {
        continue;
      }
      if (File(path).existsSync() || Directory(path).existsSync()) {
        return path;
      }
    }
    if (app.pathCommand.isNotEmpty) {
      return _fromPath(app.pathCommand);
    }
    return null;
  }

  static Future<void> _defaultLauncher(
    String executable,
    List<String> arguments,
  ) async {
    await Process.start(executable, arguments, mode: ProcessStartMode.detached);
  }

  /// 把「文件 / macOS `.app` 目录」统一解析成可执行文件路径。
  static Future<String?> _executableAt(String path, String appName) async {
    if (File(path).existsSync()) {
      return path;
    }
    if (!path.toLowerCase().endsWith('.app') || !Directory(path).existsSync()) {
      return null;
    }
    final macOsDir = Directory(p.join(path, 'Contents', 'MacOS'));
    if (!macOsDir.existsSync()) {
      return null;
    }
    final files = macOsDir.listSync().whereType<File>().toList();
    for (final candidate in <String>[appName, appName.toLowerCase()]) {
      for (final file in files) {
        if (p.basename(file.path) == candidate) {
          return file.path;
        }
      }
    }
    for (final file in files) {
      if (!file.path.endsWith('.dylib')) {
        return file.path;
      }
    }
    return null;
  }

  static Future<String?> _fromPath(String command) async {
    try {
      final locator = Platform.isWindows ? 'where' : 'which';
      // Windows 上 CLI 工具常常只有 .cmd shim（npm 全局包），查 .exe 会漏；
      // 先查原命令名，命中后再按 PATHEXT 补一轮 .exe 兜底。
      final queries = Platform.isWindows
          ? <String>[command, '$command.exe']
          : <String>[command];
      for (final query in queries) {
        final result = await Process.run(locator, <String>[
          query,
        ]).timeout(const Duration(seconds: 5));
        if (result.exitCode != 0) {
          continue;
        }
        for (final line in const LineSplitter().convert('${result.stdout}')) {
          final value = line.trim();
          if (value.isEmpty || !File(value).existsSync()) {
            continue;
          }
          // .ps1 不能被 CreateProcess 直接执行，跳过避免拿到不可启动的 shim。
          if (value.toLowerCase().endsWith('.ps1')) {
            continue;
          }
          return value;
        }
      }
    } catch (_) {
      // PATH 查找失败按未安装处理，由调用方给出明确提示。
    }
    return null;
  }

  /// 展开 `%VAR%` 与 `~`；扩展不了的变量保留原样（随后探测自然失败）。
  static String _expandPath(String raw) {
    var value = raw.trim();
    if (value.isEmpty) {
      return '';
    }
    if (value == '~' || value.startsWith('~/') || value.startsWith(r'~\')) {
      final home = _env('HOME') ?? _env('USERPROFILE') ?? '';
      if (home.isNotEmpty) {
        value = '$home${value.substring(1)}';
      }
    }
    return value.replaceAllMapped(RegExp(r'%([^%]+)%'), (match) {
      final name = match.group(1) ?? '';
      return _env(name) ?? match.group(0)!;
    });
  }

  static String? _env(String name) {
    final env = Platform.environment;
    if (env.containsKey(name)) {
      return env[name];
    }
    final lower = name.toLowerCase();
    for (final entry in env.entries) {
      if (entry.key.toLowerCase() == lower) {
        return entry.value;
      }
    }
    return null;
  }
}
