import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/reminder_sources.dart';
import 'package:lgroup_app_kit/models/diary_reminder.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/reminder_detail_dialog.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/reminder_list.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart';

ReminderListItem _item({
  required ReminderItemKind kind,
  required DiaryReminder reminder,
}) {
  return ReminderListItem(
    key: 'reminder:${reminder.id}',
    kind: kind,
    state: ReminderItemState.awaiting,
    title: reminder.message,
    detail: reminder.isNotice ? reminder.body : '',
    sender: ReminderSenderCatalog.resolve(reminder.sender, reminder.source),
    sourceRaw: reminder.source,
    sourceLabel: ReminderSourceCatalog.resolve(reminder.source).displayLabel,
    scopeLabel: '未限制',
    triggerLabel: reminder.isNotice ? '投递即触发' : '今天 18:00',
    deliveryLabel: reminder.isNotice ? '—' : '默认',
    momentLabel: '今天 10:00',
    sortAt: reminder.scheduledAt,
    reminder: reminder,
  );
}

Future<void> _open(WidgetTester tester, ReminderListItem item) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showReminderDetail(context, item: item),
            child: const Text('打开详情'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开详情'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('通知详情按邮件样式展示标题、发信人、正文与元信息', (tester) async {
    final reminder = DiaryReminder(
      id: 'notice-1',
      scheduledAt: DateTime(2026, 12, 30, 10),
      message: '构建失败 #57',
      kind: ReminderKind.notice,
      source: 'build-watch',
      body: '主分支构建在测试阶段失败，日志已附在工程页。',
      createdAt: DateTime(2026, 12, 30, 10),
    );
    await _open(tester, _item(kind: ReminderItemKind.notice, reminder: reminder));

    expect(find.text('信息详情'), findsOneWidget);
    expect(find.text('构建失败 #57'), findsOneWidget);
    expect(find.text('主分支构建在测试阶段失败，日志已附在工程页。'), findsOneWidget);
    expect(find.text('构建守望'), findsWidgets);
    expect(find.text('详细信息'), findsOneWidget);
    expect(find.text('投递即触发'), findsWidgets);
    expect(find.text('完成'), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
  });

  testWidgets('定时信息详情提供稍后、顺延与编辑入口', (tester) async {
    final reminder = DiaryReminder(
      id: 'timer-1',
      scheduledAt: DateTime(2026, 12, 30, 18),
      message: '交周报',
      source: 'manual',
      createdAt: DateTime(2026, 12, 29, 9),
    );
    await _open(tester, _item(kind: ReminderItemKind.timer, reminder: reminder));

    expect(find.text('交周报'), findsOneWidget);
    expect(find.text('稍后 10 分钟'), findsOneWidget);
    expect(find.text('顺延 1 天'), findsOneWidget);
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
  });
}
