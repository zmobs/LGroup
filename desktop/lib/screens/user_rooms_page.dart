import 'dart:async';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/account_service.dart';
import 'package:lgroup_app_kit/services/chat/shared_room_connection_controller.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/widgets/chat_name_avatar.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/text_prompt_dialog.dart';

/// 用户聊天室：主体聊天室目录 + 纯文本房间。
///
/// 与「终端聊天室」的分工：
/// - 终端聊天室 = 自己多台设备之间的私有房间（终端 token，有任务群/远程应用会话）；
/// - 用户聊天室 = 不同账号之间的共享房间（账号会话，纯文本，v0 没有机器人/文件）。
///
/// 账号登录不再是这一页的表单：登录在左下角账号按钮弹出的对话框里，本页只读
/// 全局 [AccountController]。未登录时显示「登录账号」，不 push 新窗口（由主壳
/// 打开账号对话框）。
class UserRoomsPage extends StatefulWidget {
  const UserRoomsPage({
    super.key,
    required this.controller,
    this.isActive = true,
    this.serverUrl = '',
    this.onGoToAccount,
    this.embedded = false,
  });

  /// 全局账号状态（组合根创建，账号对话框 / 本页 / 终端聊天室共用）。
  final AccountController controller;

  /// 只有当前分区被选中时才加载（与其它云端页面同一约定）。
  final bool isActive;

  /// 客户端解析出的 Worker 地址（未登录时展示）。
  final String serverUrl;

  /// 未登录时的引导：打开账号对话框（不 push 新窗口）。
  final VoidCallback? onGoToAccount;

  /// 嵌入「来组团」页签时隐藏自带页头，由外层统一展示标题与页签。
  final bool embedded;

  @override
  State<UserRoomsPage> createState() => _UserRoomsPageState();
}

class _UserRoomsPageState extends State<UserRoomsPage> {
  bool _loading = true;
  bool _wasSignedIn = false;
  SharedRoomInfo? _openRoom;
  final TextEditingController _roomSearch = TextEditingController();
  String _searchQuery = '';

  List<SharedRoomInfo> get _rooms => widget.controller.data.rooms;
  String get _error => widget.controller.data.roomsError;

  @override
  void initState() {
    super.initState();
    _wasSignedIn = widget.controller.signedIn;
    widget.controller.addListener(_handleControllerChanged);
    unawaited(_init());
  }

