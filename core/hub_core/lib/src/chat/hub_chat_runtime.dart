import 'dart:async';

import '../daemon/control_endpoint.dart';
import '../daemon/control_server.dart';
import '../daemon/hub_daemon.dart';
import '../daemon/hub_event_bus.dart';
import '../daemon/hub_logger.dart';
import '../hub_paths.dart';
import '../orchestrator/llm_client.dart';
import '../orchestrator/llm_config_store.dart';
import '../orchestrator/llm_orchestrator.dart';
import '../orchestrator/local_capability_bridge.dart';
import '../room/hub_bot_store.dart';
import '../room/hub_memory_store.dart';
import '../room/hub_room.dart';
import '../room/hub_run_store.dart';
import '../storage/hub_database.dart';

/// P1 本机智能对话运行时：把 Room/Storage、记忆、本地助手名册、LLM Orchestrator 与
/// LocalCapabilityBridge 装配到 Hub daemon 上，并注册回环控制命令。
///
/// 全程同步命令走单写者 SQLite 事务；机器人运行在后台异步执行，结果落库并广播事件
/// （SSE `/v1/events`），不依赖云端或桌面 UI 存活。
class HubChatRuntime {
  HubChatRuntime({
    required this.paths,
    required this.db,
    HubEventBus? events,
    HubLlmClient? llmClient,
    LocalCapabilityBridge? capabilityBridge,
    HubLogger? logger,
    DateTime Function()? clock,
    int contextLimit = 20,
    int maxIterations = 6,
    Duration totalBudget = const Duration(seconds: 90),
    bool readOnly = false,
  }) : events = events ?? HubEventBus(),
       _clock = clock ?? DateTime.now,
       _readOnly = readOnly {
    final effectiveClock = _clock;
    configs = HubLlmConfigStore(paths.llmConfigFile);
    room = HubRoom(db, events: this.events, clock: effectiveClock);
    memory = HubMemoryStore(db, events: this.events, clock: effectiveClock);
    bots = HubBotStore(db, events: this.events, clock: effectiveClock);
    runs = HubRunStore(db, clock: effectiveClock);
    if (!readOnly) {
      runs.markInterrupted();
    }
    bridge =
        capabilityBridge ??
        LocalCapabilityBridge(dataDirectory: paths.dataDirectory);
    orchestrator = LlmOrchestrator(
      room: room,
      memory: memory,
      bots: bots,
      configs: configs,
      runs: runs,
      events: this.events,
      llmClient: llmClient,
      capabilityBridge: bridge,
      logger: logger,
      clock: effectiveClock,
      contextLimit: contextLimit,
      maxIterations: maxIterations,
      totalBudget: totalBudget,
    );
    _subscription = this.events.stream.listen(_onEvent);
  }

  final HubPaths paths;
  final HubDatabase db;
  final HubEventBus events;
  final DateTime Function() _clock;

  late final HubLlmConfigStore configs;
  late final HubRoom room;
  late final HubMemoryStore memory;
  late final HubBotStore bots;
  late final HubRunStore runs;
  late final LocalCapabilityBridge bridge;
  late final LlmOrchestrator orchestrator;

  late final StreamSubscription<Map<String, dynamic>> _subscription;
  final bool _readOnly;
  bool _disposed = false;
  bool get isDisposed => _disposed;

  /// P6：分身任务消息派发回调（由 HubDaemon 注入，复用 HubTaskEngine）。
  Future<void> Function(HubMessage message, HubTopic topic)?
  remoteAgentDispatcher;

  /// P3：controller 编排回调（单 Hub 内多步/多 bot run，由 HubDaemon 注入）。
  Future<void> Function(HubMessage message, HubTopic topic)?
  controllerDispatcher;

