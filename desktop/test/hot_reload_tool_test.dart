import 'dart:io';

import 'package:dobuilder_app_kit/services/hot_reload_tool.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('do_builder_hot_reload_');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  Future<String> writeFile(List<String> segments) async {
    final file = File(p.joinAll([root.path, ...segments]));
    await file.parent.create(recursive: true);
    await file.writeAsString('x');
    return file.path;
  }

  test('finds the session script above the packaged artifact', () async {
    final script = await writeFile([
      'ui',
      'geo-client',
      'tool',
      'attach_packaged.ps1',
    ]);
    final exe = await writeFile([
      'dist',
      'debug',
      'admin',
      'geo-client-admin-debug-1.0.0+1-20261114-1030-abc',
      'geo_client_admin.exe',
    ]);

    expect(HotReloadTool.findScript(exe), script);
    expect(HotReloadTool.supports(exe), isTrue);
  });

  test('ignores artifacts that are not executables', () async {
    await writeFile(['ui', 'geo-client', 'tool', 'attach_packaged.ps1']);
    final zip = await writeFile([
      'dist',
      'debug',
      'admin',
      'geo-client-admin-debug-1.0.0+1-20261114-1030-abc.zip',
    ]);

    expect(HotReloadTool.findScript(zip), isNotNull);
    expect(HotReloadTool.supports(zip), isFalse);
    expect(HotReloadTool.supports(null), isFalse);
    expect(HotReloadTool.supports(''), isFalse);
  });

  test(
    'reports no support when the client repo is not above the artifact',
    () async {
      final exe = await writeFile([
        'somewhere',
        'else',
        'geo_client_admin.exe',
      ]);

      expect(HotReloadTool.findScript(exe), isNull);
      expect(HotReloadTool.supports(exe), isFalse);
    },
  );

  test('describe keeps stdout, stderr and the exit code', () {
    final text = HotReloadTool.describe(
      ProcessResult(1, 5, 'out line', 'err line'),
      action: '热重载',
    );

    expect(text, contains('热重载'));
    expect(text, contains('退出码 5'));
    expect(text, contains('out line'));
    expect(text, contains('err line'));
  });
}
