/// 最小 JSON-Schema 子集校验器（服务端权威校验，客户端测试复用）。
///
/// 支持：`type`、`required`、`properties`、`additionalProperties: false`、
/// `enum`、`minLength` / `maxLength`、`minimum` / `maximum`、数组 `items`。
/// 类型支持 string / integer / number / boolean / object / array。
String? validateCtlArgs(
  Map<String, Object?> schema,
  Map<String, Object?> args,
) {
  return _validateObject(schema, args, path: '');
}

String? _validateObject(
  Map<String, Object?> schema,
  Map<String, Object?> value, {
  required String path,
}) {
  final requiredRaw = schema['required'];
  if (requiredRaw is List) {
    for (final item in requiredRaw) {
      if (item is String && !value.containsKey(item)) {
        return '缺少必填参数：${_join(path, item)}';
      }
    }
  }
  final propertiesRaw = schema['properties'];
  final properties = propertiesRaw is Map
      ? propertiesRaw.cast<String, Object?>()
      : const <String, Object?>{};
  if (schema['additionalProperties'] == false) {
    for (final key in value.keys) {
      if (!properties.containsKey(key)) {
        return '不支持的参数：${_join(path, key)}';
      }
    }
  }
  for (final entry in value.entries) {
    final propSchemaRaw = properties[entry.key];
    if (propSchemaRaw is! Map) {
      continue;
    }
    final error = _validateValue(
      propSchemaRaw.cast<String, Object?>(),
      entry.value,
      path: _join(path, entry.key),
    );
    if (error != null) {
      return error;
    }
  }
  return null;
}

String? _validateValue(
  Map<String, Object?> schema,
  Object? value, {
  required String path,
}) {
  if (value == null) {
    return schema['nullable'] == true ? null : '参数不能为空：$path';
  }
  final type = schema['type'];
  if (type is String) {
    final typeError = _checkType(type, value, path);
    if (typeError != null) {
      return typeError;
    }
  }
  final enumRaw = schema['enum'];
  if (enumRaw is List && !enumRaw.contains(value)) {
    return '参数取值不在允许范围：$path';
  }
  if (value is String) {
    final minLength = schema['minLength'];
    if (minLength is int && value.length < minLength) {
      return '参数长度不足：$path（至少 $minLength）';
    }
    final maxLength = schema['maxLength'];
    if (maxLength is int && value.length > maxLength) {
      return '参数过长：$path（最多 $maxLength）';
    }
    final pattern = schema['pattern'];
    if (pattern is String && pattern.isNotEmpty) {
      if (!RegExp(pattern).hasMatch(value)) {
        return '参数格式不正确：$path';
      }
    }
  }
  if (value is num) {
    final minimum = schema['minimum'];
    if (minimum is num && value < minimum) {
      return '参数小于最小值：$path（最小 $minimum）';
    }
    final maximum = schema['maximum'];
    if (maximum is num && value > maximum) {
      return '参数大于最大值：$path（最大 $maximum）';
    }
  }
  if (value is List) {
    final itemsRaw = schema['items'];
    for (var index = 0; index < value.length; index++) {
      final item = value[index];
      if (itemsRaw is Map) {
        final error = _validateValue(
          itemsRaw.cast<String, Object?>(),
          item,
          path: '$path[$index]',
        );
        if (error != null) {
          return error;
        }
      }
    }
  }
  if (value is Map) {
    final nested = value.cast<String, Object?>();
    return _validateObject(schema, nested, path: path);
  }
  return null;
}

String? _checkType(String type, Object value, String path) {
  final ok = switch (type) {
    'string' => value is String,
    'integer' => value is int,
    'number' => value is num,
    'boolean' => value is bool,
    'object' => value is Map,
    'array' => value is List,
    _ => true,
  };
  if (ok) {
    return null;
  }
  return '参数类型不正确：$path（需要 $type）';
}

String _join(String prefix, String name) {
  return prefix.isEmpty ? name : '$prefix.$name';
}
