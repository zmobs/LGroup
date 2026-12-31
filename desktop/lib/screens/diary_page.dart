import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/data/editor_preferences.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_shortcuts.dart';
import 'package:lgroup_app_kit/core/debounced_saver.dart';
import 'package:lgroup_app_kit/core/editor_context_menu_registry.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/core/latest_request.dart';
import 'package:lgroup_app_kit/core/pending_save_registry.dart';
import 'package:lgroup_app_kit/data/diary_meta_database.dart';
import 'package:lgroup_app_kit/data/diary_page_index_repository.dart';
import 'package:lgroup_app_kit/data/diary_pages_migration.dart';
import 'package:lgroup_app_kit/data/diary_tag_repository.dart';
import 'package:lgroup_app_kit/data/diary_tag_search.dart';
import 'package:lgroup_app_kit/data/diary_topic_records.dart';
import 'package:lgroup_app_kit/data/diary_topic_repository.dart';
import 'package:lgroup_app_kit/data/diary_topic_variables.dart';
import 'package:lgroup_app_kit/data/diary_attachment_markdown.dart';
import 'package:lgroup_app_kit/data/diary_content_blocks.dart';
import 'package:lgroup_app_kit/data/diary_pages.dart' as diary_pages;
import 'package:lgroup_app_kit/data/diary_local_attachment_migration.dart';
import 'package:lgroup_app_kit/data/diary_repository.dart';
import 'package:lgroup_app_kit/data/diary_search.dart';
import 'package:lgroup_app_kit/data/diary_segment_index_repository.dart';
import 'package:lgroup_app_kit/data/diary_segment_file.dart';
import 'package:lgroup_app_kit/data/diary_segment_markdown.dart';
import 'package:lgroup_app_kit/models/diary_tag_catalog.dart';
import 'package:lgroup_app_kit/models/diary_library_reference.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/models/diary_reminder.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/reminder_service.dart';
import 'package:lgroup_app_kit/services/project_file_service.dart';
import 'package:lgroup_app_kit/widgets/diary_attachment_image.dart';
import 'package:lgroup_app_kit/widgets/diary_block_editor.dart';
import 'package:lgroup_app_kit/widgets/diary_editor_toolbar.dart';
import 'package:lgroup_app_kit/widgets/diary_page_tabs.dart';
import 'package:lgroup_app_kit/widgets/diary_tag_editor.dart';
import 'package:lgroup_app_kit/widgets/diary_preview.dart';
import 'package:lgroup_app_kit/widgets/diary_calendar_controller.dart';
import 'package:lgroup_app_kit/widgets/diary_side_panel.dart';
import 'package:lgroup_app_kit/widgets/diary_toolbar_action_button.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:lgroup_app_kit/widgets/diary_segment_edit_dialog.dart';
import 'package:lgroup_app_kit/widgets/diary_topic_edit_dialog.dart';
import 'package:lgroup_app_kit/widgets/diary_special_footer.dart';
import 'package:lgroup_app_kit/widgets/image_viewer_dialog.dart';
import 'package:lgroup_app_kit/widgets/library_item_picker.dart';

import 'diary_topic_dialogs.dart';

import 'package:lgroup_app_kit/modules/dashboard/presentation/reminders/info_editor_dialog.dart';

import 'diary_tag_dialogs.dart';
import 'diary_search_dialog.dart';

class DiaryPage extends StatefulWidget {
  const DiaryPage({
    super.key,
    required this.repository,
    this.reminders,
    this.onSaved,
    this.initialDate,
    this.onOpenDate,
    this.onOpenSegmentAtDate,
    this.onDirtyChanged,
    this.sharedMetaDatabase,
    this.dataDirectory,
    this.migrateLocalAttachments = true,
    this.calendarController,
    this.calendarHostedExternally = false,
    this.isActive = true,
  });

  final DiaryRepository repository;
  final DiaryReminderService? reminders;
  final VoidCallback? onSaved;
  final DateTime? initialDate;
  final ValueChanged<DateTime>? onOpenDate;
  final void Function(String dateKey, String segmentId)? onOpenSegmentAtDate;
  final ValueChanged<bool>? onDirtyChanged;
  final DiaryMetaDatabase? sharedMetaDatabase;

  /// 数据根目录（`<数据目录>/library` 的上级）。
  ///
  /// 仓储只持有 `<数据目录>/diary`，资料库却是按数据目录组织的；不传时
  /// 退回仓储目录，保持测试与旧调用点自己的语义。
  final Directory? dataDirectory;

  /// 打开一天时是否把历史本地附件迁进资料库。
  ///
  /// 迁移要读真实目录和资料库数据库；widget 测试只关心界面，可以关掉。
  final bool migrateLocalAttachments;

  /// 双屏右栏日历的数据桥：非 null 且 [calendarHostedExternally] 为 true 时，
  /// 本页不再渲染页内面板，而是把状态同步给主壳、由右栏渲染日历。
  final DiaryCalendarController? calendarController;

  /// 当前是否由双屏右栏托管日历（左栏为日记且右栏正在显示日历）。
  final bool calendarHostedExternally;

  /// 当前是否处于激活的日记标签；只有激活页才驱动右栏日历。
  final bool isActive;

  @override
  State<DiaryPage> createState() => DiaryPageState();
}

class DiaryPageState extends State<DiaryPage> with WidgetsBindingObserver {
  final DiaryBlockEditorController _editorController =
      DiaryBlockEditorController();
  final Set<String> _entryDates = {};
  final String _saveRegistryId =
      'diary-${DateTime.now().microsecondsSinceEpoch}';
  List<DiaryLibraryReference> _libraryReferences = const [];
  Map<String, String> _libraryPaths = const <String, String>{};
  bool _fileBusy = false;

  /// 资料库根：调用方给的数据目录，缺省退回仓储目录（测试常用）。
  late final LibraryService _library = LibraryService.sharedFor(
    widget.dataDirectory ?? widget.repository.dataDirectory,
  );

  static const double _defaultFontSize = AppTextSizes.title;
  static const double _minFontSize = AppTextSizes.small;
  static const double _maxFontSize = AppTextSizes.display;

  /// 当前界面的正文字号：初值来自设置页的默认值，调整只作用于本次打开。
  late double _fontSize = EditorPreferences.instance.fontSize;
  bool _showSidePanel = true;

  late DateTime _selectedDate;
  late DateTime _visibleMonth;
  DiarySaveState _saveState = DiarySaveState.idle;
  DiaryEditorMode _mode = DiaryEditorMode.edit;
  bool _loading = true;
  String _savedContent = '';
  DiaryContentBlocks _blocks = DiaryContentBlocks.empty;

  /// 当天所有页；没有页标记的老文件只有一个隐式空 id 页。
  List<diary_pages.DiaryPage> _pages = [
    const diary_pages.DiaryPage(id: '', title: '', body: ''),
  ];
  int _activePageIndex = 0;
  late final PageController _pageController = PageController(initialPage: 0);

  /// 当前正在编辑的页正文，兼容原有按单个字符串处理的代码。
  String get _bodyText =>
      _activePageIndex >= 0 && _activePageIndex < _pages.length
      ? _pages[_activePageIndex].body
      : '';

  int _wordCount = 0;
  final LatestRequestGuard _loadGuard = LatestRequestGuard();
  late final DebouncedSaver _saver = DebouncedSaver(
    onSave: _saveCurrentContent,
  );
  // 有提醒服务时共用它的连接，避免同一数据库文件被打开两次；
  // 自己打开的连接才由本页负责关闭。
  late final DiaryMetaDatabase _metaDatabase =
      widget.sharedMetaDatabase ??
      widget.reminders?.metaDatabase ??
      DiaryMetaDatabase(widget.repository.dataDirectory);
  late final bool _ownsMetaDatabase =
      widget.sharedMetaDatabase == null && widget.reminders == null;
  late final DiaryTagRepository _tagRepository = DiaryTagRepository(
    _metaDatabase,
  );
  late final DiaryPageIndexRepository _pageIndex = DiaryPageIndexRepository(
    _metaDatabase,
  );
  late final DiaryTopicRepository _topicRepository = DiaryTopicRepository(
    _metaDatabase,
  );
  late final DiaryTopicRecordRepository _topicRecords =
      DiaryTopicRecordRepository(_metaDatabase);
  late final DiaryTagSearchService _tagSearchService = DiaryTagSearchService(
    pageIndex: _pageIndex,
  );
  late final DiarySearchService _diarySearchService = DiarySearchService(
    repository: widget.repository,
  );
  List<DiaryTopic> _topics = const [];
  List<DiaryTopic> _archivedTopics = const [];

  /// 标签目录缓存，供页内标签编辑器的「选择已有标签」使用。
  List<DiaryTagCatalogItem> _availableTags = const [];

  String? _pendingOpenSegmentId;
  String? _pendingOpenPageId;

  /// 已同步进标签目录的当天 Segment 标签名，按日期缓存避免重复写库。
  final Map<String, Set<String>> _lastSyncedSegmentTags = {};

