import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/core/pane_placement.dart';
import 'package:lgroup_app_kit/models/pane_item.dart';

void main() {
  test('默认状态与固定/关闭/退出双屏', () {
    final pane = PanePlacementController();
    expect(pane.dualMode, isTrue);
    expect(pane.rightItem, const DiaryCalendarPaneItem());
    expect(pane.rightSectionId, isNull);

    pane.leftDockedSections.add(NavSectionId.cloud);
    pane.openSectionInRight(NavSectionId.cloud);
    expect(pane.dualMode, isTrue);
    expect(pane.rightSectionId, NavSectionId.cloud);
    expect(pane.isLeftDocked(NavSectionId.cloud), isFalse);

    pane.closeRight();
    expect(pane.rightItem, isNull);
    expect(pane.dualMode, isTrue);

    pane.exitDual();
    expect(pane.dualMode, isFalse);
    expect(pane.rightItem, isNull);
    expect(pane.leftDockedSections, isEmpty);
  });

  test('默认落右屏判定遵循 placement / 双屏可见 / 手动移到左屏', () {
    final pane = PanePlacementController();
    final satellite = navSectionFor(NavSectionId.satelliteDialog);
    expect(pane.opensInRightByDefault(satellite, dualVisible: true), isTrue);
    expect(pane.opensInRightByDefault(satellite, dualVisible: false), isFalse);

    pane.leftDockedSections.add(NavSectionId.satelliteDialog);
    expect(pane.opensInRightByDefault(satellite, dualVisible: true), isFalse);

    final diary = navSectionFor(NavSectionId.diary);
    expect(pane.opensInRightByDefault(diary, dualVisible: true), isFalse);
  });

  test('移到左屏后的右栏内容：日记回日历、支持 compact 交换、否则空态', () {
    final pane = PanePlacementController();
    expect(
      pane.rightItemAfterMoveLeft(
        movedId: NavSectionId.cloud,
        previousLeftId: NavSectionId.diary,
      ),
      const DiaryCalendarPaneItem(),
    );
    expect(
      pane.rightItemAfterMoveLeft(
        movedId: NavSectionId.cloud,
        previousLeftId: NavSectionId.library,
      ),
      const SectionPaneItem(NavSectionId.library),
    );
    expect(
      pane.rightItemAfterMoveLeft(
        movedId: NavSectionId.cloud,
        previousLeftId: NavSectionId.apps,
      ),
      isNull,
    );
    expect(
      pane.rightItemAfterMoveLeft(
        movedId: NavSectionId.cloud,
        previousLeftId: NavSectionId.cloud,
      ),
      isNull,
    );
  });
}
