import 'package:do_builder/screens/music_player_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('musicTrackLocateOffset', () {
    test('前几行贴顶，不会滚出负偏移', () {
      expect(
        musicTrackLocateOffset(
          index: 0,
          rowExtent: 64,
          viewportExtent: 400,
          maxScrollExtent: 2000,
        ),
        0,
      );
      expect(
        musicTrackLocateOffset(
          index: 2,
          rowExtent: 64,
          viewportExtent: 400,
          maxScrollExtent: 2000,
        ),
        0,
      );
    });

    test('目标行滚动到视口中间', () {
      // 10 * 64 = 640，视口 400、行高 64，居中需要再减去 (400 - 64) / 2。
      expect(
        musicTrackLocateOffset(
          index: 10,
          rowExtent: 64,
          viewportExtent: 400,
          maxScrollExtent: 2000,
        ),
        640 - (400 - 64) / 2,
      );
    });

    test('末尾的行被夹到最大滚动距离，不会越界', () {
      expect(
        musicTrackLocateOffset(
          index: 100,
          rowExtent: 64,
          viewportExtent: 400,
          maxScrollExtent: 2000,
        ),
        2000,
      );
    });

    test('非法输入退化为不滚动', () {
      expect(
        musicTrackLocateOffset(
          index: -1,
          rowExtent: 64,
          viewportExtent: 400,
          maxScrollExtent: 2000,
        ),
        0,
      );
      expect(
        musicTrackLocateOffset(
          index: 5,
          rowExtent: 0,
          viewportExtent: 400,
          maxScrollExtent: 2000,
        ),
        0,
      );
      expect(
        musicTrackLocateOffset(
          index: 5,
          rowExtent: 64,
          viewportExtent: 400,
          maxScrollExtent: -1,
        ),
        0,
      );
    });
  });
}
