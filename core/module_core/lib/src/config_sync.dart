import 'dart:convert';

/// 账号级模块配置的记录级同步内核（纯 Dart，无 IO、无 Flutter）。
///
/// 口径见 `doc/builtin-module-sync-plan.md` §1 / §1.2：
/// - 本地文件仍是唯一权威；`SyncLedger` 是旁路账本，记下每条记录最后一次
///   被确认（本地或远端）的 LWW 时钟、内容摘要与墓碑，充当增量 outbox 的基线。
/// - 每次同步前用 [prepareSync] 对比本地与账本：仅新增 / 改动 / 消失（墓碑）
///   的记录进入 [SyncPreparation.changes]；账本落后但本地无变更时 `changes`
///   为空，请求退化为纯拉取，避免每轮把全量本地快照重推服务端。
/// - 新增 / 改动 / 消失都会得到比旧值更大的 `updatedAt`，避免本机时钟回拨时输给旧版本。
/// - 服务端返回的合并结果用 [applySyncResponse] 落地：本地在请求在途期间又
///   改过的（账本比远端新）保留本地并标记 `hasPendingLocalChanges`，否则以
///   服务端合并结果为准（服务端可能修正了提醒 `done` 单调位）。
/// - 墓碑保留 30 天（[defaultTombstoneTtlMs]），过期后被修剪。
class SyncRecord {
  const SyncRecord({
    required this.id,
    required this.updatedAt,
    required this.deviceId,
    required this.deleted,
    this.data = const <String, Object?>{},
  });

  final String id;
  final int updatedAt;
  final String deviceId;
  final bool deleted;
  final Map<String, Object?> data;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'updatedAt': updatedAt,
    'deviceId': deviceId,
    'deleted': deleted,
    'data': deleted ? null : data,
  };

  static SyncRecord? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final updatedAt = raw['updatedAt'];
    final deviceId = raw['deviceId'];
    if (id is! String || id.trim().isEmpty) {
      return null;
    }
    if (updatedAt is! num || !updatedAt.isFinite) {
      return null;
    }
    if (deviceId is! String) {
      return null;
    }
    final deleted = raw['deleted'] == true;
    final data = raw['data'];
    return SyncRecord(
      id: id,
      updatedAt: updatedAt.toInt(),
      deviceId: deviceId,
      deleted: deleted,
      data: !deleted && data is Map
          ? Map<String, Object?>.unmodifiable(
              data.map((key, value) => MapEntry('$key', value)),
            )
          : const <String, Object?>{},
    );
  }

  @override
  String toString() =>
      'SyncRecord($id, at=$updatedAt by=$deviceId, deleted=$deleted)';
}

/// 账本里一条记录的同步元数据。
class SyncLedgerEntry {
  const SyncLedgerEntry({
    required this.updatedAt,
    required this.deviceId,
    required this.deleted,
    required this.hash,
  });

  final int updatedAt;
  final String deviceId;
  final bool deleted;

  /// 内容摘要（[syncPayloadDigest]）；墓碑为空串。
  final String hash;

  Map<String, Object?> toJson() => <String, Object?>{
    'updatedAt': updatedAt,
    'deviceId': deviceId,
    'deleted': deleted,
    'hash': hash,
  };

  static SyncLedgerEntry? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final updatedAt = raw['updatedAt'];
    final deviceId = raw['deviceId'];
    final hash = raw['hash'];
    if (updatedAt is! num || !updatedAt.isFinite) {
      return null;
    }
    if (deviceId is! String) {
      return null;
    }
    return SyncLedgerEntry(
      updatedAt: updatedAt.toInt(),
      deviceId: deviceId,
      deleted: raw['deleted'] == true,
      hash: hash is String ? hash : '',
    );
  }
}

/// 一个模块的同步账本：上次拉取到的服务端 revision + 每条记录的元数据。
class SyncLedger {
  const SyncLedger({
    this.revision = 0,
    this.entries = const <String, SyncLedgerEntry>{},
  });

