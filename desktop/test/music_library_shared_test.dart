import 'dart:io';

import 'package:dobuilder_app_kit/services/music_library_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('closeShared 丢弃共享实例，下次 sharedFor 重建', () async {
    final directory = await Directory.systemTemp.createTemp(
      'dobuilder_music_shared_',
    );
    addTearDown(() async {
      await MusicLibraryService.closeShared();
      await deleteTempDirectory(directory);
    });

    await MusicLibraryService.closeShared();
    final first = MusicLibraryService.sharedFor(directory);
    // 打开库，模拟切换数据目录时还有文件句柄的状态。
    expect(await first.database.allTracks(), isEmpty);

    await MusicLibraryService.closeShared();

    final second = MusicLibraryService.sharedFor(directory);
    expect(identical(first, second), isFalse);
  });
}
