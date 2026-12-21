import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:dobuilder_app_core/app_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

List<int> _zipBytes(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encode(archive);
}

http.Response _json(Object? body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: <String, String>{'content-type': 'application/json; charset=utf-8'},
);

AppArtifact _artifact(String sha) => AppArtifact(
  platform: AppArtifactTargets.windows,
  arch: AppArtifactTargets.x64,
  source: ArtifactSource.external,
  url: 'https://example.test/app.zip',
  sha256: sha,
  size: 1,
  format: ArtifactFormat.zip,
  unpackRoot: '',
  executable: 'bin/app.exe',
);

AppDefinition _definition(
  String id,
  String version, {
  String source = 'builtin',
  List<AppDependency> dependencies = const <AppDependency>[],
  String sha = '',
}) => AppDefinition(
  id: id,
  version: version,
  name: id,
  description: '',
  source: AppSource.tryParse(source)!,
  dependencies: dependencies,
  artifacts: <AppArtifact>[_artifact(sha.isEmpty ? '0' * 64 : sha)],
);

void main() {
  late Directory root;
  late PortableAppInstaller installer;
  setUp(() {
    root = Directory.systemTemp.createTempSync('dobuilder-center-test-');
  });

  tearDown(() {
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  http.Client catalogClient({
    List<Object?> apps = const <Object?>[],
    List<Object?> revocations = const <Object?>[],
    Object? manifest,
    int revision = 0,
    int manifestStatus = 200,
  }) {
    return MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/apps/public-key') {
        return _json(<String, dynamic>{
          'publicKey': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        });
      }
      if (path == '/api/apps/catalog') {
        return _json(<String, dynamic>{
          'apps': apps,
          'revocations': revocations,
        });
      }
      if (path == '/api/apps/manifest') {
        if (request.method == 'GET') {
          return _json(<String, dynamic>{
            'revision': revision,
            'manifest': manifest,
          }, status: manifestStatus);
        }
        return _json(<String, dynamic>{
          'revision': revision + 1,
          'manifest':
              manifest ??
              <String, dynamic>{
                'revision': revision + 1,
                'entries': <dynamic>[],
                'personalDefinitions': <dynamic>[],
                'lock': <String, dynamic>{},
              },
        });
      }
      return _json(<String, dynamic>{'error': 'not found'}, status: 404);
    });
  }

  AppCenterController controllerFor(
    http.Client httpClient, {
    List<AppDefinition> offlineDefinitions = const <AppDefinition>[],
    AppPackageFetcher? fetcher,
  }) {
    installer = PortableAppInstaller(
      storeRoot: p.join(root.path, 'store'),
      cacheRoot: p.join(root.path, 'cache'),
      fetcher:
          fetcher ??
          (_, {onProgress}) async =>
              _zipBytes(<String, String>{'bin/app.exe': 'fake'}),
    );
    return AppCenterController(
      catalogClient: AppCatalogClient(
        baseUrl: 'https://apps.test',
        httpClient: httpClient,
        bearerToken: 'token',
      ),
      manifestService: AppManifestService(
        baseUrl: 'https://apps.test',
        httpClient: httpClient,
        bearerToken: 'token',
        cacheFilePath: p.join(root.path, 'manifest.json'),
      ),
      installer: installer,
      offlineDefinitions: offlineDefinitions,
      platform: AppArtifactTargets.windows,
      arch: AppArtifactTargets.x64,
    );
  }

  test('load 拉取目录与清单，两者独立且能生成计划', () async {
    final controller = controllerFor(
      catalogClient(
        manifest: <String, dynamic>{
          'revision': 3,
          'entries': <dynamic>[
            <String, dynamic>{
              'appId': 'jadx',
              'version': '1.5.7',
              'policy': 'pinned',
              'overrides': <String, dynamic>{},
            },
          ],
          'personalDefinitions': <dynamic>[],
          'lock': <String, dynamic>{},
        },
        revision: 3,
      ),
      offlineDefinitions: <AppDefinition>[
        _definition('jdk21', '21.0.13.1'),
        _definition(
          'jadx',
          '1.5.7',
          dependencies: <AppDependency>[
            const AppDependency(appId: 'jdk21', version: '21.0.13.1'),
          ],
        ),
      ],
    );

    await controller.load();

    expect(controller.catalogError, isNull);
    expect(controller.manifestError, isNull);
    expect(controller.manifest.revision, 3);
    expect(controller.library.map((entry) => entry.definition.key), <String>[
      'jadx@1.5.7',
      'jdk21@21.0.13.1',
    ]);
    final plan = controller.buildPlan();
    expect(plan.ok, isTrue);
    expect(plan.ordered.map((item) => item.id), <String>['jdk21', 'jadx']);
    expect(plan.reasons['jadx@1.5.7'], '账号清单选择');
    expect(plan.reasons['jdk21@21.0.13.1'], contains('jadx@1.5.7 需要'));
  });

  test('目录拉取失败不拖累清单，目录错误可见', () async {
    final httpClient = MockClient((request) async {
      if (request.url.path == '/api/apps/catalog') {
        return _json(<String, dynamic>{'error': 'server down'}, status: 500);
      }
      if (request.url.path == '/api/apps/manifest') {
        return _json(<String, dynamic>{
          'revision': 1,
          'manifest': <String, dynamic>{
            'revision': 1,
            'entries': <dynamic>[],
            'personalDefinitions': <dynamic>[],
            'lock': <String, dynamic>{},
          },
        });
      }
      return _json(<String, dynamic>{'error': 'not found'}, status: 404);
    });
    final controller = controllerFor(httpClient);

    await controller.load();

    expect(controller.catalogError, isNotNull);
    expect(controller.manifestError, isNull);
    expect(controller.manifest.entries, isEmpty);
  });

  test('订阅去重与取消移除', () async {
    final controller = controllerFor(
      catalogClient(),
      offlineDefinitions: <AppDefinition>[_definition('jdk21', '21.0.13.1')],
    );
    await controller.load();

    final subscribed = controller.subscribe('jdk21', '21.0.13.1');
    expect(subscribed.entries, hasLength(1));
    expect(controller.subscribe('jdk21', '21.0.13.1').entries, hasLength(1));
    expect(controller.unsubscribe('jdk21').entries, isEmpty);
  });

  test('installPlan 逐项安装，失败项隔离且日志保留', () async {
    final zip = _zipBytes(<String, String>{'bin/app.exe': 'fake'});
    final sha = sha256.convert(zip).toString();
    final okBytes = zip;
    final controller = controllerFor(
      catalogClient(),
      offlineDefinitions: <AppDefinition>[
        _definition('good', '1', sha: sha),
        _definition('bad', '1', sha: 'f' * 64),
      ],
      fetcher: (artifact, {onProgress}) async {
        if (artifact.sha256 == 'f' * 64) {
          return _zipBytes(<String, String>{'bin/app.exe': 'wrong'});
        }
        return okBytes;
      },
    );
    await controller.load();

    final manifest = UserManifest(
      entries: <UserAppEntry>[
        UserAppEntry(appId: 'good', version: '1'),
        UserAppEntry(appId: 'bad', version: '1'),
      ],
    );
    final plan = DependencyResolver(controller.registry).resolve(
      manifest.entries,
      platform: AppArtifactTargets.windows,
      arch: AppArtifactTargets.x64,
    );
    final outcomes = await controller.installPlan(plan);

    expect(outcomes, hasLength(2));
    expect(outcomes.first.ok, isTrue);
    expect(outcomes.last.ok, isFalse);
    expect(outcomes.last.message, contains('sha256 不符'));
    expect(controller.installLog.any((line) => line.contains('good')), isTrue);
    expect(controller.installLog.any((line) => line.contains('bad')), isTrue);
  });

  test('lockFrom 合并计划 lock 并保留订阅', () async {
    final controller = controllerFor(
      catalogClient(),
      offlineDefinitions: <AppDefinition>[
        _definition('jdk21', '21.0.13.1'),
        _definition(
          'jadx',
          '1.5.7',
          dependencies: <AppDependency>[
            const AppDependency(appId: 'jdk21', version: '21.0.13.1'),
          ],
        ),
      ],
    );
    await controller.load();
    controller.subscribe('jadx', '1.5.7');
    final plan = controller.buildPlan();

    final locked = controller.lockFrom(plan);
    expect(locked.entries, hasLength(1));
    expect(locked.lock['jdk21'], <String>['21.0.13.1']);
    expect(locked.lock['jadx'], <String>['1.5.7']);
  });

  test('save 回包保留完整清单，不只剩 revision', () async {
    final payload = <String, dynamic>{
      'revision': 7,
      'entries': <dynamic>[
        <String, dynamic>{
          'appId': 'jdk21',
          'version': '21.0.13.1',
          'policy': 'pinned',
          'overrides': <String, dynamic>{},
        },
      ],
      'personalDefinitions': <dynamic>[],
      'lock': <String, dynamic>{
        'jdk21': <dynamic>['21.0.13.1'],
      },
    };
    final client = MockClient((request) async {
      if (request.method == 'PUT') {
        return _json(<String, dynamic>{'revision': 7, 'manifest': payload});
      }
      return _json(<String, dynamic>{'revision': 7, 'manifest': payload});
    });
    final service = AppManifestService(
      baseUrl: 'https://apps.test',
      httpClient: client,
      bearerToken: 'token',
      cacheFilePath: p.join(root.path, 'saved-manifest.json'),
    );

    final saved = await service.save(
      UserManifest(
        revision: 6,
        entries: <UserAppEntry>[
          UserAppEntry(appId: 'jdk21', version: '21.0.13.1'),
        ],
      ),
      baseRevision: 6,
    );

    expect(saved.revision, 7);
    expect(saved.entries.single.appId, 'jdk21');
    expect(saved.lock['jdk21'], <String>['21.0.13.1']);
  });

  test('planForApps 只解析指定应用并自动带上依赖', () async {
    final controller = controllerFor(
      catalogClient(),
      offlineDefinitions: <AppDefinition>[
        _definition('jdk21', '21.0.13.1'),
        _definition(
          'jadx',
          '1.5.7',
          dependencies: <AppDependency>[
            const AppDependency(appId: 'jdk21', version: '21.0.13.1'),
          ],
        ),
        _definition('other', '1'),
      ],
    );
    await controller.load();

    final plan = controller.planForApps(<String>['jadx']);

    expect(plan.ok, isTrue);
    expect(plan.ordered.map((item) => item.id), <String>['jdk21', 'jadx']);
    expect(plan.reasons['jdk21@21.0.13.1'], contains('jadx@1.5.7 需要'));
    expect(plan.ordered.map((item) => item.id), isNot(contains('other')));
  });

  test('commitOutcomes 只把成功项并入 lock', () async {
    final zip = _zipBytes(<String, String>{'bin/app.exe': 'fake'});
    final sha = sha256.convert(zip).toString();
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/apps/public-key') {
        return _json(<String, dynamic>{
          'publicKey': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        });
      }
      if (path == '/api/apps/catalog') {
        return _json(<String, dynamic>{
          'apps': <dynamic>[],
          'revocations': <dynamic>[],
        });
      }
      if (request.method == 'GET') {
        return _json(<String, dynamic>{'revision': 0, 'manifest': null});
      }
      // PUT：把客户端提交的清单原样回显，便于断言写回的 lock。
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      return _json(<String, dynamic>{
        'revision': (body['baseRevision'] as int) + 1,
        'manifest': body['manifest'],
      });
    });
    final controller = controllerFor(
      client,
      offlineDefinitions: <AppDefinition>[
        _definition('good', '1', sha: sha),
        _definition('bad', '1', sha: 'f' * 64),
      ],
      fetcher: (artifact, {onProgress}) async {
        if (artifact.sha256 == 'f' * 64) {
          return _zipBytes(<String, String>{'bin/app.exe': 'wrong'});
        }
        return zip;
      },
    );
    await controller.load();

    final good = await controller.installOne(
      controller.registry.find('good', '1')!,
    );
    final bad = await controller.installOne(
      controller.registry.find('bad', '1')!,
    );
    expect(good.ok, isTrue);
    expect(bad.ok, isFalse);

    final saved = await controller.commitOutcomes(<AppInstallOutcome>[
      good,
      bad,
    ]);

    expect(saved.lock['good'], <String>['1']);
    expect(saved.lock.containsKey('bad'), isFalse);
  });
}
