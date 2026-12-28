import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/chat/pending_confirm_store.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('dobuilder_confirm_');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test('稍后与待送达表态落盘，重新加载后仍能读到', () async {
    final store = PendingConfirmStore(directory);
    await store.load();
    await store.setSnooze('cf_1', DateTime.fromMillisecondsSinceEpoch(5000));
    await store.setResponse(
      'cf_2',
      approved: true,
      retryAt: DateTime.fromMillisecondsSinceEpoch(9000),
      attempts: 2,
    );

    final reloaded = PendingConfirmStore(directory);
    await reloaded.load();
    expect(reloaded.entryFor('cf_1')?.untilMs, 5000);
    expect(reloaded.entryFor('cf_1')?.response, isNull);
    expect(reloaded.entryFor('cf_2')?.response, isTrue);
    expect(reloaded.entryFor('cf_2')?.untilMs, 9000);
    expect(reloaded.entryFor('cf_2')?.attempts, 2);
  });

  test('已处理列表外的记录被清理', () async {
    final store = PendingConfirmStore(directory);
    await store.load();
    await store.setSnooze('cf_1', DateTime.fromMillisecondsSinceEpoch(5000));
    await store.setSnooze('cf_2', DateTime.fromMillisecondsSinceEpoch(5000));

    await store.retainOnly(<String>{'cf_1'});
    expect(store.entries.keys, <String>['cf_1']);
    expect(store.entryFor('cf_2'), isNull);
  });
}
