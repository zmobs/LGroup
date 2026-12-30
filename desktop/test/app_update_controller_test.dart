import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/update/app_update_controller.dart';
import 'package:lgroup_app_kit/services/update/app_update_installer.dart';
import 'package:lgroup_app_kit/services/update/app_update_service.dart';

AppUpdateCheckResult _availableResult({bool mandatory = false}) {
  return AppUpdateCheckResult(
    currentVersion: '1.2.0+4',
    latestVersion: '1.3.0',
    updateAvailable: true,
    mandatory: mandatory,
    release: AppReleaseInfo(
      id: 'rel_1',
      appId: 'lgroup',
      platform: 'windows',
      arch: 'x64',
      channel: 'stable',
      version: '1.3.0',
      build: '',
      sha256: 'a' * 64,
      size: 1024,
      format: 'zip',
      downloadUrl: 'https://example.com/lgroup-1.3.0.zip',
      notes: '稳定性改进',
      mandatory: mandatory,
      minSupportedVersion: '',
      publishedAt: 0,
    ),
    serverVersion: '1.0.0',
  );
}

AppUpdateCheckResult _upToDateResult() {
  return const AppUpdateCheckResult(
    currentVersion: '1.2.0+4',
    latestVersion: '1.2.0',
    updateAvailable: false,
    mandatory: false,
    release: null,
    serverVersion: '1.0.0',
  );
}

class _FakeUpdateService extends AppUpdateService {
  _FakeUpdateService({
    AppUpdateCheckResult? result,
    this.downloadFile,
    this.downloadError,
  }) : result = result ?? _availableResult();

  AppUpdateCheckResult result;
  Object? checkError;
  File? downloadFile;
  Object? downloadError;
  int checkCalls = 0;
  int downloadCalls = 0;

  @override
  Future<AppUpdateCheckResult> check({
    required Directory dataDirectory,
    String? serverUrl,
    String channel = 'stable',
    String skipVersion = '',
  }) async {
    checkCalls++;
    final error = checkError;
    if (error != null) {
      throw error;
    }
    return result;
  }

  @override
  Future<File> download({
    required AppUpdateCheckResult update,
    required Directory dataDirectory,
    void Function(int received, int? total)? onProgress,
  }) async {
    downloadCalls++;
    final error = downloadError;
    if (error != null) {
      throw error;
    }
    onProgress?.call(256, 1024);
    onProgress?.call(512, 1024);
    return downloadFile!;
  }

  @override
  void close() {}
}

class _FakeInstaller extends AppUpdateInstaller {
  _FakeInstaller({this.error});

  final Object? error;
  int applyCalls = 0;

  @override
  bool supportsAutoApply(String format) => true;

  @override
  bool isRestartingFormat(String format) => true;

