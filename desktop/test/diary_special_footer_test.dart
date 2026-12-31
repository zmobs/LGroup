import 'package:lgroup_app_kit/widgets/diary_special_footer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<Widget> buildFooter({List<String> referenceLines = const []}) async {
    return MaterialApp(
      home: Scaffold(
        body: DiarySpecialFooter(
          dateKey: '2026-11-14',
          referenceLines: referenceLines,
          onOpenTarget: (_) {},
        ),
      ),
    );
  }

  testWidgets('底部只读区不再展示提醒，只剩引用', (tester) async {
    await tester.pumpWidget(
      await buildFooter(
        referenceLines: const ['[报告](library://item/3f2a9c4b7d6e8f10)'],
      ),
    );

    expect(find.text('提醒与引用'), findsNothing);
    expect(find.text('引用'), findsOneWidget);
    expect(find.text('报告'), findsOneWidget);
    expect(find.text('已添加提醒'), findsNothing);
  });

  testWidgets('空引用时底部不出现提醒行', (tester) async {
    await tester.pumpWidget(await buildFooter());

    expect(find.text('已添加提醒'), findsNothing);
    expect(find.text('交房租'), findsNothing);
  });
}
