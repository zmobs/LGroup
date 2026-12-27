import 'package:flutter/foundation.dart';

/// 防重复提交守卫（与具体 UI 解耦）。
///
/// 适用于非按钮入口（快捷键、页面级 handler、托盘/菜单触发等）：同一时刻只允许
/// 一个异步动作在途；正在执行时重复调用直接返回 `null`；动作结束（含异常）自动
/// 释放，不会把页面永久锁死。
///
/// 按钮类入口优先直接用 `AppBusyButton`；需要外部感知忙碌态时页面可监听本对象的
/// [busy]。完整约定见 `doc/ui-conventions.md` §4.3.3。
class PendingGuard extends ChangeNotifier {
  bool _busy = false;
  bool _disposed = false;

  /// 是否有动作正在执行。
  bool get busy => _busy;

  /// 执行 [action]；正在执行或已释放时直接返回 `null` 不重复触发。
  Future<T?> run<T>(Future<T> Function() action) async {
    if (_busy || _disposed) {
      return null;
    }
    _setBusy(true);
    try {
      return await action();
    } finally {
      _setBusy(false);
    }
  }

  void _setBusy(bool value) {
    if (_disposed) {
      return;
    }
    _busy = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
