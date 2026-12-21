import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../../core/app_info.dart';
import '../../core/app_logger.dart';
import '../../core/terminal_platforms.dart';
import 'plugin_package_assets.dart';
import 'plugin_revocations.dart';
import 'plugin_ui_action_registry.dart';
import 'plugin_descriptor.dart';

/// 插件来自内置包还是数据目录里的已安装包。
enum PluginEntrySource { builtin, installed }

/// 一个可展示的插件：manifest + 已解析的 UI 文档 + 可用性。
///
/// `uiKind=builtin` 的条目来自主终端 [PluginCatalog]，没有 UI 文档，
/// 页面由 `PluginRegistry` 按 [builtinId] 绑定；其余条目渲染包内 `ui.json`。
final class PluginHostEntry {
  const PluginHostEntry({
    required this.manifest,
    required this.source,
    required this.assets,
    this.document,
    this.scriptSource,
    this.cleanup,
    this.principal = const PluginPrincipal(
      pluginId: '',
      trust: PluginTrust.local,
    ),
    this.enabled = true,
    this.disabledReason = '',
    this.issues = const <PluginIssue>[],
  });

  final PluginManifest manifest;
  final PluginEntrySource source;

  /// 这个包里的资源，内置包读 asset，已安装包读数据目录。
  final PluginPackageAssets assets;
  final PluginUiDocument? document;

  /// 包内 QuickJS 入口的源码；没有脚本时为空。
  final String? scriptSource;

  /// 包内 `manifest.cleanup` 指向的清理规则；没有声明时为空。
  final PluginCleanupSpec? cleanup;

  /// 调用方身份与信任级别；动作访问策略按它判定。
  final PluginPrincipal principal;
  final bool enabled;
  final String disabledReason;
  final List<PluginIssue> issues;

  PluginUiKind get uiKind => manifest.uiKind;

  /// 内置 Dart 页面插件的宿主 id（如 `motto`）；其余形态为 null。
  String? get builtinId => manifest.builtinId;

  bool get isBuiltinUi => uiKind == PluginUiKind.builtin;

  /// 页面由包内 QuickJS 返回组件树（`pluginUi.render`）。
  bool get isScriptUi => uiKind == PluginUiKind.script;

  /// 该插件是否带包内脚本（动作由 `main.js` 实现）。
  bool get hasScript =>
      scriptSource != null && manifest.scriptActions.isNotEmpty;

  /// 包内是否存在可执行的 QuickJS 入口（脚本 UI 只需要 render，不要求 actions）。
  bool get hasRuntime => scriptSource != null;

  /// 插件自带的数据大盘面板。
  List<PluginDashboardPanel> get dashboardPanels => manifest.dashboardPanels;

  bool get usable =>
      enabled &&
      (isBuiltinUi || document != null || (isScriptUi && hasRuntime));
}

/// 一个已安装插件加载失败的原因。
///
/// `load` 会把安装态里存在、但 manifest / UI / 脚本损坏的条目收集到
/// [failures]，让插件管理页能解释「插件为什么不见了」，而不是静默跳过。
final class PluginLoadFailure {
  const PluginLoadFailure({
    required this.pluginId,
    required this.version,
    required this.reason,
  });

  final String pluginId;
  final String version;
  final String reason;

  String get describe =>
      version.isEmpty ? '$pluginId：$reason' : '$pluginId v$version：$reason';
}

/// 扫描内置与已安装插件，返回合并后的目录。
///
/// 同 id 时已安装版本更高就覆盖内置；加载失败只影响该插件，不阻塞其他插件。
final class PluginHost {
  const PluginHost._();

  static const String builtinIndexAsset = 'assets/plugins/index.json';

