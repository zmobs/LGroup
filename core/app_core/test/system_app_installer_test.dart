import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:lgroup_app_core/app_core.dart';
import 'package:test/test.dart';

class _FakeHandler extends InstallerHandler {
  InstallerRunRequest? lastRequest;
  List<int>? lastBytes;

  @override
  String get id => 'test.installer';

  @override
  String get platformKey => AppPlatforms.mac64;

  @override
  Set<String> get extensions => const <String>{'dmg'};

  @override
  List<String> get defaultArgs => const <String>['--silent'];

  @override
  Future<InstallerRunResult> run(InstallerRunRequest request) async {
    lastRequest = request;
    lastBytes = await File(request.installerPath).readAsBytes();
    return const InstallerRunResult(ok: true);
  }
}

class _FailingHandler extends _FakeHandler {
  @override
  Future<InstallerRunResult> run(InstallerRunRequest request) async {
    lastRequest = request;
    lastBytes = await File(request.installerPath).readAsBytes();
    return const InstallerRunResult(
      ok: false,
      exitCode: 1,
      message: '挂载 dmg 失败（退出码 1）：attach canceled',
    );
  }
}

class _FakeClient extends http.BaseClient {
  _FakeClient(this.bytes, {this.redirectTo});

  final List<int> bytes;
  final String? redirectTo;
  int requests = 0;
  final List<String> requestedUrls = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests += 1;
    requestedUrls.add(request.url.toString());
    if (redirectTo != null && requests == 1) {
      return http.StreamedResponse(
        Stream<List<int>>.empty(),
        302,
        headers: <String, String>{'location': redirectTo!},
      );
    }
    return http.StreamedResponse(
      Stream<List<int>>.value(bytes),
      200,
      contentLength: bytes.length,
    );
  }
}

class _ResumableClient extends http.BaseClient {
  _ResumableClient(this.bytes);

  final List<int> bytes;
  final List<String?> ranges = <String?>[];
  bool _failFirst = true;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final range = request.headers['range'] ?? request.headers['Range'];
    ranges.add(range);
    if (_failFirst) {
      _failFirst = false;
      final first = bytes.sublist(0, 5);
      return http.StreamedResponse(
        Stream<List<int>>.fromIterable(<List<int>>[first])
            .asyncExpand((chunk) async* {
              yield chunk;
              throw http.ClientException('connection reset');
            }),
        200,
        contentLength: bytes.length,
      );
    }
    final start = range == null
        ? 0
        : int.parse(range.replaceAll(RegExp(r'[^0-9]'), ''));
    final rest = bytes.sublist(start);
    return http.StreamedResponse(
      Stream<List<int>>.value(rest),
      range == null ? 200 : 206,
      contentLength: rest.length,
    );
  }
}

class _StreamingClient extends http.BaseClient {
  _StreamingClient(this.chunks);

  final List<List<int>> chunks;
  int requests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests += 1;
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable(chunks),
      200,
      contentLength: chunks.fold<int>(0, (sum, chunk) => sum + chunk.length),
    );
  }
}

AppArtifact _dmg({
  required String sha256,
  String url = 'https://example.com/a.dmg',
  List<String> mirrors = const <String>[],
}) {
  return AppArtifact(
    platform: 'macos',
    arch: 'x64',
    sha256: sha256,
    size: 0,
    format: ArtifactFormat.dmg,
    unpackRoot: '',
    executable: 'Deskflow.app',
    url: url,
    mirrors: mirrors,
  );
}

AppDefinition _definition(AppArtifact artifact) {
  return AppDefinition(
    id: 'deskflow',
    version: '1.0.0',
    name: 'Deskflow',
    description: '',
    source: AppSource.builtin,
    instructions: '## 安装',
    installSources: <AppInstallSource>[AppInstallSource.archive(artifact)],
  );
}

