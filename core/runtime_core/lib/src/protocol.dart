import 'dart:convert';

import 'package:lgroup_chat_core/protocol.dart' as chat_core;

import 'endpoint_info.dart';

/// 云端聊天室默认房间，与主工程 `lib/models/chat_models.dart` 保持一致。
const String kChatDefaultRoom = 'lobby';

/// 把用户填写的 Worker 地址规范成 `scheme://host[:port][/path]`。
///
/// 直接复用 `lgroup_chat_core` 的实现：补 https、去尾斜杠、丢 query/fragment，
/// 并把已解绑的旧部署域名换成现在的域名。分身与主力端必须保持同一套地址语义，
/// 否则同一份配置在两边会算出不同结果。
String normalizeChatServerUrl(String raw) =>
    chat_core.normalizeChatServerUrl(raw);

/// 明文 `http`（非本机回环）返回错误说明；安全地址返回 null。
///
/// 与主工程共用同一份判定：Token 与配对响应都走这条连接，不能明文过网。
String? insecureChatServerUrlError(String raw) =>
    chat_core.insecureChatServerError(raw);

/// 由 HTTP 基址拼出 WebSocket 地址；路径追加 `/ws`，协议 http→ws / https→wss。
String agentWsUrl({required String serverUrl, required String room}) {
  final securityError = insecureChatServerUrlError(serverUrl);
  if (securityError != null) {
    throw ArgumentError.value(serverUrl, 'serverUrl', securityError);
  }
  final base = normalizeChatServerUrl(serverUrl);
  final uri = Uri.tryParse(base);
  if (uri == null || uri.host.isEmpty) {
    throw ArgumentError.value(serverUrl, 'serverUrl', 'Worker 地址无效');
  }
  final scheme = switch (uri.scheme) {
    'https' || 'wss' => 'wss',
    'http' || 'ws' => 'ws',
    _ => '',
  };
  if (scheme.isEmpty) {
    throw ArgumentError.value(serverUrl, 'serverUrl', '只支持 http(s) / ws(s) 地址');
  }
  final path = uri.path.isEmpty ? '/ws' : '${uri.path}/ws';
  return uri
      .replace(
        scheme: scheme,
        path: path,
        queryParameters: <String, String>{'room': room},
      )
      .toString();
}

/// 配对码归一成 6 位数字；兼容全角数字。不合法返回空串。
String normalizePairingCode(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    if (rune >= 0xFF10 && rune <= 0xFF19) {
      buffer.writeCharCode(rune - 0xFF10 + 0x30);
    } else if (rune >= 0x30 && rune <= 0x39) {
      buffer.writeCharCode(rune);
    }
  }
  final digits = buffer.toString();
  return digits.length == 6 ? digits : '';
}

/// `dobuilder://pair?u=<worker>&c=<6位码>` 配对串。
class PairingLink {
  const PairingLink({required this.serverUrl, required this.code});

  final String serverUrl;
  final String code;

  String encode() => Uri(
    scheme: 'dobuilder',
    host: 'pair',
    queryParameters: <String, String>{'u': serverUrl, 'c': code},
  ).toString();

  /// 解析粘贴进来的配对串；容忍引号、尖括号与首尾空白。
  static PairingLink? tryParse(String raw) {
    var value = raw.trim();
    while (value.isNotEmpty) {
      final first = value[0];
      final last = value[value.length - 1];
      const wrappers = <String, String>{
        '"': '"',
        "'": "'",
        '<': '>',
        '“': '”',
        '‘': '’',
        '「': '」',
      };
      if (wrappers.containsKey(first) && last == wrappers[first]) {
        value = value.substring(1, value.length - 1).trim();
        continue;
      }
      break;
    }
    final uri = Uri.tryParse(value);
    if (uri == null || uri.scheme.toLowerCase() != 'dobuilder') {
      return null;
    }
    final host = uri.host.isEmpty ? uri.path : uri.host;
    if (host.toLowerCase() != 'pair') {
      return null;
    }
    final serverUrl = normalizeChatServerUrl(uri.queryParameters['u'] ?? '');
    final code = normalizePairingCode(uri.queryParameters['c'] ?? '');
    if (serverUrl.isEmpty || code.isEmpty) {
      return null;
    }
    return PairingLink(serverUrl: serverUrl, code: code);
  }
}