  static Future<List<PluginHostEntry>> load({
    required Directory dataDirectory,
    required PluginUiActionRegistry registry,
    PluginRole? role,
    String? platformId,
    String? appVersion,
    List<PluginLoadFailure>? failures,
  }) async {
    final resolvedRole = role ?? _currentRole();
    final resolvedPlatform = platformId ?? currentTerminalPlatform()?.id;
    final version = PluginVersion.tryParse(appVersion ?? AppInfo.version);

    final entries = <String, PluginHostEntry>{};
    final builtinEntries = await _loadBuiltin(
      registry: registry,
      role: resolvedRole,
      platformId: resolvedPlatform,
      appVersion: version,
    );
    final builtinPackageIds = <String>{
      for (final entry in builtinEntries) entry.manifest.id,
    };
    for (final entry in builtinEntries) {
      entries[entry.manifest.id] = entry;
    }
    final revocations = await PluginRevocationStore(dataDirectory).load();
    for (final entry in await _loadInstalled(
      dataDirectory: dataDirectory,
      registry: registry,
      role: resolvedRole,
      platformId: resolvedPlatform,
      appVersion: version,
      revocations: revocations,
      failures: failures,
    )) {
      final existing = entries[entry.manifest.id];
      if (existing == null ||
          entry.manifest.version >= existing.manifest.version) {
        entries[entry.manifest.id] = entry;
      }
    }

    // 声明式/已安装包接管了某个内置页面时，不再保留同 id 的内置条目。
    final shadowedBuiltinIds = <String>{
      for (final entry in entries.values)
        if (entry.manifest.builtinId != null) entry.manifest.builtinId!,
    };
    for (final descriptor in PluginCatalog.all) {
      final manifestId = _builtinManifestId(descriptor.id);
      if (shadowedBuiltinIds.contains(descriptor.id)) {
        continue;
      }
      final existing = entries[manifestId];
      if (existing != null) {
        // 有内置包的插件已在上面按“已安装版本 >= 内置包版本”合并过，这里不再
        // 用应用版本参与比较。只有纯合成条目才把应用版本当作内置版本。
        final installedIsOlder =
            !builtinPackageIds.contains(manifestId) &&
            existing.source == PluginEntrySource.installed &&
            version != null &&
            existing.manifest.version < version;
        if (!installedIsOlder) {
          continue;
        }
      }
      entries[manifestId] = _builtinEntry(
        descriptor,
        role: resolvedRole,
        platformId: resolvedPlatform,
        appVersion: version,
      );
    }

    final result = entries.values.toList(growable: false)
      ..sort((a, b) => a.manifest.name.compareTo(b.manifest.name));
    return result;
  }

  /// 内置页面插件在市场里的稳定 id；与 `assets/plugins` 包的 id 同一命名空间。
  static String _builtinManifestId(String builtinId) =>
      'com.dobuilder.$builtinId';

  /// 把 `PluginCatalog` 的内置页面插件包装成目录条目。
  ///
  /// 这是「一份目录」的兜底：没有发布声明式包的内置插件仍然出现在插件页、
  /// 插件管理与市场对照里，只是页面走 [PluginRegistry] 的 Dart 实现。
  ///
  /// 合成条目没有独立包版本，这里用应用版本充当内置版本：市场包要覆盖它，
  /// 版本号不能低于应用版本。`assets/plugins` 下存在 manifest 的内置包在
  /// [load] 的合并阶段已按包版本处理，不会走到这条规则。
  static PluginHostEntry _builtinEntry(
    PluginDescriptor descriptor, {
    required PluginRole? role,
    required String? platformId,
    required PluginVersion? appVersion,
  }) {
    final supported = _builtinSupports(
      descriptor.compatibility,
      role: role,
      platformId: platformId,
    );
    final roles = <PluginRole>{
      for (final item in descriptor.compatibility.roles)
        switch (item) {
          TerminalRole.primary => PluginRole.primary,
          TerminalRole.satellite => PluginRole.satellite,
        },
    };
    final manifestId = _builtinManifestId(descriptor.id);
    return PluginHostEntry(
      assets: PluginPackageAssets.asset('assets/plugins/$manifestId'),
      manifest: PluginManifest(
        schemaVersion: PluginManifest.supportedSchemaVersion,
        apiVersion: PluginManifest.supportedApiVersion,
        id: manifestId,
        name: descriptor.title,
        version: appVersion ?? const PluginVersion(0, 0, 0),
        uses: const <String>[],
        uiKind: PluginUiKind.builtin,
        builtinId: descriptor.id,
        description: descriptor.description,
        compatibility: PluginCompatibility(
          roles: roles,
          platforms: descriptor.compatibility.platforms,
        ),
      ),
      source: PluginEntrySource.builtin,
      principal: PluginPrincipal(
        pluginId: manifestId,
        trust: PluginTrust.builtin,
        publisherId: pluginPublisherIdOf(manifestId),
      ),
      enabled: supported,
      disabledReason: supported ? '' : '不支持当前终端或平台',
    );
  }

