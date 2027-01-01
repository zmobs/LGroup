// 终端聊天室模型（纯 Dart）：主力端、分身 UI 与无头 daemon 共用同一份类型。
//
// 原位置 `lib/models/chat_models.dart` 现在只做 re-export，调用点不用改；
// 边界与实施计划见 `doc/chat-core-ipc-plan.md` §3.1。

/// Cloudflare Worker 地址在 `config.json` 中的插件配置 ID。
const String kChatCloudflareConfigId = 'cloudflare_chat';

/// 聊天显示名长度上限，与服务端保持一致（`server/src/room.ts`）。
const int kChatMaxDisplayNameLength = 32;

/// 预设头像 id 长度上限，与服务端保持一致（`server/src/room.ts`）。
const int kChatMaxAvatarLength = 32;

/// 客户端固定使用的房间名。
///
/// 终端聊天室（界面叫「云端聊天室」）只有一个房间，页面不提供切换入口；
/// 不管凭据文件里存的是什么，连接时都回到这个默认房间。
///
/// 「终端聊天室」指同一个人名下多台终端之间的通讯通道：用于跨设备互发消息、
/// 文件与协调操作，**不是面向多用户的社交群聊**。软件没有用户体系，每台终端
/// 用「终端 ID + Token」接入，房间开放申领。内部代码标识符沿用 `chat` /
/// `Chat*`，界面文案沿用「云端聊天室」，仅注释与文档用「终端聊天室」强调本质。
const String kChatDefaultRoom = 'lobby';

/// 分身首配时的默认 Worker 地址。
///
/// 分身只需要输入主终端生成的 6 位配对码；服务器地址是固定的，首次配对前
/// 预填这个默认值。换部署时可在分身设置里改，或继续粘贴完整配对串覆盖它。
const String kDefaultChatServerUrl = 'https://chat.laizutuan.com';

/// 曾用过的 Worker 域名 → 现在的域名。
///
/// 2026-12-12 域名统一到 `laizutuan.com` 后旧域已解绑。历史安装的设置、本机
/// 凭据、二维码直链与替身网页缓存里仍是旧域，照原样连接只会一直报「连接失败」
/// 且提示的还是旧地址；规范化时把已知旧域换成新域，用户不必手动改配置。
/// 同一套 Worker 与 D1 只是换了域名，终端 Token 仍然有效，不需要重新配对。
const Map<String, String> kLegacyChatServerHosts = <String, String>{
  'dobuilder.inputstory.com': 'chat.laizutuan.com',
};

/// 同一发送者的连续消息超过这个间隔（分钟）就另起一块。
const int kChatGroupGapMinutes = 5;

/// 规范化用户填写的显示名：去掉首尾空白，超长截断。
///
/// 返回空串表示输入不合法，调用方应提示用户重新输入。
String normalizeChatDisplayName(String raw) {
  final value = raw.trim();
  if (value.length <= kChatMaxDisplayNameLength) {
    return value;
  }
  return value.substring(0, kChatMaxDisplayNameLength);
}

/// 把用户输入的服务器地址规范成 `scheme://host[:port][/path]`。
///
/// 没写协议时默认补 `https://`；末尾斜杠会被去掉，方便后续拼接 `/ws`、`/files`。
String normalizeChatServerUrl(String raw) {
  var value = raw.trim();
  if (value.isEmpty) {
    return '';
  }
  if (!value.contains('://')) {
    value = 'https://$value';
  }
  final uri = Uri.tryParse(value);
  if (uri == null || uri.host.isEmpty) {
    return '';
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' &&
      scheme != 'https' &&
      scheme != 'ws' &&
      scheme != 'wss') {
    return '';
  }
  var path = uri.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  // 旧部署域名已经解绑，保留它只会让连接一直失败。
  final migratedHost = kLegacyChatServerHosts[uri.host.toLowerCase()];
  var base = migratedHost == null ? uri : uri.replace(host: migratedHost);
  // base 始终归一成 http(s)：HTTP API 与 WebSocket 地址都从这里派生，
  // 避免 wss:// 被 `https ? wss : ws` 的三元表达式降级成明文 ws。
  if (base.scheme == 'ws') {
    base = base.replace(scheme: 'http');
  } else if (base.scheme == 'wss') {
    base = base.replace(scheme: 'https');
  }
  return base.replace(path: path, query: null, fragment: null).toString();
}

/// 明文 `http` 只允许本机回环；非回环地址返回给人看的错误说明，安全则返回 null。
///
/// 配对响应与终端 Token 都走这条连接：`http`/`ws` 会让凭据在网络上明文传输。
/// 本机开发（`127.0.0.1` / `localhost` / `::1`）不受影响。
String? insecureChatServerError(String raw) {
  final base = normalizeChatServerUrl(raw);
  if (base.isEmpty) {
    return '服务器地址无效';
  }
  final uri = Uri.tryParse(base);
  if (uri == null || uri.scheme != 'http') {
    return null;
  }
  if (_isLoopbackHost(uri.host)) {
    return null;
  }
  return '不接受明文 http 地址：请改用 https，或仅在本机使用 http://127.0.0.1';
}

bool _isLoopbackHost(String host) {
  var value = host.trim().toLowerCase();
  if (value.startsWith('[') && value.endsWith(']')) {
    value = value.substring(1, value.length - 1);
  }
  if (value == 'localhost' || value == '::1' || value == '0:0:0:0:0:0:0:1') {
    return true;
  }
  return value.startsWith('127.');
}

class ChatCredentials {
  const ChatCredentials({
    required this.serverUrl,
    required this.terminalId,
    required this.token,
    this.room = kChatDefaultRoom,
    this.userId = '',
    this.displayName = '',
    this.avatar = '',
    this.readReceiptsEnabled = true,
    this.botConsentAccepted = false,
    this.botContextEnabled = true,
  });

  final String serverUrl;
  final String terminalId;
  final String token;
  final String room;

  /// 终端所属账号（`usr_<uuid>`）。
  ///
  /// 登录即终端之后，终端凭据必须能自证「我是哪个账号的设备」：账号页据此
  /// 判断「本机凭据是否属于当前登录的账号」，换账号时先清旧凭据再重新申领。
  /// 空串表示旧版凭据或分身配对前签发的凭据，调用方按「未知」处理。
  final String userId;

  /// 用户自定义的聊天显示名；空串表示没有自定义，交给服务端决定用哪个名字。
  ///
  /// 服务端在 [ChatCredentials.wsUrl] 握手时收到的 `displayName` 就是这个值，
  /// 空串时服务端会回落到终端记录里的名字，再回落到终端标签（设备名）。
  final String displayName;

  /// 预设头像 id；空串表示用名字首字兜底。
  ///
  /// 和显示名一样跟着凭据一起存：重连时随握手帧上报，换设备也不会丢。
  final String avatar;

  /// 是否向房间上报本机的已读回执。关掉后本端不出现在他人的「已读」名单里，
  /// 但仍能看到别人对自己消息的已读。默认开。
  final bool readReceiptsEnabled;

  /// 是否已经同意「机器人会把聊天上下文发给本机配置的大模型」这条数据约定。
  ///
  /// 只作用于本机助手（本地模型）；远程任务权限由服务端固定（分身只接受主终端
  /// 调用），不再需要本机同意。未同意时每次触发本地助手前都要先确认一次。
  final bool botConsentAccepted;

  /// 是否允许机器人读取群聊上下文（最近若干条）。关掉后机器人只看得到指令本身。
  final bool botContextEnabled;

  String get normalizedServerUrl => normalizeChatServerUrl(serverUrl);

  String get httpBase => normalizedServerUrl;

  String get wsUrl {
    final uri = Uri.tryParse(normalizedServerUrl);
    if (uri == null) {
      return '';
    }
    final scheme = switch (uri.scheme) {
      'https' || 'wss' => 'wss',
      'http' || 'ws' => 'ws',
      _ => '',
    };
    if (scheme.isEmpty) {
      return '';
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

  ChatCredentials copyWith({
    String? serverUrl,
    String? terminalId,
    String? token,
    String? room,
    String? userId,
    String? displayName,
    String? avatar,
    bool? readReceiptsEnabled,
    bool? botConsentAccepted,
    bool? botContextEnabled,
  }) {
    return ChatCredentials(
      serverUrl: serverUrl ?? this.serverUrl,
      terminalId: terminalId ?? this.terminalId,
      token: token ?? this.token,
      room: room ?? this.room,
      userId: userId ?? this.userId,
      displayName: displayName ?? this.displayName,
      avatar: avatar ?? this.avatar,
      readReceiptsEnabled: readReceiptsEnabled ?? this.readReceiptsEnabled,
      botConsentAccepted: botConsentAccepted ?? this.botConsentAccepted,
      botContextEnabled: botContextEnabled ?? this.botContextEnabled,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'serverUrl': serverUrl,
      'terminalId': terminalId,
      'token': token,
      'room': room,
      'userId': userId,
      'displayName': displayName,
      'avatar': avatar,
      'readReceiptsEnabled': readReceiptsEnabled,
      'botConsentAccepted': botConsentAccepted,
      'botContextEnabled': botContextEnabled,
    };
  }

  static ChatCredentials? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final serverUrl = map['serverUrl'];
    final terminalId = map['terminalId'];
    final token = map['token'];
    if (serverUrl is! String ||
        terminalId is! String ||
        token is! String ||
        serverUrl.trim().isEmpty ||
        terminalId.trim().isEmpty ||
        token.isEmpty) {
      return null;
    }
    final room = map['room'];
    final userId = map['userId'];
    final displayName = map['displayName'];
    final avatar = map['avatar'];
    final readReceiptsEnabled = map['readReceiptsEnabled'];
    final botConsentAccepted = map['botConsentAccepted'];
    final botContextEnabled = map['botContextEnabled'];
    return ChatCredentials(
      serverUrl: serverUrl,
      terminalId: terminalId,
      token: token,
      room: room is String && room.trim().isNotEmpty
          ? room.trim()
          : kChatDefaultRoom,
      // 旧凭据没有这个键：按「未知账号」处理，登录页据此决定是否重新申领。
      userId: userId is String ? userId.trim() : '',
      displayName: displayName is String ? displayName : '',
      avatar: avatar is String ? avatar : '',
      // 旧数据没有这个键时默认开。
      readReceiptsEnabled: readReceiptsEnabled is bool
          ? readReceiptsEnabled
          : true,
      // 旧数据没有这个键时视为未同意，触发时再确认一次。
      botConsentAccepted: botConsentAccepted == true,
      // 旧数据没有这个键时默认允许读上下文。
      botContextEnabled: botContextEnabled is bool ? botContextEnabled : true,
    );
  }
}

/// 项目注册表项：同一个人名下各终端用「规范化远程地址」对齐同一个项目。
///
/// 只含名称与远程地址，不含任何绝对路径；执行端按 [id] 反查本机目录。
/// 没有远程 Git 地址的项目不会出现在这里（服务端直接丢弃）。
class RemoteProject {
  const RemoteProject({
    required this.id,
    required this.name,
    required this.remoteUrl,
    this.terminals = const <String>[],
  });

  final String id;
  final String name;

  /// 规范化后的远程地址（`host/path`，小写，无 `.git` 后缀）。
  final String remoteUrl;

  /// 上报过这个项目的终端 id。
  final List<String> terminals;

  bool isReportedBy(String terminalId) => terminals.contains(terminalId);

  static RemoteProject? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    final name = map['name'];
    if (id is! String || id.isEmpty || name is! String || name.isEmpty) {
      return null;
    }
    final remoteUrl = map['remoteUrl'];
    return RemoteProject(
      id: id,
      name: name,
      remoteUrl: remoteUrl is String ? remoteUrl : '',
      terminals: _stringList(map['terminals']),
    );
  }
}

/// 形如 `host/path` 的已规范化远程地址：账号清单下发的 remoteUrl 就是这个格式。
/// 本地路径（含反斜杠或盘符）与带协议的地址都不算，仍走原来的解析分支。
bool _looksLikeNormalizedRemote(String value) =>
    !value.contains('://') &&
    !value.contains('\\') &&
    RegExp(r'^[A-Za-z0-9._-]+\.[A-Za-z0-9.-]+/.+').hasMatch(value);

/// 规范化 Git 远程地址：只保留 `host/path`，忽略协议与凭据，去掉 `.git` 后缀。
///
/// 与 `server/src/room.ts` 的 `normalizeGitRemote` 保持一致；本地路径与
/// `file://` 一律返回空串——没有远程仓库的项目不能绑定主题（铁规则）。
String normalizeGitRemoteUrl(String raw) {
  var value = raw.trim();
  if (value.isEmpty) {
    return '';
  }
  final scp = RegExp(r'^[A-Za-z0-9._-]+@([^:/]+):(.+)$').firstMatch(value);
  if (scp != null && !value.contains('://')) {
    value = '${scp.group(1)}/${scp.group(2)}';
  } else if (_looksLikeNormalizedRemote(value)) {
    // 账号清单（/api/me/inventory）下发的 remoteUrl 已经是 host/path，
    // Uri.tryParse 会把它当相对路径、host 为空。保持幂等，否则工程页
    // 会把账号里每个已下载工程都误判成「未下载」。
  } else {
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) {
      return '';
    }
    value = '${uri.host}${uri.path}';
  }
  value = value.replaceFirst(RegExp(r'^/+'), '');
  value = value.replaceFirst(RegExp(r'/+$'), '');
  if (value.toLowerCase().endsWith('.git')) {
    value = value.substring(0, value.length - 4);
  }
  value = value.toLowerCase();
  if (!value.contains('/')) {
    return '';
  }
  return value.length > 300 ? value.substring(0, 300) : value;
}

class ChatMember {
  const ChatMember({
    required this.id,
    required this.name,
    this.avatar = '',
    this.isBot = false,
    this.online = false,
    this.lastSeenAt = 0,
  });

