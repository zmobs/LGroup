import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import '../../core/app_logger.dart';
import 'account_service.dart';
import 'cloud_session_factory.dart';

/// 共享聊天室（用户聊天室）单房间连接控制器。
///
/// 与云端主连接一样使用 [ChatSession]，但物理上仍是一条独立 WebSocket
/// （房间 `g_<roomId>`、`role=user`）。这里统一收口它的生命周期、日志、
/// 状态/错误传播与网络恢复，页面不再自己 new `ChatSession`。
class SharedRoomConnectionController extends ChangeNotifier {
  SharedRoomConnectionController(this._account);

  static const String _tag = 'SharedRoom';

  final AccountService _account;

  ChatSession? _session;
  SharedRoomInfo? _room;
  String _error = '';
  int _generation = 0;
  bool _disposed = false;
  DateTime? _lastActivityAt;
  DateTime? _lastConnectedAt;
  bool _wasConnected = false;
  String _terminalError = '';
  final Set<String> _autoRetriedFailedIds = <String>{};

  /// 登录失效等不可恢复错误（停止重连，页面据此回列表并提示）。
  bool get isTerminalError => _terminalError.isNotEmpty;

  DateTime? get lastActivityAt => _lastActivityAt;

  DateTime? get lastConnectedAt => _lastConnectedAt;

  /// 非致命服务端错误（发太快、消息被拒等）的一次性提示回调，由页面接 toast。
  void Function(String message)? onNotice;

  SharedRoomInfo? get room => _room;

  bool get hasActiveRoom => _room != null;

  ChatSession? get session => _session;

  List<ChatMessage> get messages => _session?.messages ?? const <ChatMessage>[];

  String get error => _error;

  ChatConnectionState get state =>
      _session?.state ?? ChatConnectionState.disconnected;

  bool get isConnected => _session?.isConnected ?? false;

  bool get isConnecting => state == ChatConnectionState.connecting;

