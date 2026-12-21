/// 主题变量的定义、增量与定点数汇总。
///
/// 设计前提（见 doc/diary-topic-progress-model.md §4.5）：
/// - 主题在头部 `vars="杯数:杯:0,花费:元:2"` 定义变量：名称、单位、小数位；
/// - 进展在头部 `deltas="杯数:2,花费:-35.5"` 记录各变量的增量，可正可负；
/// - 当前值不落盘，永远由全部增量累加得出（纯派生，可从文件重算）。
///
/// 精度：全程用整数"缩放值"（scaled = 真实值 × 10^scale）。Dart 的 int 在 VM 上
/// 是任意精度，不会像 double 那样累积 `0.1 + 0.2` 的误差。只有在 UI 展示时才
/// 把缩放值除回去、按小数位补零成字符串。
library;

import 'dart:math';

/// 一个变量定义：稳定 id、名称、单位、小数位。
///
/// [id] 是变量在主题内的稳定标识：改名只动 [name]，流水按 id 关联，
/// 历史名字快照留在流水行里。新建变量由仓储分配，旧数据迁移时补齐。
class TopicVariable {
  TopicVariable({
    this.id = '',
    required this.name,
    this.unit = '',
    this.scale = 0,
  });

  final String id;

  final String name;
  final String unit;

  /// 小数位 0..4；0 表示整数（杯数），2 表示分（金额）。
  final int scale;

  bool get isValid =>
      name.trim().isNotEmpty &&
      !name.contains(':') &&
      !name.contains(',') &&
      scale >= 0 &&
      scale <= 4;

  /// 序列化为头部的一段：`名称:单位:小数位`。单位可空但仍占一个位置。
  String get serialized => '${name.trim()}:${unit.trim()}:$scale';

  @override
  String toString() => serialized;
}

/// 一条进展对某变量的增量：变量名 + 缩放后的整数值。
class TopicDelta {
  TopicDelta({required this.name, required this.scaledValue});

  final String name;

  /// 真实值 × 10^varScale，由 [TopicVariables.parseValue] 解析得到。
  final int scaledValue;

  @override
  String toString() => '$name:$scaledValue';
}

/// 变量定义与增量的解析、序列化、汇总工具。
class TopicVariables {
  TopicVariables._();

  static const int maxVariables = 12;
  static const int maxNameLength = 20;
  static const int maxScale = 4;

  /// 变量稳定 id 的前缀，与主题 id（`tp_`）、碎片 id 区分开。
  static const String variableIdPrefix = 'vn_';

  static final Random _random = Random.secure();

