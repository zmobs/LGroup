import 'dart:async';

import '../daemon/hub_event_bus.dart';
import '../task/hub_task_engine.dart';
import 'hub_link_session.dart';

/// 已解密的一条入站业务帧及其来源链路。
class HubLinkFrame {
  const HubLinkFrame({
    required this.peerId,
    required this.transport,
    required this.sessionId,
    required this.frame,
    this.profile = const <String, dynamic>{},
    this.purpose = 'lan',
  });

  final String peerId;
  final HubLinkTransport transport;
  final String sessionId;
  final Map<String, dynamic> frame;

  /// 握手上报的对端档案（只读；来源可信，不取自业务帧）。
  final Map<String, dynamic> profile;

  /// 握手协商的连接用途（`lan` / `relay` / `ui` / `task` 等）。
  final String purpose;

  /// 对端终端的设备 ID（与 [peerId] 同源，由握手 deviceId 解析）。
  String get terminalId => peerId;
}

/// 一条当前就绪的链路（供客户端广播按 peer 去重与识别握手档案）。
class HubReadyLink {
  const HubReadyLink({
    required this.peerId,
    required this.transport,
    required this.session,
  });

  final String peerId;
  final HubLinkTransport transport;
  final HubLinkSession session;
}

/// Hub 侧链路管理器：按 peer 维护 `lan` / `relay` 多条 [HubLinkSession]，
/// 在线状态由已就绪链路派生（与云端无关），选路 LAN 优先、relay 兜底。
///
/// 同时实现 [HubTaskLinkPort]：任务引擎只关心"选哪条链路/是否发成功"。
class HubLinkManager implements HubTaskLinkPort {
  HubLinkManager({HubEventBus? events, DateTime Function()? clock})
    : _events = events,
      _clock = clock ?? DateTime.now;

  final HubEventBus? _events;
  final DateTime Function() _clock;

  final Map<String, Map<HubLinkTransport, HubLinkSession>> _links =
      <String, Map<HubLinkTransport, HubLinkSession>>{};
  final Map<String, int> _lastSeenMs = <String, int>{};
  final Map<HubLinkSession, StreamSubscription<Map<String, dynamic>>>
  _frameSubscriptions =
      <HubLinkSession, StreamSubscription<Map<String, dynamic>>>{};
  final Map<HubLinkSession, StreamSubscription<void>> _doneSubscriptions =
      <HubLinkSession, StreamSubscription<void>>{};
  final StreamController<HubLinkFrame> _frames =
      StreamController<HubLinkFrame>.broadcast();

  bool _closed = false;

  /// 握手完成并注册后的入站业务帧流（已解密）。
  Stream<HubLinkFrame> get frames => _frames.stream;

