import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_install_watch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_watch_');
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  Future<void> write(String relative, String text) async {
    final file = File(p.join(dataDirectory.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(text);
  }

  test('installed.json 变化只触发插件回调，重复检查不重复触发', () async {
    var plugins = 0;
    var apps = 0;
    final watch = LocalManageWatch(
      dataDirectory: dataDirectory,
      onPluginsChanged: () => plugins++,
      onAppsConfigChanged: () => apps++,
    );
    watch.start();
    watch.stop();

    await watch.checkNow();
    expect(plugins, 0);
    expect(apps, 0);

    await write('plugins/installed.json', '{"schemaVersion":1,"plugins":{}}');
    await watch.checkNow();
    expect(plugins, 1);
    expect(apps, 0);

    await watch.checkNow();
    expect(plugins, 1);

    await File(p.join(dataDirectory.path, 'plugins', 'installed.json'))
        .delete();
    await watch.checkNow();
    expect(plugins, 2);
  });

  test('apps/config.json 变化走独立的回调', () async {
    var plugins = 0;
    var apps = 0;
    final watch = LocalManageWatch(
      dataDirectory: dataDirectory,
      onPluginsChanged: () => plugins++,
      onAppsConfigChanged: () => apps++,
    );
    watch.start();
    watch.stop();

    await write('apps/config.json', '{"demo":{"installer":"a.exe"}}');
    await watch.checkNow();
    expect(apps, 1);
    expect(plugins, 0);
  });
}
