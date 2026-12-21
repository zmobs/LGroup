/// 指标描述与采样值。
library;

enum MetricKind {
  number('number'),
  boolean('bool'),
  enumeration('enum'),
  text('text');

  const MetricKind(this.wire);

  final String wire;

  static MetricKind fromWire(Object? value) {
    for (final kind in values) {
      if (kind.wire == value || kind.name == value) {
        return kind;
      }
    }
    return MetricKind.text;
  }
}

enum MetricRole {
  gauge('gauge'),
  state('state'),
  event('event'),
  display('display');

  const MetricRole(this.wire);

  final String wire;

  bool get ruleable => this != MetricRole.display;

  static MetricRole fromWire(Object? value) {
    for (final role in values) {
      if (role.wire == value || role.name == value) {
        return role;
      }
    }
    return MetricRole.gauge;
  }
}

enum MetricPolarity {
  higherIsWorse('higherIsWorse'),
  lowerIsWorse('lowerIsWorse'),
  neutral('neutral');

  const MetricPolarity(this.wire);

  final String wire;

  static MetricPolarity fromWire(Object? value) {
    for (final polarity in values) {
      if (polarity.wire == value || polarity.name == value) {
        return polarity;
      }
    }
    return MetricPolarity.neutral;
  }
}

enum Severity {
  ok('ok'),
  info('info'),
  warning('warning'),
  critical('critical');

  const Severity(this.wire);

  final String wire;

  int get rank => switch (this) {
    Severity.ok => 0,
    Severity.info => 1,
    Severity.warning => 2,
    Severity.critical => 3,
  };

  static Severity fromWire(Object? value) {
    for (final severity in values) {
      if (severity.wire == value || severity.name == value) {
        return severity;
      }
    }
    return Severity.ok;
  }
}

class MetricBand {
  const MetricBand({this.at, this.value, required this.severity})
    : assert(at != null || value != null);

  static MetricBand? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final at = raw['at'];
    final value = raw['value'];
    if (at is! num && value is! String) {
      return null;
    }
    return MetricBand(
      at: at is num ? at : null,
      value: value is String ? value : null,
      severity: Severity.fromWire(raw['severity']),
    );
  }

  /// 数值分档阈值。
  final num? at;

  /// 枚举/文本分档值。
  final String? value;

  final Severity severity;

  Map<String, Object?> toJson() => <String, Object?>{
    if (at != null) 'at': at,
    if (value != null) 'value': value,
    'severity': severity.wire,
  };
}

class MetricSample {
  const MetricSample({this.number, this.boolean, this.enumValue, this.text});

  const MetricSample.ofNumber(num value) : this(number: value);

  const MetricSample.ofBoolean(bool value) : this(boolean: value);

  const MetricSample.ofEnum(String value) : this(enumValue: value);

  const MetricSample.ofText(String value) : this(text: value);

  static MetricSample? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final number = raw['value'] ?? raw['number'];
    final boolean = raw['boolean'];
    final enumValue = raw['enum'];
    final text = raw['text'];
    if (number is! num &&
        boolean is! bool &&
        enumValue is! String &&
        text is! String) {
      return null;
    }
    return MetricSample(
      number: number is num ? number : null,
      boolean: boolean is bool ? boolean : null,
      enumValue: enumValue is String ? enumValue : null,
      text: text is String ? text : null,
    );
  }

  final num? number;
  final bool? boolean;
  final String? enumValue;
  final String? text;

  bool get isMissing =>
      number == null && boolean == null && enumValue == null && text == null;

  Object? get value => number ?? boolean ?? enumValue ?? text;

  String get display {
    if (number != null) {
      return '$number';
    }
    if (boolean != null) {
      return boolean! ? '是' : '否';
    }
    if (enumValue != null) {
      return enumValue!;
    }
    return text ?? '';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    if (number != null) 'value': number,
    if (boolean != null) 'boolean': boolean,
    if (enumValue != null) 'enum': enumValue,
    if (text != null) 'text': text,
  };
}

class MetricDescriptor {
  const MetricDescriptor({
    required this.id,
    required this.label,
    this.kind = MetricKind.number,
    this.role = MetricRole.gauge,
    this.unit = '',
    this.min,
    this.max,
    this.polarity = MetricPolarity.neutral,
    this.precision,
    this.bands = const <MetricBand>[],
    this.severityByValue = const <String, Severity>{},
    this.valueLabels = const <String, String>{},
    this.ruleable,
  });

