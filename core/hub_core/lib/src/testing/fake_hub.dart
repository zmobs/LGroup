/// 测试用内存 Fake Hub：协议/存储/幂等逻辑的轻量替身，不开端口、不写磁盘。
///
/// 只模拟 Hub 的稳定业务 ID + 单调 `local_seq` + 广播语义，供 P0+ 的协议、客户端与
/// 状态机测试使用；生产实现见 `HubDaemon` / `HubDatabase`。
class FakeHub {
  final List<String> attachedPeers = <String>[];
  final Map<String, FakePeer> _peers = <String, FakePeer>{};
  final List<Map<String, dynamic>> received = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> broadcasts = <Map<String, dynamic>>[];
  final Map<String, Map<String, dynamic>> _messagesById =
      <String, Map<String, dynamic>>{};
  final List<String> _messageOrder = <String>[];
  int _localSeq = 0;
  bool closed = false;

  int get localSeq => _localSeq;

  FakePeer connectPeer(String peerId) {
    final peer = FakePeer(peerId);
    attach(peer);
    return peer;
  }

  void attach(FakePeer peer) {
    if (closed) {
      throw StateError('FakeHub 已关闭');
    }
    _peers[peer.peerId] = peer;
    if (!attachedPeers.contains(peer.peerId)) {
      attachedPeers.add(peer.peerId);
    }
    peer._attach(this);
  }

  void detach(String peerId) {
    final peer = _peers.remove(peerId);
    attachedPeers.remove(peerId);
    if (peer != null) {
      peer._detach();
    }
  }

  void _receiveFrom(String peerId, Map<String, dynamic> frame) {
    if (closed) {
      return;
    }
    received.add(Map<String, dynamic>.from(frame));
    final type = frame['type'];
    if (type == 'message') {
      final id = frame['id'];
      if (id is String && id.isNotEmpty) {
        appendMessage(
          id: id,
          topicId: '${frame['topicId'] ?? ''}',
          senderId: '${frame['senderId'] ?? peerId}',
          text: '${frame['text'] ?? ''}',
        );
      }
    }
  }

  /// 幂等追加消息：同 `id` 重发返回已有 `localSeq`，不重复占序。
  int appendMessage({
    required String id,
    String topicId = '',
    String senderId = '',
    String text = '',
    String kind = 'text',
  }) {
    if (id.isEmpty) {
      throw ArgumentError.value(id, 'id', '消息 id 不能为空');
    }
    final existing = _messagesById[id];
    if (existing != null) {
      return existing['localSeq'] as int;
    }
    final seq = ++_localSeq;
    _messagesById[id] = <String, dynamic>{
      'id': id,
      'localSeq': seq,
      'topicId': topicId,
      'senderId': senderId,
      'text': text,
      'kind': kind,
    };
    _messageOrder.add(id);
    return seq;
  }

  Map<String, dynamic>? message(String id) {
    final message = _messagesById[id];
    return message == null ? null : Map<String, dynamic>.from(message);
  }

  /// 按 `localSeq` 升序返回 (afterSeq, limit] 的消息，用于重连增量补拉测试。
  List<Map<String, dynamic>> historyAfter(int afterSeq, {int limit = 100}) {
    final result = <Map<String, dynamic>>[];
    for (final id in _messageOrder) {
      final message = _messagesById[id]!;
      final seq = message['localSeq'] as int;
      if (seq > afterSeq) {
        result.add(Map<String, dynamic>.from(message));
        if (result.length >= limit) {
          break;
        }
      }
    }
    return result;
  }

  /// Hub 向所有已连接 peer 广播一帧（并记录在 [broadcasts]）。
  void broadcast(Map<String, dynamic> frame) {
    if (closed) {
      return;
    }
    final copy = Map<String, dynamic>.from(frame);
    broadcasts.add(copy);
    for (final peer in _peers.values) {
      peer._deliver(copy);
    }
  }

  /// Hub 向指定 peer 发送一帧；peer 未连接返回 false。
  bool sendTo(String peerId, Map<String, dynamic> frame) {
    final peer = _peers[peerId];
    if (peer == null || closed) {
      return false;
    }
    peer._deliver(Map<String, dynamic>.from(frame));
    return true;
  }

  void close() {
    closed = true;
    for (final peer in _peers.values) {
      peer._detach();
    }
    _peers.clear();
    attachedPeers.clear();
  }
}

/// 测试用内存 Fake Peer：连接 [FakeHub] 后发送帧进入 Hub，接收 Hub 的广播/单播。
class FakePeer {
  FakePeer(this.peerId);

  final String peerId;
  final List<Map<String, dynamic>> sent = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> received = <Map<String, dynamic>>[];
  FakeHub? _hub;

  FakeHub? get hub => _hub;

  bool get isAttached => _hub != null;

  void _attach(FakeHub hub) {
    _hub = hub;
  }

  void _detach() {
    _hub = null;
  }

  void _deliver(Map<String, dynamic> frame) {
    received.add(Map<String, dynamic>.from(frame));
  }

  /// 向所连接的 FakeHub 发送一帧；未连接时抛 [StateError]。
  void send(Map<String, dynamic> frame) {
    final hub = _hub;
    if (hub == null) {
      throw StateError('FakePeer($peerId) 未连接 FakeHub');
    }
    final copy = Map<String, dynamic>.from(frame);
    sent.add(copy);
    hub._receiveFrom(peerId, copy);
  }

  void detach() {
    final hub = _hub;
    _hub = null;
    hub?.detach(peerId);
  }

  void clearReceived() {
    received.clear();
  }

  void clearSent() {
    sent.clear();
  }
}