  @override
  Future<AppUpdateApplyResult> apply({
    required File file,
    required String format,
    String? logDirectory,
  }) async {
    applyCalls++;
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return AppUpdateApplyResult.restarting;
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lgroup_update_ctl_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('检查更新后进入可用状态，并可跳过与取消跳过版本', () async {
    final service = _FakeUpdateService();
    final controller = AppUpdateController(
      dataDirectory: tempDir,
      service: service,
    );
    await controller.load();
    await controller.check();
    expect(controller.phase, AppUpdatePhase.available);
    expect(controller.updateAvailable, isTrue);
    expect(controller.shouldPrompt, isTrue);
    expect(service.checkCalls, 1);

    await controller.skipVersion();
    expect(controller.isSkipped, isTrue);
    expect(controller.shouldPrompt, isFalse);
    final stateFile = File('${tempDir.path}/updates/update_state.json');
    expect(stateFile.existsSync(), isTrue);
    expect(jsonDecode(stateFile.readAsStringSync()), <String, Object?>{
      'skippedVersion': '1.3.0',
    });

    // 新控制器读取持久化状态，仍不提示该版本。
    final restored = AppUpdateController(
      dataDirectory: tempDir,
      service: _FakeUpdateService(),
    );
    await restored.load();
    expect(restored.skippedVersion, '1.3.0');
    await restored.check();
    expect(restored.shouldPrompt, isFalse);

    await restored.clearSkippedVersion();
    expect(restored.skippedVersion, isNull);
    expect(restored.shouldPrompt, isTrue);

    controller.dispose();
    restored.dispose();
  });

  test('无更新时进入最新状态，检查失败记录错误', () async {
    final upToDate = _FakeUpdateService(result: _upToDateResult());
    var now = DateTime(2026, 1, 1, 12);
    final controller = AppUpdateController(
      dataDirectory: tempDir,
      service: upToDate,
      now: () => now,
    );
    await controller.check();
    expect(controller.phase, AppUpdatePhase.upToDate);
    expect(controller.updateAvailable, isFalse);
    expect(controller.shouldPrompt, isFalse);

    upToDate.checkError = const AppUpdateException('服务器不可达');
    await controller.check();
    expect(controller.phase, AppUpdatePhase.error);
    expect(controller.errorMessage, '服务器不可达');

    // 静默检查失败不向用户抛错，仍保留错误信息供设置页查看。
    controller.clearError();
    expect(controller.phase, AppUpdatePhase.idle);
    now = now.add(const Duration(hours: 7));
    await controller.check(silent: true);
    expect(controller.phase, AppUpdatePhase.error);
    expect(controller.errorMessage, '服务器不可达');
    controller.dispose();
  });

  test('下载更新包并校验进度，安装后调用退出回调', () async {
    final archive = File('${tempDir.path}/lgroup-1.3.0.zip');
    await archive.writeAsBytes(<int>[1, 2, 3]);
    final service = _FakeUpdateService(downloadFile: archive);
    final installer = _FakeInstaller();
    var quitCalls = 0;
    final controller = AppUpdateController(
      dataDirectory: tempDir,
      service: service,
      installer: installer,
      onQuit: () async => quitCalls++,
    );
    await controller.check();
    final downloaded = await controller.downloadUpdate();
    expect(downloaded?.path, archive.path);
    expect(controller.phase, AppUpdatePhase.readyToInstall);
    expect(controller.receivedBytes, 3);
    expect(controller.totalBytes, 3);
    expect(controller.downloadProgress, 1.0);
    expect(controller.canAutoApply, isTrue);
    expect(controller.isRestartingFormat, isTrue);

    // 已下载时再次调用直接复用，不重复请求。
    final reused = await controller.downloadUpdate();
    expect(reused?.path, archive.path);
    expect(service.downloadCalls, 1);

    final result = await controller.installDownloaded();
    expect(result, AppUpdateApplyResult.restarting);
    expect(installer.applyCalls, 1);
    expect(quitCalls, 1);
    expect(controller.phase, AppUpdatePhase.installing);
    controller.dispose();
  });

  test('下载或安装失败进入错误状态，可重试恢复', () async {
    final service = _FakeUpdateService(
      downloadError: const AppUpdateException('下载中断'),
    );
    final controller = AppUpdateController(
      dataDirectory: tempDir,
      service: service,
    );
    await controller.check();
    final failed = await controller.downloadUpdate();
    expect(failed, isNull);
    expect(controller.phase, AppUpdatePhase.error);
    expect(controller.errorMessage, '下载中断');
    // 失败后仍保留版本信息，允许重试。
    expect(controller.shouldPrompt, isTrue);

    final archive = File('${tempDir.path}/lgroup-1.3.0.zip');
    await archive.writeAsBytes(<int>[1]);
    service
      ..downloadError = null
      ..downloadFile = archive;
    await controller.downloadUpdate();
    expect(controller.phase, AppUpdatePhase.readyToInstall);

    final failingInstaller = _FakeInstaller(
      error: const AppUpdateException('安装目录不可写'),
    );
    final installController = AppUpdateController(
      dataDirectory: tempDir,
      service: _FakeUpdateService(downloadFile: archive),
      installer: failingInstaller,
      onQuit: () async {},
    );
    await installController.check();
    await installController.downloadUpdate();
    final result = await installController.installDownloaded();
    expect(result, isNull);
    expect(installController.phase, AppUpdatePhase.error);
    expect(installController.errorMessage, '安装目录不可写');
    controller.dispose();
    installController.dispose();
  });

  test('强制更新不可稍后或跳过', () async {
    final controller = AppUpdateController(
      dataDirectory: tempDir,
      service: _FakeUpdateService(result: _availableResult(mandatory: true)),
    );
    await controller.check();
    expect(controller.mandatory, isTrue);
    controller.dismissPrompt();
    expect(controller.shouldPrompt, isTrue);
    await controller.skipVersion();
    expect(controller.skippedVersion, isNull);
    expect(controller.shouldPrompt, isTrue);
    controller.dispose();
  });

  test('启动时读取上次安装失败结果', () async {
    final updatesDir = Directory('${tempDir.path}/updates');
    await updatesDir.create(recursive: true);
    await File('${updatesDir.path}/apply_result.json').writeAsString(
      jsonEncode(<String, Object?>{'status': 'failed', 'message': '安装目录不可写'}),
    );
    final controller = AppUpdateController(
      dataDirectory: tempDir,
      service: _FakeUpdateService(),
    );
    await controller.load();
    expect(controller.phase, AppUpdatePhase.error);
    expect(controller.errorMessage, contains('安装目录不可写'));
    expect(File('${updatesDir.path}/apply_result.json').existsSync(), isFalse);
    controller.dispose();
  });

  test('自动检查尊重间隔并提示稍后', () async {
    final service = _FakeUpdateService();
    final now = DateTime(2026, 1, 1, 12);
    final controller = AppUpdateController(
      dataDirectory: tempDir,
      service: service,
      now: () => now,
    );
    await controller.check(silent: true);
    expect(service.checkCalls, 1);
    // 可用更新期间静默检查直接跳过。
    await controller.check(silent: true);
    expect(service.checkCalls, 1);

    controller.dismissPrompt();
    expect(controller.shouldPrompt, isFalse);
    // 手动检查重新展示提示。
    await controller.check();
    expect(controller.shouldPrompt, isTrue);
    expect(service.checkCalls, 2);
    controller.dispose();
  });
}
