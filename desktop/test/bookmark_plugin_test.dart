import 'dart:io';

import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/models/quick_tool.dart';
import 'package:lgroup_app_kit/models/web_bookmark.dart';
import 'package:lgroup_app_kit/services/plugins/bookmark_icon_service.dart';
import 'package:lgroup_app_kit/services/plugins/bookmark_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_descriptor.dart';
import 'package:lgroup_app_kit/services/quick_tool_providers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

class _MemoryConfig extends AppConfig {
  _MemoryConfig(this.dataDirectory)
    : super(rootDirectory: Directory.systemTemp);

  final Directory dataDirectory;

  Map<String, dynamic> stored = <String, dynamic>{};

  @override
  Directory get defaultDataDirectory => dataDirectory;

  @override
  Future<Map<String, dynamic>> readPluginConfig(String pluginId) async =>
      Map<String, dynamic>.from(stored);

  @override
  Future<void> writePluginConfig(
    String pluginId,
    Map<String, dynamic> values,
  ) async {
    if (values.isEmpty) {
      stored.clear();
    } else {
      stored = Map<String, dynamic>.from(values);
    }
  }
}

/// 测试里所有图标请求都 404：不联网，也不会真的生成图标文件。
BookmarkIconService _offlineIconService() {
  return BookmarkIconService(
    client: MockClient((request) async => http.Response('not found', 404)),
  );
}

