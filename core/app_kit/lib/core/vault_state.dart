import 'package:flutter/foundation.dart';

/// 保险箱解锁状态的全局单一来源。
///
/// 解锁 / 锁箱只发生在组合根（`DoBuilderApp`）里，但顶部状态灯、设置页等处
/// 都要读同一份状态。以前靠 `AppScope` 重建把布尔值透传下去，页面被缓存或
/// 重建链路变化时容易读到旧值；这里改成显式通知，谁监听谁刷新。
class VaultState extends ChangeNotifier {
  VaultState._();

  static final VaultState instance = VaultState._();

  bool _unlocked = false;

  /// 是否存在可用的解锁会话；锁箱后立即变回 false。
  bool get unlocked => _unlocked;

  void setUnlocked(bool value) {
    if (_unlocked == value) {
      return;
    }
    _unlocked = value;
    notifyListeners();
  }
}
