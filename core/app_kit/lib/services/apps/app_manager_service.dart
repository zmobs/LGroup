import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';

export 'package:lgroup_app_core/app_core.dart';

/// 第三方应用的检测与安装服务。
///
/// 只认用户显式选择的本地安装包：不下载、不缓存二进制、不做后台自动安装。
/// 安装动作本身是任意代码执行，只能由界面上的用户点击触发，不进聊天机器人能力。
class AppManagerService {
  AppManagerService(this.dataDirectory);

  final Directory dataDirectory;

  static const String _tag = 'Apps';

  /// 当前设备平台键；不在 Windows / macOS 上时返回 null。
  ///
  /// 平台集合固定为 [AppPlatforms.all]，这里只做宿主系统到平台键的映射。
  static String? get platformKey => AppCatalog.platformKey;

  File get _configFile =>
      File(p.join(dataDirectory.path, 'apps', 'config.json'));

  /// 应用配置里保留给运行选项的键，和平台键分开避免相互覆盖。
  static const String _runtimeKey = '_runtime';

  final List<void Function(String appId)> _configListeners =
      <void Function(String appId)>[];

  /// 订阅应用配置变化（安装包、运行选项）。账号同步服务用它上传启用清单。
  void addConfigListener(void Function(String appId) listener) {
    if (!_configListeners.contains(listener)) {
      _configListeners.add(listener);
    }
  }

  void removeConfigListener(void Function(String appId) listener) {
    _configListeners.remove(listener);
  }

  void _notifyConfigChanged(String appId) {
    for (final listener in List<void Function(String appId)>.of(
      _configListeners,
    )) {
      listener(appId);
    }
  }

  /// 安装包仓库根目录，与 `apps/config.json` 同级。
  Directory get installersDirectory =>
      Directory(p.join(dataDirectory.path, 'apps', 'installers'));

  /// 把配置里的安装包路径解析成本机绝对路径。
  ///
  /// 新配置保存相对数据目录的 posix 路径；旧配置保存用户本机绝对路径，
  /// 原样返回以兼容历史数据。
  String resolveInstallerPath(AppInstallerConfig config) {
    final raw = config.installerPath.trim();
    if (raw.isEmpty) {
      return '';
    }
    if (p.isAbsolute(raw) || RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(raw)) {
      return raw;
    }
    return p.joinAll(<String>[dataDirectory.path, ...p.posix.split(raw)]);
  }

  /// 安装包是否已经复制进仓库（相对路径视为已归档，随备份上传）。
  bool isArchived(AppInstallerConfig config) {
    final raw = config.installerPath.trim();
    if (raw.isEmpty || p.isAbsolute(raw)) {
      return false;
    }
    return p.posix.normalize(raw).startsWith('apps/installers/');
  }