  static PluginRole? _currentRole() {
    return switch (currentTerminalRole()) {
      TerminalRole.primary => PluginRole.primary,
      TerminalRole.satellite => PluginRole.satellite,
    };
  }

  static Future<List<PluginHostEntry>> _loadBuiltin({
    required PluginUiActionRegistry registry,
    required PluginRole? role,
    required String? platformId,
    required PluginVersion? appVersion,
  }) async {
    final indexRaw = await _readAsset(builtinIndexAsset);
    if (indexRaw == null) {
      return const <PluginHostEntry>[];
    }
    final decoded = _decode(indexRaw);
    final ids = decoded is Map ? decoded['plugins'] : null;
    if (ids is! List) {
      return const <PluginHostEntry>[];
    }
    final result = <PluginHostEntry>[];
    for (final rawId in ids.whereType<String>()) {
      final id = rawId.trim();
      if (id.isEmpty) {
        continue;
      }
      final assets = PluginPackageAssets.asset('assets/plugins/$id');
      final entry = await _loadPackage(
        source: PluginEntrySource.builtin,
        trust: PluginTrust.builtin,
        assets: assets,
        registry: registry,
        role: role,
        platformId: platformId,
        appVersion: appVersion,
        readManifest: () => assets.readText('manifest.json'),
        readFile: assets.readText,
      );
      if (entry != null) {
        result.add(entry);
      }
    }
    return result;
  }

  static Future<List<PluginHostEntry>> _loadInstalled({
    required Directory dataDirectory,
    required PluginUiActionRegistry registry,
    required PluginRole? role,
    required String? platformId,
    required PluginVersion? appVersion,
    required Map<String, PluginRevocation> revocations,
    List<PluginLoadFailure>? failures,
  }) async {
    final indexFile = File(
      '${dataDirectory.path}${Platform.pathSeparator}plugins'
      '${Platform.pathSeparator}installed.json',
    );
    if (!await indexFile.exists()) {
      return const <PluginHostEntry>[];
    }
    final raw = await _readFile(indexFile);
    if (raw == null) {
      return const <PluginHostEntry>[];
    }
    final decoded = _decode(raw);
    if (decoded is! Map) {
      return const <PluginHostEntry>[];
    }
    final plugins = decoded['plugins'];
    if (plugins is! Map) {
      return const <PluginHostEntry>[];
    }
    final result = <PluginHostEntry>[];
    for (final entry in plugins.entries) {
      final id = entry.key;
      final record = entry.value;
      if (id is! String || record is! Map) {
        continue;
      }
      final version = record['version'];
      if (version is! String || version.trim().isEmpty) {
        failures?.add(
          PluginLoadFailure(pluginId: id, version: '', reason: '安装记录缺少版本号'),
        );
        continue;
      }
      final directory = Directory(
        '${dataDirectory.path}${Platform.pathSeparator}plugins'
        '${Platform.pathSeparator}$id${Platform.pathSeparator}$version',
      );
      final assets = PluginPackageAssets.directory(directory);
      var invalidReason = '';
      final loaded = await _loadPackage(
        source: PluginEntrySource.installed,
        trust: _installedTrust(record),
        assets: assets,
        registry: registry,
        role: role,
        platformId: platformId,
        appVersion: appVersion,
        readManifest: () => assets.readText('manifest.json'),
        readFile: assets.readText,
        onInvalid: (reason) => invalidReason = reason,
      );
      if (loaded == null) {
        failures?.add(
          PluginLoadFailure(
            pluginId: id,
            version: version,
            reason: invalidReason.isEmpty ? '插件包无效' : invalidReason,
          ),
        );
        continue;
      }
      final revocation = revocations[PluginRevocation.keyFor(id, version)];
      final enabled = record['enabled'] != false;
      if (revocation != null) {
        result.add(
          PluginHostEntry(
            manifest: loaded.manifest,
            source: loaded.source,
            assets: loaded.assets,
            document: loaded.document,
            scriptSource: loaded.scriptSource,
            cleanup: loaded.cleanup,
            principal: loaded.principal,
            enabled: false,
            disabledReason: revocation.reason.isEmpty
                ? '该版本已被市场撤销'
                : '该版本已被市场撤销：${revocation.reason}',
            issues: loaded.issues,
          ),
        );
        continue;
      }
      result.add(
        enabled
            ? loaded
            : PluginHostEntry(
                manifest: loaded.manifest,
                source: loaded.source,
                assets: loaded.assets,
                document: loaded.document,
                scriptSource: loaded.scriptSource,
                cleanup: loaded.cleanup,
                principal: loaded.principal,
                enabled: false,
                disabledReason: '已在插件安装态里停用',
                issues: loaded.issues,
              ),
      );
    }
    return result;
  }

