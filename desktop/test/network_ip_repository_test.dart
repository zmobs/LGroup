import 'dart:io';

import 'package:dobuilder_app_kit/data/network_ip_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory tempDirectory;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp(
      'do_builder_ip_history_',
    );
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('records public IP history newest first', () async {
    final repository = NetworkIpRepository(dataDirectory: tempDirectory);
    addTearDown(repository.close);

    await repository.record(
      ip: '1.1.1.1',
      location: '北京',
      isp: '示例运营商',
      source: 'unit-test',
      recordedAt: DateTime(2026, 1, 1, 10),
    );
    await repository.record(
      ip: '2.2.2.2',
      location: '上海',
      source: 'unit-test',
      recordedAt: DateTime(2026, 1, 1, 11),
    );

    final records = await repository.list();
    expect(records.map((record) => record.ip), ['2.2.2.2', '1.1.1.1']);
    expect(records.first.location, '上海');
    expect(records.first.source, 'unit-test');
    expect(records.first.recordedAt, DateTime(2026, 1, 1, 11));
    expect(
      await File(p.join(tempDirectory.path, NetworkIpRepository.fileName))
          .exists(),
      isTrue,
    );
  });

  test('persists records across instances and clears them', () async {
    final first = NetworkIpRepository(dataDirectory: tempDirectory);
    await first.record(ip: '1.1.1.1', source: 'unit-test');
    await first.close();

    final second = NetworkIpRepository(dataDirectory: tempDirectory);
    addTearDown(second.close);
    expect(await second.list(), hasLength(1));

    await second.clear();
    expect(await second.list(), isEmpty);
  });

  test('keeps only the newest records', () async {
    final repository = NetworkIpRepository(dataDirectory: tempDirectory);
    addTearDown(repository.close);

    for (var index = 0; index < NetworkIpRepository.maxRecords + 5; index++) {
      await repository.record(
        ip: '10.0.0.$index',
        source: 'unit-test',
        recordedAt: DateTime(2026, 1, 1).add(Duration(minutes: index)),
      );
    }

    final records = await repository.list();
    expect(records, hasLength(NetworkIpRepository.maxRecords));
    expect(
      records.first.recordedAt,
      DateTime(
        2026,
        1,
        1,
      ).add(Duration(minutes: NetworkIpRepository.maxRecords + 4)),
    );
  });
}
