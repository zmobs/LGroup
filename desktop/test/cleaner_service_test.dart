import 'dart:io';

import 'package:dobuilder_app_kit/services/cleaner_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('scans and cleans temporary directory contents', () async {
    final root = await Directory.systemTemp.createTemp('dobuilder_cleaner_');
    addTearDown(() async {
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    });

    final tempDirectory = Directory(p.join(root.path, 'temp'))..createSync();
    File(p.join(tempDirectory.path, 'a.txt')).writeAsStringSync('a' * 1024);
    File(p.join(tempDirectory.path, 'b.txt')).writeAsStringSync('b' * 2048);
    final subdirectory = Directory(p.join(tempDirectory.path, 'sub'))
      ..createSync();
    File(p.join(subdirectory.path, 'c.txt')).writeAsStringSync('c' * 4096);

    final environment = {
      'TEMP': tempDirectory.path,
      'SystemRoot': p.join(root.path, 'windows'),
      'LOCALAPPDATA': p.join(root.path, 'local'),
    };

    final results = CleanerService.cleanSelected([
      'temp',
    ], environment: environment);

    expect(results, hasLength(1));
    expect(results.first['freedBytes'], 1024 + 2048 + 4096);
    expect(results.first['failed'], 0);
    expect(tempDirectory.existsSync(), isTrue);
    expect(tempDirectory.listSync(), isEmpty);
  });
}
