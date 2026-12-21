import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/app_config.dart';
import '../../models/motto_style.dart';

/// 座右铭插件的文本、滚动间隔与样式存储。
///
/// 内容保存在 `config.json` 的 `plugins.motto` 下（`mottos`、
/// `intervalSeconds`、`fontFamily`、`fontSize`），与首页面板的选中状态分开
/// 存放；修改后通过 [ChangeNotifier] 通知卡片立即重建，不需要重启应用或等待
/// 自动刷新。
///
/// 旧版本只保存单个 `text`，加载时会自动迁移成一条 `mottos`。
class MottoService extends ChangeNotifier {
  MottoService({AppConfig? config}) : _config = config ?? AppConfig.instance;

  static final MottoService instance = MottoService();

  static const String pluginId = 'motto';

  /// 单条座右铭允许输入的最大字符数，按 Unicode 码点计数。
  static const int maxLength = 120;

  /// 最多保存多少条座右铭。
  static const int maxMottos = 10;

  /// 默认滚动间隔（秒）。
  static const int defaultIntervalSeconds = 15;
  static const int minIntervalSeconds = 1;
  static const int maxIntervalSeconds = 3600;

  final AppConfig _config;

  List<String> _mottos = const [];
  MottoStyle _style = const MottoStyle();
  int _intervalSeconds = defaultIntervalSeconds;
  bool _loaded = false;
  Future<void>? _loadFuture;
  bool _saving = false;

  /// 只读的座右铭列表，顺序就是卡片的滚动顺序。
  List<String> get mottos => List<String>.unmodifiable(_mottos);

  /// 第一条座右铭；没有内容时为空字符串。
  ///
  /// 保留给只关心单条文本的调用方（例如配置弹窗的预览）。
  String get text => _mottos.isEmpty ? '' : _mottos.first;

  MottoStyle get style => _style;

  /// 多条座右铭之间的滚动间隔（秒）。
  int get intervalSeconds => _intervalSeconds;

  bool get loaded => _loaded;

  bool get hasMottos => _mottos.isNotEmpty;

  bool get saving => _saving;

  Future<void> load() {
    if (_loaded) {
      return Future.value();
    }
    return _loadFuture ??= _load().whenComplete(() {
      _loadFuture = null;
    });
  }

  Future<void> _load() async {
    final values = await _config.readPluginConfig(pluginId);
    _mottos = _readMottos(values);
    _intervalSeconds = normalizeInterval(values['intervalSeconds']);
    _style = MottoStyle.fromJson(values);
    _loaded = true;
    notifyListeners();
  }

  /// 读取列表；没有 `mottos` 时回退到旧版的单条 `text`。
  static List<String> _readMottos(Map<String, dynamic> values) {
    final rawMottos = values['mottos'];
    if (rawMottos is List) {
      return normalizeMottos(rawMottos.whereType<String>());
    }
    final rawText = values['text'];
    return rawText is String ? normalizeMottos([rawText]) : const [];
  }

  /// 保存座右铭列表、滚动间隔与样式。
  ///
  /// 空文本会被丢弃；传入空列表只清空内容，保留字体、字号与滚动间隔偏好。
  /// 不传 [style] / [intervalSeconds] 时沿用当前值，方便只修改其中一项。
  Future<void> save(
    List<String> mottos, {
    MottoStyle? style,
    int? intervalSeconds,
  }) async {
    final nextMottos = normalizeMottos(mottos);
    final nextStyle = style ?? _style;
    final nextInterval = normalizeInterval(intervalSeconds ?? _intervalSeconds);
    _saving = true;
    notifyListeners();
    try {
      await _config.writePluginConfig(pluginId, <String, dynamic>{
        if (nextMottos.isNotEmpty) 'mottos': nextMottos,
        if (nextInterval != defaultIntervalSeconds)
          'intervalSeconds': nextInterval,
        ...nextStyle.toJson(),
      });
      _mottos = nextMottos;
      _style = nextStyle;
      _intervalSeconds = nextInterval;
      _loaded = true;
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  /// 逐条去空白、按码点截断、丢掉空条目与重复项，并限制条数。
  static List<String> normalizeMottos(Iterable<String> values) {
    final result = <String>[];
    for (final value in values) {
      final normalized = normalize(value);
      if (normalized.isEmpty || result.contains(normalized)) {
        continue;
      }
      result.add(normalized);
      if (result.length >= maxMottos) {
        break;
      }
    }
    return result;
  }

  /// 把任意配置值归一到合法的滚动间隔秒数。
  static int normalizeInterval(Object? value) {
    if (value is! num || value.isNaN) {
      return defaultIntervalSeconds;
    }
    final rounded = value.round();
    if (rounded < minIntervalSeconds) {
      return minIntervalSeconds;
    }
    if (rounded > maxIntervalSeconds) {
      return maxIntervalSeconds;
    }
    return rounded;
  }

  /// 去掉首尾空白，并按码点截断，避免把代理对切坏。
  static String normalize(String value) {
    final trimmed = value.trim();
    if (trimmed.runes.length <= maxLength) {
      return trimmed;
    }
    return String.fromCharCodes(trimmed.runes.take(maxLength));
  }
}
