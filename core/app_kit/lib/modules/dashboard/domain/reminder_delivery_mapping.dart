import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart'
    show ReminderDelivery;

import 'attention_rule.dart';

/// 内核的投递方式 → Flutter 侧统一的 [AttentionDeliveryKind]。
///
/// 两套枚举值同名同义；为空表示跟随全局默认。
AttentionDeliveryKind? attentionDeliveryOf(ReminderDelivery? delivery) {
  return switch (delivery) {
    null => null,
    ReminderDelivery.toast => AttentionDeliveryKind.toast,
    ReminderDelivery.confirm => AttentionDeliveryKind.confirm,
    ReminderDelivery.tray => AttentionDeliveryKind.tray,
    ReminderDelivery.sound => AttentionDeliveryKind.sound,
    ReminderDelivery.silent => AttentionDeliveryKind.silent,
  };
}

/// Flutter 侧投递方式 → 内核枚举；null 表示跟随默认。
ReminderDelivery? reminderDeliveryOf(AttentionDeliveryKind? kind) {
  return switch (kind) {
    null => null,
    AttentionDeliveryKind.toast => ReminderDelivery.toast,
    AttentionDeliveryKind.confirm => ReminderDelivery.confirm,
    AttentionDeliveryKind.tray => ReminderDelivery.tray,
    AttentionDeliveryKind.sound => ReminderDelivery.sound,
    AttentionDeliveryKind.silent => ReminderDelivery.silent,
  };
}

/// 单条投递方式的中文文案；为空返回 null（由调用方决定「默认」文案）。
String? reminderDeliveryLabel(ReminderDelivery? delivery) {
  return attentionDeliveryOf(delivery)?.label;
}
