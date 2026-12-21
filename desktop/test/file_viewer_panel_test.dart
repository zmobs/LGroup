import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/project_file_service.dart';
import 'package:dobuilder_app_kit/widgets/code_editor.dart';
import 'package:dobuilder_app_kit/widgets/file_editor_session.dart';
import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/widgets/file_viewer_panel.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 4x4 纯色 PNG，用于渲染图片内容区。
const String _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAAXNSR0IArs4c6QAAAARn'
    'QU1BAACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAASSURBVBhXY9CoOPEfGTOQ'
    'LgAABMcmcQ8A1zYAAAAASUVORK5CYII=';

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp(
      'do_builder_file_viewer_',
    );
  });

  tearDown(() async {
    // 图片可能还在读取中，Windows 上文件句柄未释放时删不掉，稍后重试。
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        if (await tempDirectory.exists()) {
          await tempDirectory.delete(recursive: true);
        }
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  /// 测试体内做真实文件 IO 必须放进 `runAsync`，否则会被假异步挂住。
  Future<String> writeImage(WidgetTester tester) async {
    final file = File('${tempDirectory.path}${Platform.pathSeparator}shot.png');
    await tester.runAsync(() => file.writeAsBytes(base64Decode(_pngBase64)));
    return file.path;
  }

  /// 真实 IO 需要在假异步之外推进，图片才会读完。
  Future<void> settleIo(WidgetTester tester) async {
    for (var round = 0; round < 6; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pump();
  }

  /// 文本内容区的右键菜单走 TextField 的 contextMenuBuilder，这里直接构建出来检查条目。
  Future<void> openTextMenu(WidgetTester tester) async {
    final field = tester.widget<TextField>(find.byType(TextField).first);
    final editable = tester.state<EditableTextState>(
      find.byType(EditableText).first,
    );
    final menu = field.contextMenuBuilder!(
      tester.element(find.byType(TextField).first),
      editable,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(body: Center(child: menu)),
      ),
    );
    await tester.pumpAndSettle();
    // 放不下的条目会收进「更多」溢出菜单，先展开。
    final overflowButton = find.byIcon(Icons.more_vert);
    if (overflowButton.evaluate().isNotEmpty) {
      await tester.tap(overflowButton);
      await tester.pumpAndSettle();
    }
  }

  Future<void> pumpPanel(
    WidgetTester tester,
    String path, {
    ValueChanged<String>? onAddToLibrary,
    Future<bool> Function(String path)? isPathInLibrary,
  }) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: FileViewerPanel(
            session: FileEditorSession(path),
            onAddToLibrary: onAddToLibrary,
            isPathInLibrary: isPathInLibrary,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('用户确认以文本打开的未知文件能在面板里编辑', (tester) async {
    late File file;
    await tester.runAsync(() async {
      file = File('${tempDirectory.path}${Platform.pathSeparator}secret.token');
      await file.writeAsString('token: demo\n');
    });
    ProjectFileService.acceptTextFile(file.path);

    await pumpPanel(tester, file.path);
    await settleIo(tester);

    expect(find.text('该文件不是支持的文本或图片格式'), findsNothing);
    expect(find.byType(CodeEditor), findsOneWidget);
    final editor = tester.widget<CodeEditor>(find.byType(CodeEditor));
    expect(editor.controller.text, 'token: demo\n');
  });

  testWidgets('文件查看面板提供放大到主显示区域的按钮', (tester) async {
    String? requestedPath;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: FileViewerPanel(
            session: FileEditorSession('unsupported-file.xyz'),
            onClose: () {},
            onRequestMaximize: (path) => requestedPath = path,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('该文件不是支持的文本或图片格式'), findsOneWidget);
    expect(find.byTooltip('在主显示区域打开'), findsOneWidget);
    await tester.tap(find.byTooltip('在主显示区域打开'));
    await tester.pump();

    expect(requestedPath, 'unsupported-file.xyz');
  });

  testWidgets('图片内容区右键可以复制文件路径', (tester) async {
    final path = await writeImage(tester);
    String? clipboardText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboardText = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await pumpPanel(
      tester,
      path,
      onAddToLibrary: (_) {},
      isPathInLibrary: (_) async => true,
    );
    await settleIo(tester);

    await tester.tap(find.byType(Image), buttons: kSecondaryButton);
    await tester.pumpAndSettle();

    // 已经在资料库里的图片不再给出「加入资料库」。
    expect(find.text('加入资料库'), findsNothing);
    await tester.tap(find.text('复制文件路径'));
    await tester.pumpAndSettle();
    expect(clipboardText, path);
  });

  testWidgets('未加入资料库的图片右键仍显示加入资料库', (tester) async {
    final path = await writeImage(tester);
    final added = <String>[];

    await pumpPanel(
      tester,
      path,
      onAddToLibrary: added.add,
      isPathInLibrary: (_) async => false,
    );
    await settleIo(tester);

    await tester.tap(find.byType(Image), buttons: kSecondaryButton);
    await tester.pumpAndSettle();

    expect(find.text('复制文件路径'), findsOneWidget);
    expect(find.text('加入资料库'), findsOneWidget);
    await tester.tap(find.text('加入资料库'));
    await tester.pumpAndSettle();
    expect(added, [path]);
  });

  testWidgets('文本内容区右键菜单可以加入资料库', (tester) async {
    late File file;
    await tester.runAsync(() async {
      file = File('${tempDirectory.path}${Platform.pathSeparator}notes.md');
      await file.writeAsString('# 标题\n正文\n');
    });
    final added = <String>[];

    await pumpPanel(
      tester,
      file.path,
      onAddToLibrary: added.add,
      isPathInLibrary: (_) async => false,
    );
    await settleIo(tester);

    await openTextMenu(tester);

    expect(find.text('复制文件路径'), findsOneWidget);
    expect(find.text('加入资料库'), findsOneWidget);
    await tester.tap(find.text('加入资料库'));
    await tester.pumpAndSettle();
    expect(added, [file.path]);
  });

  testWidgets('文本内容区在已加入资料库时不再给出加入资料库', (tester) async {
    late File file;
    await tester.runAsync(() async {
      file = File('${tempDirectory.path}${Platform.pathSeparator}notes.md');
      await file.writeAsString('# 标题\n');
    });

    await pumpPanel(
      tester,
      file.path,
      onAddToLibrary: (_) {},
      isPathInLibrary: (_) async => true,
    );
    await settleIo(tester);

    await openTextMenu(tester);

    expect(find.text('复制文件路径'), findsOneWidget);
    expect(find.text('加入资料库'), findsNothing);
  });
}
