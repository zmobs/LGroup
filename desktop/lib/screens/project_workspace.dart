import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_shortcuts.dart';
import 'package:lgroup_app_kit/core/unsaved_changes_guard.dart';
import 'package:lgroup_app_kit/widgets/project_drop_overlay.dart';
import 'package:lgroup_app_kit/models/git_commit.dart';
import 'package:lgroup_app_kit/models/git_status.dart';
import 'package:lgroup_app_kit/models/project_capability.dart';
import 'package:lgroup_app_kit/models/project_record.dart';
import 'package:lgroup_app_kit/data/project_memory_store.dart';
import 'package:lgroup_app_kit/services/git_status_service.dart';
import 'package:lgroup_app_kit/services/memory/project_memory_deriver.dart';
import 'package:lgroup_app_kit/services/project_capability_service.dart';
import 'package:lgroup_app_kit/services/project_file_service.dart';
import 'package:lgroup_app_kit/services/projects/project_memory_sync.dart';
import 'package:lgroup_app_kit/services/shell_service.dart';
import 'package:lgroup_app_kit/widgets/project_changes_list.dart';
import 'package:lgroup_app_kit/widgets/project_editor_panel.dart';
import 'package:lgroup_app_kit/widgets/project_file_tree.dart';
import 'package:lgroup_app_kit/widgets/project_history_list.dart';
import 'package:lgroup_app_kit/widgets/project_capability_panel.dart';
import 'package:lgroup_app_kit/widgets/project_memory_panel.dart';
import 'package:lgroup_app_kit/widgets/project_workspace_dialogs.dart';
import 'package:lgroup_app_kit/widgets/project_workspace_header.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';

enum _UnsavedAction { save, discard, cancel }

enum _SidebarTab { files, changes, history }

enum _ChangeMenuAction { diff, openFile, history, copyPath }

enum _FileMenuAction { copyPath }

class ProjectWorkspace extends StatefulWidget {
  const ProjectWorkspace({
    super.key,
    required this.projectPath,
    required this.projectName,
    required this.onBack,
    this.gitStatusService,
    this.shellService,
    this.isActive = true,
    this.project,
    this.capabilityService,
    this.capabilities = ProjectCapabilities.empty,
    this.onProjectUpdated,
    this.memoryStore,
    this.memorySync,
    this.cloudProjectId,
    this.localMemoryId,
  });

  final String projectPath;
  final String projectName;
  final VoidCallback onBack;
  final GitStatusService? gitStatusService;
  final ShellService? shellService;

  /// 工程记录与能力服务。未注入能力服务时不显示能力入口。
  final ProjectRecord? project;
  final ProjectCapabilityService? capabilityService;
  final ProjectCapabilities capabilities;
  final ValueChanged<ProjectRecord>? onProjectUpdated;

  /// 工程记忆：本地存储 + 账号同步。未注入时不显示记忆入口。
  final ProjectMemoryStore? memoryStore;
  final ProjectMemorySync? memorySync;

  /// 云端工程 id（`pj_xxx`）；为空时退回 [localMemoryId] 只存本机。
  final String? cloudProjectId;
  final String? localMemoryId;

  /// 工作区是否处于可见的 Tab，重新可见时会刷新一次 Git 状态。
  final bool isActive;

  @override
  State<ProjectWorkspace> createState() => _ProjectWorkspaceState();
}

class _ProjectWorkspaceState extends State<ProjectWorkspace> {
  late final GitStatusService _gitStatus =
      widget.gitStatusService ?? GitStatusService();
  late final ShellService _shell = widget.shellService ?? const ShellService();
  final TextEditingController _controller = TextEditingController();
  final FocusNode _editorFocus = FocusNode();
  final Map<String, List<ProjectFileItem>> _children = {};
  final Set<String> _expanded = {};
  final Set<String> _loadingDirectories = {};
  final Set<String> _failedDirectories = {};

  String? _selectedFile;
  Uint8List? _imageBytes;
  String _savedContent = '';
  bool _fileLoading = false;
  bool _saving = false;
  String? _fileError;
  bool _treeLoading = true;
  String? _treeError;
  int _loadToken = 0;
  bool _dragging = false;

