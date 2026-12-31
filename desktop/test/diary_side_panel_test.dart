import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/models/diary_library_reference.dart';
import 'package:lgroup_app_kit/models/diary_reminder.dart';
import 'package:lgroup_app_kit/widgets/diary_side_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host({
  required double height,
  List<DiaryLibraryReference> references = const [],
  List<DiaryReminder> reminders = const [],
  VoidCallback? onAddReminder,
  VoidCallback? onGoToday,
  DateTime? today,
  DateTime? selectedDate,
}) {
  final now = DateTime(2026, 11, 12);
  return MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 320,
          height: height,
          child: DiarySidePanel(
            month: now,
            selectedDate: selectedDate ?? now,
            today: today ?? now,
            entryDates: const {'2026-11-12'},
            reminderDates: const {'2026-11-12'},
            loading: false,
            onSelectDate: (_) {},
            onPreviousMonth: () {},
            onNextMonth: () {},
            onAddFiles: () {},
            onGoToday: onGoToday ?? () {},
            libraryReferences: references,
            reminders: reminders,
            onAddReminder: onAddReminder,
          ),
        ),
      ),
    ),
  );
}

DiaryLibraryReference _reference(int index) {
  return DiaryLibraryReference(
    itemId: 'item_$index',
    label: 'file$index.txt',
    target: 'library://item/item_$index',
    item: null,
  );
}

Future<void> _pumpPanel(WidgetTester tester, Widget panel) async {
  tester.view.physicalSize = const Size(1200, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(panel);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('gives upper sections the remaining height when no references', (
    tester,
  ) async {
    await _pumpPanel(tester, _host(height: 760));

    final upper = tester.getSize(find.byType(SingleChildScrollView).first);
    expect(upper.height, greaterThan(580));

    expect(find.text('引用'), findsOneWidget);
    expect(find.text('这一天还没有引用，点击右上角 + 导入文件'), findsOneWidget);
    expect(find.byKey(const ValueKey('diary-reference-list')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('caps the reference list instead of taking half the panel', (
    tester,
  ) async {
    await _pumpPanel(
      tester,
      _host(
        height: 760,
        references: [_reference(1), _reference(2), _reference(3)],
      ),
    );

    final upper = tester.getSize(find.byType(SingleChildScrollView).first);
    expect(upper.height, greaterThan(450));

    final list = tester.getSize(
      find.byKey(const ValueKey('diary-reference-list')),
    );
    expect(list.height, lessThanOrEqualTo(190));
    expect(list.height, greaterThan(90));
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows a single back-to-today button with today date', (
    tester,
  ) async {
    var goTodayCalls = 0;
    await _pumpPanel(
      tester,
      _host(
        height: 760,
        selectedDate: DateTime(2026, 11, 10),
        today: DateTime(2026, 11, 12),
        onGoToday: () => goTodayCalls++,
      ),
    );

    final button = find.widgetWithText(FilledButton, '回到今天：2026 年 11 月 12 日');
    expect(button, findsOneWidget);
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(goTodayCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disables the back-to-today button when already on today', (
    tester,
  ) async {
    await _pumpPanel(
      tester,
      _host(
        height: 760,
        selectedDate: DateTime(2026, 11, 12),
        today: DateTime(2026, 11, 12),
      ),
    );

    final button = find.widgetWithText(FilledButton, '回到今天：2026 年 11 月 12 日');
    expect(button, findsOneWidget);
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('still lays out without overflow in a short panel', (
    tester,
  ) async {
    await _pumpPanel(
      tester,
      _host(height: 360, references: [_reference(1), _reference(2)]),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('引用'), findsOneWidget);
  });

  testWidgets('reminder section sits under references and supports multiple', (
    tester,
  ) async {
    var addCalls = 0;
    await _pumpPanel(
      tester,
      _host(
        height: 760,
        references: [_reference(1)],
        reminders: [
          DiaryReminder(
            id: 'r1',
            scheduledAt: DateTime(2026, 11, 12, 8),
            message: '交房租',
            pageId: 'pg_page_a',
          ),
          DiaryReminder(
            id: 'r2',
            scheduledAt: DateTime(2026, 11, 13, 20),
            message: '写周报',
            pageId: 'pg_page_a',
          ),
        ],
        onAddReminder: () => addCalls++,
      ),
    );

    expect(find.text('提醒'), findsOneWidget);
    expect(find.text('挂在当前这一页'), findsOneWidget);
    expect(find.byKey(const ValueKey('diary-reminder-list')), findsOneWidget);
    expect(find.text('交房租'), findsOneWidget);
    expect(find.text('写周报'), findsOneWidget);

    final referenceTop = tester.getTopLeft(find.text('引用')).dy;
    final reminderTop = tester.getTopLeft(find.text('提醒')).dy;
    expect(reminderTop, greaterThan(referenceTop));

    await tester.tap(find.byTooltip('新增提醒'));
    await tester.pumpAndSettle();
    expect(addCalls, 1);
    expect(tester.takeException(), isNull);
  });
}
