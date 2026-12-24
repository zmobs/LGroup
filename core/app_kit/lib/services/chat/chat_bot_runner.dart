import 'dart:async';
import 'dart:convert';

import '../../core/app_logger.dart';
import '../../data/agent_memory_store.dart';
import '../../data/app_config.dart';
import '../../models/chat_models.dart';
import '../../models/llm_agent.dart';
import '../../models/llm_config.dart';
import '../apps/app_skill_service.dart';
import '../llm/llm_service.dart';
import '../memory/project_memory_compiler.dart';
import 'agent_memory.dart';
import 'agent_memory_distiller.dart';
import 'chat_service.dart';
import 'command_reviewer.dart';

/// 机器人可调用的工具。
///
/// 工具只在客户端本地执行（读已加载的消息、成员名册），P0 全部是只读操作。
abstract class BotTool {
  String get name;

  String get description;

  /// JSON Schema，直接塞进请求体的 `tools[].function.parameters`。
  Map<String, dynamic> get parameters;

  Future<String> execute(Map<String, dynamic> args, ChatService service);
}

/// 分身派发的客户端预检：返回拒绝原因，允许派发时返回空串。
///
/// 服务端才是权威（分身只接受主终端派发），这里提前拦一次，避免模型把
/// 「已被拒绝」当成「已派发」继续往下编。
String _dispatchDeniedReason(ChatService service, String botId) {
  for (final bot in service.bots) {
    if (bot.id != botId) {
      continue;
    }
    if (service.canDispatchTo(bot)) {
      return '';
    }
    return service.serverOwnerId.isEmpty
        ? '服务器尚未认领主终端，请先在主终端认领'
        : '只有主终端能给分身派发任务';
  }
  return '';
}

/// 写入一条长期记忆（显式「记住」）。默认不在 [defaultChatTools] 里，
/// 只有装配层显式传入 [AgentMemoryStore] 时才挂载，避免任何机器人自动扩权。
class RememberTool implements BotTool {
  const RememberTool(this.store, {this.scope = ''});

  final AgentMemoryStore store;

  /// 记忆归属范围：空为全局，或某个 bot id。
  final String scope;

  @override
  String get name => 'remember';

  @override
  String get description =>
      '把一条需要长期记住的事实写进记忆，下次对话仍会自动带上。'
      '只在用户明确要求记住某件事时调用，不要记录临时信息与聊天流水。';

  @override
  Map<String, dynamic> get parameters => <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'text': <String, dynamic>{
        'type': 'string',
        'description': '要记住的一句话事实，最多 240 字',
      },
    },
    'required': <String>['text'],
  };

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) async {
    final raw = args['text'];
    final text = raw is String ? raw.trim() : '';
    if (text.isEmpty) {
      return jsonEncode(<String, dynamic>{'ok': false, 'reason': 'empty'});
    }
    try {
      await store.remember(text: text, scope: scope, source: 'explicit');
      AppLogger.instance.info('AgentMemory', '写入长期记忆：scope=$scope');
      return jsonEncode(<String, dynamic>{'ok': true});
    } catch (error) {
      AppLogger.instance.warn('AgentMemory', '写入长期记忆失败', error: error);
      return jsonEncode(<String, dynamic>{'ok': false, 'reason': '$error'});
    }
  }
}

/// 最近聊天记录。只能看到客户端已加载的窗口，不是全部历史。
class ListMessagesTool implements BotTool {
  const ListMessagesTool({this.defaultLimit = 30});

  final int defaultLimit;

  @override
  String get name => 'list_messages';

  @override
  String get description => '获取当前群已加载的最近聊天记录（时间、作者、内容）。更早的记录可能没有加载。';

  @override
  Map<String, dynamic> get parameters => <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'limit': <String, dynamic>{'type': 'integer', 'description': '条数，最大 50'},
    },
  };

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) async {
    final rawLimit = args['limit'];
    final limit = (rawLimit is num ? rawLimit.toInt() : defaultLimit).clamp(
      1,
      50,
    );
    final usable = service.groupMessages
        .where(
          (message) =>
              !message.isSystem &&
              !message.recalled &&
              message.kind != ChatMessageKind.confirm,
        )
        .toList(growable: false);
    final start = usable.length > limit ? usable.length - limit : 0;
    return jsonEncode(<String, dynamic>{
      'loadedCount': usable.length,
      'hasMore': service.hasMoreGroupOlder || start > 0,
      'messages': <String>[
        for (final message in usable.sublist(start))
          '${_formatStamp(message.createdAt)} ${message.from.name}：${message.text}',
      ],
    });
  }
}

/// 当前在线的真人成员与机器人名册。
class ListMembersTool implements BotTool {
  const ListMembersTool();

  @override
  String get name => 'list_members';

  @override
  String get description => '获取当前在聊天室里的成员名单（真人 + 机器人）。';

