import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_core/app_core.dart';

/// 根包测试用的应用定义：从仓库快照读取。
List<AppDefinition> loadTestDefinitions() {
  final file = File('assets/apps/snapshot.json');
  if (!file.existsSync()) {
    return const <AppDefinition>[];
  }
  final decoded = jsonDecode(file.readAsStringSync());
  final apps = decoded is Map ? decoded['apps'] : decoded;
  if (apps is! List) {
    return const <AppDefinition>[];
  }
  return <AppDefinition>[
    for (final item in apps) ?AppDefinition.tryParse(item),
  ];
}

/// 根包测试用的应用目录：从仓库快照生成运行时视图。
List<ManagedApp> testCatalog() => <ManagedApp>[
  for (final definition in loadTestDefinitions()) managedAppView(definition),
];
