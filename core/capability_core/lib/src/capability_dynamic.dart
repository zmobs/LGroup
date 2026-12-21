import 'dart:convert';

import 'capability_spec.dart';

/// 单条动态绑定的字节上限；超出按不可用处理，避免设备把目录撑爆。
const int kMaxCapabilityDynamicBytes = 8 * 1024;

/// 运行期动态绑定：只允许在静态字典之上「收窄」。
///
/// 静态 `CapabilitySpec` 描述稳定契约；安装状态、账号启用清单、平台差异等
/// 随连接变化的部分放在这里，不参与 `catalogVersion`。
class CapabilityDynamicBinding {
  const CapabilityDynamicBinding({
    required this.id,
    this.parametersDelta,
    this.available,
    this.reason = '',
    this.availableActions = const <String>{},
  });

  /// canonical capability id。
  final String id;

  /// 参数收窄：只允许子集 enum、更严格的上下限与补充必填项。
  final Map<String, dynamic>? parametersDelta;

  /// 覆盖静态可用性；只允许把「可用」改成「不可用」。
  final bool? available;

  /// 不可用原因码；为空时沿用静态可用性的原因。
  final String reason;

  /// 保留字段：复合能力（如未来的动态动作包）的可用子动作。
  ///
  /// 当前 canonical 能力都是「一动作一 id」，这里默认不填，避免与静态目录重复。
  final Set<String> availableActions;

  bool get isEmpty =>
      parametersDelta == null &&
      available == null &&
      reason.isEmpty &&
      availableActions.isEmpty;

  int get byteLength => utf8.encode(jsonEncode(toJson())).length;

