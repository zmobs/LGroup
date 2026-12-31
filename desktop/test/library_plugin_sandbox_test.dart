import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/plugins/library_actions.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory tempDir;
  late Directory dataDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('library_sandbox_test_');
    dataDir = Directory(p.join(tempDir.path, 'data'));
    await dataDir.create(recursive: true);
  });

  tearDown(() async {
    await LibraryService.sharedFor(dataDir).close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  PluginActionDispatcher dispatcher(
    String pluginId, {
    Set<String> permissions = const <String>{'library', 'files'},
  }) {
    return PluginUiActionRegistry.builtin().dispatcherFor(
      pluginId: pluginId,
      dataDirectory: dataDir,
      permissions: permissions,
    );
  }

  Future<File> writeSourceFile(String name, String content) async {
    final file = File(p.join(tempDir.path, 'source', name));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
    return file;
  }

  test('授权后创建插件专属沙盒目录，导入的音频落入沙盒且不出现在资料库默认视图', () async {
    final plugin = dispatcher('com.example.music');
    final list = await plugin.dispatch(
      'library.status',
      const <String, Object?>{},
    );
    expect(list.ok, isTrue, reason: list.message);

    final sandbox = Directory(
      p.join(dataDir.path, 'library', 'plugins', 'com.example.music'),
    );
    expect(sandbox.existsSync(), isTrue);

    final file = await writeSourceFile('song.mp3', 'private-audio');
    final imported = await plugin.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[file.path],
      },
    );
    expect(imported.ok, isTrue, reason: imported.message);
    final item = (imported.state['items']! as List).single as Map;
    expect(item['owned'], isTrue);
    expect(item['visibility'], 'private');

    final service = LibraryService.sharedFor(dataDir);
    final stored = await service.itemById('${item['id']}');
    expect(stored, isNotNull);
    expect(stored!.isPrivate, isTrue);
    expect(stored.ownerPlugin, 'com.example.music');
    expect(stored.relativePath, startsWith('plugins/com.example.music/objects/'));
    expect(p.isWithin(sandbox.path, service.absolutePathOf(stored)), isTrue);

    expect(await service.allItems(), isEmpty);
    expect(await service.allItems(includePrivate: true), hasLength(1));

    // 用户把同一文件导入共享资料库时不会复用插件的私有条目，也不会暴露它。
    final other = await service.importPaths(
      <String>[file.path],
      sourceKind: 'file',
    );
    expect(other.added, 1);
    expect(other.duplicates, 0);
    expect(other.items.single.isShared, isTrue);
  });

  test('不同插件的同内容文件各自拥有独立私有副本', () async {
    final file = await writeSourceFile('same.mp3', 'same-audio');
    final alpha = dispatcher('com.example.alpha');
    final beta = dispatcher('com.example.beta');

    final a = await alpha.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[file.path],
      },
    );
    final b = await beta.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[file.path],
      },
    );
    expect(a.ok, isTrue, reason: a.message);
    expect(b.ok, isTrue, reason: b.message);
    final aItem = (a.state['items']! as List).single as Map;
    final bItem = (b.state['items']! as List).single as Map;
    expect(a.state['added'], 1);
    expect(b.state['added'], 1);
    expect(aItem['id'], isNot(bItem['id']));

    final service = LibraryService.sharedFor(dataDir);
    final aStored = await service.itemById('${aItem['id']}');
    final bStored = await service.itemById('${bItem['id']}');
    expect(
      aStored!.relativePath,
      startsWith('plugins/com.example.alpha/objects/'),
    );
    expect(
      bStored!.relativePath,
      startsWith('plugins/com.example.beta/objects/'),
    );
    expect(File(service.absolutePathOf(aStored)).existsSync(), isTrue);
    expect(File(service.absolutePathOf(bStored)).existsSync(), isTrue);
  });

  test('分享后进入共享资料库并可被其他插件只读访问，收回后重新变为私有', () async {
    final alpha = dispatcher('com.example.alpha');
    final beta = dispatcher(
      'com.example.beta',
      permissions: const <String>{'library', 'library.shared', 'files'},
    );
    final file = await writeSourceFile('share.mp3', 'share-audio');
    final imported = await alpha.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[file.path],
      },
    );
    final id = ((imported.state['items']! as List).single as Map)['id']! as String;

    final betaBefore = await beta.dispatch(
      'library.items.list',
      const <String, Object?>{'scope': 'shared'},
    );
    expect(betaBefore.state['total'], 0);

    final shared = await alpha.dispatch(
      'library.item.share',
      <String, Object?>{'id': id},
    );
    expect(shared.ok, isTrue, reason: shared.message);
    expect((shared.state['item']! as Map)['visibility'], 'shared');

    final service = LibraryService.sharedFor(dataDir);
    final stored = await service.itemById(id);
    expect(stored!.isShared, isTrue);
    expect(stored.relativePath, startsWith('objects/'));
    expect(File(service.absolutePathOf(stored)).existsSync(), isTrue);
    expect(stored.relativePath, isNot(contains('plugins/')));
    expect(await service.allItems(), hasLength(1));

    final betaAfter = await beta.dispatch(
      'library.items.list',
      const <String, Object?>{'scope': 'shared'},
    );
    expect(betaAfter.state['total'], 1);
    final listed = (betaAfter.state['items']! as List).single as Map;
    expect(listed['id'], id);
    expect(listed['owned'], isFalse);

    final unshared = await alpha.dispatch(
      'library.item.unshare',
      <String, Object?>{'id': id},
    );
    expect(unshared.ok, isTrue, reason: unshared.message);
    expect((unshared.state['item']! as Map)['visibility'], 'private');

    final back = await service.itemById(id);
    expect(back!.isPrivate, isTrue);
    expect(back.relativePath, startsWith('plugins/com.example.alpha/objects/'));
    expect(File(service.absolutePathOf(back)).existsSync(), isTrue);
    expect(await service.allItems(), isEmpty);

    final betaGone = await beta.dispatch(
      'library.items.list',
      const <String, Object?>{'scope': 'shared'},
    );
    expect(betaGone.state['total'], 0);
  });

  test('其他插件不能分享或收回不属于自己的条目', () async {
    final alpha = dispatcher('com.example.alpha');
    final beta = dispatcher(
      'com.example.beta',
      permissions: const <String>{'library', 'library.shared', 'files'},
    );
    final file = await writeSourceFile('mine.mp3', 'mine-audio');
    final imported = await alpha.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[file.path],
      },
    );
    final id = ((imported.state['items']! as List).single as Map)['id']! as String;

    final shareOther = await beta.dispatch(
      'library.item.share',
      <String, Object?>{'id': id},
    );
    expect(shareOther.ok, isFalse);
    expect(shareOther.code, 'not_found');

    await alpha.dispatch('library.item.share', <String, Object?>{'id': id});
    final unshareOther = await beta.dispatch(
      'library.item.unshare',
      <String, Object?>{'id': id},
    );
    expect(unshareOther.ok, isFalse);
    expect(unshareOther.code, 'forbidden');
  });
}
