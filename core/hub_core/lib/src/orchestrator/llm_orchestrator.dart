import 'dart:async';
import 'dart:convert';

import '../daemon/hub_event_bus.dart';
import '../daemon/hub_logger.dart';
import '../room/hub_bot_store.dart';
import '../room/hub_memory_store.dart';
import '../room/hub_room.dart';
import '../room/hub_run_store.dart';
import 'llm_client.dart';
import 'llm_config_store.dart';
import 'local_capability_bridge.dart';

/// Hub 侧 LLM Orchestrator（纯 Dart）：把原 `app_kit` 的 `ChatBotRunner` 编排下沉到主终端
/// daemon 内运行。
///
/// - 直接读取 [HubRoom] 的本地历史，本轮与后续轮次（多轮对话）都只依赖 `hub.db`；
/// - 工具循环：`remember` / `list_messages` / `list_members` 在 daemon 内完成，
///   依赖桌面解锁态或本机数据的工具经 [LocalCapabilityBridge] 调桌面 `PrimaryCtlService`；
/// - 模型直连，不经过云端服务器；云端不可达不影响基础对话；
/// - 运行结果落 `runs` 与 `messages` 并广播事件；失败时把明确错误作为机器人消息落库。
class LlmOrchestrator {
  LlmOrchestrator({
    required this.room,
    required this.memory,
    required this.bots,
    required this.configs,
    required this.runs,
    required this.events,
    HubLlmClient? llmClient,
    this.capabilityBridge,
    this.logger,
    DateTime Function()? clock,
    this.contextLimit = 20,
    this.maxIterations = 6,
    this.totalBudget = const Duration(seconds: 90),
    this.assistantAgent = HubLlmConfigStore.assistantAgent,
  }) : llm = llmClient ?? HttpHubLlmClient(),
       _ownsLlm = llmClient == null,
       _clock = clock ?? DateTime.now;

  final HubRoom room;
  final HubMemoryStore memory;
  final HubBotStore bots;
  final HubLlmConfigStore configs;
  final HubRunStore runs;
  final HubEventBus events;
  final HubLlmClient llm;
  final bool _ownsLlm;
  final LocalCapabilityBridge? capabilityBridge;
  final HubLogger? logger;
  final DateTime Function() _clock;
  final int contextLimit;
  final int maxIterations;
  final Duration totalBudget;
  final String assistantAgent;

  final Set<Future<void>> _inFlight = <Future<void>>{};
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// 等待所有在途运行结束（测试与优雅停止用）。
  Future<void> get idle async {
    while (_inFlight.isNotEmpty) {
      final pending = List<Future<void>>.of(_inFlight);
      await Future.wait<void>(
        pending.map((future) => future.catchError((Object _) {})),
      );
    }
  }

  void dispose() {
    _disposed = true;
    if (_ownsLlm) {
      llm.close();
    }
  }

  /// 处理一条新落库的消息：命中本地助手名册的 `@名字 指令` 时启动一次运行。
  ///
  /// 返回的 Future 在本次运行结束（成功或失败落库）后完成；调用方可不等待。
  Future<void> handleMessage(HubMessage message) {
    if (_disposed) {
      return Future<void>.value();
    }
    final trigger = _matchTrigger(message);
    if (trigger == null) {
      return Future<void>.value();
    }
    late final Future<void> task;
    // 延迟到微任务再启动：先让 `message.created` 广播/推送给所有订阅者，
    // 再产生 `bot.run.started` / 回复事件，保证事件流里用户消息先于助手运行。
    task =
        Future<void>.microtask(() {
          if (_disposed) {
            return Future<void>.value();
          }
          return _run(trigger.bot, trigger.instruction, message);
        }).whenComplete(() {
          _inFlight.remove(task);
        });
    _inFlight.add(task);
    return task;
  }

