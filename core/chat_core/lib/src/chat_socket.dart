import 'dart:async';

/// 聊天会话的传输接缝。
///
/// 默认实现是 `ChatSession` 自己开的 WebSocket；daemon 合并连接时改由
/// `AgentWsClient` 的唯一 socket 转发，两者共用同一套会话状态机。
abstract interface class ChatSocketTransport {
  /// 服务端原始帧（String / bytes），由会话自己解码。
  Stream<Object?> get frames;

  /// socket 是否处于可发送状态。
  bool get isOpen;

  /// 发送一帧；返回是否真的交给了传输层（连接不可用时返回 false）。
  bool send(Map<String, dynamic> frame);

  Future<void> close();
}

/// 把一条已存在的 socket 桥接给 [ChatSession]。
///
/// 由持有 socket 的一方（`ChatConnection.onFrameMirror` / `AgentWsClient`）
/// 负责 `bindSender` / `addFrame` / `markOpen` / `markClosed`，`ChatSession`
/// 只把它当成普通传输。连接断开不会关闭帧流：重连后同一会话继续复用这个
/// 订阅，避免会话在每次重连时重建。
class ChatSocketBridge implements ChatSocketTransport {
  ChatSocketBridge();

  final StreamController<Object?> _frames =
      StreamController<Object?>.broadcast();

  void Function(Map<String, dynamic> frame)? _send;
  bool _open = false;

  /// 传输层断开通知：会话据此把状态切回 disconnected（不自行重连）。
  void Function()? onClosed;

  @override
  Stream<Object?> get frames => _frames.stream;

  @override
  bool get isOpen => _open;

  /// 由持有 socket 的一方绑定发送实现；重连后重新绑定。
  void bindSender(void Function(Map<String, dynamic> frame) send) {
    _send = send;
  }

  /// 收到一帧原始数据（原始文本或已解码 Map）：原样交给会话处理。
  void addFrame(Object? raw) {
    if (!_frames.isClosed) {
      _frames.add(raw);
    }
  }

  void markOpen() {
    _open = true;
  }

  void markClosed() {
    _open = false;
    onClosed?.call();
  }

  @override
  bool send(Map<String, dynamic> frame) {
    final sender = _send;
    if (!_open || sender == null) {
      return false;
    }
    sender(frame);
    return true;
  }

  @override
  Future<void> close() async {
    _open = false;
    _send = null;
    if (!_frames.isClosed) {
      await _frames.close();
    }
  }
}
