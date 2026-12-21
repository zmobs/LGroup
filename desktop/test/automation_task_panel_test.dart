import 'dart:async';
import 'dart:io';

import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:do_builder/screens/tasks_page.dart';
import 'package:dobuilder_app_kit/services/automation/script_validator.dart';
import 'package:dobuilder_app_kit/services/automation/task_scheduler.dart';
import 'package:dobuilder_app_kit/widgets/automation_task_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('任务页可以切到计划任务并打开新建对话框', (tester) async {
    final tempDirectory = await tester.runAsync(
      () => Directory.systemTemp.createTemp('automation_ui_'),
    );
    expect(tempDirectory, isNotNull);
    final scheduler = AutomationTaskScheduler(
      store: AutomationTaskStore(rootDirectory: tempDirectory!),
    );
    await tester.runAsync(scheduler.initialize);
    addTearDown(() async {
      scheduler.dispose();
      await tempDirectory.delete(recursive: true);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TasksPage(scheduler: scheduler)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('计划任务'));
    await tester.pumpAndSettle();
    expect(find.text('还没有计划任务'), findsOneWidget);

    await tester.tap(find.text('新建任务').first);
    await tester.pumpAndSettle();
    expect(find.text('新建计划任务'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('新建计划任务'), findsNothing);
  });

  testWidgets('保存前发现脚本语法错误并保留对话框', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                unawaited(
                  showAutomationTaskDialog(
                    context,
                    scriptCheck: (script) async =>
                        const ScriptValidationResult.invalid(
                          'SyntaxError: bad',
                        ),
                  ),
                );
              },
              child: const Text('打开对话框'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开对话框'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextFormField).at(0), '检查库存');
    await tester.enterText(find.byType(TextFormField).at(3), 'const = ;');
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();

    expect(find.text('SyntaxError: bad'), findsOneWidget);
    expect(find.text('新建计划任务'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });
}
