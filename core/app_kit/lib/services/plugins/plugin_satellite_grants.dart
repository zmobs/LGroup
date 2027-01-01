import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import '../../core/atomic_file.dart';

/// 一次分身运行授权：按 `(pluginId, terminalId)` 记录，不搞全局一次性同意。
///
/// 授权时固化当时的平台、能力白名单与运行身份；后续插件更新如果扩大授权
/// 范围，需要重新确认并由 [PluginSatelliteGrantStore.grant] 覆盖为新范围。
class PluginSatelliteGrant {
  const PluginSatelliteGrant({
    required this.pluginId,
    required this.terminalId,
    required this.platform,
    required this.capabilities,
    required this.privilege,
    required this.grantedAt,
    this.manifestVersion = '',
  });

  final String pluginId;
  final String terminalId;

  /// 目标分身平台 id（linux / macos / windows）。
  final String platform;

  /// 授权的能力白名单；调用未授权能力一律拒绝。
  final List<String> capabilities;

  /// 运行身份：user / root。
  final String privilege;

  final DateTime grantedAt;
  final String manifestVersion;

  bool get requiresRoot => privilege == 'root';

  bool allowsCapability(String capability) =>
      capabilities.contains(capability.trim());

  Map<String, Object?> toJson() => <String, Object?>{
    'pluginId': pluginId,
    'terminalId': terminalId,
    'platform': platform,
    'capabilities': capabilities,
    'privilege': privilege,
    'grantedAt': grantedAt.toUtc().toIso8601String(),
    if (manifestVersion.isNotEmpty) 'manifestVersion': manifestVersion,
  };

  static PluginSatelliteGrant? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final pluginId = '${raw['pluginId'] ?? ''}'.trim();
    final terminalId = '${raw['terminalId'] ?? ''}'.trim();
    final platform = '${raw['platform'] ?? ''}'.trim().toLowerCase();
    final privilege = '${raw['privilege'] ?? 'user'}'.trim().toLowerCase();
    if (pluginId.isEmpty ||
        terminalId.isEmpty ||
        !PluginSatelliteSpec.supportedPlatforms.contains(platform) ||
        !PluginSatelliteSpec.supportedPrivileges.contains(privilege)) {
      return null;
    }
    final rawCapabilities = raw['capabilities'];
    if (rawCapabilities is! List) {
      return null;
    }
    final capabilities = <String>[];
    for (final item in rawCapabilities) {
      final capability = '$item'.trim();
      if (capability.isNotEmpty) {
        capabilities.add(capability);
      }
    }
    if (capabilities.isEmpty) {
      return null;
    }
    final grantedAtRaw = '${raw['grantedAt'] ?? ''}'.trim();
    final grantedAt = DateTime.tryParse(grantedAtRaw);
    if (grantedAt == null) {
      return null;
    }
    return PluginSatelliteGrant(
      pluginId: pluginId,
      terminalId: terminalId,
      platform: platform,
      capabilities: List<String>.unmodifiable(capabilities),
      privilege: privilege,
      grantedAt: grantedAt,
      manifestVersion: '${raw['manifestVersion'] ?? ''}'.trim(),
    );
  }
}

/// 分身授权存储：`<数据目录>/plugins/satellite_grants.json`。
///
/// 只负责持久化与判定，不直接发起远端调用。具体某个平台的分身是否可装，
/// 由调用方拿 [PluginSatelliteGrantStore.grantsFor] 与 manifest 的
/// `satellite.platforms` 匹配，并要求用户明确同意后再 [grant]。
class PluginSatelliteGrantStore {
  PluginSatelliteGrantStore(this.dataDirectory);

  final Directory dataDirectory;

  File get file => File(
    p.join(dataDirectory.path, 'plugins', 'satellite_grants.json'),
  );

  Future<List<PluginSatelliteGrant>> _loadAll() async {
    try {
      if (!await file.exists()) {
        return <PluginSatelliteGrant>[];
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return <PluginSatelliteGrant>[];
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return <PluginSatelliteGrant>[];
      }
      final rawGrants = decoded['grants'];
      if (rawGrants is! List) {
        return <PluginSatelliteGrant>[];
      }
      final grants = <PluginSatelliteGrant>[];
      for (final item in rawGrants) {
        final grant = PluginSatelliteGrant.tryParse(item);
        if (grant != null) {
          grants.add(grant);
        }
      }
      return grants;
    } catch (_) {
      return <PluginSatelliteGrant>[];
    }
  }

