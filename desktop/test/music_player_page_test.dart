import 'dart:io';

import 'package:dobuilder_app_kit/models/music_track.dart';
import 'package:do_builder/screens/music_player_page.dart';
import 'package:dobuilder_app_kit/services/music_library_service.dart';
import 'package:dobuilder_app_kit/services/music_player_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/temp_dir.dart';

MusicTrack _track(String id, String title) => MusicTrack(
  id: id,
  filePath: 'C:/music/$id.mp3',
  title: title,
  artist: '歌手',
  album: '专辑',
  durationMs: 60000,
  fileSize: 1,
  addedAt: 1,
);

/// 页面里的曲库加载是真的异步 IO，widget 测试要让出真实时间才能等到数据。
Future<void> _settle(WidgetTester tester) async {
  for (var attempt = 0; attempt < 6; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump();
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  testWidgets('分组维度展示，侧栏与曲目行都列出分组', (tester) async {
    late Directory directory;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_music_page_',
      );
      final library = MusicLibraryService.sharedFor(directory);
      await library.database.upsertTracks([
        _track('a', '摇滚之歌'),
        _track('b', '安静的歌曲'),
      ]);
      final group = await library.createPlaylist('通勤');
      await library.addToPlaylist(group.id, const ['a']);
    });
    addTearDown(() async {
      // Windows 上数据库文件被占用会删不掉临时目录，先显式关闭连接。
      await MusicLibraryService.sharedFor(directory).database.close();
      await deleteTempDirectory(directory);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MusicPlayerPage(dataDirectory: directory)),
      ),
    );
    await _settle(tester);

    // 左侧只有分组一个筛选维度。
    expect(find.text('音乐分组'), findsOneWidget);
    expect(find.text('音乐标签'), findsNothing);
    // 侧栏和右侧标题栏各有一处「全部音乐」。
    expect(find.text('全部音乐'), findsWidgets);
    // 分组名同时出现在侧栏和曲目行的已加入分组 chip 上。
    expect(find.text('通勤'), findsNWidgets(2));
    expect(find.text('摇滚之歌'), findsOneWidget);
    expect(find.text('安静的歌曲'), findsOneWidget);

    // 没有正在播放的曲目时，定位按钮不可点。
    final locateButton = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.my_location_rounded),
    );
    expect(locateButton.onPressed, isNull);
  });

  testWidgets('未分组只展示未加入分组的曲目，曲目行展示已加入的分组', (tester) async {
    late Directory directory;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_music_ungrouped_',
      );
      final library = MusicLibraryService.sharedFor(directory);
      await library.database.upsertTracks([
        _track('a', '已分组的歌'),
        _track('b', '未分组的歌'),
      ]);
      final group = await library.createPlaylist('通勤');
      await library.addToPlaylist(group.id, const ['a']);
    });
    addTearDown(() async {
      await MusicLibraryService.sharedFor(directory).database.close();
      await deleteTempDirectory(directory);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MusicPlayerPage(dataDirectory: directory)),
      ),
    );
    await _settle(tester);

    expect(find.text('未分组'), findsOneWidget);
    // 全部音乐里，已分组的曲目行上带分组名（侧栏各有一处，故为两处）。
    expect(find.text('通勤'), findsNWidgets(2));
    expect(find.text('已分组的歌'), findsOneWidget);
    expect(find.text('未分组的歌'), findsOneWidget);

    await tester.tap(find.text('未分组'));
    await _settle(tester);
    expect(find.text('未分组的歌'), findsOneWidget);
    expect(find.text('已分组的歌'), findsNothing);
    expect(find.text('通勤'), findsOneWidget);
  });

  test('播放模式循环包含顺序播放', () {
    expect(MusicPlayMode.values.map((mode) => mode.label), [
      '顺序播放',
      '列表循环',
      '单曲循环',
      '随机播放',
    ]);
    expect(
      MusicPlayMode.sequence,
      MusicPlayerService.nextPlayMode(MusicPlayMode.shuffle),
    );
    expect(
      MusicPlayMode.shuffle,
      MusicPlayerService.nextPlayMode(MusicPlayMode.loopOne),
    );
  });
}