  late final VoidCallback _unregisterFlush;
  GitStatus? _git;
  int _gitToken = 0;
  _SidebarTab _sidebarTab = _SidebarTab.files;
  bool _showingCapabilities = false;
  bool _showingMemory = false;
  int _memoryCount = 0;
  List<GitCommit>? _commits;
  bool _historyLoading = false;
  String? _historyError;
  int _historyToken = 0;

  @override
  void initState() {
    super.initState();
    _unregisterFlush = UnsavedChangesGuard.register(_save);
    unawaited(_loadDirectory(widget.projectPath, isRoot: true));
    unawaited(_loadGitStatus());
    unawaited(_refreshMemory());
  }

  /// 规则派生工程记忆并同步一次；失败只记录日志，不影响工作区。
  Future<void> _refreshMemory() async {
    final store = widget.memoryStore;
    final projectId = widget.cloudProjectId ?? widget.localMemoryId;
    if (store == null || projectId == null) {
      return;
    }
    try {
      final derived = const ProjectMemoryDeriver().derive(
        capabilities: widget.capabilities,
        record: widget.project,
        platform: ProjectMemoryDeriver.currentPlatform(),
      );
      if (derived.isNotEmpty) {
        final deviceId = await store.deviceId();
        await store.replaceDerived(projectId, derived, deviceId: deviceId);
      }
      final localId = widget.localMemoryId;
      if (localId != null && localId != projectId) {
        await store.migrateLocal(localId, projectId);
      }
      final sync = widget.memorySync;
      if (sync != null && !projectId.startsWith('local_')) {
        await sync.sync(projectId);
      }
      final doc = await store.load(projectId);
      if (mounted) {
        setState(() => _memoryCount = doc.visible.length);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ProjectMemory',
        '刷新工程记忆失败：$projectId',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  void didUpdateWidget(ProjectWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 从其他 Tab 切回来时刷新一次状态，文件树保持不动。
    if (widget.isActive && !oldWidget.isActive) {
      unawaited(_loadGitStatus(force: true));
    }
    if (oldWidget.capabilities != widget.capabilities ||
        oldWidget.project?.path != widget.project?.path ||
        oldWidget.cloudProjectId != widget.cloudProjectId) {
      unawaited(_refreshMemory());
    }
  }

  Future<void> _loadGitStatus({bool force = false}) async {
    final token = ++_gitToken;
    final status = await _gitStatus.read(widget.projectPath, force: force);
    if (!mounted || token != _gitToken) {
      return;
    }
    setState(() => _git = status);
  }

  Future<void> _loadHistory({bool force = false}) async {
    if (_historyLoading && !force) {
      return;
    }

    final token = ++_historyToken;
    setState(() {
      _historyLoading = true;
      _historyError = null;
    });

    try {
      final history = await _gitStatus.readHistory(widget.projectPath);
      if (!mounted || token != _historyToken) {
        return;
      }
      setState(() {
        _commits = history?.commits ?? const [];
        _historyError = history == null ? '当前目录不是 Git 仓库，或未检测到 Git。' : null;
        _historyLoading = false;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '读取提交历史失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted || token != _historyToken) {
        return;
      }
      setState(() {
        _historyError = '读取提交历史失败：$error';
        _historyLoading = false;
      });
    }
  }

  void _selectSidebarTab(_SidebarTab tab) {
    if (_sidebarTab == tab) {
      return;
    }
    setState(() => _sidebarTab = tab);
    switch (tab) {
      case _SidebarTab.files:
        break;
      case _SidebarTab.changes:
        unawaited(_loadGitStatus(force: true));
        break;
      case _SidebarTab.history:
        if (_commits == null) {
          unawaited(_loadHistory());
        }
        break;
    }
  }

  void _refreshSidebar() {
    switch (_sidebarTab) {
      case _SidebarTab.files:
        unawaited(_reloadTree());
        break;
      case _SidebarTab.changes:
        unawaited(_loadGitStatus(force: true));
        break;
      case _SidebarTab.history:
        unawaited(_loadHistory(force: true));
        break;
    }
  }

  String _relativePath(String absolutePath) {
    final git = _git;
    if (git == null) {
      return '';
    }
    return p.relative(absolutePath, from: git.rootPath).replaceAll('\\', '/');
  }

  GitFileStatus? get _selectedGitFile {
    final path = _selectedFile;
    final git = _git;
    if (path == null || git == null) {
      return null;
    }
    return git.fileStatus(_relativePath(path));
  }

  @override
  void dispose() {
    _unregisterFlush();
    _controller.dispose();
    _editorFocus.dispose();
    super.dispose();
  }

  bool get _isImageSelected =>
      _selectedFile != null && ProjectFileService.isImageFile(_selectedFile!);

  bool get _isDirty =>
      _selectedFile != null &&
      !_isImageSelected &&
      !_fileLoading &&
      _fileError == null &&
      _controller.text != _savedContent;

  String get _rootPath => widget.projectPath;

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
        _children[path] = items;
        _loadingDirectories.remove(path);
        if (isRoot) {
          _treeLoading = false;
        }
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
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
        _showMessage('$error');
      }
    }
  }

  Future<void> _reloadTree() async {
    setState(() {
      _children.clear();
      _failedDirectories.clear();
      _loadingDirectories.clear();
      _treeLoading = true;
      _treeError = null;
    });
    await _loadDirectory(_rootPath, isRoot: true);
    unawaited(_loadGitStatus(force: true));
  }

  void _toggleDirectory(ProjectFileItem item) {
    if (_expanded.contains(item.path)) {
      setState(() => _expanded.remove(item.path));
      return;
    }
    setState(() => _expanded.add(item.path));
    unawaited(_loadDirectory(item.path));
  }

  Future<void> _openFile(ProjectFileItem item) async {
    if (_selectedFile == item.path) {
      return;
    }
    if (!item.isTextFile && !item.isImage) {
      final result = await promptOpenUnknownAsText(context, item.path);
      if (!mounted) {
        return;
      }
      // 用户确认后，promptOpenUnknownAsText 已把该文件记为可编辑文本，
      // 后续列表刷新或重新打开时 item.isTextFile 也会是 true。
      if (result != UnknownFileOpenResult.openAsText) {
        if (result == UnknownFileOpenResult.notText) {
          context.showAppMessage('该格式暂不支持打开：${item.name}');
        }
        return;
      }
    }
    if (!await _confirmUnsaved()) {
      return;
    }
    if (!mounted) {
      return;
    }

    final token = ++_loadToken;
    setState(() {
      _selectedFile = item.path;
      _fileLoading = true;
      _fileError = null;
      _imageBytes = null;
      _controller.text = '';
      _savedContent = '';
    });

    try {
      if (item.isImage) {
        final bytes = await ProjectFileService.readImageFile(item.path);
        if (!mounted || token != _loadToken) {
          return;
        }
        setState(() {
          _imageBytes = bytes;
          _fileLoading = false;
        });
        return;
      }

      final content = await ProjectFileService.readTextFile(item.path);
      if (!mounted || token != _loadToken) {
        return;
      }
      setState(() {
        _controller.text = content;
        _savedContent = content;
        _fileLoading = false;
      });
      _editorFocus.requestFocus();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '打开文件失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted || token != _loadToken) {
        return;
      }
      setState(() {
        _fileLoading = false;
        _fileError = '$error';
      });
    }
  }