  @override
  Map<String, dynamic> get parameters => <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{},
  };

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) async {
    return jsonEncode(<String, dynamic>{
      'members': <String>[for (final member in service.members) member.name],
      'bots': <String>[for (final bot in service.bots) bot.name],
    });
  }
}

/// 派发工具名。它是房间级能力，不写在 `BOT_DEFS` 的 `tools` 里。
const String kDispatchTaskToolName = 'dispatch_task';

/// 把任务派发给房间里的某台设备（结构化派发）。
///
/// 分身端没有大模型，只接受带 `actionId` 的任务；这里的设备名与动作枚举
/// 都来自服务端下发的 `device_status`，参数说明来自设备上报的能力 Schema。
class DispatchTaskTool implements BotTool {
  const DispatchTaskTool(
    this.service, {
    this.devices = const <ChatDeviceStatus>[],
    this.reviewer,
  });

  final ChatService service;

  /// 显式传入的设备快照；为空时读 [service] 的当前值。
  final List<ChatDeviceStatus> devices;

  /// 自动审批模式下的复核器；为空时只派发、不复核（服务端按需人工确认）。
  final Future<CommandReview> Function(CommandReviewRequest request)? reviewer;

  List<ChatDeviceStatus> get _usable =>
      (devices.isEmpty ? service.devices : devices)
          .where((device) => device.capabilities.isNotEmpty)
          .toList(growable: false);

  @override
  String get name => kDispatchTaskToolName;

  @override
  String get description {
    final lines = <String>[
      '把一条结构化任务派发给某台设备执行；设备执行完会把结果发回聊天室。',
      '只能派发下面列出的设备与动作，参数按动作说明填写；复杂的自然语言理解由你负责，'
          '设备端不会自己拆解需求。',
    ];
    for (final device in _usable) {
      final state = device.ready ? '就绪' : device.reasons.join('、');
      final platform = device.platform.trim();
      lines.add(
        '- 设备「${device.name}」'
        '${platform.isEmpty ? '' : '（平台 $platform）'}'
        '（$state）可派发的动作：',
      );
      for (final id in device.capabilities) {
        final spec = device.specFor(id);
        if (spec != null && !spec.supportsPlatform(platform)) {
          continue;
        }
        final params = spec == null || !spec.hasParameters
            ? ''
            : ' 参数：${jsonEncode(spec.parameters)}';
        final write =
            spec?.write == true || device.writeCapabilities.contains(id)
            ? '（写操作，设备上还需确认）'
            : '';
        final note = spec?.description ?? '';
        lines.add('  · $id$write${note.isEmpty ? '' : '：$note'}$params');
      }
    }
    return lines.join('\n');
  }

