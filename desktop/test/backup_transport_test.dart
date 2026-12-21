import 'dart:typed_data';

import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/backup_provider.dart';
import 'package:dobuilder_app_kit/services/backup/backup_support.dart';
import 'package:dobuilder_app_kit/services/backup/backup_transport.dart';
import 'package:dobuilder_app_kit/services/backup/baidu_oauth.dart';
import 'package:dobuilder_app_kit/services/backup/local_directory_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _TrackingClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    throw UnimplementedError();
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

class _FakeProvider implements BackupProvider {
  _FakeProvider(this.root);

  final String root;
  int ensureFoldersCalls = 0;

  @override
  String get remoteRoot => root;

  @override
  String get diaryRoot => '$root/diary';

  @override
  String get trashRoot => '$root/trash';

  @override
  Future<void> ensureFolders() async {
    ensureFoldersCalls++;
  }

  @override
  Future<void> ensureDirectory(String path) async {}

  @override
  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  }) async => remotePath;

  @override
  Future<List<RemoteBackupFile>> listFiles(String directoryPath) async =>
      const [];

  @override
  Future<List<RemoteBackupFile>> listTree(String directoryPath) async =>
      const [];

  @override
  Future<Uint8List> downloadBackup(RemoteBackupFile file) async => Uint8List(0);

  @override
  Future<void> movePath({required String from, required String to}) async {}

  @override
  Future<void> deletePaths(List<String> paths) async {}

  @override
  Future<BaiduDriveQuota?> fetchQuota() async => null;
}

BackupDestinationRef _localRef({String? path}) {
  return BackupDestinationRef(
    id: 'local-1',
    kind: BackupDestinationKind.local,
    name: '本地',
    enabled: true,
    configured: path != null,
    connected: path != null,
    target: path == null ? null : LocalBackupTarget(id: 'local-1', path: path),
  );
}

BackupDestinationRef _baiduRef() {
  return const BackupDestinationRef(
    id: 'baidu-1',
    kind: BackupDestinationKind.baidu,
    name: '百度网盘',
    enabled: true,
    configured: true,
    connected: true,
  );
}

void main() {
  test('creates a local provider for a configured target', () {
    final transport = BackupTransport(
      httpClient: _TrackingClient(),
      oauth: BaiduOAuth(),
      providerFactory: null,
      ownsClient: false,
    );
    final provider = transport.providerFor(
      _localRef(path: r'D:\backup'),
      const BackupConfig(),
      onConfigChanged: (_) async {},
    );
    expect(provider, isA<LocalDirectoryBackupProvider>());
  });

  test('rejects a local target without a path', () {
    final transport = BackupTransport(
      httpClient: _TrackingClient(),
      oauth: BaiduOAuth(),
      providerFactory: null,
      ownsClient: false,
    );
    expect(
      () => transport.providerFor(
        _localRef(),
        const BackupConfig(),
        onConfigChanged: (_) async {},
      ),
      throwsA(isA<BackupException>()),
    );
  });

  test('prefers the injected provider factory for remote destinations', () {
    final fake = _FakeProvider('/remote');
    final transport = BackupTransport(
      httpClient: _TrackingClient(),
      oauth: BaiduOAuth(),
      providerFactory: (_) => fake,
      ownsClient: false,
    );
    final provider = transport.providerFor(
      _baiduRef(),
      const BackupConfig(),
      onConfigChanged: (_) async {},
    );
    expect(provider, same(fake));
  });

  test('ensureFolders caches per destination until forgotten', () async {
    final fake = _FakeProvider('/remote');
    final transport = BackupTransport(
      httpClient: _TrackingClient(),
      oauth: BaiduOAuth(),
      providerFactory: (_) => fake,
      ownsClient: false,
    );
    final ref = _baiduRef();
    await transport.ensureFolders(ref, fake);
    await transport.ensureFolders(ref, fake);
    expect(fake.ensureFoldersCalls, 1);

    transport.forgetFolders(ref.id);
    await transport.ensureFolders(ref, fake);
    expect(fake.ensureFoldersCalls, 2);
  });

  test('dispose only closes clients it owns', () {
    final owned = _TrackingClient();
    BackupTransport(
      httpClient: owned,
      oauth: BaiduOAuth(),
      providerFactory: null,
      ownsClient: true,
    ).dispose();
    expect(owned.closed, isTrue);

    final borrowed = _TrackingClient();
    BackupTransport(
      httpClient: borrowed,
      oauth: BaiduOAuth(),
      providerFactory: null,
      ownsClient: false,
    ).dispose();
    expect(borrowed.closed, isFalse);
  });
}