  final String id;
  final String name;

  /// 预设头像 id；空串表示用名字首字兜底。
  final String avatar;

  /// 是否是终端聊天室里的机器人。存储层不落这个字段，服务端按消息 kind 反推后下发。
  final bool isBot;

  /// 当前是否在线；共享聊天室 `members` 帧会带。
  final bool online;

  /// 最近一次活跃时间（毫秒时间戳）；0 表示服务端未下发。
  final int lastSeenAt;

  static ChatMember? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    final name = map['name'];
    final avatar = map['avatar'];
    final lastSeenAt = map['lastSeenAt'];
    return ChatMember(
      id: id,
      name: name is String && name.isNotEmpty ? name : id,
      avatar: avatar is String ? avatar : '',
      isBot: map['isBot'] == true,
      online: map['online'] == true,
      lastSeenAt: lastSeenAt is num ? lastSeenAt.toInt() : 0,
    );
  }
}

/// 机器人执行位置。
enum ChatBotType { local, remote, cloud }

ChatBotType _parseBotType(Object? value) {
  return switch (value) {
    'remote' => ChatBotType.remote,
    'cloud' => ChatBotType.cloud,
    _ => ChatBotType.local,
  };
}

/// 服务端下发的机器人定义（`ready.bots`），客户端据此识别 @mention 并执行。
class ChatBotDef {
  const ChatBotDef({
    required this.id,
    required this.name,
    this.systemPrompt = '',
    this.tools = const <String>[],
    this.type = ChatBotType.local,
    this.ownerTerminalId = '',
    this.capabilities = const <String>[],
    this.writeCapabilities = const <String>[],
    this.allowedRequesters = const <String>[],
    this.online = true,
    this.source = '',
    this.rustdeskId = '',
    this.deviceKind = ChatDeviceKind.primary,
    this.slotId = '',
    this.approvalMode = 'confirm',
  });

  /// 机器人 id，如 `bot_assistant`。
  final String id;

  /// @mention 用名，如「助手」。
  final String name;

  /// 人设/约束，组装 prompt 时使用（单一真源在服务端）。
  final String systemPrompt;

  /// 房间级聊天工具 id（读聊天记录/成员），如 `list_messages`。
  ///
  /// 与 [capabilities] 是两组能力：这组只读终端聊天室，不碰本机。
  final List<String> tools;

  /// 执行位置：本机 / 绑定设备 / 服务端。旧数据缺省按本机处理。
  final ChatBotType type;

  /// type=remote 时任务投递的目标终端 id。
  final String ownerTerminalId;

  /// 设备级领域动作 id（只读本机数据或执行写操作），在 owner 设备上运行。
  final List<String> capabilities;

  /// [capabilities] 中会改动本机状态的写操作；离线时不能派发。
  final List<String> writeCapabilities;

  /// 允许触发该 bot 的终端白名单；空表示所有已认证终端。
  final List<String> allowedRequesters;

  /// 设备 bot 是否在线（agent 连接是否存活）；静态 bot 缺省为在线。
  final bool online;

  /// 名册来源：`static` 来自服务端 `BOT_DEFS`，`device` 由设备自注册。
  final String source;

  /// 设备上报的 RustDesk ID；空串表示这台设备没装或没运行 RustDesk。
  final String rustdeskId;

  /// 设备种类；静态 bot 缺省按主力端处理。分身端只接受结构化任务。
  final ChatDeviceKind deviceKind;

  /// 机器人归属的稳定名额 id；静态 bot / 旧服务端为空串。
  final String slotId;

  /// 审批模式：confirm / auto / trust。
  final String approvalMode;

  bool get isLocal => type == ChatBotType.local;

  bool get isRemote => type == ChatBotType.remote;

  bool get isCloud => type == ChatBotType.cloud;

  /// 分身端没有聊天界面，也没有大模型：只能派结构化任务。
  bool get isSatellite => deviceKind == ChatDeviceKind.satellite;

  /// 是否是某台设备自注册的助手（身份锁定，随设备存在）。
  bool get isDevice => source == 'device';

  static ChatBotDef? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    final name = map['name'];
    if (id is! String || id.isEmpty || name is! String || name.isEmpty) {
      return null;
    }
    final systemPrompt = map['systemPrompt'];
    final rawTools = map['tools'];
    final rawCapabilities = map['capabilities'];
    final rawRequesters = map['allowedRequesters'];
    final ownerTerminalId = map['ownerTerminalId'];
    final rustdeskId = map['rustdeskId'];
    return ChatBotDef(
      id: id,
      name: name,
      systemPrompt: systemPrompt is String ? systemPrompt : '',
      tools: _stringList(rawTools),
      type: _parseBotType(map['type']),
      ownerTerminalId: ownerTerminalId is String ? ownerTerminalId.trim() : '',
      capabilities: _stringList(rawCapabilities),
      writeCapabilities: _stringList(map['writeCapabilities']),
      allowedRequesters: _stringList(rawRequesters),
      online: map['online'] is bool ? map['online'] as bool : true,
      source: map['source'] is String ? map['source'] as String : '',
      rustdeskId: rustdeskId is String ? rustdeskId.trim() : '',
      deviceKind: _parseDeviceKind(map['kind']),
      slotId: map['slotId'] is String ? map['slotId'] as String : '',
      approvalMode: map['approvalMode'] is String
          ? map['approvalMode'] as String
          : 'confirm',
    );
  }
}

/// 归一化平台 id：与分身 `agent_platform.dart` 的宽松解析口径一致。
///
/// 统一成 `windows` / `macos` / `linux` 小写，兼容服务或旧分身可能给出的
/// `macOS`、`darwin`、`Win32` 等写法；未知值保留 trim + 小写，不丢弃，
/// 以免把新平台名误判成空串。
String normalizeChatPlatform(String raw) {
  final value = raw.trim().toLowerCase();
  return switch (value) {
    'darwin' || 'mac' => 'macos',
    'win' || 'win32' => 'windows',
    _ => value,
  };
}

List<String> _stringList(Object? raw) {
  if (raw is! List) {
    return const <String>[];
  }
  return [
    for (final item in raw)
      if (item is String && item.isNotEmpty) item,
  ];
}

/// 宽松解析一个 JSON 对象；非对象/缺字段一律返回空 map。
Map<String, Object?> _jsonObject(Object? raw) {
  if (raw is! Map) {
    return const <String, Object?>{};
  }
  return raw.map<String, Object?>((key, value) => MapEntry('$key', value));
}

/// 服务端通过 `bot_task` 帧下发给 owner 设备的执行任务。
///
/// 结构化任务带 [actionId] 与 [args]，owner 设备直接执行对应能力；
/// 为空则是一条自然语言任务，由主力端的常驻代理自行拆解。
class RemoteBotTask {
  const RemoteBotTask({
    required this.taskId,
    required this.botId,
    required this.instruction,
    required this.requesterId,
    required this.triggerMessageId,
    this.topicId = '',
    this.projectId = '',
    this.sessionId = '',
    this.actionId = '',
    this.args = const <String, dynamic>{},
    this.script = '',
    this.context = const <String>[],
    this.approval = '',
  });

  final String taskId;
  final String botId;
  final String instruction;
  final String requesterId;
  final String triggerMessageId;

  /// 任务挂靠的协作主题；空串表示旧服务端没下发。
  final String topicId;

  /// 主题绑定的项目注册表 id；执行端据此解析本机目录，模型参数里没有它。
  final String projectId;

  /// 复杂任务续接的应用会话 id；空串表示新会话。
  final String sessionId;

  /// 结构化任务要执行的能力 id；空串表示自然语言任务。
  final String actionId;

  /// 结构化任务的参数，与能力的 `parameters` Schema 对应。
  final Map<String, dynamic> args;

  /// 运行时脚本；普通能力为空串。
  final String script;

  /// 服务端从消息表取的最近聊天记录，owner 设备本地不一定有。
  final List<String> context;

  /// 服务端已批准：user / llm / trusted；空串表示旧任务，保留目标端写确认。
  final String approval;

  static RemoteBotTask? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final taskId = map['taskId'];
    final botId = map['botId'];
    if (taskId is! String ||
        taskId.isEmpty ||
        botId is! String ||
        botId.isEmpty) {
      return null;
    }
    final instruction = map['instruction'];
    final requesterId = map['requesterId'];
    final triggerMessageId = map['triggerMessageId'];
    final actionId = map['actionId'];
    final rawArgs = map['args'];
    return RemoteBotTask(
      taskId: taskId,
      botId: botId,
      instruction: instruction is String ? instruction : '',
      requesterId: requesterId is String ? requesterId : '',
      triggerMessageId: triggerMessageId is String ? triggerMessageId : '',
      topicId: map['topicId'] is String ? map['topicId'] as String : '',
      projectId: map['projectId'] is String ? map['projectId'] as String : '',
      sessionId: map['sessionId'] is String ? map['sessionId'] as String : '',
      actionId: actionId is String ? actionId.trim() : '',
      args: rawArgs is Map
          ? rawArgs.map((key, item) => MapEntry('$key', item))
          : const <String, dynamic>{},
      script: map['script'] is String ? map['script'] as String : '',
      context: _stringList(map['context']),
      approval: map['approval'] is String ? map['approval'] as String : '',
    );
  }
}

/// 设备种类：主力端带聊天室与模型，分身端只执行结构化任务，web 端只上传。
enum ChatDeviceKind { primary, satellite, web }

ChatDeviceKind _parseDeviceKind(Object? value) {
  return switch (value) {
    'satellite' => ChatDeviceKind.satellite,
    'web' => ChatDeviceKind.web,
    _ => ChatDeviceKind.primary,
  };
}

/// 元动作（如 `app.invoke`）下面的一个具体子动作及其参数 Schema。
///
/// 元动作自身的 `parameters` 只能表达「app + action + args」，具体动作的必填项
/// 没法用嵌套 Schema 表达。设备把子动作单独上报，解析提示词按条打印它们的
/// Schema，而不是依赖 description 散文——服务端会截断描述，散文契约会被切掉。
class ChatCapabilityAction {
  const ChatCapabilityAction({
    required this.id,
    this.label = '',
    this.description = '',
    this.parameters = const <String, dynamic>{},
    this.remoteSession = false,
    this.sessionResume = false,
    this.projectDirectory = false,
  });

  final String id;
  final String label;
  final String description;

  /// 与执行端子动作一致的 JSON Schema（`type: object`）。
  final Map<String, dynamic> parameters;

  /// 动作是否显式适配「远程应用会话」（文本进、文本出、可对话的 CLI）。
  final bool remoteSession;

  /// 动作是否支持续接上一次应用会话。
  final bool sessionResume;

  /// 动作是否支持在执行端按主题 `projectId` 解析出的工程目录里执行。
  final bool projectDirectory;

  /// 参数定义：键 → `{type, description, enum}`。
  Map<String, dynamic> get properties {
    final raw = parameters['properties'];
    return raw is Map
        ? Map<String, dynamic>.from(raw)
        : const <String, dynamic>{};
  }

  /// 必填参数名。
  List<String> get required {
    final raw = parameters['required'];
    if (raw is! List) {
      return const <String>[];
    }
    return <String>[
      for (final item in raw)
        if (item is String) item,
    ];
  }

  bool get hasParameters => properties.isNotEmpty;

  /// 动作是否满足「远程应用会话」的全部资格。
  bool get isSessionEligible =>
      remoteSession &&
      sessionResume &&
      projectDirectory &&
      required.contains('instruction');

  static ChatCapabilityAction? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    final description = map['description'];
    final parameters = map['parameters'];
    return ChatCapabilityAction(
      id: id,
      label: map['label'] is String ? map['label'] as String : '',
      description: description is String ? description : '',
      parameters: parameters is Map
          ? Map<String, dynamic>.from(parameters)
          : const <String, dynamic>{},
      remoteSession: map['remoteSession'] == true,
      sessionResume: map['sessionResume'] == true,
      projectDirectory: map['projectDirectory'] == true,
    );
  }
}

/// 设备上报的单个应用投影：状态 + 原因 + 动作清单（`app.invoke.apps[]`）。
class ChatCapabilityApp {
  const ChatCapabilityApp({
    required this.appId,
    this.name = '',
    this.kind = 'ordinary',
    this.status = 'notInstalled',
    this.detail = '',
    this.installedPath = '',
    this.actions = const <ChatCapabilityAction>[],
  });

  final String appId;
  final String name;
  final String kind;

  /// `ready / disabledByAccount / notInstalled / unsupportedPlatform / notSmart / noSessionAction`。
  final String status;
  final String detail;
  final String installedPath;
  final List<ChatCapabilityAction> actions;

  bool get isSmart => kind == 'smart';
  bool get isReady => status == 'ready';

  /// 可进入「新建远程应用会话」的动作：仅就绪应用里的合格动作。
  List<ChatCapabilityAction> get sessionActions => <ChatCapabilityAction>[
    if (isReady)
      for (final action in actions)
        if (action.isSessionEligible) action,
  ];

  static ChatCapabilityApp? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final appId = map['appId'];
    if (appId is! String || appId.trim().isEmpty) {
      return null;
    }
    final actions = <ChatCapabilityAction>[];
    final rawActions = map['actions'];
    if (rawActions is List) {
      for (final item in rawActions) {
        final action = ChatCapabilityAction.tryParse(item);
        if (action != null) {
          actions.add(action);
        }
      }
    }
    return ChatCapabilityApp(
      appId: appId.trim(),
      name: map['name'] is String ? map['name'] as String : '',
      kind: map['kind'] is String ? map['kind'] as String : 'ordinary',
      status: map['status'] is String
          ? map['status'] as String
          : 'notInstalled',
      detail: map['detail'] is String ? map['detail'] as String : '',
      installedPath: map['installedPath'] is String
          ? map['installedPath'] as String
          : '',
      actions: actions,
    );
  }
}

