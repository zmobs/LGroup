import 'capability_types.dart';

/// 有状态能力一次会话的生命周期状态。
enum CapabilitySessionState {
  running('running'),
  completed('completed'),
  stopped('stopped'),
  failed('failed');

  const CapabilitySessionState(this.wire);

  final String wire;

  /// 是否还在占用资源（只有 running 需要 stop / 回收）。
  bool get active => this == CapabilitySessionState.running;

  static CapabilitySessionState? tryParse(Object? value) {
    final text = value is String ? value.trim() : '';
    for (final state in values) {
      if (state.wire == text) {
        return state;
      }
    }
    return null;
  }
}

/// 有状态能力的一次会话记录：由宿主（daemon）持有，CLI 只能通过控制面查询。
///
/// 记录只保存「谁在跑、跑到哪一步」；图片、句柄等真实结果在
/// [CapabilitySession.data] 里，由能力自己的会话实现填充。
class CapabilitySession {
  const CapabilitySession({
    required this.id,
    required this.capabilityId,
    required this.state,
    required this.startedAt,
    required this.updatedAt,
    this.message = '',
    this.data,
  });

  final String id;
  final String capabilityId;
  final CapabilitySessionState state;
  final DateTime startedAt;
  final DateTime updatedAt;
  final String message;
  final Object? data;

  bool get active => state.active;

  CapabilitySession copyWith({
    CapabilitySessionState? state,
    DateTime? updatedAt,
    String? message,
    Object? data,
    bool clearData = false,
  }) => CapabilitySession(
    id: id,
    capabilityId: capabilityId,
    state: state ?? this.state,
    startedAt: startedAt,
    updatedAt: updatedAt ?? this.updatedAt,
    message: message ?? this.message,
    data: clearData ? null : (data ?? this.data),
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'capabilityId': capabilityId,
    'state': state.wire,
    'active': active,
    'startedAt': startedAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    if (message.isNotEmpty) 'message': message,
    if (data != null) 'data': data,
  };
}

/// 会话注册表：每个宿主进程一个，按 sessionId 管理有状态能力。
///
/// 只做记账，不启动/停止任何东西——真正的生命周期在能力自己的
/// [CapabilitySessionHandler] 里。这样文档、控制面与 CLI 看的是同一份账本。
class CapabilitySessions {
  CapabilitySessions({DateTime Function()? clock, this.maxRetained = 32})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  /// 账本最多保留多少条会话；超出时按结束时间淘汰最旧的已结束会话。
  ///
  /// 活跃会话不淘汰（生命周期归宿主），全是活跃会话时条数会暂时超出上限。
  final int maxRetained;

  final Map<String, CapabilitySession> _byId = <String, CapabilitySession>{};
  int _counter = 0;

  /// 生成一个全局唯一、可读的会话 id（`sess_<毫秒>_<序号>`）。
  String nextId() {
    final stamp = _clock().millisecondsSinceEpoch;
    _counter += 1;
    return 'sess_${stamp}_$_counter';
  }

  CapabilitySession create({
    required String id,
    required String capabilityId,
    CapabilitySessionState state = CapabilitySessionState.running,
    String message = '',
    Object? data,
  }) {
    final now = _clock();
    final session = CapabilitySession(
      id: id,
      capabilityId: capabilityId,
      state: state,
      startedAt: now,
      updatedAt: now,
      message: message,
      data: data,
    );
    _byId[id] = session;
    _prune();
    return session;
  }

  CapabilitySession? find(String id) => _byId[id];

  /// 更新一条会话；不存在时返回 null。
  CapabilitySession? update(
    String id, {
    CapabilitySessionState? state,
    String? message,
    Object? data,
    bool clearData = false,
  }) {
    final current = _byId[id];
    if (current == null) {
      return null;
    }
    final next = current.copyWith(
      state: state,
      updatedAt: _clock(),
      message: message,
      data: data,
      clearData: clearData,
    );
    _byId[id] = next;
    return next;
  }

  CapabilitySession? remove(String id) => _byId.remove(id);

  /// 稳定排序：先按开始时间，再按 id。
  List<CapabilitySession> list() {
    final sessions = _byId.values.toList();
    sessions.sort((a, b) {
      final byTime = a.startedAt.compareTo(b.startedAt);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    return sessions;
  }

  Iterable<CapabilitySession> get active =>
      _byId.values.where((session) => session.active);

  bool get isEmpty => _byId.isEmpty;

  int get length => _byId.length;

  /// 淘汰旧会话，避免长时间运行的 daemon 无限增长。
  ///
  /// 账本按「总条数」控制：超过 [maxRetained] 时优先淘汰已结束的旧会话；
  /// 如果全是活跃会话，一个都淘汰不掉（生命周期归宿主，宿主退出前调
  /// `closeSessions()` 收敛），此时条数会暂时超出上限。
  void _prune() {
    if (_byId.length <= maxRetained) {
      return;
    }
    final finished = _byId.values.where((session) => !session.active).toList()
      ..sort((a, b) => a.updatedAt.compareTo(b.updatedAt));
    var overflow = _byId.length - maxRetained;
    for (final session in finished) {
      if (overflow <= 0) {
        break;
      }
      _byId.remove(session.id);
      overflow -= 1;
    }
  }
}

/// 有状态能力的生命周期钩子；宿主把它接到自己的会话实现上。
///
/// [start] 收到的 [sessionId] 由宿主生成，能力实现只负责把它和自己的资源
/// （子进程、窗口、句柄）关联起来；返回结果的 `data.state` 会写回会话记录。
class CapabilitySessionHandler {
  const CapabilitySessionHandler({
    required this.start,
    required this.status,
    required this.stop,
  });

  final Future<CapabilityResult> Function(
    CapabilityContext context,
    String sessionId,
    Map<String, dynamic> args,
  )
  start;

  final Future<CapabilityResult> Function(
    CapabilityContext context,
    String sessionId,
  )
  status;

  final Future<CapabilityResult> Function(
    CapabilityContext context,
    String sessionId,
  )
  stop;
}
