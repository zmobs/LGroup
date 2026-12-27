import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../core/terminal_platforms.dart';
import 'native_binary.dart';
import 'plugin_host_policy.dart';
import 'plugin_ui_action_registry.dart';

/// 本地插件安装失败；[message] 可直接展示给用户。
final class PluginInstallException implements Exception {
  const PluginInstallException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一条安装记录。
final class InstalledPluginRecord {
  const InstalledPluginRecord({
    required this.id,
    required this.version,
    required this.enabled,
    this.installedAt = '',
    this.source = '',
    this.sha256 = '',
  });

  final String id;
  final String version;
  final bool enabled;
  final String installedAt;

  /// 安装来源（如 `market`）；本地文件夹安装为空。
  final String source;

  /// 市场安装时校验过的制品 SHA256；本地安装为空。
  final String sha256;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'enabled': enabled,
    'installedAt': installedAt,
    if (source.isNotEmpty) 'source': source,
    if (sha256.isNotEmpty) 'sha256': sha256,
  };

  static InstalledPluginRecord? tryParse(String id, Object? value) {
    if (value is! Map) {
      return null;
    }
    final version = value['version'];
    if (version is! String || version.trim().isEmpty) {
      return null;
    }
    final installedAt = value['installedAt'];
    final source = value['source'];
    final sha256 = value['sha256'];
    return InstalledPluginRecord(
      id: id,
      version: version.trim(),
      enabled: value['enabled'] != false,
      installedAt: installedAt is String ? installedAt : '',
      source: source is String ? source : '',
      sha256: sha256 is String ? sha256 : '',
    );
  }
}

/// 本地插件包安装：从文件夹复制到 `<数据目录>/plugins/<id>/<version>/`，
/// 并维护 `installed.json`。
///
/// 只做本地包，不做下载与签名；manifest/ui 在落盘前必须校验通过。
final class PluginInstallService {
  PluginInstallService(
    this.dataDirectory, {
    PluginUiActionRegistry? registry,
    PluginHostEligibility? eligibility,
  }) : registry = registry ?? PluginUiActionRegistry.instance,
       _eligibility = eligibility;

  static const int maxFiles = 500;
  static const int maxBytes = 100 * 1024 * 1024;
  static const int maxScriptBytes = 256 * 1024;
  static const int maxNativeBytes = 64 * 1024 * 1024;

  final Directory dataDirectory;
  final PluginUiActionRegistry registry;

  /// 非空时用于测试 / 组合根显式覆盖；生产环境按当前产物与平台判定。
  final PluginHostEligibility? _eligibility;

  PluginHostEligibility get hostEligibility =>
      _eligibility ?? PluginHostEligibility.current;

  Directory get pluginsDirectory =>
      Directory(p.join(dataDirectory.path, 'plugins'));

  File get indexFile => File(p.join(pluginsDirectory.path, 'installed.json'));

  /// 同一数据目录的进程内串行队列（多个 Service 实例共享）。
  static final Map<String, Future<void>> _queues = <String, Future<void>>{};

  /// 跨进程互斥锁文件：管理台是独立进程，两个进程可能同时改 `installed.json`。
  ///
  /// 用「独占创建锁文件」实现，而不是文件句柄锁：拿不到就退避重试、超时放弃
  /// （只记 warn，继续写入），绝不会把调用方卡死；超过 [_lockStale] 的锁视为
  /// 上个进程崩溃留下的遗留，直接接管。
  File get _lockFile => File(p.join(pluginsDirectory.path, '.installed.lock'));

  static const Duration _lockWait = Duration(seconds: 3);
  static const Duration _lockStale = Duration(seconds: 30);

