import 'dart:async';

import 'package:dobuilder_app_kit/core/debounced_saver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('debounces rapid schedules', (tester) async {
    var calls = 0;
    final saver = DebouncedSaver(
      onSave: () async {
        calls++;
        return true;
      },
      delay: const Duration(milliseconds: 100),
    );
    addTearDown(saver.cancelPending);

    saver.schedule();
    saver.schedule();
    saver.schedule();

    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, 0);

    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump();
    expect(calls, 1);
  });

  testWidgets('flush cancels a pending schedule', (tester) async {
    var calls = 0;
    final saver = DebouncedSaver(
      onSave: () async {
        calls++;
        return true;
      },
      delay: const Duration(milliseconds: 100),
    );
    addTearDown(saver.cancelPending);

    saver.schedule();
    await saver.flush();
    expect(calls, 1);

    await tester.pump(const Duration(milliseconds: 200));
    expect(calls, 1);
  });

  test('runs queued tasks in order', () async {
    final firstGate = Completer<void>();
    final order = <String>[];
    final saver = DebouncedSaver(onSave: () async => true);

    final first = saver.enqueue(() async {
      order.add('first-start');
      await firstGate.future;
      order.add('first-end');
    });
    final second = saver.enqueue(() async {
      order.add('second');
    });

    await Future<void>.delayed(Duration.zero);
    expect(order, ['first-start']);

    firstGate.complete();
    await Future.wait([first, second]);
    expect(order, ['first-start', 'first-end', 'second']);
  });
}