/// 随任务下发的一个输入附件（服务端白名单字段）。
///
/// 只有 `url` 与元数据；执行端自行带终端凭据下载到任务工作区后再交给应用。
class AgentTaskAttachment {
  const AgentTaskAttachment({
    required this.id,
    required this.name,
    this.size = 0,
    this.contentType = '',
    required this.url,
  });

  final String id;
  final String name;
  final int size;
  final String contentType;

  /// 服务端相对地址，如 `/files/<uid>/<room>/<fileId>`。
  final String url;

  static List<AgentTaskAttachment> parseList(Object? value) {
    if (value is! List) {
      return const <AgentTaskAttachment>[];
    }
    final result = <AgentTaskAttachment>[];
    for (final item in value) {
      if (item is! Map) {
        continue;
      }
      final id = item['id'];
      final name = item['name'];
      final url = item['url'];
      if (id is! String ||
          id.trim().isEmpty ||
          url is! String ||
          url.trim().isEmpty) {
        continue;
      }
      final size = item['size'];
      result.add(
        AgentTaskAttachment(
          id: id.trim(),
          name: name is String && name.trim().isNotEmpty
              ? name.trim()
              : 'attachment',
          size: size is num ? size.toInt() : 0,
          contentType: item['contentType'] is String
              ? (item['contentType'] as String).trim()
              : '',
          url: url.trim(),
        ),
      );
    }
    return result;
  }
}

/// 服务端 `bot_task` 帧的最小结构；骨架阶段只用来记录与回绝。
class AgentTask {
  const AgentTask({
    required this.taskId,
    this.stepId = '',
    required this.botId,
    required this.actionId,
    required this.instruction,
    required this.requesterId,
    required this.triggerMessageId,
    required this.args,
    this.script = '',
    this.topicId = '',
    this.projectId = '',
    this.scopeType = '',
    this.scopeId = '',
    this.projectIds = const <String>[],
    this.inventoryRev = 0,
    this.appId = '',
    this.sessionId = '',
    this.approval = '',
    this.context = const <String>[],
    this.attachments = const <AgentTaskAttachment>[],
  });

  final String taskId;

  /// 多步执行里这一步的 stepId；普通一次性任务为空。
  ///
  /// 服务端下发 `bot_task` 时回填，daemon 经局域网直回结果时用它收敛主终端
  /// 的等待者（与服务端 `settleAgentStep` 的口径一致）。旧服务端不下发此字段，
  /// 值为空，直连回执自动跳过、结果仍走云端，行为不变。
  final String stepId;
  final String botId;
  final String actionId;
  final String instruction;
  final String requesterId;
  final String triggerMessageId;
  final Map<String, dynamic> args;

  /// 运行时脚本；普通能力为空串。
  final String script;

  /// 任务挂靠的协作主题；远程应用会话用它做会话隔离与续接。
  final String topicId;

  /// 主题绑定的工程 id；执行端按账号清单解析成本机目录。
  final String projectId;
  final String scopeType;
  final String scopeId;
  final List<String> projectIds;
  final int inventoryRev;

  /// 任务应用 id（远程应用会话）；普通结构化任务为空串。
  final String appId;

  /// 远程应用会话续接的应用会话 id；空串表示新会话。
  final String sessionId;

  /// 服务端给出的审批来源：trusted / user / llm；空串表示旧服务端。
  final String approval;

  /// 最近消息上下文；app.invoke 不直接使用，留给脚本/模型任务。
  final List<String> context;

  /// 随任务下发的输入附件（远程应用会话消息附件）；旧服务端不下发，为空。
  final List<AgentTaskAttachment> attachments;