/// 默认对话兜底引擎：不属于 `apps` 里的智能应用，独立展示与选择。
class ChatCapabilityFallbackEngine {
  const ChatCapabilityFallbackEngine({
    this.appId = 'dialog',
    this.actionId = 'dialog.dispatch',
    this.label = '默认对话',
    this.description = '',
    this.parameters = const <String, dynamic>{},
    this.enabled = true,
  });

  final String appId;
  final String actionId;
  final String label;
  final String description;
  final Map<String, dynamic> parameters;
  final bool enabled;

  ChatCapabilityAction get action => ChatCapabilityAction(
    id: actionId,
    label: label,
    description: description,
    parameters: parameters,
    remoteSession: true,
    sessionResume: true,
    projectDirectory: true,
  );

  static ChatCapabilityFallbackEngine? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final appId = map['appId'] is String ? (map['appId'] as String).trim() : '';
    final actionId = map['actionId'] is String
        ? (map['actionId'] as String).trim()
        : '';
    if (appId.isEmpty || actionId.isEmpty) {
      return null;
    }
    final parameters = map['parameters'];
    return ChatCapabilityFallbackEngine(
      appId: appId,
      actionId: actionId,
      label: map['label'] is String ? map['label'] as String : '默认对话',
      description: map['description'] is String
          ? map['description'] as String
          : '',
      parameters: parameters is Map
          ? Map<String, dynamic>.from(parameters)
          : const <String, dynamic>{},
      enabled: map['enabled'] == true,
    );
  }
}

/// 设备动作的说明与参数 Schema，由设备随档案上报。
///
/// 主力端据此生成派发表单，不在客户端重复维护一份能力定义。
class ChatCapabilitySpec {
  const ChatCapabilitySpec({
    required this.id,
    this.description = '',
    this.write = false,
    this.risk = 'standard',
    this.parameters = const <String, dynamic>{},
    this.actions = const <ChatCapabilityAction>[],
    this.apps = const <ChatCapabilityApp>[],
    this.fallbackEngine,
    this.reportVersion = 0,
    this.reportedAt = 0,
    this.platforms = const <String>[],
  });

  final String id;
  final String description;
  final bool write;
  final List<String> platforms;

  /// 空列表表示不限制平台；否则只在这些终端平台 id（windows / macos / linux）上可用。
  bool supportsPlatform(String platform) {
    final target = normalizeChatPlatform(platform);
    return platforms.isEmpty || target.isEmpty || platforms.contains(target);
  }

  /// 元动作下面的子动作清单；普通动作没有子动作，为空。
  final List<ChatCapabilityAction> actions;

  /// `app.invoke` 的层级应用投影（reportVersion >= 2）。
  final List<ChatCapabilityApp> apps;

  /// 默认对话兜底引擎；仅设备开启时非空。
  final ChatCapabilityFallbackEngine? fallbackEngine;

  /// 投影协议版本；0 表示未上报投影。
  final int reportVersion;

  /// 设备生成投影的时间戳（毫秒）。
  final int reportedAt;

  bool get hasActions => actions.isNotEmpty;

  /// 是否携带了 v2 应用投影。
  bool get hasAppProjection => reportVersion >= 2 || apps.isNotEmpty;

  ChatCapabilityApp? appById(String appId) {
    final id = appId.trim();
    for (final app in apps) {
      if (app.appId == id) {
        return app;
      }
    }
    return null;
  }

  /// 可作为远程应用会话的目标应用：智能、就绪且有合格动作。
  List<ChatCapabilityApp> get readySessionApps => <ChatCapabilityApp>[
    for (final app in apps)
      if (app.isSmart && app.sessionActions.isNotEmpty) app,
  ];

  bool get hasReadySessionEngine =>
      readySessionApps.isNotEmpty || (fallbackEngine?.enabled ?? false);

  /// 按子动作 id 取元数据；不是元动作或没上报时返回 null。
  ChatCapabilityAction? actionFor(String id) {
    for (final action in actions) {
      if (action.id == id) {
        return action;
      }
    }
    return null;
  }

  /// 风险级别：`standard` / `sensitive`。
  ///
  /// 敏感能力会读到主力端私密数据（保险箱、日记等）；替身接管期间服务端会拒绝
  /// 派发，客户端也不应把它列进派发表单。
  final String risk;

  bool get isSensitive => risk == 'sensitive';

  /// 与执行端动作一致的 JSON Schema（`type: object`）。
  final Map<String, dynamic> parameters;

  /// 参数定义：键 → `{type, description, enum}`。
  Map<String, dynamic> get properties {
    final raw = parameters['properties'];
    return raw is Map
        ? Map<String, dynamic>.from(raw)
        : const <String, dynamic>{};
  }

  /// 必填参数名。
  List<String> get required {
    final raw = parameters['required'];
    if (raw is! List) {
      return const <String>[];
    }
    return <String>[
      for (final item in raw)
        if (item is String) item,
    ];
  }

  bool get hasParameters => properties.isNotEmpty;

  static ChatCapabilitySpec? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    final description = map['description'];
    final parameters = map['parameters'];
    final rawActions = map['actions'];
    final rawPlatforms = map['platforms'];
    final actions = <ChatCapabilityAction>[];
    if (rawActions is List) {
      for (final item in rawActions) {
        final action = ChatCapabilityAction.tryParse(item);
        if (action != null) {
          actions.add(action);
        }
      }
    }
    final apps = <ChatCapabilityApp>[];
    final rawApps = map['apps'];
    if (rawApps is List) {
      for (final item in rawApps) {
        final app = ChatCapabilityApp.tryParse(item);
        if (app != null) {
          apps.add(app);
        }
      }
    }
    final rawReportVersion = map['reportVersion'];
    final reportVersion = rawReportVersion is num
        ? rawReportVersion.toInt()
        : (rawReportVersion is String
              ? int.tryParse(rawReportVersion) ?? 0
              : 0);
    final rawReportedAt = map['reportedAt'];
    final reportedAt = rawReportedAt is num
        ? rawReportedAt.toInt()
        : (rawReportedAt is String ? int.tryParse(rawReportedAt) ?? 0 : 0);
    return ChatCapabilitySpec(
      id: id,
      description: description is String ? description : '',
      write: map['write'] == true,
      risk: map['risk'] == 'sensitive' ? 'sensitive' : 'standard',
      parameters: parameters is Map
          ? Map<String, dynamic>.from(parameters)
          : const <String, dynamic>{},
      actions: actions,
      apps: apps,
      fallbackEngine: ChatCapabilityFallbackEngine.tryParse(
        map['fallbackEngine'],
      ),
      reportVersion: reportVersion,
      reportedAt: reportedAt,
      platforms: <String>[
        for (final raw
            in rawPlatforms is List ? rawPlatforms : const <Object?>[])
          if (raw is String && raw.trim().isNotEmpty)
            normalizeChatPlatform(raw),
      ],
    );
  }
}

/// 本机终端绑定名额的服务端快照（`ready.slot`）。
class ChatSlotInfo {
  const ChatSlotInfo({
    required this.id,
    required this.botId,
    required this.label,
    this.platform = '',
    this.chatEnabled = true,
    this.approvalMode = 'confirm',
  });

  final String id;
  final String botId;
  final String label;
  final String platform;
  final bool chatEnabled;
  final String approvalMode;

  static ChatSlotInfo? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    return ChatSlotInfo(
      id: id,
      botId: map['botId'] is String ? map['botId'] as String : '',
      label: map['label'] is String ? map['label'] as String : '',
      platform: map['platform'] is String
          ? normalizeChatPlatform(map['platform'] as String)
          : '',
      chatEnabled: map['chatEnabled'] != false,
      approvalMode: map['approvalMode'] is String
          ? map['approvalMode'] as String
          : 'confirm',
    );
  }
}

/// 房间控制权归属（`ready.control` / `control.*` 帧）。
///
/// 同一时刻只有一台主终端持有：`holderTerminalId` 是当前持权终端，
/// `epoch` 是服务端的 fencing token，交接 / 接管时自增。
/// 客户端只做展示与按钮可用性判断，真正的校验在服务端。
/// 见 `doc/multi-primary-terminal-plan.md`。
class ChatControlLease {
  const ChatControlLease({
    this.holderTerminalId = '',
    this.holderOnline = false,
    this.epoch = 0,
    this.deviceLabel = '',
    this.updatedAt,
  });

  /// 当前持权主终端 id；空串表示暂时无人持权。
  final String holderTerminalId;

  /// 当前持权主终端是否还有聊天连接；旧服务端不下发时按离线处理。
  final bool holderOnline;

  final int epoch;

  /// 持权设备标签，用于横幅展示。
  final String deviceLabel;
  final DateTime? updatedAt;

  bool get hasHolder => holderTerminalId.isNotEmpty;

  /// 本机（按终端 id）是否持有控制权。
  bool isHeldBy(String terminalId) =>
      terminalId.isNotEmpty && holderTerminalId == terminalId;

  /// 无人持权 / 旧服务端不下发 `control` 时的兜底值。
  static const ChatControlLease none = ChatControlLease();

  static ChatControlLease? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final rawHolder = map['holderTerminalId'];
    final holderTerminalId = rawHolder is String ? rawHolder.trim() : '';
    final epoch = map['epoch'] is num ? (map['epoch'] as num).toInt() : 0;
    final rawUpdated = map['updatedAt'];
    return ChatControlLease(
      holderTerminalId: holderTerminalId,
      holderOnline: map['holderOnline'] == true,
      epoch: epoch,
      deviceLabel: map['deviceLabel'] is String
          ? map['deviceLabel'] as String
          : '',
      updatedAt: rawUpdated is num && rawUpdated > 0
          ? DateTime.fromMillisecondsSinceEpoch(rawUpdated.toInt())
          : null,
    );
  }
}

/// 主终端类别与桌面分身模式状态（服务端 `primary.state` 帧）。
///
/// 固定规则：移动主终端在线时是控制器；桌面主终端在移动上线后可选择
/// 「进入分身模式」（`mode == 'satellite'`），不占分身名额，移动离线后自动恢复。
class ChatPrimaryState {
  const ChatPrimaryState({
    this.selfKind = '',
    this.selfTerminalId = '',
    this.controllerKind = '',
    this.controllerTerminalId = '',
    this.mobileOnline = false,
    this.mode = 'primary',
    this.prompt = false,
    this.followState = '',
    this.revision = 0,
    this.epoch = 0,
    this.reason = '',
  });

  static const ChatPrimaryState none = ChatPrimaryState();
  static const String kindDesktop = 'desktop';
  static const String kindMobile = 'mobile';
  static const String modePrimary = 'primary';
  static const String modeSatellite = 'satellite';

  /// 本机主终端类别：`desktop` / `mobile`；空串表示非主终端或尚未收到。
  final String selfKind;
  final String selfTerminalId;

  /// 当前控制器类别：`desktop` / `mobile`；空串表示无人持权。
  final String controllerKind;
  final String controllerTerminalId;

  /// 移动主终端当前是否在线（在线时固定为控制器）。
  final bool mobileOnline;

  /// 桌面主终端的运行模式：`primary` / `satellite`。
  final String mode;

  /// 服务端要求桌面端弹出「是否进入分身模式」确认。
  final bool prompt;

  /// 服务端记录的分身模式应答状态：'' / requested / declined / satellite。
  final String followState;

  /// 分身模式状态版本；服务端只在模式变化时自增，用于丢弃乱序到达的旧帧。
  ///
  /// 旧服务端不下发该字段时为 0，客户端按「未知版本」接受。
  final int revision;
  final int epoch;
  final String reason;

  bool get isDesktopPrimary => selfKind == kindDesktop;
  bool get isMobilePrimary => selfKind == kindMobile;
  bool get isSatelliteMode => mode == modeSatellite;
  bool get wantsFollowPrompt => isDesktopPrimary && prompt && !isSatelliteMode;

  /// 同一终端上，本状态是否比 [other] 更旧。
  ///
  /// 版本 0 表示旧服务端未上报，按未知处理、不参与比较。
  bool isOlderThan(ChatPrimaryState other) =>
      selfTerminalId == other.selfTerminalId &&
      revision > 0 &&
      other.revision > 0 &&
      revision < other.revision;

  static ChatPrimaryState? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    String text(String key) =>
        map[key] is String ? (map[key] as String).trim() : '';
    final modeRaw = text('mode');
    return ChatPrimaryState(
      selfKind: text('selfKind'),
      selfTerminalId: text('selfTerminalId'),
      controllerKind: text('controllerKind'),
      controllerTerminalId: text('controllerTerminalId'),
      mobileOnline: map['mobileOnline'] == true,
      mode: modeRaw == modeSatellite ? modeSatellite : modePrimary,
      prompt: map['prompt'] == true,
      followState: text('followState'),
      revision: map['revision'] is num ? (map['revision'] as num).toInt() : 0,
      epoch: map['epoch'] is num ? (map['epoch'] as num).toInt() : 0,
      reason: text('reason'),
    );
  }
}

/// 服务端发给主终端 Agent 的解析请求：把一条 @机器人 指令翻成结构化任务。
/// `bot_parse` 帧随带的账号工程条目（克隆账号工程时给模型选目标用）。
///
/// 刻意不含远程地址：仓库地址可能带凭据，而且克隆时由分身自己的账号清单按
/// `projectId` / 名称解析。
class RemoteAccountProject {
  const RemoteAccountProject({
    required this.id,
    required this.name,
    this.alias = '',
    this.group = '',
    this.cloneable = false,
  });

  final String id;
  final String name;
  final String alias;
  final String group;

  /// 账号里这个工程是否有可克隆的 Git 远程地址。
  final bool cloneable;