  Future<T> _serialized<T>(Future<T> Function() action) {
    final key = pluginsDirectory.path;
    final previous = _queues[key] ?? Future<void>.value();
    final result = previous.then((_) => _withLockFile(action));
    _queues[key] = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<T> _withLockFile<T>(Future<T> Function() action) async {
    final locked = await _acquireLockFile();
    try {
      return await action();
    } finally {
      if (locked) {
        try {
          if (await _lockFile.exists()) {
            await _lockFile.delete();
          }
        } on FileSystemException {
          // 删不掉只会让下一次等一会儿；超过 30 秒会被判为遗留锁接管。
        }
      }
    }
  }

  Future<bool> _acquireLockFile() async {
    final deadline = DateTime.now().add(_lockWait);
    try {
      await pluginsDirectory.create(recursive: true);
    } on FileSystemException catch (error) {
      AppLogger.instance.debug('PluginInstall', '创建插件目录失败：$error');
      return false;
    }
    while (DateTime.now().isBefore(deadline)) {
      try {
        await _lockFile.create(exclusive: true);
        return true;
      } on FileSystemException {
        await _breakStaleLock();
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
    }
    AppLogger.instance.warn(
      'PluginInstall',
      '等待插件安装态文件锁超时，继续写入（跨进程并发时以最后写入为准）',
    );
    return false;
  }

  Future<void> _breakStaleLock() async {
    try {
      final stat = await _lockFile.stat();
      if (DateTime.now().difference(stat.modified) > _lockStale) {
        await _lockFile.delete();
      }
    } on FileSystemException {
      // 锁刚被释放或文件刚消失，下一轮重试即可。
    }
  }

  /// 读取安装态；损坏或非法的条目会被忽略。
  Future<Map<String, InstalledPluginRecord>> listInstalled() async {
    final values = await _readIndex();
    final result = <String, InstalledPluginRecord>{};
    for (final entry in values.entries) {
      final id = entry.key;
      if (!isValidPluginId(id)) {
        continue;
      }
      final record = InstalledPluginRecord.tryParse(id, entry.value);
      if (record != null) {
        result[id] = record;
      }
    }
    return result;
  }

  /// 只校验源目录并解析 manifest，不落盘；供安装前展示权限确认框。
  Future<PluginManifest> inspectDirectory(
    String sourcePath, {
    PluginRole? role,
    String? platformId,
  }) {
    _ensureHost();
    return _serialized(() async {
      final sourceDir = Directory(sourcePath);
      if (!await sourceDir.exists()) {
        throw const PluginInstallException('插件文件夹不存在');
      }
      return _validateSource(
        sourceDir,
        role: role ?? _currentRole(),
        platformId: platformId ?? currentTerminalPlatform()?.id,
      );
    });
  }

  /// 从文件夹安装。成功返回解析后的 manifest；失败抛 [PluginInstallException]。
  ///
  /// [allowReservedIds] 只给官方市场安装通道用；本地文件夹安装默认拒绝
  /// `com.dobuilder.*` 保留命名空间，防止顶替内置页面。
  Future<PluginManifest> installFromDirectory(
    String sourcePath, {
    PluginRole? role,
    String? platformId,
    bool allowReservedIds = false,
    bool requireProvenance = false,
    bool replaceExisting = false,
    String? source,
    String? artifactSha256,
  }) {
    _ensureHost();
    return _serialized(() async {
      final sourceDir = Directory(sourcePath);
      if (!await sourceDir.exists()) {
        throw const PluginInstallException('插件文件夹不存在');
      }
      final manifest = await _validateSource(
        sourceDir,
        role: role ?? _currentRole(),
        platformId: platformId ?? currentTerminalPlatform()?.id,
      );
      final id = manifest.id;
      if (!allowReservedIds && isReservedPluginId(id)) {
        throw PluginInstallException(
          '插件 id「$id」属于 com.dobuilder.* 保留命名空间，只能通过官方市场安装',
        );
      }
      final sha = artifactSha256?.trim().toLowerCase() ?? '';
      if (requireProvenance) {
        if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
          throw const PluginInstallException('保留命名空间的插件必须提供校验过的 SHA256 来源凭据');
        }
        if ((source ?? '').trim().isEmpty) {
          throw const PluginInstallException('保留命名空间的插件缺少安装来源');
        }
      }
      final version = manifest.version.toString();
      final target = Directory(p.join(pluginsDirectory.path, id, version));
      final replacing = await target.exists();
      if (replacing && !replaceExisting) {
        throw PluginInstallException('「${manifest.name}」$version 已安装');
      }

      final stamp = DateTime.now().microsecondsSinceEpoch;
      final temp = Directory(
        p.join(pluginsDirectory.path, id, '.install-$stamp'),
      );
      Directory? backup;
      try {
        await _copyDirectory(sourceDir, temp);
        await Directory(p.dirname(target.path)).create(recursive: true);
        if (replacing) {
          backup = Directory('${target.path}.old-$stamp');
          await target.rename(backup.path);
        }
        await temp.rename(target.path);
      } catch (error) {
        await _deleteQuietly(temp);
        final previous = backup;
        if (previous != null &&
            await previous.exists() &&
            !await target.exists()) {
          await previous.rename(target.path);
        }
        if (error is PluginInstallException) {
          rethrow;
        }
        throw PluginInstallException('安装失败：$error');
      }

      try {
        final values = await _readIndex();
        values[id] = <String, Object?>{
          'version': version,
          'enabled': true,
          'installedAt': DateTime.now().toUtc().toIso8601String(),
          'channel': _trustChannelFor(
            id,
            allowReservedIds: allowReservedIds,
            source: source,
          ),
          if ((source ?? '').trim().isNotEmpty) 'source': source!.trim(),
          if (sha.isNotEmpty) 'sha256': sha,
        };
        await _writeIndex(values);
      } catch (error) {
        await _deleteQuietly(target);
        final previous = backup;
        if (previous != null && await previous.exists()) {
          await previous.rename(target.path);
        }
        throw PluginInstallException('写入安装态失败：$error');
      }
      final previous = backup;
      if (previous != null) {
        await _deleteQuietly(previous);
      }
      AppLogger.instance.info(
        'PluginInstall',
        '${replacing ? '已覆盖安装' : '已安装'}插件 ${manifest.id} $version',
      );
      return manifest;
    });
  }

  /// 安装态里的信任通道：官方保留命名空间 / 市场通道 / 本地文件夹。
  static String _trustChannelFor(
    String id, {
    required bool allowReservedIds,
    String? source,
  }) {
    final normalized = (source ?? '').trim().toLowerCase();
    if (normalized == 'market') {
      return 'market';
    }
    if (allowReservedIds && isReservedPluginId(id)) {
      return 'official';
    }
    return 'local';
  }

  /// 某个插件已落盘的版本（从高到低）。
  ///
  /// 升级时旧版本目录会保留，这里读目录得到可回退的版本列表；`.install-*`
  /// 临时目录与缺 manifest 的目录会被忽略。
  Future<List<String>> installedVersions(String id) async {
    final directory = Directory(p.join(pluginsDirectory.path, id));
    if (!await directory.exists()) {
      return const <String>[];
    }
    final versions = <PluginVersion>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! Directory) {
        continue;
      }
      final version = PluginVersion.tryParse(p.basename(entity.path));
      if (version == null) {
        continue;
      }
      final manifest = File(p.join(entity.path, 'manifest.json'));
      if (await manifest.exists()) {
        versions.add(version);
      }
    }
    versions.sort((a, b) => b.compareTo(a));
    return <String>[for (final version in versions) version.toString()];
  }

  /// 把安装态切到指定版本（升级后回退用）。
  Future<void> switchVersion(String id, String version) {
    _ensureHost();
    return _serialized(() async {
      final parsed = PluginVersion.tryParse(version.trim());
      if (parsed == null) {
        throw const PluginInstallException('版本号不合法');
      }
      final target = Directory(
        p.join(pluginsDirectory.path, id, parsed.toString()),
      );
      if (!await File(p.join(target.path, 'manifest.json')).exists()) {
        throw PluginInstallException('$version 的插件文件不存在，无法回退');
      }
      final values = await _readIndex();
      final record = values[id];
      if (record is! Map) {
        throw const PluginInstallException('该插件未安装');
      }
      values[id] = <String, Object?>{...record, 'version': parsed.toString()};
      await _writeIndex(values);
      AppLogger.instance.info('PluginInstall', '插件 $id 已切换到 $parsed');
    });
  }

  /// 回退到比当前版本低的最高版本；没有更早版本时抛 [PluginInstallException]。
  Future<String> rollback(String id) {
    _ensureHost();
    return _serialized(() async {
      final values = await _readIndex();
      final record = values[id];
      if (record is! Map) {
        throw const PluginInstallException('该插件未安装');
      }
      final current = PluginVersion.tryParse('${record['version'] ?? ''}');
      final versions = await installedVersions(id);
      for (final raw in versions) {
        final candidate = PluginVersion.tryParse(raw);
        if (candidate == null) {
          continue;
        }
        if (current != null && candidate >= current) {
          continue;
        }
        values[id] = <String, Object?>{...record, 'version': raw};
        await _writeIndex(values);
        AppLogger.instance.info('PluginInstall', '插件 $id 已回退到 $raw');
        return raw;
      }
      throw const PluginInstallException('没有更早的版本可回退');
    });
  }

  Future<void> setEnabled(String id, bool enabled) {
    _ensureHost();
    return _serialized(() async {
      final values = await _readIndex();
      final record = values[id];
      if (record is! Map) {
        throw const PluginInstallException('该插件未安装');
      }
      values[id] = <String, Object?>{...record, 'enabled': enabled};
      await _writeIndex(values);
    });
  }

  Future<void> uninstall(String id) {
    _ensureHost();
    return _serialized(() async {
      final values = await _readIndex();
      if (!values.containsKey(id)) {
        throw const PluginInstallException('该插件未安装');
      }
      values.remove(id);
      await _writeIndex(values);
      try {
        await _deleteQuietly(Directory(p.join(pluginsDirectory.path, id)));
      } catch (error) {
        AppLogger.instance.warn('PluginInstall', '插件文件清理失败 $id：$error');
      }
      AppLogger.instance.info('PluginInstall', '已卸载插件 $id');
    });
  }

  Future<PluginManifest> _validateSource(
    Directory source, {
    required PluginRole? role,
    required String? platformId,
  }) async {
    final manifestFile = File(p.join(source.path, 'manifest.json'));
    if (!await manifestFile.exists()) {
      throw const PluginInstallException('文件夹里没有 manifest.json');
    }
    final manifestRaw = await _readText(manifestFile);
    final manifestResult = parsePluginManifest(_decode(manifestRaw));
    final manifest = manifestResult.value;
    if (manifest == null || manifestResult.hasErrors) {
      throw PluginInstallException(
        'manifest 校验失败：${summarizeIssues(manifestResult.issues)}',
      );
    }
    if (!manifest.compatibility.supports(role: role, platformId: platformId)) {
      throw const PluginInstallException('插件不支持当前终端或平台');
    }
    for (final action in manifest.uses) {
      if (!registry.supports(action)) {
        throw PluginInstallException('插件声明了未注册的动作：$action');
      }
    }
    if (manifest.isDeclarativeUi) {
      final uiPath = manifest.uiPath;
      if (uiPath == null) {
        throw const PluginInstallException('manifest 没有声明 ui.json');
      }
      final uiFile = File(p.join(source.path, uiPath));
      if (!await uiFile.exists()) {
        throw PluginInstallException('缺少 UI 文档 $uiPath');
      }
      final uiResult = parsePluginUiDocument(
        _decode(await _readText(uiFile)),
        allowedActions: <String>{...manifest.uses, ...manifest.scriptActions},
      );
      if (uiResult.value == null || uiResult.hasErrors) {
        throw PluginInstallException(
          'ui.json 校验失败：${summarizeIssues(uiResult.issues)}',
        );
      }
    }
    final runtimePath = manifest.runtimePath;
    if (manifest.isScriptUi && runtimePath == null) {
      throw const PluginInstallException('render=script 缺少 runtime.entry');
    }
    if (runtimePath != null) {
      final scriptFile = File(p.join(source.path, runtimePath));
      if (!await scriptFile.exists()) {
        throw PluginInstallException('缺少脚本入口 $runtimePath');
      }
      if (await scriptFile.length() > maxScriptBytes) {
        throw PluginInstallException('脚本入口太大（最多 256 KB）');
      }
    }
    final cleanupPath = manifest.cleanupPath;
    if (cleanupPath != null) {
      final cleanupFile = File(p.join(source.path, cleanupPath));
      if (!await cleanupFile.exists()) {
        throw PluginInstallException('缺少清理规则 $cleanupPath');
      }
      final cleanupResult = parsePluginCleanupSpec(
        _decode(await _readText(cleanupFile)),
      );
      if (cleanupResult.value == null || cleanupResult.hasErrors) {
        throw PluginInstallException(
          '清理规则校验失败：${summarizeIssues(cleanupResult.issues)}',
        );
      }
    }
    await _validateNative(source, manifest);
    return manifest;
  }

  /// 原生 sidecar 校验：只允许官方插件，且必须能在当前平台/架构上运行。
  Future<void> _validateNative(
    Directory source,
    PluginManifest manifest,
  ) async {
    final native = manifest.native;
    if (native == null) {
      return;
    }
    if (!isReservedPluginId(manifest.id)) {
      throw const PluginInstallException('原生插件目前只对 com.dobuilder 官方插件开放');
    }
    final platform = currentPluginPlatformId();
    final arch = currentPluginArch();
    if (platform == null) {
      throw const PluginInstallException('当前平台不支持原生插件');
    }
    final artifact = native.artifactFor(platformId: platform, archId: arch);
    if (artifact == null) {
      throw PluginInstallException('缺少当前平台可用的原生产物（$platform/$arch）');
    }
    final file = File(p.join(source.path, artifact.entry));
    if (!await file.exists()) {
      throw PluginInstallException('缺少原生入口 ${artifact.entry}');
    }
    final length = await file.length();
    if (length > maxNativeBytes) {
      throw const PluginInstallException('原生入口太大（最多 64 MB）');
    }
    final expected = artifact.sha256.trim().toLowerCase();
    if (expected.isEmpty) {
      throw const PluginInstallException('原生入口缺少 sha256：发布/打包时必须注入');
    }
    final actual = await sha256File(file);
    if (actual != expected) {
      throw const PluginInstallException('原生入口 SHA256 校验失败');
    }
    final archError = await verifyNativeBinaryArch(
      file: file,
      expectedArch: arch,
      platform: platform,
    );
    if (archError != null) {
      throw PluginInstallException(archError);
    }
  }

  /// 边复制边计数：校验与复制在同一遍完成，避免源目录在两次扫描之间被替换
  /// 后绕过文件数与体积上限。
  Future<void> _copyDirectory(Directory source, Directory target) async {
    await target.create(recursive: true);
    var files = 0;
    var bytes = 0;
    await for (final entity in source.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is Link) {
        throw const PluginInstallException('插件包不能包含符号链接');
      }
      final relative = p.relative(entity.path, from: source.path);
      final destination = p.join(target.path, relative);
      if (entity is Directory) {
        await Directory(destination).create(recursive: true);
      } else if (entity is File) {
        files++;
        bytes += await entity.length();
        if (files > maxFiles) {
          throw const PluginInstallException('插件文件过多（最多 $maxFiles 个）');
        }
        if (bytes > maxBytes) {
          throw const PluginInstallException('插件体积过大（最多 100 MB）');
        }
        await Directory(p.dirname(destination)).create(recursive: true);
        await entity.copy(destination);
      }
    }
  }

  void _ensureHost() {
    final eligibility = hostEligibility;
    if (!eligibility.allowed) {
      throw PluginInstallException(eligibility.message);
    }
  }

  PluginRole? _currentRole() {
    return switch (currentTerminalRole()) {
      TerminalRole.primary => PluginRole.primary,
      TerminalRole.satellite => PluginRole.satellite,
    };
  }

  Future<Map<String, Object?>> _readIndex() async {
    try {
      if (!await indexFile.exists()) {
        return <String, Object?>{};
      }
      final decoded = _decode(await _readText(indexFile));
      if (decoded is! Map) {
        return <String, Object?>{};
      }
      final plugins = decoded['plugins'];
      if (plugins is! Map) {
        return <String, Object?>{};
      }
      return <String, Object?>{
        for (final entry in plugins.entries)
          if (entry.key is String) entry.key as String: entry.value,
      };
    } catch (error) {
      AppLogger.instance.warn('PluginInstall', '读取插件安装态失败：$error');
      return <String, Object?>{};
    }
  }

  Future<void> _writeIndex(Map<String, Object?> plugins) async {
    await pluginsDirectory.create(recursive: true);
    final payload = <String, Object?>{'schemaVersion': 1, 'plugins': plugins};
    await writeStringAtomically(indexFile, jsonEncode(payload));
  }

  Object? _decode(String raw) {
    try {
      return jsonDecode(raw);
    } catch (error) {
      AppLogger.instance.warn('PluginInstall', '插件 JSON 解析失败：$error');
      return null;
    }
  }

  Future<String> _readText(File file) => file.readAsString();

  Future<void> _deleteQuietly(Directory directory) async {
    try {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } catch (error) {
      AppLogger.instance.warn('PluginInstall', '删除插件目录失败：$error');
    }
  }
}
