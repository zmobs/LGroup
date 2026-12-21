import 'attention_rule.dart';

/// 提醒方式的全局默认设置。
///
/// 条件提醒规则可以不指定 [AttentionDeliveryKind]，此时跟随这里的默认值；
/// 显式指定过的规则仍按自己的设置投递。日记提醒的到点横幅保持不变，但
/// 托盘、系统通知与提示音这几个附加通道也读这里的开关与音频设置。
///
/// [defaultDelivery] 选 [AttentionDeliveryKind.silent] 时是提醒的总静默：
/// 应用内横幅照常排队，但不写托盘、不发系统通知、不播提示音。
class ReminderPreferences {
  const ReminderPreferences({
    this.defaultDelivery = AttentionDeliveryKind.toast,
    this.soundPath,
    this.soundVolume = 0.7,
    this.trayWhenBackground = true,
    this.systemNotificationWhenBackground = true,
  });

  /// 未单独设置投递方式的规则使用这个值。
  final AttentionDeliveryKind defaultDelivery;

  /// 提示音文件路径；为空表示没有可用提示音。
  final String? soundPath;

  /// 提示音音量，范围 0..1。
  final double soundVolume;

  /// 后台/最小化时是否用托盘兜底。
  final bool trayWhenBackground;

  /// 后台/最小化时是否发系统通知（Windows toast / macOS / Linux）。
  final bool systemNotificationWhenBackground;

  static const ReminderPreferences defaults = ReminderPreferences();

  ReminderPreferences copyWith({
    AttentionDeliveryKind? defaultDelivery,
    Object? soundPath = _unset,
    double? soundVolume,
    bool? trayWhenBackground,
    bool? systemNotificationWhenBackground,
  }) {
    return ReminderPreferences(
      defaultDelivery: defaultDelivery ?? this.defaultDelivery,
      soundPath: identical(soundPath, _unset)
          ? this.soundPath
          : soundPath as String?,
      soundVolume: soundVolume ?? this.soundVolume,
      trayWhenBackground: trayWhenBackground ?? this.trayWhenBackground,
      systemNotificationWhenBackground:
          systemNotificationWhenBackground ??
          this.systemNotificationWhenBackground,
    );
  }

  static const Object _unset = Object();

  Map<String, Object?> toJson() {
    return {
      'defaultDelivery': defaultDelivery.name,
      'soundPath': soundPath,
      'soundVolume': soundVolume,
      'trayWhenBackground': trayWhenBackground,
      'systemNotificationWhenBackground': systemNotificationWhenBackground,
    };
  }

  static ReminderPreferences fromJson(Object? raw) {
    if (raw is! Map) {
      return defaults;
    }
    final deliveryName = raw['defaultDelivery'];
    final volume = raw['soundVolume'];
    final path = raw['soundPath'];
    return ReminderPreferences(
      defaultDelivery: deliveryName is String
          ? AttentionDeliveryKind.values.firstWhere(
              (kind) => kind.name == deliveryName,
              orElse: () => AttentionDeliveryKind.toast,
            )
          : AttentionDeliveryKind.toast,
      soundPath: path is String && path.trim().isNotEmpty ? path : null,
      soundVolume: volume is num
          ? volume.clamp(0.0, 1.0).toDouble()
          : defaults.soundVolume,
      trayWhenBackground: raw['trayWhenBackground'] != false,
      systemNotificationWhenBackground:
          raw['systemNotificationWhenBackground'] != false,
    );
  }
}