  /// 新消息落库后触发本地助手（`message.created` 事件驱动，不阻塞写入命令）。
  void _onEvent(Map<String, dynamic> event) {
    if (_disposed || _readOnly || event['type'] != 'message.created') {
      return;
    }
    final raw = event['message'];
    if (raw is! Map) {
      return;
    }
    final message = HubMessage.fromJson(Map<String, dynamic>.from(raw));
    if (message.isBot || message.kind != 'text') {
      return;
    }
    // P6/P3 分身任务：复杂主题消息直接派发给执行端 / controller run，
    // 不走本地助手编排。
    final topicId = message.topicId.trim();
    if (topicId.isNotEmpty) {
      final topic = room.getTopic(topicId);
      if (topic != null && topic.kind == 'complex') {
        if (topic.dialogMode == 'controller') {
          final dispatcher = controllerDispatcher;
          if (dispatcher != null) {
            unawaited(
              Future<void>.microtask(() => dispatcher(message, topic))
                  .catchError((Object error) {
                    events.emit('run.dispatch_failed', <String, dynamic>{
                      'topicId': topic.id,
                      'messageId': message.id,
                      'error': '$error',
                    });
                  }),
            );
            return;
          }
        } else if (topic.dialogMode == 'remote_agent' ||
            topic.appId.isNotEmpty) {
          final dispatcher = remoteAgentDispatcher;
          if (dispatcher != null) {
            unawaited(
              Future<void>.microtask(() => dispatcher(message, topic))
                  .catchError((Object error) {
                    events.emit('task.dispatch_failed', <String, dynamic>{
                      'topicId': topic.id,
                      'messageId': message.id,
                      'error': '$error',
                    });
                  }),
            );
            return;
          }
        }
      }
    }
    unawaited(orchestrator.handleMessage(message));
  }

