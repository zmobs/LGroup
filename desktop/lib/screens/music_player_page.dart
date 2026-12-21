import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'package:dobuilder_app_kit/core/app_confirm.dart';
import 'package:dobuilder_app_kit/core/app_feedback.dart';
import 'package:dobuilder_app_kit/core/app_logger.dart';
import 'package:dobuilder_app_kit/core/design_tokens.dart';
import 'package:dobuilder_app_kit/models/music_playlist.dart';
import 'package:dobuilder_app_kit/models/music_track.dart';
import 'package:dobuilder_app_kit/services/lyrics_parser.dart';
import 'package:dobuilder_app_kit/services/music_library_service.dart';
import 'package:dobuilder_app_kit/services/music_player_service.dart';
import 'package:dobuilder_app_kit/widgets/empty_state.dart';

import 'music_name_dialog.dart';
import 'music_track_picker_dialog.dart';

/// 音乐播放器内置分区页：左侧分组筛选，右侧曲目列表，底部迷你播放条。
///
/// 曲库数据独立存放在 `<数据目录>/music_data`，音频文件与 music.db 同目录。
/// 音频文件可以直接拖进本页，交给全局拖放路由加进曲库。
class MusicPlayerPage extends StatefulWidget {
  const MusicPlayerPage({
    super.key,
    required this.dataDirectory,
    this.isActive = true,
  });

  final Directory dataDirectory;

  /// 页面是否处于前台。`IndexedStack` 会同时挂载所有页面，只有首次激活时才
  /// 初始化播放内核并加载曲库，避免启动时做无关的媒体初始化。
  final bool isActive;

  @override
  State<MusicPlayerPage> createState() => _MusicPlayerPageState();
}

class _MusicPlayerPageState extends State<MusicPlayerPage> {
  static const String _allGroupId = '__all__';
  static const String _ungroupedGroupId = '__ungrouped__';
  static const String _createGroupAction = '__create_group__';

  /// 曲目行用固定行高，定位到播放中可以按索引直接算出滚动像素。
  static const double _trackRowExtent = 64;

  late final MusicLibraryService _library = MusicLibraryService.sharedFor(
    widget.dataDirectory,
  );
  final MusicPlayerService _playerService = MusicPlayerService.instance;
  final ScrollController _trackScroll = ScrollController();

  List<MusicTrack> _tracks = const [];
  List<MusicTrack> _ungroupedTracks = const [];
  List<MusicTrack> _visibleTracks = const [];
  List<MusicPlaylist> _playlists = const [];
  Map<String, MusicPlaylist> _playlistsById = const {};
  Map<String, Set<String>> _trackPlaylistIds = const {};
  String _selectedGroupId = _allGroupId;

  /// 刚被「定位到正在播放」选中的曲目，短暂高亮一下让用户能一眼找到。
  String? _highlightedTrackId;
  Timer? _highlightTimer;

  bool _loading = true;
  bool _scanning = false;
  bool _dragging = false;
  bool _showLyrics = false;
  List<LyricLine>? _lyrics;
  bool _lyricsLoading = false;
  String? _lyricsTrackId;