  @override
  Map<String, dynamic> get parameters {
    final deviceNames = <String>[for (final device in _usable) device.name];
    return <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'device': <String, dynamic>{
          'type': 'string',
          'enum': deviceNames,
          'description': '目标设备名，必须是上面列出的设备',
        },
        'action': <String, dynamic>{
          'type': 'string',
          'description': '动作 id，如 device.info、git.status',
        },
        'args': <String, dynamic>{
          'type': 'object',
          'description': '动作参数，键名按动作说明里的 parameters 填；没有参数就传空对象',
        },
        'script': <String, dynamic>{
          'type': 'string',
          'maxLength': 65536,
          'description':
              'runtime.run 的 JavaScript 脚本；其他动作不要传。'
              '脚本走独立字段，不占 args 的 4 KB 上限。',
        },
        'instruction': <String, dynamic>{
          'type': 'string',
          'description': '可选：一句话说明这次要做什么，便于在任务列表里辨认',
        },
      },
      'required': <String>['device', 'action'],
    };
  }

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) async {
    final deviceName = '${args['device'] ?? ''}'.trim();
    final actionId = '${args['action'] ?? ''}'.trim();
    ChatDeviceStatus? device;
    for (final item in _usable) {
      if (item.name == deviceName || item.terminalId == deviceName) {
        device = item;
        break;
      }
    }
    if (device == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'message': '未知设备：$deviceName',
        'devices': <String>[for (final item in _usable) item.name],
      });
    }
    if (!device.capabilities.contains(actionId)) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'message': '${device.name}没有开放能力：$actionId',
        'actions': device.capabilities,
      });
    }
    final actionSpec = device.specFor(actionId);
    if (actionSpec != null && !actionSpec.supportsPlatform(device.platform)) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'message':
            '${device.name}（${device.platform.trim().isEmpty ? '未知平台' : device.platform.trim()}）不支持动作：$actionId',
      });
    }
    if (!device.ready) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'message': '${device.name}现在不能接任务：${device.reasons.join('、')}',
      });
    }
    final rawArgs = args['args'];
    final instruction = '${args['instruction'] ?? ''}'.trim();
    final denied = _dispatchDeniedReason(service, device.botId);
    if (denied.isNotEmpty) {
      return jsonEncode(<String, dynamic>{'ok': false, 'message': denied});
    }
    final taskArgs = rawArgs is Map
        ? rawArgs.map((key, value) => MapEntry('$key', value))
        : const <String, dynamic>{};
    final script = '${args['script'] ?? ''}'.trim();
    final scriptMode = '${taskArgs['mode'] ?? ''}'.trim().toLowerCase();
    String verdict = '';
    String risk = '';
    String grade = '';
    String reviewReason = '';
    // runtime.run 的 read 模式由执行端硬性拒绝写 op，不需要再烧一次模型；
    // 其余只读动作也不会出确认卡，复核只对「可能写」的动作做。
    final runtimeRead = actionId == 'runtime.run' && scriptMode != 'write';
    final shouldReview =
        reviewer != null &&
        device.approvalMode == 'auto' &&
        device.isWriteAction(actionId) &&
        !runtimeRead;
    if (shouldReview) {
      // 脚本类写操作先向目标 daemon 要一份只读预检（编译 + ops/risks）；
      // 失败时把错误作为事实交给复核器，让它按「预检不可用」降级。
      Map<String, Object?> preflight = const <String, Object?>{};
      if (actionId == 'runtime.run' &&
          device.allowWriteAuto &&
          script.isNotEmpty &&
          device.capabilities.contains('runtime.check')) {
        final result = await service.requestPreflight(
          botId: device.botId,
          actionId: actionId,
          args: taskArgs,
          script: script,
          mode: scriptMode,
          timeout: const Duration(seconds: 8),
        );
        preflight = preflightFactsOf(result);
      }
      // 复核器拿到的参数里去掉 script：脚本正文单独给，避免在 prompt 里重复。
      final reviewArgs = Map<String, dynamic>.from(taskArgs)..remove('script');
      var review = await reviewer!(
        CommandReviewRequest(
          instruction: instruction.isEmpty
              ? '${device.name} 执行 $actionId'
              : instruction,
          targetName: device.name,
          actionId: actionId,
          args: reviewArgs,
          write: device.isWriteAction(actionId),
          sensitive: device.specFor(actionId)?.risk == 'sensitive',
          allowWriteAuto: device.allowWriteAuto,
          allowMediumAuto: device.allowMediumAuto,
          script: script,
          scriptMode: scriptMode,
          runtimePolicy: device.runtimePolicy,
          preflight: preflight,
        ),
      );
      // 客户端硬闸：L2/L3 或预演不可用时不允许自动放行；L2 需名额开关。
      review = enforceDryRunGrade(
        review,
        preflight,
        allowMediumAuto: device.allowMediumAuto,
      );
      if (review.isReject) {
        return jsonEncode(<String, dynamic>{
          'ok': false,
          'message':
              '复核器拒绝这次派发：${review.reason.isEmpty ? '风险不明确' : review.reason}',
        });
      }
      verdict = review.verdict;
      risk = review.risk;
      reviewReason = review.reason;
      // 确认卡上带一句预演摘要，告诉人「这次会改什么、能不能回滚」。
      final dry = preflight['dryRun'];
      grade = dry is Map ? '${dry['grade'] ?? ''}'.trim() : '';
      final summary = dry is Map ? '${dry['summary'] ?? ''}'.trim() : '';
      if (summary.isNotEmpty &&
          !review.isApprove &&
          !reviewReason.contains(summary)) {
        reviewReason = reviewReason.isEmpty
            ? '预演：$summary'
            : '$reviewReason；预演：$summary';
      }
    }
    final taskId = service.dispatchBotTask(
      botId: device.botId,
      actionId: actionId,
      args: taskArgs,
      instruction: instruction.isEmpty ? null : instruction,
      topicId: service.pinnedTopicId,
      script: script.isEmpty ? null : script,
      verdict: verdict,
      risk: risk,
      grade: grade,
      reviewReason: reviewReason,
    );
    if (taskId == null) {
      return jsonEncode(<String, dynamic>{'ok': false, 'message': '云端连接已断开'});
    }
    return jsonEncode(<String, dynamic>{
      'ok': true,
      'taskId': taskId,
      'device': device.name,
      'action': actionId,
      'message': '任务已派发，结果稍后由设备回复到聊天室；不要假装已经拿到结果。',
    });
  }
}

/// 一条 @mention 的命中结果。
class BotMention {
  const BotMention({required this.bot, required this.instruction});

  final ChatBotDef bot;
  final String instruction;
}

