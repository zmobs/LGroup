import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/models/quick_tool.dart';
import 'package:dobuilder_app_kit/models/web_bookmark.dart';
import 'package:dobuilder_app_kit/services/plugins/bookmark_icon_service.dart';
import 'package:dobuilder_app_kit/services/plugins/bookmark_service.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_descriptor.dart';
import 'package:dobuilder_app_kit/widgets/quick_tools_dialogs.dart';
import 'package:flutter/material.dart';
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

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

/// 等真实文件 IO 完成：表单提交后的落盘在 runAsync 里才会推进。
Future<void> _waitFor(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 60 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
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

  test('管理界面迁为随包分发插件包，快捷工具类型仍可序列化', () {
    expect(PluginCatalog.byId(BookmarkService.pluginId), isNull);
    expect(PluginCatalog.byId('com.dobuilder.web_bookmarks'), isNull);

    final tool = QuickTool(
      id: 'builtin_web_bookmarks',
      iconKey: 'bookmarks',
      label: '网址收藏',
      kind: QuickToolKind.bookmarks,
      builtIn: true,
    );
    final restored = QuickTool.fromJson(tool.toJson());
    expect(restored.kind, QuickToolKind.bookmarks);
    expect(restored.builtIn, isFalse);
  });

  testWidgets('picker lists bookmarks and returns the selected one', (
    tester,
  ) async {
    final service = BookmarkService(
      config: _MemoryConfig(dataDirectory),
      iconService: _offlineIconService(),
    );
    await tester.runAsync(
      () => service.save(const [
        WebBookmark(id: 'b1', title: '示例', url: 'https://example.com'),
      ]),
    );

    WebBookmark? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await showBookmarkPickerDialog(context, service);
              },
              child: const Text('打开列表'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开列表'));
    await tester.pumpAndSettle();

    expect(find.text('网址收藏'), findsOneWidget);
    expect(find.text('示例'), findsOneWidget);

    await tester.tap(find.text('示例'));
    await tester.pumpAndSettle();
    expect(selected?.url, 'https://example.com');
  });

  testWidgets('picker can add a bookmark from the shared editor dialog', (
    tester,
  ) async {
    final service = BookmarkService(
      config: _MemoryConfig(dataDirectory),
      iconService: _offlineIconService(),
    );
    await tester.runAsync(() => service.load());

    WebBookmark? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await showBookmarkPickerDialog(context, service);
              },
              child: const Text('打开列表'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开列表'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, '添加网址'));
    await tester.pumpAndSettle();
    expect(find.text('添加网址'), findsWidgets);

    // 非法网址只在弹窗里提示，不写入收藏。
    await tester.enterText(_field('网址'), 'not a url');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(find.text('请输入有效的网址，例如 https://example.com'), findsOneWidget);
    expect(service.bookmarks, isEmpty);

    await tester.enterText(_field('名称（可选）'), '测试站点');
    await tester.enterText(_field('网址'), 'example.org/docs');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _waitFor(tester, () => service.bookmarks.isNotEmpty);
    await tester.pumpAndSettle();

    expect(service.bookmarks, hasLength(1));
    expect(service.bookmarks.single.url, 'https://example.org/docs');
    expect(find.text('测试站点'), findsOneWidget);

    await tester.tap(find.text('测试站点'));
    await tester.pumpAndSettle();
    expect(selected?.title, '测试站点');
    expect(selected?.url, 'https://example.org/docs');
  });

  testWidgets('picker can edit a saved bookmark again', (tester) async {
    final service = BookmarkService(
      config: _MemoryConfig(dataDirectory),
      iconService: _offlineIconService(),
    );
    await tester.runAsync(
      () => service.save(const [
        WebBookmark(id: 'b1', title: '旧名称', url: 'https://example.com/doc'),
      ]),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showBookmarkPickerDialog(context, service),
              child: const Text('打开列表'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开列表'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();

    expect(find.text('编辑网址'), findsOneWidget);
    expect(
      tester.widget<TextField>(_field('网址')).controller?.text,
      'https://example.com/doc',
    );

    await tester.enterText(_field('名称（可选）'), '新名称');
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await _waitFor(tester, () => service.bookmarks.single.title == '新名称');
    await tester.pumpAndSettle();

    expect(service.bookmarks.single.id, 'b1');
    expect(service.bookmarks.single.title, '新名称');
    expect(find.text('新名称'), findsOneWidget);
  });

  testWidgets('deleting from the picker asks for confirmation first', (
    tester,
  ) async {
    final service = BookmarkService(
      config: _MemoryConfig(dataDirectory),
      iconService: _offlineIconService(),
    );
    await tester.runAsync(
      () => service.save(const [
        WebBookmark(id: 'b1', title: '示例', url: 'https://example.com'),
      ]),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showBookmarkPickerDialog(context, service),
              child: const Text('打开列表'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开列表'));
    await tester.pumpAndSettle();

    // 取消不删。
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('删除这条网址收藏？'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(service.bookmarks, hasLength(1));

    // 确认才删。
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await _waitFor(tester, () => service.bookmarks.isEmpty);
    await tester.pumpAndSettle();
    expect(service.bookmarks, isEmpty);
    expect(find.text('还没有收藏的网址'), findsOneWidget);
  });
}