  /// 展示名：有别名用别名，否则用工程名。
  String get displayLabel => alias.trim().isNotEmpty ? alias.trim() : name;

  static RemoteAccountProject? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    if (id is! String || id.trim().isEmpty) {
      return null;
    }
    final name = value['name'];
    return RemoteAccountProject(
      id: id.trim(),
      name: name is String && name.trim().isNotEmpty ? name.trim() : id.trim(),
      alias: value['alias'] is String ? (value['alias'] as String).trim() : '',
      group: value['group'] is String ? (value['group'] as String).trim() : '',
      cloneable: value['cloneable'] == true,
    );
  }
}

class RemoteAccountProjectGroup {
  const RemoteAccountProjectGroup({
    required this.id,
    required this.name,
    this.projectIds = const <String>[],
  });

  final String id;
  final String name;
  final List<String> projectIds;

  static RemoteAccountProjectGroup? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    final name = value['name'];
    if (id is! String ||
        id.trim().isEmpty ||
        name is! String ||
        name.trim().isEmpty) {
      return null;
    }
    final rawIds = value['projectIds'];
    return RemoteAccountProjectGroup(
      id: id.trim(),
      name: name.trim(),
      projectIds: rawIds is List
          ? <String>[
              for (final item in rawIds)
                if (item is String && item.trim().isNotEmpty) item.trim(),
            ]
          : const <String>[],
    );
  }
}

class RemoteBotParseRequest {
  const RemoteBotParseRequest({
    required this.parseId,
    required this.targetBotId,
    required this.targetName,
    required this.instruction,
    this.context = const <String>[],
    this.capabilities = const <ChatCapabilitySpec>[],
    this.accountProjects = const <RemoteAccountProject>[],
    this.accountProjectGroups = const <RemoteAccountProjectGroup>[],
    this.approvalMode = 'confirm',
    this.allowWriteAuto = false,
    this.allowMediumAuto = false,
    this.runtimePolicy = const <String, Object?>{},
    this.targetPlatform = '',
  });

  final String parseId;
  final String targetBotId;
  final String targetName;
  final String instruction;
  final List<String> context;
  final List<ChatCapabilitySpec> capabilities;

  /// 主终端所属账号里的工程目录（只含 id / 名称 / 别名 / 分组 / 可克隆）。
  final List<RemoteAccountProject> accountProjects;
  final List<RemoteAccountProjectGroup> accountProjectGroups;

  /// 目标设备所在平台；旧服务端不下发时为空串。
  final String targetPlatform;
  final String approvalMode;

  /// 名额是否允许自动批准写操作；false 时复核器不会对写操作给 approve。
  final bool allowWriteAuto;

  /// 名额是否允许自动批准 L2（部分可逆）写操作；只在 [allowWriteAuto] 打开时有意义。
  final bool allowMediumAuto;

  /// 目标设备上报的运行时策略快照（jail / 命令白名单 / 限额），可为空。
  final Map<String, Object?> runtimePolicy;

  ChatCapabilitySpec? specFor(String actionId) {
    for (final spec in capabilities) {
      if (spec.id == actionId) {
        return spec;
      }
    }
    return null;
  }

  static RemoteBotParseRequest? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final parseId = map['parseId'];
    final targetBotId = map['targetBotId'];
    final instruction = map['instruction'];
    if (parseId is! String ||
        parseId.isEmpty ||
        targetBotId is! String ||
        targetBotId.isEmpty ||
        instruction is! String ||
        instruction.trim().isEmpty) {
      return null;
    }
    final specs = <ChatCapabilitySpec>[];
    final rawSpecs = map['capabilities'];
    if (rawSpecs is List) {
      for (final item in rawSpecs) {
        final spec = ChatCapabilitySpec.tryParse(item);
        if (spec != null) {
          specs.add(spec);
        }
      }
    }
    final accountProjects = <RemoteAccountProject>[];
    final rawProjects = map['accountProjects'];
    if (rawProjects is List) {
      for (final item in rawProjects) {
        final project = RemoteAccountProject.tryParse(item);
        if (project != null) {
          accountProjects.add(project);
        }
        if (accountProjects.length >= 50) {
          break;
        }
      }
    }
    final accountProjectGroups = <RemoteAccountProjectGroup>[];
    final rawGroups = map['accountProjectGroups'];
    if (rawGroups is List) {
      for (final item in rawGroups) {
        final group = RemoteAccountProjectGroup.tryParse(item);
        if (group != null) {
          accountProjectGroups.add(group);
        }
        if (accountProjectGroups.length >= 50) {
          break;
        }
      }
    }
    return RemoteBotParseRequest(
      parseId: parseId,
      targetBotId: targetBotId,
      targetName: map['targetName'] is String
          ? map['targetName'] as String
          : targetBotId,
      instruction: instruction.trim(),
      context: _stringList(map['context']),
      capabilities: specs,
      accountProjects: accountProjects,
      accountProjectGroups: accountProjectGroups,
      approvalMode: map['approvalMode'] is String
          ? map['approvalMode'] as String
          : 'confirm',
      allowWriteAuto: map['allowWriteAuto'] == true,
      allowMediumAuto: map['allowMediumAuto'] == true,
      runtimePolicy: _jsonObject(map['runtimePolicy']),
      targetPlatform: map['targetPlatform'] is String
          ? normalizeChatPlatform(map['targetPlatform'] as String)
          : '',
    );
  }
}

/// 服务端对主终端 Agent 循环里某一步的应答或终态回报（`bot_agent_step_result`）。
///
/// 同一个 [stepId] 会收到两次：受理时 `dispatched` / `pending_approval`，
/// 结束时 `success` / `failed` / `timeout` / `canceled` / `rejected` / `expired`。
/// 只有结束态带 [output]，主终端据此决定下一步。
class RemoteBotAgentStepResult {
  const RemoteBotAgentStepResult({
    required this.stepId,
    this.taskId = '',
    this.status = '',
    this.output = '',
    this.error = '',
    this.truncated = false,
  });

  final String stepId;
  final String taskId;
  final String status;

  /// 设备执行结果（只读动作的结构化结果或脚本返回的 stdout）。
  final String output;
  final String error;

  /// 服务端按 16KB 上限截断了 [output]（设备原输出更长）。
  final bool truncated;

  /// 受理态：任务已经建好，还没结束。
  bool get isAccepted => status == 'dispatched' || status == 'pending_approval';

  /// 结束态：结果已经拿到（可能失败），循环可以继续下一步。
  bool get isSettled => status.isNotEmpty && !isAccepted;

  bool get isSuccess => status == 'success';

  static RemoteBotAgentStepResult? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final stepId = map['stepId'];
    if (stepId is! String || stepId.isEmpty) {
      return null;
    }
    return RemoteBotAgentStepResult(
      stepId: stepId,
      taskId: map['taskId'] is String ? map['taskId'] as String : '',
      status: map['status'] is String ? map['status'] as String : '',
      output: map['output'] is String ? map['output'] as String : '',
      error: map['error'] is String ? map['error'] as String : '',
      truncated: map['truncated'] == true,
    );
  }
}

/// 任务群编排里的一个可派发目标（主终端 LLM 拆子任务时参考）。
class RemoteBotPlanTarget {
  const RemoteBotPlanTarget({
    required this.terminalId,
    required this.botId,
    required this.botName,
    this.platform = '',
    this.online = false,
  });

  final String terminalId;
  final String botId;
  final String botName;
  final String platform;
  final bool online;

  static RemoteBotPlanTarget? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final terminalId = map['terminalId'];
    final botName = map['botName'];
    if (terminalId is! String ||
        terminalId.isEmpty ||
        botName is! String ||
        botName.trim().isEmpty) {
      return null;
    }
    return RemoteBotPlanTarget(
      terminalId: terminalId,
      botId: map['botId'] is String ? map['botId'] as String : '',
      botName: botName.trim(),
      platform: map['platform'] is String ? map['platform'] as String : '',
      online: map['online'] == true,
    );
  }
}

/// 服务端下发的任务群编排请求（`bot_plan_parse`）：主终端 LLM 把目标拆成子任务。
class RemoteBotPlanRequest {
  const RemoteBotPlanRequest({
    required this.planId,
    required this.topicId,
    required this.topicName,
    required this.instruction,
    required this.appId,
    required this.actionId,
    this.projectId = '',
    this.scopeType = '',
    this.scopeId = '',
    this.invokeArgs = const <String, dynamic>{},
    this.context = const <String>[],
    this.targets = const <RemoteBotPlanTarget>[],
  });

  final String planId;
  final String topicId;
  final String topicName;
  final String instruction;
  final String appId;
  final String actionId;
  final String projectId;
  final String scopeType;
  final String scopeId;
  final Map<String, dynamic> invokeArgs;
  final List<String> context;
  final List<RemoteBotPlanTarget> targets;

  static RemoteBotPlanRequest? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final planId = map['planId'];
    final topicId = map['topicId'];
    final instruction = map['instruction'];
    final appId = map['appId'];
    final actionId = map['actionId'];
    if (planId is! String ||
        planId.isEmpty ||
        topicId is! String ||
        topicId.isEmpty ||
        instruction is! String ||
        instruction.trim().isEmpty ||
        appId is! String ||
        appId.isEmpty ||
        actionId is! String ||
        actionId.isEmpty) {
      return null;
    }
    final targets = <RemoteBotPlanTarget>[];
    final rawTargets = map['targets'];
    if (rawTargets is List) {
      for (final item in rawTargets) {
        final target = RemoteBotPlanTarget.tryParse(item);
        if (target != null) {
          targets.add(target);
        }
        if (targets.length >= 16) {
          break;
        }
      }
    }
    return RemoteBotPlanRequest(
      planId: planId,
      topicId: topicId,
      topicName: map['topicName'] is String ? map['topicName'] as String : '',
      instruction: instruction.trim(),
      appId: appId,
      actionId: actionId,
      projectId: map['projectId'] is String ? map['projectId'] as String : '',
      scopeType: map['scopeType'] is String ? map['scopeType'] as String : '',
      scopeId: map['scopeId'] is String ? map['scopeId'] as String : '',
      invokeArgs: _jsonObject(map['invokeArgs']),
      context: _stringList(map['context']),
      targets: targets,
    );
  }
}

/// 计划里单个子任务的派发回执项（`bot_plan_accepted`）。
class RemoteBotPlanItemStatus {
  const RemoteBotPlanItemStatus({
    required this.itemId,
    required this.targetTerminalId,
    this.taskId = '',
    this.status = '',
    this.error = '',
  });

  final String itemId;
  final String targetTerminalId;
  final String taskId;
  final String status;
  final String error;

  static RemoteBotPlanItemStatus? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final itemId = map['itemId'];
    if (itemId is! String || itemId.isEmpty) {
      return null;
    }
    return RemoteBotPlanItemStatus(
      itemId: itemId,
      targetTerminalId: map['targetTerminalId'] is String
          ? map['targetTerminalId'] as String
          : '',
      taskId: map['taskId'] is String ? map['taskId'] as String : '',
      status: map['status'] is String ? map['status'] as String : '',
      error: map['error'] is String ? map['error'] as String : '',
    );
  }
}

/// 主终端提交计划后的受理回执（`bot_plan_accepted`）。
class RemoteBotPlanAccepted {
  const RemoteBotPlanAccepted({required this.planId, required this.items});

  final String planId;
  final List<RemoteBotPlanItemStatus> items;

  static RemoteBotPlanAccepted? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final planId = map['planId'];
    if (planId is! String || planId.isEmpty) {
      return null;
    }
    final items = <RemoteBotPlanItemStatus>[];
    final rawItems = map['items'];
    if (rawItems is List) {
      for (final item in rawItems) {
        final parsed = RemoteBotPlanItemStatus.tryParse(item);
        if (parsed != null) {
          items.add(parsed);
        }
      }
    }
    return RemoteBotPlanAccepted(planId: planId, items: items);
  }
}

/// 计划里单个子任务的终态结果（`bot_plan_complete` 内的 `items`）。
class RemoteBotPlanItemResult {
  const RemoteBotPlanItemResult({
    required this.itemId,
    required this.targetTerminalId,
    this.botName = '',
    this.status = '',
    this.output = '',
    this.error = '',
  });

  final String itemId;
  final String targetTerminalId;
  final String botName;
  final String status;
  final String output;
  final String error;

  static RemoteBotPlanItemResult? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final itemId = map['itemId'];
    if (itemId is! String || itemId.isEmpty) {
      return null;
    }
    return RemoteBotPlanItemResult(
      itemId: itemId,
      targetTerminalId: map['targetTerminalId'] is String
          ? map['targetTerminalId'] as String
          : '',
      botName: map['botName'] is String ? map['botName'] as String : '',
      status: map['status'] is String ? map['status'] as String : '',
      output: map['output'] is String ? map['output'] as String : '',
      error: map['error'] is String ? map['error'] as String : '',
    );
  }
}

/// 全部子任务收敛后的完成帧（`bot_plan_complete`）：主终端据此写汇总。
class RemoteBotPlanComplete {
  const RemoteBotPlanComplete({
    required this.planId,
    required this.topicId,
    required this.instruction,
    required this.items,
  });

  final String planId;
  final String topicId;
  final String instruction;
  final List<RemoteBotPlanItemResult> items;

  static RemoteBotPlanComplete? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final planId = map['planId'];
    if (planId is! String || planId.isEmpty) {
      return null;
    }
    final items = <RemoteBotPlanItemResult>[];
    final rawItems = map['items'];
    if (rawItems is List) {
      for (final item in rawItems) {
        final parsed = RemoteBotPlanItemResult.tryParse(item);
        if (parsed != null) {
          items.add(parsed);
        }
        if (items.length >= 16) {
          break;
        }
      }
    }
    return RemoteBotPlanComplete(
      planId: planId,
      topicId: map['topicId'] is String ? map['topicId'] as String : '',
      instruction: map['instruction'] is String
          ? (map['instruction'] as String).trim()
          : '',
      items: items,
    );
  }
}