  ({HubBot bot, String instruction})? _matchTrigger(HubMessage message) {
    if (message.kind != 'text' || message.recalled) {
      return null;
    }
    if (message.text.trim().isEmpty) {
      return null;
    }
    final roster = bots.listBots();
    if (message.isBot || roster.any((bot) => bot.id == message.senderId)) {
      return null;
    }
    final mention = matchHubBotMention(message.text, roster);
    if (mention == null) {
      return null;
    }
    return (bot: mention.bot, instruction: mention.instruction);
  }

  String _scopeFor(HubMessage trigger) =>
      HubRoom.readScope(room: trigger.room, topicId: trigger.topicId);

  Future<void> _run(HubBot bot, String instruction, HubMessage trigger) async {
    final startedAt = _clock();
    final runId = room.newId('run');
    final replyId = 'msg_${bot.id}_${trigger.id}';
    final roomName = trigger.room.isEmpty ? 'lobby' : trigger.room;
    runs.start(
      runId: runId,
      botId: bot.id,
      requesterId: trigger.senderId,
      topicId: trigger.topicId,
      triggerMessageId: trigger.id,
      instruction: instruction,
    );
    events.emit('bot.run.started', <String, dynamic>{
      'runId': runId,
      'botId': bot.id,
      'botName': bot.name,
      'replyToId': trigger.id,
      'room': trigger.room,
      'topicId': trigger.topicId,
    });
    logger?.info(
      'LLM',
      'run 开始 run=$runId bot=${bot.id} trigger=${trigger.id} room=$roomName',
    );
    try {
      final config = configs.read(assistantAgent) ?? const HubLlmConfig();
      if (!config.isConfigured) {
        throw HubLlmException(
          config.keyLocked
              ? '模型密钥已锁定，请在桌面应用解锁保险箱后重试'
              : '模型服务未配置（缺少 API 地址或模型名）',
        );
      }
      final answer = await _generateReply(
        bot: bot,
        instruction: instruction,
        trigger: trigger,
        config: config,
        runId: runId,
        startedAt: startedAt,
      );
      if (_disposed) {
        return;
      }
      final trimmed = answer.trim();
      if (trimmed.isEmpty) {
        throw const HubLlmException('模型没有返回有效内容');
      }
      final reply = room.appendMessage(
        id: replyId,
        room: roomName,
        topicId: trigger.topicId,
        senderId: bot.id,
        senderName: bot.name,
        kind: 'bot',
        text: trimmed,
        meta: <String, dynamic>{
          'isBot': true,
          'botId': bot.id,
          'botName': bot.name,
          'replyToId': trigger.id,
          'runId': runId,
        },
      );
      runs.finish(runId, status: 'succeeded');
      final elapsedMs = _clock().difference(startedAt).inMilliseconds;
      events.emit('bot.run.finished', <String, dynamic>{
        'runId': runId,
        'botId': bot.id,
        'botName': bot.name,
        'replyToId': trigger.id,
        'replyMessageId': reply.id,
        'seq': reply.localSeq,
        'room': trigger.room,
        'topicId': trigger.topicId,
        'durationMs': elapsedMs,
      });
      logger?.info(
        'LLM',
        'run 完成 run=$runId bot=${bot.id} reply=${reply.id} '
            'seq=${reply.localSeq} 用时=${elapsedMs}ms',
      );
    } on Object catch (error, stackTrace) {
      if (_disposed) {
        return;
      }
      final text = _failureMessage(error);
      logger?.error(
        'LLM',
        'run 失败 run=$runId bot=${bot.id}：${_rawError(error)}',
        error: error,
        stackTrace: stackTrace,
      );
      runs.finish(runId, status: 'failed');
      HubMessage? reply;
      try {
        reply = room.appendMessage(
          id: replyId,
          room: roomName,
          topicId: trigger.topicId,
          senderId: bot.id,
          senderName: bot.name,
          kind: 'bot',
          text: text,
          meta: <String, dynamic>{
            'isBot': true,
            'botId': bot.id,
            'botName': bot.name,
            'replyToId': trigger.id,
            'runId': runId,
            'error': true,
          },
        );
      } on Object catch (appendError) {
        logger?.error('LLM', '写入失败提示消息失败：$appendError');
      }
      events.emit('bot.run.failed', <String, dynamic>{
        'runId': runId,
        'botId': bot.id,
        'botName': bot.name,
        'replyToId': trigger.id,
        'replyMessageId': reply?.id,
        'seq': reply?.localSeq,
        'room': trigger.room,
        'topicId': trigger.topicId,
        'error': _rawError(error),
        'message': text,
        'durationMs': _clock().difference(startedAt).inMilliseconds,
      });
    }
  }