  final int revision;
  final Map<String, SyncLedgerEntry> entries;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': 1,
    'revision': revision,
    'entries': <String, Object?>{
      for (final entry in entries.entries) entry.key: entry.value.toJson(),
    },
  };

  static SyncLedger fromJson(Object? raw) {
    if (raw is! Map) {
      return const SyncLedger();
    }
    final revision = raw['revision'];
    final entries = <String, SyncLedgerEntry>{};
    final rawEntries = raw['entries'];
    if (rawEntries is Map) {
      for (final entry in rawEntries.entries) {
        final parsed = SyncLedgerEntry.tryParse(entry.value);
        if (parsed != null && entry.key is String) {
          entries['${entry.key}'] = parsed;
        }
      }
    }
    return SyncLedger(
      revision: revision is num && revision.isFinite ? revision.toInt() : 0,
      entries: Map.unmodifiable(entries),
    );
  }
}

/// 墓碑保留时长：与服务端 `TOMBSTONE_TTL_MS` 一致。
const int defaultTombstoneTtlMs = 30 * 24 * 60 * 60 * 1000;

/// 规范化 JSON：对象 key 递归按字典序排列，用于稳定比较与摘要。
Object? canonicalSyncJson(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => '$key').toList()..sort();
    return <String, Object?>{
      for (final key in keys) key: canonicalSyncJson(value[key]),
    };
  }
  if (value is List) {
    return [for (final item in value) canonicalSyncJson(item)];
  }
  return value;
}

