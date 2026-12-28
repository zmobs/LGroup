import 'dart:convert';
import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late HubDatabase db;
  late DateTime now;
  late CommandDedupe dedupe;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_dedupe_');
    db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    now = DateTime.utc(2026, 12, 28, 10);
    dedupe = CommandDedupe(db, clock: () => now);
  });

  tearDown(() {
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('同一 principal+reqId 重试返回首次结果且不重复执行', () {
    var calls = 0;
    CommandOutcome run() => dedupe.execute(
      principalId: 'ui:primary',
      reqId: 'req-1',
      action: () {
        calls++;
        return <String, dynamic>{'count': calls, 'echo': 'ok'};
      },
    );

    final first = run();
    expect(first.replayed, isFalse);
    expect(first.result, <String, dynamic>{'count': 1, 'echo': 'ok'});

    final second = run();
    expect(second.replayed, isTrue);
    expect(second.result, <String, dynamic>{'count': 1, 'echo': 'ok'});
    expect(calls, 1);
    expect(dedupe.count(), 1);
  });

  test('不同 principal 或不同 reqId 各自执行', () {
    var calls = 0;
    Map<String, dynamic> action() {
      calls++;
      return <String, dynamic>{'n': calls};
    }

    dedupe.execute(principalId: 'ui:a', reqId: 'r1', action: action);
    dedupe.execute(principalId: 'ui:b', reqId: 'r1', action: action);
    dedupe.execute(principalId: 'ui:a', reqId: 'r2', action: action);
    expect(calls, 3);
    expect(dedupe.count(), 3);

    final replay = dedupe.execute(
      principalId: 'ui:b',
      reqId: 'r1',
      action: action,
    );
    expect(replay.replayed, isTrue);
    expect(replay.result['n'], 2);
    expect(calls, 3);
  });

  test('action 抛异常时回滚副作用且不写缓存，重试可重新执行', () {
    var attempts = 0;
    Map<String, dynamic> failing() {
      attempts++;
      dedupe.db.writeMeta('side_effect', 'should_rollback');
      throw StateError('boom');
    }

    expect(
      () =>
          dedupe.execute(principalId: 'ui:a', reqId: 'r-fail', action: failing),
      throwsStateError,
    );
    expect(attempts, 1);
    expect(dedupe.count(), 0);
    expect(db.readMeta('side_effect'), isNull);

    final outcome = dedupe.execute(
      principalId: 'ui:a',
      reqId: 'r-fail',
      action: () {
        attempts++;
        return <String, dynamic>{'ok': true};
      },
    );
    expect(outcome.replayed, isFalse);
    expect(outcome.result['ok'], true);
    expect(attempts, 2);
    expect(dedupe.count(), 1);
  });

  test('结果不可 JSON 序列化时报错并回滚', () {
    expect(
      () => dedupe.execute(
        principalId: 'ui:a',
        reqId: 'r-bad',
        action: () => <String, dynamic>{'bad': Object()},
      ),
      throwsA(isA<JsonUnsupportedObjectError>()),
    );
    expect(dedupe.count(), 0);
  });

  test('TTL 清理过期缓存', () {
    dedupe.execute(
      principalId: 'ui:a',
      reqId: 'old',
      action: () => <String, dynamic>{'v': 1},
    );
    now = now.add(const Duration(hours: 23));
    dedupe.execute(
      principalId: 'ui:a',
      reqId: 'fresh',
      action: () => <String, dynamic>{'v': 2},
    );
    now = now.add(const Duration(hours: 2));

    expect(dedupe.prune(), 1);
    expect(dedupe.count(), 1);
    final replay = dedupe.execute(
      principalId: 'ui:a',
      reqId: 'fresh',
      action: () => <String, dynamic>{'v': 99},
    );
    expect(replay.replayed, isTrue);
    expect(replay.result['v'], 2);
  });

  test('空 principalId / reqId 被拒绝', () {
    expect(
      () => dedupe.execute(
        principalId: ' ',
        reqId: 'r',
        action: () => <String, dynamic>{},
      ),
      throwsArgumentError,
    );
    expect(
      () => dedupe.execute(
        principalId: 'ui',
        reqId: '',
        action: () => <String, dynamic>{},
      ),
      throwsArgumentError,
    );
  });
}
