import 'dart:io';

import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/models/quick_tool.dart';
import 'package:lgroup_app_kit/services/quick_tool_registry.dart';
import 'package:lgroup_app_kit/services/quick_tools_service.dart';
import 'package:lgroup_app_kit/widgets/quick_tools_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const String _testBuiltinId = 'builtin_test_toggle';

void main() {
  late Directory temp;
  late QuickToolsService service;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp(
      'do_builder_quick_tools_dialog_',
    );
    QuickToolRegistry.instance.registerAll(const <QuickToolProvider>[
      QuickToolProvider(
        tool: QuickTool(
          id: _testBuiltinId,
          iconKey: 'bug',
          label: '测试内置入口',
          kind: QuickToolKind.script,
          builtIn: true,
        ),
      ),
    ]);
    service = QuickToolsService(config: AppConfig(rootDirectory: temp));
    await service.addTool(
      const QuickTool(
        id: 'custom_pack',
        iconKey: 'bug',
        label: '打包调试',
        kind: QuickToolKind.script,
        scriptPath: 'D:/scripts/build.bat',
      ),
    );
  });

  tearDown(() async {
    // 落盘写入可能还没结束，Windows 上文件句柄会短暂占用临时目录，重试几次。
    for (var attempt = 0; attempt < 5; attempt++) {
      if (!await temp.exists()) {
        return;
      }
      try {
        await temp.delete(recursive: true);
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  Future<void> pumpManagerDialog(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showQuickToolsManagerDialog(context, service),
                child: const Text('打开管理'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开管理'));
    await tester.pumpAndSettle();
  }

  /// 内置入口排在前面，脚本入口在列表下方，先滚到删除按钮。
  Future<void> scrollToDeleteButton(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      find.byTooltip('删除'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
  }

  List<QuickTool> customTools() =>
      service.tools.where((tool) => tool.id == 'custom_pack').toList();

  testWidgets('删除快捷入口前先确认，取消则保留', (tester) async {
    await pumpManagerDialog(tester);
    expect(customTools(), hasLength(1));

    await scrollToDeleteButton(tester);
    await tester.tap(find.byTooltip('删除'));
    await tester.pumpAndSettle();

    expect(find.text('删除这个快捷入口？'), findsOneWidget);
    expect(customTools(), hasLength(1));

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();

    expect(find.text('删除这个快捷入口？'), findsNothing);
    expect(customTools(), hasLength(1));
  });

  testWidgets('内置入口可以移除后重新添加', (tester) async {
    await pumpManagerDialog(tester);
    const builtinId = _testBuiltinId;
    expect(service.tools.any((tool) => tool.id == builtinId), isTrue);

    await tester.tap(find.byTooltip('移除').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '移除'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();

    expect(service.tools.any((tool) => tool.id == builtinId), isFalse);
    expect(
      service.availableProviders.any((item) => item.tool.id == builtinId),
      isTrue,
    );

    await tester.scrollUntilVisible(
      find.text('可添加的内置入口'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '添加').first);
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();

    expect(service.tools.any((tool) => tool.id == builtinId), isTrue);
  });

  testWidgets('双屏入口固定为第一项，不可禁用/移除且不在候选列表', (tester) async {
    final dualId = QuickToolsService.dualScreenToolId;
    // 即使旧配置里禁用了它，也必须恒显示并排在最前。
    await service.setBuiltInEnabled(dualId, false);
    expect(service.tools.first.id, dualId);
    expect(service.isBuiltInEnabled(dualId), isTrue);
    expect(
      service.availableProviders.any((item) => item.tool.id == dualId),
      isFalse,
    );

    await service.removeTool(dualId);
    expect(service.tools.any((tool) => tool.id == dualId), isTrue);

    await pumpManagerDialog(tester);
    // 双屏与文件浏览都是固定入口，两个都不可编辑或移除。
    expect(find.text('固定入口，不可编辑或移除'), findsNWidgets(2));
  });

  testWidgets('文件浏览入口固定显示且不可关闭/移除', (tester) async {
    final filesId = QuickToolsService.filesToolId;
    await service.setBuiltInEnabled(filesId, false);
    expect(service.isBuiltInEnabled(filesId), isTrue);
    final tool = service.tools.firstWhere((item) => item.id == filesId);
    expect(tool.label, '文件浏览');
    expect(tool.kind, QuickToolKind.section);
    expect(tool.sectionId, 'files');
    expect(
      service.availableProviders.any((item) => item.tool.id == filesId),
      isFalse,
    );

    await service.removeTool(filesId);
    expect(service.tools.any((item) => item.id == filesId), isTrue);
  });

  testWidgets('确认后快捷入口才被删除', (tester) async {
    await pumpManagerDialog(tester);

    await scrollToDeleteButton(tester);
    await tester.tap(find.byTooltip('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump();
    // 落盘是真实 IO，等它跑完再断言。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();

    expect(customTools(), isEmpty);
  });
}