  /// 标签改名/删除正在逐日重写文件时置位，见 [_refreshPageIndex] 里的说明。
  bool _segmentTagRewriteRunning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PendingSaveRegistry.register(_saveRegistryId, _saveNow);
    final today = dateOnly(DateTime.now());
    _selectedDate = widget.initialDate == null
        ? today
        : dateOnly(widget.initialDate!);
    _visibleMonth = DateTime(_selectedDate.year, _selectedDate.month);
    widget.reminders?.addListener(_handleRemindersChanged);
    _loadInitial();
    unawaited(_loadTopics());
    unawaited(_loadAvailableTags());
    unawaited(_loadSidePanelVisibility());
  }

  Future<void> _loadAvailableTags() async {
    try {
      final tags = await _tagRepository.listTags();
      if (!mounted) {
        return;
      }
      setState(() => _availableTags = tags);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Diary',
        '加载标签目录失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 侧栏显隐是用户选择，存 app_meta 里跨会话保留。
  Future<void> _loadSidePanelVisibility() async {
    try {
      final value = await _metaDatabase.readMeta(_sidePanelVisibleKey);
      if (!mounted || value == null) {
        return;
      }
      final visible = value != '0';
      if (visible != _showSidePanel) {
        setState(() => _showSidePanel = visible);
      }
    } catch (_) {
      // 读取偏好失败时保持默认展开，不影响日记使用。
    }
  }

  @override
  void didUpdateWidget(DiaryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reminders != widget.reminders) {
      oldWidget.reminders?.removeListener(_handleRemindersChanged);
      widget.reminders?.addListener(_handleRemindersChanged);
    }
  }

  void _handleRemindersChanged() {
    if (!mounted) {
      return;
    }
    setState(() {});
  }

  @override
  void dispose() {
    PendingSaveRegistry.unregister(_saveRegistryId);
    WidgetsBinding.instance.removeObserver(this);
    widget.reminders?.removeListener(_handleRemindersChanged);
    _saver.cancelPending();
    _pageController.dispose();
    if (_ownsMetaDatabase) {
      unawaited(_metaDatabase.close());
    }
    final text = _currentFullText;
    final dateKey = formatDateKey(_selectedDate);
    if (text != _savedContent) {
      // 排在已排队的保存之后，避免旧写入最后落盘覆盖新内容。
      unawaited(
        _saver
            .enqueue(() => widget.repository.save(dateKey, text))
            .then((_) {
              widget.onSaved?.call();
            })
            .catchError((Object error, StackTrace stackTrace) {
              AppLogger.instance.error(
                'Diary',
                '退出日记页时保存失败',
                error: error,
                stackTrace: stackTrace,
              );
            }),
      );
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_loading) {
      return;
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_saveNow());
    }
  }

  Future<void> _loadInitial() async {
    final token = _loadGuard.next();
    final target = _selectedDate;
    final dateKey = formatDateKey(target);
    final textBeforeLoad = diary_pages.DiaryPages.join(_pages);
    try {
      await _runPagesMigrationOnce();
      final dates = await widget.repository.entryDates();
      await _migrateLocalAttachments(dateKey);
      // 打开当天顺手对账一次：修引用行标题、主文件丢失时重建清单。
      // 孤儿文件只报告不删除，这里也不打扰用户。
      await _repairDay(dateKey);
      final content = await _migrateDayContent(
        dateKey,
        await widget.repository.contentFor(dateKey),
      );
      if (!mounted ||
          !_loadGuard.isCurrent(token) ||
          !isSameDay(target, _selectedDate)) {
        return;
      }
      await _applyLoadedContent(
        dateKey: dateKey,
        content: content,
        textBeforeLoad: textBeforeLoad,
        entryDates: dates,
      );
      // 首次打开后把其余日期的旧格式整理一遍，后台执行、只跑一次。
      unawaited(_runFileMigrationOnce());
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '加载日记失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted || !_loadGuard.isCurrent(token)) {
        return;
      }
      setState(() => _loading = false);
      context.showAppError('日记加载失败：$error');
    }
  }

  /// 把历史本地附件迁进资料库，正文链接改写成 `library://item/<id>`。
  ///
  /// 迁移是收敛手段：失败只记日志，下次打开这一天会再试。
  Future<void> _migrateLocalAttachments(String dateKey) async {
    if (!widget.migrateLocalAttachments) {
      return;
    }
    try {
      final migrated = await _attachmentMigration.migrateDate(dateKey);
      if (migrated > 0) {
        AppLogger.instance.info('Diary', '$dateKey 有 $migrated 个本地附件已迁入资料库');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '迁移本地附件失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  late final DiaryLocalAttachmentMigration _attachmentMigration =
      DiaryLocalAttachmentMigration(
        repository: widget.repository,
        importFile: _importLocalAttachment,
      );

  /// 导入一个本地文件，并确认资料库里真的落了一份副本。
  ///
  /// 只有拿到 id 且副本存在才返回，迁移那边据此才敢删本地文件。
  Future<String?> _importLocalAttachment(String path) async {
    final result = await _library.importForDiary([path]);
    if (result.items.isEmpty) {
      return null;
    }
    final item = result.items.first;
    final location = _library.absolutePathOf(item);
    return await File(location).exists() ? item.id : null;
  }

  /// 对当天的引用清单与 Segment 文件做一次对账。
  ///
  /// 失败只记日志，不影响日记本身打开。
  Future<void> _repairDay(String dateKey) async {
    try {
      final report = await widget.repository.repairDate(dateKey);
      if (report.hasIssues) {
        AppLogger.instance.info(
          'Diary',
          '$dateKey 对账：孤儿 ${report.orphanSegments.length}、'
              '断链 ${report.missingSegments.length}、'
              '标题漂移 ${report.staleTitles.length}'
              '${report.createdIndex ? '、已重建引用清单' : ''}',
        );
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '日记对账失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  static const String _fileMigrationKey = 'diary_files_migration_v1';
  static const String _legacyCleanupKey = 'legacy_associations_cleaned_v1';
  static const String _attachmentMigrationKey = 'diary_attachment_library_v1';
  static const String _sidePanelVisibleKey = 'diary_side_panel_visible';
  bool _fileMigrationStarted = false;
  bool _pagesMigrationStarted = false;

  /// 一次性把旧日记拆成「一页一碎片」，并把旧主题增量转成主题记录。
  ///
  /// 这是 schema v14 之后唯一的旧格式迁移入口；失败不写标记，下次启动续跑。
  Future<void> _runPagesMigrationOnce() async {
    if (_pagesMigrationStarted) {
      return;
    }
    _pagesMigrationStarted = true;
    try {
      final report = await DiaryPagesMigration(
        repository: widget.repository,
        topicRepository: _topicRepository,
        recordRepository: _topicRecords,
        pageIndex: _pageIndex,
        tagRepository: _tagRepository,
        metaDatabase: _metaDatabase,
      ).run();
      if (report.changed) {
        AppLogger.instance.info(
          'Diary',
          '页模型迁移：${report.days} 天 / ${report.pages} 页 / '
              '${report.topicRecords} 条主题记录 / ${report.movedDocs} 份文档',
        );
      }
      await _loadTopics();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '页模型迁移失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 整理当天的派生索引；正文本身已由页模型迁移落盘，这里不再改写文件。
  Future<String> _migrateDayContent(String dateKey, String content) async {
    await _refreshPageIndex(dateKey);
    return content;
  }

  /// 一次性把存量日记整理成新格式。
  ///
  /// 用 `app_meta` 打标记，只跑一次；中途失败不写标记，下次启动继续。
  /// 在后台执行，失败只记日志——整理是加速手段，单天打开时仍会各自转换。
  Future<void> _runFileMigrationOnce() async {
    if (_fileMigrationStarted) {
      return;
    }
    _fileMigrationStarted = true;
    try {
      if (await _metaDatabase.readMeta(_fileMigrationKey) != '1') {
        await _migrateAllDays();
      }
      await _cleanupLegacyAssociations();
      await _migrateAllLocalAttachmentsOnce();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '旧日记整理失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 一次性把存量本地附件搬进资料库。
  ///
  /// 有日期失败就不写完成标记，下次启动继续；当天打开时仍会各自迁移。
  Future<void> _migrateAllLocalAttachmentsOnce() async {
    if (!widget.migrateLocalAttachments ||
        await _metaDatabase.readMeta(_attachmentMigrationKey) == '1') {
      return;
    }
    final result = await _attachmentMigration.migrateAll(skipDateKey: _dateKey);
    if (result.failed > 0) {
      return;
    }
    await _metaDatabase.writeMeta(_attachmentMigrationKey, '1');
    if (result.migrated > 0) {
      AppLogger.instance.info('Diary', '本地附件迁移完成：${result.migrated} 个文件已进资料库');
    }
  }

  /// 逐日把旧格式整理成新格式，最后补录只存在于数据库的话题记录。
  ///
  /// 全部成功后才写完成标记；中途有失败就不写，下次启动重来。
  Future<void> _migrateAllDays() async {
    final dates = await widget.repository.entryDates();
    var changed = 0;
    for (final dateKey in dates) {
      // 当天已在加载流程里整理过，跳过避免与编辑器写入交错。
      if (dateKey == _dateKey) {
        continue;
      }
      try {
        final before = await widget.repository.contentFor(dateKey);
        final after = await _migrateDayContent(dateKey, before);
        if (after != before) {
          changed++;
        }
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'Diary',
          '整理旧日记失败：$dateKey',
          error: error,
          stackTrace: stackTrace,
        );
        rethrow;
      }
    }
    await _metaDatabase.writeMeta(_fileMigrationKey, '1');
    if (changed > 0) {
      AppLogger.instance.info('Diary', '旧日记整理完成：$changed 天有改动');
    }
  }

  /// 迁移完成后的收尾。
  ///
  /// 页模型下标签的唯一真相是页文件头部，派生索引由 `page_tags` 维护；旧的
  /// `taggings` 关联表已在 schema v14 删除，这里只补写完成标记，保留该方法
  /// 作为一次性迁移时序的占位。
  Future<void> _cleanupLegacyAssociations() async {
    if (await _metaDatabase.readMeta(_legacyCleanupKey) == '1') {
      return;
    }
    await _metaDatabase.writeMeta(_legacyCleanupKey, '1');
  }

  /// 把当天的页标题、状态、标签写进派生索引。
  ///
  /// 页文件是真相，`page_index` / `page_tags` 随时可重建；失败不影响正文保存。
  Future<void> _refreshPageIndex(
    String dateKey, {
    List<diary_pages.DiaryPage>? pages,
  }) async {
    try {
      final day = pages == null
          ? await widget.repository.loadDay(dateKey)
          : diary_pages.DiaryDay(dateKey: dateKey, pages: pages);
      await _pageIndex.replaceDay(dateKey, day.pages);

      // 页头部的标签同步进标签目录（tag_catalog），标签工作区才能列出它们。
      // 标签改名/删除正在逐日重写文件时暂缓，避免把刚删掉的名字复活回目录。
      if (!_segmentTagRewriteRunning) {
        final tagNames = <String>{
          for (final page in day.pages)
            for (final tag in page.tags)
              if (tag.trim().isNotEmpty) tag.trim(),
        };
        final previous = _lastSyncedSegmentTags[dateKey];
        if (previous != null &&
            previous.length == tagNames.length &&
            previous.containsAll(tagNames)) {
          return;
        }
        _lastSyncedSegmentTags[dateKey] = tagNames;
        for (final name in tagNames) {
          await _tagRepository.ensureTag(name);
        }
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '更新页索引失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 兼容碎片编辑器按变量名取累计值的接口；记录真相按稳定变量 id 存储。
  Future<Map<String, int>> _topicTotalsByName(String topicId) async {
    final byId = await _topicRecords.sumFor(topicId);
    final variables = await _topicRepository.variablesOf(topicId);
    return {
      for (final variable in variables) variable.name: byId[variable.id] ?? 0,
    };
  }

  Future<({List<DiaryLibraryReference> references, Map<String, String> paths})>
  _resolveLibraryReferences(Iterable<String> lines) async {
    final references = <DiaryLibraryReference>[];
    final paths = <String, String>{};
    if (!lines.any((line) => line.contains('library://item/'))) {
      return (references: references, paths: paths);
    }
    try {
      await _library.ensureReady();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Diary',
        '资料库未就绪，资料库引用暂不可用',
        error: error,
        stackTrace: stackTrace,
      );
      return (references: references, paths: paths);
    }
    for (final line in lines) {
      final parsed = DiaryAttachmentMarkdown.parseReferenceLine(line);
      if (parsed == null) {
        continue;
      }
      final itemId = DiaryAttachmentMarkdown.parseLibraryItemId(parsed.target);
      if (itemId == null) {
        continue;
      }
      final item = await _library.itemById(itemId);
      references.add(
        DiaryLibraryReference(
          itemId: itemId,
          label: parsed.label,
          target: parsed.target,
          item: item,
        ),
      );
      if (item != null) {
        paths[itemId] = _library.absolutePathOf(item);
      }
    }
    return (references: references, paths: paths);
  }

  /// 应用异步加载到的内容。
  ///
  /// 如果加载期间编辑器里已经出现了用户输入（例如旧版本或极端时序下），
  /// 不直接覆盖，而是把旧内容与用户输入合并，避免输入被静默丢弃。
  Future<void> _applyLoadedContent({
    required String dateKey,
    required String content,
    required String textBeforeLoad,
    required Set<String> entryDates,
  }) async {
    final loaded = DiaryContentBlocks.split(content);
    final references = await _resolveLibraryReferences(loaded.referenceLines);
    if (!mounted) {
      return;
    }
    final currentBody = diary_pages.DiaryPages.join(_pages);
    final hasUnsavedInput =
        currentBody != textBeforeLoad &&
        currentBody != loaded.body &&
        currentBody.trim().isNotEmpty;
    final blocks = loaded.withBody(
      hasUnsavedInput
          ? loaded.body.trim().isEmpty
                ? currentBody
                : '${loaded.body.trimRight()}\n\n${currentBody.trimLeft()}'
          : loaded.body,
    );
    final pages = diary_pages.DiaryPages.split(blocks.body);
    final fullText = DiaryContentBlocks(
      body: diary_pages.DiaryPages.join(pages),
      referenceLines: blocks.referenceLines,
    ).fullText;

    setState(() {
      _entryDates
        ..clear()
        ..addAll(entryDates);
      _libraryReferences = List.unmodifiable(references.references);
      _libraryPaths = Map.unmodifiable(references.paths);
      _blocks = blocks;
      _pages = pages.isEmpty
          ? [const diary_pages.DiaryPage(id: '', title: '', body: '')]
          : pages;
      _activePageIndex = 0;
      _savedContent = fullText;
      _wordCount = _countWords(fullText);
      _saveState = fullText.trim().isEmpty
          ? DiarySaveState.idle
          : hasUnsavedInput
          ? DiarySaveState.saving
          : DiarySaveState.saved;
      _loading = false;
    });
    _goToPageAfterFrame(0);

    if (hasUnsavedInput) {
      _showMessage('日记已加载，已保留加载期间输入的内容');
      unawaited(_saveNow());
    }
    _notifyDirty();
    final pendingPageId = _pendingOpenPageId;
    if (pendingPageId != null) {
      _pendingOpenPageId = null;
      unawaited(_focusPageById(pendingPageId));
    }
    final pendingId = _pendingOpenSegmentId;
    if (pendingId != null) {
      _pendingOpenSegmentId = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          openSegmentById(pendingId);
        }
      });
    }
  }

  void _notifyDirty() =>
      widget.onDirtyChanged?.call(_saveState == DiarySaveState.saving);

  /// 立即保存当前内容。
  ///
  /// 写入操作串行执行，避免慢磁盘上两次保存乱序完成时，
  /// 旧内容反而在最后覆盖新内容。
  Future<bool> _saveNow() => _saver.flush();

  Future<bool> _saveCurrentContent() async {
    // 执行到队列头部时再取文本，保证写入的始终是最新内容。
    final text = _currentFullText;
    if (text == _savedContent) {
      if (mounted && _saveState == DiarySaveState.saving) {
        setState(() {
          _saveState = text.trim().isEmpty
              ? DiarySaveState.idle
              : DiarySaveState.saved;
        });
        _notifyDirty();
      }
      return true;
    }

    final dateKey = formatDateKey(_selectedDate);
    if (!mounted) {
      return false;
    }
    setState(() => _saveState = DiarySaveState.saving);

    try {
      // 按页模型保存：页内遗留的内联碎片（旧格式兼容）留在所属页里，
      // 不再走旧 `save` 的兼容转换，避免一次自动保存把一页拆成多页、
      // 并用碎片标题/状态覆盖页头属性。
      final pages = diary_pages.DiaryPages.ensureIds(_pages);
      final references = _blocks.referenceLines;
      if (references.isNotEmpty) {
        // 参考资料行不分页，统一挂在最后一页正文末尾（读侧会再拆出来）。
        final last = pages.length - 1;
        final block = references.join('\n\n');
        final body = pages[last].body.trimRight();
        pages[last] = pages[last].copyWith(
          body: body.trim().isEmpty ? block : '$body\n\n$block',
        );
      }
      await widget.repository.saveDay(
        dateKey,
        diary_pages.DiaryDay(dateKey: dateKey, pages: pages),
      );
      await _refreshPageIndex(dateKey, pages: pages);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '自动保存失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return false;
      }
      setState(() => _saveState = DiarySaveState.idle);
      _notifyDirty();
      context.showAppError('自动保存失败：$error');
      return false;
    }

    if (!mounted) {
      return true;
    }
    final isCurrent = formatDateKey(_selectedDate) == dateKey;
    final isLatest = _currentFullText == text;
    setState(() {
      if (text.trim().isEmpty) {
        _entryDates.remove(dateKey);
      } else {
        _entryDates.add(dateKey);
      }
      if (isCurrent) {
        _savedContent = text;
        // 保存期间又有新输入时保持「保存中」，交给后续保存处理。
        if (isLatest) {
          _saveState = text.trim().isEmpty
              ? DiarySaveState.idle
              : DiarySaveState.saved;
        }
      }
    });
    _notifyDirty();
    widget.onSaved?.call();
    return true;
  }

  void _handleBodyChanged(String value) {
    // 内容加载完成前不允许自动保存，避免把空内容或半成品写回日记文件。
    if (_loading) {
      return;
    }

    _setActiveBody(value);
    final fullText = _currentFullText;
    final dirty = fullText != _savedContent;
    _saver.cancelPending();

    setState(() {
      _wordCount = _countWords(fullText);
      if (!dirty) {
        _saveState = fullText.trim().isEmpty
            ? DiarySaveState.idle
            : DiarySaveState.saved;
      } else {
        _saveState = DiarySaveState.saving;
      }
    });

    _notifyDirty();
    if (!dirty) {
      return;
    }
    _saver.schedule();
  }

  DiaryContentBlocks get _currentBlocks => _blocks.withBody(_bodyText);

  /// 完整文件正文：所有页序列化后的正文，引用行仍放在文件末尾。
  String get _currentFullText => DiaryContentBlocks(
    body: diary_pages.DiaryPages.join(_pages),
    referenceLines: _blocks.referenceLines,
  ).fullText;

  void _setPageBody(int index, String value) {
    if (index < 0 || index >= _pages.length) {
      return;
    }
    final page = _pages[index];
    if (page.body == value) {
      return;
    }
    _pages[index] = page.copyWith(body: value);
  }

  void _setActiveBody(String value) => _setPageBody(_activePageIndex, value);

  /// 应用一组已经拆分好的正文内容，并立即保存。
  Future<bool> _applyBlocks(DiaryContentBlocks blocks) async {
    _blocks = blocks;
    _setActiveBody(blocks.body);
    _handleBodyChanged(blocks.body);
    return _saveNow();
  }

  Future<void> _selectDate(DateTime date) async {
    final target = dateOnly(date);
    if (isSameDay(target, _selectedDate)) {
      return;
    }
    final onOpenDate = widget.onOpenDate;
    if (onOpenDate != null) {
      onOpenDate(target);
      return;
    }

    // 先锁住编辑区并取消待执行的自动保存，避免保存过程中继续输入导致内容丢失。
    _saver.cancelPending();
    setState(() => _loading = true);
    final saved = await _saveNow();
    if (!mounted) {
      return;
    }
    if (!saved) {
      setState(() => _loading = false);
      return;
    }

    final textBeforeLoad = diary_pages.DiaryPages.join(_pages);
    final token = _loadGuard.next();
    setState(() {
      _selectedDate = target;
      _visibleMonth = DateTime(target.year, target.month);
      _loading = true;
      _blocks = DiaryContentBlocks.empty;
      _pages = [const diary_pages.DiaryPage(id: '', title: '', body: '')];
      _activePageIndex = 0;
      _savedContent = '';
      _wordCount = 0;
      _saveState = DiarySaveState.idle;
    });
    _goToPageAfterFrame(0);

    try {
      final dateKey = formatDateKey(target);
      await _migrateLocalAttachments(dateKey);
      final content = await _migrateDayContent(
        dateKey,
        await widget.repository.contentFor(dateKey),
      );
      if (!mounted ||
          !_loadGuard.isCurrent(token) ||
          !isSameDay(target, _selectedDate)) {
        return;
      }
      await _applyLoadedContent(
        dateKey: dateKey,
        content: content,
        textBeforeLoad: textBeforeLoad,
        entryDates: _entryDates,
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '切换日期时加载日记失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted || !_loadGuard.isCurrent(token)) {
        return;
      }
      setState(() => _loading = false);
      context.showAppError('日记加载失败：$error');
    }
  }

  void _goToday() {
    final today = dateOnly(DateTime.now());
    setState(() {
      _visibleMonth = DateTime(today.year, today.month);
    });
    unawaited(_selectDate(today));
  }

  void _changeMonth(int delta) {
    setState(() {
      _visibleMonth = DateTime(_visibleMonth.year, _visibleMonth.month + delta);
    });
  }

  /// 刷新当天的资料库引用（侧栏导航用）。
  Future<void> _refreshReferences({bool notifyBackup = false}) async {
    final dateKey = formatDateKey(_selectedDate);
    final references = await _resolveLibraryReferences(_blocks.referenceLines);
    if (!mounted) {
      return;
    }
    setState(() {
      if (formatDateKey(_selectedDate) == dateKey) {
        _libraryReferences = List.unmodifiable(references.references);
        _libraryPaths = Map.unmodifiable(references.paths);
      }
    });
    if (notifyBackup) {
      widget.onSaved?.call();
    }
  }

  Future<void> _addFiles() async {
    if (_fileBusy) {
      return;
    }

    final dateKey = formatDateKey(_selectedDate);
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        dialogTitle: '选择要引用的文件',
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '打开附件选择器失败',
        error: error,
        stackTrace: stackTrace,
      );
      _showMessage('无法打开文件选择器：$error');
      return;
    }
    if (result == null || result.files.isEmpty) {
      return;
    }

    setState(() => _fileBusy = true);
    final errors = <String>[];
    LibraryImportResult? importResult;
    try {
      final paths = <String>[];
      for (final file in result.files) {
        final path = file.path;
        if (path == null) {
          errors.add('${file.name}：无法读取文件路径');
        } else {
          paths.add(path);
        }
      }
      if (paths.isNotEmpty) {
        importResult = await _library.importForDiary(paths);
        errors.addAll(importResult.errors);
        final items = importResult.items;
        if (items.isNotEmpty) {
          final references = [
            for (final item in items)
              (itemId: item.id, label: item.fileName, isImage: item.isImage),
          ];
          if (mounted && formatDateKey(_selectedDate) == dateKey) {
            await _applyBlocks(
              _currentBlocks.appendLibraryReferences(references),
            );
          } else {
            // 用户已经切换到别的日期：直接把引用写回原来的日记文件。
            await widget.repository.updateContent(
              dateKey,
              (content) =>
                  DiaryContentBlocks.split(content)
                      .appendLibraryReferences(references)
                      .fullText,
            );
          }
        }
        if (items.isNotEmpty) {
          await _refreshReferences(notifyBackup: true);
        }
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '添加资料库附件失败',
        error: error,
        stackTrace: stackTrace,
      );
      errors.add('$error');
    } finally {
      if (mounted) {
        setState(() => _fileBusy = false);
      }
    }

    if (!mounted) {
      return;
    }
    final added = importResult?.items.length ?? 0;
    if (errors.isNotEmpty) {
      _showMessage(
        errors.length == 1
            ? errors.first
            : '有 ${errors.length} 个文件未能添加：${errors.first}',
      );
    } else if (added > 0) {
      _showMessage('已添加 $added 个资料库引用');
    }
  }

  Future<void> _pickLibraryReferences() async {
    if (_fileBusy) {
      return;
    }
    final items = await showLibraryItemPicker(context, service: _library);
    if (items.isEmpty || !mounted) {
      return;
    }
    final dateKey = formatDateKey(_selectedDate);
    final references = [
      for (final item in items)
        (itemId: item.id, label: item.fileName, isImage: item.isImage),
    ];
    try {
      if (formatDateKey(_selectedDate) == dateKey) {
        await _applyBlocks(_currentBlocks.appendLibraryReferences(references));
      } else {
        await widget.repository.updateContent(
          dateKey,
          (content) =>
              DiaryContentBlocks.split(content)
                  .appendLibraryReferences(references)
                  .fullText,
        );
      }
      await _refreshReferences(notifyBackup: true);
      if (mounted) {
        _showMessage('已插入 ${items.length} 个资料库引用');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '插入资料库引用失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('插入引用失败：$error');
      }
    }
  }

  Future<void> _removeLibraryReference(DiaryLibraryReference reference) async {
    if (_fileBusy) {
      return;
    }
    final dateKey = formatDateKey(_selectedDate);
    final confirmed = await showAppConfirm(
      context,
      title: '移除资料库引用？',
      message: '只移除日记里的这处引用，文件仍保留在${reference.item?.bucket.label ?? '资料库'}。',
      actionLabel: '移除引用',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _fileBusy = true);
    try {
      if (mounted && formatDateKey(_selectedDate) == dateKey) {
        await _applyBlocks(
          _currentBlocks.withoutLibraryReference(reference.itemId),
        );
      } else {
        await widget.repository.updateContent(
          dateKey,
          (content) => DiaryAttachmentMarkdown.removeTargetReferences(
            content,
            reference.target,
          ),
        );
      }
      await _refreshReferences(notifyBackup: true);
      if (mounted) {
        _showMessage('已移除引用，文件仍保留在资料库');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '移除资料库引用失败：${reference.displayName}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('移除引用失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _fileBusy = false);
      }
    }
  }

  /// 打开文件：图片走应用内置的查看器，其它文件仍交给系统默认程序。
  Future<void> _openPath(String path) async {
    if (ProjectFileService.isImageFile(path)) {
      await ImageViewerDialog.show(
        context,
        path: path,
        onOpenExternally: _openWithSystemApp,
      );
      return;
    }
    await _openWithSystemApp(path);
  }

  /// 用系统默认的打开方式处理文件，作为图片查看器的兜底出口。
  Future<void> _openWithSystemApp(String path) async {
    try {
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [
          path,
        ], mode: ProcessStartMode.detached);
      } else if (Platform.isMacOS) {
        await Process.start('open', [path], mode: ProcessStartMode.detached);
      } else {
        await Process.start('xdg-open', [
          path,
        ], mode: ProcessStartMode.detached);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '用系统默认程序打开文件失败',
        error: error,
        stackTrace: stackTrace,
      );
      _showMessage('无法打开文件：$error');
    }
  }

  int _countWords(String text) {
    var plain = DiarySegmentMarkdown.plainText(
      diary_pages.DiaryPages.plainText(text),
      includeCode: false,
    );
    // 去掉常见 Markdown 标记，避免把 #、**、链接目标等算进「字数」。
    plain = plain
        .replaceAllMapped(
          RegExp(r'!?\[([^\]]*)\]\([^)]*\)'),
          (match) => match.group(1) ?? '',
        )
        .replaceAll(RegExp(r'`+'), '')
        .replaceAll(RegExp(r'^\s{0,3}#{1,6}\s*', multiLine: true), '')
        .replaceAll(RegExp(r'^\s*[-*+>]\s+', multiLine: true), '')
        .replaceAll(RegExp(r'[*_~]'), '');
    return plain.replaceAll(RegExp(r'\s+'), '').length;
  }

  /// 找到某个 Segment 所在的页；碎片可能不在当前页。
  int? _pageIndexForSegment(String segmentId) {
    for (var i = 0; i < _pages.length; i++) {
      for (final block in DiarySegmentMarkdown.splitBlocks(_pages[i].body)) {
        if (block is DiarySegmentBlock && block.id == segmentId) {
          return i;
        }
      }
    }
    return null;
  }

  /// 打开 Segment 编辑弹窗，保存、删除或取消 Segment 后把结果写回正文。
  Future<void> _openSegmentEditor(DiarySegmentBlock segment) async {
    var availableTags = const <DiaryTagCatalogItem>[];
    try {
      availableTags = await _tagRepository.listTags();
    } catch (_) {
      // 标签加载失败时仍可编辑正文。
    }
    // 页模型下标签的真相在文件头部；修复过的文件里手写的标签也要参与展示，
    // 编辑结果以弹窗返回的列表为准。
    final initialTags = List<String>.from(segment.tags);
    final variablesByTopic = <String, List<TopicVariable>>{};
    for (final topic in _topics) {
      variablesByTopic[topic.id] = await _topicRepository.variablesOf(topic.id);
    }
    if (!mounted) {
      return;
    }
    final result = await showDiarySegmentEditor<DiarySegmentEditResult>(
      context: context,
      dialog: DiarySegmentEditDialog(
        segment: segment,
        initialTags: initialTags,
        availableTags: availableTags,
        availableTopics: _topics,
        variablesByTopic: variablesByTopic,
        loadTopicTotals: _topicTotalsByName,
        repository: widget.repository,
        asPanel: true,
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    if (result.restoreToBody) {
      // 弹窗里已确认过：直接用弹窗返回的（可能已编辑的）块还原文字。
      await _syncSegmentTags(result.segment.id, const []);
      await _restoreSegmentToBody(result.segment);
      await _loadTopics();
      return;
    }
    final targetIndex =
        _pageIndexForSegment(result.segment.id) ?? _activePageIndex;
    final blocks = DiarySegmentMarkdown.splitBlocks(_pages[targetIndex].body);
    var changed = false;
    final next = <DiaryBlock>[];
    for (final block in blocks) {
      if (block is DiarySegmentBlock && block.id == result.segment.id) {
        changed = true;
        // 删除时跳过该块，保存时用弹窗返回的新块替换。
        // 标签同时写进 Segment 文件头部：文件是标签的真相，
        // 数据库目录负责让标签工作区能列出它，保存时一并同步。
        if (!result.deleted) {
          result.segment.tags = [...result.tagNames];
          next.add(result.segment);
        }
        continue;
      }
      next.add(block);
    }
    if (!changed) {
      // 目标块在弹窗打开期间被其他操作移除，忽略本次结果。
      return;
    }
    _setPageBody(targetIndex, DiarySegmentMarkdown.joinBlocks(next));
    await _applyBlocks(_currentBlocks.withBody(_bodyText));
    await _syncSegmentTags(
      result.segment.id,
      result.deleted ? const [] : result.tagNames,
    );
    await _loadTopics();
    if (mounted) {
      _showMessage(result.deleted ? '已删除碎片' : '已保存碎片');
    }
  }

  /// 把标签登记到目录（tag_catalog）并重建当天的页派生索引。
  ///
  /// 页模型下标签的真相在页文件头部（由编辑器写入）；这里只负责让标签工作区
  /// 能列出它们、让 `page_tags` 索引可供跨日期搜索。同步失败不影响正文保存。
  Future<void> _syncSegmentTags(
    String segmentId,
    List<String> names, {
    String? dateKey,
  }) async {
    final key = dateKey ?? _dateKey;
    try {
      for (final name in names) {
        if (name.trim().isNotEmpty) {
          await _tagRepository.ensureTag(name);
        }
      }
      final day = await widget.repository.loadDay(key);
      await _pageIndex.replaceDay(key, day.pages);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '同步页标签失败：$segmentId',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 取消 Segment：剥掉标记，把标题/正文/进展的文字还原到原位置的正文里。
  ///
  /// 剩下的块原样保留；还原后引用行消失，自动保存时对应的 Segment 文件与
  /// 派生索引会一并清掉（与删除走同一条写盘路径），不会留下孤儿文件。
  Future<void> _restoreSegmentToBody(DiarySegmentBlock segment) async {
    final targetIndex = _pageIndexForSegment(segment.id);
    if (targetIndex == null) {
      return;
    }
    final restored = DiarySegmentMarkdown.unwrapSegment(
      _pages[targetIndex].body,
      segment,
    );
    if (restored == null) {
      // 目标块已在弹窗打开期间被其他操作移除。
      return;
    }
    _setPageBody(targetIndex, restored);
    await _applyBlocks(_currentBlocks.withBody(_bodyText));
    if (mounted) {
      _showMessage('已取消碎片，文字已还原到正文');
    }
  }

  /// 卡片右键的「取消 Segment」：属性会随块消失，先确认再还原文字。
  Future<void> _confirmCancelSegment(DiarySegmentBlock segment) async {
    // 多文档资料不能直接取消：主文档能还原进正文，额外文档会跟着目录丢掉。
    if (await widget.repository.segmentHasExtraDocs(_dateKey, segment.id)) {
      if (mounted) {
        context.showAppError('这条资料还有额外文档：先打开详情删除或合并，再取消碎片。');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '取消碎片？',
      message:
          '标题、正文与进展的文字会还原到日记正文中；状态、标签、主题归属等属性会被移除。'
          '确定取消这个碎片吗？',
      actionLabel: '还原为正文',
    );
    if (!confirmed || !mounted) {
      return;
    }
    await _restoreSegmentToBody(segment);
  }

  /// 顶栏「搜索」：跨天搜索当天正文与资料条目的额外文档。
  ///
  /// 命中资料条目时先跳日期再走 [_openSegmentFromIndex]，和主题时间线共用
  /// 同一条定位路径；正文命中只切到当天。
  Future<void> _openDiarySearch() async {
    final hit = await showDialog<DiarySearchHit>(
      context: context,
      builder: (_) => DiarySearchDialog(
        service: _diarySearchService,
        tagSearchService: _tagSearchService,
        tagRepository: _tagRepository,
      ),
    );
    if (hit == null || !mounted) {
      return;
    }
    final date = DateTime.tryParse(hit.dateKey);
    if (date == null) {
      _showMessage('无法定位这条记录的日期');
      return;
    }
    if (hit.kind == DiarySearchHitKind.tag) {
      final pageId = hit.segmentId;
      if (isSameDay(date, _selectedDate)) {
        await _focusPageById(pageId);
      } else {
        _pendingOpenPageId = pageId;
        await _selectDate(date);
      }
      return;
    }
    if (hit.segmentId.isEmpty) {
      await _selectDate(date);
      return;
    }
    await _openSegmentFromIndex(
      IndexedSegment(
        dateKey: hit.dateKey,
        fileName: DiarySegmentFile.fileNameFor(hit.segmentId),
        segmentId: hit.segmentId,
        title: hit.title,
        status: '',
        topic: '',
        tags: const <String>[],
      ),
    );
  }

  String get _dateKey => formatDateKey(_selectedDate);

  /// 顶栏唯一的标签入口：左侧标签目录（搜索/改名/改色/删除），右侧命中记录。
  Future<void> _openTagWorkspace() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => TagWorkspaceDialog(
        tagRepository: _tagRepository,
        searchService: _tagSearchService,
        onOpenDate: (dateKey) {
          final date = DateTime.tryParse(dateKey);
          if (date != null) {
            unawaited(_selectDate(date));
          }
        },
        onOpenPageId: (pageId) => unawaited(_focusPageById(pageId)),
        onRenamed: (oldName, newName) => _rewritePageTag(oldName, newName),
        onDeleted: (name) => _rewritePageTag(name, null),
      ),
    );
    await _loadAvailableTags();
  }

  /// 顶栏「主题」入口：弹窗列出所有主题。
  Future<void> _openTopicList() async {
    await showDialog<void>(
      context: context,
      builder: (_) => TopicListDialog(
        topics: _topics,
        archivedTopics: _archivedTopics,
        onOpenTopic: (topic) => unawaited(_openTopicDetail(topic)),
        onCreateTopic: () => unawaited(_createTopic()),
        onSearch: () => unawaited(_searchTopics()),
      ),
    );
  }

  /// 打开主题详情：变量定义、累计值与记录都来自数据库，不碰日记正文。
  Future<void> _openTopicDetail(DiaryTopic topic) async {
    final variables = await _topicRepository.variablesOf(topic.id);
    final totals = await _topicRecords.sumFor(topic.id);
    final records = await _topicRecords.recordsFor(topic.id);
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => TopicDetailDialog(
        topicTitle: topic.name,
        description: topic.description,
        archived: topic.isArchived,
        variables: variables,
        totals: totals,
        records: records,
        onEditTopic: topic.isArchived
            ? null
            : () => unawaited(_openTopicEditor(topic)),
        onArchive: topic.isArchived
            ? null
            : () => unawaited(_archiveTopic(topic)),
        onRestore: topic.isArchived
            ? () => unawaited(_restoreTopic(topic))
            : null,
        onDelete: () => unawaited(_deleteTopic(topic)),
        onCreateRecord: topic.isArchived
            ? null
            : () => unawaited(_editTopicRecord(topic, null)),
        onEditRecord: topic.isArchived
            ? null
            : (record) => unawaited(_editTopicRecord(topic, record)),
        onDeleteRecord: topic.isArchived
            ? null
            : (record) => unawaited(_deleteTopicRecord(topic, record)),
      ),
    );
  }

  /// 新增 / 编辑一条主题记录；只写 `topic_records`，不触碰任何日记页。
  Future<void> _editTopicRecord(
    DiaryTopic topic,
    DiaryTopicRecord? record,
  ) async {
    final variables = await _topicRepository.variablesOf(topic.id);
    if (!mounted) {
      return;
    }
    final result = await showDialog<TopicRecordEditResult>(
      context: context,
      builder: (_) => TopicRecordDialog(
        record: record,
        variables: variables,
        todayKey: _dateKey,
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    try {
      if (record == null) {
        await _topicRecords.add(
          topicId: topic.id,
          dateKey: result.dateKey,
          note: result.note,
          values: result.values,
        );
      } else {
        await _topicRecords.update(
          record.id,
          dateKey: result.dateKey,
          note: result.note,
          values: result.values,
        );
      }
      _showMessage(record == null ? '已添加主题记录' : '已保存主题记录');
      final refreshed = await _topicRepository.byId(topic.id) ?? topic;
      if (mounted) {
        await _openTopicDetail(refreshed);
      }
    } on ArgumentError catch (error) {
      if (mounted) {
        context.showAppError('保存记录失败：${error.message ?? error}');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '保存主题记录失败：${topic.id}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存记录失败：$error');
      }
    }
  }

  Future<void> _deleteTopicRecord(
    DiaryTopic topic,
    DiaryTopicRecord record,
  ) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除这条记录？',
      message: '记录里的变量数值会一并删除，主题累计值会立即重算。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await _topicRecords.delete(record.id);
      final refreshed = await _topicRepository.byId(topic.id) ?? topic;
      if (mounted) {
        await _openTopicDetail(refreshed);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '删除主题记录失败：${record.id}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('删除记录失败：$error');
      }
    }
  }

  /// 编辑主题本身：名称、说明、变量定义，全部写入数据库。
  Future<void> _openTopicEditor(DiaryTopic topic) async {
    final variables = await _topicRepository.variablesOf(topic.id);
    if (!mounted) {
      return;
    }
    final result = await showDialog<DiaryTopicEditResult>(
      context: context,
      builder: (_) => DiaryTopicEditDialog(topic: topic, variables: variables),
    );
    if (result == null || !mounted) {
      return;
    }
    try {
      if (result.name != topic.name) {
        await _topicRepository.rename(topic.id, result.name);
      }
      if (result.description != topic.description) {
        await _topicRepository.updateDescription(topic.id, result.description);
      }
      // 记录按稳定 variable_id 存值，变量改名不需要重写历史数据。
      await _topicRepository.setVariables(topic.id, result.variables);
      await _loadTopics();
      final updated = await _topicRepository.byId(topic.id);
      if (!mounted || updated == null) {
        return;
      }
      _showMessage('已保存主题「${updated.name}」');
      await _openTopicDetail(updated);
    } on ArgumentError catch (error) {
      if (mounted) {
        context.showAppError('保存主题失败：${error.message ?? error}');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '保存主题失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存主题失败：$error');
      }
    }
  }

  Future<void> _loadTopics() async {
    try {
      final all = await _topicRepository.list(includeArchived: true);
      if (!mounted) {
        return;
      }
      setState(() {
        _topics = [
          for (final topic in all)
            if (!topic.isArchived) topic,
        ];
        _archivedTopics = [
          for (final topic in all)
            if (topic.isArchived) topic,
        ];
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '主题列表加载失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 归档主题：软删，主题记录全部保留，可随时恢复。
  Future<void> _archiveTopic(DiaryTopic topic) async {
    final confirmed = await showAppConfirm(
      context,
      title: '归档主题？',
      message: '归档后主题从列表隐藏，它的变量定义与记录全部保留，可随时恢复。',
      actionLabel: '归档',
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await _topicRepository.archive(topic.id);
      await _loadTopics();
      if (mounted) {
        _showMessage('已归档主题「${topic.name}」');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '归档主题失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('归档主题失败：$error');
      }
    }
  }

  Future<void> _restoreTopic(DiaryTopic topic) async {
    try {
      await _topicRepository.restore(topic.id);
      await _loadTopics();
      final restored = await _topicRepository.byId(topic.id);
      if (!mounted) {
        return;
      }
      _showMessage('已恢复主题「${topic.name}」');
      if (restored != null) {
        await _openTopicDetail(restored);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '恢复主题失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('恢复主题失败：$error');
      }
    }
  }

  /// 硬删主题：级联删变量定义、记录与数值，日记页完全不受影响。
  Future<void> _deleteTopic(DiaryTopic topic) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除主题？',
      message: '主题的变量定义与全部记录都会删除，无法恢复。日记正文与页不受影响。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await _topicRepository.delete(topic.id);
      await _loadTopics();
      if (mounted) {
        _showMessage('已删除主题「${topic.name}」');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '删除主题失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('删除主题失败：$error');
      }
    }
  }

  /// 新建主题：只写数据库记录，不再生成碎片文件。
  Future<void> _createTopic() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const TopicNameDialog(),
    );
    if (name == null || !mounted) {
      return;
    }
    try {
      final topic = await _topicRepository.create(name: name);
      await _loadTopics();
      if (!mounted) {
        return;
      }
      // 建完直接进编辑面板：变量定义是主题最常见的第一步。
      await _openTopicEditor(topic);
    } on ArgumentError catch (error) {
      if (mounted) {
        context.showAppError('创建主题失败：${error.message ?? error}');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '创建主题失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('创建主题失败：$error');
      }
    }
  }

  Future<void> _searchTopics() async {
    final topic = await showDialog<DiaryTopic>(
      context: context,
      builder: (_) => TopicPickerDialog(topics: _topics),
    );
    if (topic == null || !mounted) {
      return;
    }
    await _openTopicDetail(topic);
  }

  /// 全局 Segment 点击：先切到记录所在日期，再打开这条 Segment 的详情弹窗。
  ///
  /// 记录来自派生索引，可能比文件旧，所以目标块一律从当前编辑器正文里
  /// 按 id / 文件名找；找不到就提示，避免打开一个保存不了的空弹窗。
  Future<void> _openSegmentFromIndex(IndexedSegment record) async {
    final date = DateTime.tryParse(record.dateKey);
    if (date == null) {
      _showMessage('无法定位这条记录的日期');
      return;
    }
    final onOpenSegmentAtDate = widget.onOpenSegmentAtDate;
    if (onOpenSegmentAtDate != null) {
      onOpenSegmentAtDate(record.dateKey, record.segmentId);
      return;
    }
    if (_loading) {
      _showMessage('日记正在加载，请稍后再试');
      return;
    }
    if (!isSameDay(date, _selectedDate)) {
      await _selectDate(date);
      if (!mounted || !isSameDay(date, _selectedDate) || _loading) {
        return;
      }
    }
    DiarySegmentBlock? target;
    for (final page in _pages) {
      target = _findSegment(
        DiarySegmentMarkdown.splitBlocks(page.body),
        record,
      );
      if (target != null) {
        break;
      }
    }
    if (target == null) {
      _showMessage('这条碎片在当前日记里已不存在，请刷新全局列表');
      return;
    }
    await _openSegmentEditor(target);
  }

  DiarySegmentBlock? _findSegment(
    List<DiaryBlock> blocks,
    IndexedSegment record,
  ) {
    for (final block in blocks) {
      if (block is DiarySegmentBlock &&
          (block.id == record.segmentId ||
              DiarySegmentFile.fileNameFor(block.id) == record.fileName)) {
        return block;
      }
    }
    return null;
  }

  void openSegmentById(String segmentId) {
    if (_loading) {
      _pendingOpenSegmentId = segmentId;
      return;
    }
    for (final page in _pages) {
      for (final block in DiarySegmentMarkdown.splitBlocks(page.body)) {
        if (block is DiarySegmentBlock && block.id == segmentId) {
          unawaited(_openSegmentEditor(block));
          return;
        }
      }
    }
  }

  /// 把当前日期的正文重新读入编辑器（文件被其它流程改动后调用）。
  Future<void> _reloadEditorContent() async {
    if (!mounted) {
      return;
    }
    final content = await widget.repository.contentFor(_dateKey);
    if (!mounted) {
      return;
    }
    final blocks = DiaryContentBlocks.split(content);
    final pages = diary_pages.DiaryPages.split(blocks.body);
    final active = pages.isEmpty
        ? 0
        : _activePageIndex.clamp(0, pages.length - 1);
    final fullText = DiaryContentBlocks(
      body: diary_pages.DiaryPages.join(pages),
      referenceLines: blocks.referenceLines,
    ).fullText;
    setState(() {
      _blocks = blocks;
      _pages = pages.isEmpty
          ? [const diary_pages.DiaryPage(id: '', title: '', body: '')]
          : pages;
      _activePageIndex = active;
      _savedContent = fullText;
      _wordCount = _countWords(fullText);
    });
    _goToPageAfterFrame(active);
  }

  /// 标签改名或删除后，把页文件头部的标签名跟着改。
  ///
  /// 页文件是标签真相，`page_tags` 只是派生索引；逐日读写页而不是只改索引，
  /// 保证外部直接看文件时也不会残留旧标签名。
  Future<void> _rewritePageTag(String oldName, String? newName) async {
    final old = oldName.trim();
    if (old.isEmpty) {
      return;
    }
    _segmentTagRewriteRunning = true;
    try {
      await _saveNow();
      final dates = await widget.repository.entryDates();
      var currentChanged = false;
      for (final dateKey in dates) {
        try {
          final day = await widget.repository.loadDay(dateKey);
          List<String> rewrite(List<String> tags) {
            final result = <String>[];
            for (final tag in tags) {
              if (tag == old) {
                if (newName != null && newName.trim().isNotEmpty) {
                  result.add(newName.trim());
                }
              } else {
                result.add(tag);
              }
            }
            return result;
          }

          final pages = [
            for (final page in day.pages)
              page.copyWith(tags: rewrite(page.tags)),
          ];
          final changed = pages.asMap().entries.any(
            (entry) =>
                !_sameStrings(entry.value.tags, day.pages[entry.key].tags),
          );
          if (!changed) {
            continue;
          }
          await widget.repository.saveDay(
            dateKey,
            diary_pages.DiaryDay(dateKey: dateKey, pages: pages),
          );
          await _refreshPageIndex(dateKey, pages: pages);
          if (dateKey == _dateKey) {
            currentChanged = true;
          }
        } catch (error, stackTrace) {
          AppLogger.instance.error(
            'Diary',
            '重写页标签失败：$dateKey',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
      if (!currentChanged || !mounted) {
        return;
      }
      await _reloadEditorContent();
    } finally {
      _segmentTagRewriteRunning = false;
    }
  }

  bool _sameStrings(List<String> a, List<String> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  void _showMessage(String message) => context.showAppMessage(message);

  double get _fontScale => _fontSize / _defaultFontSize;

  void _changeFontSize(double delta) {
    final next = (_fontSize + delta).clamp(_minFontSize, _maxFontSize);
    if (next == _fontSize) {
      return;
    }
    setState(() => _fontSize = next);
  }

  void _resetFontSize() {
    final preferred = EditorPreferences.instance.fontSize;
    if (_fontSize == preferred) {
      return;
    }
    setState(() => _fontSize = preferred);
  }

  void _toggleSidePanel() {
    if (!mounted) {
      return;
    }
    if (PaneViewport.metricsOf(context).isCompact) {
      unawaited(_openSidePanelSheet(dateOnly(DateTime.now())));
      return;
    }
    setState(() => _showSidePanel = !_showSidePanel);
    unawaited(
      _metaDatabase
          .writeMeta(_sidePanelVisibleKey, _showSidePanel ? '1' : '0')
          .catchError((Object _) {}),
    );
  }

  /// 窄栏（副屏）下日历/引用面板改为底部弹层，不再与编辑器并排挤占宽度。
  Future<void> _openSidePanelSheet(DateTime today) async {
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final height = MediaQuery.sizeOf(sheetContext).height * 0.78;
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            0,
            AppSpacing.md,
            AppSpacing.md,
          ),
          child: SizedBox(height: height, child: _buildSidePanel(today)),
        );
      },
    );
  }

  Widget _buildSidePanel(DateTime today) {
    return DiarySidePanel(
      month: _visibleMonth,
      selectedDate: _selectedDate,
      today: today,
      entryDates: _entryDates,
      reminderDates: widget.reminders?.reminderDates ?? const {},
      busy: _fileBusy,
      loading: _loading,
      onGoToday: _goToday,
      onSelectDate: (date) => unawaited(_selectDate(date)),
      onPreviousMonth: () => _changeMonth(-1),
      onNextMonth: () => _changeMonth(1),
      onAddFiles: () => unawaited(_addFiles()),
      libraryReferences: _libraryReferences,
      onOpenLibraryReference: (reference) =>
          unawaited(_openMarkdownLink(reference.target)),
      onRemoveLibraryReference: (reference) =>
          unawaited(_removeLibraryReference(reference)),
      onPickFromLibrary: () => unawaited(_pickLibraryReferences()),
      reminders: _currentPageReminders,
      onAddReminder: widget.reminders == null
          ? null
          : () => unawaited(_addReminderForCurrentPage()),
      onOpenReminder: widget.reminders == null
          ? null
          : (reminder) => unawaited(_editReminder(reminder)),
      onDeleteReminder: widget.reminders == null
          ? null
          : (reminder) => unawaited(_deleteReminder(reminder)),
    );
  }

  /// 日历是否由右栏托管。
  bool get _calendarExternal =>
      widget.calendarHostedExternally && widget.calendarController != null;

  /// 把当前日历状态同步给右栏控制器。
  ///
  /// 在 post-frame 回调里写，避免页面 build 期间触发右栏重建；控制器按值去重，
  /// 重复同步不会造成循环刷新。
  void _syncCalendarController(DateTime today) {
    final controller = widget.calendarController;
    if (controller == null || !widget.isActive || !mounted) {
      return;
    }
    controller.update(
      DiaryCalendarState(
        owner: this,
        month: _visibleMonth,
        selectedDate: _selectedDate,
        today: today,
        entryDates: Set<String>.unmodifiable(_entryDates),
        reminderDates: Set<String>.unmodifiable(
          widget.reminders?.reminderDates ?? const <String>{},
        ),
        loading: _loading,
        busy: _fileBusy,
        libraryReferences: _libraryReferences,
        onSelectDate: (date) => unawaited(_selectDate(date)),
        onPreviousMonth: () => _changeMonth(-1),
        onNextMonth: () => _changeMonth(1),
        onAddFiles: () => unawaited(_addFiles()),
        onGoToday: _goToday,
        onOpenLibraryReference: (reference) =>
            unawaited(_openMarkdownLink(reference.target)),
        onRemoveLibraryReference: (reference) =>
            unawaited(_removeLibraryReference(reference)),
        onPickFromLibrary: () => unawaited(_pickLibraryReferences()),
        reminders: _currentPageReminders,
        onAddReminder: widget.reminders == null
            ? null
            : () => unawaited(_addReminderForCurrentPage()),
        onOpenReminder: widget.reminders == null
            ? null
            : (reminder) => unawaited(_editReminder(reminder)),
        onDeleteReminder: widget.reminders == null
            ? null
            : (reminder) => unawaited(_deleteReminder(reminder)),
      ),
    );
  }

  /// 注入到编辑器右键菜单的页面级操作。
  ///
  /// 目前只有全局注册表（如「打开文件」）：每项自带 visibility，由编辑器按
  /// 是否有选区过滤。全局标记在 Segment 编辑弹窗里切换。
  List<DiaryEditorMenuEntry> get _editorContextMenuItems => [
    for (final entry in EditorContextMenuRegistry.entries)
      DiaryEditorMenuEntry(
        label: entry.label,
        visibility: entry.visibility,
        onPressed: (selectedText) =>
            unawaited(entry.onSelected(context, selectedText)),
      ),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final today = dateOnly(DateTime.now());

    if (_calendarExternal) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _syncCalendarController(today),
      );
    }
    final metrics = PaneViewport.metricsOf(context);
    final compact = metrics.isCompact;
    final horizontal = metrics.pageHorizontalInset;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontal,
        compact ? AppSpacing.sm : AppSpacing.md,
        horizontal,
        compact ? AppSpacing.lg : AppSpacing.xxl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _buildEditor(scheme)),
                AnimatedSize(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  alignment: Alignment.centerRight,
                  clipBehavior: Clip.antiAlias,
                  child: !_calendarExternal && _showSidePanel && !compact
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(width: AppSpacing.md),
                            SizedBox(width: 360, child: _buildSidePanel(today)),
                          ],
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditorTopBar() {
    final compact = PaneViewport.metricsOf(context).isCompact;
    return SizedBox(
      width: double.infinity,
      child: DiaryEditorToolbar(
        sectionHeader: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            DiaryToolbarActionButton(
              icon: Icons.bookmark_rounded,
              label: '主题',
              count: _topics.length,
              tooltip: '查看主题',
              onTap: () => unawaited(_openTopicList()),
            ),
            DiaryToolbarActionButton(
              icon: Icons.label_rounded,
              label: '标签',
              tooltip: '打开标签工作区',
              onTap: () => unawaited(_openTagWorkspace()),
            ),
            DiaryToolbarActionButton(
              icon: Icons.search_rounded,
              label: '搜索',
              tooltip: '搜索日记与资料文档',
              onTap: () => unawaited(_openDiarySearch()),
            ),
          ],
        ),
        wordCount: _wordCount,
        saveState: _saveState,
        mode: _mode,
        onModeChanged: (mode) => setState(() => _mode = mode),
        fontSize: _fontSize,
        minFontSize: _minFontSize,
        maxFontSize: _maxFontSize,
        defaultFontSize: EditorPreferences.instance.fontSize,
        onFontSizeChanged: (delta) => _changeFontSize(delta.toDouble()),
        onResetFontSize: _resetFontSize,
        onInsertJson: _mode == DiaryEditorMode.preview
            ? null
            : () => _editorController.insertJsonBlock(),
        sidePanelVisible: compact ? false : _showSidePanel,
        onToggleSidePanel: _calendarExternal ? null : _toggleSidePanel,
      ),
    );
  }

  /// 标签搜索命中后定位到具体页；日期尚未加载完时先记下 id。
  Future<void> _focusPageById(String pageId) async {
    if (pageId.trim().isEmpty) {
      return;
    }
    if (_loading) {
      _pendingOpenPageId = pageId;
      return;
    }
    final index = _pages.indexWhere((page) => page.id == pageId);
    if (index < 0) {
      _showMessage('这一页在当前日记里已不存在');
      return;
    }
    _goToPage(index);
  }

  void _goToPage(int index) {
    if (index < 0 || index >= _pages.length) {
      return;
    }
    if (_pageController.hasClients) {
      unawaited(
        _pageController.animateToPage(
          index,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        ),
      );
    } else {
      _handlePageChanged(index);
    }
  }

  /// 页数量变化后，PageView 要到下一帧才有新的 itemCount，切页必须延后。
  void _goToPageAfterFrame(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _goToPage(index);
      }
    });
  }

  void _handlePageChanged(int index) {
    if (index < 0 || index >= _pages.length || index == _activePageIndex) {
      return;
    }
    setState(() => _activePageIndex = index);
  }

  Future<void> _addPage() async {
    await _saveNow();
    if (!mounted) {
      return;
    }
    final index = _activePageIndex + 1;
    setState(() {
      _pages = diary_pages.DiaryPages.ensureIds(_pages);
      _pages.insert(index, diary_pages.DiaryPages.newPage());
      _activePageIndex = index;
    });
    _handleBodyChanged(_bodyText);
    _goToPageAfterFrame(index);
  }

  Future<void> _renamePage(int index) async {
    if (index < 0 || index >= _pages.length) {
      return;
    }
    final controller = TextEditingController(text: _pages[index].title);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重命名页'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 1,
          decoration: const InputDecoration(
            hintText: '输入页标题',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null || !mounted) {
      return;
    }
    final page = _pages[index];
    if (page.title == result) {
      return;
    }
    setState(() => _pages[index] = page.copyWith(title: result));
    _handleBodyChanged(_bodyText);
  }

  /// 编辑某一页的标签。标签挂在页上（页文件头部的 `tags`），这里改内存页后
  /// 交给自动保存落盘，并顺手把新名字登记进标签目录。
  Future<void> _editPageTags(int index) async {
    if (index < 0 || index >= _pages.length) {
      return;
    }
    if (_availableTags.isEmpty) {
      await _loadAvailableTags();
      if (!mounted) {
        return;
      }
    }
    final page = _pages[index];
    final result = await showPageTagEditorDialog(
      context: context,
      initialTags: page.tags,
      availableTags: _availableTags,
    );
    if (result == null || !mounted) {
      return;
    }
    await _setPageTags(index, result);
  }

  Future<void> _setPageTags(int index, List<String> names) async {
    if (index < 0 || index >= _pages.length) {
      return;
    }
    final cleaned = <String>[];
    final seen = <String>{};
    for (final raw in names) {
      final name = raw.trim();
      if (name.isEmpty || !seen.add(name.toLowerCase())) {
        continue;
      }
      cleaned.add(name);
    }
    final current = _pages[index].tags;
    final unchanged =
        current.length == cleaned.length &&
        current.every(
          (tag) =>
              cleaned.any((name) => name.toLowerCase() == tag.toLowerCase()),
        );
    if (unchanged) {
      return;
    }
    setState(() {
      // 单页没有标题时也要写出页标记，否则标签没有地方存。
      final withIds = diary_pages.DiaryPages.ensureIds(_pages);
      _pages = [
        for (var i = 0; i < withIds.length; i++)
          i == index ? withIds[i].copyWith(tags: cleaned) : withIds[i],
      ];
    });
    for (final name in cleaned) {
      try {
        await _tagRepository.ensureTag(name);
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'Diary',
          '登记页标签失败：$name',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    await _loadAvailableTags();
    _handleBodyChanged(_bodyText);
  }

  Future<void> _deletePage(int index) async {
    if (index <= 0) {
      _showMessage('第一页是默认页，不能删除');
      return;
    }
    if (_pages.length <= 1) {
      _showMessage('至少需要保留一页');
      return;
    }
    final label = diary_pages.DiaryPages.titleFor(_pages[index], index);
    final confirmed = await showAppConfirm(
      context,
      title: '删除「$label」？',
      message: '这一页的正文会一并删除，删除后无法恢复。其它页不受影响。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _pages.removeAt(index);
      if (index < _activePageIndex) {
        _activePageIndex -= 1;
      } else if (_activePageIndex >= _pages.length) {
        _activePageIndex = _pages.length - 1;
      }
    });
    _handleBodyChanged(_bodyText);
    _goToPageAfterFrame(_activePageIndex);
  }

  void _movePage(int index, int delta) {
    final target = index + delta;
    if (index < 0 || target < 0 || target >= _pages.length) {
      return;
    }
    setState(() {
      final page = _pages.removeAt(index);
      _pages.insert(target, page);
      if (_activePageIndex == index) {
        _activePageIndex = target;
      } else if (_activePageIndex == target) {
        _activePageIndex = index;
      }
    });
    _handleBodyChanged(_bodyText);
    _goToPageAfterFrame(_activePageIndex);
  }

  Widget _buildEditor(ColorScheme scheme) {
    final compact = PaneViewport.metricsOf(context).isCompact;
    return pageSwitchShortcut(
      onPrevious: () => _goToPage(_activePageIndex - 1),
      onNext: () => _goToPage(_activePageIndex + 1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildEditorTopBar(),
          const SizedBox(height: AppSpacing.xs),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.45),
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        Expanded(
                          child: _loading
                              ? const Center(
                                  child: AppLoadingIndicator(
                                    size: AppLoadingSize.md,
                                    strokeWidth: 2.4,
                                  ),
                                )
                              : _buildEditorBody(scheme, compact: compact),
                        ),
                        if (!_loading && _hasFooterContent) ...[
                          Divider(
                            height: 1,
                            color: scheme.outlineVariant.withValues(
                              alpha: 0.45,
                            ),
                          ),
                          DiarySpecialFooter(
                            dateKey: _dateKey,
                            referenceLines: _blocks.referenceLines,
                            onOpenTarget: (target) =>
                                unawaited(_openMarkdownLink(target)),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (compact) ...[
            const SizedBox(height: AppSpacing.sm),
            _buildCompactFooter(scheme),
          ] else if (_pages.length > 1) ...[
            const SizedBox(height: AppSpacing.sm),
            DiaryPageTabs(
              pages: _pages,
              availableTags: _availableTags,
              activeIndex: _activePageIndex,
              onSelect: _goToPage,
              onAdd: () => unawaited(_addPage()),
              onRename: (index) => unawaited(_renamePage(index)),
              onDelete: (index) => unawaited(_deletePage(index)),
              onMove: _movePage,
              onEditTags: (index) => unawaited(_editPageTags(index)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEditorBody(ColorScheme scheme, {required bool compact}) {
    final Widget content;
    if (_pages.length <= 1) {
      content = _buildPageBody(scheme, 0, active: true);
    } else {
      content = PageView.builder(
        controller: _pageController,
        physics: const PageScrollPhysics(),
        itemCount: _pages.length,
        onPageChanged: _handlePageChanged,
        itemBuilder: (context, index) =>
            _buildPageBody(scheme, index, active: index == _activePageIndex),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [Expanded(child: content)],
    );
  }

  /// 每页自己的页头：标题 + 该页标签摘要，随页一起滑动，不再提到整页顶部。
  Widget _buildPageHeader(
    ColorScheme scheme,
    int index, {
    required bool active,
  }) {
    if (index < 0 || index >= _pages.length) {
      return const SizedBox.shrink();
    }
    final page = _pages[index];
    final showTitle =
        index > 0 || (_pages.length <= 1 && page.title.trim().isNotEmpty);
    final showTagBar = active || page.tags.isNotEmpty;
    if (!showTitle && !showTagBar) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showTitle)
          index > 0
              ? active
                    ? _buildActivePageTitle(scheme)
                    : _buildReadOnlyPageTitle(scheme, page, index)
              : _buildDefaultPageTitle(page.title, scheme),
        if (showTagBar) _buildPageTagBar(scheme, index, active: active),
      ],
    );
  }

  Widget _buildReadOnlyPageTitle(
    ColorScheme scheme,
    diary_pages.DiaryPage page,
    int index,
  ) {
    final title = diary_pages.DiaryPages.titleFor(page, index);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 20,
            decoration: BoxDecoration(
              color: scheme.outlineVariant,
              borderRadius: BorderRadius.circular(AppRadii.pill),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.title,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDefaultPageTitle(String title, ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 20,
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(AppRadii.pill),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.title,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 页内标签摘要行：只读显示该页彩色标签；仅当前页给出编辑入口。
  Widget _buildPageTagBar(
    ColorScheme scheme,
    int index, {
    required bool active,
  }) {
    final page = _pages[index];
    final label = diary_pages.DiaryPages.titleFor(page, index);
    final compact = PaneViewport.metricsOf(context).isCompact;
    final single = !compact && _pages.length <= 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 10, 4),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DiaryPageTagSummary(
                tags: page.tags,
                availableTags: _availableTags,
              ),
            ),
          ),
          if (active) _tagEditButton(scheme, index, empty: page.tags.isEmpty),
          if (active && single) ...[
            Tooltip(
              message: '新增页',
              child: TextButton.icon(
                onPressed: () => unawaited(_addPage()),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.add_rounded, size: 15),
                label: const Text('新增页'),
              ),
            ),
            PopupMenuButton<String>(
              tooltip: '页操作：$label',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              position: PopupMenuPosition.under,
              onSelected: (action) => _handlePageMenuAction(action, index),
              itemBuilder: (context) => _pageMenuItems(index),
              icon: Icon(
                Icons.more_horiz_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _tagEditButton(ColorScheme scheme, int index, {required bool empty}) {
    final label = empty ? '添加标签' : '编辑标签';
    return Tooltip(
      message: label,
      child: TextButton.icon(
        onPressed: () => unawaited(_editPageTags(index)),
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          minimumSize: const Size(0, 28),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: scheme.onSurfaceVariant,
        ),
        icon: Icon(empty ? Icons.add_rounded : Icons.edit_outlined, size: 14),
        label: Text(label),
      ),
    );
  }

  List<PopupMenuItem<String>> _pageMenuItems(int index) {
    return [
      const PopupMenuItem(value: 'tags', child: Text('标签…')),
      const PopupMenuItem(value: 'rename', child: Text('重命名')),
      const PopupMenuItem(value: 'add', child: Text('新增页')),
      PopupMenuItem(
        value: 'left',
        enabled: index > 0,
        child: const Text('向前移动'),
      ),
      PopupMenuItem(
        value: 'right',
        enabled: index < _pages.length - 1,
        child: const Text('向后移动'),
      ),
      PopupMenuItem(
        value: 'delete',
        enabled: index > 0,
        child: const Text('删除此页'),
      ),
    ];
  }

  void _handlePageMenuAction(String action, int index) {
    switch (action) {
      case 'tags':
        unawaited(_editPageTags(index));
      case 'rename':
        unawaited(_renamePage(index));
      case 'add':
        unawaited(_addPage());
      case 'left':
        _movePage(index, -1);
      case 'right':
        _movePage(index, 1);
      case 'delete':
        unawaited(_deletePage(index));
    }
  }

  /// 窄窗底栏：只保留页切换与页操作菜单；标签已随页头展示在每页上方。
  Widget _buildCompactFooter(ColorScheme scheme) {
    final index = _activePageIndex;
    if (index < 0 || index >= _pages.length) {
      return const SizedBox.shrink();
    }
    final page = _pages[index];
    final label = diary_pages.DiaryPages.titleFor(page, index);
    final multi = _pages.length > 1;
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          if (multi)
            _compactArrow(
              icon: Icons.chevron_left_rounded,
              tooltip: '上一页',
              enabled: index > 0,
              onPressed: () => _goToPage(index - 1),
              scheme: scheme,
            ),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: PopupMenuButton<String>(
                tooltip: '页操作：$label',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                position: PopupMenuPosition.under,
                onSelected: (action) => _handlePageMenuAction(action, index),
                itemBuilder: (context) => _pageMenuItems(index),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.arrow_drop_down_rounded,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (multi)
            _compactArrow(
              icon: Icons.chevron_right_rounded,
              tooltip: '下一页',
              enabled: index < _pages.length - 1,
              onPressed: () => _goToPage(index + 1),
              scheme: scheme,
            ),
        ],
      ),
    );
  }

  Widget _compactArrow({
    required IconData icon,
    required String tooltip,
    required bool enabled,
    required VoidCallback onPressed,
    required ColorScheme scheme,
  }) {
    return Tooltip(
      message: tooltip,
      child: IconButton(
        onPressed: enabled ? onPressed : null,
        icon: Icon(icon, size: 16),
        color: scheme.onSurfaceVariant,
        disabledColor: scheme.outlineVariant,
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 24, minHeight: 30),
      ),
    );
  }

  /// 第 2 页及以后是默认页之外的子页，正文上方固定展示可编辑标题；
  /// 第 1 页是当天主页，不占用标题位。
  Widget _buildActivePageTitle(ColorScheme scheme) {
    final index = _activePageIndex;
    if (index <= 0 || index >= _pages.length) {
      return const SizedBox.shrink();
    }
    final page = _pages[index];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 20,
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: BorderRadius.circular(AppRadii.pill),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _PageTitleField(
              key: ValueKey('page-title-${page.id}-$index'),
              title: page.title,
              hintText: '第 ${index + 1} 页标题',
              onChanged: (value) => _updatePageTitle(index, value),
            ),
          ),
        ],
      ),
    );
  }

  void _updatePageTitle(int index, String value) {
    if (index < 0 || index >= _pages.length) {
      return;
    }
    final page = _pages[index];
    if (page.title == value) {
      return;
    }
    setState(() => _pages[index] = page.copyWith(title: value));
    _handleBodyChanged(_bodyText);
  }

  /// 非活动页只渲染只读预览，避免多个 DiaryBlockEditor 争用同一个控制器。
  /// 滑动结束后 onPageChanged 会把它切回可编辑页。
  Widget _buildPageBody(ColorScheme scheme, int index, {required bool active}) {
    final Widget body;
    if (!active) {
      body = GestureDetector(
        onTap: () => _goToPage(index),
        child: _buildPreviewFor(_pages[index].body, scheme),
      );
    } else {
      body = _buildActivePageBody(scheme);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPageHeader(scheme, index, active: active),
        Expanded(child: body),
      ],
    );
  }

  Widget _buildActivePageBody(ColorScheme scheme) => switch (_mode) {
    DiaryEditorMode.edit => _buildSourceEditor(scheme),
    DiaryEditorMode.preview => _buildPreview(scheme),
    DiaryEditorMode.split => Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _buildSourceEditor(scheme)),
        VerticalDivider(
          width: 1,
          thickness: 1,
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
        Expanded(child: _buildPreview(scheme)),
      ],
    ),
  };

  Widget _buildSourceEditor(ColorScheme scheme) {
    return DiaryBlockEditor(
      controller: _editorController,
      initialText: _bodyText,
      onChanged: _handleBodyChanged,
      onOpenSegment: (segment) => unawaited(_openSegmentEditor(segment)),
      onCancelSegment: (segment) => unawaited(_confirmCancelSegment(segment)),
      style: TextStyle(
        fontSize: _fontSize,
        height: 1.75,
        fontFamily: 'Consolas',
        fontFamilyFallback: const ['Microsoft YaHei', 'Segoe UI'],
        color: scheme.onSurface,
      ),
      hintText: '# 今天\n\n记录发生的事情、想法或计划…',
      contextMenuItems: _editorContextMenuItems,
    );
  }

  Widget _buildPreview(ColorScheme scheme) =>
      _buildPreviewFor(_bodyText, scheme);

  Widget _buildPreviewFor(String text, ColorScheme scheme) {
    if (text.trim().isEmpty) {
      if (_hasFooterContent) {
        return Center(
          child: Text(
            '正文为空，提醒与附件固定显示在下方',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
            ),
          ),
        );
      }
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.article_outlined,
              size: 32,
              color: scheme.primary.withValues(alpha: 0.25),
            ),
            const SizedBox(height: 10),
            Text(
              '还没有内容，切换到编辑开始书写',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
              ),
            ),
          ],
        ),
      );
    }

    return DiaryPreview(
      text: text,
      scheme: scheme,
      buildMarkdown: (data) => _buildPreviewMarkdown(data, scheme),
    );
  }

  Widget _buildPreviewMarkdown(String data, ColorScheme scheme) {
    return Markdown(
      data: data,
      selectable: true,
      noScroll: true,
      padding: EdgeInsets.zero,
      onTapLink: (text, href, title) => unawaited(_openMarkdownLink(href)),
      imageBuilder: (uri, title, alt) => DiaryAttachmentImage(
        uri: uri,
        alt: alt,
        dataDirectory: widget.repository.dataDirectory.path,
        dateKey: _dateKey,
        onOpenPath: _openPath,
        libraryPaths: _libraryPaths,
      ),
      styleSheet: _markdownStyle(scheme),
      contextMenuBuilder: (context, editableTextState) {
        // 预览态的选区不属于块编辑器的活动文本块，页面级操作无法拿到正确偏移，
        // 这里只保留系统编辑菜单，避免点了没反应。
        return AdaptiveTextSelectionToolbar.buttonItems(
          anchors: editableTextState.contextMenuAnchors,
          buttonItems: [
            for (final item in editableTextState.contextMenuButtonItems)
              localizedContextMenuButtonItem(item),
          ],
        );
      },
    );
  }

  Future<void> _openMarkdownLink(String? href) async {
    if (href == null || href.trim().isEmpty) {
      return;
    }
    final itemId = DiaryAttachmentMarkdown.parseLibraryItemId(href);
    if (itemId != null) {
      try {
        final item = await _library.itemById(itemId);
        if (!mounted) {
          return;
        }
        if (item == null) {
          _showMessage('文件已不在资料库');
          return;
        }
        await _openPath(_library.absolutePathOf(item));
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'Diary',
          '打开资料库引用失败：$itemId',
          error: error,
          stackTrace: stackTrace,
        );
        if (mounted) {
          _showMessage('打开资料库引用失败：$error');
        }
      }
      return;
    }
    final path = DiaryAttachmentMarkdown.resolveLocalPath(
      widget.repository.dataDirectory.path,
      _dateKey,
      href,
    );
    if (path == null) {
      _showMessage('链接：$href');
      return;
    }
    if (!File(path).existsSync()) {
      _showMessage('附件不存在：${p.basename(path)}');
      return;
    }
    await _openPath(path);
  }

  MarkdownStyleSheet _markdownStyle(ColorScheme scheme) {
    final base = MarkdownStyleSheet.fromTheme(Theme.of(context));
    final scale = _fontScale;
    return base.copyWith(
      p: TextStyle(fontSize: _fontSize, height: 1.8, color: scheme.onSurface),
      h1: TextStyle(
        fontSize: AppTextSizes.display * scale,
        fontWeight: FontWeight.w700,
        height: 1.4,
        color: scheme.onSurface,
      ),
      h2: TextStyle(
        fontSize: AppTextSizes.headline * scale,
        fontWeight: FontWeight.w700,
        height: 1.4,
        color: scheme.onSurface,
      ),
      h3: TextStyle(
        fontSize: AppTextSizes.heading * scale,
        fontWeight: FontWeight.w600,
        height: 1.4,
        color: scheme.onSurface,
      ),
      em: TextStyle(fontStyle: FontStyle.italic, color: scheme.onSurface),
      strong: TextStyle(fontWeight: FontWeight.w700, color: scheme.onSurface),
      a: TextStyle(color: scheme.primary, decoration: TextDecoration.underline),
      code: TextStyle(
        fontFamily: 'Consolas',
        fontSize: AppTextSizes.bodyLarge * scale,
        color: scheme.onSurface,
        backgroundColor: scheme.surfaceContainerHighest,
      ),
      codeblockDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
      ),
      codeblockPadding: const EdgeInsets.all(14),
      blockquoteDecoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.35),
        border: Border(
          left: BorderSide(
            color: scheme.primary.withValues(alpha: 0.6),
            width: 3,
          ),
        ),
      ),
      blockquotePadding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      listBullet: TextStyle(
        fontSize: _fontSize,
        height: 1.8,
        color: scheme.onSurface,
      ),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
    );
  }

  bool get _hasFooterContent => _blocks.hasSpecial;

  /// 当前日记页的稳定编号；尚未分配（全新空页）时为空串。
  String get _activePageId {
    final index = _activePageIndex;
    if (index < 0 || index >= _pages.length) {
      return '';
    }
    return _pages[index].id.trim();
  }

  /// 绑定到当前日记页的提醒，一页可以有多条。
  List<DiaryReminder> get _currentPageReminders {
    final reminders = widget.reminders;
    final pageId = _activePageId;
    if (reminders == null || pageId.isEmpty) {
      return const [];
    }
    return reminders.remindersForPage(pageId);
  }

  /// 给当前页补齐稳定编号并落盘，保证提醒绑定的是持久化后的页编号。
  Future<String> _ensureActivePageIdForReminder() async {
    final index = _activePageIndex;
    if (index < 0 || index >= _pages.length) {
      return '';
    }
    final existing = _pages[index].id.trim();
    if (existing.isNotEmpty) {
      return existing;
    }
    final ensured = diary_pages.DiaryPages.ensureIds(_pages);
    if (!mounted) {
      return '';
    }
    setState(() => _pages = ensured);
    await _saveNow();
    return ensured[index].id.trim();
  }

  Future<void> _addReminderForCurrentPage() async {
    final reminders = widget.reminders;
    if (reminders == null) {
      return;
    }
    final pageId = await _ensureActivePageIdForReminder();
    if (!mounted || pageId.isEmpty) {
      return;
    }
    final today = dateOnly(DateTime.now());
    await showInfoEditor(
      context,
      service: reminders,
      date: _selectedDate.isBefore(today) ? null : _selectedDate,
      pageId: pageId,
      initialReminderEnabled: true,
    );
  }

  Future<void> _editReminder(DiaryReminder reminder) async {
    final reminders = widget.reminders;
    if (reminders == null) {
      return;
    }
    await showInfoEditor(context, service: reminders, reminder: reminder);
  }

  Future<void> _deleteReminder(DiaryReminder reminder) async {
    final reminders = widget.reminders;
    if (reminders == null) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '删除提醒？',
      message: '「${reminder.message}」删除后不再提醒。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await reminders.removeReminder(reminder.id);
    if (!mounted) {
      return;
    }
    _showMessage('已删除提醒');
  }
}

/// 子页标题输入框：页模型里标题就存在页文件夹头部，这里只负责即时编辑。
class _PageTitleField extends StatefulWidget {
  const _PageTitleField({
    super.key,
    required this.title,
    required this.hintText,
    required this.onChanged,
  });

  final String title;
  final String hintText;
  final ValueChanged<String> onChanged;

  @override
  State<_PageTitleField> createState() => _PageTitleFieldState();
}

class _PageTitleFieldState extends State<_PageTitleField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.title,
  );
  final FocusNode _focusNode = FocusNode();

  @override
  void didUpdateWidget(covariant _PageTitleField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focusNode.hasFocus && widget.title != _controller.text) {
      _controller.text = widget.title;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TextField(
      key: const ValueKey('diary-page-title-input'),
      controller: _controller,
      focusNode: _focusNode,
      maxLines: 1,
      onChanged: widget.onChanged,
      style: TextStyle(
        fontSize: AppTextSizes.heading,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        hintText: widget.hintText,
        hintStyle: TextStyle(
          fontSize: AppTextSizes.heading,
          fontWeight: FontWeight.w600,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
        ),
      ),
    );
  }
}
