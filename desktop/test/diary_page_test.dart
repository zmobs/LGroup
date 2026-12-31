import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/data/diary_meta_database.dart';
import 'package:lgroup_app_kit/data/diary_pages.dart' as pages;
import 'package:lgroup_app_kit/data/diary_repair.dart';
import 'package:lgroup_app_kit/data/diary_repository.dart';
import 'package:lgroup_app_kit/data/diary_segment_docs.dart';
import 'package:lgroup_app_kit/data/diary_tag_repository.dart';
import 'package:lgroup_app_kit/data/diary_variable_repository.dart';
import 'package:lgroup/screens/diary_page.dart';
import 'package:lgroup/screens/diary_tag_dialogs.dart';
import 'package:lgroup/screens/diary_variable_dialogs.dart';
import 'package:lgroup_app_kit/widgets/diary_variable_changes_bar.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/info_editor_dialog.dart';
import 'package:lgroup_app_kit/modules/task/records/task_center_service.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/widgets/diary_attachment_image.dart';
import 'package:lgroup_app_kit/widgets/diary_page_tabs.dart';
import 'package:lgroup_app_kit/widgets/diary_side_panel.dart';
import 'package:lgroup_app_kit/widgets/diary_special_footer.dart';
import 'package:lgroup_app_kit/widgets/month_calendar.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 4x4 纯色 PNG，用于测试日记附件的内置预览。
const String _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAAXNSR0IArs4c6QAAAARn'
    'QU1BAACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAASSURBVBhXY9CoOPEfGTOQ'
    'LgAABMcmcQ8A1zYAAAAASUVORK5CYII=';

/// 内存版日记仓库：页模型（[loadDay] / [saveDay]）与正文读写都留在内存里。
///
/// 页模型（`b813db3` 之后）界面会同时读 `contentFor`（拼装正文）与 `loadDay`
/// （页列表、标签），写回也走 `save` / `saveDay`。只覆写 `contentFor` 会让界面
/// 拿到空页，而且基类这些方法都会走**跨用例共享的静态日期锁**，真实 IO 在
/// widget 测试的假异步里收不了尾时会把后续用例全部锁死，所以这里把用得到的
/// 读写全部换成内存实现，不碰磁盘。
class _FakeDiaryRepository extends DiaryRepository {
  _FakeDiaryRepository(super.directory);

  /// 日期 → 当天正文。多页时是页标记拼装形态，与真实仓库 `contentFor` 一致。
  final Map<String, String> entries = {};
  bool failSave = false;
  final Map<String, Completer<void>> _gates = {};

  /// 让某一天的读取挂起，直到 [releaseGate]；用于模拟慢磁盘。
  Completer<void> gateFor(String dateKey) =>
      _gates[dateKey] ??= Completer<void>();

  void releaseGate(String dateKey) {
    final gate = _gates[dateKey];
    if (gate != null && !gate.isCompleted) {
      gate.complete();
    }
  }

  Future<void> _awaitGate(String dateKey) async {
    final gate = _gates[dateKey];
    if (gate != null) {
      await gate.future;
    }
  }

  List<pages.DiaryPage> _pagesFor(String dateKey) {
    final content = entries[dateKey] ?? '';
    if (content.trim().isEmpty) {
      return const [pages.DiaryPage(id: '', title: '', body: '')];
    }
    return pages.DiaryPages.split(content);
  }

  Future<void> _write(String dateKey, String content) async {
    if (failSave) {
      throw const FileSystemException('磁盘不可写');
    }
    if (content.trim().isEmpty) {
      entries.remove(dateKey);
    } else {
      entries[dateKey] = content;
    }
  }

  @override
  Future<String> contentFor(String dateKey) async {
    await _awaitGate(dateKey);
    return entries[dateKey] ?? '';
  }

  @override
  Future<pages.DiaryDay> loadDay(String dateKey) async {
    await _awaitGate(dateKey);
    return pages.DiaryDay(dateKey: dateKey, pages: _pagesFor(dateKey));
  }