void main() {
  late Directory tempDirectory;
  late Directory dataDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_bm_');
    dataDirectory = Directory(p.join(tempDirectory.path, 'data'));
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('normalizes http/https urls and rejects other schemes', () {
    expect(normalizeWebUrl('example.com')?.toString(), 'https://example.com');
    expect(
      normalizeWebUrl(' example.com/a?b=1 ').toString(),
      'https://example.com/a?b=1',
    );
    expect(normalizeWebUrl('HTTP://Example.com')?.scheme, 'http');
    expect(normalizeWebUrl('file:///C:/secret'), isNull);
    expect(normalizeWebUrl('javascript:alert(1)'), isNull);
    expect(normalizeWebUrl('https://'), isNull);
    expect(normalizeWebUrl('   '), isNull);
  });

  test('drops icon file names that try to escape the icon directory', () {
    final bookmark = WebBookmark.fromJson(<String, dynamic>{
      'id': 'b1',
      'title': '示例',
      'url': 'https://example.com',
      'iconFileName': r'..\..\secret.png',
    });
    expect(bookmark.iconFileName, isNull);

    final ok = WebBookmark.fromJson(<String, dynamic>{
      'id': 'b2',
      'title': '示例',
      'url': 'https://example.com',
      'iconFileName': 'b2-1-1.png',
    });
    expect(ok.iconFileName, 'b2-1-1.png');
  });

  test('persists the group field and defaults missing groups to 未分组', () {
    final withGroup = WebBookmark.fromJson(<String, dynamic>{
      'id': 'b1',
      'title': '示例',
      'url': 'https://example.com',
      'group': '  工作  ',
    });
    expect(withGroup.group, '工作');
    expect(withGroup.toJson()['group'], '工作');

    final withoutGroup = WebBookmark.fromJson(<String, dynamic>{
      'id': 'b2',
      'title': '示例',
      'url': 'https://example.com',
    });
    expect(withoutGroup.group, '');
    expect(withoutGroup.toJson().containsKey('group'), isFalse);

    final renamed = withGroup.copyWith(title: '新名字');
    expect(renamed.group, '工作');
  });

  test('service normalizes group names and lists them in order', () async {
    final service = BookmarkService(
      config: _MemoryConfig(dataDirectory),
      dataDirectory: dataDirectory,
      iconService: _offlineIconService(),
    );
    await service.load();
    await service.save(const [
      WebBookmark(
        id: 'b1',
        title: 'A',
        url: 'https://a.example',
        group: ' 工作 ',
      ),
      WebBookmark(id: 'b2', title: 'B', url: 'https://b.example', group: '生活'),
      WebBookmark(id: 'b3', title: 'C', url: 'https://c.example'),
      WebBookmark(id: 'b4', title: 'D', url: 'https://d.example', group: '工作'),
    ]);
    expect(service.bookmarks.map((item) => item.group), ['工作', '生活', '', '工作']);
    expect(service.groupNames, ['工作', '生活']);
  });

  test('persists bookmarks to a file in the data directory', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    final service = BookmarkService(
      config: config,
      dataDirectory: dataDirectory,
      iconService: _offlineIconService(),
    );
    await service.load();
    expect(service.bookmarks, isEmpty);

    await service.save(const [
      WebBookmark(id: 'b1', title: '示例', url: 'https://example.com'),
      WebBookmark(id: 'b2', title: '文档', url: 'https://doc.example.com'),
    ]);
    expect(
      File(p.join(dataDirectory.path, 'web_bookmarks.json')).existsSync(),
      isTrue,
    );

    final reloaded = BookmarkService(
      config: config,
      dataDirectory: dataDirectory,
      iconService: _offlineIconService(),
    );
    await reloaded.load();
    expect(reloaded.bookmarks.map((item) => item.title), ['示例', '文档']);
    expect(reloaded.bookmarks.first.url, 'https://example.com');
  });

  test('migrates legacy bookmarks out of config.json once', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    await config.writePluginConfig(BookmarkService.pluginId, <String, dynamic>{
      'bookmarks': [
        const WebBookmark(
          id: 'old',
          title: '旧书签',
          url: 'https://old.example.com',
        ).toJson(),
      ],
    });

    final service = BookmarkService(
      config: config,
      dataDirectory: dataDirectory,
      iconService: _offlineIconService(),
    );
    await service.load();
    expect(service.bookmarks.single.title, '旧书签');
    expect(
      File(p.join(dataDirectory.path, 'web_bookmarks.json')).existsSync(),
      isTrue,
    );
    expect(await config.readPluginConfig(BookmarkService.pluginId), isEmpty);

    // 新文件存在后不再从旧配置重复导入，即使旧键被重新写入也一样。
    await config.writePluginConfig(BookmarkService.pluginId, <String, dynamic>{
      'bookmarks': [
        const WebBookmark(
          id: 'old2',
          title: '重复',
          url: 'https://again.example',
        ).toJson(),
      ],
    });
    final reloaded = BookmarkService(
      config: config,
      dataDirectory: dataDirectory,
      iconService: _offlineIconService(),
    );
    await reloaded.load();
    expect(reloaded.bookmarks.map((item) => item.title), ['旧书签']);
  });

  test(
    'opens bookmarks with the injected launcher and skips invalid urls',
    () async {
      final launched = <Uri>[];
      final service = BookmarkService(
        config: _MemoryConfig(dataDirectory),
        iconService: _offlineIconService(),
        launcher: (uri) async {
          launched.add(uri);
          return true;
        },
      );

      final blocked = await service.open(
        const WebBookmark(id: 'bad', title: '本地', url: 'file:///C:/secret'),
      );
      expect(blocked, isFalse);
      expect(launched, isEmpty);

      final opened = await service.open(
        const WebBookmark(id: 'ok', title: '示例', url: 'https://example.com/a'),
      );
      expect(opened, isTrue);
      expect(launched.single.toString(), 'https://example.com/a');
    },
  );

  test('快捷入口绑定随包分发插件，不再有宿主内置类型', () {
    expect(PluginCatalog.byId(BookmarkService.pluginId), isNull);
    expect(PluginCatalog.byId('com.dobuilder.web_bookmarks'), isNull);
    expect(bookmarksQuickTool.kind, QuickToolKind.plugin);
    expect(bookmarksQuickTool.pluginId, 'com.dobuilder.web_bookmarks');

    final restored = QuickTool.fromJson(bookmarksQuickTool.toJson());
    expect(restored.kind, QuickToolKind.plugin);
    expect(restored.pluginId, 'com.dobuilder.web_bookmarks');
    expect(restored.builtIn, isFalse);
  });
}
