import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:lgroup_app_kit/data/project_capabilities_manifest.dart';
import 'package:lgroup_app_kit/models/project_capability.dart';

Future<Directory> _tempProject() async {
  return Directory.systemTemp.createTemp('dobuilder_runner_manifest_');
}

Future<void> _writeManifest(Directory root, Object json) async {
  final file = File(ProjectCapabilitiesManifest.pathFor(root.path));
  await file.parent.create(recursive: true);
  await file.writeAsString(jsonEncode(json));
}

/// v3 清单：`lifecycle` 是必需容器，能力写在 `capabilities[]`。
Object _v3(List<Object?> capabilities) => {
  'version': 3,
  'lifecycle': <String, Object?>{},
  'capabilities': capabilities,
};

void main() {
  late Directory root;

  setUp(() async {
    root = await _tempProject();
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('serve 用内置运行器时不需要脚本', () async {
    await _writeManifest(
      root,
      _v3([
        {
          'id': 'dev_web',
          'kind': 'serve',
          'runner': 'flutter-web',
          'workingDirectory': 'ui/admin',
          'port': 8123,
          'url': 'http://127.0.0.1:8123',
          'healthUrl': '/healthz',
        },
      ]),
    );
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final item = capabilities.items.single;
    expect(item.kind, CapabilityKind.run);
    expect(item.mode, RunMode.server);
    expect(item.isLongRunning, isTrue);
    expect(item.runnerId, 'flutter-web');
    expect(item.workingDirectory, 'ui/admin');
    expect(item.port, 8123);
    expect(item.healthUrl, '/healthz');
    expect(item.usesRunner, isTrue);
    expect(item.requiresScript, isFalse);
    expect(item.isValid, isTrue);
  });

  test('port 写 auto 或留空都按自动分配', () async {
    await _writeManifest(
      root,
      _v3([
        {'id': 'a', 'kind': 'serve', 'runner': 'go', 'port': 'auto'},
        {
          'id': 'b',
          'kind': 'serve',
          'runner': 'java',
          'artifacts': ['x.jar'],
        },
      ]),
    );
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items, hasLength(2));
    expect(capabilities.items.every((item) => item.port == null), isTrue);
  });

  test('非法端口回落到自动分配', () async {
    await _writeManifest(
      root,
      _v3([
        {'id': 'a', 'kind': 'serve', 'runner': 'go', 'port': '八零八零'},
      ]),
    );
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items.single.port, isNull);
  });

  test('未知运行器让能力失效（不会静默当成脚本能力）', () async {
    await _writeManifest(
      root,
      _v3([
        {'id': 'a', 'kind': 'serve', 'runner': 'nexus'},
      ]),
    );
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items, isEmpty);
  });

  test('runner 与 script 同时配置时按运行器执行', () async {
    await _writeManifest(
      root,
      _v3([
        {
          'id': 'a',
          'kind': 'serve',
          'runner': 'go',
          'script': {'path': '.dobuilder/serve.dart'},
        },
      ]),
    );
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final item = capabilities.items.single;
    expect(item.usesRunner, isTrue);
    expect(item.requiresScript, isFalse);
  });

  test('run 运行器要有产物或构建环境才算有效', () async {
    await _writeManifest(
      root,
      _v3([
        {
          'id': 'app',
          'kind': 'run',
          'runner': 'flutter-windows',
          'artifacts': ['build/windows/x64/runner/Release/*.exe'],
        },
        {'id': 'bare', 'kind': 'run', 'runner': 'flutter-windows'},
      ]),
    );
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items.map((item) => item.id), ['app']);
    expect(capabilities.items.single.usesRunner, isTrue);
  });

  test('旧清单（无 runner 字段）解析行为不变', () async {
    await _writeManifest(root, [
      {
        'id': 'serve',
        'kind': 'serve',
        'script': {'path': '.dobuilder/serve.dart'},
        'url': 'http://127.0.0.1:8080',
      },
    ]);
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final item = capabilities.items.single;
    expect(item.kind, CapabilityKind.run);
    expect(item.mode, RunMode.server);
    expect(item.usesRunner, isFalse);
    expect(item.requiresScript, isTrue);
    expect(item.isValid, isTrue);
  });

  test('run + mode=server 从源码起开发服务器，无需产物', () async {
    await _writeManifest(
      root,
      _v3([
        {
          'id': 'dev_web',
          'kind': 'run',
          'mode': 'server',
          'label': '运行调试版 (Web)',
          'runner': 'flutter-web',
          'port': 'auto',
        },
      ]),
    );
    final item = (await ProjectCapabilitiesManifest.read(root.path))
        .items
        .single;
    expect(item.kind, CapabilityKind.run);
    expect(item.mode, RunMode.server);
    expect(item.isLongRunning, isTrue);
    expect(item.opensArtifact, isFalse);
    expect(item.isValid, isTrue);
    // 写回清单仍是 run + mode，不再出现 serve。
    final json = item.toJson();
    expect(json['kind'], 'run');
    expect(json['mode'], 'server');
  });

  test('端口取值解析：整数、数字串、auto、空、负数', () {
    expect(ProjectCapability.parseRunnerPort(8080), 8080);
    expect(ProjectCapability.parseRunnerPort('8080'), 8080);
    expect(ProjectCapability.parseRunnerPort('auto'), isNull);
    expect(ProjectCapability.parseRunnerPort(null), isNull);
    expect(ProjectCapability.parseRunnerPort(-1), isNull);
  });
}
