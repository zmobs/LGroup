import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/data/project_memory_store.dart';
import 'package:lgroup_app_kit/models/project_capability.dart';
import 'package:lgroup_app_kit/models/project_memory.dart';
import 'package:lgroup_app_kit/models/project_record.dart';
import 'package:lgroup_app_kit/services/memory/project_memory_compiler.dart';
import 'package:lgroup_app_kit/services/memory/project_memory_deriver.dart';

ProjectMemoryEntry _entry({
  String id = 'a',
  String text = '默认 release',
  DateTime? updatedAt,
  String deviceId = 'dev_a',
  bool deleted = false,
  ProjectMemorySource source = ProjectMemorySource.explicit,
}) {
  final at = updatedAt ?? DateTime(2026, 1, 1);
  return ProjectMemoryEntry(
    id: id,
    text: text,
    kind: ProjectMemoryKind.preference,
    source: source,
    deviceId: deviceId,
    platform: 'windows',
    updatedAt: at,
    createdAt: at,
    deleted: deleted,
  );
}

void main() {
  test('条目级 LWW：新的胜、旧的不覆盖、同时间按 deviceId', () {
    final old = _entry(id: 'a', text: '旧', updatedAt: DateTime(2026, 1, 1));
    final fresh = _entry(id: 'a', text: '新', updatedAt: DateTime(2026, 1, 2));
    final merged = ProjectMemoryDoc.merge(
      <ProjectMemoryEntry>[fresh],
      <ProjectMemoryEntry>[old],
    );
    expect(merged.single.text, '新');

    final left = _entry(deviceId: 'dev_a', updatedAt: DateTime(2026, 1, 2));
    final right = _entry(deviceId: 'dev_b', updatedAt: DateTime(2026, 1, 2));
    final tie = ProjectMemoryDoc.merge(
      <ProjectMemoryEntry>[left],
      <ProjectMemoryEntry>[right],
    );
    expect(tie.single.deviceId, 'dev_b');
  });

  test('墓碑在有效期内仍在文档里，但 visible 不展示', () {
    final doc = ProjectMemoryDoc(
      projectId: 'pj_x',
      entries: <ProjectMemoryEntry>[
        _entry(id: 'keep'),
        _entry(id: 'gone', deleted: true, updatedAt: DateTime.now()),
      ],
    );
    expect(doc.visible.map((entry) => entry.id), <String>['keep']);
    expect(doc.byId('gone')?.deleted, isTrue);
  });

  test('规则派生：默认构建环境、成功基线、运行入口，id 稳定', () {
    final capabilities = ProjectCapabilities(
      <ProjectCapability>[
        const ProjectCapability(
          id: 'run_app',
          kind: CapabilityKind.run,
          label: '运行 App',
        ),
      ],
      build: const BuildLifecycle(
        defaultEnvironment: 'release',
        environments: <String, BuildEnvironment>{
          'release': BuildEnvironment(name: 'release', label: '发布'),
        },
      ),
    );
    final record = ProjectRecord(
      path: 'C:/demo',
      name: 'demo',
      lastOpenedAt: DateTime(2026, 1, 1),
      capabilityStates: <String, CapabilityState>{
        'build.release': const CapabilityState(
          completedAt: 1767225600000,
          version: 2,
        ),
      },
    );
    final derived = const ProjectMemoryDeriver().derive(
      capabilities: capabilities,
      record: record,
      platform: 'windows',
      now: DateTime(2026, 1, 2),
    );
    final ids = derived.map((entry) => entry.id).toSet();
    expect(ids, contains('d_build_default_windows'));
    expect(ids, contains('d_build_release_windows'));
    expect(ids, contains('d_run_run_app_windows'));
    expect(
      derived.every((entry) => entry.source == ProjectMemorySource.derived),
      isTrue,
    );
  });

  test('Store：同文本去重、删除写墓碑、派生条目整体替换', () async {
    final root = await Directory.systemTemp.createTemp('project_memory_test');
    addTearDown(() => root.delete(recursive: true));
    final store = ProjectMemoryStore(rootDirectory: root);

    await store.remember('pj_1', text: '默认用 release 构建');
    await store.remember('pj_1', text: '默认用  release 构建');
    var doc = await store.load('pj_1');
    expect(doc.visible.length, 1);

    final id = doc.visible.single.id;
    await store.forget('pj_1', id);
    doc = await store.load('pj_1');
    expect(doc.visible, isEmpty);

    final base = DateTime(2026, 1, 1);
    await store.replaceDerived('pj_1', <ProjectMemoryEntry>[
      _entry(id: 'd_a', source: ProjectMemorySource.derived, updatedAt: base),
      _entry(id: 'd_b', source: ProjectMemorySource.derived, updatedAt: base),
    ]);
    await store.replaceDerived('pj_1', <ProjectMemoryEntry>[
      _entry(id: 'd_a', source: ProjectMemorySource.derived, updatedAt: base),
    ]);
    doc = await store.load('pj_1');
    final visibleIds = doc.visible.map((entry) => entry.id).toSet();
    expect(visibleIds, contains('d_a'));
    expect(doc.byId('d_b')?.deleted, isTrue);
  });

  test('编译器：按平台过滤、预算裁剪、无记忆不注入', () async {
    final root = await Directory.systemTemp.createTemp(
      'project_memory_compile',
    );
    addTearDown(() => root.delete(recursive: true));
    final store = ProjectMemoryStore(rootDirectory: root);
    await store.remember(
      'pj_3',
      text: 'Windows 上先 build 再 run',
      platform: 'windows',
    );
    await store.remember('pj_3', text: 'macOS 上用 make', platform: 'macos');

    final windows = await ProjectMemoryCompiler(
      store,
      platform: 'windows',
    ).compile(projectId: 'pj_3');
    expect(windows, contains('Windows 上先 build 再 run'));
    expect(windows, isNot(contains('macOS 上用 make')));

    expect(
      await ProjectMemoryCompiler(store).compile(projectId: 'pj_missing'),
      isEmpty,
    );
    expect(
      await ProjectMemoryCompiler(store)
          .compile(projectId: 'pj_3', tokenBudget: 1),
      isEmpty,
    );
  });

  test('Store：服务端文档合并保留本地更新与 revision', () async {
    final root = await Directory.systemTemp.createTemp('project_memory_sync');
    addTearDown(() => root.delete(recursive: true));
    final store = ProjectMemoryStore(rootDirectory: root);

    await store.remember('pj_2', text: '本地较新');
    final local = await store.load('pj_2');
    final remote = ProjectMemoryDoc(
      projectId: 'pj_2',
      revision: 7,
      entries: <ProjectMemoryEntry>[
        _entry(id: 'remote_old', text: '云端较旧', updatedAt: DateTime(2025, 1, 1)),
      ],
    );
    final merged = await store.applyRemote('pj_2', remote);
    expect(merged.revision, 7);
    final ids = merged.visible.map((entry) => entry.id).toSet();
    expect(ids, contains(local.visible.single.id));
    expect(ids, contains('remote_old'));
  });
}
