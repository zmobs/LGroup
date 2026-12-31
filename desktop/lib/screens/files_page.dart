import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/unsaved_changes_guard.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/services/file_open_registry.dart';
import 'package:lgroup_app_kit/services/project_file_service.dart';
import 'package:lgroup_app_kit/services/shell_service.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';
import 'package:lgroup_app_kit/widgets/file_editor_session.dart';
import 'package:lgroup_app_kit/widgets/file_viewer_panel.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/project_file_tree.dart';

enum _UnsavedAction { save, discard, cancel }

/// 通用文件浏览器：打开任意文件夹，按 [FileOpenRegistry] 把文件交给对应查看器。
///
/// 只读浏览，不做新建/重命名/删除。页面归属个人数据组，随整组统一受保险箱门禁
/// 保护（进入前主壳已校验），因此不再单独屏蔽数据目录，解锁后可以直接浏览。
class FilesPage extends StatefulWidget {
  const FilesPage({
    super.key,
    this.isActive = true,
    this.config,
    this.onOpenWithPlugin,
  });

  /// 页面是否处于前台；未激活前不做磁盘 IO。`IndexedStack` 会同时挂载所有页面。
  final bool isActive;

  /// 配置实例；测试注入临时目录，生产传 null 走 [AppConfig.instance]。
  final AppConfig? config;

  /// 交给已安装插件打开；插件打开方式由 manifest.fileOpeners 注册。
  final Future<void> Function(PluginFileOpenOpener opener, String path)?
  onOpenWithPlugin;

  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> implements FileOpenHost {
  static const ShellService _shell = ShellService();

  String? _rootPath;
  final Map<String, List<ProjectFileItem>> _children =
      <String, List<ProjectFileItem>>{};
  final Set<String> _expanded = <String>{};
  final Set<String> _loadingDirectories = <String>{};
  final Set<String> _failedDirectories = <String>{};
  bool _treeLoading = false;
  String? _treeError;

  String? _selectedPath;
  FileEditorSession? _session;

  bool _started = false;
  VoidCallback? _unregisterGuard;

  AppConfig get _config => widget.config ?? AppConfig.instance;

  @override
  void initState() {
    super.initState();
    _unregisterGuard = UnsavedChangesGuard.register(_flushUnsaved);
    _startIfActive();
  }

  @override
  void didUpdateWidget(FilesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _startIfActive();
    }
  }

  @override
  void dispose() {
    _unregisterGuard?.call();
    _unregisterGuard = null;
    _session?.dispose();
    _session = null;
    super.dispose();
  }

