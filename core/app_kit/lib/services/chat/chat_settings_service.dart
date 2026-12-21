import 'package:flutter/foundation.dart';

import '../../models/chat_models.dart';

/// 终端聊天室的本机设置在进程内共享的状态。
///
/// 共享的 `ChatService` 由首页持有、跨聊天页存活，而「已读回执 / 机器人上下文 /
/// 机器人使用确认」原本只存在某个凭据副本或聊天页 State 里。这里做一层共享，
/// 让首页、聊天页和后续常驻连接都能读到同一份设置。
///
/// 只做内存共享与变更通知，**不负责持久化**：开关仍随 [ChatCredentials] 落盘，
/// 读凭据后通过 [syncFrom] 回填。
class ChatSettingsService extends ChangeNotifier {
  ChatSettingsService._();

  static final ChatSettingsService instance = ChatSettingsService._();

  bool _readReceiptsEnabled = true;
  bool _botContextEnabled = true;
  bool _botConsentAccepted = false;

  bool get readReceiptsEnabled => _readReceiptsEnabled;

  bool get botContextEnabled => _botContextEnabled;

  bool get botConsentAccepted => _botConsentAccepted;

  void setReadReceiptsEnabled(bool value) {
    if (_readReceiptsEnabled == value) {
      return;
    }
    _readReceiptsEnabled = value;
    notifyListeners();
  }

  void setBotContextEnabled(bool value) {
    if (_botContextEnabled == value) {
      return;
    }
    _botContextEnabled = value;
    notifyListeners();
  }

  void setBotConsentAccepted(bool value) {
    if (_botConsentAccepted == value) {
      return;
    }
    _botConsentAccepted = value;
    notifyListeners();
  }

  /// 用一份凭据回填设置；值没有变化时不发通知。
  void syncFrom(ChatCredentials credentials) {
    final changed =
        _readReceiptsEnabled != credentials.readReceiptsEnabled ||
        _botContextEnabled != credentials.botContextEnabled ||
        _botConsentAccepted != credentials.botConsentAccepted;
    if (!changed) {
      return;
    }
    _readReceiptsEnabled = credentials.readReceiptsEnabled;
    _botContextEnabled = credentials.botContextEnabled;
    _botConsentAccepted = credentials.botConsentAccepted;
    notifyListeners();
  }
}