  Future<void> _saveAll(List<PluginSatelliteGrant> grants) async {
    final sorted = List<PluginSatelliteGrant>.from(grants)
      ..sort((a, b) {
        final byPlugin = a.pluginId.compareTo(b.pluginId);
        return byPlugin != 0
            ? byPlugin
            : a.terminalId.compareTo(b.terminalId);
      });
    await writeStringAtomically(
      file,
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'schemaVersion': 1,
        'grants': <Object?>[for (final grant in sorted) grant.toJson()],
      }),
    );
  }

  /// 当前插件在各分身上的授权。
  Future<List<PluginSatelliteGrant>> grantsFor(String pluginId) async {
    final all = await _loadAll();
    return <PluginSatelliteGrant>[
      for (final grant in all)
        if (grant.pluginId == pluginId) grant,
    ];
  }

  /// 某分身是否已有该插件的授权。
  Future<PluginSatelliteGrant?> grantFor({
    required String pluginId,
    required String terminalId,
  }) async {
    final grants = await grantsFor(pluginId);
    for (final grant in grants) {
      if (grant.terminalId == terminalId) {
        return grant;
      }
    }
    return null;
  }

  /// 记录用户对某台具体分身的明确同意；平台必须在该 manifest 的
  /// `satellite.platforms` 与 `satellite.capabilities` 范围内。
  Future<PluginSatelliteGrant> grant({
    required PluginManifest manifest,
    required String terminalId,
    required String platform,
  }) async {
    final spec = manifest.satellite;
    if (spec == null) {
      throw ArgumentError('插件「${manifest.id}」未声明 satellite');
    }
    final normalizedTerminal = terminalId.trim();
    if (normalizedTerminal.isEmpty) {
      throw ArgumentError('terminalId 不能为空');
    }
    final normalizedPlatform = platform.trim().toLowerCase();
    if (!spec.platforms.contains(normalizedPlatform)) {
      throw ArgumentError(
        '平台「$platform」不在插件声明的分身平台范围内：${spec.platforms.join('、')}',
      );
    }
    final grants = await _loadAll();
    grants.removeWhere(
      (grant) =>
          grant.pluginId == manifest.id &&
          grant.terminalId == normalizedTerminal,
    );
    final grant = PluginSatelliteGrant(
      pluginId: manifest.id,
      terminalId: normalizedTerminal,
      platform: normalizedPlatform,
      capabilities: List<String>.unmodifiable(spec.capabilities),
      privilege: spec.privilege,
      grantedAt: DateTime.now().toUtc(),
      manifestVersion: manifest.version.toString(),
    );
    grants.add(grant);
    await _saveAll(grants);
    return grant;
  }

  Future<bool> revoke({
    required String pluginId,
    required String terminalId,
  }) async {
    final grants = await _loadAll();
    final before = grants.length;
    grants.removeWhere(
      (grant) =>
          grant.pluginId == pluginId && grant.terminalId == terminalId.trim(),
    );
    if (grants.length == before) {
      return false;
    }
    await _saveAll(grants);
    return true;
  }

  Future<int> revokePlugin(String pluginId) async {
    final grants = await _loadAll();
    final before = grants.length;
    grants.removeWhere((grant) => grant.pluginId == pluginId);
    final removed = before - grants.length;
    if (removed > 0) {
      await _saveAll(grants);
    }
    return removed;
  }

  /// 远端能力调用前的授权判定：必须已按该分身授权，且能力/运行身份未越权。
  Future<bool> permits({
    required String pluginId,
    required String terminalId,
    required String capability,
    String? requiredPrivilege,
  }) async {
    final grant = await grantFor(pluginId: pluginId, terminalId: terminalId);
    if (grant == null || !grant.allowsCapability(capability)) {
      return false;
    }
    if (requiredPrivilege == 'root' && !grant.requiresRoot) {
      return false;
    }
    return true;
  }
}