  void _startIfActive() {
    if (_started || !widget.isActive) {
      return;
    }
    _started = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_restoreRoot());
      }
    });
  }

  Future<void> _restoreRoot() async {
    String? saved;
    try {
      saved = await _config.readFilesPageDirectory();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Files',
        '读取上次打开的文件夹失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (!mounted || saved == null || saved.trim().isEmpty) {
      return;
    }
    if (!Directory(saved).existsSync()) {
      return;
    }
    await _openRoot(saved, persist: false);
  }

  // ---------------------------------------------------------------------------
  // 目录加载

  Future<void> _openRoot(String path, {bool persist = true}) async {
    final normalized = p.normalize(p.absolute(path));
    if (!await _confirmUnsaved()) {
      return;
    }
    if (!mounted) {
      return;
    }

    setState(() {
      _retireSession();
      _selectedPath = null;
      _rootPath = normalized;
      _children.clear();
      _expanded.clear();
      _loadingDirectories.clear();
      _failedDirectories.clear();
      _treeError = null;
      _treeLoading = true;
    });

    if (persist) {
      unawaited(_persistRoot(normalized));
    }
    await _loadDirectory(normalized, isRoot: true);
  }

  Future<void> _persistRoot(String path) async {
    try {
      await _config.writeFilesPageDirectory(path);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Files',
        '记住文件夹失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _loadDirectory(String path, {bool isRoot = false}) async {
    if (_loadingDirectories.contains(path)) {
      return;
    }
    if (!isRoot && _children.containsKey(path)) {
      return;
    }
    setState(() {
      _loadingDirectories.add(path);
      _failedDirectories.remove(path);
      if (isRoot) {
        _treeLoading = true;
        _treeError = null;
      }
    });

    try {
      final items = await ProjectFileService.listDirectory(path);
      if (!mounted) {
        return;
      }
      setState(() {
        _children[path] = items.toList(growable: false);
        _loadingDirectories.remove(path);
        if (isRoot) {
          _treeLoading = false;
        }
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Files',
        '读取目录失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingDirectories.remove(path);
        _failedDirectories.add(path);
        if (isRoot) {
          _treeLoading = false;
          _treeError = '$error';
        }
      });
      if (!isRoot) {
        _showError('$error');
      }
    }
  }

  void _toggleDirectory(ProjectFileItem item) {
    if (_expanded.contains(item.path)) {
      setState(() => _expanded.remove(item.path));
      return;
    }
    setState(() => _expanded.add(item.path));
    unawaited(_loadDirectory(item.path));
  }

  Future<void> _reloadTree() async {
    final root = _rootPath;
    if (root == null) {
      return;
    }
    setState(() {
      _children.clear();
      _expanded.clear();
      _failedDirectories.clear();
      _loadingDirectories.clear();
      _treeError = null;
      _treeLoading = true;
    });
    await _loadDirectory(root, isRoot: true);
  }

  Future<void> _goUp() async {
    final root = _rootPath;
    if (root == null) {
      return;
    }
    final parent = Directory(root).parent.path;
    if (p.equals(parent, root)) {
      return;
    }
    await _openRoot(parent);
  }

  // ---------------------------------------------------------------------------
  // 打开文件

  Future<void> _pickFolder() async {
    String? picked;
    try {
      picked = await FilePicker.platform.getDirectoryPath(dialogTitle: '打开文件夹');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Files',
        '打开文件夹选择器失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('打开文件夹选择器失败：$error');
      }
      return;
    }
    if (picked == null || picked.trim().isEmpty || !mounted) {
      return;
    }
    await _openRoot(picked);
  }

  Future<void> _pickFile() async {
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(dialogTitle: '打开文件');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Files',
        '打开文件选择器失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('打开文件选择器失败：$error');
      }
      return;
    }
    final path = result?.files.single.path;
    if (path == null || path.trim().isEmpty || !mounted) {
      return;
    }
    await _openPath(path);
  }

  Future<void> _openItem(ProjectFileItem item) async {
    if (item.isDirectory) {
      _toggleDirectory(item);
      return;
    }
    await _openPath(item.path);
  }

  Future<void> _openPath(String path) async {
    final normalized = p.normalize(p.absolute(path));
    if (!File(normalized).existsSync()) {
      _showError('文件不存在或已被移动：$normalized');
      return;
    }

    final handlers = FileOpenRegistry.handlersForPath(normalized);
    final primary = handlers.first;
    if (primary.origin == FileOpenOrigin.builtIn || handlers.length == 1) {
      await primary.open(FileOpenInvocation(path: normalized, host: this));
      return;
    }
    if (!mounted) {
      return;
    }
    final choice = await _chooseOpenHandler(handlers);
    if (!mounted || choice == null) {
      return;
    }
    await choice.open(FileOpenInvocation(path: normalized, host: this));
  }

  /// 展示该文件可用的打开实现器，让用户选择非默认方式。
  Future<FileOpenHandler?> _chooseOpenHandler(List<FileOpenHandler> handlers) {
    return showDialog<FileOpenHandler>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('选择打开方式'),
        children: [
          for (final handler in handlers)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogContext).pop(handler),
              child: Row(
                children: [
                  Icon(switch (handler.origin) {
                    FileOpenOrigin.builtIn => Icons.description_outlined,
                    FileOpenOrigin.plugin => Icons.extension_outlined,
                    FileOpenOrigin.system => Icons.launch_outlined,
                  }, size: 18),
                  const SizedBox(width: 8),
                  Expanded(child: Text(handler.label)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Future<void> previewInPage(String path) => _previewInPage(path);

  @override
  Future<void> openSystem(String path) => _openSystem(path);

  @override
  Future<void> openWithPlugin(PluginFileOpenOpener opener, String path) =>
      _invokePluginOpener(opener, path);

  Future<void> _openSystem(String path) async {
    try {
      await _shell.openPath(path);
    } on ShellException catch (error) {
      AppLogger.instance.warn('Files', '系统打开失败：$path', error: error);
      if (mounted) {
        _showError(error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Files',
        '系统打开失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('无法打开：$error');
      }
    }
  }

  Future<void> _previewInPage(String path) async {
    if (_selectedPath == path && _session != null) {
      return;
    }
    if (!await _confirmUnsaved()) {
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _retireSession();
      _selectedPath = path;
      _session = FileEditorSession(path);
    });
  }

  Future<void> _closePreview() async {
    if (!await _confirmUnsaved()) {
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _retireSession();
      _selectedPath = null;
    });
  }

  Future<void> _openAsText(String path) async {
    ProjectFileService.acceptTextFile(path);
    await _previewInPage(path);
  }

  void _retireSession() {
    final session = _session;
    _session = null;
    if (session == null) {
      return;
    }
    // 正在渲染的面板会先解绑监听；下一帧再释放，避免访问已释放的会话。
    WidgetsBinding.instance.addPostFrameCallback((_) => session.dispose());
  }

  // ---------------------------------------------------------------------------
  // 未保存保护

  Future<bool> _confirmUnsaved() async {
    final session = _session;
    if (session == null || !session.isDirty) {
      return true;
    }
    final action = await showDialog<_UnsavedAction>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('有未保存的修改'),
          content: Text('${p.basename(session.path)} 的修改尚未保存，是否先保存？'),
          actions: [
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_UnsavedAction.cancel),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_UnsavedAction.discard),
              child: const Text('放弃修改'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_UnsavedAction.save),
              child: const Text('保存并继续'),
            ),
          ],
        );
      },
    );
    if (!mounted) {
      return false;
    }
    if (_session != session) {
      return false;
    }
    switch (action) {
      case _UnsavedAction.save:
        final saved = await session.save();
        if (!saved && mounted) {
          _showError('保存失败：${session.lastError ?? '未知错误'}');
        }
        return saved;
      case _UnsavedAction.discard:
        return true;
      case _UnsavedAction.cancel:
      case null:
        return false;
    }
  }

  Future<bool> _flushUnsaved() async {
    final session = _session;
    if (session == null || !session.isDirty) {
      return true;
    }
    final saved = await session.save();
    if (!saved) {
      AppLogger.instance.error(
        'Files',
        '退出前保存失败：${session.path}',
        error: session.lastError,
      );
    }
    return saved;
  }

  // ---------------------------------------------------------------------------
  // 右键菜单

  Future<void> _showItemMenu(
    BuildContext context,
    Offset position,
    ProjectFileItem item,
  ) async {
    final overlay = Overlay.of(context).context.findRenderObject();
    if (overlay is! RenderBox) {
      return;
    }
    final isDirectory = item.isDirectory;
    final kind = FileOpenRegistry.kindForPath(item.path);
    final openers = isDirectory
        ? const <PluginFileOpenOpener>[]
        : FileOpenRegistry.openersForPath(item.path);
    final items = <PopupMenuEntry<String>>[
      PopupMenuItem<String>(
        value: 'open',
        child: Row(
          children: [
            const Icon(Icons.open_in_new_rounded, size: 16),
            const SizedBox(width: 8),
            Text(isDirectory ? '在资源管理器中打开' : '打开'),
          ],
        ),
      ),
      if (!isDirectory) ...[
        for (final opener in openers)
          PopupMenuItem<String>(
            value: 'opener:${opener.pluginId}:${opener.id}',
            child: Row(
              children: [
                const Icon(Icons.extension_outlined, size: 16),
                const SizedBox(width: 8),
                Text(opener.displayLabel),
              ],
            ),
          ),
        const PopupMenuItem<String>(
          value: 'system',
          child: Row(
            children: [
              Icon(Icons.launch_outlined, size: 16),
              SizedBox(width: 8),
              Text('用默认程序打开'),
            ],
          ),
        ),
        if (kind != FileOpenKind.text)
          const PopupMenuItem<String>(
            value: 'as-text',
            child: Row(
              children: [
                Icon(Icons.description_outlined, size: 16),
                SizedBox(width: 8),
                Text('以文本方式打开'),
              ],
            ),
          ),
      ],
      const PopupMenuItem<String>(
        value: 'copy',
        child: Row(
          children: [
            Icon(Icons.content_copy_rounded, size: 16),
            SizedBox(width: 8),
            Text('复制路径'),
          ],
        ),
      ),
      if (!isDirectory)
        const PopupMenuItem<String>(
          value: 'reveal',
          child: Row(
            children: [
              Icon(Icons.folder_open_outlined, size: 16),
              SizedBox(width: 8),
              Text('在资源管理器中显示'),
            ],
          ),
        ),
    ];

    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: items,
    );
    if (!mounted || action == null) {
      return;
    }
    if (action.startsWith('opener:')) {
      final opener = _openerById(action.substring('opener:'.length));
      if (opener != null) {
        await _invokePluginOpener(opener, item.path);
      }
      return;
    }
    switch (action) {
      case 'open':
        if (isDirectory) {
          await _reveal(item.path);
        } else {
          await _openPath(item.path);
        }
        break;
      case 'system':
        await _openSystem(item.path);
        break;
      case 'as-text':
        await _openAsText(item.path);
        break;
      case 'copy':
        await _copyPath(item.path);
        break;
      case 'reveal':
        await _reveal(item.path);
        break;
    }
  }

  PluginFileOpenOpener? _openerById(String key) {
    for (final opener in FileOpenRegistry.pluginOpeners) {
      if ('${opener.pluginId}:${opener.id}' == key) {
        return opener;
      }
    }
    return null;
  }

  Future<void> _invokePluginOpener(
    PluginFileOpenOpener opener,
    String path,
  ) async {
    final handler = widget.onOpenWithPlugin;
    if (handler == null) {
      _showError('当前环境无法调用插件「${opener.pluginName}」');
      return;
    }
    try {
      await handler(opener, path);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Files',
        '交给插件打开失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('无法用「${opener.displayLabel}」打开：$error');
      }
    }
  }

  Future<void> _copyPath(String path) async {
    await Clipboard.setData(ClipboardData(text: path));
    if (mounted) {
      _showMessage('已复制路径');
    }
  }

  Future<void> _reveal(String path) async {
    try {
      if (Directory(path).existsSync()) {
        await _shell.openDirectory(path);
      } else {
        await _shell.revealFile(path);
      }
    } on ShellException catch (error) {
      AppLogger.instance.warn('Files', '打开资源管理器失败：$path', error: error);
      if (mounted) {
        _showError(error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Files',
        '打开资源管理器失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _showError('无法打开资源管理器：$error');
      }
    }
  }

  // ---------------------------------------------------------------------------
  // UI

  void _showMessage(String message) => context.showAppMessage(message);

  void _showError(String message) => context.showAppError(message);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final root = _rootPath;
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: '文件浏览',
            subtitle:
                '浏览本机文件夹：文本可直接编辑保存，图片可预览；'
                '其他格式交给已安装插件的打开方式，或交给系统默认程序。',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  onPressed: _showSupportedTypesDialog,
                  icon: const Icon(Icons.help_outline_rounded, size: 20),
                  tooltip: '阅读器与支持类型',
                ),
                IconButton(
                  onPressed: root == null || _treeLoading
                      ? null
                      : () => unawaited(_reloadTree()),
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                  tooltip: '刷新',
                ),
                IconButton(
                  onPressed: root == null
                      ? null
                      : () => unawaited(_reveal(root)),
                  icon: const Icon(Icons.folder_open_rounded, size: 20),
                  tooltip: '在资源管理器中打开当前文件夹',
                ),
                const SizedBox(width: AppSpacing.sm),
                OutlinedButton.icon(
                  onPressed: () => unawaited(_pickFile()),
                  icon: const Icon(Icons.description_outlined, size: 18),
                  label: const Text('打开文件'),
                ),
                const SizedBox(width: AppSpacing.sm),
                FilledButton.tonalIcon(
                  onPressed: () => unawaited(_pickFolder()),
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  label: const Text('打开文件夹'),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          if (root == null)
            Expanded(child: _buildEmptyState())
          else ...[
            _buildRootBar(root, scheme),
            const SizedBox(height: AppSpacing.md),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: 320, child: _buildSidebar(scheme)),
                  const SizedBox(width: AppSpacing.xl),
                  Expanded(child: _buildPreview(scheme)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return EmptyState(
      icon: Icons.folder_open_outlined,
      title: '还没有打开文件夹',
      message:
          '选择任意目录即可开始浏览。文本文件可以直接编辑保存，'
          '图片可以预览；其他格式交给已安装插件的打开方式，或交给系统默认程序。',
      action: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FilledButton.tonalIcon(
            onPressed: () => unawaited(_pickFolder()),
            icon: const Icon(Icons.folder_open_outlined, size: 18),
            label: const Text('打开文件夹'),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextButton.icon(
            onPressed: _showSupportedTypesDialog,
            icon: const Icon(Icons.rule_outlined, size: 16),
            label: const Text('查看阅读器支持类型'),
          ),
        ],
      ),
    );
  }

  /// 「文件浏览」支持类型表：每行一个内置阅读器，后缀可直接增删。
  ///
  /// 表格全部派生自 [FileOpenRegistry.readCapabilities]，不在页面里另维护一份
  /// 后缀表；交给系统默认程序打开的格式不进入这张表。
  Future<void> _showSupportedTypesDialog() async {
    final expandedCapabilities = <FileReadCapability>{};
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final scheme = Theme.of(context).colorScheme;
            final supports = FileOpenRegistry.readCapabilities();
            return AlertDialog(
              title: const Text('阅读器与支持类型'),
              content: SizedBox(
                width: 660,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '应用内置的阅读器各支持一组后缀，可直接增删；'
                        '交给系统默认程序打开的格式不在此列。',
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      _buildCapabilityTable(
                        supports,
                        expandedCapabilities,
                        dialogContext,
                        setDialogState,
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('关闭'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  static const int _collapsedExtensionLimit = 6;

  Widget _buildCapabilityTable(
    List<FileReadCapabilitySupport> supports,
    Set<FileReadCapability> expandedCapabilities,
    BuildContext dialogContext,
    StateSetter setDialogState,
  ) {
    final scheme = Theme.of(context).colorScheme;
    Widget header(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          fontWeight: FontWeight.w700,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    Widget cell(Widget child) => Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: child,
    );

    return Table(
      columnWidths: const {
        0: FlexColumnWidth(2.1),
        1: FixedColumnWidth(80),
        2: FlexColumnWidth(4.4),
      },
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      border: TableBorder(
        horizontalInside: BorderSide(
          color: scheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      children: [
        TableRow(children: [header('阅读器'), header('打开方式'), header('支持后缀')]),
        for (final support in supports)
          TableRow(
            children: [
              cell(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      support.label,
                      style: TextStyle(
                        fontSize: AppTextSizes.body,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      support.description,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                      ),
                    ),
                  ],
                ),
              ),
              cell(
                Text(
                  support.actionLabel,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              cell(
                _buildExtensionChips(
                  support,
                  expandedCapabilities,
                  dialogContext,
                  setDialogState,
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildExtensionChips(
    FileReadCapabilitySupport support,
    Set<FileReadCapability> expandedCapabilities,
    BuildContext dialogContext,
    StateSetter setDialogState,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final all = support.extensions;
    final isExpanded = expandedCapabilities.contains(support.capability);
    final collapsible = all.length > _collapsedExtensionLimit;
    final visible = isExpanded || !collapsible
        ? all
        : all.take(_collapsedExtensionLimit).toList(growable: false);
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final extension in visible)
          InputChip(
            label: Text(
              extension,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            onDeleted: () => unawaited(
              _removeCapabilityExtension(
                support.capability,
                extension,
                dialogContext,
                setDialogState,
              ),
            ),
            deleteIcon: const Icon(Icons.close_rounded, size: 14),
            deleteButtonTooltipMessage: '移除 .$extension',
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        if (collapsible)
          ActionChip(
            avatar: Icon(
              isExpanded
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
              size: 16,
            ),
            label: Text(isExpanded ? '收起' : '展开全部（共 ${all.length} 个）'),
            onPressed: () => setDialogState(() {
              if (isExpanded) {
                expandedCapabilities.remove(support.capability);
              } else {
                expandedCapabilities.add(support.capability);
              }
            }),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ActionChip(
          avatar: const Icon(Icons.add_rounded, size: 16),
          label: const Text('添加'),
          onPressed: () => unawaited(
            _addCapabilityExtension(
              support.capability,
              dialogContext,
              setDialogState,
            ),
          ),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ],
    );
  }

  Future<void> _addCapabilityExtension(
    FileReadCapability capability,
    BuildContext dialogContext,
    StateSetter setDialogState,
  ) async {
    final controller = TextEditingController();
    final input = await showDialog<String>(
      context: context,
      builder: (inputContext) => AlertDialog(
        title: Text('添加到${capability.label}'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '文件后缀',
            hintText: '例如 epub',
            prefixText: '.',
          ),
          onSubmitted: (value) => Navigator.of(inputContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(inputContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(inputContext).pop(controller.text),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || input == null || input.trim().isEmpty) {
      return;
    }
    final error = await FileOpenRegistry.addExtension(
      capability,
      input,
      config: widget.config,
    );
    if (!mounted) {
      return;
    }
    if (error != null) {
      _showError(error);
      return;
    }
    if (dialogContext.mounted) {
      setDialogState(() {});
    }
  }

  Future<void> _removeCapabilityExtension(
    FileReadCapability capability,
    String extension,
    BuildContext dialogContext,
    StateSetter setDialogState,
  ) async {
    await FileOpenRegistry.removeExtension(
      capability,
      extension,
      config: widget.config,
    );
    if (dialogContext.mounted) {
      setDialogState(() {});
    }
  }

  Widget _buildRootBar(String root, ColorScheme scheme) {
    final parent = Directory(root).parent.path;
    final canGoUp = !p.equals(parent, root);
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: canGoUp ? () => unawaited(_goUp()) : null,
            icon: const Icon(Icons.arrow_upward_rounded, size: 18),
            tooltip: '上一级',
            visualDensity: VisualDensity.compact,
          ),
          const SizedBox(width: 2),
          Icon(Icons.folder_rounded, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              root,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSidebar(ColorScheme scheme) {
    return Container(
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
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            child: Row(
              children: [
                Icon(
                  Icons.account_tree_outlined,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Text(
                  '目录',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const Spacer(),
                if (_loadingDirectories.isNotEmpty)
                  AppLoadingIndicator(
                    size: AppLoadingSize.xs,
                    strokeWidth: 1.6,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ProjectFileTree(
              rootPath: _rootPath!,
              children: _children,
              expanded: _expanded,
              loadingDirectories: _loadingDirectories,
              failedDirectories: _failedDirectories,
              selectedFile: _selectedPath,
              gitStatus: null,
              loading: _treeLoading,
              error: _treeError,
              emptyText: '这个文件夹是空的',
              onReload: () => unawaited(_reloadTree()),
              onToggleDirectory: _toggleDirectory,
              onOpenFile: (item) => unawaited(_openItem(item)),
              onShowFileMenu: (context, position, item) =>
                  unawaited(_showItemMenu(context, position, item)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreview(ColorScheme scheme) {
    final session = _session;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: session == null
          ? const EmptyState(
              compact: true,
              icon: Icons.description_outlined,
              title: '未选择文件',
              message:
                  '从左侧目录树选择文本或图片，'
                  '也可以直接拖入文件或点右上角「打开文件」。',
            )
          : FileViewerPanel(
              session: session,
              onClose: () => unawaited(_closePreview()),
            ),
    );
  }
}
