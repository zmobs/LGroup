import '../core/nav_sections.dart';

/// 双屏右栏槽位里的内容项。
///
/// 右栏是单槽、后开覆盖式：任何打开动作直接把新的 [PaneItem] 写进槽位，
/// 旧内容随之替换。右栏为空时传 null。
sealed class PaneItem {
  const PaneItem();
}

/// 右栏托管的一个分区页面（固定分区、或默认落右屏的分区）。
class SectionPaneItem extends PaneItem {
  const SectionPaneItem(this.sectionId);

  final NavSectionId sectionId;

  @override
  bool operator ==(Object other) =>
      other is SectionPaneItem && other.sectionId == sectionId;

  @override
  int get hashCode => Object.hash(SectionPaneItem, sectionId);
}

/// 日记页自带的右屏日历（与日记编辑器共享同一份页面状态）。
class DiaryCalendarPaneItem extends PaneItem {
  const DiaryCalendarPaneItem();

  @override
  bool operator ==(Object other) => other is DiaryCalendarPaneItem;

  @override
  int get hashCode => (DiaryCalendarPaneItem).hashCode;
}

/// JS 控制台：从原来的底部 dock 迁到右栏作为内置小工具。
class JsConsolePaneItem extends PaneItem {
  const JsConsolePaneItem();

  @override
  bool operator ==(Object other) => other is JsConsolePaneItem;

  @override
  int get hashCode => (JsConsolePaneItem).hashCode;
}