  @override
  void didUpdateWidget(covariant UserRoomsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleControllerChanged);
      widget.controller.addListener(_handleControllerChanged);
    }
    if (!oldWidget.isActive && widget.isActive) {
      unawaited(_refreshRooms());
    }
    if (oldWidget.isActive && !widget.isActive && _openRoom != null) {
      // 离开本页 / 切到组团信息页签：释放共享房间连接，避免后台空挂 WS。
      setState(() => _openRoom = null);
      unawaited(widget.controller.sharedRoom.close());
    }
  }

  Future<void> _init() async {
    if (widget.controller.signedIn) {
      await _refreshRooms();
    }
    if (mounted) {
      setState(() => _loading = false);
    }
  }

  Future<void> _refreshRooms({bool force = false}) async {
    if (!widget.controller.signedIn) {
      return;
    }
    await widget.controller.data.loadRooms(refresh: true, force: force);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerChanged);
    _roomSearch.dispose();
    super.dispose();
  }

  void _handleControllerChanged() {
    if (!mounted) {
      return;
    }
    final signedIn = widget.controller.signedIn;
    if (signedIn != _wasSignedIn) {
      _wasSignedIn = signedIn;
      if (!signedIn) {
        // 退出登录 / 换账号：缓存由 AccountDataStore 统一清空，这里只关掉已打开的房间。
        setState(() => _openRoom = null);
        return;
      }
      unawaited(_refreshRooms());
    }
    setState(() {});
  }

  void _handleFatalRoomExit(String message) {
    if (!mounted) {
      return;
    }
    setState(() => _openRoom = null);
    if (message.isNotEmpty) {
      context.showAppMessage(message);
    }
    unawaited(_refreshRooms(force: true));
  }

  Future<void> _kickMember(
    SharedRoomInfo room,
    String userId,
    String name,
  ) async {
    final confirmed = await showAppConfirm(
      context,
      title: '移出成员「$name」？',
      message: '移出后对方会立刻断开连接，并可重新加入该聊天室。',
      actionLabel: '移出',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    try {
      await widget.controller.kickRoomMember(roomId: room.id, userId: userId);
      if (mounted) {
        context.showAppMessage('已移出「$name」');
      }
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'UserRooms',
        '移出聊天室成员失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  Future<void> _join(SharedRoomInfo room) async {
    try {
      await widget.controller.joinRoom(room.id);
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'UserRooms',
        '进入聊天室失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  Future<void> _archive(SharedRoomInfo room) async {
    final confirmed = await showAppConfirm(
      context,
      title: '归档聊天室「${room.name}」',
      message: '归档后成员不能再进入，历史消息按 7 天保留期清理。',
      actionLabel: '归档',
    );
    if (!confirmed) {
      return;
    }
    try {
      await widget.controller.deleteRoom(room.id);
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'UserRooms',
        '归档聊天室失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  Future<void> _leave(SharedRoomInfo room) async {
    final confirmed = await showAppConfirm(
      context,
      title: '退出聊天室「${room.name}」',
      message: '退出后将不再收到该聊天室的消息，之后仍可重新加入。',
      actionLabel: '退出',
    );
    if (!confirmed) {
      return;
    }
    try {
      await widget.controller.leaveRoom(room.id);
      if (mounted) {
        context.showAppMessage('已退出聊天室「${room.name}」');
      }
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'UserRooms',
        '退出聊天室失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  Future<void> _createRoom() async {
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => const TextPromptDialog(
        title: '新建聊天室',
        label: '聊天室名称',
        confirmLabel: '创建',
      ),
    );
    if (name == null || name.isEmpty) {
      return;
    }
    try {
      await widget.controller.createRoom(name);
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'UserRooms',
        '新建聊天室失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = _openRoom;
    if (room != null) {
      return _SharedRoomChatView(
        key: ValueKey<String>('shared-room-${room.id}'),
        room: room,
        connection: widget.controller.sharedRoom,
        onBack: () {
          setState(() => _openRoom = null);
          unawaited(_refreshRooms());
        },
        onFatalExit: _handleFatalRoomExit,
        onKickMember: (userId, name) => _kickMember(room, userId, name),
      );
    }
    final signedIn = widget.controller.signedIn;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (!widget.embedded) ...<Widget>[
          PageHeader(
            title: '用户聊天室',
            subtitle: signedIn
                ? '登录账号之间的共享聊天室 · 纯文本（v0 没有机器人与文件）'
                : '网络模块需要先登录账号',
            trailing: signedIn
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      TextButton.icon(
                        onPressed: widget.onGoToAccount,
                        icon: const Icon(Icons.person_outline, size: 16),
                        label: const Text('账号'),
                      ),
                    ],
                  )
                : null,
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        Expanded(
          child: _loading
              ? const Center(
                  child: AppLoadingIndicator(size: AppLoadingSize.md),
                )
              : signedIn
              ? _buildRoomList(context)
              : _buildNeedLogin(context),
        ),
      ],
    );
    return Padding(padding: AppSpacing.pagePadding, child: body);
  }

  Widget _buildNeedLogin(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Icon(Icons.lock_open_rounded, size: 32, color: scheme.primary),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '登录后才能进入用户聊天室',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppTextSizes.title,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '用户聊天室是不同账号之间的共享房间，需要账号会话来认成员身份。'
              '登录后本机还会自动获得一个终端，分身对话同时可用。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.outline,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            FilledButton.icon(
              onPressed: widget.onGoToAccount,
              icon: const Icon(Icons.login_rounded, size: 16),
              label: const Text('登录账号'),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              '服务器：${widget.serverUrl}',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.outline,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRoomList(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final user = widget.controller.user;
    final filteredRooms = _searchQuery.isEmpty
        ? _rooms
        : _rooms
              .where((room) => room.name.contains(_searchQuery))
              .toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.person_outline, size: 16, color: scheme.primary),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Text(
                '${user?.email ?? ''}'
                '${user?.isOwner == true ? ' · 主账号' : ''}',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (user?.isOwner == true)
              TextButton.icon(
                onPressed: _createRoom,
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('新建聊天室'),
              ),
            IconButton(
              tooltip: '刷新',
              onPressed: () => unawaited(_refreshRooms(force: true)),
              icon: const Icon(Icons.refresh_rounded, size: 18),
            ),
          ],
        ),
        if (_rooms.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: TextField(
              controller: _roomSearch,
              onChanged: (value) => setState(() => _searchQuery = value.trim()),
              decoration: const InputDecoration(
                hintText: '搜索聊天室',
                prefixIcon: Icon(Icons.search_rounded, size: 18),
                isDense: true,
              ),
            ),
          ),
        const SizedBox(height: AppSpacing.sm),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Text(
              _error,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.error,
              ),
            ),
          ),
        Expanded(
          child: filteredRooms.isEmpty
              ? Center(
                  child: Text(
                    _searchQuery.isEmpty ? '还没有可用的聊天室' : '没有匹配的聊天室',
                    style: TextStyle(color: scheme.outline),
                  ),
                )
              : ListView.separated(
                  itemCount: filteredRooms.length,
                  separatorBuilder: (_, _) =>
                      const SizedBox(height: AppSpacing.xs),
                  itemBuilder: (context, index) {
                    final room = filteredRooms[index];
                    return _RoomTile(
                      room: room,
                      onEnter: () => setState(() => _openRoom = room),
                      onJoin: () => _join(room),
                      onLeave: () => _leave(room),
                      onArchive: () => _archive(room),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _RoomTile extends StatelessWidget {
  const _RoomTile({
    required this.room,
    required this.onEnter,
    required this.onJoin,
    required this.onLeave,
    required this.onArchive,
  });

  final SharedRoomInfo room;
  final VoidCallback onEnter;
  final VoidCallback onJoin;
  final VoidCallback onLeave;
  final VoidCallback onArchive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.forum_outlined, size: 20, color: scheme.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  room.name,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${room.members} 位成员 · ${room.joinPolicy == 'open' ? '开放加入' : '需审批'}',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.outline,
                  ),
                ),
                if (room.joined && room.lastMessage.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    room.lastMessageFrom.isEmpty
                        ? room.lastMessage
                        : '${room.lastMessageFrom}：${room.lastMessage}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (room.joined && room.unread > 0) ...<Widget>[
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xs,
                vertical: 1,
              ),
              decoration: BoxDecoration(
                color: scheme.error,
                borderRadius: BorderRadius.circular(AppRadii.pill),
              ),
              child: Text(
                room.unread > 99 ? '99+' : '${room.unread}',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w600,
                  color: scheme.onError,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
          ],
          if (room.joined)
            FilledButton(onPressed: onEnter, child: const Text('进入'))
          else
            OutlinedButton(onPressed: onJoin, child: const Text('加入')),
          if (room.canDelete) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            IconButton(
              tooltip: '归档聊天室',
              onPressed: onArchive,
              icon: const Icon(Icons.archive_outlined, size: 18),
            ),
          ] else if (room.joined) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            IconButton(
              tooltip: '退出聊天室',
              onPressed: onLeave,
              icon: const Icon(Icons.logout_rounded, size: 18),
            ),
          ],
        ],
      ),
    );
  }
}

