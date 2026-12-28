import 'dart:async';

/// Hub 运行期事件总线：Hub 侧模块（Room / Orchestrator）把变更写入 SQLite 后在这里广播，
/// 控制端点的 `/v1/events`（SSE）与测试订阅同一份事件流。
///
/// 事件是 JSON 可编码的 Map，必带 `type`（如 `message.created`、`bot.run.finished`）。
/// 总线是同步广播：`emit` 返回时所有监听者都已按序收到事件（监听者自己负责异步处理）。
class HubEventBus {
  final StreamController<Map<String, dynamic>> _controller =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);

  bool _closed = false;

  Stream<Map<String, dynamic>> get stream => _controller.stream;

  bool get isClosed => _closed;

  void emit(String type, [Map<String, dynamic> payload = const {}]) {
    if (_closed) {
      return;
    }
    _controller.add(<String, dynamic>{'type': type, ...payload});
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _controller.close();
  }
}
