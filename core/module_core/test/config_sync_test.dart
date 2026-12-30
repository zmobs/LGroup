import 'dart:convert';

import 'package:lgroup_module_core/lgroup_module_core.dart';
import 'package:test/test.dart';

void main() {
  test('规范化 JSON 与摘要：key 顺序不影响摘要', () {
    final a = <String, Object?>{
      'title': '写日记',
      'meta': <String, Object?>{'b': 2, 'a': 1},
    };
    final b = <String, Object?>{
      'meta': <String, Object?>{'a': 1, 'b': 2},
      'title': '写日记',
    };
    expect(syncPayloadDigest(a), syncPayloadDigest(b));
    expect(syncPayloadDigest(a), isNot(syncPayloadDigest({'title': '别的'})));
    expect(
      jsonEncode(canonicalSyncJson(a)),
      '{"meta":{"a":1,"b":2},"title":"写日记"}',
    );
  });

  test('首次准备：本地记录全部作为新增推送，时间戳为 now，重复准备不再视为变更', () {
    final local = <String, Map<String, Object?>>{
      'r1': {'title': '写日记', 'status': 'pending'},
    };
    final first = prepareSync(
      ledger: const SyncLedger(),
      localRecords: local,
      deviceId: 'dev_a',
      nowMs: 1000,
    );
    expect(first.hasLocalChanges, isTrue);
    expect(first.changes, hasLength(1));
    expect(first.changes.single.id, 'r1');
    expect(first.changes.single.updatedAt, 1000);
    expect(first.changes.single.deviceId, 'dev_a');
    expect(first.changes.single.deleted, isFalse);

    final second = prepareSync(
      ledger: first.ledger,
      localRecords: local,
      deviceId: 'dev_a',
      nowMs: 2000,
    );
    expect(second.hasLocalChanges, isFalse);
    expect(second.changes, isEmpty);
    expect(second.ledger.entries['r1']?.updatedAt, 1000);
  });

  test('本地编辑：时间戳必须大于旧值，即使本机时钟回拨', () {
    final ledger = SyncLedger(
      revision: 3,
      entries: const {
        'r1': SyncLedgerEntry(
          updatedAt: 5000,
          deviceId: 'dev_a',
          deleted: false,
          hash: '',
        ),
      },
    );
    final edited = prepareSync(
      ledger: ledger,
      localRecords: <String, Map<String, Object?>>{
        'r1': {'title': '改过的文案'},
      },
      deviceId: 'dev_a',
      nowMs: 1000,
    );
    expect(edited.hasLocalChanges, isTrue);
    expect(edited.changes.single.updatedAt, 5001);
    expect(edited.ledger.revision, 3);
  });

  test('本地删除：生成墓碑；30 天后修剪不再推送', () {
    final created = prepareSync(
      ledger: const SyncLedger(),
      localRecords: <String, Map<String, Object?>>{
        'r1': {'title': '写日记'},
      },
      deviceId: 'dev_a',
      nowMs: 1000,
    );
    final deleted = prepareSync(
      ledger: created.ledger,
      localRecords: const <String, Map<String, Object?>>{},
      deviceId: 'dev_a',
      nowMs: 2000,
    );
    expect(deleted.hasLocalChanges, isTrue);
    expect(deleted.changes.single.deleted, isTrue);
    expect(deleted.changes.single.updatedAt, 2000);

    const day = 24 * 60 * 60 * 1000;
    final stillThere = prepareSync(
      ledger: deleted.ledger,
      localRecords: const <String, Map<String, Object?>>{},
      deviceId: 'dev_a',
      nowMs: 2000 + 29 * day,
    );
    expect(stillThere.changes, isEmpty);
    expect(stillThere.ledger.entries['r1']?.deleted, isTrue);
    final expired = prepareSync(
      ledger: deleted.ledger,
      localRecords: const <String, Map<String, Object?>>{},
      deviceId: 'dev_a',
      nowMs: 2000 + defaultTombstoneTtlMs + 1,
    );
    expect(expired.changes, isEmpty);
    expect(expired.ledger.entries, isEmpty);
  });

  test('应用远端：新增落入本地，删除清掉本地，revision 推进', () {
    final prepared = prepareSync(
      ledger: const SyncLedger(revision: 2),
      localRecords: <String, Map<String, Object?>>{
        'r1': {'title': '本地'},
      },
      deviceId: 'dev_a',
      nowMs: 1000,
    );
    final applied = applySyncResponse(
      ledger: prepared.ledger,
      localRecords: <String, Map<String, Object?>>{
        'r1': {'title': '本地'},
      },
      remoteRecords: const [
        SyncRecord(id: 'r1', updatedAt: 500, deviceId: 'dev_b', deleted: true),
        SyncRecord(
          id: 'r2',
          updatedAt: 600,
          deviceId: 'dev_b',
          deleted: false,
          data: <String, Object?>{'title': '远端新增'},
        ),
      ],
      revision: 5,
    );
    expect(applied.ledger.revision, 5);
    expect(applied.changedLocal, isTrue);
    expect(applied.records.containsKey('r1'), isTrue); // 本地 1000 更新，保留
    expect(applied.hasPendingLocalChanges, isTrue);
    expect(applied.records['r2']?['title'], '远端新增');
  });

  test('应用远端：同版本回显不算本地变化；服务端修正内容会落地', () {
    final local = <String, Map<String, Object?>>{
      'r1': <String, Object?>{'title': '写日记', 'status': 'pending'},
    };
    final prepared = prepareSync(
      ledger: const SyncLedger(),
      localRecords: local,
      deviceId: 'dev_a',
      nowMs: 1000,
    );
    final echo = applySyncResponse(
      ledger: prepared.ledger,
      localRecords: local,
      remoteRecords: [
        SyncRecord(
          id: 'r1',
          updatedAt: 1000,
          deviceId: 'dev_a',
          deleted: false,
          data: <String, Object?>{'title': '写日记', 'status': 'pending'},
        ),
      ],
      revision: 1,
    );
    expect(echo.changedLocal, isFalse);
    expect(echo.hasPendingLocalChanges, isFalse);

    // 服务端把 done 单调修正后回传：本地应接受 done。
    final corrected = applySyncResponse(
      ledger: prepared.ledger,
      localRecords: local,
      remoteRecords: [
        SyncRecord(
          id: 'r1',
          updatedAt: 1000,
          deviceId: 'dev_a',
          deleted: false,
          data: <String, Object?>{'title': '写日记', 'status': 'done'},
        ),
      ],
      revision: 2,
    );
    expect(corrected.changedLocal, isTrue);
    expect(corrected.records['r1']?['status'], 'done');

    // 远端墓碑覆盖同版本：删除落地。
    final removed = applySyncResponse(
      ledger: corrected.ledger,
      localRecords: corrected.records,
      remoteRecords: const [
        SyncRecord(id: 'r1', updatedAt: 1000, deviceId: 'dev_a', deleted: true),
      ],
      revision: 3,
    );
    expect(removed.changedLocal, isTrue);
    expect(removed.records, isEmpty);
    expect(removed.ledger.entries['r1']?.deleted, isTrue);
  });

  test('账本落后且本地无变更：changes 为空，退化为纯拉取', () {
    final local = <String, Map<String, Object?>>{
      'r1': {'title': '写日记'},
      'r2': {'title': '读书'},
    };
    final prepared = prepareSync(
      ledger: const SyncLedger(revision: 58),
      localRecords: local,
      deviceId: 'dev_a',
      nowMs: 1000,
    );
    expect(prepared.hasLocalChanges, isTrue);
    expect(prepared.changes, hasLength(2));

    // 假设上一轮申请成功但账本未推进，下一轮同一份本地记录不再重推。
    final pull = prepareSync(
      ledger: SyncLedger(revision: 58, entries: prepared.ledger.entries),
      localRecords: local,
      deviceId: 'dev_a',
      nowMs: 2000,
    );
    expect(pull.hasLocalChanges, isFalse);
    expect(pull.changes, isEmpty);
    expect(pull.ledger.revision, 58);

    // 服务端真幂等回显：内容相同但时钟更新，对齐账本且不标记待重推。
    final applied = applySyncResponse(
      ledger: pull.ledger,
      localRecords: local,
      remoteRecords: [
        SyncRecord(
          id: 'r1',
          updatedAt: 9000,
          deviceId: 'dev_b',
          deleted: false,
          data: <String, Object?>{'title': '写日记'},
        ),
      ],
      revision: 2705,
    );
    expect(applied.hasPendingLocalChanges, isFalse);
    expect(applied.ledger.revision, 2705);
    expect(applied.ledger.entries['r1']?.updatedAt, 9000);
    expect(applied.changedLocal, isFalse);
  });

  test('账本 JSON 往返', () {
    final prepared = prepareSync(
      ledger: const SyncLedger(),
      localRecords: <String, Map<String, Object?>>{
        'r1': {'title': '写日记'},
      },
      deviceId: 'dev_a',
      nowMs: 1000,
    );
    final restored = SyncLedger.fromJson(
      jsonDecode(jsonEncode(prepared.ledger.toJson())),
    );
    expect(restored.revision, prepared.ledger.revision);
    expect(restored.entries['r1']?.updatedAt, 1000);
    expect(restored.entries['r1']?.deviceId, 'dev_a');
    expect(restored.entries['r1']?.hash, isNotEmpty);
    expect(
      SyncRecord.tryParse(
        jsonDecode(
          jsonEncode(
            const SyncRecord(
              id: 'r1',
              updatedAt: 1000,
              deviceId: 'dev_a',
              deleted: false,
              data: <String, Object?>{'title': 'x'},
            ).toJson(),
          ),
        ),
      )?.id,
      'r1',
    );
  });
}