  bool get isClosed => _closed;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  /// 等待会话握手就绪后登记；失败/未就绪不进入在线集合。
  Future<bool> attachSession(String peerId, HubLinkSession session) async {
    if (_closed) {
      throw StateError('HubLinkManager 已关闭');
    }
    final id = peerId.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(peerId, 'peerId', 'peerId 不能为空');
    }
    final ready = await session.ready;
    if (_closed || !ready || session.state != HubLinkState.ready) {
      return false;
    }
    final transport = session.transport;
    final existing = _links[id]?[transport];
    if (existing != null && !identical(existing, session)) {
      await _dropSession(existing, closeSession: true);
    }
    final map = _links.putIfAbsent(
      id,
      () => <HubLinkTransport, HubLinkSession>{},
    );
    map[transport] = session;
    _lastSeenMs[id] = _nowMs();
    _frameSubscriptions[session] = session.frames.listen((frame) {
      if (_closed) {
        return;
      }
      _lastSeenMs[id] = _nowMs();
      if (!_frames.isClosed) {
        _frames.add(
          HubLinkFrame(
            peerId: id,
            transport: transport,
            sessionId: session.sessionId ?? '',
            frame: frame,
            profile: session.peerProfile,
            purpose: session.purpose,
          ),
        );
      }
    }, onError: (Object _) {});
    _doneSubscriptions[session] = session.done
        .then((_) async {
          if (_closed) {
            return;
          }
          await _dropSession(session, closeSession: false);
        })
        .asStream()
        .listen((_) {});
    _emitChanged(id);
    return true;
  }

  /// 握手完成后按会话解析出的 `deviceId` 登记（Hub 入站客户端连接用）。
  Future<bool> attachReadySession(HubLinkSession session) async {
    final ready = await session.ready;
    if (_closed || !ready || session.state != HubLinkState.ready) {
      return false;
    }
    final peerId = session.deviceId.trim();
    if (peerId.isEmpty) {
      await session.close();
      return false;
    }
    return attachSession(peerId, session);
  }

  /// 移除某条链路（不主动关闭会话或按 [closeSession] 关闭）。
  Future<bool> removeLink(String peerId, HubLinkTransport transport) async {
    final session = _links[peerId.trim()]?[transport];
    if (session == null) {
      return false;
    }
    await _dropSession(session, closeSession: true);
    return true;
  }

  /// 断开并移除某 peer 的全部链路（撤销信任 / 失联清理用）。
  Future<void> removePeer(String peerId) async {
    final id = peerId.trim();
    final map = _links[id];
    if (map == null) {
      return;
    }
    for (final session in List<HubLinkSession>.of(map.values)) {
      await _dropSession(session, closeSession: true);
    }
  }

  bool isOnline(String peerId) {
    final map = _links[peerId.trim()];
    return map != null && map.values.any((session) => session.isReady);
  }

  /// 当前所有就绪链路（按 peerId 排序，同 peer 的 LAN 在 relay 之前）。
  List<HubReadyLink> readyLinks() {
    final ids = _links.keys.toList()..sort();
    final result = <HubReadyLink>[];
    for (final id in ids) {
      final map = _links[id];
      if (map == null) {
        continue;
      }
      for (final transport in const <HubLinkTransport>[
        HubLinkTransport.lan,
        HubLinkTransport.relay,
      ]) {
        final session = map[transport];
        if (session != null && session.isReady) {
          result.add(
            HubReadyLink(peerId: id, transport: transport, session: session),
          );
        }
      }
    }
    return result;
  }

  /// 某 peer 当前可用的传输类型（LAN 在前，relay 在后）。
  List<HubLinkTransport> transportsFor(String peerId) {
    final map = _links[peerId.trim()];
    if (map == null) {
      return const <HubLinkTransport>[];
    }
    return <HubLinkTransport>[
      if (map[HubLinkTransport.lan]?.isReady == true) HubLinkTransport.lan,
      if (map[HubLinkTransport.relay]?.isReady == true) HubLinkTransport.relay,
    ];
  }

  /// 当前在线 peer 的运行态快照（对齐 §10 `peers[]`，不含持久权威 online 列）。
  List<Map<String, dynamic>> peerSnapshots() {
    final ids = <String>{..._links.keys}..removeWhere((id) => !isOnline(id));
    final sorted = ids.toList()..sort();
    return <Map<String, dynamic>>[
      for (final id in sorted)
        <String, dynamic>{
          'peerId': id,
          'online': true,
          'transports': <String>[
            for (final transport in transportsFor(id)) transport.name,
          ],
          'sessionIds': <String, String>{
            for (final entry in _links[id]!.entries)
              if (entry.value.isReady && entry.value.sessionId != null)
                entry.key.name: entry.value.sessionId!,
          },
          'lastSeenAt': _lastSeenMs[id],
        },
    ];
  }

  // ---- HubTaskLinkPort ----

  /// 任务派发选路：LAN 优先，否则 relay；都无返回 null。
  @override
  String? pickTransport(String peerId) {
    final transports = transportsFor(peerId);
    if (transports.isEmpty) {
      return null;
    }
    return transports.first == HubLinkTransport.lan
        ? HubTaskEngine.transportLan
        : HubTaskEngine.transportRelay;
  }

  @override
  Future<bool> sendFrame(
    String peerId,
    String transport,
    Map<String, dynamic> frame,
  ) async {
    if (_closed) {
      return false;
    }
    final id = peerId.trim();
    final kind = _parseTransport(transport);
    final session = kind == null ? null : _links[id]?[kind];
    if (session == null || !session.isReady) {
      return false;
    }
    try {
      await session.send(frame);
      _lastSeenMs[id] = _nowMs();
      return true;
    } on Object {
      await _dropSession(session, closeSession: true);
      return false;
    }
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    final sessions = <HubLinkSession>[
      for (final map in _links.values) ...map.values,
    ];
    _links.clear();
    for (final session in sessions) {
      await _releaseSession(session, closeSession: true);
    }
    if (!_frames.isClosed) {
      await _frames.close();
    }
  }

  Future<void> _dropSession(
    HubLinkSession session, {
    required bool closeSession,
  }) async {
    var peerId = '';
    HubLinkTransport? transport;
    for (final entry in _links.entries) {
      for (final link in entry.value.entries) {
        if (identical(link.value, session)) {
          peerId = entry.key;
          transport = link.key;
          break;
        }
      }
      if (peerId.isNotEmpty) {
        break;
      }
    }
    if (peerId.isEmpty || transport == null) {
      return;
    }
    final map = _links[peerId];
    if (map != null && identical(map[transport], session)) {
      map.remove(transport);
      if (map.isEmpty) {
        _links.remove(peerId);
      }
    }
    await _releaseSession(session, closeSession: closeSession);
    if (!_closed) {
      _emitChanged(peerId);
    }
  }

  Future<void> _releaseSession(
    HubLinkSession session, {
    required bool closeSession,
  }) async {
    final frameSub = _frameSubscriptions.remove(session);
    if (frameSub != null) {
      try {
        await frameSub.cancel();
      } on Object {
        // 已结束的订阅忽略。
      }
    }
    final doneSub = _doneSubscriptions.remove(session);
    if (doneSub != null) {
      try {
        await doneSub.cancel();
      } on Object {
        // 同上。
      }
    }
    if (closeSession && session.state != HubLinkState.closed) {
      try {
        await session.close();
      } on Object {
        // 连接已断开时忽略。
      }
    }
  }

  void _emitChanged(String peerId) {
    if (_closed) {
      return;
    }
    final transports = transportsFor(peerId);
    _events?.emit('link.changed', <String, dynamic>{
      'peerId': peerId,
      'online': transports.isNotEmpty,
      'transports': <String>[for (final t in transports) t.name],
    });
    _events?.emit('device_status', <String, dynamic>{'peers': peerSnapshots()});
  }

  static HubLinkTransport? _parseTransport(String raw) {
    return switch (raw.trim()) {
      'lan' => HubLinkTransport.lan,
      'relay' => HubLinkTransport.relay,
      _ => null,
    };
  }
}
