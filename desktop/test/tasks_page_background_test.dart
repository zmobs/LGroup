import 'dart:io';

import 'package:dobuilder_app_kit/models/task_record.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:do_builder/screens/tasks_page.dart';
import 'package:dobuilder_app_kit/services/automation/task_scheduler.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDirectory;
  late TaskCenterService service;
  late AutomationTaskScheduler scheduler;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('tasks_page_bg_');
    service = TaskCenterService(
      storageDirectory: Directory(p.join(tempDirectory.path, 'tasks')),
    );
    // 不 initialize：那会启动周期定时器，让 pumpAndSettle 永不结束。
    // 本测试只看「执行记录」段，计划任务调度器不会被用到。
    scheduler = AutomationTaskScheduler();
  });

  tearDown(() async {
    scheduler.dispose();
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TasksPage(scheduler: scheduler, service: service),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  /// 「已完成」默认收起，展开后才能看到终态记录与筛选栏。
  Future<void> expandFinished(WidgetTester tester) async {
    await tester.tap(find.text('已完成'));
    await tester.pump();
    await tester.pump();
  }

  testWidgets('「已完成」默认收起，展开后显示记录', (tester) async {
    service.recordFinished(
      source: TaskRecordSource.quickTool,
      label: '打包成功',
      status: TaskStatus.succeeded,
    );
    await pumpPage(tester);

    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('打包成功'), findsNothing);

    await expandFinished(tester);
    expect(find.text('打包成功'), findsOneWidget);
  });

  testWidgets('成功的实时刷新默认收起，失败记录留在主列表', (tester) async {
    service.recordFinished(
      source: TaskRecordSource.dashboardRefresh,
      label: '成功刷新甲',
      status: TaskStatus.succeeded,
    );
    service.recordFinished(
      source: TaskRecordSource.dashboardRefresh,
      label: '失败刷新乙',
      status: TaskStatus.failed,
    );
    await pumpPage(tester);
    await expandFinished(tester);

    // 折叠标题与计数可见；默认收起时看不到成功记录。
    expect(find.text('系统后台'), findsOneWidget);
    expect(find.text('成功刷新甲'), findsNothing);
    // 失败记录在主列表直接可见。
    expect(find.text('失败刷新乙'), findsOneWidget);

    // 点开折叠标题，成功记录才出现。
    await tester.tap(find.text('系统后台'));
    await tester.pump();
    await tester.pump();
    expect(find.text('成功刷新甲'), findsOneWidget);
  });

  testWidgets('全是成功后台记录时不显示「无匹配」提示', (tester) async {
    service.recordFinished(
      source: TaskRecordSource.dashboardRefresh,
      label: '只有成功刷新',
      status: TaskStatus.succeeded,
    );
    await pumpPage(tester);
    await expandFinished(tester);

    expect(find.text('系统后台'), findsOneWidget);
    expect(find.textContaining('暂无记录'), findsNothing);
    expect(find.textContaining('没有已结束'), findsNothing);
  });

  testWidgets('筛选「失败」时系统后台子段不出现', (tester) async {
    service.recordFinished(
      source: TaskRecordSource.dashboardRefresh,
      label: '成功刷新丙',
      status: TaskStatus.succeeded,
    );
    service.recordFinished(
      source: TaskRecordSource.quickTool,
      label: '打包失败',
      status: TaskStatus.failed,
    );
    await pumpPage(tester);
    await expandFinished(tester);
    expect(find.text('系统后台'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, '失败 1'));
    await tester.pump();
    await tester.pump();
    expect(find.text('系统后台'), findsNothing);
    expect(find.text('打包失败'), findsOneWidget);
  });
}