/// 在一段文本里找第一条命中名册的 @mention。
///
/// 只认名册里的名字（顺序与名册一致）；指令为空的 @ 不算命中。
BotMention? matchBotMention(String text, List<ChatBotDef> bots) {
  for (final bot in bots) {
    if (bot.name.isEmpty) {
      continue;
    }
    final pattern = RegExp('@${RegExp.escape(bot.name)}\\s*([\\s\\S]*)');
    final match = pattern.firstMatch(text);
    if (match == null) {
      continue;
    }
    final instruction = (match.group(1) ?? '').trim();
    if (instruction.isEmpty) {
      continue;
    }
    return BotMention(bot: bot, instruction: instruction);
  }
  return null;
}

/// 按名册声明的 `tools[]` 过滤可用工具，不在列表里的一律不给模型。
List<BotTool> toolsForBot(ChatBotDef bot, List<BotTool> registry) {
  final byName = <String, BotTool>{
    for (final tool in registry) tool.name: tool,
  };
  return <BotTool>[
    for (final id in bot.tools)
      if (byName[id] != null) byName[id]!,
  ];
}

/// 分段读取任务输出全文（大结果的分层第三层）。
///
/// 模型只在预览不足以回答时调用；每次最多 32KB，避免一次把上下文撑爆。
class TaskOutputTool implements BotTool {
  const TaskOutputTool();

  @override
  String get name => 'task_output';

  @override
  String get description => '按 offset/limit 分段读取某个任务的输出全文；预览已经够用时就不要调用。';

  @override
  Map<String, dynamic> get parameters => <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'taskId': <String, dynamic>{'type': 'string'},
      'offset': <String, dynamic>{'type': 'integer', 'description': '起始字符位置'},
      'limit': <String, dynamic>{'type': 'integer', 'description': '本次最多读取字符数'},
    },
    'required': <String>['taskId'],
  };

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) async {
    final taskId = '${args['taskId'] ?? ''}'.trim();
    if (taskId.isEmpty) {
      return jsonEncode(<String, dynamic>{'ok': false, 'message': '缺少 taskId'});
    }
    final offset = args['offset'] is num ? (args['offset'] as num).toInt() : 0;
    final limit = args['limit'] is num
        ? (args['limit'] as num).toInt().clamp(1, 32 * 1024)
        : 4096;
    final text = await service.readTaskOutput(
      taskId,
      offset: offset,
      limit: limit,
    );
    return jsonEncode(<String, dynamic>{
      'ok': true,
      'taskId': taskId,
      'offset': offset,
      'text': text,
      'hasMore': text.length == limit,
    });
  }
}

/// 按需加载应用技能全文（≤4KB）；短卡常驻在工具说明里，全文靠这个工具取。
class AppGuideTool implements BotTool {
  const AppGuideTool(this.skills);

  final AppSkillService skills;

  @override
  String get name => 'app.guide';

  @override
  String get description =>
      '获取某个应用技能的完整使用指南（参数细节、示例、限制）。'
      '只在短卡不足以填写参数时调用，一次一个应用。';

  @override
  Map<String, dynamic> get parameters => <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'app': <String, dynamic>{
        'type': 'string',
        'description': '应用 id，如 opencode / workbuddy',
      },
    },
    'required': <String>['app'],
  };

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) async {
    final appId = '${args['app'] ?? ''}'.trim();
    final skill = skills.skill(appId);
    if (skill == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'message': '没有应用技能：$appId',
        'available': <String>[for (final item in skills.skills) item.appId],
      });
    }
    return jsonEncode(<String, dynamic>{
      'ok': true,
      'app': skill.appId,
      'version': skill.version,
      'guide': skill.guide,
      'source': skill.source,
    });
  }
}

/// 应用维度动态工具：每个技能一个工具，动作与参数摘要来自 skill.json。
///
/// 只在目标设备已安装该应用时暴露；未安装就不给模型编参数的机会。
class SkillDispatchTool implements BotTool {
  const SkillDispatchTool(
    this.skill,
    this.service,
    this.skillService, {
    this.devices = const <ChatDeviceStatus>[],
    this.installed = false,
  });

  final AppSkill skill;
  final ChatService service;
  final AppSkillService skillService;
  final List<ChatDeviceStatus> devices;
  final bool installed;

  bool get _usable => installed && skill.actions.isNotEmpty;

  @override
  String get name => 'app_${skill.appId}';

  @override
  String get description {
    if (!installed) {
      return '${skill.name}：目标设备未安装，不能派发。';
    }
    final summary = skillService.shortCard(skill, installed: installed);
    return '$summary 需要更多参数细节时先调 app.guide(app=${skill.appId})。'
        '派发后立即返回 taskId，结果异步回填。';
  }