  Future<String> _generateReply({
    required HubBot bot,
    required String instruction,
    required HubMessage trigger,
    required HubLlmConfig config,
    required String runId,
    required DateTime startedAt,
  }) async {
    final memoryBlock = memory.compile(scope: _scopeFor(trigger));
    final messages = <Map<String, dynamic>>[
      <String, dynamic>{
        'role': 'system',
        'content': _systemPrompt(bot, memoryBlock),
      },
      ..._historyMessages(trigger),
      <String, dynamic>{'role': 'user', 'content': instruction},
    ];
    final tools = _toolDefinitions(bot);
    for (var iteration = 0; iteration < maxIterations; iteration++) {
      final remaining = totalBudget - _clock().difference(startedAt);
      if (remaining <= Duration.zero) {
        throw const HubLlmException('模型调用超时（超过本轮总预算）');
      }
      final turn = await llm.completeWithTools(
        config: config,
        messages: messages,
        tools: tools,
        timeout: remaining,
      );
      if (!turn.hasToolCalls) {
        final content = (turn.content ?? '').trim();
        if (content.isEmpty) {
          throw const HubLlmException('模型没有返回有效内容');
        }
        return content;
      }
      messages.add(<String, dynamic>{
        'role': 'assistant',
        'content': turn.content ?? '',
        'tool_calls': <Map<String, dynamic>>[
          for (final call in turn.toolCalls)
            <String, dynamic>{
              'id': call.id,
              'type': 'function',
              'function': <String, dynamic>{
                'name': call.name,
                'arguments': jsonEncode(call.args),
              },
            },
        ],
      });
      for (final call in turn.toolCalls) {
        final output = await _executeTool(
          call: call,
          trigger: trigger,
          runId: runId,
        );
        messages.add(<String, dynamic>{
          'role': 'tool',
          'tool_call_id': call.id,
          'name': call.name,
          'content': output,
        });
      }
    }
    throw const HubLlmException('工具调用次数过多，请换个问法');
  }

  String _systemPrompt(HubBot bot, String memoryBlock) {
    final buffer = StringBuffer();
    if (bot.systemPrompt.trim().isNotEmpty) {
      buffer.writeln(bot.systemPrompt.trim());
    }
    buffer.writeln(
      '你只能看到主终端本地保存的最近聊天记录。如果用户问的时间范围超出可见窗口，'
      '请直接说明看不全，不要编造。',
    );
    buffer.writeln('回复会被广播到聊天室，保持简洁，不要复述整段上下文。');
    if (memoryBlock.isNotEmpty) {
      buffer.writeln();
      buffer.writeln(memoryBlock);
    }
    return buffer.toString().trim();
  }

  List<Map<String, dynamic>> _historyMessages(HubMessage trigger) {
    final page = room.listMessages(
      room: trigger.room.isEmpty ? 'lobby' : trigger.room,
      topicId: trigger.topicId,
      limit: contextLimit + 1,
    );
    final history = <HubMessage>[];
    for (final message in page.messages) {
      if (message.id == trigger.id || message.recalled) {
        continue;
      }
      if (message.kind != 'text' && message.kind != 'bot') {
        continue;
      }
      if (message.text.trim().isEmpty) {
        continue;
      }
      history.add(message);
    }
    while (history.length > contextLimit) {
      history.removeAt(0);
    }
    return <Map<String, dynamic>>[
      for (final message in history)
        <String, dynamic>{
          'role': message.isBot ? 'assistant' : 'user',
          'content': message.isBot
              ? message.text
              : (message.senderName.trim().isEmpty
                    ? message.text
                    : '${message.senderName.trim()}：${message.text}'),
        },
    ];
  }