  /// 把外部安装包复制进仓库，并替换该应用在 [platform] 下的旧包。
  ///
  /// 复制而不是移动：用户 downloads 里的原文件保持不动。同目录只保留当前
  /// 这一份，避免换版本后旧包越积越多、备份体积无上限增长。
  Future<AppInstallerConfig> importInstaller(
    String appId, {
    required String platform,
    required String sourcePath,
    String silentArgs = '',
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) {
      throw FileSystemException('安装包不存在', sourcePath);
    }
    final target = File(
      p.join(installersDirectory.path, appId, platform, p.basename(sourcePath)),
    );
    await target.parent.create(recursive: true);
    if (!p.equals(target.path, source.path)) {
      await for (final entity in target.parent.list()) {
        if (entity is File && !p.equals(entity.path, target.path)) {
          try {
            await entity.delete();
          } catch (error, stackTrace) {
            AppLogger.instance.warn(
              _tag,
              '删除旧安装包失败',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }
      }
      await source.copy(target.path);
    }
    final config = AppInstallerConfig(
      installerPath: p
          .relative(target.path, from: dataDirectory.path)
          .replaceAll(r'\', '/'),
      silentArgs: silentArgs,
      sizeBytes: await target.length(),
    );
    await saveInstaller(appId, config, platform: platform);
    return config;
  }

  /// 清除某个应用在 [platform] 下的安装包：删除仓库文件并清空配置。
  ///
  /// 旧配置指向数据目录之外的文件时只清配置，不动用户自己的文件。
  Future<void> deleteInstaller(
    String appId, {
    required String platform,
    String silentArgs = '',
  }) async {
    final directory = Directory(
      p.join(installersDirectory.path, appId, platform),
    );
    if (await directory.exists()) {
      try {
        await directory.delete(recursive: true);
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          _tag,
          '删除安装包归档失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    await saveInstaller(
      appId,
      AppInstallerConfig(silentArgs: silentArgs),
      platform: platform,
    );
  }

  /// 读取某个应用在指定平台（默认当前平台）的安装包配置。
  Future<AppInstallerConfig> loadInstaller(
    String appId, {
    String? platform,
  }) async {
    final key = platform ?? platformKey;
    if (key == null) {
      return const AppInstallerConfig();
    }
    final all = await _loadAll();
    final entry = all[appId];
    if (entry is! Map) {
      return const AppInstallerConfig();
    }
    final legacy = AppPlatforms.legacyKeyFor(key);
    final raw = entry[key] ?? (legacy == null ? null : entry[legacy]);
    return AppInstallerConfig.tryParse(raw);
  }

  /// 保存某个应用在指定平台的安装包配置。
  ///
  /// 一个应用可以为多个平台分别保存安装包；写入新键时会顺手删掉同平台的旧键。
  Future<void> saveInstaller(
    String appId,
    AppInstallerConfig config, {
    required String platform,
  }) async {
    final key = platform;
    final all = await _loadAll();
    final entry = all[appId] is Map
        ? Map<String, dynamic>.from(all[appId] as Map)
        : <String, dynamic>{};
    entry[key] = config.toJson();
    final legacy = AppPlatforms.legacyKeyFor(key);
    if (legacy != null && legacy != key) {
      entry.remove(legacy);
    }
    all[appId] = entry;
    await writeStringAtomically(_configFile, jsonEncode(all));
    _notifyConfigChanged(appId);
  }

  /// 读取本机 owner 保存的运行选项；没有记录时返回保守默认。
  Future<AppRuntimeOptions> loadRuntimeOptions(String appId) async {
    final all = await _loadAll();
    final entry = all[appId];
    if (entry is! Map) {
      return const AppRuntimeOptions();
    }
    return AppRuntimeOptions.tryParse(entry[_runtimeKey]);
  }

  /// 保存本机 owner 的运行选项，不影响同一应用的安装包配置。
  Future<void> saveRuntimeOptions(
    String appId,
    AppRuntimeOptions options,
  ) async {
    final all = await _loadAll();
    final entry = all[appId] is Map
        ? Map<String, dynamic>.from(all[appId] as Map)
        : <String, dynamic>{};
    entry[_runtimeKey] = options.toJson();
    all[appId] = entry;
    await writeStringAtomically(_configFile, jsonEncode(all));
    _notifyConfigChanged(appId);
  }

  /// 本机已配置、且声明了受控调用动作的应用 id。
  ///
  /// 账号同步的「配置即启用」口径：只要应用在 `apps/config.json` 里有真实的
  /// 安装包路径或运行选项，就视为用户配置过、允许在分身上调用。只关心声明了
  /// `invokes` 的应用——没有动作的应用同步过去也没有意义。
  Future<Set<String>> configuredInvokableAppIds([
    Iterable<ManagedApp> apps = const <ManagedApp>[],
  ]) async {
    final all = await _loadAll();
    final result = <String>{};
    for (final entry in all.entries) {
      final app = AppCatalog.findApp(apps, entry.key);
      if (app == null || app.invokes.isEmpty) {
        continue;
      }
      if (_hasUserConfig(entry.value)) {
        result.add(app.id);
      }
    }
    return result;
  }

  /// 判断 `apps/config.json` 里的一个条目是否包含用户真实配置。
  bool _hasUserConfig(Object? raw) {
    if (raw is! Map) {
      return false;
    }
    for (final value in raw.values) {
      if (value is! Map) {
        continue;
      }
      final installer = value['installer'];
      if (installer is String && installer.trim().isNotEmpty) {
        return true;
      }
    }
    final runtime = raw[_runtimeKey];
    if (runtime is! Map) {
      return false;
    }
    if (runtime['skipPermissions'] == true ||
        runtime['resumeSession'] == true) {
      return true;
    }
    final directory = runtime['workingDirectory'];
    if (directory is String && directory.trim().isNotEmpty) {
      return true;
    }
    final executable = runtime['executablePath'];
    return executable is String && executable.trim().isNotEmpty;
  }

  Future<Map<String, dynamic>> _loadAll() async {
    try {
      if (!await _configFile.exists()) {
        return <String, dynamic>{};
      }
      final raw = await _configFile.readAsString();
      if (raw.trim().isEmpty) {
        return <String, dynamic>{};
      }
      final decoded = jsonDecode(raw);
      return decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{};
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '读取应用配置失败',
        error: error,
        stackTrace: stackTrace,
      );
      return <String, dynamic>{};
    }
  }

  Future<AppInstallStatus> detect(ManagedApp app, {String? configuredPath}) =>
      AppCatalog.detect(app, configuredPath: configuredPath);

  Future<String?> resolveExecutable(
    ManagedApp app, {
    String? configuredPath,
    bool forInvoke = false,
  }) => AppCatalog.resolveExecutable(
    app,
    configuredPath: configuredPath,
    forInvoke: forInvoke,
  );

  /// 应用进程是否在运行（被控端需要常驻时用来提示用户）。
  Future<bool> isRunning(ManagedApp app) async {
    final name = app.processName;
    if (name.isEmpty) {
      return false;
    }
    try {
      if (Platform.isWindows) {
        final result = await Process.run('tasklist', <String>[
          '/FI',
          'IMAGENAME eq $name.exe',
          '/NH',
        ]).timeout(const Duration(seconds: 5));
        return '${result.stdout}'.toLowerCase().contains('$name.exe');
      }
      final result = await Process.run('pgrep', <String>[
        '-i',
        '-f',
        name,
      ]).timeout(const Duration(seconds: 5));
      return result.exitCode == 0;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '检测 ${app.name} 进程失败',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  /// 安装应用。
  ///
  /// [silent] 为 true 时优先用静默参数自动安装（Windows 会弹一次 UAC）；
  /// 为 false 或静默失败时退回安装向导，由用户自己点完。
  Future<AppInstallResult> install(ManagedApp app, {bool silent = true}) async {
    if (!app.managedInstall) {
      return AppInstallResult(
        ok: false,
        message: '${app.name} 由系统安装，不通过 LGroup 管理',
      );
    }
    final config = await loadInstaller(app.id);
    final installer = resolveInstallerPath(config);
    if (installer.isEmpty) {
      return const AppInstallResult(ok: false, message: '还没有选择安装包');
    }
    if (!File(installer).existsSync()) {
      return AppInstallResult(ok: false, message: '安装包不存在：$installer');
    }
    final key = platformKey;
    final spec = key == null ? null : app.specFor(key);
    if (key == null || spec == null) {
      return const AppInstallResult(ok: false, message: '当前系统暂不支持自动安装');
    }
    // macOS 向导模式：只把安装包交给系统，用户自己在 Finder / Installer 里完成。
    if (!silent && Platform.isMacOS) {
      await Process.run('open', <String>[installer]);
      return AppInstallResult(
        ok: true,
        message: '已打开安装包，请按向导完成 ${app.name} 的安装',
      );
    }
    final handler = InstallerRegistry.resolve(key, installer);
    if (handler == null) {
      final supported = InstallerRegistry.extensionsFor(key).join(' / ');
      return AppInstallResult(
        ok: false,
        message: '当前系统不支持这种安装包，请用 $supported，或改用安装向导',
      );
    }
    final configuredArgs = config.silentArgs.trim().isNotEmpty
        ? config.silentArgs
        : spec.defaultSilentArgs;
    final args = !silent
        ? const <String>[]
        : configuredArgs.trim().isNotEmpty
        ? splitArgs(configuredArgs)
        : handler.defaultArgs;

    try {
      final run = await handler.run(
        InstallerRunRequest(installerPath: installer, args: args),
      );
      if (await _waitInstalled(app)) {
        return AppInstallResult(ok: true, message: '已安装 ${app.name}');
      }
      if (!run.ok) {
        if (run.message.isNotEmpty) {
          return AppInstallResult(ok: false, message: run.message);
        }
        return AppInstallResult(
          ok: false,
          message: run.stderr.isEmpty
              ? '安装失败（退出码 ${run.exitCode}），可以用安装向导重试'
              : '安装失败：${run.stderr}',
        );
      }
      return AppInstallResult(
        ok: false,
        message: '安装进程已结束，但还没有检测到 ${app.name}，可以用安装向导重试',
      );
    } on TimeoutException {
      return const AppInstallResult(ok: false, message: '安装超时，请手动确认安装窗口是否还在运行');
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '安装 ${app.name} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      return AppInstallResult(ok: false, message: '安装失败：$error');
    }
  }

  /// 通过在线渠道安装应用。
  ///
  /// 渠道命令是 catalog 里代码写死的字面量；调用方（应用页）负责先展示完整
  /// 命令并取得用户确认。执行完复用 [_waitInstalled] 复查安装结果。
  Future<AppInstallResult> installViaChannel(
    ManagedApp app,
    AppInstallChannel channel,
  ) async {
    if (!app.managedInstall) {
      return AppInstallResult(
        ok: false,
        message: '${app.name} 由系统安装，不通过 LGroup 管理',
      );
    }
    final key = platformKey;
    final command = key == null ? null : channel.commandFor(key);
    if (command == null) {
      return const AppInstallResult(ok: false, message: '当前系统暂不支持该在线安装渠道');
    }
    return _runInstallCommand(app, channel, command);
  }

  Future<AppInstallResult> _runInstallCommand(
    ManagedApp app,
    AppInstallChannel channel,
    List<String> command,
  ) async {
    if (command.isEmpty) {
      return const AppInstallResult(ok: false, message: '安装命令未定义');
    }
    AppLogger.instance.info(
      _tag,
      '在线安装 ${app.name}（${channel.id}）：${command.join(' ')}',
    );
    final ProcessResult result;
    try {
      result = await Process.run(
        command.first,
        command.sublist(1),
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ).timeout(const Duration(minutes: 10));
    } on TimeoutException {
      return const AppInstallResult(ok: false, message: '安装超时，请检查网络后重试');
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '在线安装 ${app.name} 启动失败',
        error: error,
        stackTrace: stackTrace,
      );
      return AppInstallResult(ok: false, message: '安装命令启动失败：$error');
    }
    final stderr = '${result.stderr}'.trim();
    if (await _waitInstalled(app)) {
      return AppInstallResult(ok: true, message: '已安装 ${app.name}');
    }
    if (result.exitCode != 0) {
      return AppInstallResult(
        ok: false,
        message: stderr.isEmpty
            ? '安装命令失败（退出码 ${result.exitCode}）'
            : '安装失败：$stderr',
      );
    }
    return AppInstallResult(
      ok: false,
      message: '安装命令已结束，但还没有检测到 ${app.name}，请重新检测确认',
    );
  }

  /// 安装器退出后稍等再复查：部分安装器会先起子进程再退出。
  Future<bool> _waitInstalled(ManagedApp app) async {
    for (var attempt = 0; attempt < 10; attempt++) {
      if ((await detect(app)).installed) {
        return true;
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return false;
  }

  /// 把用户填写的静默参数串拆成独立参数，支持单/双引号包裹与反斜杠转义。
  ///
  /// 例如 `/S /D="C:\Program Files\App"` → `['/S', '/D=C:\Program Files\App']`。
  /// 拆分结果交给 PowerShell 的 `-ArgumentList @(...)`，每个元素都是独立参数。
  static List<String> splitArgs(String raw) {
    final result = <String>[];
    final buffer = StringBuffer();
    final runes = raw.runes.toList();
    String? quote;
    var escaped = false;
    var hasToken = false;

    void flush() {
      if (hasToken) {
        result.add(buffer.toString());
        buffer.clear();
        hasToken = false;
      }
    }

    for (var index = 0; index < runes.length; index++) {
      final char = String.fromCharCode(runes[index]);
      if (escaped) {
        buffer.write(char);
        hasToken = true;
        escaped = false;
        continue;
      }
      // 反斜杠只在引号内、且紧跟引号时作为转义（\" → "）；Windows 路径里
      // 的反斜杠（如 C:\Program Files）必须原样保留，不能被当成转义吃掉。
      if (quote != null && char == r'\') {
        final next = index + 1 < runes.length
            ? String.fromCharCode(runes[index + 1])
            : '';
        if (next == quote) {
          escaped = true;
          continue;
        }
        buffer.write(char);
        hasToken = true;
        continue;
      }
      if (quote != null) {
        if (char == quote) {
          quote = null;
        } else {
          buffer.write(char);
        }
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
        hasToken = true;
        continue;
      }
      if (char == ' ' || char == '\t' || char == '\n' || char == '\r') {
        flush();
        continue;
      }
      buffer.write(char);
      hasToken = true;
    }
    flush();
    return result;
  }
}