/// 分身上报的一条本机应用状态。
///
/// 只上报目录里的应用 id 与安装/平台支持状态，不带上绝对路径：快照会随
/// `device_status` 广播给房间，路径属于本机隐私；需要精确位置时再走
/// `app.status` 单独查询。
class ChatAppStatus {
  const ChatAppStatus({
    required this.appId,
    required this.installed,
    this.unsupported = false,
  });

  final String appId;
  final bool installed;

  /// 当前平台不在应用声明的适配平台里。
  final bool unsupported;

  static ChatAppStatus? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final appId = value['id'];
    if (appId is! String) {
      return null;
    }
    final id = appId.trim();
    // 与服务端同一规则：只收应用目录 id 形态，挡住路径 / 任意展示文案。
    if (!RegExp(r'^[a-z0-9_-]{1,64}$').hasMatch(id)) {
      return null;
    }
    return ChatAppStatus(
      appId: id,
      installed: value['installed'] == true,
      unsupported: value['unsupported'] == true,
    );
  }
}

/// 分身上报的一条本机 CLI 工具（只读发现结果，不含路径）。
///
/// 发现结果只用于展示与后续规划提示，不会自动生成可调用动作。
class ChatDiscoveredTool {
  const ChatDiscoveredTool({
    required this.name,
    this.version = '',
    this.appId = '',
  });

  final String name;
  final String version;

  /// 已纳入受管应用时对应的应用 id；否则为空串。
  final String appId;

  static final RegExp _namePattern = RegExp(r'^[a-z0-9][a-z0-9._+-]{0,31}$');
  static final RegExp _appIdPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{0,63}$');

  static ChatDiscoveredTool? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final rawName = value['name'];
    if (rawName is! String) {
      return null;
    }
    final name = rawName.trim();
    if (!_namePattern.hasMatch(name)) {
      return null;
    }
    final rawVersion = value['version'];
    final version = rawVersion is String
        ? rawVersion
              .split(RegExp(r'[\r\n]+'))
              .map(
                (line) => line
                    .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ')
                    .replaceAll(RegExp(r'\s+'), ' ')
                    .trim(),
              )
              .firstWhere((line) => line.isNotEmpty, orElse: () => '')
        : '';
    final rawAppId = value['appId'];
    final appId = rawAppId is String && _appIdPattern.hasMatch(rawAppId.trim())
        ? rawAppId.trim()
        : '';
    return ChatDiscoveredTool(
      name: name,
      version: version.length <= 48 ? version : version.substring(0, 48),
      appId: appId,
    );
  }
}

/// 一台设备当前能不能接任务，来自 `ready.devices` 与 `device_status` 帧。
///
/// 设备抽屉、@ 补全的置灰原因都读这一份，不在客户端各自推断。
class ChatDeviceStatus {
  const ChatDeviceStatus({
    required this.terminalId,
    required this.botId,
    required this.name,
    this.kind = ChatDeviceKind.primary,
    this.platform = '',
    this.version = '',
    this.online = false,
    this.ready = false,
    this.reasons = const <String>[],
    this.capabilities = const <String>[],
    this.writeCapabilities = const <String>[],
    this.capabilitySpecs = const <ChatCapabilitySpec>[],
    this.currentTask = '',
    this.lastSeenAt = 0,
    this.slotId = '',
    this.approvalMode = 'confirm',
    this.allowWriteAuto = false,
    this.allowMediumAuto = false,
    this.runtimePolicy = const <String, Object?>{},
    this.apps = const <ChatAppStatus>[],
    this.tools = const <ChatDiscoveredTool>[],
    this.dialogDefaultEngineEnabled = true,
  });

  final String terminalId;

  /// 这台设备注册的助手 id，派发任务时用它（不是 terminalId）。
  final String botId;

  /// 设备归属的稳定名额 id；旧服务端为空串。
  final String slotId;

  /// 审批模式：confirm / auto / trust。
  final String approvalMode;

  /// 名额是否允许自动批准写操作；只在 [approvalMode] 为 auto 时有意义。
  final bool allowWriteAuto;

  /// 名额是否允许自动批准 L2（部分可逆）写操作。
  final bool allowMediumAuto;

  /// 设备上报的运行时策略快照（jail / 命令白名单 / 限额），可为空。
  final Map<String, Object?> runtimePolicy;

  /// 分身启动时采集的本机应用状态快照；旧服务端/旧客户端为空。
  final List<ChatAppStatus> apps;

  /// 分身按需扫描到的本机 CLI 工具；旧服务端/旧客户端为空。
  final List<ChatDiscoveredTool> tools;

  /// 分身是否开启了默认对话子动作 `dialog.dispatch`。
  ///
  /// 显式关闭时主终端提示「默认对话已关闭」而不是「无可对话动作」；
  /// 旧服务端/旧分身不上报该字段，按开启处理。
  final bool dialogDefaultEngineEnabled;

  final String name;
  final ChatDeviceKind kind;
  final String platform;
  final String version;
  final bool online;

  /// 在线且至少开放一项能力；为 false 时 [reasons] 说明原因。
  final bool ready;
  final List<String> reasons;

  /// 本机动作能力（不含聊天工具）。
  final List<String> capabilities;

  /// 其中会改动本机状态的写操作；离线时不能派发。
  final List<String> writeCapabilities;

  /// 每项能力的说明与参数 Schema，用于生成派发表单。
  final List<ChatCapabilitySpec> capabilitySpecs;

  /// 正在执行或待执行的任务摘要；空闲时为空串。
  final String currentTask;

  final int lastSeenAt;

  bool get isSatellite => kind == ChatDeviceKind.satellite;

  /// 按 id 取能力元数据；设备没上报（老版本）时返回 null。
  ChatCapabilitySpec? specFor(String actionId) {
    for (final spec in capabilitySpecs) {
      if (spec.id == actionId) {
        return spec;
      }
    }
    return null;
  }

  /// 某个动作是不是写操作：优先读元数据，缺省回落到 writeCapabilities。
  bool isWriteAction(String actionId) =>
      specFor(actionId)?.write ?? writeCapabilities.contains(actionId);

  static ChatDeviceStatus? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final terminalId = map['terminalId'];
    final botId = map['botId'];
    if (terminalId is! String || terminalId.isEmpty) {
      return null;
    }
    final name = map['name'];
    final platform = map['platform'];
    final version = map['version'];
    final currentTask = map['currentTask'];
    final lastSeenAt = map['lastSeenAt'];
    final rawSpecs = map['capabilitySpecs'];
    final specs = <ChatCapabilitySpec>[];
    if (rawSpecs is List) {
      for (final item in rawSpecs) {
        final spec = ChatCapabilitySpec.tryParse(item);
        if (spec != null) {
          specs.add(spec);
        }
      }
    }
    final apps = <ChatAppStatus>[];
    final rawApps = map['apps'];
    if (rawApps is List) {
      for (final item in rawApps) {
        final app = ChatAppStatus.tryParse(item);
        if (app != null) {
          apps.add(app);
        }
      }
    }
    final tools = <ChatDiscoveredTool>[];
    final rawTools = map['tools'];
    if (rawTools is List) {
      for (final item in rawTools) {
        final tool = ChatDiscoveredTool.tryParse(item);
        if (tool != null) {
          tools.add(tool);
        }
      }
    }
    return ChatDeviceStatus(
      terminalId: terminalId,
      botId: botId is String ? botId : '',
      name: name is String && name.isNotEmpty ? name : terminalId,
      kind: _parseDeviceKind(map['kind']),
      platform: platform is String ? normalizeChatPlatform(platform) : '',
      version: version is String ? version : '',
      online: map['online'] == true,
      ready: map['ready'] == true,
      reasons: _stringList(map['reasons']),
      capabilities: _stringList(map['capabilities']),
      writeCapabilities: _stringList(map['writeCapabilities']),
      capabilitySpecs: specs,
      currentTask: currentTask is String ? currentTask : '',
      lastSeenAt: lastSeenAt is num ? lastSeenAt.toInt() : 0,
      slotId: map['slotId'] is String ? map['slotId'] as String : '',
      approvalMode: map['approvalMode'] is String
          ? map['approvalMode'] as String
          : 'confirm',
      allowWriteAuto: map['allowWriteAuto'] == true,
      allowMediumAuto: map['allowMediumAuto'] == true,
      runtimePolicy: _jsonObject(map['runtimePolicy']),
      apps: apps,
      tools: tools,
      dialogDefaultEngineEnabled: map['dialogDefaultEngineEnabled'] != false,
    );
  }
}

/// 任务进度帧：owner 设备把执行过程回报给触发者。
/// 一条归一后的运行事件（§3.3）：进度卡时间线与重连恢复共用。
class ChatRunEvent {
  const ChatRunEvent({
    required this.seq,
    required this.kind,
    this.phase = '',
    this.text = '',
    this.tool = '',
    this.summary = '',
  });

  final int seq;
  final String kind;
  final String phase;
  final String text;
  final String tool;
  final String summary;

  static ChatRunEvent? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final seq = value['seq'];
    final kind = value['kind'];
    if (seq is! num || kind is! String || kind.trim().isEmpty) {
      return null;
    }
    String read(String key) =>
        value[key] is String ? '${value[key]}'.trim() : '';
    return ChatRunEvent(
      seq: seq.toInt(),
      kind: kind.trim(),
      phase: read('phase'),
      text: read('text'),
      tool: read('tool'),
      summary: read('summary'),
    );
  }

  static List<ChatRunEvent> parseList(Object? raw) {
    if (raw is! List) {
      return const <ChatRunEvent>[];
    }
    final result = <ChatRunEvent>[];
    for (final item in raw) {
      final event = tryParse(item);
      if (event != null) {
        result.add(event);
      }
    }
    result.sort((a, b) => a.seq.compareTo(b.seq));
    return result;
  }
}

class RemoteBotTaskProgress {
  const RemoteBotTaskProgress({
    required this.taskId,
    required this.botId,
    this.actionId = '',
    this.appId = '',
    this.channel = '',
    this.status = '',
    this.note = '',
    this.phase = '',
    this.seq = 0,
    this.at = 0,
    this.authAppId = '',
    this.authAppName = '',
    this.authUrl = '',
    this.authStatus = '',
    this.event,
    this.events = const <ChatRunEvent>[],
    this.artifact,
    this.artifacts = const <ChatFile>[],
  });

  final String taskId;
  final String botId;
  final String actionId;

  /// 应用管理任务的 `args.app` / `args.channel`；其它任务为空串。
  final String appId;
  final String channel;

  /// `accepted` / `running` / `progress` / `success` / `failed` / `timeout` / `canceled`。
  final String status;
  final String note;

  /// §6.2 远程会话阶段（thinking / tool_call / working…）；旧帧为空串。
  final String phase;

  /// 阶段序号：客户端按 taskId 丢弃乱序旧帧（与服务端同规则）。
  final int seq;
  final int at;

  /// 远端应用需要浏览器授权登录时随进度帧带回的应用信息与登录链接。
  final String authAppId;
  final String authAppName;
  final String authUrl;

  /// `required` / `authorized` / `failed`；空串表示这条进度与授权无关。
  final String authStatus;

  /// 本帧携带的单条运行事件（增量）。
  final ChatRunEvent? event;

  /// 服务端恢复/查询时附带的完整时间线（最近 50 条，按 seq 升序）。
  final List<ChatRunEvent> events;

  /// 本帧携带的单条产物（增量）。
  final ChatFile? artifact;

  /// 服务端恢复/查询时附带的产物清单。
  final List<ChatFile> artifacts;

  /// 终态：再等也不会有新的进度了。
  bool get isTerminal =>
      status == 'success' ||
      status == 'failed' ||
      status == 'timeout' ||
      status == 'canceled' ||
      status == 'expired';

  static RemoteBotTaskProgress? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final taskId = map['taskId'];
    if (taskId is! String || taskId.isEmpty) {
      return null;
    }
    final botId = map['botId'];
    final actionId = map['actionId'];
    final app = map['app'];
    final channel = map['channel'];
    final status = map['status'];
    final note = map['note'];
    final phase = map['phase'];
    final seq = map['seq'];
    final at = map['at'];
    final authAppId = map['authAppId'];
    final authAppName = map['authAppName'];
    final authUrl = map['authUrl'];
    final authStatus = map['authStatus'];
    return RemoteBotTaskProgress(
      taskId: taskId,
      botId: botId is String ? botId : '',
      actionId: actionId is String ? actionId : '',
      appId: app is String ? app : '',
      channel: channel is String ? channel : '',
      status: status is String ? status : '',
      note: note is String ? note : '',
      phase: phase is String ? phase : '',
      seq: seq is num ? seq.toInt() : 0,
      at: at is num ? at.toInt() : 0,
      authAppId: authAppId is String ? authAppId : '',
      authAppName: authAppName is String ? authAppName : '',
      authUrl: authUrl is String ? authUrl : '',
      authStatus: authStatus is String ? authStatus : '',
      event: ChatRunEvent.tryParse(map['event']),
      events: ChatRunEvent.parseList(map['events']),
      artifact: ChatFile.tryParse(map['artifact']),
      artifacts: parseChatFileList(map['artifacts']),
    );
  }
}

/// 某条消息的已读/未读名单，来自服务端 `readStatus` 应答。
class ChatReadStatus {
  const ChatReadStatus({
    required this.seq,
    required this.readers,
    required this.unread,
  });

  /// 查询的目标消息游标。
  final int seq;

  /// 已读到该消息的成员（不含发送者本人）。
  final List<ChatMember> readers;

  /// 名册里尚未读到该消息的成员（不含发送者本人）。
  final List<ChatMember> unread;