  /// 是否已经完成首次激活（播放内核 + 曲库只初始化一次）。
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _library.addListener(_reload);
    _playerService.addListener(_handlePlayerChanged);
    if (widget.isActive) {
      _start();
    }
  }

  @override
  void didUpdateWidget(MusicPlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !_started) {
      _start();
    }
  }

  void _start() {
    if (_started) {
      return;
    }
    _started = true;
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _library.removeListener(_reload);
    _playerService.removeListener(_handlePlayerChanged);
    _highlightTimer?.cancel();
    _trackScroll.dispose();
    super.dispose();
  }

  /// 当前播放曲目变化时重新加载对应歌词。
  void _handlePlayerChanged() {
    if (!_started) {
      return;
    }
    final track = _playerService.currentTrack;
    final trackId = track?.id;
    if (trackId == _lyricsTrackId) {
      return;
    }
    setState(() {
      _lyricsTrackId = trackId;
      _lyrics = null;
      _lyricsLoading = track != null;
      if (track == null) {
        _showLyrics = false;
      }
    });
    unawaited(_loadLyrics(track));
  }

  Future<void> _loadLyrics(MusicTrack? track) async {
    if (track == null) {
      return;
    }
    final lyrics = await loadLyricsForTrack(track);
    // 加载期间曲目又切换了，丢弃过期结果。
    if (!mounted || _lyricsTrackId != track.id) {
      return;
    }
    setState(() {
      _lyrics = lyrics;
      _lyricsLoading = false;
    });
  }

  MusicPlaylist? _currentPlaylist() {
    for (final playlist in _playlists) {
      if (playlist.id == _selectedGroupId) {
        return playlist;
      }
    }
    return null;
  }

  String get _currentGroupName {
    if (_selectedGroupId == _ungroupedGroupId) {
      return '未分组';
    }
    return _currentPlaylist()?.name ?? '全部音乐';
  }

  Set<String> get _existingGroupNames => {
    for (final playlist in _playlists) playlist.name.toLowerCase(),
  };

  Future<void> _bootstrap() async {
    try {
      await _playerService.initialize(_library.database);
    } catch (error, stackTrace) {
      // 播放内核起不来（例如缺 libmpv）不应该连带曲库也用不了，
      // 曲目浏览和分组维护都还可以正常工作。
      AppLogger.instance.error(
        'Music',
        '播放内核初始化失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    try {
      await _reload();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Music',
        '曲库加载失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  /// 曲库、分组被别处更新后刷新数据：全部曲目、分组、曲目分组关系，
  /// 以及当前筛选下的曲目。
  Future<void> _reload() async {
    if (!_started) {
      return;
    }
    final tracks = await _library.loadLibrary();
    final ungrouped = await _library.ungroupedTracks();
    final playlists = await _library.loadPlaylists();
    final trackPlaylistIds = await _library.loadTrackPlaylistIds();
    var selectedGroup = _selectedGroupId;
    if (selectedGroup != _allGroupId &&
        selectedGroup != _ungroupedGroupId &&
        !playlists.any((playlist) => playlist.id == selectedGroup)) {
      selectedGroup = _allGroupId;
    }
    final visible = selectedGroup == _allGroupId
        ? tracks
        : selectedGroup == _ungroupedGroupId
        ? ungrouped
        : await _library.playlistTracks(selectedGroup);
    if (!mounted) {
      return;
    }
    setState(() {
      _tracks = tracks;
      _ungroupedTracks = ungrouped;
      _playlists = playlists;
      _playlistsById = {
        for (final playlist in playlists) playlist.id: playlist,
      };
      _trackPlaylistIds = trackPlaylistIds;
      _selectedGroupId = selectedGroup;
      _visibleTracks = List.unmodifiable(visible);
      _loading = false;
    });
  }

  Future<void> _selectGroup(String id) async {
    if (id == _selectedGroupId) {
      return;
    }
    setState(() => _selectedGroupId = id);
    await _reload();
  }

  /// 唯一的导入入口：选择文件夹 → 自动识别其中的音频文件 → 复制一份进曲库。
  ///
  /// 文件统一拷贝进 `<数据目录>/music_data`，与原位置解耦。
  Future<void> _import() async {
    final directory = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择要导入的音乐文件夹',
    );
    if (directory == null || directory.isEmpty) {
      return;
    }
    setState(() => _scanning = true);
    try {
      final result = await _library.importFromDirectory(
        Directory(directory),
        copyIntoLibrary: true,
      );
      if (!mounted) {
        return;
      }
      setState(() => _scanning = false);
      final duplicates = result.duplicates > 0
          ? '，跳过重复 ${result.duplicates} 首'
          : '';
      context.showAppMessage(
        '已导入 ${result.added} 首到曲库（文件已复制到 music_data）'
        '$duplicates，移除失效 ${result.removed} 首',
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Music',
        '导入曲库失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _scanning = false);
        context.showAppError('导入失败：$error');
      }
    }
  }

  Future<void> _createPlaylist() async {
    final name = await MusicNameDialog.show(
      context,
      title: '新建分组',
      fieldLabel: '分组名称',
      hintText: '例如：通勤、专注工作、睡前',
      existingNames: _existingGroupNames,
      duplicateMessage: '已存在同名分组',
    );
    if (name == null || name.trim().isEmpty || !mounted) {
      return;
    }
    try {
      final playlist = await _library.createPlaylist(name);
      await _selectGroup(playlist.id);
      if (mounted) {
        context.showAppMessage('已创建分组「${playlist.name}」');
      }
    } catch (error, stackTrace) {
      _showError('创建分组失败', error, stackTrace);
    }
  }

  Future<void> _renamePlaylist(MusicPlaylist playlist) async {
    final name = await MusicNameDialog.show(
      context,
      title: '新建分组',
      fieldLabel: '分组名称',
      hintText: '例如：通勤、专注工作、睡前',
      initialName: playlist.name,
      existingNames: _existingGroupNames,
      duplicateMessage: '已存在同名分组',
    );
    if (name == null || name.trim().isEmpty || !mounted) {
      return;
    }
    try {
      await _library.renamePlaylist(playlist.id, name);
      await _reload();
      if (mounted) {
        context.showAppMessage('分组已重命名');
      }
    } catch (error, stackTrace) {
      _showError('重命名分组失败', error, stackTrace);
    }
  }

  Future<void> _deletePlaylist(MusicPlaylist playlist) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除分组',
      message: '确定删除「${playlist.name}」吗？歌曲本身仍会保留在曲库中。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await _library.deletePlaylist(playlist.id);
      if (!mounted) {
        return;
      }
      if (_selectedGroupId == playlist.id) {
        setState(() => _selectedGroupId = _allGroupId);
      }
      await _reload();
      if (mounted) {
        context.showAppMessage('分组已删除');
      }
    } catch (error, stackTrace) {
      _showError('删除分组失败', error, stackTrace);
    }
  }

  Future<void> _addTrackToPlaylist(MusicTrack track, String playlistId) async {
    try {
      await _library.addToPlaylist(playlistId, [track.id]);
      if (mounted) {
        context.showAppMessage('已加入分组');
      }
    } catch (error, stackTrace) {
      _showError('加入分组失败', error, stackTrace);
    }
  }

  Future<void> _addTracksToCurrentPlaylist() async {
    final playlist = _currentPlaylist();
    if (playlist == null) {
      return;
    }
    final current = await _library.playlistTracks(playlist.id);
    if (!mounted) {
      return;
    }
    final selected = await MusicTrackPickerDialog.show(
      context,
      tracks: _tracks,
      selectedIds: {for (final track in current) track.id},
    );
    if (selected == null || !mounted) {
      return;
    }
    try {
      await _library.addToPlaylist(playlist.id, selected.toList());
      await _reload();
      if (mounted) {
        context.showAppMessage('分组歌曲已更新');
      }
    } catch (error, stackTrace) {
      _showError('更新分组失败', error, stackTrace);
    }
  }

  Future<void> _removeTrackFromPlaylist(MusicTrack track) async {
    final playlist = _currentPlaylist();
    if (playlist == null) {
      return;
    }
    try {
      await _library.removeFromPlaylist(playlist.id, track.id);
      await _reload();
    } catch (error, stackTrace) {
      _showError('移除歌曲失败', error, stackTrace);
    }
  }

  Future<void> _playFrom(int index) async {
    try {
      await _playerService.playQueue(_visibleTracks, startIndex: index);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Music',
        '播放失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('播放失败：$error');
      }
    }
  }

  Future<void> _playAll() async {
    await _playFrom(0);
  }

  /// 一键定位到正在播放：把对应曲目滚到列表中间并短暂高亮。
  ///
  /// 当前分组筛选里看不到这首曲目时，自动切回「全部音乐」再定位，
  /// 保证按钮任何时候都能把用户带到正在播放的那一行。
  Future<void> _locateCurrentTrack() async {
    final track = _playerService.currentTrack;
    if (track == null) {
      return;
    }
    if (_showLyrics) {
      setState(() => _showLyrics = false);
    }
    var index = _visibleTracks.indexWhere((item) => item.id == track.id);
    var clearedFilter = false;
    if (index < 0 && _selectedGroupId != _allGroupId) {
      setState(() => _selectedGroupId = _allGroupId);
      await _reload();
      clearedFilter = true;
      index = _visibleTracks.indexWhere((item) => item.id == track.id);
    }
    if (index < 0) {
      if (mounted) {
        context.showAppMessage('正在播放的曲目不在当前曲库中');
      }
      return;
    }
    _flashTrack(track.id);
    await _scrollToTrackIndex(index);
    if (clearedFilter && mounted) {
      context.showAppMessage('已切换到全部音乐，并定位到正在播放');
    }
  }

  /// 短暂高亮被定位到的行，避免滚动完用户还要自己找。
  void _flashTrack(String trackId) {
    _highlightTimer?.cancel();
    setState(() => _highlightedTrackId = trackId);
    _highlightTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) {
        setState(() => _highlightedTrackId = null);
      }
    });
  }

  /// 等这一帧布局完成后再滚，这样筛选切换后的新列表尺寸才是正确的。
  Future<void> _scrollToTrackIndex(int index) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_trackScroll.hasClients) {
      return;
    }
    final position = _trackScroll.position;
    final target = musicTrackLocateOffset(
      index: index,
      rowExtent: _trackRowExtent,
      viewportExtent: position.viewportDimension,
      maxScrollExtent: position.maxScrollExtent,
    );
    await _trackScroll.animateTo(
      target,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  void _showError(String prefix, Object error, [StackTrace? stackTrace]) {
    AppLogger.instance.error(
      'Music',
      '$prefix: $error',
      stackTrace: stackTrace,
    );
    if (mounted) {
      context.showAppError('$prefix：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    return DropTarget(
      // 只做拖入视觉反馈；onDragDone 留空，导入统一由首页的全局拖放路由处理，
      // 避免 desktop_drop 嵌套目标重复消费同一个拖放。
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (_) => setState(() => _dragging = false),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(),
              Divider(height: 1, color: Theme.of(context).dividerColor),
              Expanded(child: _buildBody()),
              Divider(height: 1, color: Theme.of(context).dividerColor),
              _MiniPlayerBar(
                service: _playerService,
                onPlayIndex: _playFrom,
                onLocate: () => unawaited(_locateCurrentTrack()),
              ),
            ],
          ),
          if (_dragging) const Positioned.fill(child: _LibraryDropOverlay()),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
      ),
      child: Row(
        children: [
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('音乐播放器', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 2),
                Text(
                  '共 ${_tracks.length} 首',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (_scanning)
            const Padding(
              padding: EdgeInsets.only(right: AppSpacing.md),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          IconButton(
            tooltip: '选择文件夹导入音乐（复制到 music_data）',
            icon: const Icon(Icons.add_circle_outline_rounded, size: 20),
            onPressed: _scanning ? null : () => unawaited(_import()),
          ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    // 尚未激活时保持静态占位，避免隐藏页面里的进度圈持续驱动动画
    // （会让 HomeShell 的 pumpAndSettle 永远无法稳定）。
    if (!_started) {
      return const SizedBox.shrink();
    }
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_tracks.isEmpty) {
      return _buildEmpty();
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: 200, child: _buildGroupRail()),
        const VerticalDivider(width: 1),
        Expanded(child: _buildTrackPane()),
      ],
    );
  }

  Widget _buildEmpty() {
    return const EmptyState(
      icon: Icons.library_music_rounded,
      title: '曲库还是空的',
      message:
          '扫描一个文件夹开始听歌，也可以直接把音频文件拖进本页\n'
          '支持 mp3、flac、wav、ogg、m4a、ncm 等格式（ncm 自动解密导入）',
    );
  }

  /// 左侧筛选栏：按分组筛选，选中分组后右侧曲目列表随之变化。
  Widget _buildGroupRail() {
    return ListView(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      children: [
        _buildRailHeader('音乐分组', '新建分组', _createPlaylist),
        _buildGroupTile(null, '全部音乐', _tracks.length),
        _buildGroupTile(null, '未分组', _ungroupedTracks.length, ungrouped: true),
        for (final playlist in _playlists)
          _buildGroupTile(playlist, playlist.name, playlist.trackCount),
      ],
    );
  }

  Widget _buildRailHeader(
    String label,
    String tooltip,
    Future<void> Function() onAdd,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.xs,
        AppSpacing.xs,
        0,
      ),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const Spacer(),
          IconButton(
            tooltip: tooltip,
            icon: const Icon(Icons.add_rounded, size: 18),
            visualDensity: VisualDensity.compact,
            onPressed: () => unawaited(onAdd()),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupTile(
    MusicPlaylist? playlist,
    String label,
    int count, {
    bool ungrouped = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final selected = ungrouped
        ? _selectedGroupId == _ungroupedGroupId
        : playlist == null
        ? _selectedGroupId == _allGroupId
        : playlist.id == _selectedGroupId;
    return ListTile(
      dense: true,
      selected: selected,
      selectedTileColor: scheme.primary.withValues(alpha: 0.10),
      leading: Icon(
        ungrouped
            ? Icons.music_note_rounded
            : playlist == null
            ? Icons.library_music_rounded
            : Icons.playlist_play_rounded,
        size: 18,
        color: selected ? scheme.primary : scheme.outline,
      ),
      title: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: AppTextSizes.body,
          color: selected ? scheme.primary : null,
        ),
      ),
      subtitle: Text(
        '$count 首',
        style: TextStyle(fontSize: AppTextSizes.caption, color: scheme.outline),
      ),
      trailing: playlist == null || ungrouped
          ? null
          : PopupMenuButton<String>(
              tooltip: '分组操作',
              icon: const Icon(Icons.more_horiz_rounded, size: 18),
              itemBuilder: (context) => const [
                PopupMenuItem(
                  value: 'rename',
                  child: ListTile(
                    dense: true,
                    leading: Icon(Icons.edit_outlined, size: 18),
                    title: Text('重命名'),
                  ),
                ),
                PopupMenuItem(
                  value: 'delete',
                  child: ListTile(
                    dense: true,
                    leading: Icon(Icons.delete_outline, size: 18),
                    title: Text('删除分组'),
                  ),
                ),
              ],
              onSelected: (action) {
                if (action == 'rename') {
                  unawaited(_renamePlaylist(playlist));
                } else if (action == 'delete') {
                  unawaited(_deletePlaylist(playlist));
                }
              },
            ),
      onTap: () => unawaited(
        _selectGroup(
          ungrouped ? _ungroupedGroupId : playlist?.id ?? _allGroupId,
        ),
      ),
    );
  }

  Widget _buildTrackPane() {
    final playlist = _currentPlaylist();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTrackPaneHeader(playlist),
        Divider(height: 1, color: Theme.of(context).dividerColor),
        Expanded(
          child: _showLyrics
              ? _LyricsView(
                  service: _playerService,
                  lyrics: _lyrics,
                  loading: _lyricsLoading,
                )
              : _buildTrackList(playlist),
        ),
      ],
    );
  }

  Widget _buildTrackPaneHeader(MusicPlaylist? playlist) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        _currentGroupName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                  ],
                ),
                Text(
                  '${_visibleTracks.length} 首',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.outline,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '定位到正在播放',
            icon: const Icon(Icons.my_location_rounded, size: 20),
            onPressed: _playerService.currentTrack == null
                ? null
                : () => unawaited(_locateCurrentTrack()),
          ),
          IconButton(
            tooltip: _showLyrics ? '返回曲目列表' : '查看歌词',
            icon: Icon(
              _showLyrics ? Icons.queue_music_rounded : Icons.lyrics_outlined,
              size: 20,
            ),
            onPressed: _playerService.currentTrack == null
                ? null
                : () => setState(() => _showLyrics = !_showLyrics),
          ),
          if (playlist != null)
            OutlinedButton.icon(
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('添加歌曲'),
              onPressed: () => unawaited(_addTracksToCurrentPlaylist()),
            ),
          const SizedBox(width: AppSpacing.sm),
          FilledButton.icon(
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: const Text('播放全部'),
            onPressed: _visibleTracks.isEmpty
                ? null
                : () => unawaited(_playAll()),
          ),
        ],
      ),
    );
  }

  Widget _buildTrackList(MusicPlaylist? playlist) {
    if (_visibleTracks.isEmpty) {
      final scheme = Theme.of(context).colorScheme;
      final String title;
      final String? hint;
      if (_selectedGroupId == _ungroupedGroupId) {
        title = '没有未分组的歌曲';
        hint = '所有歌曲都已加入分组';
      } else if (playlist != null) {
        title = '这个分组还没有歌曲';
        hint = '点上方「添加歌曲」把曲库里的歌加进来';
      } else {
        title = '曲库还是空的';
        hint = null;
      }
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.playlist_play_rounded, size: 40, color: scheme.outline),
            const SizedBox(height: AppSpacing.sm),
            Text(title, style: Theme.of(context).textTheme.bodyMedium),
            if (hint != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                hint,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.outline),
              ),
            ],
          ],
        ),
      );
    }
    return ListenableBuilder(
      listenable: _playerService,
      builder: (context, _) => ListView.builder(
        controller: _trackScroll,
        itemCount: _visibleTracks.length,
        // 固定行高是「定位到正在播放」按索引算滚动像素的前提。
        itemExtent: _trackRowExtent,
        itemBuilder: (context, index) => _buildTrackRow(index, playlist),
      ),
    );
  }

  Widget _buildTrackRow(int index, MusicPlaylist? playlist) {
    final track = _visibleTracks[index];
    final isCurrent = _playerService.currentTrack?.id == track.id;
    final highlighted = _highlightedTrackId == track.id;
    final scheme = Theme.of(context).colorScheme;
    final groupIds = _trackPlaylistIds[track.id] ?? const <String>{};
    final trackGroups = [
      for (final id in groupIds)
        if (_playlistsById[id] != null) _playlistsById[id]!,
    ];
    // 行高固定（见 _trackRowExtent），所以这里不用 ListTile 的自适应高度，
    // 自己排一行，保证定位滚动时索引换算的像素和实际位置严格一致。
    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      decoration: BoxDecoration(
        color: highlighted ? scheme.primary.withValues(alpha: 0.12) : null,
        border: Border(
          bottom: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => unawaited(_playFrom(index)),
          child: Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.md,
              right: AppSpacing.xs,
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 28,
                  child: Center(
                    child: isCurrent
                        ? Icon(
                            Icons.graphic_eq_rounded,
                            size: 20,
                            color: scheme.primary,
                          )
                        : Text(
                            '${index + 1}',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: scheme.outline),
                          ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.body,
                          color: isCurrent ? scheme.primary : null,
                        ),
                      ),
                      const SizedBox(height: 2),
                      SizedBox(
                        height: 22,
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                '${track.artistOrUnknown} · '
                                '${track.albumOrUnknown}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: AppTextSizes.small,
                                  color: scheme.outline,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (trackGroups.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        SizedBox(
                          height: 18,
                          child: Row(
                            children: [
                              Icon(
                                Icons.playlist_play_rounded,
                                size: 12,
                                color: scheme.outline,
                              ),
                              const SizedBox(width: 4),
                              for (final group in trackGroups.take(2))
                                Padding(
                                  padding: const EdgeInsets.only(
                                    right: AppSpacing.xs,
                                  ),
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 110,
                                    ),
                                    child: _buildGroupChip(group),
                                  ),
                                ),
                              if (trackGroups.length > 2)
                                Text(
                                  '+${trackGroups.length - 2}',
                                  style: TextStyle(
                                    fontSize: AppTextSizes.caption,
                                    color: scheme.outline,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  _formatDuration(track.durationMs),
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.outline),
                ),
                const SizedBox(width: AppSpacing.xxs),
                if (playlist != null)
                  IconButton(
                    tooltip: '从此分组移除',
                    icon: const Icon(Icons.playlist_remove_rounded, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => unawaited(_removeTrackFromPlaylist(track)),
                  )
                else
                  PopupMenuButton<String>(
                    tooltip: '添加到分组',
                    icon: const Icon(Icons.playlist_add_rounded, size: 18),
                    itemBuilder: (context) => [
                      if (_playlists.isEmpty)
                        const PopupMenuItem(
                          value: _createGroupAction,
                          child: ListTile(
                            dense: true,
                            leading: Icon(Icons.add_rounded, size: 18),
                            title: Text('新建分组…'),
                          ),
                        ),
                      for (final group in _playlists)
                        PopupMenuItem(
                          value: group.id,
                          child: ListTile(
                            dense: true,
                            leading: Icon(
                              groupIds.contains(group.id)
                                  ? Icons.check_rounded
                                  : Icons.playlist_add_rounded,
                              size: 18,
                            ),
                            title: Text(
                              group.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                    ],
                    onSelected: (value) {
                      if (value == _createGroupAction) {
                        unawaited(_createPlaylist());
                      } else {
                        unawaited(_addTrackToPlaylist(track, value));
                      }
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 曲目行里的分组 chip：显示这首曲目已加入的分组，点击可切到该分组。
  Widget _buildGroupChip(MusicPlaylist group) {
    final scheme = Theme.of(context).colorScheme;
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.playlist_play_rounded, size: 10, color: scheme.primary),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              group.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                fontWeight: FontWeight.w500,
                color: scheme.primary,
              ),
            ),
          ),
        ],
      ),
    );
    return Tooltip(
      message: '按「${group.name}」筛选',
      child: InkWell(
        onTap: () => unawaited(_selectGroup(group.id)),
        borderRadius: BorderRadius.circular(20),
        child: chip,
      ),
    );
  }

  static String _formatDuration(int milliseconds) {
    final duration = Duration(milliseconds: milliseconds);
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds.remainder(60);
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}

/// 拖入音频文件时的提示浮层，纯视觉反馈，不拦截拖放事件。
class _LibraryDropOverlay extends StatelessWidget {
  const _LibraryDropOverlay();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: Container(
        color: scheme.primary.withValues(alpha: 0.08),
        alignment: Alignment.center,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 26),
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: BorderRadius.circular(AppRadii.lg + 2),
            border: Border.all(
              color: scheme.primary.withValues(alpha: 0.45),
              width: 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: scheme.shadow.withValues(alpha: 0.12),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.library_music_rounded,
                size: 34,
                color: scheme.primary,
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                '松开以加入曲库',
                style: TextStyle(
                  fontSize: AppTextSizes.titleLarge,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'mp3、flac 等音频文件按原位置引用入库',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 底部迷你播放条。
class _MiniPlayerBar extends StatelessWidget {
  const _MiniPlayerBar({
    required this.service,
    required this.onPlayIndex,
    required this.onLocate,
  });

  final MusicPlayerService service;
  final ValueChanged<int> onPlayIndex;

  /// 在曲目列表里定位到当前正在播放的曲目。
  final VoidCallback onLocate;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.sm,
      ),
      child: ListenableBuilder(
        listenable: service,
        builder: (context, _) {
          final track = service.currentTrack;
          if (track == null) {
            return const SizedBox(height: 56);
          }
          return _buildPlayer(context, track);
        },
      ),
    );
  }

  Widget _buildPlayer(BuildContext context, MusicTrack track) {
    final player = service.player;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StreamBuilder<Duration>(
          stream: player.positionStream,
          builder: (context, positionSnapshot) {
            return StreamBuilder<Duration?>(
              stream: player.durationStream,
              builder: (context, durationSnapshot) {
                final position = positionSnapshot.data ?? Duration.zero;
                final duration = durationSnapshot.data ?? Duration.zero;
                return _buildSeekBar(
                  context,
                  position: position,
                  duration: duration,
                );
              },
            );
          },
        ),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.bodyLarge,
                      color: scheme.primary,
                    ),
                  ),
                  Text(
                    '${track.artistOrUnknown} · ${track.albumOrUnknown}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.outline,
                    ),
                  ),
                ],
              ),
            ),
            _iconButton(
              context,
              Icons.my_location_rounded,
              '在列表中定位正在播放',
              false,
              onLocate,
            ),
            _iconButton(
              context,
              Icons.skip_previous_rounded,
              '上一首',
              false,
              () => service.seekToPrevious(),
            ),
            _playPauseButton(context),
            _iconButton(
              context,
              Icons.skip_next_rounded,
              '下一首',
              false,
              () => service.seekToNext(),
            ),
            _iconButton(
              context,
              _playModeIcon(service.playMode),
              '播放模式：${service.playMode.label}（点击切换）',
              true,
              service.cyclePlayMode,
            ),
            SizedBox(
              width: 96,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 2,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 6,
                  ),
                ),
                child: Slider(
                  value: service.volume,
                  onChanged: (value) => service.setVolume(value),
                ),
              ),
            ),
            const Icon(Icons.volume_up_rounded, size: 18),
          ],
        ),
      ],
    );
  }

  Widget _buildSeekBar(
    BuildContext context, {
    required Duration position,
    required Duration duration,
  }) {
    final totalMs = duration.inMilliseconds.toDouble();
    final positionMs = position.inMilliseconds.clamp(0, totalMs).toDouble();
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Text(
          _formatDuration(position),
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            color: scheme.outline,
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Slider(
              value: totalMs <= 0 ? 0 : positionMs,
              max: totalMs <= 0 ? 1 : totalMs,
              onChanged: totalMs <= 0
                  ? null
                  : (value) =>
                        service.seek(Duration(milliseconds: value.round())),
            ),
          ),
        ),
        Text(
          _formatDuration(duration),
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            color: scheme.outline,
          ),
        ),
      ],
    );
  }

  Widget _playPauseButton(BuildContext context) {
    final playing = service.playing;
    return IconButton(
      tooltip: playing ? '暂停' : '播放',
      iconSize: 32,
      color: Theme.of(context).colorScheme.primary,
      icon: Icon(
        playing
            ? Icons.pause_circle_filled_rounded
            : Icons.play_circle_fill_rounded,
      ),
      onPressed: () => service.playPause(),
    );
  }

  Widget _iconButton(
    BuildContext context,
    IconData icon,
    String tooltip,
    bool active,
    VoidCallback onPressed,
  ) {
    return IconButton(
      tooltip: tooltip,
      iconSize: 20,
      color: active ? Theme.of(context).colorScheme.primary : null,
      icon: Icon(icon),
      onPressed: onPressed,
    );
  }

  static IconData _playModeIcon(MusicPlayMode mode) => switch (mode) {
    MusicPlayMode.sequence => Icons.playlist_play_rounded,
    MusicPlayMode.loopAll => Icons.repeat_rounded,
    MusicPlayMode.loopOne => Icons.repeat_one_rounded,
    MusicPlayMode.shuffle => Icons.shuffle_rounded,
  };

  static String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds.remainder(60);
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}

