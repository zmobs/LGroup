import 'metric_value.dart';

/// 指标的值类型，用于校验写入值与展示层选择格式。
enum MetricKind { boolean, integer, number, string }

/// 一条指标的静态描述。
///
/// [id] 稳定且全局唯一，约定 `<owner>.<name>`（例如 `vault.unlocked`）；
/// 跨模块、CLI、插件只认 id，不改写中文标签。
class MetricDescriptor {
  const MetricDescriptor({
    required this.id,
    required this.owner,
    required this.label,
    this.description = '',
    required this.kind,
    this.exposeToPlugins = false,
  });

  /// 稳定标识，例如 `vault.unlocked`。
  final String id;

  /// 归属模块（`vault` / `task` / `backup` / ...）；同一 owner 可整体注销。
  final String owner;

  /// 中文展示名，只用于界面与日志。
  final String label;

  /// 一句话说明，供调试页/未来插件目录展示。
  final String description;

  final MetricKind kind;

  /// 是否面向插件公开；本期全部为 false，只预留权限出口。
  final bool exposeToPlugins;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'owner': owner,
      'label': label,
      'description': description,
      'kind': kind.name,
      'exposeToPlugins': exposeToPlugins,
    };
  }
}

/// 某一时刻的指标快照。
class MetricSnapshot {
  const MetricSnapshot({
    required this.descriptor,
    required this.value,
    required this.updatedAt,
    required this.revision,
  });

  final MetricDescriptor descriptor;
  final MetricValue value;
  final DateTime updatedAt;

  /// 每次值变化（或来源替换）递增；相等值重复上报不递增。
  final int revision;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      ...descriptor.toJson(),
      'value': value.toJson(),
      'updatedAt': updatedAt.toIso8601String(),
      'revision': revision,
    };
  }
}

/// 一条指标变化事件。
class MetricChange {
  const MetricChange({
    required this.id,
    required this.previous,
    required this.current,
  });

  final String id;
  final MetricValue? previous;
  final MetricSnapshot current;
}