  static ChatReadStatus? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final seq = map['seq'];
    if (seq is! num) {
      return null;
    }
    List<ChatMember> parseList(Object? raw) {
      if (raw is! List) {
        return const <ChatMember>[];
      }
      return [
        for (final item in raw)
          if (ChatMember.tryParse(item) != null) ChatMember.tryParse(item)!,
      ];
    }

    return ChatReadStatus(
      seq: seq.toInt(),
      readers: parseList(map['readers']),
      unread: parseList(map['unread']),
    );
  }
}

class ChatFile {
  const ChatFile({
    required this.id,
    required this.name,
    required this.size,
    required this.contentType,
    required this.url,
  });

  final String id;
  final String name;
  final int size;
  final String contentType;
  final String url;

  static ChatFile? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    final name = map['name'];
    final url = map['url'];
    if (id is! String || name is! String || url is! String || url.isEmpty) {
      return null;
    }
    final size = map['size'];
    final contentType = map['contentType'];
    return ChatFile(
      id: id,
      name: name,
      size: size is num ? size.toInt() : 0,
      contentType: contentType is String ? contentType : '',
      url: url,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'size': size,
    'contentType': contentType,
    'url': url,
  };
}

enum ChatMessageKind { text, file, system, bot, confirm, interaction }

/// 机器人在聊天里发起的「写操作确认」状态。
enum BotConfirmStatus { pending, approved, rejected, expired }

BotConfirmStatus _parseBotConfirmStatus(Object? value) {
  return switch (value) {
    'approved' => BotConfirmStatus.approved,
    'rejected' => BotConfirmStatus.rejected,
    'expired' => BotConfirmStatus.expired,
    _ => BotConfirmStatus.pending,
  };
}

/// 机器人写操作确认卡片的结构化数据。
///
/// 由 owner 设备的常驻代理通过服务端广播到房间，任意终端点一下即可批准。
/// 与纯文本弹窗相比，这是一条会进聊天记录的 [ChatMessageKind.confirm] 消息；
/// `text` 只作为不支持结构化渲染时的兜底摘要。
class ChatBotConfirm {
  const ChatBotConfirm({
    required this.status,
    this.actionLabel = '',
    this.target = '',
    this.requesterName = '',
    this.responderName = '',
    this.expiresAt,
    this.isApproval = false,
  });

  final BotConfirmStatus status;

  /// 动作名称，例如「执行自动化任务」。
  final String actionLabel;

  /// 具体对象，例如「检测库存（check_stock）」。
  final String target;

  /// 触发这次写操作的终端显示名。
  final String requesterName;

  /// 实际点确认/拒绝的终端显示名；未处理时为空串。
  final String responderName;

  /// 服务端给的过期时间（本地时间）；超过后按钮失效。
  final DateTime? expiresAt;

  /// 派发前审批卡：只有主终端能点；目标端写确认卡为 false。
  final bool isApproval;

  bool get isPending => status == BotConfirmStatus.pending;

  /// 仍在等待、但已经过了有效期（服务端可能还没来得及改成 expired）。
  bool get isExpiredByClock {
    final at = expiresAt;
    return status == BotConfirmStatus.pending &&
        at != null &&
        DateTime.now().isAfter(at);
  }

  /// 是否还能点击确认/拒绝。
  bool get isActionable => isPending && !isExpiredByClock;

  static ChatBotConfirm? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final actionLabel = map['actionLabel'];
    final target = map['target'];
    final requesterName = map['requesterName'];
    final responderName = map['responderName'];
    final expiresAt = map['expiresAt'];
    return ChatBotConfirm(
      status: _parseBotConfirmStatus(map['status']),
      actionLabel: actionLabel is String ? actionLabel : '',
      target: target is String ? target : '',
      requesterName: requesterName is String ? requesterName : '',
      responderName: responderName is String ? responderName : '',
      expiresAt: expiresAt is num
          ? DateTime.fromMillisecondsSinceEpoch(expiresAt.toInt())
          : null,
      isApproval: map['approval'] == true,
    );
  }
}

/// 交互卡选项与详情（§3.4）。
class ChatInteractionOption {
  const ChatInteractionOption({
    required this.id,
    required this.label,
    this.risk = '',
  });

  final String id;
  final String label;
  final String risk;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'label': label,
    if (risk.isNotEmpty) 'risk': risk,
  };

  static ChatInteractionOption? tryParse(Object? value) {
    if (value is String) {
      final text = value.trim();
      return text.isEmpty ? null : ChatInteractionOption(id: text, label: text);
    }
    if (value is! Map) {
      return null;
    }
    final id = value['id'] is String ? '${value['id']}'.trim() : '';
    final label = value['label'] is String ? '${value['label']}'.trim() : '';
    if (id.isEmpty && label.isEmpty) {
      return null;
    }
    return ChatInteractionOption(
      id: id.isEmpty ? label : id,
      label: label.isEmpty ? id : label,
      risk: value['risk'] is String ? '${value['risk']}'.trim() : '',
    );
  }
}

class ChatInteractionDetails {
  const ChatInteractionDetails({
    this.tool = '',
    this.command = '',
    this.paths = const <String>[],
    this.diffSummary = '',
  });

  final String tool;
  final String command;
  final List<String> paths;
  final String diffSummary;

  bool get isEmpty =>
      tool.isEmpty && command.isEmpty && paths.isEmpty && diffSummary.isEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (tool.isNotEmpty) 'tool': tool,
    if (command.isNotEmpty) 'command': command,
    if (paths.isNotEmpty) 'paths': paths,
    if (diffSummary.isNotEmpty) 'diffSummary': diffSummary,
  };

  static ChatInteractionDetails? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final rawPaths = value['paths'];
    final details = ChatInteractionDetails(
      tool: value['tool'] is String ? '${value['tool']}'.trim() : '',
      command: value['command'] is String ? '${value['command']}'.trim() : '',
      paths: rawPaths is List
          ? <String>[
              for (final item in rawPaths)
                if (item is String && item.trim().isNotEmpty) item.trim(),
            ]
          : const <String>[],
      diffSummary: value['diffSummary'] is String
          ? '${value['diffSummary']}'.trim()
          : '',
    );
    return details.isEmpty ? null : details;
  }
}

/// 应用交互卡（提问 / 权限请求，§3.4）。
class ChatInteraction {
  const ChatInteraction({
    required this.interactionId,
    required this.kind,
    required this.prompt,
    this.taskId = '',
    this.options = const <ChatInteractionOption>[],
    this.multiSelect = false,
    this.allowFreeText = false,
    this.details,
    this.status = 'pending',
    this.answer = '',
    this.answeredBy = '',
    this.answeredAt = 0,
    this.expiresAt = 0,
  });

  final String interactionId;
  final String taskId;
  final String kind;
  final String prompt;
  final List<ChatInteractionOption> options;
  final bool multiSelect;
  final bool allowFreeText;
  final ChatInteractionDetails? details;
  final String status;
  final String answer;
  final String answeredBy;
  final int answeredAt;
  final int expiresAt;

  bool get isPermission => kind == 'permission';
  bool get isPending => status == 'pending';
  bool get isExpiredByClock =>
      isPending &&
      expiresAt > 0 &&
      DateTime.now().millisecondsSinceEpoch > expiresAt;
  bool get isActionable => isPending && !isExpiredByClock;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'interactionId': interactionId,
    if (taskId.isNotEmpty) 'taskId': taskId,
    'kind': kind,
    'prompt': prompt,
    if (options.isNotEmpty)
      'options': <Map<String, dynamic>>[
        for (final option in options) option.toJson(),
      ],
    if (multiSelect) 'multiSelect': true,
    if (allowFreeText) 'allowFreeText': true,
    if (details != null) 'details': details!.toJson(),
    'status': status,
    if (answer.isNotEmpty) 'answer': answer,
    if (answeredBy.isNotEmpty) 'answeredBy': answeredBy,
    if (answeredAt > 0) 'answeredAt': answeredAt,
    if (expiresAt > 0) 'expiresAt': expiresAt,
  };

  static ChatInteraction? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final interactionId = value['interactionId'];
    if (interactionId is! String || interactionId.trim().isEmpty) {
      return null;
    }
    final rawOptions = value['options'];
    final options = <ChatInteractionOption>[];
    if (rawOptions is List) {
      for (final item in rawOptions) {
        final option = ChatInteractionOption.tryParse(item);
        if (option != null) {
          options.add(option);
        }
      }
    }
    String read(String key) =>
        value[key] is String ? '${value[key]}'.trim() : '';
    final kind = read('kind') == 'permission' ? 'permission' : 'question';
    return ChatInteraction(
      interactionId: interactionId.trim(),
      taskId: read('taskId'),
      kind: kind,
      prompt: read('prompt'),
      options: options,
      multiSelect: value['multiSelect'] == true,
      allowFreeText:
          value['allowFreeText'] == true ||
          (kind == 'question' && options.isEmpty),
      details: ChatInteractionDetails.tryParse(value['details']),
      status: read('status').isEmpty ? 'pending' : read('status'),
      answer: read('answer'),
      answeredBy: read('answeredBy'),
      answeredAt: value['answeredAt'] is num
          ? (value['answeredAt'] as num).toInt()
          : 0,
      expiresAt: value['expiresAt'] is num
          ? (value['expiresAt'] as num).toInt()
          : 0,
    );
  }
}

/// 机器人结果卡里的一个字段。
class ChatCardField {
  const ChatCardField({
    required this.label,
    required this.value,
    this.mono = false,
  });

  final String label;
  final String value;

  /// 路径、命令等适合等宽显示的字段。
  final bool mono;

  static ChatCardField? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final label = value['label'];
    final text = value['value'];
    if (label is! String || text is! String) {
      return null;
    }
    final labelText = label.trim();
    final valueText = text.trim();
    if (labelText.isEmpty || valueText.isEmpty) {
      return null;
    }
    return ChatCardField(
      label: labelText,
      value: valueText,
      mono: value['mono'] == true,
    );
  }
}

/// 机器人结果卡：由服务端把结构化结果整理成字段，客户端直接渲染。
///
/// `kind` 仍是 [ChatMessageKind.bot]，正文 [ChatMessage.text] 保留给旧客户端
/// 与不支持卡片的宿主兜底；卡片只是更易读的展示层，不改变消息语义。
class ChatMessageCard {
  const ChatMessageCard({
    this.type = '',
    required this.title,
    this.subtitle = '',
    this.tone = 'neutral',
    this.fields = const <ChatCardField>[],
  });

  final String type;
  final String title;
  final String subtitle;

  /// 视觉语气：`neutral` / `success` / `warning` / `error`。
  final String tone;
  final List<ChatCardField> fields;

  static ChatMessageCard? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final title = value['title'];
    if (title is! String || title.trim().isEmpty) {
      return null;
    }
    final fields = <ChatCardField>[];
    final rawFields = value['fields'];
    if (rawFields is List) {
      for (final item in rawFields) {
        final field = ChatCardField.tryParse(item);
        if (field != null) {
          fields.add(field);
        }
      }
    }
    final type = value['type'];
    final subtitle = value['subtitle'];
    final rawTone = value['tone'];
    return ChatMessageCard(
      type: type is String ? type.trim() : '',
      title: title.trim(),
      subtitle: subtitle is String ? subtitle.trim() : '',
      tone: switch (rawTone) {
        'success' => 'success',
        'warning' => 'warning',
        'error' => 'error',
        _ => 'neutral',
      },
      fields: fields,
    );
  }
}

/// 一条聊天消息的结构化正文。
///
/// 展示层只对这一种 sealed 类型做穷尽 switch：新增一种消息形态时，解析、
/// 分组与渲染三处都会编译报错，不会再出现「kind + card/confirm 两个可选字段
/// 组合出非法状态」或漏改某处判断的问题。这是编译期注册的扩展点——不提供
/// 运行时注册表，未知形态在线协议层直接降级成普通文本。
sealed class ChatMessageBody {
  const ChatMessageBody({this.text = ''});

  /// 线协议里的 `text`，始终保留给不认识本类型的旧客户端兜底。
  final String text;

  /// 只在写回线协议时使用；展示逻辑一律 switch [ChatMessageBody] 本身。
  ChatMessageKind get wireKind;

  /// 消息分组用的稳定标识；同类型连续消息合并，不同类型另起一块。
  String get groupKey;

  /// 从服务端消息帧还原；优先级沿用旧版 `ChatMessage.tryParse` 的展示判断：
  /// 进度卡 > 确认卡 > 结果卡 > 文件 > 系统 > 机器人文本 > 普通文本。
  static ChatMessageBody tryParse(Map<String, dynamic> map) {
    final text = map['text'] is String ? map['text'] as String : '';
    final progress = tryParseProgress(map['progress'], fallbackText: text);
    if (progress != null) {
      return progress;
    }
    final interaction = ChatInteraction.tryParse(map['interaction']);
    if (interaction != null) {
      return ChatInteractionBody(interaction: interaction, text: text);
    }
    final confirm = ChatBotConfirm.tryParse(map['confirm']);
    if (confirm != null) {
      return ChatConfirmBody(confirm: confirm, text: text);
    }
    final card = ChatMessageCard.tryParse(map['card']);
    if (card != null) {
      return ChatBotCardBody(card: card, text: text);
    }
    final file = ChatFile.tryParse(map['file']);
    if (file != null) {
      return ChatFileBody(file: file, text: text);
    }
    return switch (map['kind']) {
      'system' => ChatSystemBody(text: text),
      'bot' => ChatBotTextBody(text: text),
      _ => ChatTextBody(text: text),
    };
  }