  Future<void> _handleDrop(DropDoneDetails details) async {
    if (details.files.length != 1) {
      _showMessage('一次只能拖入一个文件');
      return;
    }

    final item = details.files.single;
    if (item is DropItemDirectory) {
      _showMessage('该文件无法打开：不支持文件夹');
      return;
    }
    if (item.path.isEmpty) {
      _showMessage('该文件无法打开：无法读取文件路径');
      return;
    }

    await _openFile(
      ProjectFileItem(
        path: item.path,
        name: p.basename(item.path),
        isDirectory: false,
      ),
    );
  }

  Future<void> _reloadFile() async {
    final path = _selectedFile;
    if (path == null) {
      return;
    }
    if (!await _confirmUnsaved()) {
      return;
    }
    if (!mounted) {
      return;
    }

    final token = ++_loadToken;
    final isImage = _isImageSelected;
    setState(() {
      _fileLoading = true;
      _fileError = null;
    });

    try {
      if (isImage) {
        final bytes = await ProjectFileService.readImageFile(path);
        if (!mounted || token != _loadToken) {
          return;
        }
        setState(() {
          _imageBytes = bytes;
          _fileLoading = false;
        });
        return;
      }

      final content = await ProjectFileService.readTextFile(path);
      if (!mounted || token != _loadToken) {
        return;
      }
      setState(() {
        _controller.text = content;
        _savedContent = content;
        _fileLoading = false;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '重新加载文件失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted || token != _loadToken) {
        return;
      }
      setState(() {
        _fileLoading = false;
        _fileError = '$error';
      });
    }
  }

  Future<void> _closeFile() async {
    if (!await _confirmUnsaved()) {
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _selectedFile = null;
      _imageBytes = null;
      _fileError = null;
      _fileLoading = false;
      _controller.text = '';
      _savedContent = '';
    });
  }

