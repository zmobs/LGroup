import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;

import '../../../core/app_lifecycle_tracker.dart';
import '../data/reminder_preferences_store.dart';
import '../domain/attention_event.dart';
import '../domain/attention_rule.dart';
import '../domain/reminder_preferences.dart';

/// 注意力提醒的统一投递队列。
///
/// 规则可以自己指定投递方式，也可以留空跟随 [ReminderPreferences] 的全局
/// 默认。confirm 进入 FIFO 队列，一次只展示一条，必须由用户确认后才继续；
/// 其余方式只投递一次，事件本身由规则服务留在待确认列表里。后台/最小化时
/// 应用内提示改走托盘兜底，回到应用后仍可在提醒中心看到。
class AttentionDelivery extends ChangeNotifier {
  AttentionDelivery({
    bool Function()? isForeground,
    this.onToast,
    this.onTray,
    this.onSystemNotify,
    this.onSound,
    this.onAcknowledge,
    this.onDelivered,
    this.preferencesStore,
    ReminderPreferences initialPreferences = ReminderPreferences.defaults,
  }) : _isForeground = isForeground ?? _defaultForeground,
       _preferences = initialPreferences;

  final bool Function() _isForeground;
  final void Function(String message)? onToast;
  final Future<void> Function(String title, String message)? onTray;

  /// 后台系统通知；Windows toast / macOS 通知中心 / Linux notify-send。
  final Future<void> Function(String title, String message)? onSystemNotify;
  final Future<void> Function(String path, double volume)? onSound;
  final Future<void> Function(AttentionEvent event)? onAcknowledge;
  final Future<void> Function(String ruleId)? onDelivered;
  final ReminderPreferencesStore? preferencesStore;
  final Queue<AttentionEvent> _queue = Queue<AttentionEvent>();

  ReminderPreferences _preferences;
  AttentionEvent? _current;

  /// 当前生效的提醒偏好。
  ReminderPreferences get preferences => _preferences;

  /// 当前应该展示的确认弹窗事件；一次只有一条。
  AttentionEvent? get current => _current;

  /// 仍在等待确认的事件数量（含当前展示的一条）。
  int get pendingCount => _queue.length;

  List<AttentionEvent> get pendingEvents => List.unmodifiable(_queue);

  bool get isForeground => _isForeground();

  /// 从偏好文件加载全局默认设置。
  Future<void> load() async {
    final store = preferencesStore;
    if (store == null) {
      return;
    }
    _preferences = await store.load();
    notifyListeners();
  }

  /// 切换数据目录时重新加载对应目录下的偏好。
  Future<void> setDirectory(Directory directory) async {
    await preferencesStore?.setDirectory(directory);
    await load();
  }

  /// 修改并落盘全局默认设置。
  Future<void> setPreferences(ReminderPreferences preferences) async {
    _preferences = preferences;
    notifyListeners();
    await preferencesStore?.save(preferences);
  }

  /// 规则触发时调用。
  void enqueue(AttentionEvent event) {
    final kind = event.rule.delivery ?? _preferences.defaultDelivery;
    final foreground = _isForeground();
    switch (kind) {
      case AttentionDeliveryKind.toast:
        if (foreground) {
          onToast?.call(event.message);
        } else {
          _trayFallback(event.message);
        }
      case AttentionDeliveryKind.tray:
        unawaited(onTray?.call('千里眼提醒', event.message));
      case AttentionDeliveryKind.sound:
        if (foreground) {
          final preferences = _preferences;
          final path = preferences.soundPath;
          if (path != null && path.isNotEmpty) {
            unawaited(onSound?.call(path, preferences.soundVolume));
          }
        } else {
          _trayFallback(event.message);
        }
      case AttentionDeliveryKind.silent:
        break;
      case AttentionDeliveryKind.confirm:
        _queue.add(event);
        if (!foreground) {
          _trayFallback(event.message);
        }
        _pump();
        return;
    }
    unawaited(onDelivered?.call(event.rule.id));
  }

  void _trayFallback(String message) {
    if (_preferences.trayWhenBackground) {
      unawaited(onTray?.call('千里眼提醒', message));
    }
    if (_preferences.systemNotificationWhenBackground) {
      unawaited(onSystemNotify?.call('千里眼提醒', message));
    }
  }

