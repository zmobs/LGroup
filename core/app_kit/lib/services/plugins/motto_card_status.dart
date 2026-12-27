import 'motto_service.dart';

/// 座右铭卡片的 `motto.status` 状态：按间隔轮播当前文案，并原样透出用户设置的字号。
///
/// 插件包内 `card.json` 与旧版市场包的兜底卡都走这一份计算：轮播进度与样式
/// 绑定只有一处实现，避免两张卡各算一套。字号不在这里封顶，由卡片文本节点
/// 的 `autoFit` 在空间不足时自适应缩放，保证用户设置的字号始终生效。
class MottoCardStatus {
  MottoCardStatus({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  String? _signature;
  DateTime? _since;

  /// 读取配置并把结果包成可以直接合并进卡片状态的 `state.motto`。
  Future<Map<String, Object?>> capture(MottoService service) async {
    await service.load();
    return <String, Object?>{'motto': status(service)};
  }

  Map<String, Object?> status(MottoService service) {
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
      // 用户设置的字号必须原样生效；溢出交给 card.json 的 autoFit 处理。
      'fontSize': style.fontSize,
      'intervalSeconds': service.intervalSeconds,
    };
  }
}
