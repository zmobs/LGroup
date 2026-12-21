import 'package:dobuilder_app_kit/models/diary_reminder.dart';
import 'package:dobuilder_app_kit/widgets/diary_special_footer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<Widget> buildFooter({
    List<DiaryReminder> createdReminders = const [],
  }) async {
    return MaterialApp(
      home: Scaffold(
        body: DiarySpecialFooter(
          dateKey: '2026-11-14',
          createdReminders: createdReminders,
          referenceLines: const [],
          onOpenTarget: (_) {},
        ),
      ),
    );
  }

  testWidgets('展示当天创建的提醒及其触发时间', (tester) async {
    await tester.pumpWidget(
      await buildFooter(
        createdReminders: [
          DiaryReminder(
            id: 'a',
            scheduledAt: DateTime(2026, 11, 21, 8),
            message: '交房租',
            createdAt: DateTime(2026, 11, 14, 10),
          ),
        ],
      ),
    );

    expect(find.text('已添加提醒'), findsOneWidget);
    expect(find.text('交房租'), findsOneWidget);
    expect(find.text('11月21日 08:00'), findsOneWidget);
  });

  testWidgets('完成的提醒仍展示在创建日期上', (tester) async {
    await tester.pumpWidget(
      await buildFooter(
        createdReminders: [
          DiaryReminder(
            id: 'a',
            scheduledAt: DateTime(2026, 11, 21, 8),
            message: '交房租',
            status: DiaryReminder.statusDone,
            createdAt: DateTime(2026, 11, 14, 10),
          ),
        ],
      ),
    );

    expect(find.text('交房租'), findsOneWidget);
  });

  testWidgets('没有当天创建的提醒时不展示相关行', (tester) async {
    await tester.pumpWidget(await buildFooter());

    expect(find.text('已添加提醒'), findsNothing);
  });
}
