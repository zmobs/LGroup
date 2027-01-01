import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../daemon/hub_event_bus.dart';
import '../storage/hub_database.dart';

/// 已配对/信任的终端 pin（`trusted_peers` 表）。
class HubTrustedPeer {
  const HubTrustedPeer({
    required this.peerId,
    required this.kind,
    required this.name,
    required this.platform,
    required this.publicKey,
    required this.keyId,
    required this.profile,
    required this.pairedAtMs,
    this.lastSeenAtMs,
    this.revokedAtMs,
  });

  final String peerId;

  /// `satellite` / `ui` / `mobile` / `cli`。
  final String kind;
  final String name;
  final String platform;

  /// pin 住的设备签名公钥（base64 Ed25519）。
  final String publicKey;
  final String keyId;

  /// 最近一次握手上报的设备档案。
  final Map<String, dynamic> profile;
  final int pairedAtMs;
  final int? lastSeenAtMs;
  final int? revokedAtMs;

  bool get revoked => revokedAtMs != null;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'peerId': peerId,
    'kind': kind,
    'name': name,
    'platform': platform,
    'publicKey': publicKey,
    'keyId': keyId,
    'profile': profile,
    'pairedAt': pairedAtMs,
    'lastSeenAt': lastSeenAtMs,
    'revokedAt': revokedAtMs,
    if (revoked) 'revoked': true,
  };
}

/// 信任根存储：配对写入 pin，运行时握手只验证本地 pin；撤销即拒连。
///
/// 所有写入在 `hub.db` 事务里完成并广播 `peers.updated`；云端不参与。
class HubPeerStore {
  HubPeerStore(this.db, {HubEventBus? events, DateTime Function()? clock})
    : events = events,
      _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final HubEventBus? events;
  final DateTime Function() _clock;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  List<HubTrustedPeer> list({bool includeRevoked = false}) {
    final rows = db.raw.select(
      'SELECT * FROM trusted_peers '
      '${includeRevoked ? '' : 'WHERE revoked_at IS NULL '}'
      'ORDER BY paired_at ASC, peer_id ASC',
    );
    return <HubTrustedPeer>[for (final row in rows) _fromRow(row)];
  }

