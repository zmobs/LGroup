import 'dart:math';

/// 日记变量：全局声明的具名计量项，不再归属任何主题。
///
/// [id] 是稳定标识，记录按 id 关联；改名/改单位不影响历史记录。
class DiaryVariable {
  const DiaryVariable({
    required this.id,
    required this.name,
    required this.unit,
    required this.scale,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String unit;

  /// 小数位 0..4；0 表示整数（杯数），2 表示分（金额）。
  final int scale;

  final DateTime createdAt;
  final DateTime updatedAt;

  DiaryVariable copyWith({
    String? name,
    String? unit,
    int? scale,
    DateTime? updatedAt,
  }) {
    return DiaryVariable(
      id: id,
      name: name ?? this.name,
      unit: unit ?? this.unit,
      scale: scale ?? this.scale,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory DiaryVariable.fromMap(Map<String, Object?> map) {
    return DiaryVariable(
      id: map['id'] as String,
      name: map['name'] as String,
      unit: (map['unit'] as String?) ?? '',
      scale: (map['scale'] as int?) ?? 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(map['updated_at'] as int),
    );
  }
}

/// 一条变量变化记录：某天对某个变量的增量（可正可负）与备注。
///
/// 记录只存增量与日期，不关联日记页；[totalAfterMicros] 是查询时按时间顺序
/// 累加得出的「操作后数值」，不落盘。
class DiaryVariableRecord {
  const DiaryVariableRecord({
    required this.id,
    required this.variableId,
    required this.variableName,
    required this.unit,
    required this.scale,
    required this.dateKey,
    required this.deltaMicros,
    required this.note,
    required this.createdAt,
    required this.totalAfterMicros,
  });

  final String id;
  final String variableId;
  final String variableName;
  final String unit;
  final int scale;

  /// `YYYY-MM-DD`，只记录哪一天发生了变更。
  final String dateKey;

  /// 本次增量（真实值 × 10^4）。
  final int deltaMicros;

  final String note;
  final DateTime createdAt;

  /// 截至本条记录的累计值（真实值 × 10^4）。
  final int totalAfterMicros;

  DiaryVariableRecord copyWith({
    String? dateKey,
    int? deltaMicros,
    String? note,
    int? totalAfterMicros,
  }) {
    return DiaryVariableRecord(
      id: id,
      variableId: variableId,
      variableName: variableName,
      unit: unit,
      scale: scale,
      dateKey: dateKey ?? this.dateKey,
      deltaMicros: deltaMicros ?? this.deltaMicros,
      note: note ?? this.note,
      createdAt: createdAt,
      totalAfterMicros: totalAfterMicros ?? this.totalAfterMicros,
    );
  }
}

/// 日记变量的定点数解析、格式化与 id 生成。
///
/// 记录统一按固定精度 micros（真实值 × 10^4）保存，与变量当前小数位解耦：
/// 调整 precision 不会改写历史记录；展示时再按变量自己的 scale 格式化。
class DiaryVariables {
  DiaryVariables._();

  static const int maxNameLength = 20;
  static const int maxScale = 4;
  static const int indexScale = 4;

  static const String idPrefix = 'dv_';
  static const String recordIdPrefix = 'vr_';

  static final Random _random = Random.secure();

  static String newId(String prefix) {
    final buffer = StringBuffer(prefix);
    for (var i = 0; i < 8; i++) {
      buffer.write(_random.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }

  static String newVariableId() => newId(idPrefix);

  static String newRecordId() => newId(recordIdPrefix);

  /// 把输入值按变量小数位解析成缩放整数（真实值 × 10^scale）。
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
    final value =
        (int.tryParse(integerPart.isEmpty ? '0' : integerPart) ?? 0) * factor +
        (int.tryParse(padded.isEmpty ? '0' : padded) ?? 0);
    return negative ? -value : value;
  }

  /// 把输入按变量小数位解析并换算成 micros（×10^4）。
  static int? parseToMicros(String raw, int scale) {
    final scaled = parseValue(raw, scale);
    if (scaled == null) {
      return null;
    }
    return toMicros(scaled, scale);
  }

  /// 按变量小数位缩放的整数 → micros（×10^4）。
  static int toMicros(int scaledValue, int scale) =>
      scaledValue * _pow10(indexScale - scale.clamp(0, maxScale));

  /// 缩放值 → 显示串，按 [scale] 补零；单位非空时附在后面。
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

  /// micros（×10^4）按变量自己的 [scale] 格式化展示。
  static String formatMicros(int micros, int scale, {String unit = ''}) {
    final normalizedScale = scale.clamp(0, maxScale);
    final factor = _pow10(indexScale - normalizedScale);
    final negative = micros < 0;
    final absolute = micros.abs();
    final quotient = (absolute + factor ~/ 2) ~/ factor;
    return format(negative ? -quotient : quotient, normalizedScale, unit: unit);
  }

  /// micros → 带符号的变化串（+2 杯 / -35.50 元）。
  static String formatSignedMicros(int micros, int scale, {String unit = ''}) {
    final text = formatMicros(micros.abs(), scale, unit: unit);
    if (micros > 0) {
      return '+$text';
    }
    if (micros < 0) {
      return '-$text';
    }
    return text;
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