  Future<bool> _save() async {
    final path = _selectedFile;
    if (path == null || _fileError != null || _saving) {
      return false;
    }
    if (_isImageSelected) {
      return true;
    }

    final text = _controller.text;
    if (text == _savedContent) {
      return true;
    }

    setState(() => _saving = true);
    try {
      await ProjectFileService.writeTextFile(path, text);
      if (!mounted) {
        return true;
      }
      setState(() {
        _savedContent = text;
        _saving = false;
      });
      _showMessage('已保存 ${p.basename(path)}');
      unawaited(_loadGitStatus(force: true));
      return true;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '保存文件失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return false;
      }
      setState(() => _saving = false);
      _showError('$error');
      return false;
    }
  }

  Future<bool> _confirmUnsaved() async {
    if (!_isDirty) {
      return true;
    }

    final action = await showDialog<_UnsavedAction>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('有未保存的修改'),
          content: Text('${p.basename(_selectedFile!)} 的修改尚未保存，是否先保存？'),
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

    switch (action) {
      case _UnsavedAction.save:
        return _save();
      case _UnsavedAction.discard:
        return true;
      case _UnsavedAction.cancel:
      case null:
        return false;
    }
  }

  Future<void> _handleBack() async {
    if (!await _confirmUnsaved()) {
      return;
    }
    if (!mounted) {
      return;
    }
    widget.onBack();
  }

  Future<void> _openTerminal() async {
    try {
      await _shell.openTerminal(widget.projectPath);
    } on ShellException catch (error) {
      AppLogger.instance.error('Projects', '打开命令行失败', error: error);
      _showError(error.message);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '打开命令行失败：${widget.projectPath}',
        error: error,
        stackTrace: stackTrace,
      );
      _showError('无法打开命令行：$error');
    }
  }

  Future<void> _revealInExplorer() async {
    try {
      await _shell.openDirectory(widget.projectPath);
    } on ShellException catch (error) {
      AppLogger.instance.error('Projects', '打开资源管理器失败', error: error);
      _showError(error.message);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '打开资源管理器失败：${widget.projectPath}',
        error: error,
        stackTrace: stackTrace,
      );
      _showError('无法打开资源管理器：$error');
    }
  }

  void _showMessage(String message) => context.showAppMessage(message);

  /// 失败提示。走包装方法而不是直接用 context，避免跨 await 使用 BuildContext。
  void _showError(String message) => context.showAppError(message);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return saveShortcut(
      onSave: _save,
      child: Focus(
        autofocus: true,
        child: DropTarget(
          onDragEntered: (_) => setState(() => _dragging = true),
          onDragExited: (_) => setState(() => _dragging = false),
          onDragDone: (details) {
            setState(() => _dragging = false);
            unawaited(_handleDrop(details));
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              Padding(
                padding: AppSpacing.pagePadding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ProjectWorkspaceHeader(
                      projectName: widget.projectName,
                      projectPath: widget.projectPath,
                      gitStatus: _git,
                      refreshing: _treeLoading,
                      onBack: () => unawaited(_handleBack()),
                      onRevealInExplorer: () => unawaited(_revealInExplorer()),
                      onOpenTerminal: () => unawaited(_openTerminal()),
                      onRefresh: () => unawaited(_reloadTree()),
                      onToggleCapabilities: widget.capabilityService == null
                          ? null
                          : () => setState(() {
                              _showingCapabilities = !_showingCapabilities;
                              _showingMemory = false;
                            }),
                      showingCapabilities: _showingCapabilities,
                      hasCapabilities: widget.capabilities.isNotEmpty,
                      onToggleMemory: widget.memoryStore == null
                          ? null
                          : () => setState(() {
                              _showingMemory = !_showingMemory;
                              _showingCapabilities = false;
                            }),
                      showingMemory: _showingMemory,
                      memoryCount: _memoryCount,
                    ),
                    const SizedBox(height: 20),
                    Expanded(
                      child:
                          _showingMemory &&
                              widget.memoryStore != null &&
                              (widget.cloudProjectId ?? widget.localMemoryId) !=
                                  null
                          ? ProjectMemoryPanel(
                              key: ValueKey(
                                'memory-${widget.cloudProjectId ?? widget.localMemoryId}',
                              ),
                              projectId:
                                  widget.cloudProjectId ??
                                  widget.localMemoryId!,
                              localId: widget.localMemoryId,
                              store: widget.memoryStore!,
                              sync: widget.memorySync,
                              onChanged: () => unawaited(_refreshMemory()),
                            )
                          : _showingCapabilities &&
                                widget.project != null &&
                                widget.capabilityService != null
                          ? ProjectCapabilityPanel(
                              key: ValueKey(widget.project!.path),
                              project: widget.project!,
                              capabilities: widget.capabilities,
                              service: widget.capabilityService!,
                              onProjectUpdated: (updated) =>
                                  widget.onProjectUpdated?.call(updated),
                              shellService: widget.shellService,
                              active: widget.isActive,
                            )
                          : Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(
                                  width: 320,
                                  child: _buildSidebar(scheme),
                                ),
                                const SizedBox(width: 20),
                                Expanded(
                                  child: ProjectEditorPanel(
                                    selectedFile: _selectedFile,
                                    isImage: _isImageSelected,
                                    selectedGitFile: _selectedGitFile,
                                    isDirty: _isDirty,
                                    saving: _saving,
                                    fileLoading: _fileLoading,
                                    fileError: _fileError,
                                    imageBytes: _imageBytes,
                                    controller: _controller,
                                    focusNode: _editorFocus,
                                    onOpenHistory: () => unawaited(
                                      _openFileHistory(_selectedFile!),
                                    ),
                                    onReload: () => unawaited(_reloadFile()),
                                    onClose: () => unawaited(_closeFile()),
                                    onSave: () => unawaited(_save()),
                                    onRefreshTree: () =>
                                        unawaited(_reloadTree()),
                                    onTextChanged: () => setState(() {}),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
              if (_dragging) const ProjectDropOverlay(),
            ],
          ),
        ),
      ),
    );
  }

  bool get _sidebarRefreshing => switch (_sidebarTab) {
    _SidebarTab.files => _treeLoading,
    _SidebarTab.changes => false,
    _SidebarTab.history => _historyLoading,
  };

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
            padding: const EdgeInsets.fromLTRB(6, 6, 4, 0),
            child: Row(
              children: [
                for (final tab in _SidebarTab.values)
                  Expanded(child: _buildSidebarTabButton(scheme, tab)),
                IconButton(
                  onPressed: _sidebarRefreshing ? null : _refreshSidebar,
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  tooltip: '刷新',
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: switch (_sidebarTab) {
              _SidebarTab.files => ProjectFileTree(
                rootPath: _rootPath,
                children: _children,
                expanded: _expanded,
                loadingDirectories: _loadingDirectories,
                failedDirectories: _failedDirectories,
                selectedFile: _selectedFile,
                gitStatus: _git,
                loading: _treeLoading,
                error: _treeError,
                relativePath: _relativePath,
                onReload: () => unawaited(_reloadTree()),
                onToggleDirectory: _toggleDirectory,
                onOpenFile: (item) => unawaited(_openFile(item)),
                onShowFileMenu: (context, position, item) =>
                    unawaited(_showFileMenu(context, position, item)),
              ),
              _SidebarTab.changes => ProjectChangesList(
                gitStatus: _git,
                onOpenDiff: (file, mode) =>
                    unawaited(_openChangeDiff(file, mode)),
                onShowMenu: (context, position, file, mode) =>
                    unawaited(_showChangeMenu(context, position, file, mode)),
              ),
              _SidebarTab.history => ProjectHistoryList(
                loading: _historyLoading,
                error: _historyError,
                commits: _commits,
                onReload: () => unawaited(_loadHistory(force: true)),
                onOpenCommit: (commit) => unawaited(_showCommitDetail(commit)),
              ),
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSidebarTabButton(ColorScheme scheme, _SidebarTab tab) {
    final selected = _sidebarTab == tab;
    final label = switch (tab) {
      _SidebarTab.files => '文件',
      _SidebarTab.changes => '更改',
      _SidebarTab.history => '历史',
    };
    final count = tab == _SidebarTab.changes ? _git?.changedCount : null;

    return InkWell(
      onTap: () => _selectSidebarTab(tab),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? scheme.primary : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ),
            if (count != null && count > 0) ...[
              const SizedBox(width: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: scheme.tertiary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    fontWeight: FontWeight.w700,
                    color: scheme.tertiary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _openChangeDiff(
    GitFileStatus file,
    ProjectChangeDiffMode mode,
  ) async {
    final git = _git;
    if (git == null) {
      return;
    }
    final absolutePath = p.join(git.rootPath, file.path);

    if (mode == ProjectChangeDiffMode.untracked) {
      await showDialog<void>(
        context: context,
        builder: (_) => DiffDialog(
          title: p.posix.basename(file.path),
          subtitle: '未跟踪的新文件',
          diff: _buildUntrackedDiff(file.path, absolutePath),
        ),
      );
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (_) => DiffDialog(
        title: p.posix.basename(file.path),
        subtitle: mode == ProjectChangeDiffMode.staged ? '已暂存差异' : '未暂存差异',
        diff: _gitStatus.readWorkingDiff(
          widget.projectPath,
          absolutePath,
          staged: mode == ProjectChangeDiffMode.staged,
        ),
      ),
    );
  }

  Future<String> _buildUntrackedDiff(
    String relativePath,
    String absolutePath,
  ) async {
    if (!ProjectFileService.isTextFile(absolutePath)) {
      return '二进制文件，无法预览差异。';
    }

    try {
      final content = await ProjectFileService.readTextFile(absolutePath);
      final lines = content.split('\n');
      final buffer = StringBuffer()
        ..writeln('diff --git a/$relativePath b/$relativePath')
        ..writeln('new file mode 100644')
        ..writeln('--- /dev/null')
        ..writeln('+++ b/$relativePath')
        ..writeln('@@ -0,0 +1,${lines.length} @@');
      for (final line in lines) {
        buffer.writeln('+$line');
      }
      return buffer.toString();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Projects',
        '生成文件差异文本失败',
        error: error,
        stackTrace: stackTrace,
      );
      return '无法读取文件：$error';
    }
  }

  Future<T?> _showContextMenu<T>({
    required BuildContext context,
    required Offset globalPosition,
    required List<PopupMenuEntry<T>> items,
  }) {
    final overlay = Overlay.of(context).context.findRenderObject();
    if (overlay is! RenderBox) {
      return Future<T?>.value();
    }
    return showMenu<T>(
      context: context,
      position: RelativeRect.fromRect(
        globalPosition & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: items,
    );
  }

  Future<void> _showChangeMenu(
    BuildContext context,
    Offset globalPosition,
    GitFileStatus file,
    ProjectChangeDiffMode mode,
  ) async {
    final action = await _showContextMenu<_ChangeMenuAction>(
      context: context,
      globalPosition: globalPosition,
      items: const [
        PopupMenuItem(
          value: _ChangeMenuAction.diff,
          child: WorkspaceMenuItem(
            icon: Icons.difference_outlined,
            label: '查看差异',
          ),
        ),
        PopupMenuItem(
          value: _ChangeMenuAction.openFile,
          child: WorkspaceMenuItem(
            icon: Icons.description_outlined,
            label: '在编辑器中打开',
          ),
        ),
        PopupMenuItem(
          value: _ChangeMenuAction.history,
          child: WorkspaceMenuItem(
            icon: Icons.history_rounded,
            label: '查看文件历史',
          ),
        ),
        PopupMenuItem(
          value: _ChangeMenuAction.copyPath,
          child: WorkspaceMenuItem(
            icon: Icons.content_copy_rounded,
            label: '复制路径',
          ),
        ),
      ],
    );

    switch (action) {
      case _ChangeMenuAction.diff:
        await _openChangeDiff(file, mode);
        break;
      case _ChangeMenuAction.openFile:
        await _openGitFile(file);
        break;
      case _ChangeMenuAction.history:
        await _openFileHistory(file.path);
        break;
      case _ChangeMenuAction.copyPath:
        final git = _git;
        await _copyPath(
          git == null ? file.path : p.join(git.rootPath, file.path),
        );
        break;
      case null:
        break;
    }
  }

  Future<void> _showFileMenu(
    BuildContext context,
    Offset globalPosition,
    ProjectFileItem item,
  ) async {
    final action = await _showContextMenu<_FileMenuAction>(
      context: context,
      globalPosition: globalPosition,
      items: const [
        PopupMenuItem(
          value: _FileMenuAction.copyPath,
          child: WorkspaceMenuItem(
            icon: Icons.content_copy_rounded,
            label: '复制路径',
          ),
        ),
      ],
    );

    if (action == _FileMenuAction.copyPath) {
      await _copyPath(item.path);
    }
  }

  Future<void> _copyPath(String path) async {
    try {
      await Clipboard.setData(ClipboardData(text: path));
      _showMessage('已复制路径：$path');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '复制路径失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      _showError('复制路径失败：$error');
    }
  }

  Future<void> _openFileHistory(String filePath) async {
    final git = _git;
    if (git == null) {
      _showMessage('当前目录不是 Git 仓库。');
      return;
    }

    final absolutePath = p.isAbsolute(filePath)
        ? filePath
        : p.join(git.rootPath, filePath);
    await showDialog<void>(
      context: context,
      builder: (_) => FileHistoryDialog(
        service: _gitStatus,
        projectPath: widget.projectPath,
        filePath: absolutePath,
        fileName: p.basename(absolutePath),
      ),
    );
  }

  Future<void> _openGitFile(GitFileStatus file) async {
    final git = _git;
    if (git == null) {
      return;
    }
    if (file.path.endsWith('/')) {
      _showMessage('这是未跟踪的目录，请到「文件」标签页中展开查看。');
      return;
    }
    if (file.state == GitFileState.deleted) {
      _showMessage('${file.path} 已删除，无法打开。');
      return;
    }

    final absolutePath = p.join(git.rootPath, file.path);
    await _openFile(
      ProjectFileItem(
        path: absolutePath,
        name: p.basename(absolutePath),
        isDirectory: false,
      ),
    );
  }

  Future<void> _showCommitDetail(GitCommit commit) async {
    await showDialog<void>(
      context: context,
      builder: (_) => CommitDetailDialog(
        service: _gitStatus,
        projectPath: widget.projectPath,
        commit: commit,
      ),
    );
  }
}
