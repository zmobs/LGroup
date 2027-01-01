import 'dart:async';

import '../daemon/control_endpoint.dart';
import '../daemon/control_server.dart';
import '../daemon/hub_event_bus.dart';
import '../daemon/hub_logger.dart';
import '../link/hub_link_manager.dart';
import '../link/hub_peer_store.dart';
import '../roster/hub_device_store.dart';
import '../task/hub_task_engine.dart';
import '../task/hub_task_store.dart';
import 'hub_chat_runtime.dart';

/// 客户端（手机 / UI / CLI）经 HubLink 发来的业务帧分派器。
///
/// - 只处理 [HubLinkFrame] 来源为客户端链路的帧（按握手 profile / purpose /
///   trusted_peers.kind / devices.kind 判定，排除分身与 `task` 用途）；
/// - 业务写入统一走 [HubChatRuntime] 的 `chat.*` 命令（单写者事务 + 事件总线），
///   确认响应走 [HubTaskEngine.resolveConfirmation]，交互回答走
///   [HubTaskEngine.resolveInteraction]；
/// - 发送者身份强制取握手后的 peerId 与名册名称，不信任客户端自报字段；
/// - 房间/主题/确认/已读变化通过事件总线监听，经 `Future.microtask` 推迟后向所有
///   就绪的客户端链路广播，避免同步事件总线重入与回环。
class HubClientFrameDispatcher {
  HubClientFrameDispatcher({
    required this.linkManager,
    this.chatRuntime,
    this.taskEngine,
    this.peerStore,
    this.deviceStore,
    this.events,
    this.logger,
  }) {
    _eventSubscription = events?.stream.listen(_onEvent);
  }

  final HubLinkManager linkManager;
  final HubChatRuntime? chatRuntime;
  final HubTaskEngine? taskEngine;
  final HubPeerStore? peerStore;
  final HubDeviceStore? deviceStore;
  final HubEventBus? events;
  final HubLogger? logger;

  StreamSubscription<Map<String, dynamic>>? _eventSubscription;
  bool _disposed = false;

  /// 处理一条入站链路帧；非客户端 / 非业务帧直接忽略。
  Future<void> handleFrame(HubLinkFrame frame) async {
    if (_disposed) {
      return;
    }
    final readyLink = _resolveClientLink(frame);
    if (readyLink == null) {
      return;
    }
    final type = _str(frame.frame['type']);
    switch (type) {
      case 'message':
        await _handleMessage(frame);
      case 'history':
        await _handleHistory(frame);
      case 'topic_list':
        await _handleTopicList(frame);
      case 'topic_create':
        await _handleTopicCreate(frame);
      case 'read':
        await _handleRead(frame);
      case 'bot_confirm_response':
        await _handleConfirmResponse(frame);
      case 'bot_task_input':
        await _handleTaskInput(frame);
      default:
        // 其他服务（附件/任务/握手）消费的帧不在这里重复报错；其余未知帧
        // 回显请求关联字段后返回非致命 hub_error，不打断连接。
        if (!type.isEmpty && !_handledElsewhere(type)) {
          await _sendError(frame, 'bad_frame', '未知帧类型：$type');
        } else if (type.isEmpty) {
          await _sendError(frame, 'bad_frame', '缺少帧类型');
        }
        break;
    }
  }

  bool _handledElsewhere(String type) {
    if (type.startsWith('blob_') ||
        type.startsWith('hub_') ||
        type.startsWith('relay_')) {
      return true;
    }
    return const <String>{
      'bot_confirm_request',
      'bot_task_accepted',
      'bot_task_status',
      'bot_task_progress',
      'bot_task_result',
    }.contains(type);
  }