  /// 安装态记录 → 信任级别。
  ///
  /// `channel=official` 由保留命名空间安装通道写入；`source=market` 覆盖普通
  /// 市场插件。两者都没有时按本地安装处理，不能调用系统级动作。
  static PluginTrust _installedTrust(Object? record) {
    if (record is! Map) {
      return PluginTrust.local;
    }
    final channel = record['channel'];
    final source = record['source'];
    if (channel == 'official' || channel == 'market' || source == 'market') {
      return PluginTrust.market;
    }
    return PluginTrust.local;
  }

  static Future<PluginHostEntry?> _loadPackage({
    required PluginEntrySource source,
    required PluginTrust trust,
    required PluginPackageAssets assets,
    required PluginUiActionRegistry registry,
    required PluginRole? role,
    required String? platformId,
    required PluginVersion? appVersion,
    required Future<String?> Function() readManifest,
    required Future<String?> Function(String path) readFile,
    void Function(String reason)? onInvalid,
  }) async {
    final manifestRaw = await readManifest();
    if (manifestRaw == null) {
      onInvalid?.call('缺少 manifest.json');
      return null;
    }
    final manifestResult = parsePluginManifest(_decode(manifestRaw));
    final manifest = manifestResult.value;
    if (manifest == null || manifestResult.hasErrors) {
      final reason = summarizeIssues(manifestResult.issues);
      AppLogger.instance.warn('PluginHost', '插件 manifest 无效：$reason');
      onInvalid?.call('manifest 校验失败：$reason');
      return null;
    }

    final permissions = manifest.permissions.toSet();
    final principal = PluginPrincipal(
      pluginId: manifest.id,
      trust: trust,
      publisherId: pluginPublisherIdOf(manifest.id),
      capabilities: permissions,
    );

    PluginUiDocument? document;
    String? scriptSource;
    PluginCleanupSpec? cleanup;
    var enabled = true;
    var reason = '';
    final issues = <PluginIssue>[...manifestResult.issues];

    final cleanupPath = manifest.cleanupPath;
    if (cleanupPath != null) {
      final cleanupRaw = await readFile(cleanupPath);
      if (cleanupRaw == null) {
        enabled = false;
        reason = '缺少清理规则 $cleanupPath';
      } else {
        final cleanupResult = parsePluginCleanupSpec(_decode(cleanupRaw));
        cleanup = cleanupResult.value;
        issues.addAll(cleanupResult.issues);
        if (cleanup == null || cleanupResult.hasErrors) {
          enabled = false;
          reason = '清理规则无效';
        }
      }
    }

    switch (manifest.uiKind) {
      case PluginUiKind.builtin:
        if (manifest.builtinId == null) {
          enabled = false;
          reason = '缺少 builtinId';
        }
      case PluginUiKind.declarative:
        {
          final uiPath = manifest.uiPath;
          final uiRaw = uiPath == null ? null : await readFile(uiPath);
          if (uiRaw == null) {
            enabled = false;
            reason = '缺少 UI 文档 ${uiPath ?? ''}';
            break;
          }
          final uiResult = parsePluginUiDocument(
            _decode(uiRaw),
            allowedActions: <String>{
              ...manifest.uses,
              ...manifest.scriptActions,
            },
          );
          document = uiResult.value;
          issues.addAll(uiResult.issues);
          if (document == null) {
            enabled = false;
            reason = 'UI 文档无效';
            break;
          }
          final runtimePath = manifest.runtimePath;
          if (runtimePath == null) {
            break;
          }
          scriptSource = await readFile(runtimePath);
          if (scriptSource == null) {
            enabled = false;
            reason = '缺少脚本入口 $runtimePath';
          }
        }
      case PluginUiKind.script:
        {
          final runtimePath = manifest.runtimePath;
          if (runtimePath == null) {
            enabled = false;
            reason = '缺少脚本入口';
            break;
          }
          scriptSource = await readFile(runtimePath);
          if (scriptSource == null) {
            enabled = false;
            reason = '缺少脚本入口 $runtimePath';
          }
        }
      case PluginUiKind.web:
        enabled = false;
        reason = 'Web 插件尚未支持（等原生/脚本运行时 S6）';
    }
    if (enabled &&
        !manifest.compatibility.supports(role: role, platformId: platformId)) {
      enabled = false;
      reason = '不支持当前终端或平台';
    }
    if (enabled) {
      final missing = manifest.uses
          .where((action) => !registry.supports(action))
          .toList(growable: false);
      if (missing.isNotEmpty) {
        enabled = false;
        reason = '动作未注册：${missing.join('、')}';
      }
      final denied = <String>[];
      for (final action in manifest.uses) {
        final spec = pluginHostActionById(action);
        if (spec == null || !registry.supports(action)) {
          continue;
        }
        final decision = evaluatePluginActionAccess(
          access: spec.access,
          principal: principal,
          exposure: PluginExposure.ui,
          requiredPermissions: registry.permissionsFor(action),
          declaredPermissions: permissions,
          actionId: action,
        );
        if (!decision.allowed) {
          denied.add('$action（${decision.message}）');
        }
      }
      if (denied.isNotEmpty) {
        enabled = false;
        reason = '动作权限不足：${denied.join('、')}';
      }
    }
    final missingPermissions = <String>{};
    for (final action in manifest.uses) {
      for (final permission in registry.permissionsFor(action)) {
        if (!permissions.contains(permission)) {
          missingPermissions.add(permission);
        }
      }
    }
    if (missingPermissions.isNotEmpty) {
      final sorted = missingPermissions.toList()..sort();
      issues.add(
        PluginIssue(
          'manifest.permissions',
          '宿主动作需要权限「${sorted.join('、')}」，但 manifest 未声明，'
              '对应动作会被拒绝',
          severity: PluginIssueSeverity.warning,
        ),
      );
    }
    if (enabled &&
        manifest.minAppVersion != null &&
        appVersion != null &&
        appVersion < manifest.minAppVersion!) {
      enabled = false;
      reason = '需要更新的应用版本（≥ ${manifest.minAppVersion}）';
    }

    return PluginHostEntry(
      manifest: manifest,
      source: source,
      assets: assets,
      document: document,
      scriptSource: scriptSource,
      cleanup: cleanup,
      principal: principal,
      enabled: enabled,
      disabledReason: reason,
      issues: issues,
    );
  }

