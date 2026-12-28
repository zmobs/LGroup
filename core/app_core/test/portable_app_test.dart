import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:lgroup_app_core/app_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

List<int> _zipBytes(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encode(archive);
}

List<int> _tarBz2Bytes(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return BZip2Encoder().encode(TarEncoder().encode(archive));
}

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

AppArtifact _artifact(
  String sha, {
  int size = 0,
  ArtifactFormat format = ArtifactFormat.zip,
  String unpackRoot = '',
  String executable = 'bin/app.exe',
}) => AppArtifact(
  platform: AppArtifactTargets.windows,
  arch: AppArtifactTargets.x64,
  source: ArtifactSource.external,
  url: 'https://example.test/app.zip',
  sha256: sha,
  size: size == 0 ? 1 : size,
  format: format,
  unpackRoot: unpackRoot,
  executable: executable,
);

AppDefinition _definition(
  String id,
  String version,
  AppArtifact artifact, {
  List<AppDependency> dependencies = const <AppDependency>[],
  AppLaunch launch = const AppLaunch(),
}) => AppDefinition(
  id: id,
  version: version,
  name: id,
  description: '',
  source: AppSource.builtin,
  dependencies: dependencies,
  artifacts: <AppArtifact>[artifact],
  launch: launch,
);

void main() {
  late Directory root;
  late String store;
  late String cache;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dobuilder-app-test-');
    store = p.join(root.path, 'store');
    cache = p.join(root.path, 'cache');
  });

  tearDown(() {
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  PortableAppInstaller installerWith(AppPackageFetcher fetcher) =>
      PortableAppInstaller(
        storeRoot: store,
        cacheRoot: cache,
        fetcher: fetcher,
      );

  group('PortableAppInstaller', () {
    test('下载后校验 sha256 并解压到版本目录，入口文件可执行定位', () async {
      final bytes = _zipBytes(<String, String>{
        'bin/app.exe': 'fake-exe',
        'README.md': 'hello',
      });
      final artifact = _artifact(_sha(bytes));
      final definition = _definition('app', '1.0.0', artifact);
      final installer = installerWith((_, {onProgress}) async => bytes);

      final state = await installer.install(definition);
      expect(state.sha256, artifact.sha256);
      expect(
        File(p.join(store, 'app', '1.0.0', 'bin', 'app.exe'))
            .readAsStringSync(),
        'fake-exe',
      );
      expect(
        File(p.join(store, 'app', '1.0.0', '.dobuilder-install.json'))
            .existsSync(),
        isTrue,
      );
      final registry = AppRegistry(builtin: <AppDefinition>[definition]);
      final executor = PortableAppExecutor(
        environmentResolver: AppEnvironmentResolver(registry, store),
        installer: installer,
      );
      expect(executor.resolveExecutable(definition), isNotNull);
    });

    test('支持 tar.bz2 便携包解包', () async {
      final bytes = _tarBz2Bytes(<String, String>{
        'cef/Release/libcef.dll': 'fake-cef',
        'cef/README.md': 'hello',
      });
      final artifact = _artifact(
        _sha(bytes),
        format: ArtifactFormat.tarBz2,
        unpackRoot: 'cef',
        executable: 'Release/libcef.dll',
      );
      final definition = _definition('cef', '1.0.0', artifact);
      final installer = installerWith((_, {onProgress}) async => bytes);
      final state = await installer.install(definition);
      expect(state.version, '1.0.0');
      expect(
        File(p.join(store, 'cef', '1.0.0', 'Release', 'libcef.dll'))
            .readAsStringSync(),
        'fake-cef',
      );
    });

    test('sha256 不符时拒绝解压，且不留下安装目录', () async {
      final bytes = _zipBytes(<String, String>{'bin/app.exe': 'x'});
      final definition = _definition('app', '1.0.0', _artifact('0' * 64));
      final installer = installerWith((_, {onProgress}) async => bytes);

      await expectLater(
        installer.install(definition),
        throwsA(
          isA<PortableAppInstallException>().having(
            (error) => error.reason,
            'reason',
            contains('sha256 不符'),
          ),
        ),
      );
      expect(Directory(p.join(store, 'app', '1.0.0')).existsSync(), isFalse);
      expect(
        File(p.join(cache, 'downloads', '0' * 64, 'package.bin')).existsSync(),
        isFalse,
      );
    });

    test('下载失败不落盘', () async {
      final definition = _definition('app', '1.0.0', _artifact('a' * 64));
      final installer = installerWith((_, {onProgress}) async {
        throw PortableAppInstallException('全部下载源失败');
      });
      await expectLater(
        installer.install(definition),
        throwsA(isA<PortableAppInstallException>()),
      );
      expect(Directory(p.join(store, 'app', '1.0.0')).existsSync(), isFalse);
    });

    test('zip slip 越界路径被拒绝', () async {
      final bytes = _zipBytes(<String, String>{'../outside.txt': 'pwned'});
      final definition = _definition('app', '1.0.0', _artifact(_sha(bytes)));
      final installer = installerWith((_, {onProgress}) async => bytes);

      await expectLater(
        installer.install(definition),
        throwsA(
          isA<PortableAppInstallException>().having(
            (error) => error.reason,
            'reason',
            contains('越界'),
          ),
        ),
      );
      expect(File(p.join(root.path, 'outside.txt')).existsSync(), isFalse);
      expect(Directory(p.join(store, 'app', '1.0.0')).existsSync(), isFalse);
    });

    test('unpackRoot 会被剥离，归档根映射到安装目录', () async {
      final bytes = _zipBytes(<String, String>{
        'jdk-21/bin/java.exe': 'java',
        'jdk-21/LICENSE': 'license',
      });
      final artifact = _artifact(
        _sha(bytes),
        unpackRoot: 'jdk-21',
        executable: 'bin/java.exe',
      );
      final definition = _definition('jdk21', '21', artifact);
      final installer = installerWith((_, {onProgress}) async => bytes);

      await installer.install(definition);
      expect(
        File(p.join(store, 'jdk21', '21', 'bin', 'java.exe')).existsSync(),
        isTrue,
      );
      expect(
        Directory(p.join(store, 'jdk21', '21', 'jdk-21')).existsSync(),
        isFalse,
      );
    });

    test('重复安装幂等：第二次不触发下载', () async {
      final bytes = _zipBytes(<String, String>{'bin/app.exe': 'x'});
      final definition = _definition('app', '1.0.0', _artifact(_sha(bytes)));
      var fetchCount = 0;
      final installer = installerWith((_, {onProgress}) async {
        fetchCount++;
        return bytes;
      });

      await installer.install(definition);
      await installer.install(definition);
      expect(fetchCount, 1);
    });

    test('缓存命中后换目录安装不再下载', () async {
      final bytes = _zipBytes(<String, String>{'bin/app.exe': 'x'});
      final artifact = _artifact(_sha(bytes));
      final definition = _definition('app', '1.0.0', artifact);
      var fetchCount = 0;
      final AppPackageFetcher fetcher = (_, {onProgress}) async {
        fetchCount++;
        return bytes;
      };

      await installerWith(fetcher).install(definition);
      final secondInstaller = PortableAppInstaller(
        storeRoot: p.join(root.path, 'store2'),
        cacheRoot: cache,
        fetcher: fetcher,
      );
      await secondInstaller.install(definition);
      expect(fetchCount, 1);
    });

    test('仍有反向依赖时拒绝卸载，force 才放行', () async {
      final bytes = _zipBytes(<String, String>{'bin/java.exe': 'java'});
      final jdk = _definition(
        'jdk',
        '21',
        _artifact(_sha(bytes), executable: 'bin/java.exe'),
      );
      final jadx = _definition(
        'jadx',
        '1.5',
        _artifact('b' * 64),
        dependencies: <AppDependency>[
          const AppDependency(appId: 'jdk', version: '21'),
        ],
      );
      final registry = AppRegistry(builtin: <AppDefinition>[jdk, jadx]);
      final installer = installerWith((_, {onProgress}) async => bytes);
      await installer.install(jdk);

      await expectLater(
        installer.uninstall('jdk', '21', registry: registry),
        throwsA(
          isA<PortableAppInstallException>().having(
            (error) => error.reason,
            'reason',
            contains('jadx@1.5'),
          ),
        ),
      );
      expect(
        await installer.uninstall('jdk', '21', registry: registry, force: true),
        isTrue,
      );
      expect(Directory(p.join(store, 'jdk', '21')).existsSync(), isFalse);
    });

    test('managed 产物明确报错，不静默当外链处理', () async {
      final bytes = _zipBytes(<String, String>{'bin/app.exe': 'x'});
      final artifact = AppArtifact(
        platform: AppArtifactTargets.windows,
        arch: AppArtifactTargets.x64,
        source: ArtifactSource.managed,
        r2Key: 'apps/app/1/app.zip',
        sha256: _sha(bytes),
        size: bytes.length,
        format: ArtifactFormat.zip,
        unpackRoot: '',
        executable: 'bin/app.exe',
      );
      final installer = installerWith((_, {onProgress}) async => bytes);
      await expectLater(
        installer.install(_definition('app', '1', artifact)),
        throwsA(
          isA<PortableAppInstallException>().having(
            (error) => error.reason,
            'reason',
            contains('P2'),
          ),
        ),
      );
    });
  });

  group('AppEnvironmentResolver', () {
    test('注入 self.home 与依赖 home，拒绝未声明的依赖', () {
      final bytes = _zipBytes(<String, String>{'bin/app.exe': 'x'});
      final jdk = _definition(
        'jdk',
        '21',
        _artifact(_sha(bytes), executable: 'bin/java.exe'),
      );
      final jadx = _definition(
        'jadx',
        '1.5',
        _artifact('a' * 64),
        dependencies: <AppDependency>[
          const AppDependency(appId: 'jdk', version: '21'),
        ],
        launch: const AppLaunch(
          environment: <String, String>{
            'JAVA_HOME': '{deps.jdk.home}',
            'PATH': '{deps.jdk.home}/bin{PATH_SEP}{PATH}',
          },
        ),
      );
      final registry = AppRegistry(builtin: <AppDefinition>[jdk, jadx]);
      final resolver = AppEnvironmentResolver(registry, store);

      final env = resolver.resolve(
        jadx,
        base: const <String, String>{'PATH': '/usr/bin'},
      );
      expect(env['JAVA_HOME'], p.join(store, 'jdk', '21'));
      expect(
        env['PATH'],
        '${p.join(store, 'jdk', '21')}/bin${Platform.isWindows ? ';' : ':'}/usr/bin',
      );

      final bad = _definition(
        'bad',
        '1',
        _artifact('c' * 64),
        launch: const AppLaunch(
          environment: <String, String>{'JAVA_HOME': '{deps.jdk.home}'},
        ),
      );
      expect(
        () => resolver.resolve(bad),
        throwsA(
          isA<PortableAppInstallException>().having(
            (error) => error.reason,
            'reason',
            contains('未声明依赖'),
          ),
        ),
      );
    });
  });

  group('PortableAppExecutor', () {
    test('argv 模板渲染并带注入环境启动，占位符未填时拒绝', () async {
      final bytes = _zipBytes(<String, String>{'bin/app.exe': 'x'});
      final definition = _definition(
        'app',
        '1',
        _artifact(_sha(bytes)),
        launch: const AppLaunch(
          argvTemplate: <String>['run', '--name', '{name}'],
          environment: <String, String>{'MY_HOME': '{self.home}'},
        ),
      );
      final registry = AppRegistry(builtin: <AppDefinition>[definition]);
      final installer = installerWith((_, {onProgress}) async => bytes);
      await installer.install(definition);
      final executor = PortableAppExecutor(
        environmentResolver: AppEnvironmentResolver(registry, store),
        installer: installer,
        runner:
            (
              executable,
              arguments, {
              environment,
              timeout = const Duration(seconds: 1),
              workingDirectory,
            }) async {
              expect(arguments, <String>['run', '--name', 'demo']);
              expect(environment?['MY_HOME'], p.join(store, 'app', '1'));
              return ProcessResult(0, 0, 'ok', '');
            },
      );

      final result = await executor.run(
        definition,
        argvValues: const <String, String>{'name': 'demo'},
      );
      expect(result.ok, isTrue);
      expect(result.stdout, 'ok');

      final incomplete = await executor.run(definition);
      expect(incomplete.outcome, AppInvokeOutcome.invalidArguments);
    });

    test('未安装时返回 notInstalled，不启动进程', () async {
      final definition = _definition('app', '1', _artifact('d' * 64));
      final registry = AppRegistry(builtin: <AppDefinition>[definition]);
      final installer = installerWith((_, {onProgress}) async => <int>[]);
      var ran = false;
      final executor = PortableAppExecutor(
        environmentResolver: AppEnvironmentResolver(registry, store),
        installer: installer,
        runner:
            (
              executable,
              arguments, {
              environment,
              timeout = const Duration(seconds: 1),
              workingDirectory,
            }) async {
              ran = true;
              return ProcessResult(0, 0, '', '');
            },
      );
      final result = await executor.run(definition);
      expect(result.outcome, AppInvokeOutcome.notInstalled);
      expect(ran, isFalse);
    });
  });

  test('InstallState JSON 往返保留安装目录与本地设置', () {
    final state = InstallState(
      appId: 'jdk21',
      version: '21.0.13.1',
      installDir: 'apps/store/jdk21/21.0.13.1',
      sha256: 'a' * 64,
      localOptions: <String, dynamic>{'workingDirectory': 'D:/work'},
    );
    final parsed = InstallState.tryParse(
      jsonDecode(jsonEncode(state.toJson())),
    );
    expect(parsed, isNotNull);
    expect(parsed!.key, state.key);
    expect(parsed.localOptions['workingDirectory'], 'D:/work');
  });
}
