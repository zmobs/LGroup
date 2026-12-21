import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_core/app_core.dart';
import 'package:path/path.dart' as p;

/// 测试用目录：直接读仓库里的离线快照，避免在测试里再抄一份应用数据。
List<AppDefinition> loadSnapshotDefinitions() {
  final candidates = <String>[
    // 应用目录快照在 main-app/desktop/assets（桌面端打包资源）。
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
  ];
  for (final path in candidates) {
    final file = File(p.normalize(path));
    if (!file.existsSync()) {
      continue;
    }
    final decoded = jsonDecode(file.readAsStringSync());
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