  @override
  Map<String, dynamic> get parameters {
    final deviceNames = <String>[
      for (final device in devices)
        if (device.capabilities.any(
          (id) =>
              skill.actions.any((action) => action.id == id) &&
              (device.specFor(id)?.supportsPlatform(device.platform) ?? true),
        ))
          device.name,
    ];
    final action = skill.actions.first;
    return <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'device': <String, dynamic>{
          'type': 'string',
          'enum': deviceNames,
          'description': '目标设备名',
        },
        'action': <String, dynamic>{
          'type': 'string',
          'enum': <String>[for (final item in skill.actions) item.id],
        },
        'args': action.parameters,
      },
      'required': <String>['device', 'action', 'args'],
    };
  }

  @override
  Future<String> execute(Map<String, dynamic> args, ChatService service) async {
    if (!_usable) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'message': '${skill.name}在目标设备上不可用',
      });
    }
    final deviceName = '${args['device'] ?? ''}'.trim();
    final actionId = '${args['action'] ?? ''}'.trim();
    AppSkillAction? action;
    for (final item in skill.actions) {
      if (item.id == actionId) {
        action = item;
        break;
      }
    }
    ChatDeviceStatus? device;
    for (final item in devices) {
      if (item.name == deviceName || item.terminalId == deviceName) {
        device = item;
        break;
      }
    }
    if (action == null || device == null) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'message': '未知设备或动作：$deviceName / $actionId',
      });
    }
    if (!device.capabilities.contains(action.id)) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'message': '${device.name}没有开放${action.id}',
      });
    }
    final skillSpec = device.specFor(action.id);
    if (skillSpec != null && !skillSpec.supportsPlatform(device.platform)) {
      return jsonEncode(<String, dynamic>{
        'ok': false,
        'message':
            '${device.name}（${device.platform.trim().isEmpty ? '未知平台' : device.platform.trim()}）不支持动作：${action.id}',
      });
    }
    final rawArgs = args['args'];
    final denied = _dispatchDeniedReason(service, device.botId);
    if (denied.isNotEmpty) {
      return jsonEncode(<String, dynamic>{'ok': false, 'message': denied});
    }
    final taskId = service.dispatchBotTask(
      botId: device.botId,
      actionId: action.id,
      appId: skill.appId,
      topicId: service.pinnedTopicId,
      args: rawArgs is Map
          ? rawArgs.map((key, value) => MapEntry('$key', value))
          : const <String, dynamic>{},
    );
    if (taskId == null) {
      return jsonEncode(<String, dynamic>{'ok': false, 'message': '云端未连接'});
    }
    return jsonEncode(<String, dynamic>{
      'ok': true,
      'taskId': taskId,
      'app': skill.appId,
      'action': action.id,
      'message': '已派发，结果稍后回填；不要假装已经拿到结果。',
    });
  }
}

/// 按技能仓库生成有界工具集：短卡常驻、全文按需、每个应用一个派发工具。
List<BotTool> skillTools(AppSkillService skills, ChatService service) {
  final tools = <BotTool>[AppGuideTool(skills)];
  for (final skill in skills.skills) {
    if (skill.actions.isEmpty) {
      continue;
    }
    final capableDevices = service.devices.where(
      (device) => device.capabilities.any(
        (id) =>
            skill.actions.any((action) => action.id == id) &&
            (device.specFor(id)?.supportsPlatform(device.platform) ?? true),
      ),
    );
    tools.add(
      SkillDispatchTool(
        skill,
        service,
        skills,
        devices: capableDevices.toList(growable: false),
        installed: capableDevices.isNotEmpty,
      ),
    );
  }
  return tools;
}

/// 设备助手默认具备的聊天工具：读已加载的聊天记录与成员名册。
///
/// 这组工具属于「房间级」，与 `BotCapabilities` 的「本机动作」是两组能力；
/// 设备助手默认两组都开，本地静态 bot 只开聊天工具。
const List<BotTool> defaultChatTools = <BotTool>[
  ListMessagesTool(),
  ListMembersTool(),
  TaskOutputTool(),
];

/// 远程助手可用的工具：聊天工具按 [ChatBotDef.tools] 过滤，再并上本机能力工具。
///
/// 聊天工具在 owner 的常驻代理上读它已加载的聊天窗口，能力工具才碰设备；
/// 不能只走 [toolsForBot]（会把能力工具全过滤掉），也不能把能力工具交给本地路径。
List<BotTool> toolsForRemoteBot(
  ChatBotDef bot, {
  required List<BotTool> chatTools,
  required List<BotTool> capabilityTools,
}) {
  final merged = <BotTool>[];
  final seen = <String>{};
  for (final tool in <BotTool>[
    ...toolsForBot(bot, chatTools),
    ...capabilityTools,
  ]) {
    if (seen.add(tool.name)) {
      merged.add(tool);
    }
  }
  return merged;
}

