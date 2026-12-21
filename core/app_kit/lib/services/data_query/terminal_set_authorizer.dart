import 'dart:async';

import '../../models/terminal_slot.dart';

/// 只读取证用：给定时返回「当前允许查询本机数据的分身 terminalId 集合」。
///
/// 真源是服务端终端名额（已认领、未撤销、非本机）。由组合根装配，执行器不依赖
/// 网络与凭据实现，便于单测注入。
typedef AllowedTerminalLoader = Future<Set<String>> Function();

/// 带短 TTL 的终端授权器。
///
/// - 空 terminalId 一律拒绝；
/// - 名额读取失败时：有旧快照则沿用（避免服务端抖动时误伤），没有则拒绝；
/// - 名额撤销后最多 [ttl] 生效，与 worker 的 queryId 超时窗口同量级。
class TerminalSetAuthorizer {
  TerminalSetAuthorizer({
    required this.loadAllowed,
    this.ttl = const Duration(seconds: 60),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AllowedTerminalLoader loadAllowed;
  final Duration ttl;
  final DateTime Function() _clock;

  Set<String>? _snapshot;
  DateTime? _fetchedAt;

  Future<bool> allows(String requesterTerminalId) async {
    final id = requesterTerminalId.trim();
    if (id.isEmpty) {
      return false;
    }
    final now = _clock();
    final fetchedAt = _fetchedAt;
    if (_snapshot == null ||
        fetchedAt == null ||
        now.difference(fetchedAt) >= ttl) {
      try {
        _snapshot = await loadAllowed();
        _fetchedAt = _clock();
      } catch (_) {
        // 沿用上一份快照；从未成功读取过时保持拒绝。
      }
    }
    return _snapshot?.contains(id) ?? false;
  }

  /// 名额变更后主动作废缓存，使撤销立即生效。
  void invalidate() {
    _snapshot = null;
    _fetchedAt = null;
  }
}

/// 从名额列表派生允许查询的分身 id（已认领、未撤销、排除本机）。
Set<String> allowedTerminalIdsFromSlots(
  Iterable<TerminalSlot> slots,
  String ownTerminalId,
) => slots
    .where(
      (slot) =>
          slot.terminalId != null &&
          slot.terminalId!.isNotEmpty &&
          slot.revokedAt == null &&
          slot.terminalId != ownTerminalId,
    )
    .map((slot) => slot.terminalId!)
    .toSet();
