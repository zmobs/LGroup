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
      for (final path in _expandDetectCandidates(raw)) {
        if (File(path).existsSync() || Directory(path).existsSync()) {
          return AppInstallStatus(installed: true, location: path);
        }
      }
    }
    if (app.pathCommand.isNotEmpty) {
      final found = await _fromPath(app.pathCommand);
      if (found != null && found.isNotEmpty) {
        return AppInstallStatus(installed: true, location: found);
      }
    }
    final registered = await _fromWindowsRegistry(app, spec);
    if (registered != null) {
      return AppInstallStatus(installed: true, location: registered);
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
    bool forInvoke = false,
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
    final cliPaths = spec?.cliPaths ?? const <String>[];
    // 受控调用只接受命令行入口：声明了 cliPaths 或内置智能体 CLI 时不再回落到
    // detectPaths，否则 GUI 与 CLI 共存的应用（如 WorkBuddy）会拉起桌面端并误报成功。
    // 旧目录缓存可能没有 cliPaths，但 bundledAgentPaths 仍在，也要走这条分支。
    if (forInvoke &&
        (cliPaths.isNotEmpty || app.bundledAgentPaths.isNotEmpty)) {
      for (final raw in cliPaths) {
        for (final path in _expandDetectCandidates(raw)) {
          final resolved = await _executableAt(path, app.name);
          if (resolved != null) {
            return resolved;
          }
        }
      }
      if (app.pathCommand.isNotEmpty) {
        final found = await _fromPath(app.pathCommand);
        if (found != null) {
          return found;
        }
      }
      final bundled = await _resolveBundledInvokePath(app, spec);
      if (bundled != null) {
        return bundled;
      }
      return null;
    }
    for (final raw in spec?.detectPaths ?? const <String>[]) {
      for (final path in _expandDetectCandidates(raw)) {
        final resolved = await _executableAt(path, app.name);
        if (resolved != null) {
          return resolved;
        }
      }
    }
    if (app.pathCommand.isNotEmpty) {
      final found = await _fromPath(app.pathCommand);
      if (found != null) {
        return found;
      }
    }
    return spec == null ? null : _fromWindowsRegistry(app, spec);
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
      for (final path in _expandDetectCandidates(raw)) {
        if (File(path).existsSync() || Directory(path).existsSync()) {
          return path;
        }
      }
    }
    if (app.pathCommand.isNotEmpty) {
      final found = await _fromPath(app.pathCommand);
      if (found != null) {
        return found;
      }
    }
    return _fromWindowsRegistry(app, spec);
  }

  /// Windows 兜底：从卸载登记（DisplayIcon / InstallLocation）与 App Paths 里
  /// 找可执行文件。
  ///
  /// 安装器允许用户改安装目录（例如 WorkBuddy 装到 `D:\...\Programs\WorkBuddy`），
  /// 这类安装既不在定义里的 `%LOCALAPPDATA%` 路径下、也没进 PATH，只靠固定路径
  /// 会误报「未安装」。登记表只用于「其它方式都找不到」时兜底，不会覆盖 PATH。
  static Future<String?> _fromWindowsRegistry(
    ManagedApp app,
    AppPlatformSpec spec,
  ) async {
    if (!Platform.isWindows) {
      return null;
    }
    final names = _expectedWindowsExeNames(app, spec);
    if (names.isEmpty) {
      return null;
    }
    return _WindowsInstallIndex.find(names);
  }

  /// 应用可能落地的可执行文件名（小写）：来自定义路径、PATH 命令与进程名。
  static Set<String> _expectedWindowsExeNames(
    ManagedApp app,
    AppPlatformSpec spec,
  ) {
    final names = <String>{};
    void addName(String raw) {
      final value = raw.trim();
      if (value.isEmpty) {
        return;
      }
      final base = p.basename(value).toLowerCase();
      if (base.isEmpty) {
        return;
      }
      names.add(base);
      if (!base.contains('.')) {
        names.add('$base.exe');
      }
    }

    for (final raw in spec.detectPaths) {
      addName(raw);
    }
    addName(app.pathCommand);
    addName(app.processName);
    return names;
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

  static final Map<String, _PathLookupCacheEntry> _pathLookupCache =
      <String, _PathLookupCacheEntry>{};

  static Future<String?> _fromPath(String command) async {
    final now = DateTime.now();
    final cached = _pathLookupCache[command];
    if (cached != null && now.isBefore(cached.expiresAt)) {
      return cached.path;
    }
    final path = await _fromPathUncached(command);
    _pathLookupCache[command] = _PathLookupCacheEntry(
      path: path,
      expiresAt: now.add(const Duration(seconds: 30)),
    );
    return path;
  }

  static Future<String?> _fromPathUncached(String command) async {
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
  static String expandPath(String raw) => _expandPath(raw);

  /// 展开带 `*` 目录段通配的路径，命中多个时按修改时间倒序取最新的一项。
  ///
  /// 内置智能体路径带版本号（`versions/5.13.2/...`），桌面端升级后靠这里
  /// 自动指向新版本。
  static String? resolveGlobPath(String raw) {
    final expanded = _expandPath(raw).trim();
    if (expanded.isEmpty) {
      return null;
    }
    final segments = p.split(expanded);
    if (segments.isEmpty) {
      return null;
    }
    var roots = <String>[segments.first];
    for (final segment in segments.skip(1)) {
      final next = <String>[];
      for (final root in roots) {
        if (!segment.contains('*')) {
          next.add(p.join(root, segment));
          continue;
        }
        final directory = Directory(root);
        if (!directory.existsSync()) {
          continue;
        }
        final pattern = RegExp(
          '^${segment.split('*').map(RegExp.escape).join('.*')}\$',
          caseSensitive: false,
        );
        final matches = directory
            .listSync(followLinks: false)
            .where((entity) => pattern.hasMatch(p.basename(entity.path)))
            .toList();
        matches.sort((a, b) {
          final aTime = a.statSync().modified;
          final bTime = b.statSync().modified;
          return bTime.compareTo(aTime);
        });
        for (final match in matches) {
          next.add(match.path);
        }
      }
      roots = next;
      if (roots.isEmpty) {
        return null;
      }
    }
    for (final root in roots) {
      if (File(root).existsSync()) {
        return root;
      }
    }
    return null;
  }

  /// 判断一个入口是否是 Node 脚本（首行 shebang 指向 node，或 Node 常见扩展名）。
  ///
  /// 内置 CLI（如 WorkBuddy 的 `codebuddy`）是无扩展名的 Node 脚本：Windows
  /// 不能直接启动，需要交给 `node` 解释器；应用页也用同一判断决定入口是否可用。
  static bool isNodeScript(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.exe') ||
        lower.endsWith('.cmd') ||
        lower.endsWith('.bat') ||
        lower.endsWith('.com') ||
        lower.endsWith('.ps1')) {
      return false;
    }
    try {
      final file = File(path);
      if (file.existsSync()) {
        final raf = file.openSync();
        try {
          final bytes = raf.readSync(256);
          final firstLine = utf8
              .decode(bytes, allowMalformed: true)
              .split(RegExp(r'\r?\n'))
              .first;
          if (firstLine.startsWith('#!')) {
            return firstLine.toLowerCase().contains('node');
          }
        } finally {
          raf.closeSync();
        }
      }
    } catch (_) {
      // 读取失败时按扩展名兜底。
    }
    return lower.endsWith('.js') ||
        lower.endsWith('.mjs') ||
        lower.endsWith('.cjs');
  }

  /// 内置智能体 CLI 候选入口：用安装目录展开 `{appDir}` 后取最新命中项。
  static Future<String?> _resolveBundledInvokePath(
    ManagedApp app,
    AppPlatformSpec? spec,
  ) async {
    if (app.bundledAgentPaths.isEmpty) {
      return null;
    }
    final appDir = await _resolveAppDir(app, spec);
    for (final raw in app.bundledAgentPaths) {
      final resolvedRaw = appDir.isEmpty
          ? raw
          : raw.replaceAll('{appDir}', appDir);
      final path = resolveGlobPath(resolvedRaw);
      if (path != null) {
        return path;
      }
    }
    return null;
  }

  /// 找到应用 GUI 安装目录，用于展开内置智能体路径里的 `{appDir}`。
  ///
  /// 优先探测定义里的安装路径，其次走 Windows 卸载登记兜底（安装器允许改
  /// 安装目录，如 WorkBuddy 装到 `D:\...\Programs\WorkBuddy`）。
  static Future<String> _resolveAppDir(
    ManagedApp app,
    AppPlatformSpec? spec,
  ) async {
    for (final raw in spec?.detectPaths ?? const <String>[]) {
      for (final path in _expandDetectCandidates(raw)) {
        if (File(path).existsSync()) {
          return p.dirname(path);
        }
      }
    }
    if (spec != null) {
      final registered = await _fromWindowsRegistry(app, spec);
      if (registered != null && registered.isNotEmpty) {
        return p.dirname(registered);
      }
    }
    return '';
  }

  /// 把一条探测路径展开成候选绝对路径：支持 `versions\*\WorkBuddy-app.exe`
  /// 这类版本子目录通配（WorkBuddy 实际安装位置会带版本号子目录）。
  static List<String> _expandDetectCandidates(String raw) {
    final expanded = _expandPath(raw);
    if (expanded.isEmpty) {
      return const <String>[];
    }
    if (!expanded.contains('*')) {
      return <String>[expanded];
    }
    final segments = p.split(expanded);
    final wildcardIndex = segments.indexWhere((part) => part.contains('*'));
    if (wildcardIndex < 0) {
      return <String>[expanded];
    }
    String root;
    if (wildcardIndex == 0) {
      root = Directory.current.path;
    } else {
      root = p.joinAll(segments.take(wildcardIndex));
      if (Platform.isWindows && root.endsWith(r'\') && root.length == 3) {
        // 盘符根（D:\）直接作为可列举目录。
      } else if (Platform.isWindows && RegExp(r'^[A-Za-z]:$').hasMatch(root)) {
        root = '$root\\';
      }
    }
    var candidates = <String>[root];
    for (var index = wildcardIndex; index < segments.length; index++) {
      final segment = segments[index];
      final next = <String>[];
      for (final base in candidates) {
        final dir = Directory(base);
        if (!dir.existsSync()) {
          continue;
        }
        if (!segment.contains('*')) {
          final joined = p.join(base, segment);
          if (File(joined).existsSync() || Directory(joined).existsSync()) {
            next.add(joined);
          }
          continue;
        }
        final regex = RegExp(
          '^${RegExp.escape(segment).replaceAll(r'\*', '.*')}\$',
          caseSensitive: false,
        );
        try {
          for (final entity in dir.listSync(followLinks: false)) {
            if (regex.hasMatch(p.basename(entity.path))) {
              next.add(entity.path);
            }
          }
        } catch (_) {
          // 无权限/瞬态错误按未命中处理。
        }
      }
      candidates = next;
      if (candidates.isEmpty) {
        break;
      }
    }
    return candidates;
  }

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

/// Windows 卸载登记里一条记录的定位信息。
class _WindowsInstallEntry {
  const _WindowsInstallEntry({this.displayIcon, this.installLocation});

  final String? displayIcon;
  final String? installLocation;
}

/// Windows 安装登记表索引：把「可执行文件名 → 绝对路径」缓存一小段时间，
/// 避免每次刷新都重新扫注册表。并发调用共享同一次扫描。
abstract final class _WindowsInstallIndex {
  static const Duration _ttl = Duration(seconds: 30);

  static const List<String> _uninstallRoots = <String>[
    r'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
    r'HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
    r'HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
  ];

  static const List<String> _appPathRoots = <String>[
    r'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths',
    r'HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\App Paths',
    r'HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths',
  ];

  static DateTime? _expiresAt;
  static Future<void>? _inflight;
  static List<_WindowsInstallEntry> _entries = const <_WindowsInstallEntry>[];
  static Map<String, String> _appPaths = const <String, String>{};

  static Future<String?> find(Set<String> exeNames) async {
    await _ensureFresh();
    for (final name in exeNames) {
      final hit = _appPaths[name];
      if (hit != null && File(hit).existsSync()) {
        return hit;
      }
    }
    for (final entry in _entries) {
      final icon = entry.displayIcon;
      if (icon == null) {
        continue;
      }
      if (!exeNames.contains(p.basename(icon).toLowerCase())) {
        continue;
      }
      if (File(icon).existsSync()) {
        return icon;
      }
    }
    for (final entry in _entries) {
      final location = entry.installLocation;
      if (location == null || location.isEmpty) {
        continue;
      }
      if (!Directory(location).existsSync()) {
        continue;
      }
      for (final name in exeNames) {
        final candidate = p.join(location, name);
        if (File(candidate).existsSync()) {
          return candidate;
        }
      }
    }
    return null;
  }

  static Future<void> _ensureFresh() {
    final inflight = _inflight;
    if (inflight != null) {
      return inflight;
    }
    final expires = _expiresAt;
    if (expires != null && DateTime.now().isBefore(expires)) {
      return Future<void>.value();
    }
    final future = _rebuild();
    _inflight = future;
    return future.whenComplete(() => _inflight = null);
  }

  static Future<void> _rebuild() async {
    final entries = <_WindowsInstallEntry>[];
    for (final root in _uninstallRoots) {
      final icons = await _query(root, const <String>[
        '/s',
        '/v',
        'DisplayIcon',
      ]);
      if (icons != null) {
        entries.addAll(_parseUninstall(icons, 'DisplayIcon'));
      }
      final locations = await _query(root, const <String>[
        '/s',
        '/v',
        'InstallLocation',
      ]);
      if (locations != null) {
        entries.addAll(_parseUninstall(locations, 'InstallLocation'));
      }
      // 不少安装器只写卸载命令、不写 InstallLocation（Qoder 就是这种）。
      final uninstall = await _query(root, const <String>[
        '/s',
        '/v',
        'UninstallString',
      ]);
      if (uninstall != null) {
        entries.addAll(_parseUninstall(uninstall, 'UninstallString'));
      }
    }
    final appPaths = <String, String>{};
    for (final root in _appPathRoots) {
      final output = await _query(root, const <String>['/s']);
      if (output != null) {
        _mergeAppPaths(output, appPaths);
      }
    }
    _entries = entries;
    _appPaths = appPaths;
    _expiresAt = DateTime.now().add(_ttl);
  }

  static Future<String?> _query(String key, List<String> args) async {
    try {
      final result = await Process.run('reg', <String>[
        'query',
        key,
        ...args,
      ]).timeout(const Duration(seconds: 5));
      if (result.exitCode != 0) {
        return null;
      }
      return '${result.stdout}';
    } catch (_) {
      return null;
    }
  }

  /// 按注册表键分块解析，每块只取一个目标值。
  static List<_WindowsInstallEntry> _parseUninstall(
    String output,
    String valueName,
  ) {
    final entries = <_WindowsInstallEntry>[];
    final pattern = RegExp(
      '^\\s+${RegExp.escape(valueName)}\\s+REG_[A-Z_]+\\s+(.*)\$',
    );
    String? icon;
    String? location;
    void flush() {
      if (icon != null || location != null) {
        entries.add(
          _WindowsInstallEntry(displayIcon: icon, installLocation: location),
        );
      }
      icon = null;
      location = null;
    }

    for (final line in const LineSplitter().convert(output)) {
      if (line.startsWith('HKEY_')) {
        flush();
        continue;
      }
      final match = pattern.firstMatch(line);
      if (match == null) {
        continue;
      }
      final value = _cleanRegistryValue(match.group(1) ?? '');
      if (value.isEmpty) {
        continue;
      }
      if (valueName == 'DisplayIcon') {
        icon = value;
      } else if (valueName == 'UninstallString') {
        final installDir = _installDirFromUninstall(value);
        if (installDir.isNotEmpty) {
          location = installDir;
        }
      } else {
        location = value;
      }
    }
    flush();
    return entries;
  }

  /// 从 `"D:\App\Uninstall App.exe" /currentuser` 这类命令里取安装目录。
  static String _installDirFromUninstall(String raw) {
    var value = raw.trim();
    if (value.startsWith('"')) {
      final end = value.indexOf('"', 1);
      if (end > 1) {
        value = value.substring(1, end);
      }
    } else {
      final space = value.indexOf(' ');
      if (space > 0) {
        value = value.substring(0, space);
      }
    }
    final lower = value.toLowerCase();
    if (!lower.endsWith('.exe') && !lower.endsWith('.msi')) {
      return '';
    }
    return p.dirname(value.trim());
  }

  static void _mergeAppPaths(String output, Map<String, String> into) {
    final pattern = RegExp(r'^\s+\(Default\)\s+REG_[A-Z_]+\s+(.*)$');
    String? exeName;
    for (final line in const LineSplitter().convert(output)) {
      if (line.startsWith('HKEY_')) {
        exeName = p.basename(line.trim()).toLowerCase();
        continue;
      }
      final match = pattern.firstMatch(line);
      if (match == null || exeName == null) {
        continue;
      }
      final value = _cleanRegistryValue(match.group(1) ?? '');
      if (value.isNotEmpty) {
        into.putIfAbsent(exeName, () => value);
      }
    }
  }

  /// 去掉引号与 DisplayIcon 的 `,0` 图标索引后缀。
  static String _cleanRegistryValue(String raw) {
    var value = raw.trim();
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.substring(1, value.length - 1).trim();
    }
    final comma = value.lastIndexOf(',');
    if (comma > 1) {
      final tail = value.substring(comma + 1).trim();
      if (tail.isNotEmpty && int.tryParse(tail) != null) {
        value = value.substring(0, comma).trim();
      }
    }
    return value;
  }
}

final class _PathLookupCacheEntry {
  const _PathLookupCacheEntry({required this.path, required this.expiresAt});

  final String? path;
  final DateTime expiresAt;
}
