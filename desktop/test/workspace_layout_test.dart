import 'package:dobuilder_app_kit/core/formatters.dart';
import 'package:dobuilder_app_kit/core/workspace_layout.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('工作区标签', () {
    test('初始只有一个日记标签，标题带当天日期', () {
      final controller = WorkspaceController(
        initialDate: DateTime(2026, 11, 19),
      );

      expect(controller.groups.length, 1);
      final tab = controller.groups.single.tabs.single;
      expect(tab.kind, WorkspaceTabKind.diary);
      expect(tab.isDiary, isTrue);
      expect(tab.dateKey, '2026-11-19');
      expect(tab.title, '日记：2026-11-19');
      expect(tab.displayTitle, '日记：2026-11-19');
    });

    test('打开日期会新增日记标签并激活，重复打开只切换过去', () {
      final controller = WorkspaceController(
        initialDate: DateTime(2026, 11, 19),
      );

      controller.openDiary('2026-11-18');
      var group = controller.groups.single;
      expect(group.tabs.length, 2);
      expect(group.tabs.last.dateKey, '2026-11-18');
      expect(group.activeTabId, group.tabs.last.id);

      controller.openDiary('2026-11-18');
      expect(controller.groups.single.tabs.length, 2);

      controller.openDiary('2026-11-17');
      final ids = controller.groups.single.tabs.map((t) => t.id).toList();
      expect(ids, contains(WorkspaceController.diaryTabIdFor('2026-11-17')));
      group = controller.groups.single;
      expect(group.activeTabId, group.tabs.last.id);
      expect(group.tabs.last.displayTitle, '日记：2026-11-17');
    });

    test('formatDateKey 生成可用于日记标签的日期键', () {
      expect(formatDateKey(DateTime(2026, 11, 19)), '2026-11-19');
    });

    test('打开文件会新增标签并激活', () {
      final controller = WorkspaceController();

      controller.openFile('C:/tmp/notes.md');

      final group = controller.groups.single;
      expect(group.tabs.length, 2);
      expect(group.tabs.last.kind, WorkspaceTabKind.file);
      expect(group.tabs.last.title, 'notes.md');
      expect(group.activeTabId, group.tabs.last.id);
    });

    test('同一个文件重复打开只切换过去', () {
      final controller = WorkspaceController();

      controller.openFile('C:/tmp/notes.md');
      controller.openFile('C:/tmp/other.txt');
      controller.openFile('C:/tmp/notes.md');

      final group = controller.groups.single;
      expect(group.tabs.length, 3);
      expect(
        group.activeTabId,
        group.tabs.firstWhere((tab) => tab.title == 'notes.md').id,
      );
    });

    test('关闭标签后选中相邻标签', () {
      final controller = WorkspaceController();
      controller.openFile('C:/tmp/a.txt');
      controller.openFile('C:/tmp/b.txt');

      final group = controller.groups.single;
      final second = group.tabs.last.id;
      controller.closeTab(group.id, second);

      expect(group.tabs.length, 2);
      expect(group.activeTabId, group.tabs.last.id);
    });

    test('关闭分组里最后一个标签会让分组消失', () {
      final controller = WorkspaceController();
      controller.openFile('C:/tmp/a.txt');

      final group = controller.groups.single;
      controller.closeTab(group.id, group.tabs.last.id);

      expect(controller.groups.length, 1);
      expect(controller.groups.single.tabs.length, 1);
      expect(controller.groups.single.tabs.single.isDiary, isTrue);
    });

    test('最后一个日记标签不可关闭，多开后可以关', () {
      final controller = WorkspaceController();
      final only = controller.groups.single.tabs.single;
      expect(controller.canCloseTab(only.id), isFalse);

      controller.openDiary('2020-01-01');
      final group = controller.groups.single;
      for (final tab in group.tabs) {
        expect(controller.canCloseTab(tab.id), isTrue);
      }

      controller.closeTab(group.id, group.tabs.last.id);
      expect(controller.groups.single.tabs.length, 1);
      expect(
        controller.canCloseTab(controller.groups.single.tabs.single.id),
        isFalse,
      );
    });
  });

  group('分屏', () {
    test('拆分会在旁边生成新的分组', () {
      final controller = WorkspaceController();
      controller.openFile('C:/tmp/a.txt');

      final group = controller.groups.single;
      final tabId = group.tabs.last.id;
      controller.splitTab(
        groupId: group.id,
        tabId: tabId,
        direction: WorkspaceSplitDirection.right,
      );

      expect(controller.groups.length, 2);
      final moved = controller.groups.last;
      expect(moved.tabs.single.id, tabId);
      expect(controller.groups.first.tabs.single.isDiary, isTrue);
      expect(controller.activeGroup?.id, moved.id);
    });

    test('向左拆分时新分组排在前面', () {
      final controller = WorkspaceController();
      controller.openFile('C:/tmp/a.txt');

      final group = controller.groups.single;
      controller.splitTab(
        groupId: group.id,
        tabId: group.tabs.last.id,
        direction: WorkspaceSplitDirection.left,
      );

      expect(controller.groups.length, 2);
      expect(controller.groups.first.tabs.single.isDiary, isFalse);
      expect(controller.groups.last.tabs.single.isDiary, isTrue);
    });

    test('标签可以在分组之间移动', () {
      final controller = WorkspaceController();
      controller.openFile('C:/tmp/a.txt');

      final first = controller.groups.single;
      final tabId = first.tabs.last.id;
      controller.splitTab(
        groupId: first.id,
        tabId: tabId,
        direction: WorkspaceSplitDirection.right,
      );

      final second = controller.groups.last;
      controller.moveTab(
        tabId: tabId,
        fromGroupId: second.id,
        toGroupId: first.id,
      );

      // 源分组被搬空后自动合并，只剩一个分组。
      expect(controller.groups.length, 1);
      expect(controller.groups.single.tabs.length, 2);
      expect(controller.groups.single.tabs.last.id, tabId);
    });

    test('分组被清空后与兄弟合并', () {
      final controller = WorkspaceController();
      controller.openFile('C:/tmp/a.txt');

      final first = controller.groups.single;
      final tabId = first.tabs.last.id;
      controller.splitTab(
        groupId: first.id,
        tabId: tabId,
        direction: WorkspaceSplitDirection.right,
      );

      final second = controller.groups.last;
      controller.closeTab(second.id, tabId);

      expect(controller.groups.length, 1);
      expect(controller.groups.single.tabs.length, 1);
      expect(controller.groups.single.tabs.single.isDiary, isTrue);
    });

    test('上下拆分产生纵向布局', () {
      final controller = WorkspaceController();
      controller.openFile('C:/tmp/a.txt');

      final group = controller.groups.single;
      controller.splitTab(
        groupId: group.id,
        tabId: group.tabs.last.id,
        direction: WorkspaceSplitDirection.down,
      );

      final root = controller.root;
      expect(root, isA<WorkspaceSplitNode>());
      expect((root as WorkspaceSplitNode).axis, Axis.vertical);
    });
  });

  group('未保存标记', () {
    test('可以标记与清除', () {
      final controller = WorkspaceController();
      controller.openFile('C:/tmp/a.txt');
      final tabId = controller.groups.single.tabs.last.id;

      expect(controller.isDirty(tabId), isFalse);
      controller.setDirty(tabId, true);
      expect(controller.isDirty(tabId), isTrue);
      controller.setDirty(tabId, false);
      expect(controller.isDirty(tabId), isFalse);
    });

    test('关闭标签会清掉未保存标记', () {
      final controller = WorkspaceController();
      controller.openFile('C:/tmp/a.txt');
      final group = controller.groups.single;
      final tabId = group.tabs.last.id;
      controller.setDirty(tabId, true);

      controller.closeTab(group.id, tabId);

      expect(controller.isDirty(tabId), isFalse);
    });
  });
}