  @override
  Future<void> saveDay(String dateKey, pages.DiaryDay day) =>
      _write(dateKey, pages.DiaryPages.join(day.pages));

  @override
  Future<void> save(String dateKey, String content) => _write(dateKey, content);

  @override
  Future<String?> updateContent(
    String dateKey,
    String Function(String content) transform,
  ) async {
    final content = entries[dateKey] ?? '';
    final updated = transform(content);
    if (updated == content) {
      return null;
    }
    await _write(dateKey, updated);
    return updated;
  }

  @override
  Future<Set<String>> entryDates() async => {
    for (final entry in entries.entries)
      if (entry.value.trim().isNotEmpty) entry.key,
  };

  // 一天的对账、资料条目统计、旧格式迁移都在磁盘上做，内存仓库没有这些；
  // 返回空结果让页面按「本来就没有」处理，用例只验证界面行为。
  @override
  Future<DiaryRepairReport> repairDate(String dateKey) async =>
      const DiaryRepairReport();

  @override
  Future<Map<String, SegmentDocStats>> segmentDocStatsForDate(
    String dateKey,
  ) async => const <String, SegmentDocStats>{};

  @override
  Future<bool> segmentHasExtraDocs(String dateKey, String segmentId) async =>
      false;

  @override
  Future<String?> dateKeyForSegment(String segmentId) async => null;

  /// 迁移（`DiaryPagesMigration`）由独立测试覆盖，内存仓库里没有旧格式文件。
  @override
  Future<String> legacyExpandedContentFor(String dateKey) async => '';
}

Future<void> _pumpDiary(
  WidgetTester tester,
  DiaryRepository repository, {
  DiaryReminderService? reminders,
  double width = 1440,
}) async {
  tester.view.physicalSize = Size(width, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final page = DiaryPage(
    repository: repository,
    reminders: reminders,
    // 迁移会读写真实目录与资料库数据库，widget 测试只验证界面。
    migrateLocalAttachments: false,
  );

  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(body: PaneViewport(child: page)),
    ),
  );
  await _settleAsync(tester);
}

Future<void> _openTagWorkspace(WidgetTester tester) async {
  await tester.tap(find.byTooltip('打开标签工作区'));
  await tester.pump();
  // 标签目录要查数据库：假异步推不动真实 IO，直接 pumpAndSettle 会被加载圈
  // 拖到超时。先用 _settleAsync 让查询跑完，再收掉对话框的入场动画。
  await _settleAsync(tester);
  await tester.pumpAndSettle();
}

Future<void> _settleAsync(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
  }
  // 部分用例传入的是真实 DiaryRepository，首屏要读真文件；文件 IO 只在
  // runAsync 期间推进，固定 20 轮在多轮迁移之后已经不够用——页面会停在
  // 加载动画上，后续断言全部连锁失败。这里等到加载动画消失为止。
  for (var i = 0; i < 200; i++) {
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      return;
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
  }
}

Finder _dayCell(int day) {
  return find.descendant(
    of: find.byType(MonthCalendar),
    matching: find.text('$day'),
  );
}

