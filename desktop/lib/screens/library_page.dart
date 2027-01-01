import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/models/library_bucket.dart';
import 'package:lgroup_app_kit/models/library_group.dart';
import 'package:lgroup_app_kit/models/library_item.dart';
import 'package:lgroup_app_kit/models/library_node.dart';
import 'package:lgroup_app_kit/services/library/library_node_tree.dart';
import 'package:lgroup_app_kit/services/library/library_reference_index.dart';
import 'package:lgroup_app_kit/services/library/library_thumbnail_service.dart';
import 'package:lgroup_app_kit/services/file_open_registry.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/project_file_service.dart';
import 'package:lgroup_app_kit/services/screen_capture_service.dart';
import 'package:lgroup_app_kit/services/shell_service.dart';
import 'package:lgroup_app_kit/widgets/app_skeleton.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';
import 'package:lgroup_app_kit/widgets/file_open_handler_dialog.dart';
import 'package:lgroup_app_kit/widgets/image_viewer_dialog.dart';
import 'package:lgroup_app_kit/widgets/library_calendar_view.dart';
import 'package:lgroup_app_kit/widgets/library_context_menu.dart';
import 'package:lgroup_app_kit/widgets/library_file_list.dart';
import 'package:lgroup_app_kit/widgets/library_folder_picker.dart';
import 'package:lgroup_app_kit/widgets/library_grid.dart';
import 'package:lgroup_app_kit/widgets/library_folder_rail.dart';
import 'package:lgroup_app_kit/widgets/library_group_dialog.dart';
import 'package:lgroup_app_kit/widgets/library_selection_bar.dart';
import 'package:lgroup_app_kit/widgets/library_type_overview.dart';
import 'package:lgroup_app_kit/widgets/library_type_rules_dialog.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';
import 'package:lgroup_app_kit/widgets/screenshot_overlay.dart';

/// 资料库页的三个视图。
enum _LibraryView { overview, bucket, calendar }