  bool get tooLarge => byteLength > kMaxCapabilityDynamicBytes;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    if (parametersDelta != null) 'parametersDelta': parametersDelta,
    if (available != null) 'available': available,
    if (reason.isNotEmpty) 'reason': reason,
    if (availableActions.isNotEmpty)
      'availableActions': availableActions.toList()..sort(),
  };

  factory CapabilityDynamicBinding.fromJson(Map<String, dynamic> json) {
    final rawDelta = json['parametersDelta'];
    final rawActions = json['availableActions'];
    return CapabilityDynamicBinding(
      id: '${json['id'] ?? ''}'.trim(),
      parametersDelta: rawDelta is Map
          ? <String, dynamic>{
              for (final entry in rawDelta.entries) '${entry.key}': entry.value,
            }
          : null,
      available: json['available'] is bool ? json['available'] as bool : null,
      reason: '${json['reason'] ?? ''}'.trim(),
      availableActions: <String>{
        for (final raw in rawActions is List ? rawActions : const <Object?>[])
          if ('$raw'.trim().isNotEmpty) '$raw'.trim(),
      },
    );
  }

  /// 校验绑定是否合法；返回问题列表，空表示通过。
  List<String> validate(CapabilitySpec spec) {
    final issues = <String>[];
    if (id != spec.id) {
      issues.add('动态绑定 id 与能力不一致：$id != ${spec.id}');
    }
    if (tooLarge) {
      issues.add(
        '动态绑定超过 ${kMaxCapabilityDynamicBytes ~/ 1024} KiB（$byteLength 字节）',
      );
    }
    final delta = parametersDelta;
    if (delta != null) {
      _validateDelta(spec.parameters, delta, '', issues);
    }
    return issues;
  }

  /// 把收窄后的参数合并到基线 Schema；调用前应先 [validate]。
  Map<String, dynamic> applyParameters(CapabilitySpec spec) {
    final delta = parametersDelta;
    if (delta == null) {
      return spec.parameters;
    }
    return _merge(spec.parameters, delta);
  }

  void _validateDelta(
    Map<String, dynamic> base,
    Map<String, dynamic> delta,
    String path,
    List<String> issues,
  ) {
    for (final entry in delta.entries) {
      final key = '${entry.key}';
      final value = entry.value;
      final at = path.isEmpty ? key : '$path.$key';
      switch (key) {
        case 'properties':
          if (value is! Map) {
            issues.add('$at 必须是对象');
            continue;
          }
          final baseProperties = base['properties'];
          final properties = baseProperties is Map
              ? baseProperties
              : const <String, dynamic>{};
          for (final property in value.entries) {
            final name = '${property.key}';
            final baseProperty = properties[name];
            if (baseProperty is! Map) {
              issues.add('$at.$name 不在基线 Schema 里');
              continue;
            }
            final child = property.value;
            if (child is! Map) {
              issues.add('$at.$name 必须是对象');
              continue;
            }
            _validateDelta(
              <String, dynamic>{
                for (final item in baseProperty.entries)
                  '${item.key}': item.value,
              },
              <String, dynamic>{
                for (final item in child.entries) '${item.key}': item.value,
              },
              '$at.$name',
              issues,
            );
          }
          break;
        case 'required':
          if (value is! List) {
            issues.add('$at 必须是数组');
            continue;
          }
          final baseRequired = <String>{
            for (final raw
                in base['required'] is List
                    ? base['required'] as List
                    : const <Object?>[])
              '$raw',
          };
          final nextRequired = <String>{for (final raw in value) '$raw'};
          if (!baseRequired.difference(nextRequired).isEmpty) {
            issues.add(
              '$at 不能放宽必填项：${baseRequired.difference(nextRequired).join('、')}',
            );
          }
          break;
        case 'enum':
          if (value is! List) {
            issues.add('$at 必须是数组');
            continue;
          }
          final baseEnum = base['enum'];
          if (baseEnum is List) {
            final allowed = <String>{for (final raw in baseEnum) '$raw'};
            for (final raw in value) {
              if (!allowed.contains('$raw')) {
                issues.add('$at 不能新增枚举值：$raw');
              }
            }
          }
          break;
        case 'minimum':
        case 'minLength':
        case 'minItems':
          final baseValue = base[key];
          if (value is! num) {
            issues.add('$at 必须是数字');
            continue;
          }
          if (baseValue is num && value < baseValue) {
            issues.add('$at 不能放宽下限：$value < $baseValue');
          }
          break;
        case 'maximum':
        case 'maxLength':
        case 'maxItems':
          final baseValue = base[key];
          if (value is! num) {
            issues.add('$at 必须是数字');
            continue;
          }
          if (baseValue is num && value > baseValue) {
            issues.add('$at 不能放宽上限：$value > $baseValue');
          }
          break;
        default:
          if (_canonicalEncode(base[key]) != _canonicalEncode(value)) {
            issues.add('$at 不允许在动态绑定里改写（只允许收窄）');
          }
      }
    }
  }

  Map<String, dynamic> _merge(
    Map<String, dynamic> base,
    Map<String, dynamic> delta,
  ) {
    final merged = <String, dynamic>{
      for (final entry in base.entries) '${entry.key}': entry.value,
    };
    for (final entry in delta.entries) {
      final key = '${entry.key}';
      final value = entry.value;
      if (key == 'properties' && value is Map && merged['properties'] is Map) {
        final baseProperties = merged['properties'] as Map;
        final properties = <String, dynamic>{
          for (final item in baseProperties.entries) '${item.key}': item.value,
        };
        for (final item in value.entries) {
          final name = '${item.key}';
          final baseProperty = properties[name];
          final child = item.value;
          if (baseProperty is Map && child is Map) {
            properties[name] = _merge(
              <String, dynamic>{
                for (final field in baseProperty.entries)
                  '${field.key}': field.value,
              },
              <String, dynamic>{
                for (final field in child.entries) '${field.key}': field.value,
              },
            );
          } else {
            properties[name] = child;
          }
        }
        merged['properties'] = properties;
        continue;
      }
      merged[key] = value;
    }
    return merged;
  }
}

String _canonicalEncode(Object? value) {
  if (value is Map) {
    final keys = <String>[for (final key in value.keys) '$key']..sort();
    return '{${keys.map((key) => '${jsonEncode(key)}:${_canonicalEncode(value[key])}').join(',')}}';
  }
  if (value is List) {
    return '[${value.map(_canonicalEncode).join(',')}]';
  }
  return jsonEncode(value);
}