  /// 进度卡尚无常设线协议帧：服务端可选地带 `progress` 结构即可启用。
  static ChatProgressBody? tryParseProgress(
    Object? value, {
    required String fallbackText,
  }) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    String read(String key) =>
        map[key] is String ? (map[key] as String).trim() : '';
    final label = read('label');
    if (label.isEmpty) {
      return null;
    }
    final status = read('status');
    return ChatProgressBody(
      runId: read('runId'),
      taskId: read('taskId'),
      actionId: read('actionId'),
      appId: read('app'),
      label: label,
      status: status.isEmpty ? 'running' : status,
      note: read('note'),
      phase: read('phase'),
      events: ChatRunEvent.parseList(map['events']),
      artifacts: parseChatFileList(map['artifacts']),
      text: read('text').isEmpty ? fallbackText : read('text'),
    );
  }

  /// 兼容旧的构造方式：参数保持原样，内部立刻归一成 sealed 正文。
  static ChatMessageBody fromWire({
    required ChatMessageKind kind,
    required String text,
    ChatFile? file,
    ChatBotConfirm? confirm,
    ChatMessageCard? card,
  }) {
    if (confirm != null) {
      return ChatConfirmBody(confirm: confirm, text: text);
    }
    if (card != null) {
      return ChatBotCardBody(card: card, text: text);
    }
    if (file != null) {
      return ChatFileBody(file: file, text: text);
    }
    return switch (kind) {
      ChatMessageKind.system => ChatSystemBody(text: text),
      ChatMessageKind.bot => ChatBotTextBody(text: text),
      _ => ChatTextBody(text: text),
    };
  }
}

/// 普通文本消息。
final class ChatTextBody extends ChatMessageBody {
  const ChatTextBody({super.text});

  @override
  ChatMessageKind get wireKind => ChatMessageKind.text;

  @override
  String get groupKey => 'text';
}

/// 机器人纯文本回复（没有结构化卡片时）。
final class ChatBotTextBody extends ChatMessageBody {
  const ChatBotTextBody({super.text});

  @override
  ChatMessageKind get wireKind => ChatMessageKind.bot;

  @override
  String get groupKey => 'bot';
}

/// 系统提示；不进气泡，单独一行展示。
final class ChatSystemBody extends ChatMessageBody {
  const ChatSystemBody({super.text});

  @override
  ChatMessageKind get wireKind => ChatMessageKind.system;

  @override
  String get groupKey => 'system';
}

/// 文件消息，文本是文件说明。
final class ChatFileBody extends ChatMessageBody {
  const ChatFileBody({required this.file, super.text});

  final ChatFile file;

  @override
  ChatMessageKind get wireKind => ChatMessageKind.file;

  @override
  String get groupKey => 'file';
}

/// 机器人结果卡；`text` 是不支持卡片渲染时的兜底摘要。
final class ChatBotCardBody extends ChatMessageBody {
  const ChatBotCardBody({required this.card, super.text});

  final ChatMessageCard card;

  @override
  ChatMessageKind get wireKind => ChatMessageKind.bot;

  @override
  String get groupKey => 'card';
}

/// 写操作确认卡；正文只是兜底摘要。
final class ChatConfirmBody extends ChatMessageBody {
  const ChatConfirmBody({required this.confirm, super.text});

  final ChatBotConfirm confirm;

  @override
  ChatMessageKind get wireKind => ChatMessageKind.confirm;

  @override
  String get groupKey => 'confirm';
}

/// 应用交互卡（提问 / 权限请求）；正文只是兜底摘要。
final class ChatInteractionBody extends ChatMessageBody {
  const ChatInteractionBody({required this.interaction, super.text});

  final ChatInteraction interaction;

  @override
  ChatMessageKind get wireKind => ChatMessageKind.interaction;

  @override
  String get groupKey => 'interaction';
}

/// 执行中进度卡：一个 run 内按稳定 id 更新，不刷屏。
final class ChatProgressBody extends ChatMessageBody {
  const ChatProgressBody({
    this.runId = '',
    this.taskId = '',
    this.actionId = '',
    this.appId = '',
    required this.label,
    this.status = 'running',
    this.note = '',
    this.phase = '',
    this.authAppId = '',
    this.authAppName = '',
    this.authUrl = '',
    this.authStatus = '',
    this.events = const <ChatRunEvent>[],
    this.artifacts = const <ChatFile>[],
    super.text,
  });

  final String runId;
  final String taskId;
  final String actionId;

  /// 应用管理任务的目标应用 id（来自 args.app）；其它任务为空串。
  final String appId;
  final String label;
  final String status;
  final String note;

  /// §6.3：阶段标签（thinking / tool_call / working / waiting_approval…）。
  /// 空串时按 status 显示短文案。
  final String phase;

  /// 远端应用需要浏览器授权登录时的应用名与登录链接；空串表示无授权提示。
  final String authAppId;
  final String authAppName;
  final String authUrl;

  /// `required` / `authorized` / `failed`；空串表示与授权无关。
  final String authStatus;

  /// 运行事件时间线（按 seq 升序），桌面端进度卡按它展示过程。
  final List<ChatRunEvent> events;

  /// 任务产物（已上传文件仓，可下载）。
  final List<ChatFile> artifacts;

  bool get isTerminal =>
      status == 'success' ||
      status == 'failed' ||
      status == 'timeout' ||
      status == 'expired' ||
      status == 'canceled' ||
      status == 'rejected';

  /// 在途状态：提供取消入口（主终端可取消本会话在途轮次）。
  bool get isCancelable => !isTerminal && taskId.isNotEmpty;

  @override
  ChatMessageKind get wireKind => ChatMessageKind.bot;

  @override
  String get groupKey => 'progress';
}

/// 自己发出的消息的送达状态。
///
/// - [sending]：已乐观插入、等待服务端确认（旧字段 `pending` 的语义）。
/// - [failed]：本次发送被拒绝 / 超时 / 断线未确认，可点「重试」复用同一 id 重发。
/// - [sent]：已被服务端广播或 `message_ack` 确认（历史与别人的消息都是此状态）。
enum ChatMessageSendState { sending, failed, sent }

/// 消息信封：只保留所有类型共有的字段，正文由 [body] 单一承载。
class ChatMessage {
  factory ChatMessage({
    required String id,
    required String room,
    required ChatMember from,
    required ChatMessageKind kind,
    required String text,
    required DateTime createdAt,
    String? topicId,
    ChatFile? file,
    List<ChatFile> attachments = const <ChatFile>[],
    int? seq,
    bool recalled = false,
    bool pending = false,
    ChatMessageSendState? sendState,
    String? sendError,
    ChatBotConfirm? confirm,
    ChatMessageCard? card,
  }) {
    return ChatMessage._(
      id: id,
      room: room,
      from: from,
      createdAt: createdAt,
      topicId: topicId,
      seq: seq,
      recalled: recalled,
      sendState:
          sendState ??
          (pending ? ChatMessageSendState.sending : ChatMessageSendState.sent),
      sendError: sendError,
      attachments: attachments,
      body: ChatMessageBody.fromWire(
        kind: kind,
        text: text,
        file: file,
        confirm: confirm,
        card: card,
      ),
    );
  }

  /// 直接用已构造好的正文建消息；进度卡按 taskId 就地更新时走这里。
  factory ChatMessage.fromBody({
    required String id,
    required String room,
    required ChatMember from,
    required DateTime createdAt,
    required ChatMessageBody body,
    String? topicId,
    int? seq,
    bool recalled = false,
    bool pending = false,
    ChatMessageSendState? sendState,
    String? sendError,
    List<ChatFile> attachments = const <ChatFile>[],
  }) {
    return ChatMessage._(
      id: id,
      room: room,
      from: from,
      createdAt: createdAt,
      topicId: topicId,
      seq: seq,
      recalled: recalled,
      sendState:
          sendState ??
          (pending ? ChatMessageSendState.sending : ChatMessageSendState.sent),
      sendError: sendError,
      attachments: attachments,
      body: body,
    );
  }

  ChatMessage._({
    required this.id,
    required this.room,
    required this.from,
    required this.createdAt,
    required this.body,
    this.topicId,
    this.seq,
    this.recalled = false,
    this.sendState = ChatMessageSendState.sent,
    this.sendError,
    this.attachments = const <ChatFile>[],
  });

  /// 换正文不换信封；进度卡更新时保留首次出现的位置与时间。
  ChatMessage withBody(ChatMessageBody next) => ChatMessage._(
    id: id,
    room: room,
    from: from,
    createdAt: createdAt,
    topicId: topicId,
    seq: seq,
    recalled: recalled,
    sendState: sendState,
    sendError: sendError,
    attachments: attachments,
    body: next,
  );

  /// 只改发送状态（以及服务端确认后补上的 seq / topicId），保留位置与时间。
  ChatMessage withSendState(
    ChatMessageSendState state, {
    String? sendError,
    int? seq,
    String? topicId,
  }) => ChatMessage._(
    id: id,
    room: room,
    from: from,
    createdAt: createdAt,
    topicId: topicId ?? this.topicId,
    seq: seq ?? this.seq,
    recalled: recalled,
    sendState: state,
    sendError: state == ChatMessageSendState.failed ? sendError : null,
    attachments: attachments,
    body: body,
  );

  final String id;
  final String room;
  final ChatMember from;
  final DateTime createdAt;
  final ChatMessageBody body;

  /// 随这条消息发送的附件（远程应用会话任务输入）；普通文本/文件消息为空。
  final List<ChatFile> attachments;

  /// 所属协作主题；普通闲聊为空。
  final String? topicId;

  /// 服务端持久化后分配的自增游标，用于历史分页。
  ///
  /// 本地乐观插入、尚未被服务端确认的消息为 null。
  final int? seq;

  /// 是否已被发送者撤回（墓碑）。为 true 时正文与文件已在服务端清空，
  /// 界面渲染成「xxx 撤回了一条消息」。缺省（旧记录）视为未撤回。
  final bool recalled;

  /// 自己发出消息的送达状态；历史消息、别人的消息恒为 [ChatMessageSendState.sent]。
  final ChatMessageSendState sendState;

  /// 发送失败的原因（仅 [sendState] 为 failed 时非空）。
  final String? sendError;

  /// 乐观插入：消息已发到本地但尚未收到服务端确认广播。为 true 时气泡半透明显示。
  ///
  /// 兼容旧字段：等价于 `sendState == ChatMessageSendState.sending`。
  bool get pending => sendState == ChatMessageSendState.sending;

  /// 发送失败：保留气泡并允许复用同一 id 重试。
  bool get failed => sendState == ChatMessageSendState.failed;

  /// 是否还没被服务端确认（发送中或发送失败）。
  bool get isUnconfirmed => sendState != ChatMessageSendState.sent;

  /// 线协议语义；展示逻辑不要读这个字段，改读 [body]。
  ChatMessageKind get kind => body.wireKind;

  /// 兜底摘要，与线协议 `text` 保持一致。
  String get text => body.text;

  ChatFile? get file => switch (body) {
    ChatFileBody(:final file) => file,
    _ => null,
  };

  ChatBotConfirm? get confirm => switch (body) {
    ChatConfirmBody(:final confirm) => confirm,
    _ => null,
  };

  ChatInteraction? get interaction => switch (body) {
    ChatInteractionBody(:final interaction) => interaction,
    _ => null,
  };

  ChatMessageCard? get card => switch (body) {
    ChatBotCardBody(:final card) => card,
    _ => null,
  };

  bool get isSystem => body is ChatSystemBody;

  static ChatMessage? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    final from = ChatMember.tryParse(map['from']);
    if (id is! String || id.isEmpty || from == null) {
      return null;
    }
    final room = map['room'];
    final createdAt = map['createdAt'];
    final seq = map['seq'];
    final rawState = map['sendState'];
    final sendState = switch (rawState) {
      'sending' => ChatMessageSendState.sending,
      'failed' => ChatMessageSendState.failed,
      'sent' => ChatMessageSendState.sent,
      _ =>
        map['pending'] == true
            ? ChatMessageSendState.sending
            : ChatMessageSendState.sent,
    };
    final rawError = map['sendError'];
    return ChatMessage._(
      id: id,
      room: room is String ? room : '',
      from: from,
      createdAt: createdAt is num
          ? DateTime.fromMillisecondsSinceEpoch(createdAt.toInt())
          : DateTime.now(),
      topicId: _optionalString(map['topicId']),
      seq: seq is num ? seq.toInt() : null,
      recalled: map['recalled'] == true,
      sendState: sendState,
      sendError: rawError is String && rawError.isNotEmpty ? rawError : null,
      attachments: parseChatFileList(map['attachments']),
      body: ChatMessageBody.tryParse(map),
    );
  }
}

/// 解析线协议里的附件数组（`attachments`）；非法条目直接丢弃。
List<ChatFile> parseChatFileList(Object? raw) {
  if (raw is! List) {
    return const <ChatFile>[];
  }
  final result = <ChatFile>[];
  for (final item in raw) {
    final file = ChatFile.tryParse(item);
    if (file != null) {
      result.add(file);
    }
  }
  return result;
}

