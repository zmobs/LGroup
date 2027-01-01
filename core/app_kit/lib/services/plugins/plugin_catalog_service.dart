import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../apps/app_catalog_store.dart';
import '../file_open_registry.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import 'plugin_satellite_grants.dart';
import 'plugin_ui_action_registry.dart';

/// 插件目录的单一入口：已安装插件与安装态。
///
/// 插件页、插件管理、插件市场与数据大盘都订阅它；安装/卸载/启停后调用
/// [reload]，所有入口拿到同一份最新目录，不再各自调 [PluginHost.load]。
final class PluginCatalogService extends ChangeNotifier {
  PluginCatalogService._();

  static final PluginCatalogService instance = PluginCatalogService._();

  Directory? _dataDirectory;
  List<PluginHostEntry> _entries = const <PluginHostEntry>[];
  Map<String, InstalledPluginRecord> _installed =
      const <String, InstalledPluginRecord>{};
  List<PluginLoadFailure> _failures = const <PluginLoadFailure>[];
  bool _loaded = false;
  Future<void>? _loading;
  PluginHostEligibility _eligibility = PluginHostEligibility.current;

  List<PluginHostEntry> get entries => _entries;
  Map<String, InstalledPluginRecord> get installed => _installed;

  /// 当前目录绑定的数据目录；未加载时为 null。
  Directory? get dataDirectory => _dataDirectory;

  /// 当前进程是否允许承载插件；界面只展示 [PluginHostEligibility.message]。
  PluginHostEligibility get eligibility => _eligibility;

  /// 安装态里存在但加载失败的插件；插件管理页用它解释缺失原因。
  List<PluginLoadFailure> get failures => _failures;
  bool get loaded => _loaded;

  PluginHostEntry? entryFor(String id) {
    for (final entry in _entries) {
      if (entry.manifest.id == id) {
        return entry;
      }
    }
    return null;
  }

  bool isInstalled(String id) => _installed.containsKey(id);

  /// 加载目录；同一个数据目录只会真正读一次，安装/卸载后调 [reload]。
  ///
  /// [eligibility] 只给测试或组合根显式注入；生产环境默认按当前产物 / 平台
  /// 判定。非宿主返回空目录，不读也不写 `installed.json`。
  Future<void> load({
    required Directory dataDirectory,
    PluginHostEligibility? eligibility,
  }) {
    final resolved = eligibility ?? PluginHostEligibility.current;
    if (resolved.allowed != _eligibility.allowed ||
        resolved.reason != _eligibility.reason ||
        resolved.platformId != _eligibility.platformId) {
      _eligibility = resolved;
      _loaded = false;
    }
    final current = _loading;
    if (current != null) {
      return current;
    }
    if (_loaded && _dataDirectory?.path == dataDirectory.path) {
      return Future<void>.value();
    }
    _dataDirectory = dataDirectory;
    return _loading = _load().whenComplete(() => _loading = null);
  }

  Future<void> reload() async {
    _loaded = false;
    final directory = _dataDirectory;
    if (directory == null) {
      return;
    }
    await load(dataDirectory: directory);
  }

  Future<void> _load() async {
    final directory = _dataDirectory;
    if (directory == null) {
      return;
    }
    if (!_eligibility.allowed) {
      _entries = const <PluginHostEntry>[];
      _installed = const <String, InstalledPluginRecord>{};
      _failures = const <PluginLoadFailure>[];
      FileOpenRegistry.syncPluginOpeners(const <PluginHostEntry>[]);
      _loaded = true;
      notifyListeners();
      return;
    }
    final registry = PluginUiActionRegistry.instance;
    final installer = PluginInstallService(directory);
    try {
      _installed = await installer.listInstalled();
    } catch (error) {
      AppLogger.instance.warn('PluginCatalog', '读取插件安装态失败：$error');
      _installed = const <String, InstalledPluginRecord>{};
    }
    final failures = <PluginLoadFailure>[];
    try {
      _entries = await PluginHost.load(
        dataDirectory: directory,
        registry: registry,
        failures: failures,
        installedComponents: _installedComponentIds(),
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'PluginCatalog',
        '加载插件目录失败',
        error: error,
        stackTrace: stackTrace,
      );
      _entries = const <PluginHostEntry>[];
    }
    _failures = List<PluginLoadFailure>.unmodifiable(failures);
    FileOpenRegistry.syncPluginOpeners(_entries);
    _loaded = true;
    notifyListeners();
  }

  /// 从磁盘安装本地包，成功后刷新统一目录。
  Future<PluginManifest> installFromDirectory(
    String path, {
    bool allowReservedIds = false,
    bool replaceExisting = false,
  }) async {
    _ensureHost();
    final directory = _dataDirectory;
    if (directory == null) {
      throw const PluginInstallException('插件目录尚未初始化');
    }
    final manifest = await PluginInstallService(directory).installFromDirectory(
      path,
      allowReservedIds: allowReservedIds,
      replaceExisting: replaceExisting,
    );
    await reload();
    return manifest;
  }

  Future<void> uninstall(String id) async {
    _ensureHost();
    final directory = _dataDirectory;
    if (directory == null) {
      throw const PluginInstallException('插件目录尚未初始化');
    }
    await NativePluginSupervisor.instance.stopForPlugin(id, reason: '插件卸载');
    await PluginInstallService(directory).uninstall(id);
    await PluginSatelliteGrantStore(directory).revokePlugin(id);
    await reload();
  }

  Future<void> setEnabled(String id, bool enabled) async {
    _ensureHost();
    final directory = _dataDirectory;
    if (directory == null) {
      throw const PluginInstallException('插件目录尚未初始化');
    }
    if (!enabled) {
      await NativePluginSupervisor.instance.stopForPlugin(id, reason: '插件禁用');
    }
    await PluginInstallService(directory).setEnabled(id, enabled);
    await reload();
  }

  /// 当前本机已安装且入口文件齐全的可选组件 id 集合。
  ///
  /// 与 [HostComponentStatus.installed] 同口径：定义是组件、当前平台有制品、
  /// 有安装记录且入口文件存在；用于判定插件的 `requiresComponents` 前置依赖。
  Set<String> _installedComponentIds() {
    final store = AppCatalogRegistry.current;
    if (store == null) {
      return const <String>{};
    }
    final result = <String>{};
    for (final definition in store.definitions) {
      if (!definition.isComponent) {
        continue;
      }
      final artifact = definition.artifactFor(
        store.hostPlatform,
        store.hostArch,
      );
      if (artifact == null) {
        continue;
      }
      final state = store.portableInstaller.readState(
        definition.id,
        definition.version,
      );
      if (state == null) {
        continue;
      }
      final relative = artifact.executable.trim();
      if (relative.isNotEmpty &&
          !File(p.join(state.installDir, relative)).existsSync()) {
        continue;
      }
      result.add(definition.id);
    }
    return result;
  }

  void _ensureHost() {
    if (!_eligibility.allowed) {
      throw PluginInstallException(_eligibility.message);
    }
  }
}