/// 资料库：类型总览 → 类型子页（左栏 全部 / 未分类 / 文件夹树），另有日历引用视窗。
///
/// 首页是四张类型卡片（照片 / 视频 / 文档 / 其他文件）；点卡片进入该类型的
/// 子页，按文件夹整理、搜索、导入、截图都在子页里。日记引用不再做左栏类目，
/// 而是从总览页进入的「按日历看」月历视窗，按引用日期跨类型汇总。
/// 条目打开统一走 [FileOpenRegistry]（与「文件」页同一套实现器）。
class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.dataDirectory,
    this.initialBucket,
    this.isActive = true,
    this.onChanged,
    this.onOpenTextFile,
    this.onOpenWithPlugin,
    this.screenCapture = const ScreenCaptureService(),
    this.readLibraryViewMode,
    this.writeLibraryViewMode,
  });

  final Directory dataDirectory;

  /// 初始类型；null 表示落在类型总览页。
  final LibraryBucket? initialBucket;
  final bool isActive;
  final VoidCallback? onChanged;

  /// 文本类条目交给工作区打开；为空则用系统默认程序。
  final ValueChanged<String>? onOpenTextFile;

  /// 交给已安装插件打开；插件打开方式由 manifest.fileOpeners 注册。
  final Future<void> Function(PluginFileOpenOpener opener, String path)?
  onOpenWithPlugin;

  /// 截图能力；测试里换成假实现，避免真的去抓屏幕。
  final ScreenCaptureService screenCapture;

  /// 展示方式的读写入口；默认落到 `AppConfig`，测试里可以换成内存实现。
  final Future<String> Function()? readLibraryViewMode;
  final Future<void> Function(String mode)? writeLibraryViewMode;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> implements FileOpenHost {
  final TextEditingController _searchController = TextEditingController();

  late LibraryService _service;

  /// 当前视图；默认落在类型总览页（传了 initialBucket 时直接进类型子页）。
  _LibraryView _view = _LibraryView.overview;

  /// 当前类型；仅类型子页非空。
  LibraryBucket? _bucket;

  /// 左栏统一选择态；默认落在「未分类」。
  LibrarySelection _selection = const LibraryDefaultFolderSelection();
  List<LibraryItem> _items = const <LibraryItem>[];
  List<LibraryGroup> _folders = const <LibraryGroup>[];

  /// `folderId → 展示路径`，随 `_folders` 一起刷新，避免每行重复摊平整棵树。
  Map<String, String> _folderPaths = const <String, String>{};
  LibraryReferenceIndex _references = LibraryReferenceIndex.empty;
  Set<String> _selectedIds = <String>{};
  bool _loading = true;
  bool _importing = false;
  bool _capturing = false;
  bool _selectionMode = false;
  String? _error;
  String _query = '';

  /// 展示方式：默认网格，视频走系统缩略图；列表模式保留给大量长文件名场景。
  bool _gridView = true;
  late LibraryThumbnailService _thumbnails;

  @override
  void initState() {
    super.initState();
    final initialBucket = widget.initialBucket;
    if (initialBucket != null) {
      _bucket = initialBucket;
      _view = _LibraryView.bucket;
    }
    _service = LibraryService.sharedFor(widget.dataDirectory)
      ..addListener(_handleServiceChanged);
    _thumbnails = LibraryThumbnailService(dataDirectory: widget.dataDirectory);
    unawaited(_restoreViewMode());
    if (widget.isActive) {
      unawaited(_load());
    }
  }

  Future<void> _restoreViewMode() async {
    final reader =
        widget.readLibraryViewMode ?? AppConfig.instance.readLibraryViewMode;
    final mode = await reader();
    if (!mounted) {
      return;
    }
    setState(() => _gridView = mode != 'list');
  }

  Future<void> _setViewMode(bool grid) async {
    if (_gridView == grid) {
      return;
    }
    setState(() => _gridView = grid);
    final writer =
        widget.writeLibraryViewMode ?? AppConfig.instance.writeLibraryViewMode;
    await writer(grid ? 'grid' : 'list');
  }

  @override
  void didUpdateWidget(covariant LibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!p.equals(oldWidget.dataDirectory.path, widget.dataDirectory.path)) {
      _service.removeListener(_handleServiceChanged);
      _service = LibraryService.sharedFor(widget.dataDirectory)
        ..addListener(_handleServiceChanged);
      _thumbnails = LibraryThumbnailService(
        dataDirectory: widget.dataDirectory,
      );
      unawaited(_load());
    } else if (widget.isActive && !oldWidget.isActive) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _service.removeListener(_handleServiceChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _handleServiceChanged() {
    unawaited(_load());
  }

  /// 当前选中的实体文件夹 id；视图/默认文件夹返回空。
  String? get _folderId => switch (_selection) {
    LibraryFolderSelection(:final folderId) => folderId,
    _ => null,
  };

  /// 当前类型的展示文案，用于左栏节点。
  String get _typeLabel => _bucket?.label ?? '全部';

  /// 条目是否落在当前类型内；不在类型子页时不按类型过滤。
  bool _inType(LibraryItem item) => _bucket == null || item.bucket == _bucket;

  String get _selectedNodeId => _selection.nodeId;

  LibraryGroup? get _selectedFolder {
    for (final folder in _folders) {
      if (folder.id == _folderId) {
        return folder;
      }
    }
    return null;
  }

  String get _viewLabel {
    final bucket = _bucket;
    return switch (_selection) {
      LibraryBucketAllSelection() =>
        bucket == null ? '全部文件' : '${bucket.label} · 全部文件',
      LibraryDefaultFolderSelection() => LibraryNodeTree.defaultFolderLabel,
      LibraryFolderSelection(:final folderId) =>
        _folderPathById(folderId) ?? '文件夹',
    };
  }

  Future<void> _load() async {
    try {
      await _service.ensureReady();
      final items = await _service.allItems();
      final folders = await _service.folders();
      final references = await _service.refreshReferences();
      if (!mounted) {
        return;
      }
      setState(() {
        _items = items;
        _folders = folders;
        _folderPaths = {
          for (final entry in LibraryNodeTree.orderedFolders(folders))
            entry.group.id: entry.path,
        };
        _references = references;
        _loading = false;
        _error = null;
        final selection = _selection;
        if (selection is LibraryFolderSelection &&
            !folders.any((folder) => folder.id == selection.folderId)) {
          _selection = const LibraryDefaultFolderSelection();
        }
        _selectedIds = {
          for (final id in _selectedIds)
            if (_items.any((item) => item.id == id)) id,
        };
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Library',
        '读取资料库失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  void _openOverview() {
    setState(() {
      _view = _LibraryView.overview;
      _bucket = null;
      _selectedIds = <String>{};
      _selectionMode = false;
    });
  }

  void _openBucket(LibraryBucket bucket) {
    setState(() {
      _view = _LibraryView.bucket;
      _bucket = bucket;
      _selection = const LibraryDefaultFolderSelection();
      _selectedIds = <String>{};
      _selectionMode = false;
      _query = '';
      _searchController.clear();
    });
  }

  void _openCalendar() {
    setState(() {
      _view = _LibraryView.calendar;
      _bucket = null;
      _selectedIds = <String>{};
      _selectionMode = false;
    });
  }

  void _selectNode(LibraryNode node) {
    setState(() {
      _selection = switch (node.kind) {
        LibraryNodeKind.bucketAll => const LibraryBucketAllSelection(),
        LibraryNodeKind.defaultFolder => const LibraryDefaultFolderSelection(),
        LibraryNodeKind.folder => LibraryFolderSelection(node.id),
      };
      _selectedIds = <String>{};
      _selectionMode = false;
    });
  }

  void _selectFolderId(String folderId) {
    setState(() {
      _selection = LibraryFolderSelection(folderId);
      _selectedIds = <String>{};
      _selectionMode = false;
    });
  }

  Map<LibraryBucket, int> get _bucketCounts {
    final counts = <LibraryBucket, int>{
      for (final bucket in LibraryBucket.values) bucket: 0,
    };
    for (final item in _items) {
      counts[item.bucket] = (counts[item.bucket] ?? 0) + 1;
    }
    return counts;
  }

  Map<String, int> get _folderCounts =>
      LibraryNodeTree.folderCounts(_folders, _items, _bucket);

  int get _defaultFolderCount =>
      LibraryNodeTree.defaultFolderCount(_folders, _items, _bucket);

  /// 「全部」视图在当前类型下的条目数。
  int get _bucketAllCount =>
      _bucket == null ? _items.length : (_bucketCounts[_bucket] ?? 0);

  /// 每个类型最近导入的前 3 条，供类型总览卡片预览。
  Map<LibraryBucket, List<LibraryItem>> get _recentByBucket {
    final result = <LibraryBucket, List<LibraryItem>>{};
    for (final item in _items) {
      result.putIfAbsent(item.bucket, () => <LibraryItem>[]).add(item);
    }
    for (final list in result.values) {
      list.sort((a, b) => b.importedAt.compareTo(a.importedAt));
      if (list.length > 3) {
        list.removeRange(3, list.length);
      }
    }
    return result;
  }

  Set<String> _subtreeIds(String folderId) =>
      LibraryNodeTree.subtreeIds(_folders, folderId);

  Iterable<LibraryItem> _itemsInFolder(String folderId) {
    final ids = _subtreeIds(folderId);
    return _items.where((item) {
      final itemFolder = item.folderId;
      return _inType(item) && itemFolder != null && ids.contains(itemFolder);
    });
  }

  List<LibraryItem> get _visibleItems {
    final query = _query.trim().toLowerCase();
    final knownFolderIds = <String>{for (final folder in _folders) folder.id};
    Iterable<LibraryItem> base = switch (_selection) {
      LibraryBucketAllSelection() => _items.where(_inType),
      LibraryDefaultFolderSelection() => _items.where(
        (item) =>
            _inType(item) &&
            LibraryNodeTree.isInDefaultFolder(item, knownFolderIds),
      ),
      LibraryFolderSelection(:final folderId) => _itemsInFolder(folderId),
    };
    // 有关键词时跨文件夹搜索当前类型：未分类里搜不到已归档的文件
    // 会让人以为文件丢了。
    if (query.isNotEmpty) {
      base = _items.where(_inType);
    }
    final filtered = [
      for (final item in base)
        if (query.isEmpty ||
            item.fileName.toLowerCase().contains(query) ||
            item.note.toLowerCase().contains(query))
          item,
    ];
    filtered.sort((a, b) => b.importedAt.compareTo(a.importedAt));
    return filtered;
  }

  String? _folderPathById(String folderId) => _folderPaths[folderId];

  String _folderPath(LibraryGroup folder) =>
      _folderPathById(folder.id) ?? folder.name;

  String _subtitleOf(LibraryItem item) {
    final parts = <String>[];
    final folderId = item.folderId;
    if (folderId != null) {
      for (final folder in _folders) {
        if (folder.id == folderId) {
          parts.add(_folderPath(folder));
          break;
        }
      }
    }
    if (item.isVideo) {
      final duration = item.durationMs;
      if (duration > 0) {
        parts.add(_formatDuration(duration));
      } else {
        parts.add('视频');
      }
    } else if (item.sourceKind == 'diary') {
      parts.add('来自日记');
    }
    return parts.join(' · ');
  }

  String _formatDuration(int milliseconds) {
    final totalSeconds = milliseconds ~/ 1000;
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  // ---------------------------------------------------------------------------
  // 导入
  // ---------------------------------------------------------------------------

  Future<void> _importFiles() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: '选择文件',
        allowMultiple: true,
        type: FileType.any,
      );
      final paths = [
        for (final file in result?.files ?? <PlatformFile>[])
          if (file.path != null) file.path!,
      ];
      if (paths.isEmpty) {
        return;
      }
      await _runImport(paths);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Library',
        '打开文件选择器失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('无法打开文件选择器：$error');
      }
    }
  }

  Future<void> _importFolder() async {
    try {
      final directory = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择文件夹',
      );
      if (directory == null || directory.trim().isEmpty) {
        return;
      }
      await _runImport([directory]);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Library',
        '打开目录选择器失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('无法打开目录选择器：$error');
      }
    }
  }

  Future<void> _runImport(List<String> paths) async {
    setState(() => _importing = true);
    try {
      final result = await _service.importPaths(paths, folderId: _folderId);
      if (!mounted) {
        return;
      }
      if (result.added > 0) {
        widget.onChanged?.call();
        context.showAppMessage('已加入资料库：${_bucketSummary(result.items)}');
      } else if (result.duplicates > 0) {
        context.showAppMessage('选中的文件已经在资料库中');
      } else if (result.failed > 0) {
        context.showAppError('导入失败 ${result.failed} 个文件，详见运行日志');
      } else {
        context.showAppMessage(result.summaryText);
      }
      await _load();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Library',
        '导入资料库失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('导入失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _importing = false);
      }
    }
  }

  String _bucketSummary(List<LibraryItem> items) {
    final counts = <LibraryBucket, int>{};
    for (final item in items) {
      counts[item.bucket] = (counts[item.bucket] ?? 0) + 1;
    }
    return [
      for (final entry in counts.entries) '${entry.key.label} ${entry.value}',
    ].join('、');
  }

  // ---------------------------------------------------------------------------
  // 截图
  // ---------------------------------------------------------------------------

  /// 截整屏 → 全屏浮层框选 → 存进资料库当前文件夹或复制到剪贴板。
  ///
  /// 截完的临时文件只用来走现有的导入链路（复制进对象库、按后缀归桶、
  /// 内容去重），导入后立刻删掉，资料库里留下的是副本。
  Future<void> _takeScreenshot() async {
    if (_capturing || _importing) {
      return;
    }
    setState(() => _capturing = true);
    Directory? tempDirectory;
    ScreenshotOverlaySession? session;
    final totalWatch = Stopwatch()..start();
    try {
      session = await widget.screenCapture.beginOverlayCapture();
      final image = session.image;
      if (!mounted) {
        return;
      }
      final overlay = showScreenshotOverlay(context, image: image);
      // 先把选区浮层画出来，再显示已经铺满屏幕的窗口，避免闪一下资料库页面。
      await WidgetsBinding.instance.endOfFrame.timeout(
        const Duration(milliseconds: 120),
        onTimeout: () {},
      );
      await session.reveal();
      AppLogger.instance.debug(
        'Library',
        '点击到浮层可用耗时 ${totalWatch.elapsedMilliseconds} ms',
      );
      final result = await overlay;
      // 浮层一关就把窗口恢复成正常大小，后面的编码、入库都在正常界面上进行。
      await session.close();
      if (result == null) {
        return;
      }
      final encodeWatch = Stopwatch()..start();
      final png = await encodeScreenshotPng(image, crop: result.crop);
      AppLogger.instance.debug(
        'Library',
        '截图编码 PNG 耗时 ${encodeWatch.elapsedMilliseconds} ms',
      );
      if (!mounted) {
        return;
      }
      if (result.action == ScreenshotOverlayAction.copy) {
        final copyWatch = Stopwatch()..start();
        await widget.screenCapture.copyPngToClipboard(png);
        AppLogger.instance.debug(
          'Library',
          '截图写剪贴板耗时 ${copyWatch.elapsedMilliseconds} ms',
        );
        if (mounted) {
          context.showAppMessage('已复制截图到剪贴板');
        }
        return;
      }
      tempDirectory = await Directory.systemTemp.createTemp('dobuilder-shot-');
      final file = File(
        p.join(tempDirectory.path, screenshotFileName(DateTime.now())),
      );
      await file.writeAsBytes(png, flush: true);
      final importWatch = Stopwatch()..start();
      final imported = await _service.importPaths([
        file.path,
      ], folderId: _folderId);
      AppLogger.instance.debug(
        'Library',
        '截图入库耗时 ${importWatch.elapsedMilliseconds} ms',
      );
      if (!mounted) {
        return;
      }
      _applyScreenshotResult(imported);
    } on ScreenCaptureException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ScreenCapture',
        '截图失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Library',
        '截图保存失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('截图保存失败：$error');
      }
    } finally {
      await session?.close();
      if (session != null) {
        // 等浮层那一帧彻底卸载后再释放图片，避免绘制到已释放的图。
        await WidgetsBinding.instance.endOfFrame;
        session.image.dispose();
      }
      if (tempDirectory != null) {
        try {
          if (await tempDirectory.exists()) {
            await tempDirectory.delete(recursive: true);
          }
        } catch (error) {
          AppLogger.instance.warn('ScreenCapture', '清理截图临时目录失败', error: error);
        }
      }
      if (mounted) {
        setState(() => _capturing = false);
      }
    }
  }

  void _applyScreenshotResult(LibraryImportResult result) {
    if (result.added > 0) {
      widget.onChanged?.call();
      final item = result.items.first;
      setState(() {
        _searchController.clear();
        _query = '';
        // 保持当前视图；类型子页下若截图属于别的类型则切过去，
        // 否则刚存的东西不在视野里。
        if (_view == _LibraryView.bucket && _bucket != item.bucket) {
          _bucket = item.bucket;
        }
      });
      context.showAppMessage('已保存到资料库：${_bucketSummary(result.items)}');
      return;
    }
    if (result.duplicates > 0) {
      context.showAppMessage('这张截图已经在资料库里，没有重复保存');
      return;
    }
    if (result.failed > 0) {
      context.showAppError('截图保存失败，详见运行日志');
      return;
    }
    context.showAppMessage(result.summaryText);
  }

  // ---------------------------------------------------------------------------
  // 条目操作
  // ---------------------------------------------------------------------------

  @override
  Future<void> previewInPage(String path) async {
    if (ProjectFileService.isImageFile(path)) {
      await ImageViewerDialog.show(
        context,
        path: path,
        onOpenExternally: (target) => const ShellService().openPath(target),
      );
      return;
    }
    final openText = widget.onOpenTextFile;
    if (openText != null) {
      openText(path);
      return;
    }
    await openSystem(path);
  }

  @override
  Future<void> openSystem(String path) async {
    try {
      await const ShellService().openPath(path);
    } on ShellException catch (error) {
      AppLogger.instance.warn('Library', '系统打开失败：$path', error: error);
      if (mounted) {
        context.showAppError(error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Library',
        '系统打开失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('无法打开文件：$error');
      }
    }
  }

  @override
  Future<void> openWithPlugin(PluginFileOpenOpener opener, String path) async {
    final handler = widget.onOpenWithPlugin;
    if (handler == null) {
      if (mounted) {
        context.showAppError('当前环境无法调用插件「${opener.pluginName}」');
      }
      return;
    }
    try {
      await handler(opener, path);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Library',
        '交给插件打开失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('无法用「${opener.displayLabel}」打开：$error');
      }
    }
  }

  Future<void> _openItem(LibraryItem item) async {
    final path = _service.absolutePathOf(item);
    final handlers = FileOpenRegistry.handlersForPath(path);
    final primary = handlers.first;
    if (primary.origin == FileOpenOrigin.builtIn || handlers.length == 1) {
      await primary.open(FileOpenInvocation(path: path, host: this));
      return;
    }
    if (!mounted) {
      return;
    }
    final choice = await showFileOpenHandlerPicker(context, handlers);
    if (!mounted || choice == null) {
      return;
    }
    await choice.open(FileOpenInvocation(path: path, host: this));
  }

  Future<void> _revealItem(LibraryItem item) async {
    try {
      await const ShellService().revealFile(_service.absolutePathOf(item));
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Library',
        '在资源管理器中定位失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('无法打开文件所在位置：$error');
      }
    }
  }

  Future<void> _deleteItems(Iterable<LibraryItem> items) async {
    final list = items.toList();
    if (list.isEmpty) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: list.length == 1 ? '从资料库删除这个文件？' : '删除选中的 ${list.length} 个文件？',
      message: '会删除资料库里的副本与记录，删除后无法恢复。被日记引用的文件不能删除。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    var deleted = 0;
    final errors = <String>[];
    for (final item in list) {
      try {
        await _service.deleteItem(item);
        deleted++;
      } on LibraryItemReferencedException catch (error) {
        errors.add('${item.fileName}：${error.message}');
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'Library',
          '删除资料库文件失败：${item.fileName}',
          error: error,
          stackTrace: stackTrace,
        );
        errors.add('${item.fileName}：$error');
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _selectedIds = <String>{};
      _selectionMode = false;
    });
    if (deleted > 0) {
      widget.onChanged?.call();
      context.showAppMessage('已删除 $deleted 个文件');
    }
    if (errors.isNotEmpty) {
      context.showAppError(errors.first);
    }
    await _load();
  }

  // ---------------------------------------------------------------------------
  // 文件夹操作
  // ---------------------------------------------------------------------------

  Future<void> _createFolder(LibraryGroup? parent) async {
    final effectiveParent = parent ?? _selectedFolder;
    final result = await showLibraryGroupDialog(
      context,
      parentLabel: effectiveParent == null
          ? LibraryNodeTree.defaultFolderLabel
          : _folderPath(effectiveParent),
    );
    if (result == null || !mounted) {
      return;
    }
    try {
      final created = await _service.createGroup(
        name: result.name,
        note: result.note,
        parentId: effectiveParent?.id,
      );
      if (!mounted) {
        return;
      }
      _selectFolderId(created.id);
      widget.onChanged?.call();
      context.showAppMessage('已创建文件夹「${created.name}」');
    } on LibraryException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  Future<void> _editFolder(LibraryGroup folder) async {
    final result = await showLibraryGroupDialog(context, group: folder);
    if (result == null || !mounted) {
      return;
    }
    try {
      await _service.updateGroup(folder, name: result.name, note: result.note);
      if (!mounted) {
        return;
      }
      widget.onChanged?.call();
      context.showAppMessage('已更新文件夹「${result.name}」');
      await _load();
    } on LibraryException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  Future<void> _deleteFolder(LibraryGroup folder) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除文件夹「${folder.name}」？',
      message: '文件夹里的文件不会被删除，只是回到默认文件夹。',
      actionLabel: '删除文件夹',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await _service.deleteGroup(folder);
      if (!mounted) {
        return;
      }
      if (_selection case LibraryFolderSelection(:final folderId)
          when folderId == folder.id) {
        setState(() {
          _selection = const LibraryDefaultFolderSelection();
          _selectedIds = <String>{};
          _selectionMode = false;
        });
      }
      widget.onChanged?.call();
      context.showAppMessage('已删除文件夹「${folder.name}」');
      await _load();
    } on LibraryException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  /// 拖拽该项时携带的 id：命中当前多选则整批拖走，否则只拖自己。
  Set<String> _dragIdsOf(LibraryItem item) =>
      _selectedIds.contains(item.id) && _selectedIds.isNotEmpty
      ? Set<String>.from(_selectedIds)
      : <String>{item.id};

  /// 拖拽落下：把条目移动到目标文件夹（null = 默认文件夹）。
  Future<void> _dropItemsToFolder(String? folderId, Set<String> ids) async {
    final targetName = folderId == null
        ? LibraryNodeTree.defaultFolderLabel
        : _folderPathById(folderId) ?? '文件夹';
    await _commitMoveToFolder(folderId, ids, targetName);
  }

  /// 移动落库的公共收尾：写库 → 清选中 → 提示 → 重新载入。
  Future<void> _commitMoveToFolder(
    String? folderId,
    Iterable<String> ids,
    String targetName,
  ) async {
    final list = ids.toList();
    if (list.isEmpty) {
      return;
    }
    try {
      await _service.moveItemsToFolder(folderId, list);
      if (!mounted) {
        return;
      }
      setState(() {
        _selectedIds = <String>{};
        _selectionMode = false;
      });
      widget.onChanged?.call();
      context.showAppMessage('已移动到「$targetName」');
      await _load();
    } on LibraryException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  Future<void> _moveItemsToFolder(Iterable<String> ids) async {
    final list = ids.toList();
    if (list.isEmpty) {
      return;
    }
    final targetId = await showLibraryFolderPicker(
      context,
      folders: _folders,
      itemCount: list.length,
    );
    if (targetId == null || !mounted) {
      return;
    }
    final targetName = targetId == libraryDefaultFolderId
        ? LibraryNodeTree.defaultFolderLabel
        : _folderPathById(targetId) ?? '文件夹';
    await _commitMoveToFolder(
      targetId == libraryDefaultFolderId ? null : targetId,
      list,
      targetName,
    );
  }

  Future<void> _moveItemsToDefaultFolder(Iterable<String> ids) async {
    await _commitMoveToFolder(null, ids, LibraryNodeTree.defaultFolderLabel);
  }

  Future<void> _copyItemPath(LibraryItem item) async {
    try {
      await Clipboard.setData(
        ClipboardData(text: _service.absolutePathOf(item)),
      );
      if (mounted) {
        context.showAppMessage('已复制文件路径');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Library',
        '复制文件路径失败：${item.fileName}',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('复制路径失败：$error');
      }
    }
  }

  Future<void> _showItemMenu(LibraryItem item, Offset position) async {
    final ids = _selectedIds.contains(item.id) && _selectedIds.isNotEmpty
        ? _selectedIds.toList()
        : <String>[item.id];
    final action = await showLibraryItemContextMenu(
      context,
      globalPosition: position,
      hasFolder: _items.any(
        (candidate) => ids.contains(candidate.id) && candidate.folderId != null,
      ),
      allowDelete: true,
      canDelete: ids.every((id) => _references.countFor(id) == 0),
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case LibraryItemAction.open:
        await _openItem(item);
      case LibraryItemAction.reveal:
        await _revealItem(item);
      case LibraryItemAction.copyPath:
        await _copyItemPath(item);
      case LibraryItemAction.moveToFolder:
        await _moveItemsToFolder(ids);
      case LibraryItemAction.moveToDefaultFolder:
        await _moveItemsToDefaultFolder(ids);
      case LibraryItemAction.delete:
        await _deleteItems([
          for (final candidate in _items)
            if (ids.contains(candidate.id)) candidate,
        ]);
    }
  }

  // ---------------------------------------------------------------------------
  // 界面
  // ---------------------------------------------------------------------------

  List<LibraryNode> _currentNodes() {
    return LibraryNodeTree.build(
      folders: _folders,
      bucketAllCount: _bucketAllCount,
      defaultFolderCount: _defaultFolderCount,
      folderCounts: _folderCounts,
      typeLabel: _typeLabel,
    );
  }

  Future<void> _openFolderSheet(ColorScheme scheme) async {
    final nodes = _currentNodes();
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final height = MediaQuery.sizeOf(sheetContext).height * 0.72;
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            0,
            AppSpacing.md,
            AppSpacing.md,
          ),
          child: SizedBox(
            height: height,
            child: LayoutBuilder(
              builder: (context, constraints) => LibraryFolderRail(
                width: constraints.maxWidth,
                nodes: nodes,
                selectedNodeId: _selectedNodeId,
                onSelect: (node) {
                  Navigator.of(sheetContext).pop();
                  _selectNode(node);
                },
                onCreate: () {
                  Navigator.of(sheetContext).pop();
                  unawaited(_createFolder(_selectedFolder));
                },
                onEdit: (folder) {
                  Navigator.of(sheetContext).pop();
                  unawaited(_editFolder(folder));
                },
                onDelete: (folder) {
                  Navigator.of(sheetContext).pop();
                  unawaited(_deleteFolder(folder));
                },
                onDropItems: (folderId, ids) =>
                    unawaited(_dropItemsToFolder(folderId, ids)),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final metrics = PaneViewport.metricsOf(context);
    final compact = metrics.isCompact;
    final horizontal = metrics.pageHorizontalInset;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontal,
        compact ? AppSpacing.lg : AppSpacing.xxl,
        horizontal,
        compact ? AppSpacing.md : AppSpacing.xxl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(scheme, compact),
          const SizedBox(height: AppSpacing.md),
          Expanded(child: _buildContent(scheme, compact)),
        ],
      ),
    );
  }

  Widget _buildHeader(ColorScheme scheme, bool compact) {
    switch (_view) {
      case _LibraryView.overview:
        return PageHeader(
          title: '资料库',
          subtitle: compact
              ? '按类型查看；按日历看被日记引用的文件。'
              : '按类型总览查看；进入某一类型后再用文件夹整理；日记引用在「按日历看」里按日期汇总。',
          actions: _headerActions(scheme, includeCalendar: true),
        );
      case _LibraryView.bucket:
        final bucket = _bucket;
        return PageHeader(
          leading: _backButton(),
          title: bucket?.label ?? '资料库',
          subtitle: '按文件夹整理；搜索范围为本类型跨文件夹。',
          search: _buildSearchField(scheme, width: null),
          actions: _headerActions(scheme, includeCalendar: false),
        );
      case _LibraryView.calendar:
        return PageHeader(
          leading: _backButton(),
          title: '按日历看',
          subtitle: compact ? '日记里引用的文件按日期汇总。' : '日记里被引用的资料库文件，按引用日期汇总；跨类型，只读。',
        );
    }
  }

  Widget _backButton() {
    return IconButton(
      tooltip: '返回类型总览',
      visualDensity: VisualDensity.compact,
      onPressed: _openOverview,
      icon: const Icon(Icons.arrow_back_rounded, size: 20),
    );
  }

  Widget _buildContent(ColorScheme scheme, bool compact) {
    if (_view == _LibraryView.bucket) {
      return compact
          ? _buildBody(scheme)
          : Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LibraryFolderRail(
                  nodes: _currentNodes(),
                  selectedNodeId: _selectedNodeId,
                  onSelect: _selectNode,
                  onCreate: () => unawaited(_createFolder(_selectedFolder)),
                  onEdit: (folder) => unawaited(_editFolder(folder)),
                  onDelete: (folder) => unawaited(_deleteFolder(folder)),
                  onDropItems: (folderId, ids) =>
                      unawaited(_dropItemsToFolder(folderId, ids)),
                ),
                const SizedBox(width: AppSpacing.lg),
                VerticalDivider(
                  width: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.4),
                ),
                const SizedBox(width: AppSpacing.lg),
                Expanded(child: _buildBody(scheme)),
              ],
            );
    }
    if (_loading) {
      return const AppSkeletonList(rows: 8);
    }
    final error = _error;
    if (error != null) {
      return _buildErrorState(error);
    }
    if (_view == _LibraryView.calendar) {
      return LibraryCalendarView(
        items: _items,
        references: _references,
        onOpen: (item) => unawaited(_openItem(item)),
        onReveal: (item) => unawaited(_revealItem(item)),
      );
    }
    return LibraryTypeOverview(
      counts: _bucketCounts,
      recentByBucket: _recentByBucket,
      pathOf: _service.absolutePathOf,
      thumbnailOf: (item) =>
          _thumbnails.thumbnailFor(_service.absolutePathOf(item)),
      onOpenBucket: _openBucket,
    );
  }

  Widget _buildErrorState(String error) {
    return EmptyState(
      icon: Icons.folder_off_outlined,
      title: '资料库读取失败',
      message: error,
      action: FilledButton.icon(
        onPressed: () {
          setState(() => _loading = true);
          unawaited(_load());
        },
        icon: const Icon(Icons.refresh_rounded, size: 17),
        label: const Text('重试'),
      ),
    );
  }

  Widget _buildSearchField(ColorScheme scheme, {required double? width}) {
    return SizedBox(
      width: width,
      height: 34,
      child: TextField(
        controller: _searchController,
        onChanged: (value) => setState(() => _query = value),
        style: AppTextStyles.body(scheme),
        decoration: InputDecoration(
          hintText: '搜索文件名或备注',
          hintStyle: AppTextStyles.body(scheme)
              .copyWith(color: scheme.onSurfaceVariant.withValues(alpha: 0.6)),
          prefixIcon: const Icon(Icons.search_rounded, size: 17),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.sm,
          ),
          border: const OutlineInputBorder(),
        ),
      ),
    );
  }

  List<PageHeaderAction> _headerActions(
    ColorScheme scheme, {
    required bool includeCalendar,
  }) {
    final actionsDisabled = _importing;
    return <PageHeaderAction>[
      if (includeCalendar)
        PageHeaderAction(
          label: '按日历看',
          icon: const Icon(Icons.calendar_month_outlined, size: 17),
          onPressed: _openCalendar,
        ),
      PageHeaderAction(
        label: '文件类型规则',
        icon: const Icon(Icons.tune_rounded, size: 18),
        showLabel: false,
        onPressed: () =>
            unawaited(showLibraryTypeRulesDialog(context, service: _service)),
      ),
      PageHeaderAction(
        label: '截图',
        icon: _capturing
            ? AppLoadingIndicator(strokeWidth: 1.8, color: scheme.primary)
            : const Icon(Icons.photo_camera_outlined, size: 17),
        onPressed: _capturing || actionsDisabled
            ? null
            : () => unawaited(_takeScreenshot()),
      ),
      PageHeaderAction(
        label: '导入文件夹',
        icon: const Icon(Icons.folder_open_rounded, size: 17),
        onPressed: actionsDisabled ? null : () => unawaited(_importFolder()),
      ),
      PageHeaderAction(
        label: '导入文件',
        icon: _importing
            ? AppLoadingIndicator(strokeWidth: 1.8, color: scheme.primary)
            : const Icon(Icons.library_add_outlined, size: 17),
        primary: true,
        onPressed: actionsDisabled ? null : () => unawaited(_importFiles()),
      ),
    ];
  }

  Widget _buildBody(ColorScheme scheme) {
    if (_loading) {
      return const AppSkeletonList(rows: 8);
    }
    final error = _error;
    if (error != null) {
      return EmptyState(
        icon: Icons.folder_off_outlined,
        title: '资料库读取失败',
        message: error,
        action: FilledButton.icon(
          onPressed: () {
            setState(() => _loading = true);
            unawaited(_load());
          },
          icon: const Icon(Icons.refresh_rounded, size: 17),
          label: const Text('重试'),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildFolderBar(scheme),
        const SizedBox(height: AppSpacing.sm),
        if (_selectedIds.isNotEmpty)
          LibrarySelectionBar(
            selectedCount: _selectedIds.length,
            onMoveToFolder: () => unawaited(_moveItemsToFolder(_selectedIds)),
            onDelete: () => unawaited(
              _deleteItems([
                for (final item in _items)
                  if (_selectedIds.contains(item.id)) item,
              ]),
            ),
          ),
        Expanded(child: _buildList(scheme)),
      ],
    );
  }

  Widget _buildFolderBar(ColorScheme scheme) {
    final compact = PaneViewport.metricsOf(context).isCompact;
    return Row(
      children: [
        if (compact) ...[
          IconButton(
            tooltip: '选择文件夹',
            visualDensity: VisualDensity.compact,
            onPressed: () => unawaited(_openFolderSheet(scheme)),
            icon: const Icon(Icons.folder_outlined, size: 20),
          ),
          const SizedBox(width: AppSpacing.xs),
        ],
        Expanded(
          child: Text(
            _viewLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.bodyStrong(scheme)
                .copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        if (_selectionMode)
          if (compact)
            IconButton(
              tooltip: '取消选择',
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() {
                _selectionMode = false;
                _selectedIds = <String>{};
              }),
              icon: const Icon(Icons.close_rounded, size: 18),
            )
          else
            TextButton.icon(
              onPressed: () => setState(() {
                _selectionMode = false;
                _selectedIds = <String>{};
              }),
              icon: const Icon(Icons.close_rounded, size: 16),
              label: const Text('取消选择'),
            )
        else if (compact)
          IconButton(
            tooltip: '批量选择',
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _selectionMode = true),
            icon: const Icon(Icons.checklist_rounded, size: 18),
          )
        else
          TextButton.icon(
            onPressed: () => setState(() => _selectionMode = true),
            icon: const Icon(Icons.checklist_rounded, size: 16),
            label: const Text('批量选择'),
          ),
        const SizedBox(width: AppSpacing.xs),
        SegmentedButton<bool>(
          segments: const <ButtonSegment<bool>>[
            ButtonSegment<bool>(
              value: true,
              icon: Icon(Icons.grid_view_rounded, size: 16),
              tooltip: '网格视图',
            ),
            ButtonSegment<bool>(
              value: false,
              icon: Icon(Icons.view_list_rounded, size: 16),
              tooltip: '列表视图',
            ),
          ],
          selected: <bool>{_gridView},
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onSelectionChanged: (selection) =>
              unawaited(_setViewMode(selection.first)),
        ),
        if (!compact) ...[
          const SizedBox(width: AppSpacing.sm),
          Text(
            '共 ${_visibleItems.length} 个',
            style: AppTextStyles.small(scheme),
          ),
        ],
      ],
    );
  }

  Widget _buildList(ColorScheme scheme) {
    if (_items.isEmpty) {
      return _buildEmpty(
        icon: Icons.folder_open_outlined,
        title: '资料库里还没有文件',
        message: '把文件导入资料库，它们会按后缀自动归入四个分类。',
      );
    }
    final items = _visibleItems;
    if (items.isEmpty) {
      if (_query.trim().isNotEmpty) {
        return EmptyState(
          icon: Icons.search_off_rounded,
          title: '没有匹配的内容',
          message: '换个关键词再试试。',
          action: TextButton(
            onPressed: () {
              _searchController.clear();
              setState(() => _query = '');
            },
            child: const Text('清空搜索'),
          ),
        );
      }
      return _buildEmpty(
        icon: _emptyIcon,
        title: _emptyTitle,
        message: _emptyMessage,
      );
    }
    if (_gridView) {
      return LibraryGrid(
        items: items,
        pathOf: _service.absolutePathOf,
        selectedIds: _selectedIds,
        selectionMode: _selectionMode,
        thumbnailOf: (item) =>
            _thumbnails.thumbnailFor(_service.absolutePathOf(item)),
        onOpen: (item) => unawaited(_openItem(item)),
        onReveal: (item) => unawaited(_revealItem(item)),
        onDelete: (item) => unawaited(_deleteItems([item])),
        onContextMenu: (item, position) =>
            unawaited(_showItemMenu(item, position)),
        canDeleteOf: (item) => _references.countFor(item.id) == 0,
        onToggleSelection: _toggleSelection,
        onLongPressItem: _startSelectionWith,
        dragIdsOf: _dragIdsOf,
      );
    }
    return LibraryFileList(
      items: items,
      selectedIds: _selectedIds,
      selectionMode: _selectionMode,
      subtitleOf: _subtitleOf,
      onOpen: (item) => unawaited(_openItem(item)),
      onReveal: (item) => unawaited(_revealItem(item)),
      onDelete: (item) => unawaited(_deleteItems([item])),
      onContextMenu: (item, position) =>
          unawaited(_showItemMenu(item, position)),
      canDeleteOf: (item) => _references.countFor(item.id) == 0,
      onToggleSelection: _toggleSelection,
      onLongPressItem: _startSelectionWith,
      dragIdsOf: _dragIdsOf,
    );
  }

  IconData get _emptyIcon => switch (_selection) {
    LibraryBucketAllSelection() => Icons.inbox_outlined,
    LibraryDefaultFolderSelection() => Icons.folder_special_outlined,
    LibraryFolderSelection() => Icons.folder_open_outlined,
  };

  String get _emptyTitle => switch (_selection) {
    LibraryBucketAllSelection() => '这个类型里还没有文件',
    LibraryDefaultFolderSelection() => '未分类里还没有文件',
    LibraryFolderSelection() => '这个文件夹里还没有文件',
  };

  String get _emptyMessage => switch (_selection) {
    LibraryBucketAllSelection() => '把文件导入资料库，或到「文件类型规则」里调整后缀归类。',
    LibraryDefaultFolderSelection() => '导入时没选文件夹的文件会先放在这里；也可以把文件夹里的文件移回来。',
    LibraryFolderSelection() => '把文件移进来，或在导入时选中这个文件夹。',
  };

  Widget _buildEmpty({
    required IconData icon,
    required String title,
    required String message,
  }) {
    return EmptyState(
      icon: icon,
      title: title,
      message: message,
      action: FilledButton.icon(
        onPressed: _importing ? null : () => unawaited(_importFiles()),
        icon: const Icon(Icons.library_add_outlined, size: 17),
        label: const Text('导入文件'),
      ),
    );
  }

  void _toggleSelection(LibraryItem item) {
    setState(() {
      if (_selectedIds.contains(item.id)) {
        _selectedIds.remove(item.id);
      } else {
        _selectedIds.add(item.id);
      }
    });
  }

  void _startSelectionWith(LibraryItem item) {
    setState(() {
      _selectionMode = true;
      _selectedIds = {..._selectedIds, item.id};
    });
  }
}