  List<Map<String, dynamic>> _toolDefinitions(HubBot bot) {
    final enabled = bot.tools.isEmpty
        ? HubBot.defaultToolNames.toSet()
        : bot.tools.toSet();
    final definitions = <String, Map<String, dynamic>>{
      'remember': <String, dynamic>{
        'type': 'function',
        'function': <String, dynamic>{
          'name': 'remember',
          'description': '把用户明确要求长期记住的事实写入主终端本地长期记忆；scope 留空表示当前会话。',
          'parameters': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'text': <String, dynamic>{
                'type': 'string',
                'description': '要记住的事实',
              },
              'scope': <String, dynamic>{
                'type': 'string',
                'description': '可选的记忆作用域（如 room:lobby、topic:<id>）；留空表示当前会话',
              },
            },
            'required': <String>['text'],
          },
        },
      },
      'list_messages': <String, dynamic>{
        'type': 'function',
        'function': <String, dynamic>{
          'name': 'list_messages',
          'description': '读取主终端本地保存的当前聊天记录（时间升序，默认最近 20 条）。',
          'parameters': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'limit': <String, dynamic>{
                'type': 'integer',
                'description': '最多返回多少条（1-50）',
              },
            },
          },
        },
      },
      'list_members': <String, dynamic>{
        'type': 'function',
        'function': <String, dynamic>{
          'name': 'list_members',
          'description': '列出主终端本地名册里的机器人、主终端与已登记设备。',
          'parameters': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{},
          },
        },
      },
      'local_capability': <String, dynamic>{
        'type': 'function',
        'function': <String, dynamic>{
          'name': 'local_capability',
          'description':
              '调用主终端桌面应用提供的本机数据能力（如 diary.list、diary.search、reminders.list、tasks.list）。'
              '这些能力依赖桌面应用正在运行并已解锁；未运行或未解锁时会返回明确错误。',
          'parameters': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'command': <String, dynamic>{
                'type': 'string',
                'description': '桌面端控制端点命令名，如 diary.list',
              },
              'args': <String, dynamic>{
                'type': 'object',
                'description': '传给该命令的参数对象',
              },
              'confirmed': <String, dynamic>{
                'type': 'boolean',
                'description': '写操作是否已经得到用户确认',
              },
            },
            'required': <String>['command'],
          },
        },
      },
    };
    return <Map<String, dynamic>>[
      for (final name in enabled)
        if (definitions[name] != null) definitions[name]!,
    ];
  }

  Future<String> _executeTool({
    required HubLlmToolCall call,
    required HubMessage trigger,
    required String runId,
  }) async {
    try {
      switch (call.name) {
        case 'remember':
          final text = '${call.args['text'] ?? call.args['content'] ?? ''}'
              .trim();
          if (text.isEmpty) {
            return '错误：remember 缺少 text 参数';
          }
          final rawScope = call.args['scope'];
          final requestedScope = rawScope is String ? rawScope.trim() : '';
          final scope = requestedScope.isEmpty
              ? _scopeFor(trigger)
              : requestedScope;
          final entry = memory.add(scope: scope, text: text);
          events.emit('bot.tool.finished', <String, dynamic>{
            'runId': runId,
            'tool': call.name,
            'ok': true,
          });
          return '已记住：${entry.text}（scope=$scope）';
        case 'list_messages':
          final limit = _intArg(call.args['limit'], fallback: 20).clamp(1, 50);
          final page = room.listMessages(
            room: trigger.room.isEmpty ? 'lobby' : trigger.room,
            topicId: trigger.topicId,
            limit: limit,
          );
          if (page.messages.isEmpty) {
            return '当前聊天没有可见记录。';
          }
          final buffer = StringBuffer();
          for (final message in page.messages) {
            final sender = message.senderName.trim().isEmpty
                ? message.senderId
                : message.senderName.trim();
            if (message.recalled) {
              buffer.writeln('#${message.localSeq} $sender：（已撤回）');
            } else {
              buffer.writeln('#${message.localSeq} $sender：${message.text}');
            }
          }
          events.emit('bot.tool.finished', <String, dynamic>{
            'runId': runId,
            'tool': call.name,
            'ok': true,
          });
          return _truncate(buffer.toString().trim(), 6000);
        case 'list_members':
          final lines = <String>[
            for (final bot in bots.listBots())
              '- ${bot.name}（${bot.id}，Hub 本地助手）',
          ];
          final primary = room.db.readMeta('primary_terminal_id') ?? '';
          if (primary.isNotEmpty) {
            lines.add('- 主终端 $primary');
          }
          final deviceRows = room.db.raw.select(
            'SELECT name, terminal_id, platform, kind FROM devices '
            'ORDER BY name ASC',
          );
          for (final row in deviceRows) {
            lines.add(
              '- 设备 ${row['name']}（${row['terminal_id']}，${row['platform']}，${row['kind']}）',
            );
          }
          events.emit('bot.tool.finished', <String, dynamic>{
            'runId': runId,
            'tool': call.name,
            'ok': true,
          });
          return lines.join('\n');
        case 'local_capability':
          final command = '${call.args['command'] ?? ''}'.trim();
          if (command.isEmpty) {
            return '错误：local_capability 缺少 command 参数';
          }
          final rawArgs = call.args['args'];
          final args = rawArgs is Map
              ? rawArgs.map(
                  (Object? key, Object? value) =>
                      MapEntry<String, Object?>('$key', value),
                )
              : const <String, Object?>{};
          final confirmed = call.args['confirmed'] == true;
          final bridge = capabilityBridge;
          try {
            if (bridge == null) {
              throw LocalCapabilityException(
                LocalCapabilityFailure.notRunning,
                '主终端界面未运行，无法调用本机数据工具 $command；请打开并解锁桌面应用后重试',
                command: command,
              );
            }
            final result = await bridge.invoke(
              command,
              args: args,
              confirmed: confirmed,
            );
            events.emit('bot.tool.finished', <String, dynamic>{
              'runId': runId,
              'tool': call.name,
              'command': command,
              'ok': true,
            });
            return _truncate(jsonEncode(result), 6000);
          } on LocalCapabilityException catch (error) {
            events.emit('bot.tool.failed', <String, dynamic>{
              'runId': runId,
              'tool': call.name,
              'command': command,
              'failure': error.failure.name,
              'message': error.message,
            });
            return '错误：${error.message}';
          }
        default:
          // 名册之外的工具名一律拒绝，不给模型「临时扩权」的机会。
          return '错误：不可用的工具 ${call.name}';
      }
    } on Object catch (error) {
      return '工具执行失败：$error';
    }
  }

  static int _intArg(Object? raw, {required int fallback}) {
    if (raw is num) {
      return raw.toInt();
    }
    if (raw is String) {
      return int.tryParse(raw.trim()) ?? fallback;
    }
    return fallback;
  }

  static String _truncate(String text, int maxLength) {
    if (text.length <= maxLength) {
      return text;
    }
    return '${text.substring(0, maxLength)}…（已截断）';
  }

  String _failureMessage(Object error) {
    if (error is HubLlmException) {
      return '模型服务不可用：${error.message}';
    }
    if (error is LocalCapabilityException) {
      return error.message;
    }
    return '处理消息失败：$error';
  }

  String _rawError(Object error) {
    if (error is HubLlmException) {
      return error.message;
    }
    if (error is LocalCapabilityException) {
      return error.message;
    }
    return '$error';
  }
}
