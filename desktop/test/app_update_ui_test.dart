import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/services/update/app_update_controller.dart';
import 'package:lgroup_app_kit/services/update/app_update_installer.dart';
import 'package:lgroup_app_kit/services/update/app_update_service.dart';
import 'package:lgroup_app_kit/widgets/app_update_ui.dart';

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
      size: 2048,
      format: 'zip',
      downloadUrl: 'https://example.com/lgroup-1.3.0.zip',
      notes: '修复若干问题并优化启动速度',
      mandatory: mandatory,
      minSupportedVersion: '',
      publishedAt: 0,
    ),
    serverVersion: '1.0.0',
  );
}

class _FakeUpdateService extends AppUpdateService {
  _FakeUpdateService({required this.result, this.downloadFile});

  final AppUpdateCheckResult result;
  final File? downloadFile;

  @override
  Future<AppUpdateCheckResult> check({
    required Directory dataDirectory,
    String? serverUrl,
    String channel = 'stable',
    String skipVersion = '',
  }) async => result;

  @override
  Future<File> download({
    required AppUpdateCheckResult update,
    required Directory dataDirectory,
    void Function(int received, int? total)? onProgress,
  }) async {
    onProgress?.call(1024, 2048);
    return downloadFile!;
  }

  @override
  void close() {}
}

class _FakeInstaller extends AppUpdateInstaller {
  const _FakeInstaller();

  @override
  bool supportsAutoApply(String format) => format == 'zip';

  @override
  bool isRestartingFormat(String format) => format == 'zip';
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lgroup_update_ui_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets('非强制更新显示提示条，稍后隐藏，点击立即更新打开弹窗', (tester) async {
    final archive = File('${tempDir.path}/lgroup-1.3.0.zip')
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final controller = AppUpdateController(
      dataDirectory: tempDir,
      service: _FakeUpdateService(
        result: _availableResult(),
        downloadFile: archive,
      ),
      installer: const _FakeInstaller(),
    );
    addTearDown(controller.dispose);
    await tester.runAsync(controller.check);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: Column(
            children: <Widget>[
              AppUpdateBanner(controller: controller),
              const Expanded(child: SizedBox.expand()),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('发现新版本 v1.3.0'), findsOneWidget);
    expect(find.text('立即更新'), findsOneWidget);

    await tester.tap(find.text('立即更新'));
    await tester.pumpAndSettle();
    expect(find.text('发现新版本 v1.3.0'), findsOneWidget);
    expect(find.textContaining('修复若干问题并优化启动速度'), findsOneWidget);
    expect(find.text('跳过此版本'), findsOneWidget);
    expect(find.text('稍后'), findsNWidgets(2));

    await tester.runAsync(() async {
      await controller.downloadUpdate();
    });
    await tester.pumpAndSettle();
    expect(controller.phase, AppUpdatePhase.readyToInstall);
    expect(find.text('安装并重启'), findsOneWidget);

    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('稍后')),
    );
    await tester.pumpAndSettle();
    expect(controller.shouldPrompt, isFalse);
    expect(find.textContaining('发现新版本 v1.3.0'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('强制更新自动弹出不可关闭的弹窗，只提供立即更新', (tester) async {
    final controller = AppUpdateController(
      dataDirectory: tempDir,
      service: _FakeUpdateService(result: _availableResult(mandatory: true)),
      installer: const _FakeInstaller(),
    );
    addTearDown(controller.dispose);
    await tester.runAsync(controller.check);
    expect(controller.shouldPrompt, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: AppUpdateGate(
          controller: controller,
          child: const Scaffold(body: Center(child: Text('主界面'))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('主界面'), findsOneWidget);
    expect(find.textContaining('发现新版本 v1.3.0'), findsWidgets);
    expect(find.textContaining('必须安装'), findsOneWidget);
    expect(find.text('立即更新'), findsWidgets);
    expect(find.text('稍后'), findsNothing);
    expect(find.text('跳过此版本'), findsNothing);
    expect(find.text('关闭'), findsNothing);

    // 点遮罩不能关闭强制更新弹窗。
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.textContaining('必须安装'), findsOneWidget);
  });
}
