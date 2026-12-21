import 'dart:io';

import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/models/git_status.dart';
import 'package:do_builder/screens/project_workspace.dart';
import 'package:dobuilder_app_kit/services/git_status_service.dart';
import 'package:dobuilder_app_kit/services/shell_service.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _FakeShellService extends ShellService {
  final List<String> openedDirectories = [];
  final List<String> openedTerminals = [];

  @override
  Future<void> openDirectory(String path) async => openedDirectories.add(path);

  @override
  Future<void> openTerminal(String path) async => openedTerminals.add(path);
}

class _NoGitStatusService extends GitStatusService {
  @override
  Future<GitStatus?> read(String projectPath, {bool force = false}) async =>
      null;
}

Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40; i++) {
    if (finder.evaluate().isNotEmpty) {
      return;
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}

void main() {
  testWidgets('opens the current project in explorer and terminal', (
    tester,
  ) async {
    late Directory directory;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_workspace_shell_',
      );
    });
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final shell = _FakeShellService();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: ProjectWorkspace(
            projectPath: directory.path,
            projectName: 'demo',
            onBack: () {},
            gitStatusService: _NoGitStatusService(),
            shellService: shell,
          ),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      find.widgetWithIcon(IconButton, Icons.folder_copy_outlined),
    );

    expect(find.byTooltip('在资源管理器中打开'), findsOneWidget);
    expect(find.byTooltip('在工程位置打开命令行'), findsOneWidget);
    // 推送入口已经移到工程列表，工作区里不再重复出现。
    expect(find.byTooltip('推送'), findsNothing);
    expect(find.byTooltip('设置远程仓库'), findsNothing);

    await tester.tap(
      find.widgetWithIcon(IconButton, Icons.folder_copy_outlined),
    );
    await tester.pump();
    expect(shell.openedDirectories, [directory.path]);

    await tester.tap(find.widgetWithIcon(IconButton, Icons.terminal_rounded));
    await tester.pump();
    expect(shell.openedTerminals, [directory.path]);
  });

  testWidgets('copies a file path from the context menu', (tester) async {
    late Directory directory;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_workspace_copy_',
      );
      await File(p.join(directory.path, 'note.txt')).writeAsString('hello');
    });
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    String? clipboardText;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final arguments = call.arguments as Map<Object?, Object?>;
        clipboardText = arguments['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: ProjectWorkspace(
            projectPath: directory.path,
            projectName: 'demo',
            onBack: () {},
            gitStatusService: _NoGitStatusService(),
            shellService: _FakeShellService(),
          ),
        ),
      ),
    );
    await _pumpUntil(tester, find.text('note.txt'));

    await tester.tap(find.text('note.txt'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('复制路径'), findsOneWidget);

    await tester.tap(find.text('复制路径'));
    await tester.pumpAndSettle();

    expect(clipboardText, p.join(directory.path, 'note.txt'));
  });
}