  static MetricDescriptor? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final label = raw['label'];
    if (id is! String || id.trim().isEmpty || label is! String) {
      return null;
    }
    final bands = <MetricBand>[
      if (raw['bands'] is List)
        for (final item in raw['bands'] as List)
          if (MetricBand.fromJson(item) != null) MetricBand.fromJson(item)!,
    ];
    final severityByValue = <String, Severity>{};
    final rawSeverity = raw['severityByValue'];
    if (rawSeverity is Map) {
      for (final entry in rawSeverity.entries) {
        severityByValue['${entry.key}'] = Severity.fromWire(entry.value);
      }
    }
    final valueLabels = <String, String>{};
    final rawLabels = raw['valueLabels'];
    if (rawLabels is Map) {
      for (final entry in rawLabels.entries) {
        valueLabels['${entry.key}'] = '${entry.value}';
      }
    }
    final min =
        raw['min'] ??
        (raw['range'] is List && (raw['range'] as List).length == 2
            ? (raw['range'] as List)[0]
            : null);
    final max =
        raw['max'] ??
        (raw['range'] is List && (raw['range'] as List).length == 2
            ? (raw['range'] as List)[1]
            : null);
    final ruleable = raw['ruleable'];
    return MetricDescriptor(
      id: id,
      label: label,
      kind: MetricKind.fromWire(raw['kind']),
      role: MetricRole.fromWire(raw['role']),
      unit: raw['unit'] is String ? raw['unit'] as String : '',
      min: min is num ? min : null,
      max: max is num ? max : null,
      polarity: MetricPolarity.fromWire(raw['polarity']),
      precision: raw['precision'] is num
          ? (raw['precision'] as num).toInt()
          : null,
      bands: bands,
      severityByValue: severityByValue,
      valueLabels: valueLabels,
      ruleable: ruleable is bool ? ruleable : null,
    );
  }

  final String id;
  final String label;
  final MetricKind kind;
  final MetricRole role;
  final String unit;
  final num? min;
  final num? max;
  final MetricPolarity polarity;
  final int? precision;
  final List<MetricBand> bands;
  final Map<String, Severity> severityByValue;
  final Map<String, String> valueLabels;

  /// 为空时按 [MetricRole.ruleable] 判定。
  final bool? ruleable;

  bool get canRule => ruleable ?? role.ruleable;

  String labelOf(MetricSample sample) {
    final raw = sample.enumValue ?? sample.text;
    if (raw != null && valueLabels.containsKey(raw)) {
      return valueLabels[raw]!;
    }
    return sample.display;
  }

  Severity severityOf(MetricSample sample) {
    final raw = sample.enumValue ?? sample.text;
    if (raw != null && severityByValue.containsKey(raw)) {
      return severityByValue[raw]!;
    }
    final value = sample.number;
    if (value == null || bands.isEmpty) {
      return Severity.ok;
    }
    Severity result = Severity.ok;
    for (final band in bands) {
      final at = band.at;
      if (at == null) {
        continue;
      }
      final matched = switch (polarity) {
        MetricPolarity.higherIsWorse => value >= at,
        MetricPolarity.lowerIsWorse => value <= at,
        MetricPolarity.neutral => value >= at,
      };
      if (matched && band.severity.rank > result.rank) {
        result = band.severity;
      }
    }
    return result;
  }

  double? ratioOf(MetricSample sample) {
    final value = sample.number;
    final low = min;
    final high = max;
    if (value == null || low == null || high == null || high <= low) {
      return null;
    }
    return ((value - low) / (high - low)).clamp(0, 1).toDouble();
  }

  String format(MetricSample sample) {
    final number = sample.number;
    if (number == null) {
      return labelOf(sample);
    }
    if (precision != null) {
      final digits = precision!;
      final fixed = number.toStringAsFixed(digits);
      return unit.isEmpty ? fixed : '$fixed$unit';
    }
    final text = number is int || number == number.roundToDouble()
        ? number.toInt().toString()
        : number.toString();
    return unit.isEmpty ? text : '$text$unit';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': label,
    'kind': kind.wire,
    'role': role.wire,
    if (unit.isNotEmpty) 'unit': unit,
    if (min != null) 'min': min,
    if (max != null) 'max': max,
    'polarity': polarity.wire,
    if (precision != null) 'precision': precision,
    if (bands.isNotEmpty)
      'bands': <Map<String, Object?>>[for (final band in bands) band.toJson()],
    if (severityByValue.isNotEmpty)
      'severityByValue': <String, String>{
        for (final entry in severityByValue.entries)
          entry.key: entry.value.wire,
      },
    if (valueLabels.isNotEmpty) 'valueLabels': valueLabels,
    if (ruleable != null) 'ruleable': ruleable,
  };
}