/// 把公告里的对话历史整理成 prompt 片段。
///
/// [skipTailText] 是本次触发的那条消息：它已经作为 user 指令单独传入，
/// 不再重复塞进上下文。
String buildBotContext(
  List<ChatMessage> messages, {
  int limit = 20,
  String skipTailText = '',
}) {
  final usable = messages
      .where(
        (message) =>
            !message.isSystem &&
            !message.recalled &&
            message.kind != ChatMessageKind.confirm,
      )
      .toList(growable: false);
  var end = usable.length;
  if (skipTailText.isNotEmpty &&
      end > 0 &&
      usable[end - 1].text.trim() == skipTailText.trim()) {
    end -= 1;
  }
  final start = end > limit ? end - limit : 0;
  return <String>[
    for (final message in usable.sublist(start, end))
      '${_formatStamp(message.createdAt)} ${message.from.name}：${message.text}',
  ].join('\n');
}

/// 一次 @机器人 的执行器：组装上下文 → 多轮工具调用 → 回传结果。
///
/// 生命周期与聊天页一致：页面销毁（[ChatService] dispose）后不再写回界面。
class ChatBotRunner {
  ChatBotRunner({
    required this.service,
    LlmService? llm,
    Future<LlmConfig?> Function()? configLoader,
    List<BotTool>? tools,
    this.contextLimit = 20,
    this.maxIterations = 3,
    this.requestTimeout = const Duration(seconds: 25),
    this.totalBudget = const Duration(seconds: 75),
    this.memoryCompiler,
    this.memoryScope = '',
    this.memoryDistiller,
    this.projectMemoryCompiler,
    this.projectMemoryId = '',
  }) : _llm = llm ?? LlmService(),
       _ownsLlm = llm == null,
       _configLoader =
           configLoader ??
           (() => AppConfig.instance.readLlmAgentConfig(LlmAgentId.chat)),
       _tools = tools ?? defaultChatTools;

  final ChatService service;
  final LlmService _llm;
  final bool _ownsLlm;
  final Future<LlmConfig?> Function() _configLoader;
  final List<BotTool> _tools;

  /// 上下文里带多少条最近消息。
  final int contextLimit;

  /// 最多几轮工具调用。
  final int maxIterations;

  /// 单次请求超时。
  final Duration requestTimeout;

  /// 从触发到回传的整体预算。
  final Duration totalBudget;

  /// 长期记忆编译器。为空时不注入记忆，行为与改造前完全一致。
  final AgentMemoryCompiler? memoryCompiler;

  /// 本次对话的记忆归属范围（通常是 bot id）；空为全局记忆。
  final String memoryScope;

  /// 会话结束后的自动提炼器。为空或预筛不命中时不触发，不影响对话。
  final AgentMemoryDistiller? memoryDistiller;

  /// 工程记忆编译器。为空或 [projectMemoryId] 为空时不注入。
  final ProjectMemoryCompiler? projectMemoryCompiler;

  /// 本次对话 / 任务关联的云端工程 id（`pj_xxx`）；空表示没有工程上下文。
  final String projectMemoryId;

  /// 处理一次触发。所有失败路径都会清掉占位并通过 [onError] 提示，不往群里发错误。
  Future<void> run({
    required ChatBotDef bot,
    required String instruction,
    required String replyToId,
    void Function(String message)? onError,
  }) async {
    if (service.isClosed || !service.isConnected) {
      return;
    }
    final LlmConfig? config;
    try {
      config = await _configLoader();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ChatBot',
        '读取大模型配置失败',
        error: error,
        stackTrace: stackTrace,
      );
      onError?.call('读取大模型配置失败');
      _closeLlm();
      return;
    }
    if (config == null || !config.isConfigured) {
      onError?.call(
        config?.keyLocked == true ? '大模型 Key 已锁定，请先解锁保险箱' : '尚未配置大模型，无法使用机器人',
      );
      _closeLlm();
      return;
    }
    if (service.isClosed) {
      _closeLlm();
      return;
    }