  /// 进入一个共享房间。失败原因统一落进 [error]，不向页面抛异常。
  Future<void> open(SharedRoomInfo room) async {
    if (_disposed) {
      return;
    }
    final generation = ++_generation;
    await _closeSession(notify: false);
    _room = room;
    _error = '';
    _terminalError = '';
    _wasConnected = false;
    _autoRetriedFailedIds.clear();
    _notify();
    AppLogger.instance.info(_tag, '进入共享聊天室 room=${room.id}');

    String? access;
    try {
      access = await _account.ensureAccess();
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '获取共享聊天室访问凭据失败 room=${room.id}',
        error: error,
        stackTrace: stackTrace,
      );
      if (generation == _generation) {
        _error = error.message;
        _notify();
      }
      return;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        _tag,
        '获取共享聊天室访问凭据异常 room=${room.id}',
        error: error,
        stackTrace: stackTrace,
      );
      if (generation == _generation) {
        _error = '连接失败：$error';
        _notify();
      }
      return;
    }
    if (generation != _generation || _disposed) {
      return;
    }
    if (access == null || access.isEmpty) {
      _error = '请先登录';
      _notify();
      return;
    }
    if (_account.user == null) {
      _error = '请先登录';
      _notify();
      return;
    }

    final session = CloudChatSessionFactory.sharedRoomWithAuth(
      auth: _SharedRoomAuth(_account, room.id),
    );
    session.addListener(_handleSessionChanged);
    session.onServerNotice = (message) => onNotice?.call(message);
    _session = session;
    _notify();
    try {
      await session.connect();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        _tag,
        '连接共享聊天室异常 room=${room.id}',
        error: error,
        stackTrace: stackTrace,
      );
      if (generation == _generation && identical(_session, session)) {
        _error = '连接失败：$error';
        _notify();
      }
    }
  }

  /// 网络切换 / 睡眠唤醒 / 手动刷新；由统一网络监督器调用。
  Future<void> refresh({bool forceReconnect = false}) async {
    final session = _session;
    if (session == null || _disposed) {
      return;
    }
    if (forceReconnect) {
      session.reconnectNow();
      return;
    }
    session.notifyNetworkChanged();
    if (session.state == ChatConnectionState.disconnected && _room != null) {
      unawaited(session.connect());
    }
  }

  /// 离开当前共享房间并释放连接。
  Future<void> close() async {
    _generation++;
    final room = _room;
    _room = null;
    _error = '';
    _lastActivityAt = null;
    _lastConnectedAt = null;
    _terminalError = '';
    _wasConnected = false;
    _autoRetriedFailedIds.clear();
    await _closeSession(notify: false);
    if (room != null) {
      AppLogger.instance.info(_tag, '离开共享聊天室 room=${room.id}');
    }
    _notify();
  }

  Future<void> _closeSession({required bool notify}) async {
    final session = _session;
    _session = null;
    if (session != null) {
      session.removeListener(_handleSessionChanged);
      try {
        await session.disconnect();
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          _tag,
          '关闭共享聊天室连接失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
      session.dispose();
    }
    if (notify) {
      _notify();
    }
  }

  void _handleSessionChanged() {
    if (_disposed || _session == null) {
      return;
    }
    final session = _session!;
    final lastError = session.lastError ?? '';
    _lastActivityAt = DateTime.now();
    switch (session.state) {
      case ChatConnectionState.connected:
        _error = '';
        _lastConnectedAt = _lastActivityAt;
        if (!_wasConnected) {
          _wasConnected = true;
          _autoRetryFailed(session);
        }
      case ChatConnectionState.error:
        _wasConnected = false;
        _error = lastError.isNotEmpty ? lastError : '连接失败，请稍后重试';
        if (_isAuthExpiredMessage(_error)) {
          _terminalError = _error;
          unawaited(session.disconnect());
        }
      case ChatConnectionState.disconnected:
        _wasConnected = false;
        // 房间打开期间断线：有服务端/网络原因就展示，否则等自动重连，
        // 不把「刚发出 auth、尚未 ready」误判成失败。
        _error = lastError;
      case ChatConnectionState.connecting:
        break;
    }
    _notify();
  }

  static bool _isAuthExpiredMessage(String message) =>
      message.contains('请先登录') ||
      message.contains('登录已过期') ||
      message.contains('登录失效') ||
      message.contains('未登录');

  /// 重连成功后把断线前发送失败的自发消息自动重发一次；每条消息只自动重试一次。
  void _autoRetryFailed(ChatSession session) {
    if (isTerminalError) {
      return;
    }
    final selfId = session.self?.id ?? '';
    if (selfId.isEmpty) {
      return;
    }
    for (final message in List<ChatMessage>.of(session.messages)) {
      if (message.sendState != ChatMessageSendState.failed ||
          message.from.id != selfId ||
          _autoRetriedFailedIds.contains(message.id)) {
        continue;
      }
      _autoRetriedFailedIds.add(message.id);
      session.retryMessage(message.id);
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _generation++;
    final session = _session;
    _session = null;
    if (session != null) {
      session.removeListener(_handleSessionChanged);
      unawaited(session.disconnect());
      session.dispose();
    }
    super.dispose();
  }
}

/// 共享房间凭据源：每次连接/重连都重新取账号 access 与最新资料。
class _SharedRoomAuth implements ChatAuthProvider {
  _SharedRoomAuth(this._account, this._roomId);

  final AccountService _account;
  final String _roomId;

  @override
  Future<ChatCredentials?> load() async {
    final access = await _account.ensureAccess();
    if (access == null || access.isEmpty) {
      throw const AccountException('登录已过期，请重新登录');
    }
    final user = _account.user;
    if (user == null) {
      throw const AccountException('登录已过期，请重新登录');
    }
    return ChatCredentials(
      serverUrl: _account.serverUrl,
      terminalId: user.id,
      token: access,
      room: 'g_$_roomId',
      displayName: user.displayName,
      avatar: user.avatar,
    );
  }
}