/// 单个共享房间的纯文本聊天。
class _SharedRoomChatView extends StatefulWidget {
  const _SharedRoomChatView({
    super.key,
    required this.room,
    required this.connection,
    required this.onBack,
    required this.onFatalExit,
    required this.onKickMember,
  });

  final SharedRoomInfo room;
  final SharedRoomConnectionController connection;
  final VoidCallback onBack;
  final ValueChanged<String> onFatalExit;
  final Future<void> Function(String userId, String name) onKickMember;

  @override
  State<_SharedRoomChatView> createState() => _SharedRoomChatViewState();
}

class _SharedRoomChatViewState extends State<_SharedRoomChatView> {
  final TextEditingController _composer = TextEditingController();
  final ScrollController _scroll = ScrollController();
  String _sendError = '';
  bool _fatalExitHandled = false;
  int _seenPrependRevision = 0;
  double? _prependAnchorMax;

  @override
  void initState() {
    super.initState();
    widget.connection.addListener(_onConnectionChanged);
    widget.connection.onNotice = _handleNotice;
    _scroll.addListener(_onScroll);
    unawaited(widget.connection.open(widget.room));
  }

  @override
  void dispose() {
    widget.connection.removeListener(_onConnectionChanged);
    widget.connection.onNotice = null;
    _scroll.removeListener(_onScroll);
    unawaited(widget.connection.close());
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _handleNotice(String message) {
    if (mounted && message.isNotEmpty) {
      context.showAppMessage(message);
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients || _scroll.position.pixels > 80) {
      return;
    }
    final session = widget.connection.session;
    if (session == null || !session.hasMoreOlder || session.loadingOlder) {
      return;
    }
    _loadOlder(session);
  }

  void _loadOlder(ChatSession session) {
    if (session.loadingOlder || !session.hasMoreOlder) {
      return;
    }
    _prependAnchorMax = _scroll.hasClients
        ? _scroll.position.maxScrollExtent
        : null;
    session.loadOlder();
  }

  void _compensatePrepend(ChatSession session) {
    final revision = session.historyPrependRevision;
    if (revision == _seenPrependRevision) {
      return;
    }
    _seenPrependRevision = revision;
    final anchor = _prependAnchorMax;
    _prependAnchorMax = null;
    if (anchor == null) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) {
        return;
      }
      final delta = _scroll.position.maxScrollExtent - anchor;
      if (delta > 0) {
        _scroll.jumpTo(
          (_scroll.offset + delta).clamp(0.0, _scroll.position.maxScrollExtent),
        );
      }
    });
  }

  Future<void> _showMembers() async {
    if (widget.connection.session == null) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        var query = '';
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            return ListenableBuilder(
              listenable: widget.connection,
              builder: (dialogContext, _) {
                final scheme = Theme.of(dialogContext).colorScheme;
                final session = widget.connection.session;
                final allMembers = session?.members ?? const <ChatMember>[];
                final members = query.isEmpty
                    ? allMembers
                    : allMembers
                          .where((member) => member.name.contains(query))
                          .toList(growable: false);
                final selfId = session?.self?.id ?? '';
                return AlertDialog(
                  title: Text('成员（${allMembers.length}）'),
                  content: SizedBox(
                    width: 360,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (allMembers.length > 1)
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: AppSpacing.sm,
                            ),
                            child: TextField(
                              onChanged: (value) =>
                                  setDialogState(() => query = value.trim()),
                              decoration: const InputDecoration(
                                hintText: '搜索成员',
                                prefixIcon: Icon(
                                  Icons.search_rounded,
                                  size: 18,
                                ),
                                isDense: true,
                              ),
                            ),
                          ),
                        if (members.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: AppSpacing.md,
                            ),
                            child: Text(
                              allMembers.isEmpty ? '暂无成员信息' : '没有匹配的成员',
                              textAlign: TextAlign.center,
                            ),
                          )
                        else
                          Flexible(
                            child: ListView.separated(
                              shrinkWrap: true,
                              itemCount: members.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: AppSpacing.xs),
                              itemBuilder: (context, index) {
                                final member = members[index];
                                final isSelf = member.id == selfId;
                                return Row(
                                  children: <Widget>[
                                    NameAvatar(
                                      name: member.name,
                                      avatar: member.avatar,
                                      radius: 12,
                                    ),
                                    const SizedBox(width: AppSpacing.sm),
                                    Expanded(
                                      child: Text(
                                        isSelf
                                            ? '${member.name}（我${widget.room.canDelete ? ' · 房主' : ''}）'
                                            : member.name,
                                        style: TextStyle(
                                          fontSize: AppTextSizes.body,
                                          color: scheme.onSurface,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      width: 8,
                                      height: 8,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: member.online
                                            ? AppColors.success(scheme)
                                            : scheme.outline,
                                      ),
                                    ),
                                    const SizedBox(width: AppSpacing.xxs),
                                    Text(
                                      member.online ? '在线' : '离线',
                                      style: TextStyle(
                                        fontSize: AppTextSizes.caption,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                    if (widget.room.canDelete && !isSelf)
                                      IconButton(
                                        tooltip: '移出成员',
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => unawaited(
                                          widget.onKickMember(
                                            member.id,
                                            member.name,
                                          ),
                                        ),
                                        icon: const Icon(
                                          Icons.person_remove_outlined,
                                          size: 18,
                                        ),
                                      ),
                                  ],
                                );
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                  actions: <Widget>[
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
      },
    );
  }

  void _onConnectionChanged() {
    if (!mounted) {
      return;
    }
    final session = widget.connection.session;
    if (!_fatalExitHandled) {
      String terminalMessage = '';
      if (widget.connection.isTerminalError) {
        terminalMessage = widget.connection.error;
      } else if (session != null &&
          session.state == ChatConnectionState.error &&
          session.chatDisabledReason.isNotEmpty) {
        terminalMessage = session.chatDisabledReason;
      }
      if (terminalMessage.isNotEmpty) {
        _fatalExitHandled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            widget.onFatalExit(terminalMessage);
          }
        });
      }
    }
    if (session != null && session.isConnected) {
      final seq = session.latestSeq;
      if (seq > 0) {
        session.markRead(seq);
      }
    }
    if (session != null) {
      _compensatePrepend(session);
    }
    setState(() {});
    _scrollToBottom();
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String _formatDay(DateTime time) {
    final now = DateTime.now();
    if (_sameDay(time, now)) {
      return '今天';
    }
    final yesterday = now.subtract(const Duration(days: 1));
    if (_sameDay(time, yesterday)) {
      return '昨天';
    }
    return '${time.month}月${time.day}日';
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) {
        return;
      }
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _send() {
    final text = _composer.text.trim();
    if (text.isEmpty) {
      return;
    }
    final id = widget.connection.session?.sendText(text);
    if (id == null) {
      setState(() => _sendError = '还没有连上聊天室，稍后再试');
      return;
    }
    _composer.clear();
    setState(() => _sendError = '');
  }

  String _stateLabel(SharedRoomConnectionController connection) {
    if (connection.isConnected) {
      return '已连接';
    }
    return switch (connection.state) {
      ChatConnectionState.connecting => '连接中…',
      ChatConnectionState.error => '连接失败',
      ChatConnectionState.disconnected => '未连接',
      ChatConnectionState.connected => '已连接',
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final connection = widget.connection;
    final session = connection.session;
    final messages = connection.messages;
    final error = connection.error.isNotEmpty ? connection.error : _sendError;
    final connecting =
        connection.isConnecting || (session == null && error.isEmpty);
    final hasOlder = session?.hasMoreOlder == true;
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              IconButton(
                tooltip: '返回聊天室列表',
                onPressed: widget.onBack,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              Expanded(
                child: Text(
                  widget.room.name,
                  style: TextStyle(
                    fontSize: AppTextSizes.title,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              Text(
                _stateLabel(connection),
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              InkWell(
                onTap: session == null ? null : _showMembers,
                borderRadius: BorderRadius.circular(AppRadii.sm),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xxs,
                    vertical: 2,
                  ),
                  child: Text(
                    '${session?.members.length ?? widget.room.members} 人',
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: session == null ? scheme.outline : scheme.primary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          if (error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Text(
                error,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.error,
                ),
              ),
            ),
          Expanded(
            child: connecting
                ? const Center(
                    child: AppLoadingIndicator(size: AppLoadingSize.md),
                  )
                : messages.isEmpty
                ? Center(
                    child: Text(
                      '还没有消息，说点什么吧',
                      style: TextStyle(color: scheme.outline),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.sm,
                    ),
                    itemCount: messages.length + (hasOlder ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (hasOlder && index == 0) {
                        final loading = session?.loadingOlder == true;
                        return Center(
                          child: loading
                              ? const Padding(
                                  padding: EdgeInsets.all(AppSpacing.xs),
                                  child: AppLoadingIndicator(
                                    size: AppLoadingSize.sm,
                                  ),
                                )
                              : TextButton(
                                  onPressed: session == null
                                      ? null
                                      : () => _loadOlder(session),
                                  child: const Text('加载更早消息'),
                                ),
                        );
                      }
                      final messageIndex = hasOlder ? index - 1 : index;
                      final message = messages[messageIndex];
                      final previous = messageIndex > 0
                          ? messages[messageIndex - 1]
                          : null;
                      final showDay =
                          previous == null ||
                          !_sameDay(previous.createdAt, message.createdAt);
                      final selfId = session?.self?.id ?? '';
                      final self =
                          selfId.isNotEmpty && message.from.id == selfId;
                      final seq = message.seq;
                      final readCount =
                          self &&
                              seq != null &&
                              message.sendState == ChatMessageSendState.sent
                          ? (session?.readCountFor(seq) ?? 0)
                          : 0;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          if (showDay)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: AppSpacing.xs,
                              ),
                              child: Center(
                                child: Text(
                                  _formatDay(message.createdAt),
                                  style: TextStyle(
                                    fontSize: AppTextSizes.caption,
                                    color: scheme.outline,
                                  ),
                                ),
                              ),
                            ),
                          _MessageBubble(
                            message: message,
                            self: self,
                            readCount: readCount,
                            onRetry: self && session != null
                                ? () => session.retryMessage(message.id)
                                : null,
                          ),
                        ],
                      );
                    },
                  ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _composer,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  decoration: const InputDecoration(
                    hintText: '发消息给这个聊天室…',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              FilledButton.icon(
                onPressed: connection.isConnected ? _send : null,
                icon: const Icon(Icons.send_rounded, size: 16),
                label: const Text('发送'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.self,
    this.readCount = 0,
    this.onRetry,
  });

  final ChatMessage message;
  final bool self;
  final int readCount;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final time = message.createdAt;
    final stamp =
        '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    return Align(
      alignment: self ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: AppSpacing.xs),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        constraints: const BoxConstraints(maxWidth: 520),
        decoration: BoxDecoration(
          color: self ? scheme.primaryContainer : scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(AppRadii.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                NameAvatar(
                  name: message.from.name,
                  avatar: message.from.avatar,
                  radius: 9,
                ),
                const SizedBox(width: AppSpacing.xxs),
                Text(
                  '${self ? '我' : message.from.name} · $stamp',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: self
                        ? scheme.onPrimaryContainer.withValues(alpha: 0.8)
                        : scheme.outline,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            SelectableText(
              message.text,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: self ? scheme.onPrimaryContainer : scheme.onSurface,
              ),
            ),
            if (self && message.sendState == ChatMessageSendState.sending)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xxs),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const AppLoadingIndicator(size: AppLoadingSize.xs),
                    const SizedBox(width: AppSpacing.xxs),
                    Text(
                      '发送中…',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onPrimaryContainer.withValues(alpha: 0.8),
                      ),
                    ),
                  ],
                ),
              ),
            if (self && message.sendState == ChatMessageSendState.failed)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xxs),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      message.sendError?.isNotEmpty == true
                          ? message.sendError!
                          : '发送失败',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.error,
                      ),
                    ),
                    if (onRetry != null)
                      TextButton(
                        onPressed: onRetry,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.xs,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('重试'),
                      ),
                  ],
                ),
              ),
            if (self && readCount > 0)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xxs),
                child: Text(
                  '$readCount 人已读',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onPrimaryContainer.withValues(alpha: 0.7),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
