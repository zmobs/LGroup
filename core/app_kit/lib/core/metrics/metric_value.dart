/// 指标的值类型：只能是可 JSON 序列化的标量。
///
/// 指标是「只读观测值」，不允许指向可变对象；需要复合状态时拆成多个指标
/// 或用稳定字符串枚举表达。
sealed class MetricValue {
  const MetricValue();

  /// 写入快照/对外 JSON 时使用的标量。
  Object toJson();

  /// 统一转成展示字符串（工具提示、调试页用，不参与逻辑判断）。
  String get text;
}

final class MetricBool extends MetricValue {
  const MetricBool(this.value);

  final bool value;

  @override
  bool toJson() => value;

  @override
  String get text => value ? 'true' : 'false';

  @override
  bool operator ==(Object other) => other is MetricBool && other.value == value;

  @override
  int get hashCode => Object.hash(MetricBool, value);
}

final class MetricInt extends MetricValue {
  const MetricInt(this.value);

  final int value;

  @override
  int toJson() => value;

  @override
  String get text => '$value';

  @override
  bool operator ==(Object other) => other is MetricInt && other.value == value;

  @override
  int get hashCode => Object.hash(MetricInt, value);
}

final class MetricDouble extends MetricValue {
  const MetricDouble(this.value);

  final double value;

  @override
  double toJson() => value;

  @override
  String get text => '$value';

  @override
  bool operator ==(Object other) =>
      other is MetricDouble && other.value == value;

  @override
  int get hashCode => Object.hash(MetricDouble, value);
}

final class MetricString extends MetricValue {
  const MetricString(this.value);

  final String value;

  @override
  String toJson() => value;

  @override
  String get text => value;

  @override
  bool operator ==(Object other) =>
      other is MetricString && other.value == value;

  @override
  int get hashCode => Object.hash(MetricString, value);
}
