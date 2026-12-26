import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/plugins/library_actions.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_dispatchers.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_script_runtime.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/plugin_source.dart';

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('音乐脚本 UI 包：安装后可用，uses 均有宿主动作，卸载后消失', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp(
      'dobuilder_music_bundle_',
    );
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      expect(catalog.entryFor('com.dobuilder.music'), isNull);

      final manifest = await catalog.installFromDirectory(
        '$pluginSourceRoot/com.dobuilder.music',
        allowReservedIds: true,
      );
      expect(manifest.id, 'com.dobuilder.music');
      final entry = catalog.entryFor('com.dobuilder.music');
      expect(entry, isNotNull);
      expect(entry!.source, PluginEntrySource.installed);
      expect(entry.usable, isTrue, reason: entry.disabledReason);
      expect(entry.isScriptUi, isTrue);
      expect(entry.document, isNull);
      expect(entry.scriptSource, isNotNull);
      expect(entry.principal.trust.name, 'market');
      expect(
        entry.manifest.permissions,
        containsAll(<String>['library', 'audio.output']),
      );

      final dispatcher = pluginDispatcherForEntry(
        entry: entry,
        dataDirectory: data,
      );
      expect(dispatcher, isA<PluginScriptActionDispatcher>());
      if (dispatcher is PluginScriptActionDispatcher) {
        expect(dispatcher.uiEngine, isNotNull);
        dispatcher.dispose();
      }
      for (final action in entry.manifest.uses) {
        expect(
          PluginUiActionRegistry.instance.supports(action),
          isTrue,
          reason: '缺少宿主动作 $action',
        );
      }

      await catalog.uninstall('com.dobuilder.music');
      expect(catalog.entryFor('com.dobuilder.music'), isNull);
    } finally {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    }
  });

  test('音乐插件 QuickJS 动作端到端：刷新曲目、建歌单、加入歌单', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final data = await Directory.systemTemp.createTemp('dobuilder_music_e2e_');
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: data);
      await catalog.installFromDirectory(
        '$pluginSourceRoot/com.dobuilder.music',
        allowReservedIds: true,
      );
      final entry = catalog.entryFor('com.dobuilder.music');
      expect(entry, isNotNull);

      final sourceDir = await Directory.systemTemp.createTemp(
        'dobuilder_music_src_',
      );
      addTearDown(() async {
        if (await sourceDir.exists()) {
          await sourceDir.delete(recursive: true);
        }
      });
      final audio = File(p.join(sourceDir.path, 'demo.mp3'));
      await audio.writeAsString('demo-audio');
      final library = LibraryService.sharedFor(data);
      final imported = await library.importPaths(<String>[
        audio.path,
      ], sourceKind: libraryPluginSourceKind('com.dobuilder.music'));
      final uri = '$kLibraryUriPrefix${imported.items.single.id}';

      final dispatcher = pluginDispatcherForEntry(
        entry: entry!,
        dataDirectory: data,
      );
      final scriptEngine = dispatcher is PluginScriptActionDispatcher
          ? dispatcher.engine
          : null;
      final quickJsAvailable =
          scriptEngine is QuickJsPluginScriptEngine && scriptEngine.isAvailable;
      try {
        if (!quickJsAvailable) {
          // `flutter test` 默认不加载 flutter_qjs_next_plugin.dll；需要验证时把
          // build\windows\x64\runner\Debug 加入 PATH（与其他 QuickJS 用例一致）。
          return;
        }
        final refresh = await dispatcher.dispatch(
          'refresh',
          const <String, Object?>{},
        );
        expect(refresh.ok, isTrue, reason: refresh.message);
        final tracks = (refresh.state['tracks']! as List).cast<Map>();
        expect(tracks, hasLength(1));
        expect(tracks.single['uri'], uri);
        expect(tracks.single['fileName'], 'demo.mp3');

        final created = await dispatcher.dispatch(
          'create_playlist',
          <String, Object?>{'name': '我的歌单'},
        );
        expect(created.ok, isTrue, reason: created.message);
        final playlists = (created.state['playlists']! as List).cast<Map>();
        expect(playlists, hasLength(1));
        expect(playlists.single['name'], '我的歌单');
        expect(created.form['playlistName'], '');

        final added = await dispatcher.dispatch(
          'add_to_playlist',
          <String, Object?>{'uri': uri},
        );
        expect(added.ok, isTrue, reason: added.message);
        final afterAdd = (added.state['playlists']! as List).cast<Map>();
        expect(afterAdd.single['trackCount'], 1);

        final removed = await dispatcher.dispatch(
          'remove_from_playlist',
          <String, Object?>{'uri': uri},
        );
        expect(removed.ok, isTrue, reason: removed.message);
        final afterRemove = (removed.state['playlists']! as List).cast<Map>();
        expect(afterRemove.single['trackCount'], 0);
      } finally {
        if (dispatcher is DisposablePluginActionDispatcher) {
          dispatcher.dispose();
        }
        await library.close();
        await catalog.uninstall('com.dobuilder.music');
      }
    } finally {
      if (await data.exists()) {
        await data.delete(recursive: true);
      }
    }
  });
}
