import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_core/app_core.dart';
import 'package:dobuilder_app_kit/composition/app_scope.dart';
import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:dobuilder_app_kit/data/project_repository.dart';
import 'package:dobuilder_app_kit/services/apps/app_catalog_store.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'app_catalog_fixture.dart';
import 'temp_dir.dart';

/// 应用目录测试宿主：用仓库里的 `assets/apps/snapshot.json` 造一个真实的
/// [AppCatalogStore]，按需写入订阅清单，再通过 [AppScope] 注入页面。
///
/// 页面已经不再回落到代码里的契约目录，应用名只来自应用中心；测试要么订阅，
/// 要么至少让定义可见，否则只能看到应用 id。
class TestAppCatalogHost {
  TestAppCatalogHost._({required this.dataDirectory, required this.store});

  final Directory dataDirectory;
  final AppCatalogStore store;

  /// 建目录与清单。IO 要放在 `tester.runAsync` 里跑。
  static Future<TestAppCatalogHost> create({
    List<String> subscribedAppIds = const <String>[],
  }) async {
    final dataDirectory = await Directory.systemTemp.createTemp(
      'dobuilder_app_catalog_',
    );
    final manifestFile = File(
      p.join(dataDirectory.path, 'apps', 'manifest.json'),
    );
    await manifestFile.parent.create(recursive: true);
    final versions = <String, String>{
      for (final definition in loadTestDefinitions())
        definition.id: definition.version,
    };
    final manifest = UserManifest(
      entries: <UserAppEntry>[
        for (final appId in subscribedAppIds)
          UserAppEntry(appId: appId, version: versions[appId] ?? ''),
      ],
    );
    await manifestFile.writeAsString(
      jsonEncode(manifest.toJson()),
      flush: true,
    );

    final store = AppCatalogStore(
      dataDirectory: dataDirectory,
      loadSnapshot: () async =>
          File('assets/apps/snapshot.json').readAsStringSync(),
    );
    await store.load();
    return TestAppCatalogHost._(dataDirectory: dataDirectory, store: store);
  }

  /// 给页面套上 [AppScope]；只注入目录相关依赖，其余服务由页面自己接管。
  Widget wrap(Widget child) {
    return AppScope(
      dependencies: AppDependencies(
        diaryRepository: DiaryRepository(dataDirectory),
        projectRepository: ProjectRepository(dataDirectory),
        dataDirectory: dataDirectory,
        appCatalog: store,
      ),
      child: child,
    );
  }

  Future<void> dispose() async {
    store.dispose();
    await deleteTempDirectory(dataDirectory);
  }
}