String? _optionalString(Object? value) {
  if (value is! String) {
    return null;
  }
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// 聊天侧会话单元的种类。
///
/// - [group]：任务群。多个终端共享上下文，`@` 助手才派发，应用/项目可选。
/// - [complex]：复杂任务。恰好一台执行分身 + 必选应用动作 + 必选项目，
///   每条消息直达应用并续接同一段应用会话。
///
/// 两者共用同一套时间线、分页与归档；差异只在成员规则、必填项与派发方式。
abstract final class ChatTopicKind {
  static const String group = 'group';
  static const String complex = 'complex';

  /// 旧数据没有 `kind`，一律按任务群处理。
  static String normalize(Object? raw) => raw == complex ? complex : group;
}

/// 分身对话模式（satellite-dialog-design §4.3）；服务端帧 dialogMode 字段。
abstract final class ChatTopicDialogMode {
  static const String remoteAgent = 'remote_agent';
  static const String controller = 'controller';

  /// 非法值归空串（旧数据/任务群）。
  static String normalize(Object? raw) =>
      raw == remoteAgent || raw == controller ? '$raw' : '';
}

/// §4.4 会话轮次执行态：由该 topic 下未终态 / 最近一条 bot_tasks 派生，
/// 不新增独立状态；服务端随 topic 列表下发。
class ChatTopicRun {
  const ChatTopicRun({
    this.taskId = '',
    this.state = 'idle',
    this.phase = '',
    this.label = '',
    this.updatedAt = 0,
    this.events = const <ChatRunEvent>[],
    this.artifacts = const <ChatFile>[],
  });

  final String taskId;

  /// `idle / queued / thinking / tool_call / working / waiting_approval /
  /// done / failed / canceled`。
  final String state;
  final String phase;
  final String label;
  final int updatedAt;

  /// 当前轮次最近运行事件（重进会话恢复时间线）。
  final List<ChatRunEvent> events;

  /// 当前轮次产物（重进会话恢复下载入口）。
  final List<ChatFile> artifacts;

  bool get isActive =>
      state == 'queued' ||
      state == 'thinking' ||
      state == 'tool_call' ||
      state == 'working' ||
      state == 'waiting_input' ||
      state == 'waiting_approval';

  static ChatTopicRun? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final state = map['state'];
    if (state is! String || state.isEmpty) {
      return null;
    }
    final taskId = map['taskId'];
    final phase = map['phase'];
    final label = map['label'];
    final updatedAt = map['updatedAt'];
    return ChatTopicRun(
      taskId: taskId is String ? taskId : '',
      state: state,
      phase: phase is String ? phase : '',
      label: label is String ? label : '',
      updatedAt: updatedAt is num ? updatedAt.toInt() : 0,
      events: ChatRunEvent.parseList(map['events']),
      artifacts: parseChatFileList(map['artifacts']),
    );
  }
}

/// §4.4/§6.3：轮次状态短文案（列表徽标与进度卡共用）。
String chatRunStateLabel(String state) {
  return switch (state) {
    'queued' => '排队中',
    'thinking' => '思考中',
    'tool_call' => '调用工具',
    'working' => '执行中',
    'waiting_input' => '待回答',
    'waiting_approval' => '待确认',
    'done' => '已完成',
    'failed' => '失败',
    'canceled' => '已取消',
    'idle' || '' => '',
    // 执行端自定义的细粒度阶段（如 OpenCode 的 step-finish）原样展示，
    // 避免未知阶段渲染出空标签。
    final value => value.length <= 16 ? value : '执行中',
  };
}

/// 聊天侧协作主题：上下文容器与任务追踪单位（与日记「主题」完全独立）。
class ChatTopic {
  const ChatTopic({
    required this.id,
    required this.name,
    required this.nameSource,
    required this.origin,
    required this.appId,
    required this.status,
    required this.createdBy,
    required this.createdAt,
    required this.lastActiveAt,
    this.kind = ChatTopicKind.group,
    this.dialogMode = '',
    this.instanceId = '',
    this.run,
    this.actionId = '',
    this.projectId = '',
    this.scopeType = '',
    this.scopeId = '',
    this.participants = const <String>[],
    this.appSessionId = '',
    this.invokeArgs = const <String, dynamic>{},
    this.seedSeq,
    this.archivedAt,
  });

  final String id;
  final String name;
  final String nameSource;
  final String origin;
  final String appId;

  /// 会话种类：[ChatTopicKind.group] 或 [ChatTopicKind.complex]。
  final String kind;

  /// 分身对话模式（satellite-dialog-design §4.3）：
  /// '' 旧数据/任务群；'remote_agent' 远程 agent 会话；'controller' 分身控制器会话。
  final String dialogMode;

  /// 分身对话归属实例（terminal_slots.id）；非分身对话或未归属为空串。
  final String instanceId;

  /// §4.4 当前轮执行态；服务端未带（旧版本）时为 null。
  final ChatTopicRun? run;

  /// 复杂任务绑定的应用动作 id（如 `workbuddy.run`）；任务群为空串。
  ///
  /// 动作必须带 `instruction` 参数：复杂任务把每条消息文本原样当指令下发。
  final String actionId;

  /// 主题绑定的项目注册表 id；任务群可空，复杂任务必填。
  final String projectId;

  /// 工作范围：'' / project / group。
  final String scopeType;

  /// 工作范围稳定 id；group 范围指向账号工程分组。
  final String scopeId;

  /// 参与本主题的终端 id；非参与终端不能在该主题里 @ 机器人。
  ///
  /// 复杂任务恰好一个：那台执行分身（主终端是操作者，不入名单）。
  final List<String> participants;

  /// 复杂任务续接的应用会话 id；服务端保存，随任务下发并在执行后回写。
  final String appSessionId;

  /// 远程应用会话绑定的运行参数（不含 `instruction`）：随主题创建/编辑保存，
  /// 每轮派发时与当前消息文本合并成 `app.invoke` 的 args。
  final Map<String, dynamic> invokeArgs;

  final String status;
  final String createdBy;
  final int createdAt;
  final int lastActiveAt;
  final int? seedSeq;
  final int? archivedAt;

  bool get isArchived => status == 'archived';
  bool get isSleeping => status == 'sleeping';
  bool get isAuto => origin == 'auto';
  bool get isComplex => kind == ChatTopicKind.complex;
  bool get nameLocked => nameSource == 'user';

  /// 分身对话会话（remote_agent / controller）。
  bool get isSatelliteDialog => dialogMode.isNotEmpty;

  /// 分身控制器会话。
  bool get isControllerDialog => dialogMode == ChatTopicDialogMode.controller;

  /// 复杂任务的唯一执行终端；不是复杂任务或名单异常时返回空串。
  String get executorTerminalId =>
      isComplex && participants.length == 1 ? participants.first : '';

  DateTime get lastActive => DateTime.fromMillisecondsSinceEpoch(lastActiveAt);

  static ChatTopic? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    final name = map['name'];
    if (id is! String || id.isEmpty || name is! String) {
      return null;
    }
    return ChatTopic(
      id: id,
      name: name,
      nameSource: '${map['nameSource'] ?? 'auto'}',
      origin: '${map['origin'] ?? 'auto'}',
      kind: ChatTopicKind.normalize(map['kind']),
      dialogMode:
          map['dialogMode'] == 'remote_agent' ||
              map['dialogMode'] == 'controller'
          ? '${map['dialogMode']}'
          : '',
      instanceId: _optionalString(map['instanceId']) ?? '',
      run: ChatTopicRun.tryParse(map['run']),
      appId: _optionalString(map['appId']) ?? '',
      actionId: _optionalString(map['actionId']) ?? '',
      projectId: _optionalString(map['projectId']) ?? '',
      scopeType: _optionalString(map['scopeType']) ?? '',
      scopeId: _optionalString(map['scopeId']) ?? '',
      participants: _stringList(map['participants']),
      appSessionId: _optionalString(map['appSessionId']) ?? '',
      invokeArgs: Map<String, dynamic>.from(_jsonObject(map['invokeArgs'])),
      status: '${map['status'] ?? 'open'}',
      createdBy: '${map['createdBy'] ?? ''}',
      createdAt: map['createdAt'] is num
          ? (map['createdAt'] as num).toInt()
          : 0,
      lastActiveAt: map['lastActiveAt'] is num
          ? (map['lastActiveAt'] as num).toInt()
          : 0,
      seedSeq: map['seedSeq'] is num ? (map['seedSeq'] as num).toInt() : null,
      archivedAt: map['archivedAt'] is num
          ? (map['archivedAt'] as num).toInt()
          : null,
    );
  }
}

/// 卡片类正文：确认、结果、进度，都要求独立成块。
bool _isCardBody(ChatMessageBody body) => switch (body) {
  ChatConfirmBody() ||
  ChatInteractionBody() ||
  ChatBotCardBody() ||
  ChatProgressBody() => true,
  _ => false,
};

/// 同一个人连续发的消息是否要另起一块。
///
/// 换人、换消息类型（文字/文件）、系统提示，或间隔超过
/// [kChatGroupGapMinutes] 分钟时另起一块；其余情况沿用上一块，
/// 后续消息不再重复显示发送者名与时间。
bool startsNewChatGroup(List<ChatMessage> messages, int index) {
  if (index <= 0) {
    return true;
  }
  final previous = messages[index - 1];
  final current = messages[index];
  if (previous.isSystem || current.isSystem) {
    return true;
  }
  // 确认卡、结果卡与进度卡始终单独成块，前后都不和普通气泡挤在同一组里。
  if (_isCardBody(current.body) || _isCardBody(previous.body)) {
    return true;
  }
  if (previous.from.id != current.from.id) {
    return true;
  }
  if (previous.body.groupKey != current.body.groupKey) {
    return true;
  }
  return current.createdAt.difference(previous.createdAt).inMinutes.abs() >=
      kChatGroupGapMinutes;
}

/// 任务交接产物：文件、来源任务或一段交接引用。
class ChatHandoffArtifact {
  const ChatHandoffArtifact({
    this.kind = 'text',
    required this.ref,
    this.label = '',
    this.url = '',
  });

  final String kind;
  final String ref;
  final String label;
  final String url;

  static ChatHandoffArtifact? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final ref = value['ref'];
    if (ref is! String || ref.trim().isEmpty) {
      return null;
    }
    final kind = value['kind'];
    final label = value['label'];
    final url = value['url'];
    return ChatHandoffArtifact(
      kind: kind is String && kind.trim().isNotEmpty ? kind.trim() : 'text',
      ref: ref.trim(),
      label: label is String ? label.trim() : '',
      url: url is String ? url.trim() : '',
    );
  }
}

/// 任务交接记录：从一条分身任务结果交给群内另一个分身继续。
class ChatHandoff {
  const ChatHandoff({
    required this.id,
    required this.topicId,
    this.fromTaskId = '',
    this.fromTerminalId = '',
    this.fromBotName = '',
    this.toTerminalId = '',
    this.toBotName = '',
    this.summary = '',
    this.artifacts = const <ChatHandoffArtifact>[],
    this.status = 'pending',
    this.hops = 1,
    this.error = '',
    this.dispatchTaskId = '',
    this.createdAt = 0,
    this.updatedAt = 0,
  });
  // 时间戳统一存毫秒，与线协议一致，避免 const 构造依赖 DateTime。

  final String id;
  final String topicId;
  final String fromTaskId;
  final String fromTerminalId;
  final String fromBotName;
  final String toTerminalId;
  final String toBotName;
  final String summary;
  final List<ChatHandoffArtifact> artifacts;
  final String status;
  final int hops;
  final String error;
  final String dispatchTaskId;
  final int createdAt;
  final int updatedAt;

  /// 交接终态：不再回退。
  bool get isTerminal =>
      status == 'done' ||
      status == 'failed' ||
      status == 'canceled' ||
      status == 'expired';

  /// 交接状态的中文标签，供界面展示。
  String get statusLabel => switch (status) {
    'pending' => '待接管',
    'accepted' => '已被接管',
    'running' => '接管执行中',
    'done' => '已完成',
    'failed' => '失败',
    'canceled' => '已取消',
    'expired' => '已过期',
    _ => status,
  };

  static ChatHandoff? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    final topicId = value['topicId'];
    if (id is! String || id.trim().isEmpty) {
      return null;
    }
    String read(String key) =>
        value[key] is String ? (value[key] as String).trim() : '';
    final artifacts = <ChatHandoffArtifact>[];
    final rawArtifacts = value['artifacts'];
    if (rawArtifacts is List) {
      for (final item in rawArtifacts) {
        final parsed = ChatHandoffArtifact.tryParse(item);
        if (parsed != null) {
          artifacts.add(parsed);
        }
      }
    }
    int timeOf(String key) {
      final raw = value[key];
      return raw is num ? raw.toInt() : 0;
    }

    int hopsOf() {
      final raw = value['hops'];
      return raw is num && raw.toInt() > 0 ? raw.toInt() : 1;
    }

    return ChatHandoff(
      id: id.trim(),
      topicId: topicId is String ? topicId.trim() : '',
      fromTaskId: read('fromTaskId'),
      fromTerminalId: read('fromTerminalId'),
      fromBotName: read('fromBotName'),
      toTerminalId: read('toTerminalId'),
      toBotName: read('toBotName'),
      summary: read('summary'),
      artifacts: artifacts,
      status: read('status').isEmpty ? 'pending' : read('status'),
      hops: hopsOf(),
      error: read('error'),
      dispatchTaskId: read('dispatchTaskId'),
      createdAt: timeOf('createdAt'),
      updatedAt: timeOf('updatedAt'),
    );
  }
}

/// 两个时间是否同一天（按本地时区）。
bool isSameChatDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// 每条消息所属那天的零点时间，用来判断列表里要不要插入日期分隔条。
List<DateTime> chatDayStarts(List<ChatMessage> messages) {
  return [
    for (final message in messages)
      DateTime(
        message.createdAt.year,
        message.createdAt.month,
        message.createdAt.day,
      ),
  ];
}

/// 日期分隔条上的文案：今天 / 昨天 / 12月1日 / 2025年12月1日。
///
/// [now] 只用于测试注入，正常使用取当前时间。
String chatDayLabel(DateTime time, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final target = DateTime(time.year, time.month, time.day);
  final current = DateTime(today.year, today.month, today.day);
  // 用小时差换算成天数，四舍五入可以抵消夏令时带来的 23/25 小时差。
  final days = (current.difference(target).inHours / 24).round();
  if (days == 0) {
    return '今天';
  }
  if (days == 1) {
    return '昨天';
  }
  if (time.year == today.year) {
    return '${time.month}月${time.day}日';
  }
  return '${time.year}年${time.month}月${time.day}日';
}
