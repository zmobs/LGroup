import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:dobuilder_chat_core/dobuilder_chat_core.dart';

/// 把房间里的设备能力快照合并成一份「能力手册」目录。
///
/// 主力端没有本机 daemon 的 cube 目录，但 `device_status` 已经带了每台设备
/// 上报的能力与参数 Schema；这里按 canonical id 去重，同一能力只要有一台终端
/// 可用就算可用，并保留不可用原因。旧客户端没有 `capabilitySpecs` 时结果为空。
///
/// 平台兼容性两个维度：
/// - 第一维 [CapabilityHostRole]：设备角色（主终端 / 分身）；web 端不执行 cube 能力，忽略；
/// - 第二维 [CapabilitySpec.platforms]：优先采用能力自声明的平台列表；老客户端没声明时
///   回落为上报该能力的设备平台并集。
/// 同一能力由多台设备上报时取并集，缺任一维时按「两端 / 全平台」兜底展示。
List<Map<String, dynamic>> capabilityCatalogFromDevices(
  Iterable<ChatDeviceStatus> devices,
) {
  final byId = <String, Map<String, dynamic>>{};
  final rolesById = <String, Set<CapabilityHostRole>>{};
  final declaredPlatformsById = <String, Set<String>>{};
  final devicePlatformsById = <String, Set<String>>{};
  for (final device in devices) {
    final enabled = device.capabilities.toSet();
    final role = switch (device.kind) {
      ChatDeviceKind.primary => CapabilityHostRole.primary,
      ChatDeviceKind.satellite => CapabilityHostRole.satellite,
      ChatDeviceKind.web => null,
    };
    final platform = device.platform.trim().toLowerCase();
    for (final spec in device.capabilitySpecs) {
      final id = spec.id.trim();
      if (id.isEmpty) {
        continue;
      }
      if (role != null) {
        rolesById.putIfAbsent(id, () => <CapabilityHostRole>{}).add(role);
      }
      if (platform.isNotEmpty) {
        devicePlatformsById.putIfAbsent(id, () => <String>{}).add(platform);
      }
      for (final declared in spec.platforms) {
        final value = declared.trim().toLowerCase();
        if (value.isNotEmpty) {
          declaredPlatformsById.putIfAbsent(id, () => <String>{}).add(value);
        }
      }
      final platformSupported = spec.supportsPlatform(platform);
      final enabledOnDevice = enabled.contains(id);
      final available = device.online && enabledOnDevice && platformSupported;
      final reason = available
          ? CapabilityErrorCodes.ok
          : (!platformSupported && enabledOnDevice)
          ? CapabilityErrorCodes.unsupportedPlatform
          : 'offline';
      final hint = available
          ? null
          : (!platformSupported && enabledOnDevice)
          ? '设备 ${device.name}（${platform.isEmpty ? '未知平台' : platform}）不支持这项能力'
          : '设备 ${device.name} 离线或没有开放这项能力';
      final entry = <String, dynamic>{
        'spec': _specJson(spec),
        'execution': CapabilityExecution.local.wire,
        'availability': <String, dynamic>{
          'available': available,
          'reason': reason,
          'hint': ?hint,
        },
      };
      final existing = byId[id];
      if (existing == null ||
          (available &&
              existing['availability'] is Map &&
              (existing['availability'] as Map)['available'] != true)) {
        byId[id] = entry;
      }
    }
  }
  // 兼容维度按 id 取并集写回胜出的那条 spec；能力自声明优先，老客户端回落设备平台。
  // 一台设备都没标时留空，由 UI/文档按「两端通用 / 全部平台」兜底渲染。
  for (final entry in byId.values) {
    final spec = entry['spec'];
    if (spec is! Map) {
      continue;
    }
    final id = '${spec['id']}';
    final roles = rolesById[id];
    if (roles != null && roles.isNotEmpty) {
      spec['hostRoles'] = <String>[for (final role in roles) role.wire];
    }
    final declared = declaredPlatformsById[id];
    final platforms = declared != null && declared.isNotEmpty
        ? declared
        : devicePlatformsById[id];
    if (platforms != null && platforms.isNotEmpty) {
      spec['platforms'] = platforms.toList()..sort();
    }
  }
  return byId.values.toList();
}

Map<String, dynamic> _specJson(ChatCapabilitySpec spec) {
  final description = spec.description.trim();
  return <String, dynamic>{
    'id': spec.id,
    'namespace': _namespaceOf(spec.id),
    'trust': 'firstParty',
    'title': _titleOf(description, spec.id),
    'summary': description.length > 160
        ? '${description.substring(0, 157)}…'
        : (description.isEmpty ? spec.id : description),
    'description': description,
    'parameters': spec.parameters,
    'errors': const <String>[CapabilityErrorCodes.failed],
    'risk': spec.risk,
    'write': spec.write,
    'version': '1.0.0',
    'exposures': const <String>['cli', 'ui'],
  };
}

String _namespaceOf(String id) {
  final dot = id.indexOf('.');
  if (dot <= 0) {
    return 'builtin';
  }
  final prefix = id.substring(0, dot);
  return switch (prefix) {
    'system' || 'notify' => 'os',
    'vault' || 'diary' || 'music' || 'library' => 'data',
    'project' || 'git' => 'runtime',
    'tasks' => 'device',
    _ => prefix,
  };
}

String _titleOf(String description, String fallback) {
  final stop = description.indexOf(RegExp('[。；;\\n]'));
  final head = stop > 0 ? description.substring(0, stop) : description;
  if (head.isEmpty) {
    return fallback;
  }
  return head.length > 24 ? '${head.substring(0, 24)}…' : head;
}
