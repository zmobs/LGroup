import '../models/pane_item.dart';
import 'nav_sections.dart';

/// 双屏左右落屏与右栏单槽状态的统一模型。
///
/// 状态只有三份：是否开启双屏、右栏当前内容、哪些默认落右屏的分区被用户
/// 主动移回了左屏。侧栏切换、拖拽固定、页头菜单、快捷入口「双屏」都只改
/// 这一份状态，避免各入口各自维护 `_dualMode` / `_rightItem` / 落屏集合。
class PanePlacementController {
  PanePlacementController({
    this.dualMode = true,
    this.rightItem = const DiaryCalendarPaneItem(),
  });

  /// 双屏总开关；窗口太窄只做临时折叠，不改这个值。
  bool dualMode;

  /// 右栏单槽当前内容；null 表示右栏空态。
  PaneItem? rightItem;

  /// 本次会话中被用户主动移到左屏的默认落右屏分区（覆盖默认落屏）。
  final Set<NavSectionId> leftDockedSections = <NavSectionId>{};

  /// 右栏当前是否为某个分区页面；不是分区页（日历/控制台/空态）时为 null。
  NavSectionId? get rightSectionId {
    final item = rightItem;
    return item is SectionPaneItem ? item.sectionId : null;
  }

  bool isLeftDocked(NavSectionId id) => leftDockedSections.contains(id);

  /// 设置右栏内容；若放的是分区页，同时清掉它的「已移到左屏」覆盖标记。
  void setRightItem(PaneItem? item) {
    rightItem = item;
    if (item is SectionPaneItem) {
      leftDockedSections.remove(item.sectionId);
    }
  }

  /// 固定/打开某个分区到右栏（同时开启双屏）。
  void openSectionInRight(NavSectionId id) {
    dualMode = true;
    setRightItem(SectionPaneItem(id));
  }

  /// 开启双屏并放入指定右栏内容。
  void enableDual(PaneItem? item) {
    dualMode = true;
    setRightItem(item);
  }

  /// 退出双屏：右栏整体隐藏，内容与左屏覆盖标记一起清空。
  void exitDual() {
    dualMode = false;
    rightItem = null;
    leftDockedSections.clear();
  }

  /// 主动关闭右栏当前内容，双屏开关保持开启。
  void closeRight() {
    setRightItem(null);
  }

  /// 分区默认落右屏是否生效：默认落右屏 + 双屏可见 + 未被用户移到左屏。
  bool opensInRightByDefault(NavSection section, {required bool dualVisible}) =>
      section.placement == PanePlacement.right &&
      dualVisible &&
      !leftDockedSections.contains(section.id);

  /// 把右栏分区移到左屏后，右栏应显示什么。
  ///
  /// 左栏原分区是日记时回到日历；原分区支持 compact 时左右交换；否则不把
  /// 未适配窄栏的页面塞进右屏，右栏回到空态。
  PaneItem? rightItemAfterMoveLeft({
    required NavSectionId movedId,
    required NavSectionId previousLeftId,
  }) {
    if (previousLeftId == NavSectionId.diary) {
      return const DiaryCalendarPaneItem();
    }
    if (previousLeftId == movedId) {
      return null;
    }
    return navSectionFor(previousLeftId).supportsCompactPane
        ? SectionPaneItem(previousLeftId)
        : null;
  }
}
