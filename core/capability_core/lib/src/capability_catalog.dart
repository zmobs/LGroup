import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'capability_spec.dart';

/// 目录版本算法的语义版本；算法本身变化时递增。
const String kCapabilityCatalogVersionScheme = 'cube-catalog-v1';

/// 计算能力目录版本：`id@version@sha256(parameters)` 排序后整体再取 sha256。
///
/// - 只覆盖稳定描述（id / version / 参数 Schema）；可用性与动态绑定属于运行期事实，
///   不参与版本。
/// - 任何参数变化都必须同步递增 `CapabilitySpec.version`；版本号不涨但内容变了，
///   这里仍会报出不同哈希，便于 CI 发现。
/// - 返回 16 位十六进制前缀，足够区分构建，又不会让协议帧过长。
String capabilityCatalogVersion(Iterable<CapabilitySpec> specs) {
  final rows = <String>[
    for (final spec in specs)
      '${spec.id}@${spec.version}@'
          '${sha256.convert(utf8.encode(canonicalJsonEncode(spec.parameters)))}',
  ]..sort();
  final digest = sha256.convert(utf8.encode(rows.join('\n')));
  return digest.toString().substring(0, 16);
}

/// 稳定 JSON：对象键递归排序，数组保持原顺序。
///
/// 文档 `--check`、目录哈希与测试都依赖这个函数，不要换成普通 `jsonEncode`。
String canonicalJsonEncode(Object? value) {
  final buffer = StringBuffer();
  _writeCanonical(buffer, value);
  return buffer.toString();
}

void _writeCanonical(StringBuffer buffer, Object? value) {
  if (value == null) {
    buffer.write('null');
    return;
  }
  if (value is num || value is bool) {
    buffer.write('$value');
    return;
  }
  if (value is String) {
    buffer.write(jsonEncode(value));
    return;
  }
  if (value is List) {
    buffer.write('[');
    for (var index = 0; index < value.length; index++) {
      if (index > 0) buffer.write(',');
      _writeCanonical(buffer, value[index]);
    }
    buffer.write(']');
    return;
  }
  if (value is Map) {
    final keys = <String>[for (final key in value.keys) '$key']..sort();
    buffer.write('{');
    for (var index = 0; index < keys.length; index++) {
      if (index > 0) buffer.write(',');
      final key = keys[index];
      buffer.write(jsonEncode(key));
      buffer.write(':');
      _writeCanonical(buffer, value[key]);
    }
    buffer.write('}');
    return;
  }
  buffer.write(jsonEncode('$value'));
}
