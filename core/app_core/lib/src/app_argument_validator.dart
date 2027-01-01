/// 应用调用参数校验：与 AppInvoker.validate 共用同一套 JSON Schema 规则。
///
/// 独立导出给只需要「按动作参数 schema 校验入参」的调用方使用，不依赖
/// AppInvokeSpec 实例；未知的 `x-lgroup` 等扩展键按忽略处理。
library;

/// 按 [parameters]（JSON Schema，`type: object`）校验 [args]；返回错误文案
/// 或 null 表示通过。
String? validateInvokeArguments(
  Map<String, dynamic> parameters,
  Map<String, dynamic> args,
) {
  return validateInvokeArgumentsWithRules(
    parameters,
    args,
    actionId: '',
    maxArgLength: 512,
  );
}

/// 内部完整版：允许调用方传入动作 id（用于错误文案）、字符串长度兜底与
/// 白名单解析，供 [AppInvoker.validate] 复用，保证两处行为一致。
String? validateInvokeArgumentsWithRules(
  Map<String, dynamic> parameters,
  Map<String, dynamic> args, {
  required String actionId,
  required int maxArgLength,
  Set<String> Function(String key)? allowedValuesFor,
}) {
  final label = actionId.isEmpty ? '动作' : actionId;
  final schema = parameters;
  if (schema['type'] != 'object') {
    return '$label 的参数定义无效';
  }
  final properties = schema['properties'];
  if (properties is! Map) {
    return '$label 的参数定义无效';
  }
  final allowed = properties.keys.whereType<String>().toSet();
  for (final key in args.keys) {
    if (!allowed.contains(key)) {
      return '不支持的参数：$key';
    }
  }
  final required = schema['required'];
  if (required is List) {
    for (final key in required) {
      if (key is String && !args.containsKey(key)) {
        return '缺少必填参数：$key';
      }
    }
  }

  Set<String> resolveAllowed(String key) {
    if (allowedValuesFor != null) {
      return allowedValuesFor(key);
    }
    return _schemaAllowedValues(properties, key);
  }

  for (final entry in args.entries) {
    final key = entry.key;
    final raw = properties[key];
    if (raw is! Map) {
      return '参数 $key 没有有效定义';
    }
    final error = _validateValue(
      key,
      entry.value,
      raw,
      maxArgLength: maxArgLength,
      allowedValues: resolveAllowed(key),
    );
    if (error != null) {
      return error;
    }
  }
  return null;
}

Set<String> _schemaAllowedValues(Map<dynamic, dynamic> properties, String key) {
  final schema = properties[key];
  if (schema is! Map) {
    return const <String>{};
  }
  final values = schema['enum'];
  if (values is List) {
    return values.whereType<String>().toSet();
  }
  final items = schema['items'];
  if (items is Map && items['enum'] is List) {
    return (items['enum'] as List).whereType<String>().toSet();
  }
  return const <String>{};
}

String? _validateValue(
  String key,
  Object? value,
  Map<dynamic, dynamic> schema, {
  required int maxArgLength,
  required Set<String> allowedValues,
}) {
  final type = schema['type'];
  switch (type) {
    case 'string':
      if (value is! String) {
        return '$key 必须是字符串';
      }
      final limit = _intLimit(schema['maxLength']) ?? maxArgLength;
      if (value.length > limit) {
        return '$key 最多 $limit 字';
      }
      final min = _intLimit(schema['minLength']);
      if (min != null && value.length < min) {
        return '$key 至少 $min 字';
      }
      final pattern = schema['pattern'];
      if (pattern is String && RegExp(pattern).hasMatch(value) == false) {
        return '$key 格式不正确';
      }
      if (allowedValues.isNotEmpty && !allowedValues.contains(value)) {
        return '$key 只能取：${allowedValues.join('、')}';
      }
      return null;

    case 'integer':
      if (value is! num || value.toDouble() != value.toInt().toDouble()) {
        return '$key 必须是整数';
      }
      final min = _intLimit(schema['minimum']);
      final max = _intLimit(schema['maximum']);
      if (min != null && value.toInt() < min) {
        return '$key 不能小于 $min';
      }
      if (max != null && value.toInt() > max) {
        return '$key 不能大于 $max';
      }
      return null;

    case 'array':
      if (value is! List) {
        return '$key 必须是数组';
      }
      final maxItems = _intLimit(schema['maxItems']);
      if (maxItems != null && value.length > maxItems) {
        return '$key 最多 $maxItems 项';
      }
      for (final item in value) {
        if (item is! String) {
          return '$key 的每一项必须是字符串';
        }
        if (allowedValues.isNotEmpty && !allowedValues.contains(item)) {
          return '$key 包含不支持的值：$item';
        }
        if (item.length > maxArgLength) {
          return '$key 的项过长';
        }
      }
      return null;

    case 'boolean':
      if (value is! bool) {
        return '$key 必须是布尔值';
      }
      return null;

    default:
      return '暂不支持的参数类型：$type';
  }
}

int? _intLimit(Object? value) => value is num ? value.toInt() : null;
