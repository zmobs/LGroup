import 'dart:io';

import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/services/file_open_registry.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  FileOpenHandler defaultHandler(String path) =>
      FileOpenRegistry.defaultHandlerForPath(path);

  test('文本由内置文本实现器处理，并优先于资料库的文档分类', () {
    for (final path in <String>[
      'notes.md',
      'data.csv',
      'config.json',
      'scripts/run.ps1',
      'README',
      'Makefile',
      r'C:\work\notes.txt',
    ]) {
      expect(
        FileOpenRegistry.kindForPath(path),
        FileOpenKind.text,
        reason: path,
      );
      final handlers = FileOpenRegistry.handlersForPath(path);
      expect(handlers.first.id, textFileOpenerId, reason: path);
      expect(handlers.first.origin, FileOpenOrigin.builtIn, reason: path);
      expect(handlers.last.id, systemFileOpenerId, reason: path);
    }
  });

  test('Flutter 可渲染的图片由内置图片实现器处理', () {
    for (final path in <String>['photo.png', 'a.jpeg', 'b.webp', 'c.gif']) {
      expect(
        FileOpenRegistry.kindForPath(path),
        FileOpenKind.image,
        reason: path,
      );
      final handlers = FileOpenRegistry.handlersForPath(path);
      expect(handlers.first.id, imageFileOpenerId, reason: path);
      expect(handlers.last.id, systemFileOpenerId, reason: path);
    }
  });

  test('仅资料库认识的图片（heic）没有内置实现器，默认走系统实现器', () {
    expect(FileOpenRegistry.kindForPath('IMG_0001.HEIC'), FileOpenKind.image);
    final handlers = FileOpenRegistry.handlersForPath('IMG_0001.HEIC');
    expect(handlers.first.id, systemFileOpenerId);
    expect(handlers.first.origin, FileOpenOrigin.system);
  });

  test('音频等不再由宿主内置打开，统一交给系统默认或已注册插件', () {
    for (final path in <String>['song.mp3', 'song.flac']) {
      expect(
        FileOpenRegistry.kindForPath(path),
        FileOpenKind.audio,
        reason: path,
      );
      expect(defaultHandler(path).id, systemFileOpenerId, reason: path);
    }
    expect(defaultHandler('song.ncm').id, systemFileOpenerId);
    expect(FileOpenRegistry.openersForPath('song.mp3'), isEmpty);
  });

  test('视频、文档、压缩包、数据库与未知文件默认交系统程序', () {
    final expectations = <String, FileOpenKind>{
      'movie.mp4': FileOpenKind.video,
      'doc.pdf': FileOpenKind.document,
      'sheet.xlsx': FileOpenKind.document,
      'pack.zip': FileOpenKind.archive,
      'app.db': FileOpenKind.database,
      'app.sqlite3': FileOpenKind.database,
      'unknown.bin': FileOpenKind.binary,
      'no-extension': FileOpenKind.binary,
    };
    for (final entry in expectations.entries) {
      expect(
        FileOpenRegistry.kindForPath(entry.key),
        entry.value,
        reason: entry.key,
      );
      expect(
        defaultHandler(entry.key).id,
        systemFileOpenerId,
        reason: entry.key,
      );
    }
  });

  test('判定不区分大小写', () {
    expect(defaultHandler('A.TXT').id, textFileOpenerId);
    expect(defaultHandler('A.PNG').id, imageFileOpenerId);
    expect(FileOpenRegistry.kindForPath('A.MP4'), FileOpenKind.video);
  });

  test('支持类型表只列内置实现器，交给系统或插件的格式不进入表格', () {
    final capabilities = FileOpenRegistry.readCapabilities();
    expect(
      capabilities.map((row) => row.capability).toList(),
      FileReadCapability.values,
    );

    final seen = <String>{};
    for (final row in capabilities) {
      expect(row.extensions, isNotEmpty, reason: '${row.label} 不应为空');
      for (final extension in row.extensions) {
        expect(seen.add(extension), isTrue, reason: '后缀 $extension 重复出现在多行');
      }
      final path = 'probe.${row.extensions.first}';
      expect(
        defaultHandler(path).id,
        row.capability.handlerId,
        reason: row.label,
      );
      expect(FileOpenRegistry.kindForPath(path), row.kind, reason: row.label);
      expect(row.actionLabel, row.capability.actionLabel, reason: row.label);
    }

    for (final systemOnly in <String>[
      'mp3',
      'mp4',
      'pdf',
      'zip',
      'heic',
      'db',
    ]) {
      expect(seen, isNot(contains(systemOnly)), reason: '系统打开的格式不应展示');
    }
  });

  test('插件 manifest 声明的 fileOpeners 注册为候选实现器并随安装态注销', () {
    final parsed = parsePluginManifest(<String, Object?>{
      'schemaVersion': 1,
      'apiVersion': 1,
      'id': 'com.example.music',
      'name': '示例音乐',
      'version': '1.0.0',
      'kind': 'ui',
      'render': 'script',
      'runtime': <String, Object?>{'entry': 'main.js'},
      'uses': <String>[],
      'actions': <String>['open_file'],
      'fileOpeners': <Object?>[
        <String, Object?>{
          'id': 'music',
          'label': '音乐播放器',
          'extensions': <String>['mp3', 'FLAC'],
          'action': 'open_file',
        },
      ],
    });
    expect(parsed.issues.where((issue) => issue.isError), isEmpty);
    final manifest = parsed.value!;
    expect(manifest.fileOpeners, hasLength(1));
    expect(manifest.fileOpeners.single.extensions, <String>['mp3', 'flac']);

    final entry = PluginHostEntry(
      manifest: manifest,
      source: PluginEntrySource.installed,
      assets: PluginPackageAssets.directory(Directory('/tmp/example-music')),
      scriptSource: '// noop',
    );
    FileOpenRegistry.syncPluginOpeners(<PluginHostEntry>[entry]);
    final openers = FileOpenRegistry.openersForPath('C:\\music\\song.FLAC');
    expect(openers, hasLength(1));
    expect(openers.single.pluginId, 'com.example.music');
    expect(openers.single.action, 'open_file');
    expect(openers.single.displayLabel, '示例音乐 · 音乐播放器');
    expect(FileOpenRegistry.openersForPath('notes.md'), isEmpty);

    // 插件实现器排在系统实现器之前，但仍在内置实现器之后。
    final handlers = FileOpenRegistry.handlersForPath('C:\\music\\song.FLAC');
    expect(handlers.map((handler) => handler.origin).toList(), <FileOpenOrigin>[
      FileOpenOrigin.plugin,
      FileOpenOrigin.system,
    ]);
    expect(handlers.first.id, 'plugin:com.example.music:music');

    final disabled = PluginHostEntry(
      manifest: manifest,
      source: PluginEntrySource.installed,
      assets: PluginPackageAssets.directory(Directory('/tmp/example-music')),
      scriptSource: '// noop',
      enabled: false,
    );
    FileOpenRegistry.syncPluginOpeners(<PluginHostEntry>[disabled]);
    expect(FileOpenRegistry.openersForPath('song.mp3'), isEmpty);
    expect(
      FileOpenRegistry.handlersForPath('song.mp3').map((h) => h.id),
      <String>[systemFileOpenerId],
    );

    FileOpenRegistry.syncPluginOpeners(const <PluginHostEntry>[]);
    expect(FileOpenRegistry.pluginOpeners, isEmpty);
  });

  test('增删后缀会同时更新表格与打开判定', () async {
    final directory = Directory.systemTemp.createTempSync('lgroup-file-read');
    final config = AppConfig(rootDirectory: directory);
    try {
      for (final capability in FileReadCapability.values) {
        final extension = switch (capability) {
          FileReadCapability.text => 'mytxt',
          FileReadCapability.image => 'myimg',
        };
        List<String> extensions() => FileOpenRegistry.readCapabilities()
            .singleWhere((row) => row.capability == capability)
            .extensions;

        expect(extensions(), isNot(contains(extension)));
        final error = await FileOpenRegistry.addExtension(
          capability,
          '.${extension.toUpperCase()}',
          config: config,
        );
        expect(error, isNull);
        expect(extensions(), contains(extension));
        final path = 'probe.$extension';
        expect(FileOpenRegistry.kindForPath(path), capability.kind);
        expect(defaultHandler(path).id, capability.handlerId);

        await FileOpenRegistry.removeExtension(
          capability,
          extension,
          config: config,
        );
        expect(extensions(), isNot(contains(extension)));
        expect(defaultHandler('probe.$extension').id, systemFileOpenerId);
      }
    } finally {
      directory.deleteSync(recursive: true);
    }
  });
}