  /// 等待所有在途机器人运行结束（测试用）。
  Future<void> get idle => orchestrator.idle;

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await _subscription.cancel();
    orchestrator.dispose();
  }

  /// 运行快照（挂到 `hub.status` 的 `chat` 字段）。
  Map<String, dynamic> status() => <String, dynamic>{
    'messages': room.messageCount(),
    'topics': room.listTopics().length,
    'bots': bots.listBots().length,
    'llm': configs.maskedStatus(),
  };

  /// 注册到 Hub daemon 的控制命令。
  late final Map<String, HubDaemonCommand> commands =
      <String, HubDaemonCommand>{
        'chat.message.send': _cmd(_sendMessage),
        'chat.history.list': _cmd(_historyList),
        'chat.message.update': _cmd(_messageUpdate),
        'chat.message.recall': _cmd(_messageRecall),
        'chat.topics.list': _cmd(_topicsList),
        'chat.topic.create': _cmd(_topicCreate),
        'chat.topic.update': _cmd(_topicUpdate),
        'chat.topic.archive': _cmd(_topicArchive),
        'chat.topic.rename': _cmd(_topicRename),
        'chat.read.mark': _cmd(_readMark),
        'chat.read.state': _cmd(_readState),
        'chat.bots.list': _cmd(_botsList),
        'chat.bot.upsert': _cmd(_botUpsert),
        'chat.bot.remove': _cmd(_botRemove),
        'chat.memory.list': _cmd(_memoryList),
        'chat.memory.add': _cmd(_memoryAdd),
        'chat.memory.remove': _cmd(_memoryRemove),
        'chat.memory.clear': _cmd(_memoryClear),
        'hub.llm.configure': _cmd(_llmConfigure),
        'hub.llm.status': _cmd(_llmStatus),
      };

  HubDaemonCommand _cmd(
    Map<String, dynamic> Function(
      Map<String, dynamic> args,
      HubControlInvoke invoke,
    )
    handler,
  ) {
    return (Map<String, dynamic> args, HubControlInvoke invoke) {
      try {
        return handler(args, invoke);
      } on HubRoomException catch (error) {
        throw HubControlException(
          error.code,
          error.message,
          statusCode: switch (error.code) {
            'not_found' => 404,
            'forbidden' => 403,
            _ => 400,
          },
        );
      } on ArgumentError catch (error) {
        throw HubControlException('invalid_args', '${error.message}');
      }
    };
  }

  static String _str(
    Map<String, dynamic> args,
    String key, {
    String fallback = '',
  }) {
    final value = args[key];
    if (value is String) {
      return value;
    }
    if (value == null) {
      return fallback;
    }
    return '$value';
  }

  static int _int(Map<String, dynamic> args, String key, {int fallback = 0}) {
    final value = args[key];
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value.trim()) ?? fallback;
    }
    return fallback;
  }

  static bool _bool(
    Map<String, dynamic> args,
    String key, {
    bool fallback = false,
  }) {
    final value = args[key];
    return value is bool ? value : fallback;
  }

  static Map<String, dynamic>? _map(Object? raw) {
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    return null;
  }

  static List<String> _stringList(Object? raw) {
    if (raw is! List) {
      return const <String>[];
    }
    return <String>[
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  }

  static String _lobby(String raw) {
    final value = raw.trim();
    return value.isEmpty ? 'lobby' : value;
  }

  // ---------------------------------------------------------------------------
  // 消息
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _sendMessage(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final text = _str(args, 'text');
    final file = _map(args['file']);
    final card = _map(args['card']);
    final interaction = _map(args['interaction']);
    final rawAttachments = args['attachments'];
    final attachments = rawAttachments is List
        ? <Map<String, dynamic>>[
            for (final item in rawAttachments)
              if (item is Map) Map<String, dynamic>.from(item),
          ]
        : null;
    if (text.trim().isEmpty &&
        file == null &&
        card == null &&
        interaction == null &&
        (attachments == null || attachments.isEmpty)) {
      throw const HubControlException('invalid_args', '消息内容不能为空');
    }
    final roomName = _lobby(_str(args, 'room', fallback: 'lobby'));
    final topicId = _str(args, 'topicId').trim();
    if (topicId.isNotEmpty && room.getTopic(topicId) == null) {
      throw HubControlException('not_found', '主题不存在：$topicId', statusCode: 404);
    }
    final senderId = _str(args, 'senderId').trim().isEmpty
        ? invoke.principalId
        : _str(args, 'senderId').trim();
    final senderName = _str(args, 'senderName').trim();
    final rawKind = _str(args, 'kind', fallback: 'text').trim();
    final kind = rawKind.isEmpty ? 'text' : rawKind;
    final id = _str(args, 'id').trim();
    final message = room.appendMessage(
      id: id.isEmpty ? null : id,
      room: roomName,
      topicId: topicId,
      senderId: senderId,
      senderName: senderName.isEmpty ? senderId : senderName,
      senderAvatar: _str(args, 'senderAvatar'),
      kind: kind,
      text: text,
      file: file,
      card: card,
      progress: _map(args['progress']),
      meta: _map(args['meta']),
      attachments: attachments,
      interaction: interaction,
      createdAtMs: args['createdAt'] is num
          ? (args['createdAt'] as num).toInt()
          : null,
      reqId: invoke.reqId,
    );
    return <String, dynamic>{
      'message': message.toJson(),
      'seq': message.localSeq,
      'localSeq': message.localSeq,
    };
  }

  Map<String, dynamic> _historyList(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final page = room.listMessages(
      room: _lobby(_str(args, 'room', fallback: 'lobby')),
      topicId: _str(args, 'topicId').trim(),
      afterSeq: _int(args, 'afterSeq'),
      beforeSeq: _int(args, 'beforeSeq'),
      limit: _int(args, 'limit', fallback: 50),
    );
    return page.toJson();
  }

  Map<String, dynamic> _messageUpdate(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final id = _str(args, 'id').trim();
    if (id.isEmpty) {
      throw const HubControlException('invalid_args', '缺少消息 id');
    }
    final updated = room.updateMessage(
      id,
      kind: args.containsKey('kind') ? _str(args, 'kind') : null,
      text: args.containsKey('text') ? _str(args, 'text') : null,
      file: _map(args['file']),
      card: _map(args['card']),
      progress: _map(args['progress']),
      meta: _map(args['meta']),
      interaction: _map(args['interaction']),
      reqId: invoke.reqId,
    );
    if (updated == null) {
      throw HubControlException('not_found', '消息不存在：$id', statusCode: 404);
    }
    return <String, dynamic>{'message': updated.toJson()};
  }

  Map<String, dynamic> _messageRecall(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final id = _str(args, 'id').trim();
    if (id.isEmpty) {
      throw const HubControlException('invalid_args', '缺少消息 id');
    }
    final byId = _str(args, 'byId').trim().isEmpty
        ? (_str(args, 'senderId').trim().isEmpty
              ? invoke.principalId
              : _str(args, 'senderId').trim())
        : _str(args, 'byId').trim();
    final message = room.recallMessage(id, byId: byId, reqId: invoke.reqId);
    return <String, dynamic>{'message': message.toJson()};
  }

  // ---------------------------------------------------------------------------
  // 主题
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _topicsList(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final includeArchived = _bool(args, 'includeArchived', fallback: true);
    final topics = room.listTopics(
      room: _str(args, 'room').trim(),
      includeArchived: includeArchived,
    );
    return <String, dynamic>{
      'topics': <Map<String, dynamic>>[for (final t in topics) t.toJson()],
    };
  }

  Map<String, dynamic> _topicCreate(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final name = _str(args, 'name').trim();
    if (name.isEmpty) {
      throw const HubControlException('invalid_args', '主题名称不能为空');
    }
    final id = _str(args, 'id').trim();
    final createdBy = _str(args, 'createdBy').trim().isEmpty
        ? invoke.principalId
        : _str(args, 'createdBy').trim();
    final topic = room.createTopic(
      id: id.isEmpty ? null : id,
      room: _lobby(_str(args, 'room', fallback: 'lobby')),
      name: name,
      kind: _str(args, 'kind', fallback: 'group').trim().isEmpty
          ? 'group'
          : _str(args, 'kind', fallback: 'group').trim(),
      dialogMode: _str(args, 'dialogMode'),
      instanceId: _str(args, 'instanceId'),
      appId: _str(args, 'appId'),
      actionId: _str(args, 'actionId'),
      projectId: _str(args, 'projectId'),
      scopeType: _str(args, 'scopeType'),
      scopeId: _str(args, 'scopeId'),
      invokeArgs: _map(args['invokeArgs']),
      createdBy: createdBy,
      participants: _stringList(args['participants']),
      seedSeq: args['seedSeq'] is num ? (args['seedSeq'] as num).toInt() : null,
    );
    return <String, dynamic>{'topic': topic.toJson()};
  }

  Map<String, dynamic> _topicUpdate(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final id = _topicIdArg(args);
    final rawName = args['name'];
    final rawParticipants = args['participants'];
    final topic = room.updateTopic(
      id,
      name: rawName is String ? rawName : null,
      appId: args.containsKey('appId') ? _str(args, 'appId') : null,
      actionId: args.containsKey('actionId') ? _str(args, 'actionId') : null,
      projectId: args.containsKey('projectId') ? _str(args, 'projectId') : null,
      scopeType: args.containsKey('scopeType') ? _str(args, 'scopeType') : null,
      scopeId: args.containsKey('scopeId') ? _str(args, 'scopeId') : null,
      invokeArgs: _map(args['invokeArgs']),
      participants: rawParticipants is List
          ? _stringList(rawParticipants)
          : null,
    );
    return <String, dynamic>{'topic': topic.toJson()};
  }

  Map<String, dynamic> _topicArchive(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final topic = room.archiveTopic(_topicIdArg(args), reqId: invoke.reqId);
    return <String, dynamic>{'topic': topic.toJson()};
  }

  Map<String, dynamic> _topicRename(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final id = _topicIdArg(args);
    final name = _str(args, 'name').trim();
    if (name.isEmpty) {
      throw const HubControlException('invalid_args', '主题名称不能为空');
    }
    final byId = _str(args, 'byId').trim().isEmpty
        ? invoke.principalId
        : _str(args, 'byId').trim();
    final topic = room.renameTopic(id, name, byId: byId, reqId: invoke.reqId);
    return <String, dynamic>{'topic': topic.toJson()};
  }

  static String _topicIdArg(Map<String, dynamic> args) {
    final id = _str(args, 'topicId').trim().isEmpty
        ? _str(args, 'id').trim()
        : _str(args, 'topicId').trim();
    if (id.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 topicId');
    }
    return id;
  }

  // ---------------------------------------------------------------------------
  // 已读
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _readMark(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final principal = _str(args, 'principalId').trim().isEmpty
        ? invoke.principalId
        : _str(args, 'principalId').trim();
    final state = room.markRead(
      principalId: principal,
      room: _str(args, 'room', fallback: 'lobby'),
      topicId: _str(args, 'topicId').trim(),
      seq: _int(args, 'seq'),
      reqId: invoke.reqId,
    );
    return <String, dynamic>{'state': state.toJson(), 'lastSeq': state.lastSeq};
  }

  Map<String, dynamic> _readState(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final principal = _str(args, 'principalId').trim().isEmpty
        ? invoke.principalId
        : _str(args, 'principalId').trim();
    final roomName = _str(args, 'room', fallback: 'lobby');
    final topicId = _str(args, 'topicId').trim();
    return <String, dynamic>{
      'states': <Map<String, dynamic>>[
        for (final state in room.readStates(principal)) state.toJson(),
      ],
      'lastSeq': room.getReadSeq(
        principalId: principal,
        room: roomName,
        topicId: topicId,
      ),
    };
  }

  // ---------------------------------------------------------------------------
  // 机器人名册
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _botsList(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    return <String, dynamic>{
      'bots': <Map<String, dynamic>>[
        for (final bot in bots.listBots()) bot.toJson(),
      ],
    };
  }

  Map<String, dynamic> _botUpsert(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final id = _str(args, 'id').trim();
    final name = _str(args, 'name').trim();
    if (id.isEmpty || name.isEmpty) {
      throw const HubControlException('invalid_args', '缺少助手 id 或 name');
    }
    final rawTools = args['tools'];
    final bot = bots.upsertBot(
      id: id,
      name: name,
      systemPrompt: _str(args, 'systemPrompt'),
      tools: rawTools is List ? _stringList(rawTools) : null,
      ownerTerminalId: _str(args, 'ownerTerminalId'),
    );
    return <String, dynamic>{'bot': bot.toJson()};
  }

  Map<String, dynamic> _botRemove(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final id = _str(args, 'id').trim();
    if (id.isEmpty) {
      throw const HubControlException('invalid_args', '缺少助手 id');
    }
    return <String, dynamic>{'removed': bots.removeBot(id)};
  }

  // ---------------------------------------------------------------------------
  // 长期记忆
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _memoryList(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final rawScope = args['scope'];
    final entries = memory.list(scope: rawScope is String ? rawScope : null);
    return <String, dynamic>{
      'entries': <Map<String, dynamic>>[for (final e in entries) e.toJson()],
    };
  }

  Map<String, dynamic> _memoryAdd(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final text = _str(args, 'text').trim();
    if (text.isEmpty) {
      throw const HubControlException('invalid_args', '记忆内容不能为空');
    }
    final entry = memory.add(scope: _str(args, 'scope'), text: text);
    return <String, dynamic>{'entry': entry.toJson()};
  }

  Map<String, dynamic> _memoryRemove(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final id = _str(args, 'id').trim();
    if (id.isEmpty) {
      throw const HubControlException('invalid_args', '缺少记忆 id');
    }
    return <String, dynamic>{'removed': memory.remove(id)};
  }

  Map<String, dynamic> _memoryClear(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final rawScope = args['scope'];
    final removed = memory.clear(scope: rawScope is String ? rawScope : null);
    return <String, dynamic>{'removed': removed};
  }

  // ---------------------------------------------------------------------------
  // 模型配置
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _llmConfigure(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    final updates = <String, HubLlmConfig>{};
    final rawAgents = args['agents'];
    if (rawAgents is Map) {
      for (final entry in rawAgents.entries) {
        if (entry.value is Map) {
          final agent = '${entry.key}'.trim();
          if (agent.isEmpty) {
            continue;
          }
          updates[agent] = _mergeConfig(
            agent,
            Map<String, dynamic>.from(entry.value as Map),
          );
        }
      }
    } else if (args['config'] is Map) {
      final agent = _str(
        args,
        'agent',
        fallback: HubLlmConfigStore.assistantAgent,
      ).trim();
      updates[agent] = _mergeConfig(
        agent,
        Map<String, dynamic>.from(args['config'] as Map),
      );
    } else {
      final agent = _str(
        args,
        'agent',
        fallback: HubLlmConfigStore.assistantAgent,
      ).trim();
      updates[agent] = _mergeConfig(agent, args);
    }
    if (updates.isEmpty) {
      throw const HubControlException('invalid_args', '缺少模型配置');
    }
    configs.writeAll(updates);
    return <String, dynamic>{'llm': configs.maskedStatus()};
  }

  HubLlmConfig _mergeConfig(String agent, Map<String, dynamic> raw) {
    final existing = configs.read(agent);
    final incoming = HubLlmConfig.fromJson(raw);
    if (raw.containsKey('apiKey')) {
      return incoming;
    }
    // 未带密钥字段时保留已保存的密钥，避免 UI 只改模型名把 Key 冲掉。
    return incoming.copyWith(apiKey: existing?.apiKey ?? '');
  }

  Map<String, dynamic> _llmStatus(
    Map<String, dynamic> args,
    HubControlInvoke invoke,
  ) {
    return <String, dynamic>{'llm': configs.maskedStatus()};
  }
}
