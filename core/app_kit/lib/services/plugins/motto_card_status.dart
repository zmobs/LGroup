import 'motto_service.dart';

/// 座右铭卡片的 `motto.status` 状态：按间隔轮播当前文案，并把字号封顶到
/// 卡片槽位允许的范围。
///
/// 插件包内 `card.json` 与旧版市场包的兜底卡都走这一份计算：轮播进度、样式
/// 绑定和字号上限只有一处实现，避免两张卡各算一套。
class MottoCardStatus {
  MottoCardStatus({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  String? _signature;
  DateTime? _since;

  /// 读取配置并把结果包成可以直接合并进卡片状态的 `state.motto`。
  Future<Map<String, Object?>> capture(
    MottoService service, {
    required bool compact,
  }) async {
    await service.load();
    return <String, Object?>{'motto': status(service, compact: compact)};
  }

  Map<String, Object?> status(MottoService service, {required bool compact}) {
    final mottos = service.mottos;
    final style = service.style;
    final empty = mottos.isEmpty;
    String text = '';
    if (!empty) {
      final interval = service.intervalSeconds < 1
          ? 1
          : service.intervalSeconds;
      final signature =
          '${mottos.join('\u0000')}|$interval|${style.fontFamily ?? ''}';
      final now = _now();
      if (_signature != signature || _since == null || now.isBefore(_since!)) {
        _signature = signature;
        _since = now;
      }
      final elapsed = now.difference(_since!);
      final index =
          (elapsed.inMilliseconds ~/ (interval * 1000)) % mottos.length;
      text = mottos[index];
    }
    return <String, Object?>{
      'empty': empty,
      'text': text,
      'fontFamily': style.fontFamily,
      // 卡片槽位是定高的（顶部 116px / 页面 168px），字号必须按槽位封顶，
      // 否则用户选 32px 时正文会整块溢出到卡片外面。
      'fontSize': cardFontSize(style.fontSize, compact: compact),
      'intervalSeconds': service.intervalSeconds,
    };
  }

  /// 卡片里可用的字号上限：紧凑槽位 16px，页面槽位 22px。
  static double cardFontSize(double? size, {required bool compact}) {
    final limit = compact ? 16.0 : 22.0;
    final value = size ?? limit;
    if (value < 10) {
      return 10;
    }
    return value > limit ? limit : value;
  }
}