  static AgentTask? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final taskId = map['taskId'];
    final rawStepId = map['stepId'];
    final botId = map['botId'];
    if (taskId is! String ||
        taskId.isEmpty ||
        botId is! String ||
        botId.isEmpty) {
      return null;
    }
    final rawArgs = map['args'];
    String text(String key) =>
        map[key] is String ? (map[key] as String).trim() : '';
    final rawContext = map['context'];
    final rawProjectIds = map['projectIds'];
    return AgentTask(
      taskId: taskId,
      stepId: rawStepId is String ? rawStepId.trim() : '',
      botId: botId,
      actionId: text('actionId'),
      instruction: map['instruction'] is String
          ? map['instruction'] as String
          : '',
      requesterId: text('requesterId'),
      triggerMessageId: text('triggerMessageId'),
      topicId: text('topicId'),
      projectId: text('projectId'),
      scopeType: text('scopeType'),
      scopeId: text('scopeId'),
      projectIds: rawProjectIds is List
          ? <String>[
              for (final item in rawProjectIds)
                if (item is String && item.trim().isNotEmpty) item.trim(),
            ]
          : const <String>[],
      inventoryRev: map['inventoryRev'] is num
          ? (map['inventoryRev'] as num).toInt()
          : 0,
      appId: text('appId'),
      sessionId: text('sessionId'),
      approval: text('approval'),
      context: rawContext is List
          ? <String>[
              for (final item in rawContext)
                if (item is String && item.trim().isNotEmpty) item.trim(),
            ]
          : const <String>[],
      args: rawArgs is Map
          ? rawArgs.map((key, item) => MapEntry('$key', item))
          : <String, dynamic>{},
      script: map['script'] is String ? map['script'] as String : '',
      attachments: AgentTaskAttachment.parseList(map['attachments']),
    );
  }
}

/// 主终端轮换凭据后，服务端通过当前 agent 连接推送的新 Token。
class AgentTokenRotation {
  const AgentTokenRotation({
    required this.terminalId,
    required this.token,
    required this.slotId,
  });

  final String terminalId;
  final String token;
  final String slotId;

  static AgentTokenRotation? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final terminalId = map['terminalId'];
    final token = map['token'];
    if (terminalId is! String ||
        terminalId.trim().isEmpty ||
        token is! String ||
        token.trim().length < 16) {
      return null;
    }
    return AgentTokenRotation(
      terminalId: terminalId.trim(),
      token: token.trim(),
      slotId: map['slotId'] is String ? (map['slotId'] as String).trim() : '',
    );
  }
}