void main() {
  late Directory tempDirectory;
  late _FakeDiaryRepository repository;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp(
      'do_builder_diary_page_',
    );

    /// 测试里不传 `dataDirectory`，资料库根就退回这个临时目录，天然隔离。
    repository = _FakeDiaryRepository(tempDirectory);
  });

  tearDown(() async {
    // 资料库把对象和元数据库握在手里，先关掉再删目录。
    try {
      await LibraryService.sharedFor(tempDirectory).close();
    } catch (_) {
      // 这个测试没用过资料库时，关闭是空操作。
    }
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        if (await tempDirectory.exists()) {
          await tempDirectory.delete(recursive: true);
        }
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  testWidgets('shows the stored entry once loading finishes', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    repository.entries[dateKey] = '# 今天\n\n已经写好的内容';

    await _pumpDiary(tester, repository);

    expect(find.text('# 今天\n\n已经写好的内容'), findsOneWidget);
  });

  testWidgets('窄栏（副屏）隐藏右侧面板，改由顶栏按钮打开弹层', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    repository.entries[dateKey] = '# 窄栏';

    await _pumpDiary(tester, repository, width: 380);

    expect(find.byType(MonthCalendar), findsNothing);
    expect(find.byTooltip('展开功能面板'), findsOneWidget);

    await tester.tap(find.byTooltip('展开功能面板'));
    await tester.pumpAndSettle();
    expect(find.byType(MonthCalendar), findsOneWidget);
  });

  testWidgets('keeps unsaved text and the current date when saving fails', (
    tester,
  ) async {
    final today = DateTime.now();
    final targetDay = today.day == 1 ? 2 : 1;

    await _pumpDiary(tester, repository);

    await tester.enterText(find.byType(TextField), '刚才写的内容');
    await tester.pump();
    repository.failSave = true;

    await tester.tap(_dayCell(targetDay));
    await tester.pump();
    await _settleAsync(tester);

    expect(find.text('刚才写的内容'), findsOneWidget);
    expect(find.textContaining('自动保存失败'), findsOneWidget);
    // 日期未切换：右侧日历仍停留在今天。
    final calendar = tester.widget<MonthCalendar>(find.byType(MonthCalendar));
    expect(isSameDay(calendar.selectedDate, today), isTrue);
  });

  testWidgets('ignores a slower load for a date that is no longer selected', (
    tester,
  ) async {
    final today = DateTime.now();
    final staleDay = today.day == 1 ? 2 : 1;
    final currentDay = staleDay == 1 ? 3 : 1;
    final staleKey = formatDateKey(DateTime(today.year, today.month, staleDay));
    final currentKey = formatDateKey(
      DateTime(today.year, today.month, currentDay),
    );
    repository.entries[staleKey] = '旧日期的内容';
    repository.entries[currentKey] = '当前日期的内容';
    final gate = repository.gateFor(staleKey);

    await _pumpDiary(tester, repository);

    await tester.tap(_dayCell(staleDay));
    await tester.pump();
    expect(gate.isCompleted, isFalse);

    await tester.tap(_dayCell(currentDay));
    await tester.pump();
    await _settleAsync(tester);
    expect(find.text('当前日期的内容'), findsOneWidget);

    repository.releaseGate(staleKey);
    await _settleAsync(tester);
    await tester.pumpAndSettle();

    expect(find.text('当前日期的内容'), findsOneWidget);
    expect(find.text('旧日期的内容'), findsNothing);
  });

  testWidgets('saves the typed entry before switching dates', (tester) async {
    final today = DateTime.now();
    final targetDay = today.day == 1 ? 2 : 1;

    final gate = repository.gateFor(
      formatDateKey(DateTime(today.year, today.month, targetDay)),
    );
    await _pumpDiary(tester, repository);

    await tester.enterText(find.byType(TextField), '切换前的输入');
    await tester.pump();
    await tester.tap(_dayCell(targetDay));
    await tester.pump();

    expect(
      pages.DiaryPages.plainText(repository.entries[formatDateKey(today)]!),
      '切换前的输入',
    );

    repository.releaseGate(
      formatDateKey(DateTime(today.year, today.month, targetDay)),
    );
    await _settleAsync(tester);
    await tester.pumpAndSettle();
    expect(gate.isCompleted, isTrue);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('keeps editing after switching dates', (tester) async {
    final today = DateTime.now();
    final targetDay = today.day == 1 ? 2 : 1;
    final targetKey = formatDateKey(
      DateTime(today.year, today.month, targetDay),
    );
    final gate = repository.gateFor(targetKey);

    await _pumpDiary(tester, repository);

    await tester.tap(_dayCell(targetDay));
    await tester.pump();
    repository.releaseGate(targetKey);
    await _settleAsync(tester);
    await tester.pumpAndSettle();

    // 切换日期后，编辑区仍然指向新日期的正文块，写入的内容要落到新日期。
    await tester.enterText(find.byType(TextField), '切换后的输入');
    await tester.pump(const Duration(milliseconds: 600));
    await _settleAsync(tester);

    expect(gate.isCompleted, isTrue);
    expect(repository.entries[targetKey], contains('切换后的输入'));
  });

  testWidgets('页面提醒在右侧面板展示，底部只保留引用', (tester) async {
    late DiaryReminderService reminders;
    await tester.runAsync(() async {
      reminders = DiaryReminderService(
        directory: tempDirectory,
        clock: () => DateTime(
          DateTime.now().year,
          DateTime.now().month,
          DateTime.now().day,
          7,
        ),
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
        taskCenter: TaskCenterService(storageDirectory: tempDirectory),
      );
      await reminders.initialize();
      await reminders.addReminder(
        scheduledAt: DateTime(
          DateTime.now().year,
          DateTime.now().month,
          DateTime.now().day,
          8,
          30,
        ),
        message: '只读提醒',
        pageId: 'pg_page_footer',
      );
    });
    addTearDown(() async {
      await reminders.close();
      reminders.dispose();
    });

    final dateKey = formatDateKey(DateTime.now());
    final day = pages.DiaryPages.join([
      const pages.DiaryPage(id: 'pg_page_footer', title: '', body: '# 正文'),
    ]);
    repository.entries[dateKey] =
        '$day\n\n[报告](library://item/3f2a9c4b7d6e8f10)';

    await _pumpDiary(tester, repository, reminders: reminders);

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '# 正文');
    expect(
      find.descendant(
        of: find.byType(DiarySidePanel),
        matching: find.text('只读提醒'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(DiarySpecialFooter),
        matching: find.text('只读提醒'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(DiarySpecialFooter),
        matching: find.text('报告'),
      ),
      findsOneWidget,
    );
    expect(find.text('只读'), findsOneWidget);
    expect(find.textContaining('<!-- r:'), findsNothing);
  });

  testWidgets('图片附件点击后打开内置图片查看器', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    repository.entries[dateKey] =
        '# 正文\n\n![截图](attachments/3f2a9c4b7d6e8f10.png)';

    await tester.runAsync(() async {
      final attachment = File(
        p.join(
          tempDirectory.path,
          dateKey,
          'attachments',
          '3f2a9c4b7d6e8f10.png',
        ),
      );
      await attachment.create(recursive: true);
      await attachment.writeAsBytes(base64Decode(_pngBase64));
    });

    await _pumpDiary(tester, repository);

    // 预览态才把 Markdown 图片渲染成组件；编辑态只是一段文本。
    await tester.tap(find.byTooltip('视图模式：编辑'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('预览'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 未迁移的本地图片仍按只读兜底路径渲染，不会显示成坏图提示。
    expect(find.byType(DiaryAttachmentImage), findsOneWidget);
    expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
  });

  testWidgets('right-click menu adjusts font size and toggles the panel', (
    tester,
  ) async {
    await _pumpDiary(tester, repository);

    final initialFontSize = tester
        .widget<TextField>(find.byType(TextField))
        .style!
        .fontSize;

    await tester.tap(find.byTooltip('增大字号'));
    await tester.pumpAndSettle();

    final enlargedFontSize = tester
        .widget<TextField>(find.byType(TextField))
        .style!
        .fontSize;
    expect(enlargedFontSize, greaterThan(initialFontSize!));

    await tester.tap(find.byTooltip('隐藏功能面板'));
    await tester.pumpAndSettle();
    expect(find.byType(MonthCalendar), findsNothing);

    // 标题栏上的按钮可以重新展开面板。
    await tester.tap(find.byTooltip('展开功能面板'));
    await tester.pumpAndSettle();
    expect(find.byType(MonthCalendar), findsOneWidget);
  });

  testWidgets('右侧工具卡片显示日期信息且侧栏折叠状态跨页面保留', (tester) async {
    await _pumpDiary(tester, repository);

    final today = DateTime.now();
    expect(
      find.descendant(
        of: find.byType(DiarySidePanel),
        matching: find.text('回到今天：${formatChineseDate(today)}'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('隐藏功能面板'));
    await tester.pumpAndSettle();
    await _settleAsync(tester);
    expect(find.byType(MonthCalendar), findsNothing);

    // 重新打开日记页，偏好从 app_meta 读回，面板仍保持隐藏。
    await _pumpDiary(tester, repository);
    expect(find.byType(MonthCalendar), findsNothing);
    expect(find.byTooltip('展开功能面板'), findsOneWidget);

    await tester.tap(find.byTooltip('展开功能面板'));
    await tester.pumpAndSettle();
    expect(find.byType(MonthCalendar), findsOneWidget);
  });

  testWidgets('侧栏引用分区可点击标题折叠与展开', (tester) async {
    await _pumpDiary(tester, repository);

    final sidebar = find.byType(DiarySidePanel);
    final header = find.descendant(of: sidebar, matching: find.text('引用'));
    final content = find.descendant(
      of: sidebar,
      matching: find.text('这一天还没有引用，点击右上角 + 导入文件'),
    );
    expect(content, findsOneWidget);

    await tester.tap(header);
    await tester.pumpAndSettle();
    expect(content, findsNothing);

    await tester.tap(header);
    await tester.pumpAndSettle();
    expect(content, findsOneWidget);
  });

  testWidgets('编辑器工具移到顶栏，字号与视图可操作', (tester) async {
    await _pumpDiary(tester, repository);

    final sidebar = find.byType(DiarySidePanel);
    expect(
      find.descendant(of: sidebar, matching: find.text('编辑工具')),
      findsNothing,
    );
    expect(find.byTooltip('增大字号'), findsOneWidget);
    expect(find.byTooltip('视图模式：编辑'), findsOneWidget);

    await tester.tap(find.byTooltip('视图模式：编辑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分屏预览').last);
    await tester.pumpAndSettle();
    expect(find.byTooltip('视图模式：分屏预览'), findsOneWidget);
  });

  testWidgets('opens the reminder manager for the selected date', (
    tester,
  ) async {
    late Directory directory;
    late DiaryReminderService reminders;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'do_builder_diary_reminder_ui_',
      );
      reminders = DiaryReminderService(
        directory: directory,
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
        taskCenter: TaskCenterService(storageDirectory: directory),
      );
      await reminders.initialize();
    });
    addTearDown(() async {
      reminders.dispose();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    await _pumpDiary(tester, repository, reminders: reminders);

    // 顶部不再有「信息」按钮；新增提醒在右侧面板「引用」下方。
    expect(find.byTooltip('在本篇新建信息（可开定时提醒）'), findsNothing);
    expect(find.text('信息'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(DiarySidePanel),
        matching: find.text('提醒'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('新增提醒'));
    await _settleAsync(tester);
    await tester.pumpAndSettle();

    expect(find.byType(InfoEditorDialog), findsOneWidget);
    expect(find.text('新建提醒'), findsOneWidget);
    expect(find.text('添加提醒'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, '提醒内容'), '写总结');
    await tester.tap(find.text('5 分钟后'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加提醒'));
    await _settleAsync(tester);
    await tester.pumpAndSettle();
    expect(reminders.reminders.single.message, '写总结');

    final created = reminders.reminders.single;
    expect(created.pageId, isNotEmpty);
    expect(
      reminders.remindersForPage(created.pageId).map((item) => item.id),
      contains(created.id),
    );
    expect(
      find.descendant(
        of: find.byType(DiarySidePanel),
        matching: find.text('写总结'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('marks a due reminder awaiting ack in the open editor', (
    tester,
  ) async {
    late _FakeDiaryRepository dayRepository;
    late DiaryReminderService reminders;
    final today = dateOnly(DateTime.now());
    final dateKey = formatDateKey(today);
    final scheduled = '${today.month}月${today.day}日 08:00';
    var now = DateTime(today.year, today.month, today.day, 7);

    await tester.runAsync(() async {
      dayRepository = _FakeDiaryRepository(tempDirectory);
      reminders = DiaryReminderService(
        directory: tempDirectory,
        clock: () => now,
        checkInterval: const Duration(hours: 1),
        onNotify: (_) async {},
        taskCenter: TaskCenterService(storageDirectory: tempDirectory),
      );
      await reminders.initialize();
      await reminders.addReminder(
        scheduledAt: DateTime(today.year, today.month, today.day, 8),
        message: '写周报',
        pageId: 'pg_page_due',
      );
    });
    addTearDown(() async {
      await reminders.close();
      reminders.dispose();
    });

    dayRepository.entries[dateKey] = pages.DiaryPages.join([
      const pages.DiaryPage(id: 'pg_page_due', title: '', body: ''),
    ]);

    await _pumpDiary(tester, dayRepository, reminders: reminders);
    // 绑定到本页的提醒展示在右侧面板，正文一个字都不会写。
    expect(
      find.descendant(
        of: find.byType(DiarySidePanel),
        matching: find.text('写周报'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(DiarySidePanel),
        matching: find.textContaining(scheduled),
      ),
      findsOneWidget,
    );
    expect(reminders.remindersFor(today).single.isAwaitingAck, isFalse);
    expect(find.textContaining('<!-- r:'), findsNothing);

    // 在假异步环境中推进服务，真实 IO 由 _settleAsync 里的 runAsync 驱动。
    now = DateTime(today.year, today.month, today.day, 9);
    final due = reminders.checkDue();
    await _settleAsync(tester);
    expect(await due, 1);

    // 到点是「待确认」：服务侧要能查到，日记正文仍然没有提醒行。
    expect(reminders.remindersFor(today).single.isAwaitingAck, isTrue);
    expect(reminders.unconfirmedCount, 1);
    expect(find.textContaining('<!-- r:'), findsNothing);
    final saved = await tester.runAsync(
      () => dayRepository.contentFor(dateKey),
    );
    expect(saved, isNot(contains('写周报')));
    expect(saved, isNot(contains('<!-- r:')));
  });

  testWidgets('顶部不再有打标签/新建 Segment，标签入口在右上角', (tester) async {
    await _pumpDiary(tester, repository);

    // 编辑区顶栏只留主题/标签/提醒/搜索、字号、JSON、字数与视图切换。
    expect(find.byTooltip('打标签'), findsNothing);
    expect(find.byTooltip('新建 Segment'), findsNothing);
    // 页模型已取代碎片网格：顶部不再有「碎片」入口，正文也不再提供转化为碎片。
    expect(find.text('碎片'), findsNothing);
    expect(find.text('转化为碎片'), findsNothing);
    // 页面左上角的标题/日期/文件路径已移除。
    expect(find.text('日记'), findsNothing);

    // 「标签搜索」「标签管理」合并成右上角「标签」入口。
    await _openTagWorkspace(tester);
    await _settleAsync(tester);
    await tester.pumpAndSettle();
    expect(find.byType(TagWorkspaceDialog), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(TagWorkspaceDialog), findsNothing);
  });

  /// 在独立的元数据库连接上读标签目录，模拟标签工作区的取数路径。
  ///
  /// sqflite 的单实例模式按文件路径共享连接，这里**不能**读完就 close()：
  /// 那会把日记页正在用的连接一起关掉，后续「标签工作区里能看到它」的断言
  /// 就只会拿到空列表。连接留到用例结束再关。
  Future<List<String>> storedTagNames() async {
    final metaDb = DiaryMetaDatabase(tempDirectory);
    addTearDown(metaDb.close);
    final tags = await DiaryTagRepository(metaDb).listTags();
    return [for (final tag in tags) tag.name];
  }

  testWidgets('页头部的标签会登记进标签目录并在工作区可见', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    // 页模型下标签的真相是页文件头部（`content.md`），不再是内联碎片的属性。
    repository.entries[dateKey] =
        '<!-- page:start id="pg_f1lm2024" title="影评草稿" tags="影评" -->\n'
        '今天看了一部电影\n'
        '<!-- page:end -->';

    await _pumpDiary(tester, repository);

    expect(await tester.runAsync(storedTagNames), contains('影评'));
    // 页签上是这一页的标题，说明页头信息也被读出来了。
    expect(find.text('影评草稿'), findsOneWidget);

    await _openTagWorkspace(tester);
    await _settleAsync(tester);
    await tester.pumpAndSettle();
    expect(find.byType(TagWorkspaceDialog), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(TagWorkspaceDialog),
        matching: find.text('影评'),
      ),
      findsWidgets,
    );

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(TagWorkspaceDialog), findsNothing);
  });

  testWidgets('日记变量记录只写数据库，并在日记界面特殊展示当日变化', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    final meta = DiaryMetaDatabase(tempDirectory);
    late String variableId;

    await tester.runAsync(() async {
      final variables = DiaryVariableRepository(meta);
      final variable = await variables.create(name: '咖啡记录', unit: '杯');
      variableId = variable.id;
      final records = DiaryVariableRecordRepository(meta);
      await records.add(
        variableId: variableId,
        dateKey: dateKey,
        deltaMicros: 20000,
        note: '下午拿铁',
      );
    });

    await _pumpDiary(tester, repository);
    await _settleAsync(tester);
    final contentBefore = repository.entries[dateKey] ?? '';

    // 日记界面直接展示当日变量变化：名称、增量与操作后的数值。
    expect(find.byType(DiaryVariableChangesBar), findsOneWidget);
    expect(find.text('当日变量变化'), findsOneWidget);
    expect(find.text('咖啡记录'), findsWidgets);
    expect(find.text('+2 杯'), findsOneWidget);
    expect(find.text('→ 2 杯'), findsOneWidget);

    // 顶栏「变量」打开工作区，能看到变量与累计值。
    await tester.tap(find.text('变量'));
    await _settleAsync(tester);
    await tester.pumpAndSettle();
    expect(find.byType(DiaryVariablesDialog), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(DiaryVariablesDialog),
        matching: find.text('咖啡记录'),
      ),
    );
    await _settleAsync(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('当前 2 杯'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    // 变量记录不碰日记正文。
    expect(repository.entries[dateKey] ?? '', contentBefore);
    await tester.runAsync(meta.close);
  });

  testWidgets('分页日记可切页编辑，所有页仍写回同一个文件', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    repository.entries[dateKey] =
        '<!-- page:start id="pg_a1b2c3d4" title="上午" -->\n'
        '上午内容\n'
        '<!-- page:end -->\n'
        '<!-- page:start id="pg_e5f6g7h8" title="下午" -->\n'
        '下午内容\n'
        '<!-- page:end -->';

    await _pumpDiary(tester, repository);

    expect(find.text('上午'), findsOneWidget);
    expect(find.text('下午'), findsOneWidget);
    expect(find.text('上午内容'), findsOneWidget);

    await tester.tap(find.text('下午'));
    await tester.pumpAndSettle();
    expect(find.text('下午内容'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, '下午新内容');
    await tester.pump(const Duration(milliseconds: 600));
    await _settleAsync(tester);

    final saved = repository.entries[dateKey] ?? '';
    expect(saved, contains('上午内容'));
    expect(saved, contains('下午新内容'));
    expect(saved, isNot(contains('下午内容')));
    expect(saved.split('<!-- page:start').length - 1, 2);
  });

  testWidgets('新增页后两页内容仍保存在同一个日记文件里', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    repository.entries[dateKey] = '单页内容';

    await _pumpDiary(tester, repository);

    await tester.tap(find.byTooltip('新增页'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 页'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, '第二页内容');
    await tester.pump(const Duration(milliseconds: 600));
    await _settleAsync(tester);

    final saved = repository.entries[dateKey] ?? '';
    expect(saved, contains('单页内容'));
    expect(saved, contains('第二页内容'));
    expect(saved, contains('<!-- page:start'));
    expect(saved, contains('<!-- page:end -->'));
  });

  testWidgets('第 2 页起正文上方有可编辑标题', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    repository.entries[dateKey] = '单页内容';

    await _pumpDiary(tester, repository);
    const titleKey = ValueKey('diary-page-title-input');
    expect(find.byKey(titleKey), findsNothing);

    await tester.tap(find.byTooltip('新增页'));
    await tester.pumpAndSettle();
    expect(find.byKey(titleKey), findsOneWidget);

    await tester.enterText(find.byKey(titleKey), '工作笔记');
    await tester.pump(const Duration(milliseconds: 600));
    await _settleAsync(tester);

    expect(find.text('工作笔记'), findsWidgets);
    final saved = repository.entries[dateKey] ?? '';
    expect(saved, contains('title="工作笔记"'));
  });

  testWidgets('窄窗把页签与标签合并成一条底栏且不溢出', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    repository.entries[dateKey] =
        '<!-- page:start id="pg_a1b2c3d4" title="上午" tags="工作,生活,读书,灵感" -->\n'
        '上午内容\n'
        '<!-- page:end -->\n'
        '<!-- page:start id="pg_e5f6g7h8" title="下午" -->\n'
        '下午内容\n'
        '<!-- page:end -->';

    await _pumpDiary(tester, repository, width: 380);

    // 窄窗不再渲染整条下划线页签与常驻标签编辑区。
    expect(find.byType(DiaryPageTabs), findsNothing);
    expect(tester.takeException(), isNull);
    // 页切换与编辑标签仍可从一个 38px 底栏进入。
    expect(find.byTooltip('页操作：上午'), findsOneWidget);
    expect(find.byTooltip('编辑标签'), findsOneWidget);

    await tester.tap(find.byTooltip('页操作：上午'));
    await tester.pumpAndSettle();
    expect(find.text('新增页'), findsOneWidget);
    expect(find.text('删除此页'), findsOneWidget);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
  });

  testWidgets('第一页是默认页不能删除，后续页可以删除', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    repository.entries[dateKey] = '单页内容';

    await _pumpDiary(tester, repository);

    // 只有一页时没有底部页签，页菜单里的删除项也是禁用的。
    expect(find.byType(DiaryPageTabs), findsNothing);
    await tester.tap(find.byTooltip('页操作：第 1 页'));
    await tester.pumpAndSettle();
    final items = tester
        .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
        .toList();
    expect(items.firstWhere((item) => item.value == 'delete').enabled, isFalse);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('新增页'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.byType(DiaryPageTabs), findsOneWidget);

    // 删除收在当前页（第 2 页）的页操作菜单里，不再单独占一个按钮。
    expect(find.byTooltip('删除此页'), findsNothing);
    await tester.tap(find.byTooltip('页操作：第 2 页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除此页'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    // 回到单页后底部页签整条隐藏。
    expect(find.byType(DiaryPageTabs), findsNothing);
    expect(find.text('2 / 2'), findsNothing);
  });

  testWidgets('默认第一页不能移动，子页也不能顶替到第一页', (tester) async {
    final dateKey = formatDateKey(DateTime.now());
    repository.entries[dateKey] =
        '<!-- page:start id="pg_default1" -->\n'
        '默认页内容\n'
        '<!-- page:end -->\n'
        '<!-- page:start id="pg_child001" title="子页" -->\n'
        '子页内容\n'
        '<!-- page:end -->';

    await _pumpDiary(tester, repository);

    await tester.tap(find.byTooltip('页操作：第 1 页'));
    await tester.pumpAndSettle();
    var items = tester
        .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
        .toList();
    expect(items.firstWhere((item) => item.value == 'right').enabled, isFalse);
    expect(items.firstWhere((item) => item.value == 'left').enabled, isFalse);
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('切换到第 2 页'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('页操作：子页'));
    await tester.pumpAndSettle();
    items = tester
        .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
        .toList();
    expect(items.firstWhere((item) => item.value == 'left').enabled, isFalse);
  });
}