void main() {
  final payload = utf8.encode('fake-dmg-bytes');
  final sha = sha256.convert(payload).toString();

  test('下载 → sha256 校验 → 交给系统安装器，临时文件用正确扩展名', () async {
    final handler = _FakeHandler();
    final client = _FakeClient(payload);
    final installer = SystemAppInstaller(
      httpClient: client,
      downloadRoot: await Directory.systemTemp.createTemp('lgroup_test_'),
      handlers: <InstallerHandler>[handler],
    );
    final definition = _definition(_dmg(sha256: sha));
    final source = definition.resolvedInstallSources.single;

    final stages = <String>[];
    final result = await installer.install(
      definition,
      source,
      platformKey: AppPlatforms.mac64,
      onProgress: (stage, received, total) => stages.add(stage),
    );

    expect(result.ok, isTrue);
    expect(client.requests, 1);
    expect(stages, contains('download'));
    expect(stages, contains('install'));
    expect(handler.lastRequest, isNotNull);
    expect(handler.lastRequest!.installerPath, endsWith('.dmg'));
    expect(handler.lastBytes, payload);
    // 没显式传 args 时用 handler 的默认静默参数。
    expect(handler.lastRequest!.args, handler.defaultArgs);
  });

  test('下载中断后重试按 Range 续传，不从头下载', () async {
    final handler = _FakeHandler();
    final client = _ResumableClient(payload);
    final root = await Directory.systemTemp.createTemp('lgroup_test_');
    final installer = SystemAppInstaller(
      httpClient: client,
      downloadRoot: root,
      handlers: <InstallerHandler>[handler],
    );
    final definition = _definition(_dmg(sha256: sha));
    final source = definition.resolvedInstallSources.single;

    await expectLater(
      installer.install(definition, source, platformKey: AppPlatforms.mac64),
      throwsA(isA<SystemInstallException>()),
    );
    expect(client.ranges, <String?>[null]);

    final result = await installer.install(
      definition,
      source,
      platformKey: AppPlatforms.mac64,
    );
    expect(result.ok, isTrue);
    expect(client.ranges, <String?>[null, 'bytes=5-']);
    expect(handler.lastBytes, payload);
  });

  test('sha256 不符直接拒绝，不调用安装器', () async {
    final handler = _FakeHandler();
    final installer = SystemAppInstaller(
      httpClient: _FakeClient(payload),
      downloadRoot: await Directory.systemTemp.createTemp('lgroup_test_'),
      handlers: <InstallerHandler>[handler],
    );
    final definition = _definition(
      _dmg(
        sha256:
            '0000000000000000000000000000000000000000000000000000000000000000',
      ),
    );

    await expectLater(
      installer.install(
        definition,
        definition.resolvedInstallSources.single,
        platformKey: AppPlatforms.mac64,
      ),
      throwsA(
        isA<SystemInstallException>().having(
          (error) => error.message,
          'message',
          contains('sha256 不符'),
        ),
      ),
    );
    expect(handler.lastRequest, isNull);
  });

  test('便携产物与缺失安装器都拒绝', () async {
    final installer = SystemAppInstaller(
      httpClient: _FakeClient(payload),
      handlers: <InstallerHandler>[_FakeHandler()],
    );

    final portable = AppDefinition(
      id: 'jadx',
      version: '1.0.0',
      name: 'jadx',
      description: '',
      source: AppSource.builtin,
      instructions: '## 安装',
      installSources: <AppInstallSource>[
        AppInstallSource.archive(
          const AppArtifact(
            platform: 'macos',
            arch: 'x64',
            sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            size: 0,
            format: ArtifactFormat.zip,
            unpackRoot: '',
            executable: 'bin/jadx',
            url: 'https://example.com/jadx.zip',
          ),
        ),
      ],
    );
    await expectLater(
      installer.install(
        portable,
        portable.resolvedInstallSources.single,
        platformKey: AppPlatforms.mac64,
      ),
      throwsA(isA<SystemInstallException>()),
    );

    // Windows 没有 dmg 安装器。
    final definition = _definition(_dmg(sha256: sha));
    await expectLater(
      installer.install(
        definition,
        definition.resolvedInstallSources.single,
        platformKey: AppPlatforms.win64,
      ),
      throwsA(
        isA<SystemInstallException>().having(
          (error) => error.message,
          'message',
          contains('没有 dmg 安装器'),
        ),
      ),
    );
  });

  test('downloadableSources 只返回系统安装包，且按平台 / 架构过滤', () {
    final definition = AppDefinition(
      id: 'deskflow',
      version: '1.0.0',
      name: 'Deskflow',
      description: '',
      source: AppSource.builtin,
      instructions: '## 安装',
      installSources: <AppInstallSource>[
        const AppInstallSource(
          kind: AppInstallSourceKind.packageManager,
          manager: 'brew',
          packageId: 'deskflow',
          platforms: <String>['macos'],
        ),
        AppInstallSource.archive(_dmg(sha256: sha)),
        AppInstallSource.archive(
          const AppArtifact(
            platform: 'macos',
            arch: 'arm64',
            sha256: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
            size: 0,
            format: ArtifactFormat.pkg,
            unpackRoot: '',
            executable: '',
            url: 'https://example.com/a.pkg',
          ),
        ),
      ],
    );
    final installer = SystemAppInstaller();

    final intel = installer.downloadableSources(
      definition,
      platform: 'macos',
      arch: 'x64',
    );
    expect(intel.length, 1);
    expect(intel.single.artifact?.format, ArtifactFormat.dmg);

    expect(
      installer.downloadableSources(
        definition,
        platform: 'windows',
        arch: 'x64',
      ),
      isEmpty,
    );
  });

  test('白名单拒绝非名单域名（含镜像）与跨域名重定向', () async {
    final handler = _FakeHandler();
    final client = _FakeClient(payload);
    final installer = SystemAppInstaller(
      httpClient: client,
      handlers: <InstallerHandler>[handler],
      allowedHosts: const <String>{'github.com'},
    );
    final definition = _definition(
      _dmg(sha256: sha, url: 'https://evil.example.com/a.dmg'),
    );
    await expectLater(
      installer.install(
        definition,
        definition.resolvedInstallSources.single,
        platformKey: AppPlatforms.mac64,
      ),
      throwsA(
        isA<SystemInstallException>().having(
          (error) => error.message,
          'message',
          contains('不在白名单内'),
        ),
      ),
    );
    expect(client.requests, 0);
    expect(handler.lastRequest, isNull);

    final mirrored = AppDefinition(
      id: 'deskflow',
      version: '1.0.0',
      name: 'Deskflow',
      description: '',
      source: AppSource.builtin,
      instructions: '## 安装',
      installSources: <AppInstallSource>[
        AppInstallSource.archive(
          AppArtifact(
            platform: 'macos',
            arch: 'x64',
            sha256: sha,
            size: 0,
            format: ArtifactFormat.dmg,
            unpackRoot: '',
            executable: 'Deskflow.app',
            url: 'https://github.com/deskflow/deskflow/a.dmg',
            mirrors: const <String>['https://evil.example.com/a.dmg'],
          ),
        ),
      ],
    );
    await expectLater(
      installer.install(
        mirrored,
        mirrored.resolvedInstallSources.single,
        platformKey: AppPlatforms.mac64,
      ),
      throwsA(
        isA<SystemInstallException>().having(
          (error) => error.message,
          'message',
          contains('不在白名单内'),
        ),
      ),
    );
    expect(client.requests, 0);

    final redirectClient = _FakeClient(
      payload,
      redirectTo: 'https://evil.example.com/a.dmg',
    );
    final redirectInstaller = SystemAppInstaller(
      httpClient: redirectClient,
      handlers: <InstallerHandler>[handler],
      allowedHosts: const <String>{'github.com'},
    );
    final allowed = _definition(
      _dmg(sha256: sha, url: 'https://github.com/deskflow/deskflow/a.dmg'),
    );
    await expectLater(
      redirectInstaller.install(
        allowed,
        allowed.resolvedInstallSources.single,
        platformKey: AppPlatforms.mac64,
      ),
      throwsA(isA<SystemInstallException>()),
    );
    expect(redirectClient.requestedUrls, hasLength(1));
    expect(handler.lastRequest, isNull);
  });

  test('白名单内重定向可以正常完成下载安装', () async {
    final handler = _FakeHandler();
    final client = _FakeClient(
      payload,
      redirectTo: 'https://objects.githubusercontent.com/a.dmg',
    );
    final installer = SystemAppInstaller(
      httpClient: client,
      handlers: <InstallerHandler>[handler],
      allowedHosts: const <String>{
        'github.com',
        'objects.githubusercontent.com',
      },
    );
    final definition = _definition(
      _dmg(sha256: sha, url: 'https://github.com/deskflow/deskflow/a.dmg'),
    );
    final result = await installer.install(
      definition,
      definition.resolvedInstallSources.single,
      platformKey: AppPlatforms.mac64,
    );
    expect(result.ok, isTrue);
    expect(client.requestedUrls, hasLength(2));
    expect(handler.lastBytes, payload);
  });

  test('下载中途取消：立即抛取消异常，不切换镜像重试也不调用安装器', () async {
    final handler = _FakeHandler();
    final client = _StreamingClient(<List<int>>[
      utf8.encode('part-1'),
      utf8.encode('part-2'),
      utf8.encode('part-3'),
    ]);
    final installer = SystemAppInstaller(
      httpClient: client,
      handlers: <InstallerHandler>[handler],
    );
    final definition = _definition(
      _dmg(sha256: sha, mirrors: <String>['https://example.com/mirror.dmg']),
    );
    var chunks = 0;
    await expectLater(
      installer.install(
        definition,
        definition.resolvedInstallSources.single,
        platformKey: AppPlatforms.mac64,
        isCanceled: () => ++chunks >= 2,
      ),
      throwsA(isA<SystemInstallCanceledException>()),
    );
    expect(chunks, 2);
    expect(client.requests, 1);
    expect(handler.lastRequest, isNull);
  });

  test('静默安装失败转引导安装：引导成功则整体成功，临时文件已清理', () async {
    final handler = _FailingHandler();
    final installer = SystemAppInstaller(
      httpClient: _FakeClient(payload),
      downloadRoot: await Directory.systemTemp.createTemp('lgroup_test_'),
      handlers: <InstallerHandler>[handler],
    );
    final definition = _definition(_dmg(sha256: sha));
    final guidedPaths = <String>[];
    final stages = <String>[];
    final result = await installer.install(
      definition,
      definition.resolvedInstallSources.single,
      platformKey: AppPlatforms.mac64,
      onProgress: (stage, received, total) => stages.add(stage),
      guidedFallback: (path) async {
        guidedPaths.add(path);
        expect(await File(path).readAsBytes(), payload);
        return true;
      },
    );

    expect(result.ok, isTrue);
    expect(result.message, contains('引导'));
    expect(guidedPaths, hasLength(1));
    expect(guidedPaths.single, endsWith('.dmg'));
    expect(stages, contains('guided'));
    // 引导结束后临时目录会被清理。
    expect(File(guidedPaths.single).existsSync(), isFalse);
  });

  test('引导安装返回 false 时保留原始失败信息', () async {
    final installer = SystemAppInstaller(
      httpClient: _FakeClient(payload),
      downloadRoot: await Directory.systemTemp.createTemp('lgroup_test_'),
      handlers: <InstallerHandler>[_FailingHandler()],
    );
    final definition = _definition(_dmg(sha256: sha));

    final result = await installer.install(
      definition,
      definition.resolvedInstallSources.single,
      platformKey: AppPlatforms.mac64,
      guidedFallback: (path) async => false,
    );

    expect(result.ok, isFalse);
    expect(result.message, contains('attach canceled'));
    expect(result.message, contains('未确认完成'));
  });

  test('引导安装过程中取消：抛取消异常而不是失败', () async {
    final installer = SystemAppInstaller(
      httpClient: _FakeClient(payload),
      downloadRoot: await Directory.systemTemp.createTemp('lgroup_test_'),
      handlers: <InstallerHandler>[_FailingHandler()],
    );
    final definition = _definition(_dmg(sha256: sha));

    await expectLater(
      installer.install(
        definition,
        definition.resolvedInstallSources.single,
        platformKey: AppPlatforms.mac64,
        guidedFallback: (path) async =>
            throw const SystemInstallCanceledException(),
      ),
      throwsA(isA<SystemInstallCanceledException>()),
    );
  });
}