  /// 释放事件监听（daemon 停止时调用）。
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    final sub = _eventSubscription;
    _eventSubscription = null;
    if (sub != null) {
      await sub.cancel();
    }
  }

  // ---------------------------------------------------------------------------
  // 链路识别 / 身份
  // ---------------------------------------------------------------------------

  HubReadyLink? _resolveClientLink(HubLinkFrame frame) {
    for (final link in linkManager.readyLinks()) {
      if (link.peerId == frame.peerId && link.transport == frame.transport) {
        return _isClientLink(link) ? link : null;
      }
    }
    // 链路已断开/未就绪：不处理也不广播。
    return null;
  }

  bool _isClientLink(HubReadyLink link) => _isClientIdentity(
    peerId: link.peerId,
    profile: link.session.peerProfile,
    purpose: link.session.purpose,
  );

  bool _isClientIdentity({
    required String peerId,
    required Map<String, dynamic> profile,
    required String purpose,
  }) {
    final normalizedPurpose = purpose.trim().toLowerCase();
    if (normalizedPurpose.contains('task') ||
        normalizedPurpose == 'satellite') {
      return false;
    }
    final kinds = <String>[
      _str(profile['kind']).toLowerCase(),
      _str(peerStore?.find(peerId)?.kind).toLowerCase(),
      _str(deviceStore?.findByTerminalId(peerId)?.kind).toLowerCase(),
    ].where((kind) => kind.isNotEmpty).toList(growable: false);
    if (kinds.isEmpty) {
      return false;
    }
    const clientKinds = <String>{'mobile', 'ui', 'cli', 'client'};
    if (kinds.any((kind) => !clientKinds.contains(kind))) {
      return false;
    }
    return true;
  }

  String _senderName(HubLinkFrame frame) {
    final device = deviceStore?.findByTerminalId(frame.peerId);
    if (device != null && device.name.trim().isNotEmpty) {
      return device.name.trim();
    }
    final peer = peerStore?.find(frame.peerId);
    if (peer != null && peer.name.trim().isNotEmpty) {
      return peer.name.trim();
    }
    final profileName = _str(frame.profile['name']);
    if (profileName.isNotEmpty) {
      return profileName;
    }
    return frame.peerId;
  }

  // ---------------------------------------------------------------------------
  // 帧处理
  // ---------------------------------------------------------------------------

  Map<String, dynamic>? _invokeChat(
    HubLinkFrame frame,
    String command,
    Map<String, dynamic> args,
  ) {
    final runtime = chatRuntime;
    if (runtime == null) {
      return null;
    }
    final handler = runtime.commands[command];
    if (handler == null) {
      return null;
    }
    final reqId = _str(frame.frame['reqId']);
    final invoke = HubControlInvoke(
      command: command,
      args: args,
      principalId: frame.peerId,
      reqId: reqId.isEmpty ? null : reqId,
    );
    return handler(args, invoke);
  }

  Future<void> _handleMessage(HubLinkFrame linkFrame) async {
    final runtime = chatRuntime;
    if (runtime == null) {
      return;
    }
    try {
      final frame = linkFrame.frame;
      final payload = _messagePayload(frame);
      final reqId = _str(frame['reqId']);
      final args = <String, dynamic>{
        if (_str(payload['id']).isNotEmpty) 'id': _str(payload['id']),
        'text': payload['text'] is String ? payload['text'] : '',
        'room': _lobby(_str(payload['room'])),
        'topicId': _str(payload['topicId']),
        'senderId': linkFrame.peerId,
        'senderName': _senderName(linkFrame),
        'kind': _str(payload['kind']).isEmpty ? 'text' : _str(payload['kind']),
        if (_map(payload['file']) != null) 'file': _map(payload['file']),
        if (_map(payload['card']) != null) 'card': _map(payload['card']),
        if (_map(payload['progress']) != null)
          'progress': _map(payload['progress']),
        if (_map(payload['meta']) != null) 'meta': _map(payload['meta']),
        if (_map(payload['interaction']) != null)
          'interaction': _map(payload['interaction']),
        if (_mapList(payload['attachments']) != null)
          'attachments': _mapList(payload['attachments']),
        if (_intOrNull(payload['createdAt'] ?? payload['createdAtMs']) != null)
          'createdAt': _intOrNull(
            payload['createdAt'] ?? payload['createdAtMs'],
          ),
      };
      final result = _invokeChat(linkFrame, 'chat.message.send', args);
      if (result == null) {
        return;
      }
      final rawMessage = result['message'];
      final message = rawMessage is Map
          ? Map<String, dynamic>.from(rawMessage)
          : const <String, dynamic>{};
      final seqRaw = result['seq'] ?? result['localSeq'];
      final seq = seqRaw is num ? seqRaw.toInt() : 0;
      final messageId = _str(message['id']).isEmpty
          ? _str(payload['id'])
          : _str(message['id']);
      await _sendTo(linkFrame, <String, dynamic>{
        'type': 'message_ack',
        'id': messageId,
        'seq': seq,
        'localSeq': seq,
        if (reqId.isNotEmpty) 'reqId': reqId,
      });
    } on HubControlException catch (error) {
      await _sendError(linkFrame, error.code, error.message);
    } on Object catch (error) {
      logger?.warn('Hub', '处理客户端 message 帧失败：$error');
      await _sendError(linkFrame, 'bad_frame', '$error');
    }
  }

  Future<void> _handleHistory(HubLinkFrame linkFrame) async {
    final runtime = chatRuntime;
    if (runtime == null) {
      return;
    }
    try {
      final frame = linkFrame.frame;
      final room = _lobby(_str(frame['room']));
      final topicId = _str(frame['topicId']);
      final afterSeq = _int(frame['afterSeq'] ?? frame['after'], 0);
      final beforeSeq = _int(frame['before'] ?? frame['beforeSeq'], 0);
      final limit = _int(frame['limit'], 50);
      final result = _invokeChat(
        linkFrame,
        'chat.history.list',
        <String, dynamic>{
          'room': room,
          'topicId': topicId,
          'afterSeq': afterSeq,
          'beforeSeq': beforeSeq,
          'limit': limit,
        },
      );
      if (result == null) {
        return;
      }
      final rawMessages = result['messages'];
      final messages = rawMessages is List
          ? List<dynamic>.of(rawMessages)
          : const <dynamic>[];
      final latestRaw = result['latestSeq'];
      final latestSeq = latestRaw is num ? latestRaw.toInt() : 0;
      final hasMore = result['hasMore'] == true;
      final reqId = _str(frame['reqId']);
      await _sendTo(linkFrame, <String, dynamic>{
        'type': 'history',
        'room': room,
        'topicId': topicId,
        'messages': messages,
        'latestSeq': latestSeq,
        'hasMore': hasMore,
        'historyHasMore': hasMore,
        if (reqId.isNotEmpty) 'reqId': reqId,
      });
    } on HubControlException catch (error) {
      await _sendError(linkFrame, error.code, error.message);
    } on Object catch (error) {
      logger?.warn('Hub', '处理客户端 history 帧失败：$error');
      await _sendError(linkFrame, 'bad_frame', '$error');
    }
  }

  Future<void> _handleTopicList(HubLinkFrame linkFrame) async {
    final runtime = chatRuntime;
    if (runtime == null) {
      return;
    }
    try {
      final frame = linkFrame.frame;
      final includeArchived = frame['includeArchived'] is bool
          ? frame['includeArchived'] as bool
          : true;
      final result = _invokeChat(
        linkFrame,
        'chat.topics.list',
        <String, dynamic>{
          'room': _str(frame['room']),
          'includeArchived': includeArchived,
        },
      );
      if (result == null) {
        return;
      }
      final rawTopics = result['topics'];
      final topics = rawTopics is List
          ? List<dynamic>.of(rawTopics)
          : const <dynamic>[];
      final reqId = _str(frame['reqId']);
      await _sendTo(linkFrame, <String, dynamic>{
        'type': 'topic_list',
        'topics': topics,
        if (reqId.isNotEmpty) 'reqId': reqId,
      });
    } on HubControlException catch (error) {
      await _sendError(linkFrame, error.code, error.message);
    } on Object catch (error) {
      logger?.warn('Hub', '处理客户端 topic_list 帧失败：$error');
      await _sendError(linkFrame, 'bad_frame', '$error');
    }
  }

  Future<void> _handleTopicCreate(HubLinkFrame linkFrame) async {
    final runtime = chatRuntime;
    if (runtime == null) {
      return;
    }
    try {
      final frame = linkFrame.frame;
      final args = <String, dynamic>{
        'name': _str(frame['name']),
        'room': _lobby(_str(frame['room'])),
        'createdBy': linkFrame.peerId,
        if (_str(frame['id']).isNotEmpty) 'id': _str(frame['id']),
        if (frame['kind'] is String) 'kind': frame['kind'],
        if (frame['dialogMode'] is String) 'dialogMode': frame['dialogMode'],
        if (frame['instanceId'] is String) 'instanceId': frame['instanceId'],
        if (frame['appId'] is String) 'appId': frame['appId'],
        if (frame['actionId'] is String) 'actionId': frame['actionId'],
        if (frame['projectId'] is String) 'projectId': frame['projectId'],
        if (frame['scopeType'] is String) 'scopeType': frame['scopeType'],
        if (frame['scopeId'] is String) 'scopeId': frame['scopeId'],
        if (_map(frame['invokeArgs']) != null)
          'invokeArgs': _map(frame['invokeArgs']),
        if (frame['participants'] is List)
          'participants': frame['participants'],
        if (_intOrNull(frame['seedSeq']) != null)
          'seedSeq': _intOrNull(frame['seedSeq']),
      };
      // 成功时 HubRoom 发出 topic.created 事件，由事件监听统一广播
      // `topic_created` 与 `topics_updated`（含发起方）。
      final result = _invokeChat(linkFrame, 'chat.topic.create', args);
      if (result == null) {
        return;
      }
    } on HubControlException catch (error) {
      await _sendError(linkFrame, error.code, error.message);
    } on Object catch (error) {
      logger?.warn('Hub', '处理客户端 topic_create 帧失败：$error');
      await _sendError(linkFrame, 'bad_frame', '$error');
    }
  }

  Future<void> _handleRead(HubLinkFrame linkFrame) async {
    final runtime = chatRuntime;
    if (runtime == null) {
      return;
    }
    try {
      final frame = linkFrame.frame;
      final room = _lobby(_str(frame['room']));
      final topicId = _str(frame['topicId']);
      final lastSeq = _int(frame['lastSeq'] ?? frame['seq'], 0);
      final result = _invokeChat(linkFrame, 'chat.read.mark', <String, dynamic>{
        'principalId': linkFrame.peerId,
        'room': room,
        'topicId': topicId,
        'seq': lastSeq,
      });
      if (result == null) {
        return;
      }
      final state = result['state'] is Map
          ? Map<String, dynamic>.from(result['state'] as Map)
          : const <String, dynamic>{};
      final lastRaw = result['lastSeq'] ?? state['lastSeq'];
      final resolvedSeq = lastRaw is num ? lastRaw.toInt() : lastSeq;
      final reqId = _str(frame['reqId']);
      await _sendTo(linkFrame, <String, dynamic>{
        'type': 'read_ack',
        'room': room,
        if (topicId.isNotEmpty) 'topicId': topicId,
        'lastSeq': resolvedSeq,
        'state': state,
        if (reqId.isNotEmpty) 'reqId': reqId,
      });
    } on HubControlException catch (error) {
      await _sendError(linkFrame, error.code, error.message);
    } on Object catch (error) {
      logger?.warn('Hub', '处理客户端 read 帧失败：$error');
      await _sendError(linkFrame, 'bad_frame', '$error');
    }
  }

  Future<void> _handleConfirmResponse(HubLinkFrame linkFrame) async {
    final engine = taskEngine;
    if (engine == null) {
      return;
    }
    final frame = linkFrame.frame;
    final confirmIdRaw = frame['confirmId'] ?? frame['id'];
    final confirmId = _str(confirmIdRaw);
    if (confirmId.isEmpty) {
      await _sendError(linkFrame, 'invalid_args', '缺少 confirmId');
      return;
    }
    try {
      var botId = _str(frame['botId']);
      if (botId.isEmpty) {
        botId = _findBotIdByConfirmId(engine.store, confirmId);
      }
      if (botId.isEmpty) {
        await _sendError(linkFrame, 'not_found', '确认卡不存在：$confirmId');
        return;
      }
      final existing = engine.store.getConfirmation(
        botId: botId,
        confirmId: confirmId,
      );
      if (existing == null) {
        await _sendError(linkFrame, 'not_found', '确认卡不存在：$confirmId');
        return;
      }
      if (existing.status != 'pending') {
        // 重复响应只生效一次；直接回当前状态，不重复广播。
        await _sendTo(linkFrame, <String, dynamic>{
          'type': 'confirm_resolved',
          'confirmation': existing.toJson(),
        });
        return;
      }
      final approved = frame['approved'] == true;
      await engine.resolveConfirmation(
        botId: botId,
        confirmId: confirmId,
        approved: approved,
        resolvedBy: linkFrame.peerId,
      );
      // confirm.resolved 与确认卡 message.updated 事件由事件监听统一广播。
    } on Object catch (error) {
      logger?.warn('Hub', '处理客户端 bot_confirm_response 帧失败：$error');
      await _sendError(linkFrame, 'bad_frame', '$error');
    }
  }

  Future<void> _handleTaskInput(HubLinkFrame linkFrame) async {
    final engine = taskEngine;
    if (engine == null) {
      return;
    }
    final frame = linkFrame.frame;
    final taskId = _str(frame['taskId']);
    final interactionId = _str(frame['interactionId'] ?? frame['id']);
    final answer = _str(frame['answer']);
    final reqId = _str(frame['reqId']);
    if (taskId.isEmpty || interactionId.isEmpty) {
      await _sendError(linkFrame, 'invalid_args', '缺少 taskId 或 interactionId');
      return;
    }
    if (answer.trim().isEmpty) {
      await _sendError(linkFrame, 'invalid_args', '缺少 answer');
      return;
    }
    try {
      final task = engine.store.getTask(taskId);
      if (task == null) {
        await _sendError(linkFrame, 'not_found', '任务不存在：$taskId');
        return;
      }
      final existing = engine.store.getTaskInteraction(taskId, interactionId);
      if (existing == null) {
        await _sendError(linkFrame, 'not_found', '交互不存在：$interactionId');
        return;
      }
      // 身份强制取握手后的 peerId，忽略客户端自报的 byId/resolvedBy。
      final result = await engine.resolveInteraction(
        taskId: taskId,
        interactionId: interactionId,
        answer: answer,
        resolvedBy: linkFrame.peerId,
      );
      if (result == null) {
        await _sendError(linkFrame, 'not_found', '交互不存在：$interactionId');
        return;
      }
      await _sendTo(linkFrame, <String, dynamic>{
        'type': 'interaction_resolved',
        'taskId': taskId,
        'interactionId': interactionId,
        'status': result['status'],
        'answer': result['answer'] ?? '',
        'interaction': result,
        if (reqId.isNotEmpty) 'reqId': reqId,
      });
    } on HubTaskException catch (error) {
      await _sendError(linkFrame, error.code, error.message);
    } on Object catch (error) {
      logger?.warn('Hub', '处理客户端 bot_task_input 帧失败：$error');
      await _sendError(linkFrame, 'bad_frame', '$error');
    }
  }

  String _findBotIdByConfirmId(HubTaskStore store, String confirmId) {
    final rows = store.db.raw.select(
      'SELECT bot_id FROM confirmations WHERE confirm_id = ? '
      'ORDER BY created_at DESC LIMIT 1',
      <Object?>[confirmId],
    );
    if (rows.isEmpty) {
      return '';
    }
    return _str(rows.first['bot_id']);
  }

  // ---------------------------------------------------------------------------
  // 广播（事件总线驱动）
  // ---------------------------------------------------------------------------

  void _onEvent(Map<String, dynamic> event) {
    if (_disposed) {
      return;
    }
    final type = _str(event['type']);
    switch (type) {
      case 'message.created':
        final message = _map(event['message']);
        if (message == null) {
          return;
        }
        _scheduleBroadcast(<String, dynamic>{
          'type': 'message',
          'message': message,
        });
      case 'message.updated':
        final message = _map(event['message']);
        if (message == null) {
          return;
        }
        _scheduleBroadcast(<String, dynamic>{
          'type': 'message_update',
          'message': message,
        });
      case 'topic.created':
        final topic = _map(event['topic']);
        if (topic == null) {
          return;
        }
        _scheduleBroadcast(<String, dynamic>{
          'type': 'topic_created',
          'topic': topic,
        });
        _scheduleTopicList();
      case 'topic.updated':
        final topic = _map(event['topic']);
        if (topic == null) {
          return;
        }
        _scheduleBroadcast(<String, dynamic>{
          'type': 'topic_updated',
          'topic': topic,
        });
        _scheduleTopicList();
      case 'confirm.requested':
        final confirmation = _map(event['confirmation']);
        if (confirmation == null) {
          return;
        }
        _scheduleBroadcast(<String, dynamic>{
          'type': 'confirm_requested',
          'confirmation': confirmation,
        });
      case 'confirm.resolved':
        final confirmation = _map(event['confirmation']);
        if (confirmation == null) {
          return;
        }
        _scheduleBroadcast(<String, dynamic>{
          'type': 'confirm_resolved',
          'confirmation': confirmation,
        });
      case 'read.updated':
        _scheduleBroadcast(<String, dynamic>{
          'type': 'read_updated',
          'principalId': event['principalId'],
          'scope': event['scope'],
          'lastSeq': event['lastSeq'],
          'updatedAt': event['updatedAt'],
        });
    }
  }

  void _scheduleBroadcast(Map<String, dynamic> payload) {
    // HubEventBus 是同步广播：推迟到微任务避免在 emit 过程中重入。
    unawaited(
      Future<void>.microtask(() async {
        if (_disposed) {
          return;
        }
        await _broadcast(payload);
      }),
    );
  }

  void _scheduleTopicList() {
    final room = chatRuntime?.room;
    if (room == null) {
      return;
    }
    unawaited(
      Future<void>.microtask(() async {
        if (_disposed) {
          return;
        }
        try {
          final topics = <Map<String, dynamic>>[
            for (final topic in room.listTopics(includeArchived: true))
              topic.toJson(),
          ];
          await _broadcast(<String, dynamic>{
            'type': 'topics_updated',
            'topics': topics,
          });
        } on Object catch (error) {
          logger?.warn('Hub', '广播 topics_updated 失败：$error');
        }
      }),
    );
  }

  Future<void> _broadcast(Map<String, dynamic> payload) async {
    if (_disposed) {
      return;
    }
    final seenPeers = <String>{};
    for (final link in linkManager.readyLinks()) {
      if (!seenPeers.add(link.peerId)) {
        continue;
      }
      if (!_isClientLink(link)) {
        continue;
      }
      final sent = await linkManager.sendFrame(
        link.peerId,
        link.transport.name,
        payload,
      );
      if (!sent) {
        logger?.debug('Hub', '广播到客户端 ${link.peerId} 失败（链路已断开）');
      }
    }
  }

  Future<void> _sendTo(HubLinkFrame frame, Map<String, dynamic> payload) async {
    final sent = await linkManager.sendFrame(
      frame.peerId,
      frame.transport.name,
      payload,
    );
    if (!sent) {
      logger?.debug('Hub', '回帧到客户端 ${frame.peerId} 失败（链路已断开）');
    }
  }

  Future<void> _sendError(
    HubLinkFrame frame,
    String code,
    String message,
  ) async {
    await _sendTo(frame, <String, dynamic>{
      'type': 'hub_error',
      'code': code,
      'message': message,
      'fatal': false,
      ..._correlationFields(frame.frame),
    });
  }

  /// 回显客户端请求的关联字段，便于客户端按 reqId 精确回滚/提示；
  /// 缺省字段不写入，保持帧形状宽松兼容。
  static Map<String, dynamic> _correlationFields(Map<String, dynamic> frame) {
    final nested = _map(frame['message']);
    final fields = <String, dynamic>{};
    for (final key in const <String>[
      'reqId',
      'id',
      'interactionId',
      'taskId',
    ]) {
      var value = _str(frame[key]);
      if (value.isEmpty && nested != null) {
        value = _str(nested[key]);
      }
      if (value.isNotEmpty) {
        fields[key] = value;
      }
    }
    return fields;
  }

  // ---------------------------------------------------------------------------
  // 解析工具
  // ---------------------------------------------------------------------------

  static Map<String, dynamic> _messagePayload(Map<String, dynamic> frame) {
    final raw = frame['message'];
    if (raw is Map) {
      return <String, dynamic>{...frame, ...Map<String, dynamic>.from(raw)};
    }
    return frame;
  }

  static String _str(Object? raw) {
    if (raw is String) {
      return raw.trim();
    }
    if (raw is num || raw is bool) {
      return '$raw';
    }
    return '';
  }

  static int _int(Object? raw, int fallback) {
    final value = _intOrNull(raw);
    return value ?? fallback;
  }

  static int? _intOrNull(Object? raw) {
    if (raw is num) {
      return raw.toInt();
    }
    if (raw is String) {
      return int.tryParse(raw.trim());
    }
    return null;
  }

  static Map<String, dynamic>? _map(Object? raw) {
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    return null;
  }

  static List<Map<String, dynamic>>? _mapList(Object? raw) {
    if (raw is! List) {
      return null;
    }
    return <Map<String, dynamic>>[
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static String _lobby(String raw) {
    final value = raw.trim();
    return value.isEmpty ? 'lobby' : value;
  }
}
