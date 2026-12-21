import 'dart:async';

import 'package:dobuilder_app_kit/core/pending_save_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('flushAll waits for every registered saver', () async {
    final first = Completer<void>();
    final second = Completer<void>();
    var firstDone = false;
    var secondDone = false;

    PendingSaveRegistry.register('first', () async {
      await first.future;
      firstDone = true;
    });
    PendingSaveRegistry.register('second', () async {
      await second.future;
      secondDone = true;
    });
    addTearDown(() {
      PendingSaveRegistry.unregister('first');
      PendingSaveRegistry.unregister('second');
    });

    var flushed = false;
    final flush = PendingSaveRegistry.flushAll().then((_) => flushed = true);

    await Future<void>.delayed(Duration.zero);
    expect(flushed, isFalse);

    first.complete();
    await Future<void>.delayed(Duration.zero);
    expect(secondDone, isFalse);

    second.complete();
    await flush;
    expect(firstDone, isTrue);
    expect(secondDone, isTrue);
  });

  test('unregistered and failing savers do not block exit', () async {
    PendingSaveRegistry.register(
      'failing',
      () async => throw StateError('disk full'),
    );
    PendingSaveRegistry.register('removed', () async => throw StateError('x'));
    PendingSaveRegistry.unregister('removed');
    addTearDown(() => PendingSaveRegistry.unregister('failing'));

    await expectLater(PendingSaveRegistry.flushAll(), completes);
  });
}
