import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:path/path.dart' as p;

/// 测试用目录：直接读仓库里的离线快照，避免在测试里再抄一份应用数据。
List<AppDefinition> loadSnapshotDefinitions() {
  final candidates = <String>[
    // 应用目录快照在 LGroup/desktop/assets（桌面端打包资源）。
    p.join(
      Directory.current.path,
      '..',
      '..',
      'desktop',
      'assets',
      'apps',
      'snapshot.json',
    ),
    p.join(
      Directory.current.path,
      '..',
      '..',
      'assets',
      'apps',
      'snapshot.json',
    ),
    p.join(Directory.current.path, 'assets', 'apps', 'snapshot.json'),
    // worker 仓没有 desktop/assets，内置应用快照由 tool/sync_apps.sh 从同一份
    // snapshot.json 生成在 agent/lib/src/builtin_app_snapshot.g.dart。
    p.join(
      Directory.current.path,
      '..',
      '..',
      'agent',
      'lib',
      'src',
      'builtin_app_snapshot.g.dart',
    ),
  ];
  for (final path in candidates) {
    final file = File(p.normalize(path));
    if (!file.existsSync()) {
      continue;
    }
    final raw = file.readAsStringSync();
    final snapshotText = path.endsWith('.g.dart')
        ? RegExp(r"r'''([\s\S]*?)'''").firstMatch(raw)?.group(1)
        : raw;
    if (snapshotText == null) {
      continue;
    }
    final decoded = jsonDecode(snapshotText);
    final apps = decoded is Map ? decoded['apps'] : decoded;
    if (apps is! List) {
      return const <AppDefinition>[];
    }
    return <AppDefinition>[
      for (final item in apps)
        if (AppDefinition.tryParse(item) case final definition?) definition,
    ];
  }
  return const <AppDefinition>[];
}

List<ManagedApp> catalogFixture() => <ManagedApp>[
  for (final definition in loadSnapshotDefinitions())
    managedAppView(definition),
];
