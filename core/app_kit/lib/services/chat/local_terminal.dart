import '../../models/chat_models.dart';
import 'chat_controller.dart';

/// 「本机」在设备名册里的那一项（主终端自己的 `primary` 实例）。
///
/// 桌面主终端本身就是一个 executor（合并连接 `roles=agent+chat`），可以承接
/// `remote_agent` 会话，所以分身对话把它当作一个可对话实例展示。识别只认稳定
/// 身份：优先席位 id（`selfSlot.id`），其次终端 id（`self.id`），绝不按名称猜。
///
/// 命名口径：本机是「主终端」，不是分身；界面上的徽标与提示文案都按这个区分。
extension LocalTerminalDevice on ChatController {
  /// 本机主终端实例；还没拿到席位/终端身份，或名册里没有它时返回 null。
  ChatDeviceStatus? get localPrimaryDevice {
    final slotId = selfSlot?.id ?? '';
    final terminalId = self?.id ?? '';
    if (slotId.isEmpty && terminalId.isEmpty) {
      return null;
    }
    for (final device in devices) {
      if (device.kind != ChatDeviceKind.primary) {
        continue;
      }
      if (slotId.isNotEmpty && device.slotId == slotId) {
        return device;
      }
      if (terminalId.isNotEmpty && device.terminalId == terminalId) {
        return device;
      }
    }
    return null;
  }

  /// [device] 是不是本机主终端这一项。
  ///
  /// 名册可能只带 `terminalId`（旧服务端没有 slot 信息），所以两个标识任一命中
  /// 都算同一台设备，调用方不必自己比对。
  bool isLocalPrimaryDevice(ChatDeviceStatus device) {
    final local = localPrimaryDevice;
    if (local == null) {
      return false;
    }
    if (local.terminalId.isNotEmpty && local.terminalId == device.terminalId) {
      return true;
    }
    return local.slotId.isNotEmpty && local.slotId == device.slotId;
  }
}
