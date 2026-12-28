import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/plugins/library_actions.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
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
    tempDir = await Directory.systemTemp.createTemp('library_actions_test_');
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

  test('未声明 library / files 权限时拒绝调用', () async {
    final noPermission = await dispatcher(
      'com.example.music',
      permissions: const <String>{},
    ).dispatch('library.status', const <String, Object?>{});
    expect(noPermission.ok, isFalse);
    expect(noPermission.code, 'permission_missing');

    final file = await writeSourceFile('song.mp3', 'audio-bytes');
    final missingFiles =
        await dispatcher(
          'com.example.music',
          permissions: const <String>{'library'},
        ).dispatch('library.item.import', <String, Object?>{
          'paths': <Object?>[file.path],
        });
    expect(missingFiles.ok, isFalse);
    expect(missingFiles.code, 'permission_missing');
  });

  test('导入 / 列表 / 读取 / 更新 / 删除本插件条目', () async {
    final plugin = dispatcher('com.example.music');
    final file = await writeSourceFile('song.mp3', 'audio-bytes');

    final imported = await plugin.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[file.path],
      },
    );
    expect(imported.ok, isTrue, reason: imported.message);
    expect(imported.state['added'], 1);
    final importedItems = (imported.state['items']! as List).cast<Map>();
    expect(importedItems, hasLength(1));
    final item = importedItems.single;
    expect(item['owned'], isTrue);
    expect(item['fileName'], 'song.mp3');
    expect(item['mediaKind'], 'audio');
    expect('${item['uri']}', startsWith(kLibraryUriPrefix));
    expect(item.containsKey('sourcePath'), isFalse);
    expect(item.containsKey('relativePath'), isFalse);
    final id = item['id']! as String;

    final status = await plugin.dispatch(
      'library.status',
      const <String, Object?>{},
    );
    expect(status.ok, isTrue);
    expect(status.state['itemCount'], 1);
    expect(status.state['totalItemCount'], 1);

    final listed = await plugin.dispatch(
      'library.items.list',
      <String, Object?>{'mediaKind': 'audio', 'query': 'song'},
    );
    expect(listed.ok, isTrue, reason: listed.message);
    expect(listed.state['total'], 1);
    expect(
      (listed.state['items']! as List).single as Map,
      containsPair('id', id),
    );

    final byUri = await plugin.dispatch('library.item.get', <String, Object?>{
      'uri': '$kLibraryUriPrefix$id',
    });
    expect(byUri.ok, isTrue, reason: byUri.message);
    expect((byUri.state['item']! as Map)['id'], id);

    final updated = await plugin.dispatch(
      'library.item.update',
      <String, Object?>{
        'id': id,
        'fileName': '新名字.mp3',
        'note': '轻音乐',
        'favorite': true,
      },
    );
    expect(updated.ok, isTrue, reason: updated.message);
    final updatedItem = updated.state['item']! as Map;
    expect(updatedItem['fileName'], '新名字.mp3');
    expect(updatedItem['note'], '轻音乐');
    expect(updatedItem['favorite'], isTrue);

    final noConfirm = await plugin.dispatch(
      'library.item.delete',
      <String, Object?>{'id': id},
    );
    expect(noConfirm.ok, isFalse);
    expect(noConfirm.code, 'confirmation_required');

    final deleted = await plugin.dispatch(
      'library.item.delete',
      <String, Object?>{'id': id, 'confirm': true},
    );
    expect(deleted.ok, isTrue, reason: deleted.message);
    expect(deleted.state['deleted'], isTrue);

    final afterList = await plugin.dispatch(
      'library.items.list',
      const <String, Object?>{},
    );
    expect(afterList.state['total'], 0);
  });

  test('插件之间按来源隔离，共享条目只读', () async {
    final pluginA = dispatcher('com.example.alpha');
    final pluginB = dispatcher(
      'com.example.beta',
      permissions: const <String>{'library', 'library.shared', 'files'},
    );
    final fileA = await writeSourceFile('a.mp3', 'alpha');
    final fileShared = await writeSourceFile('shared.mp3', 'shared');

    final importedA = await pluginA.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[fileA.path],
      },
    );
    expect(importedA.ok, isTrue, reason: importedA.message);
    final itemA = ((importedA.state['items']! as List).single as Map);
    final idA = itemA['id']! as String;

    final service = LibraryService.sharedFor(dataDir);
    final sharedResult = await service.importPaths(<String>[
      fileShared.path,
    ], sourceKind: 'file');
    final sharedId = sharedResult.items.single.id;

    final bOwn = await pluginB.dispatch(
      'library.items.list',
      const <String, Object?>{},
    );
    expect(bOwn.state['total'], 0);
    final bShared = await pluginB.dispatch(
      'library.items.list',
      <String, Object?>{'scope': 'shared'},
    );
    expect(bShared.state['total'], 1);
    final sharedJson = (bShared.state['items']! as List).single as Map;
    expect(sharedJson['id'], sharedId);
    expect(sharedJson['owned'], isFalse);
    final bAll = await pluginB.dispatch('library.items.list', <String, Object?>{
      'scope': 'all',
    });
    expect(bAll.state['total'], 1);

    final getOther = await pluginB.dispatch(
      'library.item.get',
      <String, Object?>{'id': idA},
    );
    expect(getOther.ok, isFalse);
    expect(getOther.code, 'not_found');

    final updateOther = await pluginB.dispatch(
      'library.item.update',
      <String, Object?>{'id': idA, 'note': '篡改'},
    );
    expect(updateOther.ok, isFalse);
    expect(updateOther.code, 'not_found');

    final deleteOther = await pluginB.dispatch(
      'library.item.delete',
      <String, Object?>{'id': idA, 'confirm': true},
    );
    expect(deleteOther.ok, isFalse);
    expect(deleteOther.code, 'not_found');

    final updateShared = await pluginB.dispatch(
      'library.item.update',
      <String, Object?>{'id': sharedId, 'note': '篡改共享'},
    );
    expect(updateShared.ok, isFalse);
    expect(updateShared.code, 'forbidden');

    final deleteShared = await pluginB.dispatch(
      'library.item.delete',
      <String, Object?>{'id': sharedId, 'confirm': true},
    );
    expect(deleteShared.ok, isFalse);
    expect(deleteShared.code, 'forbidden');

    final duplicateImport = await pluginB.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[fileShared.path],
      },
    );
    expect(duplicateImport.ok, isTrue, reason: duplicateImport.message);
    expect(duplicateImport.state['duplicates'], 1);
    final duplicateItem =
        ((duplicateImport.state['items']! as List).single as Map);
    expect(duplicateItem['owned'], isFalse);
  });

  test('被日记引用的条目拒绝删除', () async {
    final plugin = dispatcher('com.example.music');
    final file = await writeSourceFile('note.mp3', 'audio');
    final imported = await plugin.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[file.path],
      },
    );
    final id =
        ((imported.state['items']! as List).single as Map)['id']! as String;

    final diaryFile = File(
      p.join(dataDir.path, 'diary', '2026-12-26', 'content.md'),
    );
    await diaryFile.parent.create(recursive: true);
    await diaryFile.writeAsString('欢迎收听 [song](library://item/$id)\n');

    final blocked = await plugin.dispatch(
      'library.item.delete',
      <String, Object?>{'id': id, 'confirm': true},
    );
    expect(blocked.ok, isFalse);
    expect(blocked.code, 'item_referenced');
  });

  test('未声明 library.shared 时不能读取共享条目、文件夹与音频', () async {
    final pluginA = dispatcher('com.example.alpha');
    final pluginB = dispatcher('com.example.beta');
    final fileA = await writeSourceFile('owned.mp3', 'alpha');
    final imported = await pluginA.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[fileA.path],
      },
    );
    expect(imported.ok, isTrue, reason: imported.message);
    final service = LibraryService.sharedFor(dataDir);
    final sharedFile = await writeSourceFile('shared-only.mp3', 'shared');
    final sharedResult = await service.importPaths(<String>[
      sharedFile.path,
    ], sourceKind: 'file');
    final sharedId = sharedResult.items.single.id;
    await service.createGroup(name: '私密收藏');

    final sharedList = await pluginB.dispatch(
      'library.items.list',
      <String, Object?>{'scope': 'shared'},
    );
    expect(sharedList.ok, isFalse);
    expect(sharedList.code, 'permission_missing');

    final allList = await pluginB.dispatch(
      'library.items.list',
      <String, Object?>{'scope': 'all'},
    );
    expect(allList.ok, isFalse);
    expect(allList.code, 'permission_missing');

    final getShared = await pluginB.dispatch(
      'library.item.get',
      <String, Object?>{'id': sharedId},
    );
    expect(getShared.ok, isFalse);
    expect(getShared.code, 'permission_missing');

    final folders = await pluginB.dispatch(
      'library.folders.list',
      const <String, Object?>{},
    );
    expect(folders.ok, isFalse);
    expect(folders.code, 'permission_missing');

    final status = await pluginB.dispatch(
      'library.status',
      const <String, Object?>{},
    );
    expect(status.ok, isTrue);
    expect(status.state['totalItemCount'], 0);
  });

  test('文件夹只读列表与参数校验', () async {
    final plugin = dispatcher(
      'com.example.music',
      permissions: const <String>{'library', 'library.shared', 'files'},
    );
    final service = LibraryService.sharedFor(dataDir);
    await service.createGroup(name: '音乐收藏');

    final folders = await plugin.dispatch(
      'library.folders.list',
      const <String, Object?>{},
    );
    expect(folders.ok, isTrue, reason: folders.message);
    expect(folders.state['count'], 1);
    expect(((folders.state['folders']! as List).single as Map)['name'], '音乐收藏');

    final badBucket = await plugin.dispatch(
      'library.items.list',
      <String, Object?>{'bucket': 'music'},
    );
    expect(badBucket.ok, isFalse);
    expect(badBucket.code, 'bad_params');

    final badScope = await plugin.dispatch(
      'library.items.list',
      <String, Object?>{'scope': 'other'},
    );
    expect(badScope.ok, isFalse);
    expect(badScope.code, 'bad_params');

    final badLimit = await plugin.dispatch(
      'library.items.list',
      <String, Object?>{'limit': 500},
    );
    expect(badLimit.ok, isFalse);
    expect(badLimit.code, 'bad_params');

    final emptyImport = await plugin.dispatch(
      'library.item.import',
      <String, Object?>{'paths': <Object?>[]},
    );
    expect(emptyImport.ok, isFalse);
    expect(emptyImport.code, 'bad_params');

    final badFileName = await plugin.dispatch(
      'library.item.update',
      <String, Object?>{'id': 'missing', 'fileName': 'a/b.mp3'},
    );
    expect(badFileName.ok, isFalse);
    expect(badFileName.code, 'not_found');
  });

  test('读取音频标签与同名 .lrc 歌词，其他插件条目不可见', () async {
    final plugin = dispatcher('com.example.music');
    final file = await writeSourceFile('meta.mp3', 'audio-bytes');
    await File(p.join(file.parent.path, 'meta.lrc'))
        .writeAsString('[00:01.00]第一行\n[00:03.50]第二行\n');
    final imported = await plugin.dispatch(
      'library.item.import',
      <String, Object?>{
        'paths': <Object?>[file.path],
      },
    );
    final id =
        ((imported.state['items']! as List).single as Map)['id']! as String;

    final result = await plugin.dispatch(
      'library.item.metadata',
      <String, Object?>{'uri': '$kLibraryUriPrefix$id'},
    );
    expect(result.ok, isTrue, reason: result.message);
    final metadata = result.state['metadata']! as Map;
    expect(metadata['title'], 'meta');
    expect(metadata['artist'], '');
    expect(result.state['lyricSource'], 'sidecar');
    final lyrics = (result.state['lyrics']! as List).cast<Map>();
    expect(lyrics, hasLength(2));
    expect(lyrics[0]['timeMs'], 1000);
    expect(lyrics[0]['text'], '第一行');
    expect(lyrics[1]['timeMs'], 3500);
    expect(lyrics[1]['text'], '第二行');

    final other = await dispatcher('com.example.other')
        .dispatch('library.item.metadata', <String, Object?>{'id': id});
    expect(other.ok, isFalse);
    expect(other.code, 'not_found');
  });

  test('library.item.resolve 按路径换算条目引用，不暴露路径且隔离其他插件条目', () async {
    final file = await writeSourceFile('resolve.mp3', 'resolve-audio');
    final library = LibraryService.sharedFor(dataDir);
    final result = await library.importPaths(<String>[
      file.path,
    ], sourceKind: libraryPluginSourceKind('com.dobuilder.music'));
    final uri = '$kLibraryUriPrefix${result.items.single.id}';

    final resolved = await dispatcher('com.dobuilder.music')
        .dispatch('library.item.resolve', <String, Object?>{
          'paths': <String>[file.path, p.join(tempDir.path, 'missing.mp3')],
        });
    expect(resolved.ok, isTrue, reason: resolved.message);
    final entries = (resolved.state['entries']! as List).cast<Map>();
    expect(entries, hasLength(2));
    expect(entries[0]['path'], file.path);
    final item = entries[0]['item'] as Map;
    expect(item['uri'], uri);
    expect(item.containsKey('sourcePath'), isFalse);
    expect(item.containsKey('filePath'), isFalse);
    expect(entries[1]['item'], isNull);

    final other = await dispatcher('com.example.other')
        .dispatch('library.item.resolve', <String, Object?>{
          'paths': <String>[file.path],
        });
    expect(other.ok, isTrue, reason: other.message);
    expect(((other.state['entries']! as List).single as Map)['item'], isNull);
  });
}