/// 记录内容摘要（FNV-1a 64 位的十六进制）：账本只需要「变没变」，不存全文。
String syncPayloadDigest(Map<String, Object?> data) {
  final text = jsonEncode(canonicalSyncJson(data));
  var hash = 0xcbf29ce484222325;
  const prime = 0x100000001b3;
  final mask = 0x7fffffffffffffff;
  for (final unit in text.codeUnits) {
    hash ^= unit;
    hash = (hash * prime) & mask;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

/// 一次同步前的准备结果。
class SyncPreparation {
  const SyncPreparation({
    required this.ledger,
    required this.changes,
    required this.hasLocalChanges,
  });

  /// 已记入本地新增 / 修改 / 墓碑的账本（revision 仍为旧值，等响应后更新）。
  final SyncLedger ledger;

  /// 要提交给服务端的记录：仅本轮相对账本真正新增 / 改动 / 删除的项。
  ///
  /// 空列表表示纯拉取（周期同步 / 账本落后后的补拉），不向服务端写入任何记录。
  final List<SyncRecord> changes;

  final bool hasLocalChanges;
}

/// 对比本地记录与账本，产出要推送的变更。
SyncPreparation prepareSync({
  required SyncLedger ledger,
  required Map<String, Map<String, Object?>> localRecords,
  required String deviceId,
  required int nowMs,
  int tombstoneTtlMs = defaultTombstoneTtlMs,
}) {
  final entries = <String, SyncLedgerEntry>{};
  final expiryCutoff = nowMs - tombstoneTtlMs;
  for (final entry in ledger.entries.entries) {
    final value = entry.value;
    if (value.deleted && value.updatedAt < expiryCutoff) {
      continue;
    }
    entries[entry.key] = value;
  }

  final changedIds = <String>{};
  for (final item in localRecords.entries) {
    final id = item.key;
    final digest = syncPayloadDigest(item.value);
    final previous = entries[id];
    if (previous != null && !previous.deleted && previous.hash == digest) {
      continue;
    }
    final updatedAt = _nextTimestamp(nowMs, previous?.updatedAt ?? 0);
    entries[id] = SyncLedgerEntry(
      updatedAt: updatedAt,
      deviceId: deviceId,
      deleted: false,
      hash: digest,
    );
    changedIds.add(id);
  }

  for (final id in entries.keys.toList(growable: false)) {
    final entry = entries[id]!;
    if (entry.deleted || localRecords.containsKey(id)) {
      continue;
    }
    entries[id] = SyncLedgerEntry(
      updatedAt: _nextTimestamp(nowMs, entry.updatedAt),
      deviceId: deviceId,
      deleted: true,
      hash: '',
    );
    changedIds.add(id);
  }

  final ids = changedIds.toList()..sort();
  final changes = <SyncRecord>[
    for (final id in ids)
      SyncRecord(
        id: id,
        updatedAt: entries[id]!.updatedAt,
        deviceId: entries[id]!.deviceId,
        deleted: entries[id]!.deleted,
        data: entries[id]!.deleted
            ? const <String, Object?>{}
            : (localRecords[id] ?? const <String, Object?>{}),
      ),
  ];
  final localChanged = changes.isNotEmpty;
  return SyncPreparation(
    ledger: SyncLedger(
      revision: ledger.revision,
      entries: Map.unmodifiable(entries),
    ),
    changes: changes,
    hasLocalChanges: localChanged,
  );
}

int _nextTimestamp(int nowMs, int previous) =>
    nowMs > previous ? nowMs : previous + 1;

/// 应用服务端同步响应后的结果。
class SyncApplication {
  const SyncApplication({
    required this.ledger,
    required this.records,
    required this.changedLocal,
    required this.hasPendingLocalChanges,
  });

  final SyncLedger ledger;

  /// 合并后的本地记录集合；调用方据此重写本地文件（`changedLocal` 为 true 时）。
  final Map<String, Map<String, Object?>> records;

  final bool changedLocal;

  /// 本地在请求在途期间又改过、未被本次响应覆盖的项：调用方应尽快再同步一轮。
  final bool hasPendingLocalChanges;
}

/// 把服务端合并结果落到本地：账本更新的赢，否则保留本地并标记待重推。
SyncApplication applySyncResponse({
  required SyncLedger ledger,
  required Map<String, Map<String, Object?>> localRecords,
  required List<SyncRecord> remoteRecords,
  required int revision,
}) {
  final entries = <String, SyncLedgerEntry>{...ledger.entries};
  final records = <String, Map<String, Object?>>{...localRecords};
  var pending = false;

  for (final remote in remoteRecords) {
    final local = entries[remote.id];
    if (local != null && _ledgerWinsLocal(local, remote)) {
      // 服务端真幂等：内容相同就不写库、不推进时钟；此时对齐账本时钟，
      // 避免把「时钟不同而内容一致」的回显误判成待重推。
      if (_sameLedgerContent(local, records[remote.id], remote)) {
        entries[remote.id] = SyncLedgerEntry(
          updatedAt: remote.updatedAt,
          deviceId: remote.deviceId,
          deleted: remote.deleted,
          hash: local.hash,
        );
        continue;
      }
      pending = true;
      continue;
    }
    if (remote.deleted) {
      records.remove(remote.id);
      entries[remote.id] = SyncLedgerEntry(
        updatedAt: remote.updatedAt,
        deviceId: remote.deviceId,
        deleted: true,
        hash: '',
      );
      continue;
    }
    records[remote.id] = Map<String, Object?>.of(remote.data);
    entries[remote.id] = SyncLedgerEntry(
      updatedAt: remote.updatedAt,
      deviceId: remote.deviceId,
      deleted: false,
      hash: syncPayloadDigest(remote.data),
    );
  }

  final changed = !_sameRecords(localRecords, records);
  return SyncApplication(
    ledger: SyncLedger(
      revision: revision >= ledger.revision ? revision : ledger.revision,
      entries: Map.unmodifiable(entries),
    ),
    records: Map.unmodifiable(records),
    changedLocal: changed,
    hasPendingLocalChanges: pending,
  );
}

/// 账本条目的摘要与本地记录是否都与远端内容一致。
bool _sameLedgerContent(
  SyncLedgerEntry local,
  Map<String, Object?>? localData,
  SyncRecord remote,
) {
  if (remote.deleted) {
    return local.deleted;
  }
  if (local.deleted || localData == null) {
    return false;
  }
  return local.hash == syncPayloadDigest(remote.data) &&
      _sameRecords(
        <String, Map<String, Object?>>{'x': localData},
        <String, Map<String, Object?>>{'x': remote.data},
      );
}

/// 账本记录的本地版本是否严格新于远端版本（同版本以远端为准）。
bool _ledgerWinsLocal(SyncLedgerEntry local, SyncRecord remote) {
  if (local.updatedAt != remote.updatedAt) {
    return local.updatedAt > remote.updatedAt;
  }
  return local.deviceId.compareTo(remote.deviceId) > 0;
}

bool _sameRecords(
  Map<String, Map<String, Object?>> a,
  Map<String, Map<String, Object?>> b,
) {
  if (a.length != b.length) {
    return false;
  }
  for (final entry in a.entries) {
    final other = b[entry.key];
    if (other == null) {
      return false;
    }
    if (jsonEncode(canonicalSyncJson(entry.value)) !=
        jsonEncode(canonicalSyncJson(other))) {
      return false;
    }
  }
  return true;
}
