import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/trace_cleaner_service.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/plugin_source.dart';

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  late Directory tempDirectory;
  late Map<String, String> environment;
  late PluginCleanupSpec spec;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_traces_');
    final home = Directory(p.join(tempDirectory.path, 'home'));
    final appData = Directory(p.join(tempDirectory.path, 'appdata'));
    final localAppData = Directory(p.join(tempDirectory.path, 'localappdata'));
    final temp = Directory(p.join(tempDirectory.path, 'temp'));
    for (final directory in [home, appData, localAppData, temp]) {
      await directory.create(recursive: true);
    }
    environment = {
      'USERPROFILE': home.path,
      'APPDATA': appData.path,
      'LOCALAPPDATA': localAppData.path,
      'TEMP': temp.path,
    };
    final parsed = parsePluginCleanupSpec(
      jsonDecode(
        File('$pluginSourceRoot/com.dobuilder.opencode/cleanup.json')
            .readAsStringSync(),
      ),
    );
    expect(parsed.hasErrors, isFalse, reason: parsed.issues.join('\n'));
    spec = parsed.value!;
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('marks user data and program installs as different levels', () async {
    final dataDirectory = Directory(
      p.join(environment['USERPROFILE']!, '.config', 'opencode'),
    );
    await dataDirectory.create(recursive: true);
    await File(p.join(dataDirectory.path, 'opencode.json')).writeAsString('{}');

    final installDirectory = Directory(
      p.join(environment['LOCALAPPDATA']!, 'Programs', '@opencodedesktop'),
    );
    await installDirectory.create(recursive: true);
    await File(p.join(installDirectory.path, 'OpenCode.exe'))
        .writeAsString('bin');

    final result = TraceCleanerService.scan(spec, environment: environment);
    final locations = (result['locations'] as List)
        .cast<Map<String, Object?>>();

    final data = locations.firstWhere(
      (location) => location['path'] == dataDirectory.path,
    );
    final program = locations.firstWhere(
      (location) => location['path'] == installDirectory.path,
    );
    expect(data['level'], PluginCleanupLevel.data.wire);
    expect(program['level'], PluginCleanupLevel.program.wire);

    final dataResult = TraceCleanerService.clean(spec, [
      dataDirectory.path,
    ], environment: environment);
    expect(dataResult['removed'], 1);
    expect(dataDirectory.existsSync(), isFalse);
    expect(installDirectory.existsSync(), isTrue);

    final programResult = TraceCleanerService.clean(spec, [
      installDirectory.path,
    ], environment: environment);
    expect(programResult['removed'], 1);
    expect(installDirectory.existsSync(), isFalse);
  });

  test('scans and cleans custom data directories', () async {
    final custom = Directory(p.join(tempDirectory.path, 'custom-opencode'));
    await custom.create(recursive: true);
    await File(p.join(custom.path, 'state.json')).writeAsString('{}');

    final result = TraceCleanerService.scan(
      spec,
      environment: environment,
      customPaths: [custom.path],
    );
    final locations = (result['locations'] as List)
        .cast<Map<String, Object?>>();
    final normalized = p.normalize(p.absolute(custom.path));
    final location = locations.firstWhere((item) => item['path'] == normalized);

    expect(location['exists'], isTrue);
    expect(location['level'], PluginCleanupLevel.data.wire);
    expect(location['group'], '自定义目录');

    final cleanResult = TraceCleanerService.clean(
      spec,
      [normalized],
      environment: environment,
      customPaths: [custom.path],
    );
    expect(cleanResult['removed'], 1);
    expect(custom.existsSync(), isFalse);
  });

  test('expands prefix child targets from the plugin cleanup rules', () async {
    final npmRoot = Directory(
      p.join(environment['APPDATA']!, 'npm', 'node_modules'),
    );
    final tempInstall = Directory(p.join(npmRoot.path, '.opencode-ai-abc123'));
    await tempInstall.create(recursive: true);
    await File(p.join(tempInstall.path, 'package.json')).writeAsString('{}');

    final result = TraceCleanerService.scan(spec, environment: environment);
    final locations = (result['locations'] as List)
        .cast<Map<String, Object?>>();
    final child = locations.firstWhere(
      (item) => item['path'] == tempInstall.path,
    );
    expect(child['label'], 'npm 临时安装目录');
    expect(child['level'], PluginCleanupLevel.program.wire);
    expect(child['exists'], isTrue);

    final cleanResult = TraceCleanerService.clean(spec, [
      tempInstall.path,
    ], environment: environment);
    expect(cleanResult['removed'], 1);
    expect(tempInstall.existsSync(), isFalse);
  });

  test(
    'rules come from the plugin package and provide a reinstall command',
    () {
      expect(spec.appId, 'opencode');
      expect(spec.reinstallCommand.trim(), isNotEmpty);
      expect(spec.targets, isNotEmpty);
      expect(
        spec.targets.any(
          (target) => target.level == PluginCleanupLevel.program,
        ),
        isTrue,
      );
    },
  );

  test('runs reinstall commands line by line', () async {
    final result = await TraceCleanerService.runReinstallCommand(
      '# 注释行会被忽略\r\n'
      '\r\n'
      'echo first\r\n'
      'echo second',
      timeout: const Duration(seconds: 20),
    );

    expect(result['success'], isTrue);
    expect(result['commands'], ['echo first', 'echo second']);
    final results = (result['results'] as List).cast<Map<String, Object?>>();
    expect(results, hasLength(2));
    expect(results.first['stdout'], contains('first'));
    expect(results.last['stdout'], contains('second'));
  }, skip: !Platform.isWindows);

  test('stops when a reinstall command fails', () async {
    final result = await TraceCleanerService.runReinstallCommand(
      'exit /b 7\r\necho should-not-run',
      timeout: const Duration(seconds: 20),
    );

    expect(result['success'], isFalse);
    expect(result['error'], '命令退出码 7');
    final results = (result['results'] as List).cast<Map<String, Object?>>();
    expect(results, hasLength(1));
    expect(results.first['exitCode'], 7);
  }, skip: !Platform.isWindows);

  test('rejects an empty reinstall command', () async {
    final result = await TraceCleanerService.runReinstallCommand(
      '  \r\n# only comment',
    );

    expect(result['success'], isFalse);
    expect(result['error'], '重装命令为空');
  });

  test('parses matching process ids from tasklist output', () {
    const output =
        '"widget.exe","1234","Console","1","10,000 K"\r\n'
        '"explorer.exe","4321","Console","1","20,000 K"\r\n'
        '"OpenCode.EXE","5678","Console","1","30,000 K"\r\n';

    expect(
      TraceCleanerService.parseTasklistProcessIds(output, [
        'widget.exe',
        'opencode.exe',
      ]),
      [1234, 5678],
    );
    expect(
      TraceCleanerService.parseTasklistProcessIds(output, ['code']),
      isEmpty,
    );
  });

  test('rejects system or parent directories as custom paths', () {
    expect(
      TraceCleanerService.isSafeCustomPath(
        environment['USERPROFILE']!,
        environment: environment,
      ),
      isFalse,
    );
    expect(
      TraceCleanerService.isSafeCustomPath(
        tempDirectory.path,
        environment: environment,
      ),
      isFalse,
    );
    expect(
      TraceCleanerService.isSafeCustomPath(
        p.rootPrefix(tempDirectory.path),
        environment: environment,
      ),
      isFalse,
    );
    expect(TraceCleanerService.isSafeCustomPath('relative-path'), isFalse);
    expect(
      TraceCleanerService.isSafeCustomPath(
        p.join(environment['USERPROFILE']!, 'opencode-data'),
        environment: environment,
      ),
      isTrue,
    );

    final result = TraceCleanerService.scan(
      spec,
      environment: environment,
      customPaths: [tempDirectory.path],
    );
    final locations = (result['locations'] as List)
        .cast<Map<String, Object?>>();
    expect(
      locations.any((location) => location['path'] == tempDirectory.path),
      isFalse,
    );
  });
}