  /// 提醒中心（日记提醒 / 外部通知）到点时的投递。
  ///
  /// 应用内横幅由 `ReminderService` 自己排队，这里只补「看不见的时候」：
  /// 后台/最小化时按 [ReminderPreferences.trayWhenBackground] 写托盘提示，
  /// 按 [ReminderPreferences.systemNotificationWhenBackground] 发系统通知，
  /// 配了提示音就按音量播一次。全局投递方式选「静默」时整条链路静默，
  /// 只留应用内横幅，回到应用才看得到——这是提醒的唯一总开关。
  Future<void> deliverReminder({
    required String title,
    required String message,
    AttentionDeliveryKind? delivery,
    String? senderId,
  }) async {
    final preferences = _preferences;
    // 该发信人已静音：只保留应用内列表与横幅，外部通道全部跳过。
    if (preferences.isSenderMuted(senderId)) {
      return;
    }
    final kind = delivery ?? preferences.defaultDelivery;
    switch (kind) {
      case AttentionDeliveryKind.silent:
        return;
      case AttentionDeliveryKind.tray:
        unawaited(onTray?.call(title, message));
        if (preferences.systemNotificationWhenBackground) {
          unawaited(onSystemNotify?.call(title, message));
        }
        return;
      case AttentionDeliveryKind.sound:
        if (_isForeground()) {
          await _playSound(preferences);
        } else {
          _reminderBackgroundFallback(title, message, preferences);
        }
        return;
      case AttentionDeliveryKind.toast:
      case AttentionDeliveryKind.confirm:
        // 日记提醒的应用内横幅由 ReminderService 自己排队；这里的 confirm
        // 只表示「到点后仍需用户确认」，没有额外弹窗。
        if (!_isForeground()) {
          _reminderBackgroundFallback(title, message, preferences);
        }
        await _playSound(preferences);
        return;
    }
  }

  void _reminderBackgroundFallback(
    String title,
    String message,
    ReminderPreferences preferences,
  ) {
    if (preferences.trayWhenBackground) {
      unawaited(onTray?.call(title, message));
    }
    if (preferences.systemNotificationWhenBackground) {
      unawaited(onSystemNotify?.call(title, message));
    }
  }

  Future<void> _playSound(ReminderPreferences preferences) async {
    final path = preferences.soundPath;
    if (path == null || path.isEmpty) {
      return;
    }
    await onSound?.call(path, preferences.soundVolume);
  }

  /// 启动时恢复落盘但未确认的 confirm 事件。
  void restore(Iterable<AttentionEvent> events) {
    for (final event in events) {
      final kind = event.rule.delivery ?? _preferences.defaultDelivery;
      if (kind != AttentionDeliveryKind.confirm ||
          _queue.any((item) => item.id == event.id)) {
        continue;
      }
      _queue.add(event);
    }
    _pump();
  }

  /// 用户点「知道了」或「复位」后调用，队列自动推进到下一条。
  Future<void> acknowledgeCurrent() async {
    final event = _current;
    if (event == null) {
      return;
    }
    _current = null;
    notifyListeners();
    await onAcknowledge?.call(event);
    if (_queue.isNotEmpty && identical(_queue.first, event)) {
      _queue.removeFirst();
    }
    _pump();
  }

  /// 从待确认列表里直接确认任意一条。
  Future<void> acknowledge(AttentionEvent event) async {
    if (identical(_current, event)) {
      await acknowledgeCurrent();
      return;
    }
    if (!_queue.remove(event)) {
      return;
    }
    await onAcknowledge?.call(event);
    notifyListeners();
  }

  /// 切换数据目录时清空内存队列；落盘状态由规则服务重新加载。
  void clear() {
    _queue.clear();
    _current = null;
    notifyListeners();
  }

  void _pump() {
    if (_current != null || _queue.isEmpty) {
      notifyListeners();
      return;
    }
    _current = _queue.first;
    notifyListeners();
  }

  static bool _defaultForeground() =>
      AppLifecycleTracker.instance.state == AppLifecycleState.resumed;
}
