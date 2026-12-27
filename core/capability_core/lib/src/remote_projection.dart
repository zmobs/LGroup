import 'canonical_capability_ids.dart';
import 'capability_registry.dart';

/// auth 帧的能力投影：cube 目录是唯一真源，不再由旧能力表另组装一份 spec。
class RemoteCapabilityProjection {
  const RemoteCapabilityProjection({
    required this.capabilities,
    required this.writeCapabilities,
    required this.capabilitySpecs,
  });

  final List<String> capabilities;
  final List<String> writeCapabilities;
  final List<Map<String, dynamic>> capabilitySpecs;

  Map<String, Object?> toAuthFrameFields() => <String, Object?>{
    'capabilities': capabilities,
    'writeCapabilities': writeCapabilities,
    'capabilitySpecs': capabilitySpecs,
  };
}

/// 把 cube 目录投影成协议 v2 的 auth 帧结构。
///
/// [actionsByCapability] 供元动作（如 `app.invoke`）注入动态子动作索引；
/// [descriptionsByCapability] 允许宿主覆盖描述（如客户端的 240 字紧凑索引）。
/// 除这两个动态注入点外，id / 说明 / 参数 / 写标记 / 风险都只读 canonical 描述符。
RemoteCapabilityProjection projectCapabilitiesForRemote(
  CapabilityHost host, {
  Map<String, List<Map<String, dynamic>>> actionsByCapability =
      const <String, List<Map<String, dynamic>>>{},
  Map<String, String> descriptionsByCapability = const <String, String>{},
  Map<String, Map<String, dynamic>> extrasByCapability =
      const <String, Map<String, dynamic>>{},
}) {
  final capabilities = <String>[];
  final writeCapabilities = <String>[];
  final specs = <Map<String, dynamic>>[];
  for (final descriptor in host.registry.sorted()) {
    final spec = descriptor.spec;
    final id = canonicalCapabilityId(spec.id);
    capabilities.add(id);
    if (spec.write) {
      writeCapabilities.add(id);
    }
    final subActions = actionsByCapability[id];
    specs.add(<String, dynamic>{
      'id': id,
      'description':
          descriptionsByCapability[id] ??
          (spec.summary.isNotEmpty ? spec.summary : spec.description),
      'write': spec.write,
      'risk': spec.risk.wire,
      'parameters': spec.parameters,
      'platforms': spec.platforms.toList()..sort(),
      if (subActions != null && subActions.isNotEmpty) 'actions': subActions,
      ...?extrasByCapability[id],
    });
  }
  return RemoteCapabilityProjection(
    capabilities: capabilities,
    writeCapabilities: writeCapabilities,
    capabilitySpecs: specs,
  );
}
