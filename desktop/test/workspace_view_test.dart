import 'package:dobuilder_app_kit/core/formatters.dart';
import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/core/workspace_layout.dart';
import 'package:dobuilder_app_kit/widgets/workspace_view.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(
  WorkspaceController controller, {
  DateTime? today,
  ValueChanged<WorkspaceTab>? onCopyPath,
  ValueChanged<String>? onAddToLibrary,
  Future<bool> Function(String path)? isPathInLibrary,
}) {
  return MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: Scaffold(
      body: SizedBox(
        width: 900,
        height: 600,
        child: WorkspaceView(
          controller: controller,
          today: today,
          onCopyPath: onCopyPath,
          onAddToLibrary: onAddToLibrary,
          isPathInLibrary: isPathInLibrary,
          builder: (tab) => Center(child: Text(tab.isDiary ? '日记内容' : '文件内容')),
        ),
      ),
    ),
  );
}

Material _tabMaterial(WidgetTester tester, Finder title) {
  return tester.widget<Material>(
    find.ancestor(of: title, matching: find.byType(Material)).first,
  );
}

void main() {
  testWidgets('标签栏展示日记与文件，点击可以切换内容', (tester) async {
    final controller = WorkspaceController();
    controller.openFile('C:/tmp/a.txt');

    await tester.pumpWidget(_host(controller));
    await tester.pump();

    final diaryTitle = '日记：${formatDateKey(DateTime.now())}';
    expect(find.text(diaryTitle), findsOneWidget);
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('文件内容'), findsOneWidget);

    await tester.tap(find.text(diaryTitle));
    await tester.pump();

    expect(find.text('日记内容'), findsOneWidget);
  });

  testWidgets('当天日记未选中时高亮，选中后收敛为统一强调', (tester) async {
    final today = DateTime(2000, 1, 1);
    final controller = WorkspaceController(initialDate: today);
    controller.openFile('C:/tmp/a.txt');

    await tester.pumpWidget(_host(controller, today: today));
    await tester.pump();

    final scheme = buildAppTheme(Brightness.light).colorScheme;
    final diaryTitle = find.text('日记：2000-01-01');
    expect(
      _tabMaterial(tester, diaryTitle).color,
      scheme.primaryContainer.withValues(alpha: 0.45),
    );

    await tester.tap(diaryTitle);
    await tester.pump();
    expect(_tabMaterial(tester, diaryTitle).color, scheme.surface);
  });

  testWidgets('文件标签按扩展名显示图标并带轻量底色', (tester) async {
    final controller = WorkspaceController();
    controller.openFile('C:/tmp/photo.png');
    final group = controller.activeGroup!;
    controller.focusTab(group.id, group.tabs.first.id);

    await tester.pumpWidget(_host(controller));
    await tester.pump();

    expect(find.byIcon(Icons.image_outlined), findsOneWidget);
    expect(find.byIcon(Icons.description_outlined), findsNothing);

    final scheme = buildAppTheme(Brightness.light).colorScheme;
    expect(
      _tabMaterial(tester, find.text('photo.png')).color,
      scheme.surface.withValues(alpha: 0.55),
    );
  });

  testWidgets('把文件标签拖到左边缘会拆出第二栏', (tester) async {
    final controller = WorkspaceController();
    controller.openFile('C:/tmp/a.txt');

    await tester.pumpWidget(_host(controller));
    await tester.pump();

    expect(controller.groups.length, 1);

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('a.txt')),
    );
    await tester.pump();
    await gesture.moveTo(const Offset(20, 320));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(controller.groups.length, 2);
    expect(controller.groups.first.tabs.single.title, 'a.txt');
    expect(controller.groups.last.tabs.single.isDiary, isTrue);
  });

  testWidgets('拖到分组中间会把标签并进去', (tester) async {
    final controller = WorkspaceController();
    controller.openFile('C:/tmp/a.txt');

    await tester.pumpWidget(_host(controller));
    await tester.pump();

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('a.txt')),
    );
    await tester.pump();
    await gesture.moveTo(const Offset(450, 320));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(controller.groups.length, 1);
    expect(controller.groups.single.tabs.length, 2);
  });

  testWidgets('日记标签多开时可通过右键菜单分屏', (tester) async {
    final controller = WorkspaceController();
    controller.openDiary('2000-01-01');
    final splitTabId = controller.activeGroup!.activeTab!.id;

    await tester.pumpWidget(_host(controller));
    await tester.pump();

    await tester.tap(find.text('日记：2000-01-01'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();

    expect(find.text('在右侧分屏打开'), findsOneWidget);
    expect(find.text('在下侧分屏打开'), findsOneWidget);

    await tester.tap(find.text('在右侧分屏打开'));
    await tester.pumpAndSettle();

    expect(controller.groups.length, 2);
    expect(controller.root, isA<WorkspaceSplitNode>());
    expect((controller.root as WorkspaceSplitNode).axis, Axis.horizontal);
    expect(controller.groups.first.tabs.single.isDiary, isTrue);
    expect(controller.groups.last.tabs.single.id, splitTabId);
  });

  testWidgets('分组只有一个日记标签时不显示分屏入口', (tester) async {
    final controller = WorkspaceController();

    await tester.pumpWidget(_host(controller));
    await tester.pump();

    await tester.tap(
      find.text('日记：${formatDateKey(DateTime.now())}'),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();

    expect(find.text('关闭标签'), findsNothing);
    expect(find.text('在右侧分屏打开'), findsNothing);
    expect(find.text('在下侧分屏打开'), findsNothing);
  });

  testWidgets('文件标签右键在已加入资料库时只保留复制路径', (tester) async {
    final controller = WorkspaceController();
    controller.openFile('C:/tmp/report.pdf');
    final tabPath = controller.activeGroup!.tabs.last.path!;
    final copied = <String>[];

    await tester.pumpWidget(
      _host(
        controller,
        onCopyPath: (tab) => copied.add(tab.path!),
        onAddToLibrary: (_) {},
        isPathInLibrary: (path) async => true,
      ),
    );
    await tester.pump();

    await tester.tap(find.text('report.pdf'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();

    expect(find.text('复制路径'), findsOneWidget);
    expect(find.text('加入资料库'), findsNothing);

    await tester.tap(find.text('复制路径'));
    await tester.pumpAndSettle();
    expect(copied, [tabPath]);
  });

  testWidgets('普通文件标签也显示加入资料库', (tester) async {
    final controller = WorkspaceController();
    controller.openFile('C:/tmp/notes.md');
    final tabPath = controller.activeGroup!.tabs.last.path!;
    final added = <String>[];

    await tester.pumpWidget(
      _host(
        controller,
        onAddToLibrary: added.add,
        isPathInLibrary: (path) async => false,
      ),
    );
    await tester.pump();

    await tester.tap(find.text('notes.md'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();

    expect(find.text('加入资料库'), findsOneWidget);
    await tester.tap(find.text('加入资料库'));
    await tester.pumpAndSettle();
    expect(added, [tabPath]);
  });
}
