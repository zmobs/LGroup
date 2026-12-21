import 'package:flutter/widgets.dart';

/// 全局应用生命周期观测器。
///
/// 只记录最近一次状态，不持有 BuildContext；机器人查询运行时状态时直接读它。
/// 默认 [AppLifecycleState.resumed]，因此不初始化 Flutter binding 的单元测试
/// 也能得到可用结果。
class AppLifecycleTracker with WidgetsBindingObserver {
  AppLifecycleTracker._();

  static final AppLifecycleTracker instance = AppLifecycleTracker._();

  AppLifecycleState _state = AppLifecycleState.resumed;
  bool _attached = false;

  AppLifecycleState get state => _state;

  void attach() {
    if (_attached) {
      return;
    }
    _attached = true;
    WidgetsBinding.instance.addObserver(this);
    final current = WidgetsBinding.instance.lifecycleState;
    if (current != null) {
      _state = current;
    }
  }

  void detach() {
    if (!_attached) {
      return;
    }
    _attached = false;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _state = state;
  }
}
