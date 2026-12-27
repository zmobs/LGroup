import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/pending_guard.dart';

void main() {
  test('并发触发只执行一次，结束后释放', () async {
    final guard = PendingGuard();
    final completer = Completer<String>();
    var calls = 0;

    final first = guard.run(() {
      calls += 1;
      return completer.future;
    });
    final second = await guard.run(() async {
      calls += 1;
      return 'second';
    });
    expect(guard.busy, isTrue);
    expect(second, isNull);
    expect(calls, 1);

    completer.complete('first');
    expect(await first, 'first');
    expect(guard.busy, isFalse);

    final third = await guard.run(() async {
      calls += 1;
      return 'third';
    });
    expect(third, 'third');
    expect(calls, 2);
    guard.dispose();
  });

  test('动作抛异常也会释放忙碌态', () async {
    final guard = PendingGuard();
    await expectLater(
      guard.run<void>(() async => throw StateError('boom')),
      throwsA(isA<StateError>()),
    );
    expect(guard.busy, isFalse);
    guard.dispose();
  });

  test('dispose 后不再执行新动作', () async {
    final guard = PendingGuard();
    guard.dispose();
    var called = false;
    final result = await guard.run(() async {
      called = true;
      return 1;
    });
    expect(result, isNull);
    expect(called, isFalse);
  });
}
