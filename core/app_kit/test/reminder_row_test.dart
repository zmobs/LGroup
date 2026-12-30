import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/reminder_sources.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/reminder_list.dart';

ReminderListItem _item(ReminderItemState state) {
  return ReminderListItem(
    key: 'reminder:r1',
    kind: ReminderItemKind.timer,
    state: state,
    title: '写周报',
    sender: ReminderSenderCatalog.resolve(null, 'diary'),
    sourceRaw: 'diary',
    sourceLabel: '日记',
    scopeLabel: '未限制',
    triggerLabel: '今天 20:00',
    deliveryLabel: '默认',
    momentLabel: '今天 09:00',
  );
}

void main() {
  testWidgets('整行只有一个点击区：点发信人区域也打开信息详情', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReminderRow(
            item: _item(ReminderItemState.awaiting),
            onTap: () => opened++,
          ),
        ),
      ),
    );

    await tester.tap(find.text('日记'));
    await tester.pump();

    expect(opened, 1);
  });

  testWidgets('待确认行默认显示状态标签和加粗主题，hover 才出现完成动作', (tester) async {
    var actioned = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReminderRow(
            item: _item(ReminderItemState.awaiting),
            onTap: () {},
            primaryLabel: '完成',
            onPrimaryAction: () => actioned++,
          ),
        ),
      ),
    );

    expect(find.text('待确认'), findsOneWidget);
    expect(find.text('写周报'), findsOneWidget);
    expect(find.byTooltip('完成'), findsNothing);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.text('写周报')));
    await tester.pumpAndSettle();

    expect(find.byTooltip('完成'), findsOneWidget);
    await tester.tap(find.byTooltip('完成'));
    await tester.pump();
    expect(actioned, 1);
  });
}