  /// 分配一个新的变量 id；迁移补 id 与新建变量共用。
  static String newVariableId() {
    final buffer = StringBuffer(variableIdPrefix);
    for (var i = 0; i < 8; i++) {
      buffer.write(_random.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }

  /// DB 派生索引统一按 4 位小数存储增量（等于允许的最大变量精度）。
  ///
  /// 索引按天重建时拿不到主题的变量定义，所以不能按各变量的 scale 缩放；
  /// 统一到一个固定精度后，索引可独立重建，展示时再用 [formatMicros] 转回。
  static const int indexScale = 4;

  /// 把增量原文按固定精度解析成索引用的 micros（值 × 10^indexScale）。
  /// 非法值返回 null，由调用方跳过。
  static int? parseToMicros(String raw) => parseValue(raw, indexScale);

  /// 把索引里的 micros（× 10^indexScale）按变量自己的 [scale] 格式化展示。
  static String formatMicros(int micros, int scale, {String unit = ''}) {
    final normalizedScale = scale.clamp(0, maxScale);
    final factor = _pow10(indexScale - normalizedScale);
    final negative = micros < 0;
    final absolute = micros.abs();
    // 四舍五入到目标精度，避免整除截断导致 -35.4999 之类。
    final quotient = (absolute + factor ~/ 2) ~/ factor;
    return format(negative ? -quotient : quotient, normalizedScale, unit: unit);
  }

  /// 解析 `vars="杯数:杯:0,花费:元:2"`。坏项跳过，不抛异常（文件可能手改过）。
  static List<TopicVariable> parseDefinitions(String raw) {
    if (raw.trim().isEmpty) {
      return const [];
    }
    final result = <TopicVariable>[];
    for (final part in raw.split(',')) {
      final pieces = part.split(':');
      if (pieces.length != 3) {
        continue;
      }
      final scale = int.tryParse(pieces[2].trim());
      if (scale == null) {
        continue;
      }
      final variable = TopicVariable(
        name: pieces[0].trim(),
        unit: pieces[1].trim(),
        scale: scale,
      );
      if (variable.isValid) {
        result.add(variable);
      }
      if (result.length >= maxVariables) {
        break;
      }
    }
    return result;
  }

  /// 序列化变量定义列表；空列表返回空串（头部不写 vars 属性）。
  static String serializeDefinitions(List<TopicVariable> variables) =>
      variables.map((v) => v.serialized).join(',');

  /// 按名字索引变量定义，供增量解析查小数位（大小写不敏感由调用方保证名字一致）。
  static Map<String, TopicVariable> indexByName(
    List<TopicVariable> variables,
  ) => {for (final v in variables) v.name: v};

  /// 解析 `deltas="杯数:2,花费:-35.5"`。
  ///
  /// [variables] 是所属主题的变量定义——增量必须按定义的小数位缩放，超出小数位
  /// 的数值会被拒绝（返回 null 并计入 [rejected]），避免静默污染汇总。未定义的
  /// 变量名同样拒绝。
  static List<TopicDelta> parseDeltas(
    String raw,
    List<TopicVariable> variables, {
    List<String>? rejected,
  }) {
    if (raw.trim().isEmpty) {
      return const [];
    }
    final byName = indexByName(variables);
    final result = <TopicDelta>[];
    for (final part in raw.split(',')) {
      final pieces = part.split(':');
      if (pieces.length != 2) {
        rejected?.add(part.trim());
        continue;
      }
      final name = pieces[0].trim();
      final variable = byName[name];
      if (variable == null) {
        rejected?.add(part.trim());
        continue;
      }
      final scaled = parseValue(pieces[1].trim(), variable.scale);
      if (scaled == null) {
        rejected?.add(part.trim());
        continue;
      }
      // 同名只保留最后一个，与"变量在主题内唯一"一致。
      result.removeWhere((d) => d.name == name);
      result.add(TopicDelta(name: name, scaledValue: scaled));
    }
    return result;
  }

  /// 把带符号十进制字符串按 [scale] 缩放成整数。
  ///
  /// 接受 `2` / `-35.5` / `+0.5` / `.5`；小数位超过 [scale] 或非法格式返回 null。
  static int? parseValue(String raw, int scale) {
    final text = raw.trim();
    if (text.isEmpty) {
      return null;
    }
    final negative = text.startsWith('-');
    final unsigned = (negative || text.startsWith('+'))
        ? text.substring(1)
        : text;
    if (unsigned.isEmpty) {
      return null;
    }
    final pieces = unsigned.split('.');
    if (pieces.length > 2) {
      return null;
    }
    final integerPart = pieces[0];
    final fractionPart = pieces.length == 2 ? pieces[1] : '';
    if (integerPart.isNotEmpty && !_isDigits(integerPart)) {
      return null;
    }
    if (fractionPart.isNotEmpty && !_isDigits(fractionPart)) {
      return null;
    }
    if (fractionPart.length > scale) {
      return null;
    }
    final padded = fractionPart.padRight(scale, '0');
    final factor = _pow10(scale);
    final intValue =
        (int.tryParse(integerPart.isEmpty ? '0' : integerPart) ?? 0) * factor +
        (int.tryParse(padded.isEmpty ? '0' : padded) ?? 0);
    return negative ? -intValue : intValue;
  }

  /// 缩放值 → 显示串，按 [scale] 补零；单位非空时附在后面。
  ///
  /// 全程整数运算，不经过 double，保证 `-3550`（scale=2）显示成 `-35.50 元`。
  static String format(int scaledValue, int scale, {String unit = ''}) {
    final normalizedScale = scale.clamp(0, maxScale);
    final negative = scaledValue < 0;
    final absolute = scaledValue.abs();
    final factor = _pow10(normalizedScale);
    final whole = absolute ~/ factor;
    final fraction = absolute % factor;
    final buffer = StringBuffer();
    if (negative) {
      buffer.write('-');
    }
    buffer.write(whole);
    if (normalizedScale > 0) {
      buffer.write('.');
      buffer.write(fraction.toString().padLeft(normalizedScale, '0'));
    }
    if (unit.trim().isNotEmpty) {
      buffer.write(' ');
      buffer.write(unit.trim());
    }
    return buffer.toString();
  }

  /// 把一组增量按变量名累加（缩放值相加，int 精确）。
  static Map<String, int> sumByVariable(Iterable<TopicDelta> deltas) {
    final totals = <String, int>{};
    for (final delta in deltas) {
      totals[delta.name] = (totals[delta.name] ?? 0) + delta.scaledValue;
    }
    return totals;
  }

  /// 序列化增量列表；按变量名排序保证输出稳定，便于 diff 与测试。
  ///
  /// 写回文件的是**真实值**（`花费:-18.00`），所以必须带变量定义做反缩放。
  /// 直接写缩放后的整数会让 `parse → serialize → parse` 每次放大 10^scale。
  static String serializeDeltas(
    List<TopicDelta> deltas,
    List<TopicVariable> variables,
  ) {
    final byName = indexByName(variables);
    final sorted = [...deltas]..sort((a, b) => a.name.compareTo(b.name));
    return sorted
        .map((delta) {
          final variable = byName[delta.name];
          if (variable == null) {
            // 未定义的变量不知道精度，只能原样写缩放值。
            return '${delta.name}:${delta.scaledValue}';
          }
          return '${delta.name}:${format(delta.scaledValue, variable.scale)}';
        })
        .join(',');
  }

  static bool _isDigits(String value) {
    for (final codeUnit in value.codeUnits) {
      if (codeUnit < 48 || codeUnit > 57) {
        return false;
      }
    }
    return true;
  }

  static int _pow10(int exponent) {
    var result = 1;
    for (var i = 0; i < exponent; i++) {
      result *= 10;
    }
    return result;
  }
}
