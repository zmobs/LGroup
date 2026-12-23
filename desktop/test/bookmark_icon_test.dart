import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/models/web_bookmark.dart';
import 'package:lgroup_app_kit/services/plugins/bookmark_icon_service.dart';
import 'package:lgroup_app_kit/services/plugins/bookmark_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

/// 只求「能通过格式检查」的假 PNG 头，真正解码交给注入的编码器。
final Uint8List _pngBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
]);

BookmarkIconService _fakeIconService(MockClient client) {
  return BookmarkIconService(
    client: client,
    encoder: (raw) async => Uint8List.fromList(raw),
  );
}

Future<void> _waitFor(bool Function() condition) async {
  for (var i = 0; i < 100 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  group('parseBookmarkIconLinks', () {
    final page = Uri.parse('https://example.com/docs/a.html');

    test('prefers apple-touch-icon and resolves relative hrefs', () {
      final links = parseBookmarkIconLinks('''
        <html><head>
        <link rel="icon" href="/favicon.ico">
        <link rel="apple-touch-icon" sizes="180x180" href="icons/touch.png">
        <link rel="stylesheet" href="/style.css">
        </head></html>
      ''', page);
      expect(links.map((uri) => uri.toString()), <String>[
        'https://example.com/docs/icons/touch.png',
        'https://example.com/favicon.ico',
      ]);
    });

    test('accepts shortcut icon and skips svg / data urls', () {
      final links = parseBookmarkIconLinks('''
        <link rel="shortcut icon" href="//cdn.example.com/icon.png">
        <link rel="mask-icon" href="/mask.svg">
        <link rel="icon" type="image/svg+xml" href="/logo.svg">
        <link rel="icon" href="data:image/png;base64,AAAA">
        <link rel="icon" href="/real.png?v=2">
      ''', page);
      expect(links.map((uri) => uri.toString()), <String>[
        'https://cdn.example.com/icon.png',
        'https://example.com/real.png?v=2',
      ]);
    });

    test('ignores links without rel or href', () {
      final links = parseBookmarkIconLinks(
        '<link rel="preload" href="/a.png"><link rel="icon"><link href="/b.png">',
        page,
      );
      expect(links, isEmpty);
    });
  });

  test('looksLikeSupportedImage accepts common formats and rejects html', () {
    expect(looksLikeSupportedImage(_pngBytes), isTrue);
    expect(
      looksLikeSupportedImage(
        Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0]),
      ),
      isTrue,
    );
    expect(
      looksLikeSupportedImage(
        Uint8List.fromList(<int>[0x00, 0x00, 0x01, 0x00, 0x01, 0x00]),
      ),
      isTrue,
    );
    expect(
      looksLikeSupportedImage(Uint8List.fromList('<html>'.codeUnits)),
      isFalse,
    );
  });

  test('fetcher uses the declared icon before the default paths', () async {
    final requested = <String>[];
    final client = MockClient((request) async {
      requested.add(request.url.toString());
      if (request.url.path == '/page') {
        return http.Response(
          '<html><head><link rel="icon" href="/img/logo.png"></head></html>',
          200,
          headers: <String, String>{'content-type': 'text/html; charset=utf-8'},
        );
      }
      if (request.url.path == '/img/logo.png') {
        return http.Response.bytes(
          _pngBytes,
          200,
          headers: <String, String>{'content-type': 'image/png'},
        );
      }
      return http.Response('not found', 404);
    });

    final png = await _fakeIconService(client)
        .fetchPng(Uri.parse('https://example.com/page'));
    expect(png, isNotNull);
    expect(requested, <String>[
      'https://example.com/page',
      'https://example.com/img/logo.png',
    ]);
  });

  test('fetcher falls back to /favicon.ico when nothing is declared', () async {
    final requested = <String>[];
    final client = MockClient((request) async {
      requested.add(request.url.toString());
      if (request.url.path == '/favicon.ico') {
        return http.Response.bytes(_pngBytes, 200);
      }
      if (request.url.path == '/') {
        return http.Response(
          '<html><head><title>无图标</title></head></html>',
          200,
          headers: <String, String>{'content-type': 'text/html; charset=utf-8'},
        );
      }
      return http.Response('not found', 404);
    });

    final png = await _fakeIconService(client)
        .fetchPng(Uri.parse('https://example.com'));
    expect(png, isNotNull);
    expect(requested, <String>[
      'https://example.com',
      'https://example.com/favicon.ico',
    ]);
  });

  test('fetcher gives up after repeated connection failures', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      throw http.ClientException('boom', request.url);
    });
    final png = await _fakeIconService(client)
        .fetchPng(Uri.parse('https://offline.example.com'));
    expect(png, isNull);
    // 页面 + 第一个兜底地址失败后就放弃，不会把 6 个候选全试一遍。
    expect(calls, 2);
  });

  test('default encoder re-encodes a real png to at most 64px wide', () async {
    final bytes = await File('assets/tray_icon_macos.png').readAsBytes();
    final png = await encodeBookmarkIcon(bytes);
    expect(png, isNotNull);

    final codec = await ui.instantiateImageCodec(png!);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, lessThanOrEqualTo(BookmarkIconService.iconSize));
    frame.image.dispose();
    codec.dispose();
  });

  group('parseBookmarkPageTitle', () {
    test('prefers og:title and decodes basic entities', () {
      final title = parseBookmarkPageTitle('''
        <html><head>
        <title>普通标题</title>
        <meta property="og:title" content="R&amp;D 文档 &quot;首页&quot;">
        </head></html>
      ''');
      expect(title, 'R&D 文档 "首页"');
    });

    test('falls back to title and collapses whitespace', () {
      expect(
        parseBookmarkPageTitle(
          '<html><head><title>\n  多行\n  标题  </title></head></html>',
        ),
        '多行 标题',
      );
      expect(parseBookmarkPageTitle('<html><head></head></html>'), isNull);
    });
  });

  test('fetcher returns the page title together with the icon', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/page') {
        return http.Response(
          '<html><head><title>站点标题</title>'
          '<link rel="icon" href="/img/logo.png"></head></html>',
          200,
          headers: <String, String>{'content-type': 'text/html; charset=utf-8'},
        );
      }
      if (request.url.path == '/img/logo.png') {
        return http.Response.bytes(_pngBytes, 200);
      }
      return http.Response('not found', 404);
    });

    final site = await _fakeIconService(client)
        .fetchSite(Uri.parse('https://example.com/page'));
    expect(site.title, '站点标题');
    expect(site.png, _pngBytes);
  });

  test('fetcher still returns the title when no icon is available', () async {
    final client = MockClient((request) async {
      if (request.url.path == '/') {
        return http.Response(
          '<html><head><title>只有标题</title></head></html>',
          200,
          headers: <String, String>{'content-type': 'text/html; charset=utf-8'},
        );
      }
      return http.Response('not found', 404);
    });

    final site = await _fakeIconService(client)
        .fetchSite(Uri.parse('https://example.com/'));
    expect(site.title, '只有标题');
    expect(site.png, isNull);
  });

  group('BookmarkService icon cache', () {
    late Directory tempDirectory;
    late Directory dataDirectory;
    late AppConfig config;
    late MockClient client;

    setUp(() async {
      tempDirectory = await Directory.systemTemp.createTemp('do_builder_ico_');
      dataDirectory = Directory(p.join(tempDirectory.path, 'data'));
      config = AppConfig(
        rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
      );
      client = MockClient((request) async {
        if (request.url.path == '/favicon.ico') {
          return http.Response.bytes(_pngBytes, 200);
        }
        return http.Response(
          '<html><head><link rel="icon" href="/favicon.ico"></head></html>',
          200,
          headers: <String, String>{'content-type': 'text/html; charset=utf-8'},
        );
      });
    });

    tearDown(() async {
      if (await tempDirectory.exists()) {
        await tempDirectory.delete(recursive: true);
      }
    });

    BookmarkService buildService() => BookmarkService(
      config: config,
      dataDirectory: dataDirectory,
      iconService: _fakeIconService(client),
    );

    test('saving a bookmark caches its icon in the data directory', () async {
      final service = buildService();
      await service.save(const <WebBookmark>[
        WebBookmark(id: 'b1', title: '示例', url: 'https://example.com'),
      ]);
      await _waitFor(() => service.bookmarks.single.hasIcon);

      final bookmark = service.bookmarks.single;
      expect(bookmark.iconFileName, isNotNull);
      final file = service.iconFileFor(bookmark)!;
      expect(
        p.dirname(file.path),
        p.join(dataDirectory.path, 'bookmark_icons'),
      );
      expect(file.existsSync(), isTrue);
      expect(await file.readAsBytes(), _pngBytes);

      // 图标文件名随书签一起落盘，重新加载后不用重新抓。
      // 抓取的 notifyListeners 早于落盘，refreshIcon 会等上一次抓取与写入收尾，
      // 再用它当「落盘完成」的同步点（直接轮询 JSON 会和 rename 抢文件句柄）。
      await service.refreshIcon(bookmark);
      final settled = service.bookmarks.single;
      expect(settled.iconFileName, isNotNull);

      final reloaded = buildService();
      await reloaded.load();
      expect(reloaded.bookmarks.single.iconFileName, settled.iconFileName);
    });

    test(
      'icon file names are stable-ish and newest replaces the old one',
      () async {
        final service = buildService();
        await service.save(const <WebBookmark>[
          WebBookmark(id: 'b1', title: '示例', url: 'https://example.com'),
        ]);
        await _waitFor(() => service.bookmarks.single.hasIcon);
        final first = service.iconFileFor(service.bookmarks.single)!;

        final refreshed = await service.refreshIcon(service.bookmarks.single);
        expect(refreshed, isTrue);
        final second = service.iconFileFor(service.bookmarks.single)!;
        expect(second.path, isNot(first.path));
        expect(second.existsSync(), isTrue);
        await _waitFor(() => !first.existsSync());
        expect(first.existsSync(), isFalse);
      },
    );

    test('deleting a bookmark removes its cached icon', () async {
      final service = buildService();
      await service.save(const <WebBookmark>[
        WebBookmark(id: 'b1', title: '示例', url: 'https://example.com'),
      ]);
      await _waitFor(() => service.bookmarks.single.hasIcon);
      final iconFile = service.iconFileFor(service.bookmarks.single)!;

      await service.save(const <WebBookmark>[]);
      await _waitFor(() => !iconFile.existsSync());
      expect(service.bookmarks, isEmpty);
      expect(iconFile.existsSync(), isFalse);
    });

    test('changing the url drops the stale icon', () async {
      final service = buildService();
      await service.save(const <WebBookmark>[
        WebBookmark(id: 'b1', title: '示例', url: 'https://example.com'),
      ]);
      await _waitFor(() => service.bookmarks.single.hasIcon);
      final oldIcon = service.iconFileFor(service.bookmarks.single)!;

      await service.save(const <WebBookmark>[
        WebBookmark(id: 'b1', title: '示例', url: 'https://example.org/docs'),
      ]);
      await _waitFor(() => !oldIcon.existsSync());
      expect(oldIcon.existsSync(), isFalse);
      // 新站点会重新抓一次图标。
      await _waitFor(() => service.bookmarks.single.hasIcon);
      expect(service.bookmarks.single.url, 'https://example.org/docs');
    });

    test('refreshAllIcons reports how many entries were updated', () async {
      final service = buildService();
      await service.save(const <WebBookmark>[
        WebBookmark(id: 'b1', title: 'A', url: 'https://a.example.com'),
        WebBookmark(id: 'b2', title: 'B', url: 'https://b.example.com'),
      ]);
      await _waitFor(() => service.bookmarks.every((item) => item.hasIcon));
      // 等后台那次抓取彻底收尾（finally 里才把 id 从 inFlight 里摘掉）。
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final updated = await service.refreshAllIcons();
      expect(updated, 2);
    });

    test('auto-filled title replaces the host placeholder only once', () async {
      client = MockClient((request) async {
        if (request.url.path == '/') {
          return http.Response(
            '<html><head><title>示例站点</title>'
            '<link rel="icon" href="/favicon.ico"></head></html>',
            200,
            headers: <String, String>{
              'content-type': 'text/html; charset=utf-8',
            },
          );
        }
        if (request.url.path == '/favicon.ico') {
          return http.Response.bytes(_pngBytes, 200);
        }
        return http.Response('not found', 404);
      });
      final service = buildService();
      // 名称留空：先存成域名，再由页面标题补全。
      await service.save(const <WebBookmark>[
        WebBookmark(id: 'b1', title: '', url: 'https://example.com/'),
      ]);
      await _waitFor(() => service.bookmarks.single.title == '示例站点');
      expect(service.bookmarks.single.title, '示例站点');

      final dataUrl = await service.iconDataUrl(service.bookmarks.single);
      expect(dataUrl, startsWith('data:image/png;base64,'));

      // 用户手动改过名字后不再被页面标题覆盖。
      await service.save(<WebBookmark>[
        service.bookmarks.single.copyWith(title: '我的名字'),
      ]);
      await service.refreshIcon(service.bookmarks.single);
      expect(service.bookmarks.single.title, '我的名字');
    });
  });
}