/// 握手帧。`role=agent` 让服务端把 `bot_task` 只投给这条连接。
///
/// [endpoint] 提供 `device.platform` / `artifact` / `version` 与连接用途，
/// 三种宿主各自注入，内核不写死平台或构建常量。
/// [displayName] 在 agent 模式按主工程约定传空串：常驻执行代理不参与聊天成员
/// 展示，名字以服务端终端记录为准，避免本地过期名字带偏设备助手自注册。
Map<String, dynamic> buildAuthFrame({
  required String terminalId,
  required String token,
  required String room,
  required String displayName,

  /// 端身份：产物类型、版本标签、平台与用途。由宿主注入，
  /// 内核不假设自己是 worker 还是主终端。
  required RuntimeEndpointInfo endpoint,
  String avatar = '',
  List<String> capabilities = const <String>[],
  List<Map<String, dynamic>> capabilitySpecs = const <Map<String, dynamic>>[],
  List<String> writeCapabilities = const <String>[],
  Map<String, Object?>? runtimePolicy,

  /// 分身启动时采集的本机应用状态快照；空列表表示不上报，服务端保留上次值。
  List<Map<String, Object?>>? apps,

  /// 本机工程清单（名称 + 远程地址，不含绝对路径）；服务端据此维护账号目录
  /// 与「这台设备下载了没有」的 presence。
  List<Map<String, dynamic>>? projects,
  String hostname = '',
  List<String> ips = const <String>[],

  /// 一条 socket 可以同时承担多个角色；默认仍按单个 agent 上报，便于旧服务端
  /// 兼容。合并聊天后传 `['agent', 'chat']`。
  List<String> roles = const <String>['agent'],

  /// 主终端执行委托票据 id；非空时服务端按委托票据校验，token 不再是终端
  /// 长期凭据。
  String delegationId = '',

  /// 账号清单是否陈旧（拉取失败/401/404 或缓存超期）；主终端据此提示
  /// 「清单未同步」而不是「无可对话动作」。
  bool? inventoryStale,

  /// 默认对话子动作（`dialog.dispatch`）是否开启；显式关闭时主终端要提示
  /// 「默认对话已关闭」而不是「无可对话动作」。老客户端不带该字段，按开启处理。
  bool? dialogDefaultEngineEnabled,
}) {
  return <String, dynamic>{
    'type': 'auth',
    'terminalId': terminalId,
    'token': token,
    'room': room,
    'displayName': displayName,
    'avatar': avatar,
    'role': 'agent',
    'roles': roles,
    'purpose': endpoint.purpose,
    // 主终端执行委托：token 是委托票据，不是终端长期 token。
    if (delegationId.isNotEmpty) 'delegationId': delegationId,
    'device': <String, dynamic>{
      'name': displayName,
      'platform': endpoint.platform,
      'artifact': endpoint.artifact,
      // 带提交号的构建标签：主终端靠它判断设备是否还是旧构建。
      'version': endpoint.version,
      // 主机名 / IP 只用于主终端「终端平台」页展示设备信息；
      // 老服务端会忽略未知字段，不影响配对与派发。
      'hostname': hostname,
      'ips': ips,
      'capabilities': capabilities,
      'capabilitySpecs': capabilitySpecs,
      'writeCapabilities': writeCapabilities,
      // 运行时策略快照只给复核器当事实，不参与执行端校验；
      // 老服务端会忽略未知字段。
      if (runtimePolicy != null) 'runtimePolicy': runtimePolicy,
      if (apps != null && apps.isNotEmpty) 'apps': apps,
      if (projects != null) 'projects': projects,
      if (inventoryStale != null) 'inventoryStale': inventoryStale,
      if (dialogDefaultEngineEnabled != null)
        'dialogDefaultEngineEnabled': dialogDefaultEngineEnabled,
      'rustdeskId': '',
    },
  };
}

Map<String, dynamic> buildPingFrame() => <String, dynamic>{'type': 'ping'};

/// 过程态/终态回报。`failed` 会让服务端终结任务并回给触发者。
///
/// §6.2：`progress` 可附归一阶段 `phase` 与单调序号 `seq`；旧服务端忽略未知字段。
Map<String, dynamic> buildTaskStatusFrame({
  required String taskId,
  required String status,
  String note = '',
  String phase = '',
  int seq = 0,
  Map<String, dynamic>? event,
  Map<String, dynamic>? interaction,
  Map<String, dynamic>? artifact,
  String authAppId = '',
  String authAppName = '',
  String authUrl = '',
  String authStatus = '',
}) {
  const allowed = <String>{
    'accepted',
    'progress',
    'running',
    'failed',
    'timeout',
    'canceled',
    'waiting_input',
    'waiting_approval',
  };
  if (!allowed.contains(status)) {
    throw ArgumentError.value(status, 'status', '不支持的任务状态');
  }
  final trimmedPhase = phase.trim();
  final trimmedAuthUrl = authUrl.trim();
  return <String, dynamic>{
    'type': 'bot_task_status',
    'taskId': taskId,
    'status': status,
    if (note.trim().isNotEmpty) 'note': note.trim(),
    if (trimmedPhase.isNotEmpty) 'phase': trimmedPhase,
    if (seq > 0) 'seq': seq,
    if (event != null) 'event': event,
    if (interaction != null) 'interaction': interaction,
    if (artifact != null) 'artifact': artifact,
    if (authAppId.trim().isNotEmpty) 'authAppId': authAppId.trim(),
    if (authAppName.trim().isNotEmpty) 'authAppName': authAppName.trim(),
    if (trimmedAuthUrl.isNotEmpty) 'authUrl': trimmedAuthUrl,
    if (authStatus.trim().isNotEmpty) 'authStatus': authStatus.trim(),
  };
}

