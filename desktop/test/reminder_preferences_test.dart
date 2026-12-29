import 'package:lgroup_app_kit/modules/dashboard/application/attention_delivery.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/attention_event.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/attention_rule.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_metric.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/reminder_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

AttentionEvent _event({AttentionDeliveryKind? delivery}) {
  final rule = AttentionRule(
    id: 'rule-1',
    panelId: 'panel',
    metricId: 'panel.value',
    comparator: AttentionComparator.gte,
    threshold: 80,
    delivery: delivery,
  );
  return AttentionEvent(
    id: 'event-1',
    rule: rule,
    panelTitle: '面板',
    metric: DashboardMetric(
      id: 'panel.value',
      label: '数值',
      value: 90,
      updatedAt: DateTime(2026),
    ),
    firedAt: DateTime(2026),
  );
}

void main() {
  test('提醒偏好可往返序列化，损坏值回退默认值', () {
    final preferences = ReminderPreferences(
      defaultDelivery: AttentionDeliveryKind.sound,
      soundPath: 'C:/sounds/alarm.wav',
      soundVolume: 0.4,
      trayWhenBackground: false,
      systemNotificationWhenBackground: false,
    );
    final restored = ReminderPreferences.fromJson(preferences.toJson());
    expect(restored.defaultDelivery, AttentionDeliveryKind.sound);
    expect(restored.soundPath, 'C:/sounds/alarm.wav');
    expect(restored.soundVolume, 0.4);
    expect(restored.trayWhenBackground, isFalse);
    expect(restored.systemNotificationWhenBackground, isFalse);

    // 旧文件没有这个键：默认打开，升级后后台提醒立刻可达。
    expect(
      ReminderPreferences.fromJson({'trayWhenBackground': true})
          .systemNotificationWhenBackground,
      isTrue,
    );

    final fallback = ReminderPreferences.fromJson({
      'defaultDelivery': 'unknown',
      'soundVolume': 9,
    });
    expect(fallback.defaultDelivery, AttentionDeliveryKind.toast);
    expect(fallback.soundVolume, 1.0);
  });

  test('日记提醒后台投递：托盘 + 系统通知 + 提示音，前台只补提示音', () async {
    var foreground = false;
    final trays = <String>[];
    final system = <String>[];
    final sounds = <String>[];
    final delivery = AttentionDelivery(
      isForeground: () => foreground,
      onTray: (title, message) async => trays.add('$title：$message'),
      onSystemNotify: (title, message) async => system.add('$title：$message'),
      onSound: (path, _) async => sounds.add(path),
      initialPreferences: const ReminderPreferences(
        soundPath: 'C:/sounds/alarm.wav',
      ),
    );

    await delivery.deliverReminder(title: '日记提醒', message: '该写日记了');
    expect(trays, ['日记提醒：该写日记了']);
    expect(system, ['日记提醒：该写日记了']);
    expect(sounds, ['C:/sounds/alarm.wav']);

    foreground = true;
    trays.clear();
    system.clear();
    sounds.clear();
    await delivery.deliverReminder(title: '日记提醒', message: '该写日记了');
    // 前台已有应用内横幅，不再重复弹系统通知 / 托盘。
    expect(trays, isEmpty);
    expect(system, isEmpty);
    expect(sounds, ['C:/sounds/alarm.wav']);
  });

  test('静默是提醒总开关：不写托盘、不发系统通知、不播提示音', () async {
    var trays = 0;
    var system = 0;
    var sounds = 0;
    final delivery = AttentionDelivery(
      isForeground: () => false,
      onTray: (_, _) async => trays++,
      onSystemNotify: (_, _) async => system++,
      onSound: (_, _) async => sounds++,
      initialPreferences: const ReminderPreferences(
        defaultDelivery: AttentionDeliveryKind.silent,
        soundPath: 'C:/sounds/alarm.wav',
      ),
    );

    await delivery.deliverReminder(title: '日记提醒', message: '该写日记了');
    expect(trays, 0);
    expect(system, 0);
    expect(sounds, 0);
  });

  test('静音发信人：偏好可往返，静音后跳过托盘/系统通知/提示音', () async {
    final preferences = const ReminderPreferences(
      soundPath: 'C:/sounds/alarm.wav',
    ).copyWith(mutedSenderIds: const <String>{'app_1'});
    final restored = ReminderPreferences.fromJson(preferences.toJson());
    expect(restored.mutedSenderIds, <String>{'app_1'});
    expect(restored.isSenderMuted('app_1'), isTrue);
    expect(restored.isSenderMuted('app_2'), isFalse);
    expect(restored.isSenderMuted(null), isFalse);

    var trays = 0;
    var system = 0;
    var sounds = 0;
    final delivery = AttentionDelivery(
      isForeground: () => false,
      onTray: (_, _) async => trays++,
      onSystemNotify: (_, _) async => system++,
      onSound: (_, _) async => sounds++,
      initialPreferences: preferences,
    );
    await delivery.deliverReminder(
      title: '通知 · 构建系统',
      message: '构建失败',
      senderId: 'app_1',
    );
    expect(trays, 0);
    expect(system, 0);
    expect(sounds, 0);

    await delivery.deliverReminder(
      title: '通知 · 其它应用',
      message: '构建成功',
      senderId: 'app_2',
    );
    expect(trays, 1);
    expect(system, 1);
    expect(sounds, 1);
  });

  test('关闭后台开关后只保留另一边', () async {
    var trays = 0;
    var system = 0;
    final delivery = AttentionDelivery(
      isForeground: () => false,
      onTray: (_, _) async => trays++,
      onSystemNotify: (_, _) async => system++,
      initialPreferences: const ReminderPreferences(trayWhenBackground: false),
    );

    await delivery.deliverReminder(title: '日记提醒', message: '该写日记了');
    expect(trays, 0);
    expect(system, 1);
  });

  test('旧规则里保存的投递方式继续有效，新规则可留空跟随全局', () {
    final legacy = AttentionRule.fromJson({
      'id': 'r',
      'panelId': 'p',
      'metricId': 'p.value',
      'comparator': 'gte',
      'threshold': 80,
      'delivery': 'confirm',
      'enabled': true,
    });
    expect(legacy?.delivery, AttentionDeliveryKind.confirm);

    final current = AttentionRule.fromJson({
      'id': 'r',
      'panelId': 'p',
      'metricId': 'p.value',
      'comparator': 'gte',
      'threshold': 80,
    });
    expect(current?.delivery, isNull);
    expect(current?.toJson()['delivery'], isNull);
  });

  test('规则未指定方式时按全局默认投递', () {
    var toasts = 0;
    var sounds = 0;
    final delivery = AttentionDelivery(
      isForeground: () => true,
      onToast: (_) => toasts++,
      onSound: (_, _) async {
        sounds++;
      },
      initialPreferences: ReminderPreferences(
        defaultDelivery: AttentionDeliveryKind.sound,
        soundPath: 'C:/sounds/alarm.wav',
      ),
    );

    delivery.enqueue(_event());
    expect(toasts, 0);
    expect(sounds, 1);

    delivery.enqueue(_event(delivery: AttentionDeliveryKind.toast));
    expect(toasts, 1);
    expect(sounds, 1);
  });

  test('静默与确认弹窗各自走自己的队列语义', () {
    var delivered = 0;
    final delivery = AttentionDelivery(
      isForeground: () => true,
      onDelivered: (_) async {
        delivered++;
      },
    );

    delivery.enqueue(_event(delivery: AttentionDeliveryKind.silent));
    expect(delivery.pendingCount, 0);
    expect(delivered, 1);

    delivery.enqueue(_event(delivery: AttentionDeliveryKind.confirm));
    expect(delivery.pendingCount, 1);
    expect(delivery.current, isNotNull);
  });
}