  HubTrustedPeer? find(String peerId) {
    final rows = db.raw.select(
      'SELECT * FROM trusted_peers WHERE peer_id = ?',
      <Object?>[peerId.trim()],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  /// 配对/重新配对：写 pin 并清掉旧的撤销标记。
  HubTrustedPeer pair({
    required String peerId,
    required String kind,
    required String publicKey,
    String keyId = '',
    String name = '',
    String platform = '',
    Map<String, dynamic> profile = const <String, dynamic>{},
  }) {
    final id = peerId.trim();
    final kindValue = kind.trim();
    final key = publicKey.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(peerId, 'peerId', 'peerId 不能为空');
    }
    if (kindValue.isEmpty) {
      throw ArgumentError.value(kind, 'kind', 'kind 不能为空');
    }
    if (key.isEmpty) {
      throw ArgumentError.value(publicKey, 'publicKey', 'publicKey 不能为空');
    }
    final now = _nowMs();
    final existing = find(id);
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO trusted_peers (peer_id, kind, name, platform, public_key, '
        'key_id, profile_json, paired_at, last_seen_at, revoked_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, NULL) '
        'ON CONFLICT(peer_id) DO UPDATE SET kind = excluded.kind, '
        'name = excluded.name, platform = excluded.platform, '
        'public_key = excluded.public_key, key_id = excluded.key_id, '
        'profile_json = excluded.profile_json, paired_at = excluded.paired_at, '
        'last_seen_at = NULL, revoked_at = NULL',
        <Object?>[
          id,
          kindValue,
          name.trim(),
          platform.trim(),
          key,
          keyId.trim(),
          jsonEncode(profile),
          existing == null ? now : existing.pairedAtMs,
        ],
      );
    });
    final peer = find(id)!;
    _emitPeersUpdated();
    return peer;
  }

  /// 撤销 pin：保留记录作为审计，但之后握手/重连一律拒绝。
  bool revoke(String peerId) {
    final id = peerId.trim();
    final existing = find(id);
    if (existing == null || existing.revoked) {
      return false;
    }
    final now = _nowMs();
    db.transaction(() {
      db.raw.execute(
        'UPDATE trusted_peers SET revoked_at = ? WHERE peer_id = ?',
        <Object?>[now, id],
      );
    });
    _emitPeersUpdated();
    return true;
  }

  /// 恢复被撤销的 pin（清掉 revoked_at）；记录不存在或未撤销返回 false。
  bool restore(String peerId) {
    final id = peerId.trim();
    final existing = find(id);
    if (existing == null || !existing.revoked) {
      return false;
    }
    db.transaction(() {
      db.raw.execute(
        'UPDATE trusted_peers SET revoked_at = NULL WHERE peer_id = ?',
        <Object?>[id],
      );
    });
    _emitPeersUpdated();
    return true;
  }

  /// 彻底删除 pin 记录；返回是否删到了行。
  bool remove(String peerId) {
    final removed = db.transaction(() {
      db.raw.execute('DELETE FROM trusted_peers WHERE peer_id = ?', <Object?>[
        peerId.trim(),
      ]);
      return db.raw.updatedRows > 0;
    });
    if (removed) {
      _emitPeersUpdated();
    }
    return removed;
  }

  /// 握手上报后刷新档案与最近在线时间。
  HubTrustedPeer? touchLastSeen(
    String peerId, {
    Map<String, dynamic>? profile,
  }) {
    final id = peerId.trim();
    final existing = find(id);
    if (existing == null || existing.revoked) {
      return existing;
    }
    final now = _nowMs();
    db.transaction(() {
      db.raw.execute(
        'UPDATE trusted_peers SET last_seen_at = ?, profile_json = ? '
        'WHERE peer_id = ?',
        <Object?>[now, jsonEncode(profile ?? existing.profile), id],
      );
    });
    return find(id);
  }

  /// 校验握手方公钥等于本地 pin（且未撤销）；不匹配返回 null。
  HubTrustedPeer? verifyPin(
    String peerId, {
    required String publicKey,
    String keyId = '',
    String? kind,
  }) {
    final peer = find(peerId);
    if (peer == null || peer.revoked) {
      return null;
    }
    if (peer.publicKey != publicKey.trim()) {
      return null;
    }
    if (keyId.trim().isNotEmpty &&
        peer.keyId.isNotEmpty &&
        peer.keyId != keyId.trim()) {
      return null;
    }
    if (kind != null && kind.trim().isNotEmpty && peer.kind != kind.trim()) {
      return null;
    }
    return peer;
  }

  void _emitPeersUpdated() {
    events?.emit('peers.updated', <String, dynamic>{
      'peers': <Map<String, dynamic>>[
        for (final peer in list(includeRevoked: true)) peer.toJson(),
      ],
    });
  }

  HubTrustedPeer _fromRow(Row row) {
    final profileRaw = row['profile_json'];
    var profile = const <String, dynamic>{};
    if (profileRaw is String && profileRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(profileRaw);
        if (decoded is Map) {
          profile = Map<String, dynamic>.from(decoded);
        }
      } on FormatException {
        // 损坏的档案列按缺失处理，不影响 pin 校验。
      }
    }
    return HubTrustedPeer(
      peerId: row['peer_id'] as String,
      kind: (row['kind'] as String?) ?? '',
      name: (row['name'] as String?) ?? '',
      platform: (row['platform'] as String?) ?? '',
      publicKey: (row['public_key'] as String?) ?? '',
      keyId: (row['key_id'] as String?) ?? '',
      profile: profile,
      pairedAtMs: (row['paired_at'] as int?) ?? 0,
      lastSeenAtMs: row['last_seen_at'] as int?,
      revokedAtMs: row['revoked_at'] as int?,
    );
  }
}