  /// 内置页面的兼容性与 [TerminalCompatibility.supports] 保持同一口径。
  static bool _builtinSupports(
    TerminalCompatibility compatibility, {
    required PluginRole? role,
    required String? platformId,
  }) {
    if (compatibility.roles.isNotEmpty) {
      final mapped = switch (role) {
        PluginRole.primary => TerminalRole.primary,
        PluginRole.satellite => TerminalRole.satellite,
        null => null,
      };
      if (mapped == null || !compatibility.roles.contains(mapped)) {
        return false;
      }
    }
    if (compatibility.platforms.isNotEmpty) {
      final id = platformId?.trim() ?? '';
      if (id.isEmpty || !compatibility.platforms.contains(id)) {
        return false;
      }
    }
    return true;
  }

  static Object? _decode(String raw) {
    try {
      return jsonDecode(raw);
    } catch (error) {
      AppLogger.instance.warn('PluginHost', '插件 JSON 解析失败：$error');
      return null;
    }
  }

  static Future<String?> _readAsset(String path) async {
    try {
      return await rootBundle.loadString(path);
    } catch (error) {
      AppLogger.instance.debug('PluginHost', '读取内置插件资源失败 $path：$error');
      return null;
    }
  }

  static Future<String?> _readFile(File file) async {
    try {
      if (!await file.exists()) {
        return null;
      }
      return await file.readAsString();
    } catch (error) {
      AppLogger.instance.warn('PluginHost', '读取插件文件失败 ${file.path}：$error');
      return null;
    }
  }
}