    service.showBotThinking(bot, replyToId);
    final startedAt = DateTime.now();
    try {
      final text = await _generate(
        bot,
        instruction,
        config,
      ).timeout(totalBudget);
      if (service.isClosed) {
        return;
      }
      service.clearBotThinking(bot.id, replyToId);
      if (text.trim().isEmpty) {
        onError?.call('机器人没有给出回答');
        return;
      }
      final reply = text.trim();
      service.sendBotResponse(botId: bot.id, replyToId: replyToId, text: reply);
      // 会话结束后的自动提炼：预筛命中才额外调一次大模型，且完全异步，
      // 不阻塞本轮回执；distiller 持有独立 LLM，不受下面 _closeLlm 影响。
      final distiller = memoryDistiller;
      if (distiller != null &&
          AgentMemoryDistiller.shouldDistill(instruction)) {
        unawaited(
          distiller
              .distill(
                instruction: instruction,
                reply: reply,
                scope: memoryScope,
              )
              .catchError((Object error, StackTrace stack) {
                AppLogger.instance.warn(
                  'AgentMemory',
                  '后台自动提炼异常',
                  error: error,
                  stackTrace: stack,
                );
                return 0;
              }),
        );
      }
      AppLogger.instance.info(
        'ChatBot',
        '机器人回复完成：${bot.id}，耗时 ${DateTime.now().difference(startedAt).inMilliseconds}ms',
      );
    } on TimeoutException {
      _fail(bot, replyToId, '机器人响应超时，请稍后再试', onError);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ChatBot',
        '机器人执行失败：${bot.id}',
        error: error,
        stackTrace: stackTrace,
      );
      _fail(bot, replyToId, '机器人没处理好：$error', onError);
    } finally {
      _closeLlm();
    }
  }

  /// 只关闭自己创建的 [LlmService]；外部传入的由调用方负责。
  void _closeLlm() {
    if (_ownsLlm) {
      _llm.close();
    }
  }

  void _fail(
    ChatBotDef bot,
    String replyToId,
    String message,
    void Function(String message)? onError,
  ) {
    if (service.isClosed) {
      return;
    }
    service.clearBotThinking(bot.id, replyToId);
    onError?.call(message);
  }

  /// 为远程任务生成回复：上下文由服务端随任务下发，不依赖本地消息窗口。
  ///
  /// 只返回文本，不写任何 UI 占位、不直接回传消息——状态与广播由
  /// `RemoteBotAgent` 负责，服务端才能校验 owner 与 taskId。
  ///
  /// 工具由 [toolsForRemoteBot] 合并好：聊天工具按 `bot.tools` 过滤，能力工具由
  /// `BotCapabilities.toolsFor` 按 `capabilities` 过滤。这里不能再按 `bot.tools`
  /// 过滤一次，否则能力工具会被整组清空。
  Future<String> generateForRemoteTask({
    required ChatBotDef bot,
    required String instruction,
    required List<String> context,
    required LlmConfig config,
  }) {
    if (_tools.isEmpty) {
      // 有聊天工具或能力的设备不会走到这里；留下日志，避免下次又只能靠模型的话反推。
      AppLogger.instance.warn(
        'ChatBot',
        '远程任务没有可用工具：bot=${bot.id}，'
            'chatTools=${bot.tools.join(',')}，'
            'capabilities=${bot.capabilities.join(',')}',
      );
    }
    return _generateWithPrompt(
      instruction: instruction,
      config: config,
      tools: _tools,
      systemPrompt: _remoteSystemPrompt(bot, context),
      source: '设备助手',
    );
  }

  /// 主终端设备代理循环：工具集由调用方给定，没有工具调用即视为给出结论。
  ///
  /// 与 [generateForRemoteTask] 的区别只在 system prompt：那边是「设备自己
  /// 回答」，这边是「主终端调度远端设备、边看结果边决定下一步」。
  Future<String> generateForAgentRun({
    required String instruction,
    required String systemPrompt,
    required LlmConfig config,
  }) {
    return _generateWithPrompt(
      instruction: instruction,
      config: config,
      tools: _tools,
      systemPrompt: systemPrompt,
      source: '主终端设备代理',
    );
  }

  Future<String> _generate(
    ChatBotDef bot,
    String instruction,
    LlmConfig config,
  ) {
    // 派发是房间级能力，不写在 BOT_DEFS 的 tools 里；设备在线时才给模型。
    final tools = toolsForBot(bot, _tools);
    for (final tool in _tools) {
      if (tool.name == kDispatchTaskToolName &&
          !tools.any((item) => item.name == tool.name)) {
        tools.add(tool);
      }
    }
    return _generateWithPrompt(
      instruction: instruction,
      config: config,
      tools: tools,
      systemPrompt: _systemPrompt(bot, instruction),
      source: '聊天室机器人',
    );
  }

  /// 把长期记忆附加到 system prompt；读取失败时静默降级，不影响对话。
  ///
  /// 两层记忆互不影响：bot 记忆按 `memoryScope` 取，工程记忆按
  /// `projectMemoryId` 取；任何一层失败都只丢那一层。
  Future<String> _withMemory(String prompt) async {
    var resolved = prompt;
    final compiler = memoryCompiler;
    if (compiler != null) {
      try {
        final section = await compiler.compile(scope: memoryScope);
        if (section.isNotEmpty) {
          resolved = '$resolved\n\n$section';
        }
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'AgentMemory',
          '注入长期记忆失败，按原 prompt 继续',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    final projectCompiler = projectMemoryCompiler;
    final projectId = projectMemoryId.trim();
    if (projectCompiler != null && projectId.isNotEmpty) {
      try {
        final section = await projectCompiler.compile(projectId: projectId);
        if (section.isNotEmpty) {
          resolved = '$resolved\n\n$section';
        }
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'ProjectMemory',
          '注入工程记忆失败，按原 prompt 继续：$projectId',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    return resolved;
  }

  Future<String> _generateWithPrompt({
    required String instruction,
    required LlmConfig config,
    required List<BotTool> tools,
    required String systemPrompt,
    required String source,
  }) async {
    final resolvedPrompt = await _withMemory(systemPrompt);
    // 没有可用工具时退回普通对话，避免部分模型对空 tools 直接报错。
    if (tools.isEmpty) {
      AppLogger.instance.debug('ChatBot', '$source：本次没有可用工具，按普通对话请求');
      return _llm.complete(
        config: config,
        source: source,
        agent: LlmAgentId.chat,
        messages: <Map<String, String>>[
          {'role': 'system', 'content': resolvedPrompt},
          {'role': 'user', 'content': instruction},
        ],
      );
    }

    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': resolvedPrompt},
      {'role': 'user', 'content': instruction},
    ];
    final toolSchemas = <Map<String, dynamic>>[
      for (final tool in tools)
        <String, dynamic>{
          'type': 'function',
          'function': <String, dynamic>{
            'name': tool.name,
            'description': tool.description,
            'parameters': tool.parameters,
          },
        },
    ];

    for (var round = 0; round < maxIterations; round++) {
      final turn = await _llm.completeWithTools(
        config: config,
        messages: messages,
        tools: toolSchemas,
        timeout: requestTimeout,
        source: source,
        agent: LlmAgentId.chat,
      );
      if (!turn.hasToolCalls) {
        return (turn.content ?? '').trim();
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
        messages.add(<String, dynamic>{
          'role': 'tool',
          'tool_call_id': call.id,
          'content': await _executeTool(call, tools),
        });
      }
    }
    return '工具调用次数过多，请换个问法。';
  }

  Future<String> _executeTool(LlmToolCall call, List<BotTool> tools) async {
    BotTool? tool;
    for (final candidate in tools) {
      if (candidate.name == call.name) {
        tool = candidate;
        break;
      }
    }
    // 名册之外的工具名一律拒绝，不给模型「临时扩权」的机会。
    if (tool == null) {
      return '错误：不可用的工具 ${call.name}';
    }
    try {
      return await tool.execute(call.args, service);
    } catch (error) {
      return '工具执行失败：$error';
    }
  }

  String _systemPrompt(ChatBotDef bot, String instruction) {
    final buffer = StringBuffer();
    if (bot.systemPrompt.trim().isNotEmpty) {
      buffer.writeln(bot.systemPrompt.trim());
    }
    buffer.writeln(
      '你只能看到客户端已加载的最近聊天记录。如果用户问的时间范围超出可见窗口，'
      '请直接说明看不全，不要编造。',
    );
    buffer.writeln('回复会被广播到聊天室，保持简洁，不要复述整段上下文。');
    if (service.credentials.botContextEnabled) {
      // 只看当前群的消息：模型不会跨群串上下文。
      final topic = service.activeGroup;
      final source = service.groupMessages;
      final context = buildBotContext(
        source,
        limit: contextLimit,
        skipTailText: instruction,
      );
      if (topic != null) {
        buffer
          ..writeln()
          ..writeln(
            '当前任务群：${topic.name}'
            '${topic.appId.isEmpty ? '' : '（应用 ${topic.appId}）'}。'
            '只在群内回答与派发，不要引入其他群的内容。',
          );
      }
      if (context.isNotEmpty) {
        buffer
          ..writeln()
          ..writeln(topic == null ? '最近聊天记录：' : '群内聊天记录：')
          ..writeln(context);
      }
    } else {
      buffer.writeln('用户关闭了上下文共享，你只能依据本条指令回答。');
    }
    return buffer.toString().trim();
  }

  String _remoteSystemPrompt(ChatBotDef bot, List<String> context) {
    final buffer = StringBuffer();
    if (bot.systemPrompt.trim().isNotEmpty) {
      buffer.writeln(bot.systemPrompt.trim());
    }
    final hasChatTools = _tools.any((tool) => tool.name == 'list_messages');
    if (hasChatTools) {
      buffer.writeln(
        '你是这台设备的常驻助手：既能回答聊天室里的问题（可用聊天工具查看'
        '已加载的聊天记录和成员），也能读取本机状态、执行本机已授权的动作。'
        '只依据工具结果和提供的上下文回答，不要编造；动作失败就如实说明。'
        '聊天记录最多能看到最近 50 条，问更早的内容要说明看不全。'
        '回复会广播到聊天室，保持简洁。',
      );
    } else {
      buffer.writeln(
        '你是这台设备的常驻助手：读取本机状态、执行本机已授权的动作。'
        '只能依据提供的工具结果和上下文回答，不要编造；动作失败就如实说明。'
        '看不到更早的聊天记录时直接说明。回复会广播到聊天室，保持简洁。',
      );
    }
    if (context.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('最近聊天记录：')
        ..writeln(context.join('\n'));
    }
    return buffer.toString().trim();
  }
}

/// `MM-dd HH:mm`，跨天时也能分清先后。
String _formatStamp(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
}
