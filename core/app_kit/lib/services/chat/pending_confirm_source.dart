import 'package:flutter/foundation.dart' show Listenable;
import 'package:lgroup_chat_core/lgroup_chat_core.dart';

/// 待确认权限请求的最小数据源，供全局补弹宿主消费。
///
/// [ChatController] 继承本接口；测试与轻量宿主也可以只实现这几项。
abstract interface class PendingConfirmSource implements Listenable {
  /// 仍等待本机答复的确认卡（重连补发 + 在线新到），按最新在前。
  List<ChatMessage> get pendingConfirms;

  /// 聊天连接是否处于 ready 状态；重连 ready 后列表才是服务端权威快照。
  bool get isConnected;

  /// 本机是否为主终端（派发前审批卡只有主终端能确认）。
  bool get isServerOwner;

  /// 对一张确认卡表态；服务端会把结果广播回所有终端。
  void respondBotConfirm({required String confirmId, required bool approved});
}