/// 交互卡过期帧类型：服务端判定等待超时后通知执行端终止在途等待。
const String kBotTaskInteractionExpiredType = 'bot_task_interaction_expired';

/// 交互卡过期帧：`interactionId` 对应服务端记录的那张交互卡。
Map<String, dynamic> buildInteractionExpiredFrame({
  required String taskId,
  required String interactionId,
}) => <String, dynamic>{
  'type': kBotTaskInteractionExpiredType,
  'taskId': taskId,
  'interactionId': interactionId,
};

/// 成功终态只能由 `bot_response` 表达；`bot_task_status(success)` 服务端会忽略。
Map<String, dynamic> buildBotResponseFrame({
  required String botId,
  required String taskId,
  required String replyToId,
  required String text,
  String sessionId = '',
  Map<String, dynamic>? handoff,
}) {
  final value = text.trim();
  if (value.isEmpty) {
    throw ArgumentError.value(text, 'text', '任务结果不能为空');
  }
  final session = sessionId.trim();
  return <String, dynamic>{
    'type': 'bot_response',
    'botId': botId,
    'replyToId': replyToId,
    'taskId': taskId,
    'text': value,
    'preview': value.length > 2000 ? value.substring(0, 2000) : value,
    if (value.length <= 64 * 1024) 'fullText': value,
    if (session.isNotEmpty) 'sessionId': session,
    if (handoff != null && handoff.isNotEmpty) 'handoff': handoff,
  };
}

/// 只读查询的领域集合。worker 与主终端执行器按同一份名单校验，
/// 未注册领域的帧在三层（客户端/worker/执行器）都不被接受。
///
/// worker 中继契约（`server/src/room.ts`）：只接受 `role=agent` 的连接发查询帧；
/// 发起方 terminalId 取自连接附件，不信帧里自填；目标取 `server_owner` 的
/// agent 连接。worker 不 insertMessage、不写 bot_tasks，只做定向转发与
/// queryId 原路回填；授权范围由主终端执行器按发起方 terminalId 单点校验。
/// 名单直接复用 `chat_core`，agent 侧不再维护第二份；worker 与执行器侧
/// 由 `test/data_query_domain_parity_test.dart` 守住。
const Set<String> kDataQueryDomains = chat_core.kPrimaryDataQueryDomains;

bool isDataQueryDomain(String domain) => kDataQueryDomains.contains(domain);

/// 只读查询帧的类型前缀：`<domain>.query` / `<domain>.query.result`。
///
/// 与 `bot_*` 任务帧、聊天消息帧完全隔离：worker 不落库、不写任务表，
/// 主终端执行器单点校验授权。
String dataQueryFrameType(String domain) => '$domain.query';

String dataQueryResultFrameType(String domain) => '$domain.query.result';

/// 从 `<domain>.query.result` 帧类型里反解领域；不是结果帧返回空串。
String dataQueryDomainFromFrameType(String type) {
  if (!type.endsWith('.query.result')) {
    return '';
  }
  final domain = type.substring(0, type.length - '.query.result'.length);
  return kDataQueryDomains.contains(domain) ? domain : '';
}

/// 构造一条只读查询帧。
Map<String, dynamic> buildDataQueryFrame({
  required String domain,
  required String queryId,
  required String op,
  Map<String, dynamic> args = const <String, dynamic>{},
}) {
  return <String, dynamic>{
    'type': dataQueryFrameType(domain),
    'domain': domain,
    'queryId': queryId,
    'op': op,
    ...args,
  };
}

/// 把服务端 JSON 文本解成帧；坏数据返回 null。
Map<String, dynamic>? decodeFrame(Object? raw) {
  if (raw is! String) {
    return null;
  }
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map
        ? decoded.map((key, value) => MapEntry('$key', value))
        : null;
  } on FormatException {
    return null;
  }
}
