/// 侧栏导航测试的辅助。
///
/// 侧栏是平铺的：所有分区始终可见，集成测试直接 `tap(find.text('保险箱'))`
/// 即可，不需要先展开分组。只在 AppSidebar 内查找，避免误命中页面内容里同名的标题。
library;

import 'package:dobuilder_app_kit/core/nav_sections.dart';
import 'package:dobuilder_app_kit/widgets/app_sidebar.dart';
import 'package:flutter_test/flutter_test.dart';

/// 推进有限帧。
///
/// 主页面上有持续动画（进度指示等），`pumpAndSettle` 等不到静止会直接超时，
/// 这里按固定帧数推进，和 `test/vault_unlock_test.dart` 的 `_pumpFrames` 保持一致。
Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 点击侧栏里的 [id]。
Future<void> tapSidebarSection(WidgetTester tester, NavSectionId id) async {
  final section = kNavSections.firstWhere((item) => item.id == id);
  final tile = find.descendant(
    of: find.byType(AppSidebar),
    matching: find.text(section.title),
  );
  await tester.tap(tile.first);
  await _pumpFrames(tester);
}
