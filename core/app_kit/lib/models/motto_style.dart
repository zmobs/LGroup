/// 座右铭卡片可选的字体。
///
/// [fontFamily] 为 null 时表示不指定字体，继承应用主题的默认字体。
class MottoFontOption {
  const MottoFontOption({
    required this.id,
    required this.label,
    this.fontFamily,
  });

  /// 下拉菜单与配置使用的稳定标识，独立于具体的字体名。
  final String id;
  final String label;
  final String? fontFamily;
}

/// 座右铭文本的展示样式，与文本一起保存在 `plugins.motto` 下。
///
/// 字体和字号都用有限选项表示，避免手工改配置后出现下拉菜单无法匹配的取值。
class MottoStyle {
  const MottoStyle({this.fontFamily, this.fontSize = defaultFontSize});

  static const String defaultFontId = 'app_default';
  static const double defaultFontSize = 14;
  static const double minFontSize = 12;
  static const double maxFontSize = 32;
  static const double lineHeight = 1.4;

  static const List<double> fontSizeOptions = [12, 14, 16, 18, 20, 24, 28, 32];

  static const List<MottoFontOption> fontOptions = [
    MottoFontOption(id: defaultFontId, label: '跟随应用默认'),
    MottoFontOption(
      id: 'yahei_ui',
      label: '微软雅黑 UI',
      fontFamily: 'Microsoft YaHei UI',
    ),
    MottoFontOption(id: 'simsun', label: '宋体', fontFamily: 'SimSun'),
    MottoFontOption(id: 'simhei', label: '黑体', fontFamily: 'SimHei'),
    MottoFontOption(id: 'kaiti', label: '楷体', fontFamily: 'KaiTi'),
    MottoFontOption(
      id: 'consolas',
      label: '等宽 Consolas',
      fontFamily: 'Consolas',
    ),
  ];

  /// null 表示跟随应用默认字体。
  final String? fontFamily;
  final double fontSize;

  String get fontId {
    for (final option in fontOptions) {
      if (option.fontFamily == fontFamily) {
        return option.id;
      }
    }
    return defaultFontId;
  }

  /// 只写入非默认字段，让默认配置保持精简。
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (fontFamily != null) 'fontFamily': fontFamily,
      if (fontSize != defaultFontSize) 'fontSize': fontSize,
    };
  }

  factory MottoStyle.fromJson(Map<String, dynamic> json) {
    final rawFamily = json['fontFamily'];
    final rawSize = json['fontSize'];
    String? family;
    if (rawFamily is String) {
      for (final option in fontOptions) {
        if (option.fontFamily == rawFamily) {
          family = rawFamily;
          break;
        }
      }
    }
    return MottoStyle(
      fontFamily: family,
      fontSize: normalizeFontSize(rawSize is num ? rawSize : null),
    );
  }

  static String? fontFamilyFor(String id) {
    for (final option in fontOptions) {
      if (option.id == id) {
        return option.fontFamily;
      }
    }
    return null;
  }

  /// 把任意数值归一到最近的预设档位，保证下拉菜单总能匹配。
  static double normalizeFontSize(num? value) {
    if (value == null) {
      return defaultFontSize;
    }
    final double size = value
        .toDouble()
        .clamp(minFontSize, maxFontSize)
        .toDouble();
    var closest = fontSizeOptions.first;
    for (final option in fontSizeOptions) {
      if ((option - size).abs() < (closest - size).abs()) {
        closest = option;
      }
    }
    return closest;
  }
}