/// 歌词视图：同步滚动、当前行高亮、点击歌词行跳转进度。
class _LyricsView extends StatefulWidget {
  const _LyricsView({
    required this.service,
    required this.lyrics,
    required this.loading,
  });

  final MusicPlayerService service;
  final List<LyricLine>? lyrics;
  final bool loading;

  @override
  State<_LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<_LyricsView> {
  static const double _lineHeight = 46;

  final ScrollController _controller = ScrollController();
  int _currentIndex = -1;
  bool _hasAligned = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 把第 [index] 行滚动到视口中部；仅在播放中自动滚，首次进入例外。
  void _autoScrollTo(int index, double viewportExtent) {
    final changed = index != _currentIndex;
    _currentIndex = index;
    if (!changed && _hasAligned) {
      return;
    }
    _hasAligned = true;
    if (index < 0 || !_controller.hasClients) {
      return;
    }
    final target = (index * _lineHeight + _lineHeight / 2 - viewportExtent / 2)
        .clamp(0.0, _controller.position.maxScrollExtent);
    _controller.animateTo(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final lyrics = widget.lyrics;
    if (lyrics == null || lyrics.isEmpty) {
      return _buildEmpty(context);
    }
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        return StreamBuilder<Duration>(
          stream: widget.service.player.positionStream,
          builder: (context, snapshot) {
            final position = snapshot.data ?? Duration.zero;
            final index = currentLyricIndex(lyrics, position);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) {
                return;
              }
              // 首次进入对齐到当前行；之后只在播放中跟随滚动。
              if (widget.service.playing || !_hasAligned) {
                _autoScrollTo(index, constraints.maxHeight);
              } else {
                _currentIndex = index;
              }
            });
            return ListView.builder(
              controller: _controller,
              padding: EdgeInsets.symmetric(
                horizontal: 28,
                vertical: math.max(
                  constraints.maxHeight / 2 - _lineHeight / 2,
                  8,
                ),
              ),
              itemCount: lyrics.length,
              itemBuilder: (context, i) {
                final line = lyrics[i];
                if (line.text.isEmpty) {
                  return const SizedBox(height: 14);
                }
                final isCurrent = i == index;
                return SizedBox(
                  height: _lineHeight,
                  child: InkWell(
                    onTap: () => unawaited(widget.service.seek(line.timestamp)),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            line.text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: isCurrent ? 17 : 14.5,
                              fontWeight: isCurrent
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                              height: 1.3,
                              color: isCurrent
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant.withValues(
                                      alpha: 0.6,
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.lyrics_outlined, size: 40, color: scheme.outline),
          const SizedBox(height: AppSpacing.sm),
          Text('没有找到歌词', style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '可将与音频同名的 .lrc 文件放在音频所在目录\n切换歌曲后会自动加载',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: scheme.outline),
          ),
        ],
      ),
    );
  }
}

/// 计算把列表中第 [index] 行滚动到视口中间所需的像素偏移。
///
/// 曲目列表用固定行高（[MusicPlayerPage] 里的 `_trackRowExtent`），
/// 索引和偏移是线性关系，所以「定位到正在播放」不需要等目标行先被构建。
/// 抽成纯函数方便单测：首行贴顶、末行贴底、越界索引都不会算出非法值。
double musicTrackLocateOffset({
  required int index,
  required double rowExtent,
  required double viewportExtent,
  required double maxScrollExtent,
}) {
  if (index < 0 || rowExtent <= 0) {
    return 0;
  }
  final centered = index * rowExtent - (viewportExtent - rowExtent) / 2;
  final maxOffset = maxScrollExtent < 0 ? 0.0 : maxScrollExtent;
  return math.min(math.max(centered, 0.0), maxOffset);
}
