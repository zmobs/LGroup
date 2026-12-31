import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 测试用的假终端聊天室 Worker。
///
/// 按 `server/src/room.ts` 的协议应答：收到 `auth` 回最新一页 `ready`，
/// 收到 `message` 记下来，收到 `history` 按 seq 游标回一页更早的消息。
/// 客户端与它之间是真的 WebSocket 连接，所以握手、帧格式、断线重连都按真实链路走。
class FakeChatServer {
  FakeChatServer._(
    this._server,
    this._history,
    this.pageSize,
    this._seen,
    this._cursors,
    this._bots,
    this._pendingTasks,
    this._members,
    this._devices,
    this._ownerTerminalId,
    this._topics,
  );

  final HttpServer _server;

  /// 全部历史消息（按 seq 升序）。ready 只回最新一页，更早的靠 history 帧翻。
  final List<Map<String, dynamic>> _history;

  /// 单页条数，与真实服务端的 PAGE_LIMIT 对应。
  final int pageSize;

  /// 已进过房间的成员名册（readStatus 的未读全集分母）。
  final List<Map<String, dynamic>> _seen;

  /// 各成员读游标（id → lastSeq）。
  final Map<String, int> _cursors;

  /// ready 帧里下发的机器人名册。
  final List<Map<String, dynamic>> _bots;

  /// ready 帧里下发的离线补做任务。
  final List<Map<String, dynamic>> _pendingTasks;

  /// ready 帧里除自己以外的在线成员。
  final List<Map<String, dynamic>> _members;

  /// 收到的 auth 帧。
  final List<Map<String, dynamic>> authFrames = [];

  /// 收到的 `projects_report` 帧：`role=agent` 上线后补发的本机工程清单。
  ///
  /// 与 auth 帧里的 `projects` 同源；分身端「工程页加入后能不能报上去」的回归
  /// 用例靠它断言，不需要真的跑一个 Worker。
  final List<Map<String, dynamic>> projectsReportFrames = [];

  /// 收到的 message 帧。
  final List<Map<String, dynamic>> messageFrames = [];

  /// 收到的 history 帧。
  final List<Map<String, dynamic>> historyFrames = [];

  /// 收到的 rename 帧。
  final List<Map<String, dynamic>> renameFrames = [];

  /// 收到的 avatar 帧。
  final List<Map<String, dynamic>> avatarFrames = [];

  /// 收到的 recall 帧。
  final List<Map<String, dynamic>> recallFrames = [];

  /// 收到的 read 帧。
  final List<Map<String, dynamic>> readFrames = [];

  /// 收到的 readStatus 帧。
  final List<Map<String, dynamic>> readStatusFrames = [];

  /// 收到的 bot_task_status 帧。
  final List<Map<String, dynamic>> botTaskStatusFrames = [];

  /// 收到的 bot_response 帧。
  final List<Map<String, dynamic>> botResponseFrames = [];

  /// 收到的 bot_confirm_request 帧。
  final List<Map<String, dynamic>> botConfirmRequestFrames = [];

  /// 收到的 bot_confirm_response 帧。
  final List<Map<String, dynamic>> botConfirmResponseFrames = [];

  /// 收到的 device_config 帧。
  final List<Map<String, dynamic>> deviceConfigFrames = [];

  /// 收到的 bot_task_dispatch 帧。
  final List<Map<String, dynamic>> botTaskDispatchFrames = [];

  /// 收到的 bot_task_cancel 帧。
  final List<Map<String, dynamic>> botTaskCancelFrames = [];

  /// 收到的 bot_task_query 帧。
  final List<Map<String, dynamic>> botTaskQueryFrames = [];

  /// bot_task_query 应答里的任务列表（测试按需赋值）。
  List<Map<String, dynamic>> botTaskListTasks = <Map<String, dynamic>>[];

  /// 收到的 bot_preflight 帧。
  final List<Map<String, dynamic>> botPreflightFrames = [];

  /// 假服务端对预检的应答控制：默认返回一次通过的空风险检查。
  bool preflightOk = true;
  String preflightError = '';
  Map<String, dynamic> preflightFacts = const <String, dynamic>{
    'checkOk': true,
    'check': <String, dynamic>{
      'ops': <String>['fs.read'],
      'risks': <String>[],
    },
  };

  /// 收到的 bot_parse_result 帧。
  final List<Map<String, dynamic>> botParseResultFrames = [];
  final List<Map<String, dynamic>> botPlanSubmitFrames = [];
  final List<Map<String, dynamic>> botPlanFinishFrames = [];

  /// 收到的 primary.follow 帧（桌面主终端回应是否进入分身模式）。
  final List<Map<String, dynamic>> primaryFollowFrames = [];

  /// 直接向客户端推一帧（测试主终端模式状态等下行帧）。
  void pushFrame(Map<String, dynamic> frame) => _send(frame);

  /// 收到的 topic_create 帧。
  final List<Map<String, dynamic>> topicCreateFrames = [];

  /// 非空时 `topic_create` 直接回这个错误（`error.code == 'topic'`）。
  ///
  /// 真实服务端会校验「执行终端是否上报过项目 / 动作是否带 instruction」这些
  /// 客户端拦不住的条件，用它模拟拒绝路径。
  String topicCreateError = '';

  /// 收到的 topic_update 帧。
  final List<Map<String, dynamic>> topicUpdateFrames = [];

  /// 收到的 topic_list 帧。
  final List<Map<String, dynamic>> topicListFrames = [];

  /// 收到的 topic_messages 帧。
  final List<Map<String, dynamic>> topicMessagesFrames = [];

  /// 服务端名册里的群（协作主题）。
  List<Map<String, dynamic>> _topics;

  /// ready 帧里下发的设备就绪快照。
  List<Map<String, dynamic>> _devices;

  /// ready 帧里下发的服务器主终端 id；null 表示模拟旧服务端不下发该字段。
  final String? _ownerTerminalId;

  /// 最近一次 auth 帧里的 role。
  String role = '';

  WebSocket? _socket;
  String _terminalId = '';
  String _displayName = '';
  String _avatar = '';
  int _messageSeq = 0;
  int _nextSeq = 1;

  /// 当为 true 时，收到 message 帧会自动用同 id 回播（模拟真实服务端行为）。
  bool echoMessages = false;

  static Future<FakeChatServer> start({
    List<Map<String, dynamic>> history = const [],
    int pageSize = 50,
    List<Map<String, dynamic>> seenMembers = const [],
    Map<String, int> readCursors = const {},
    List<Map<String, dynamic>> bots = const [],
    List<Map<String, dynamic>> pendingTasks = const [],
    List<Map<String, dynamic>> members = const [],
    List<Map<String, dynamic>> devices = const [],
    List<Map<String, dynamic>> topics = const [],

    /// 服务器主终端 id；null 表示模拟旧服务端（ready 里不带这个字段）。
    String? ownerTerminalId,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final seeded = <Map<String, dynamic>>[];
    var nextSeq = 1;
    for (final item in history) {
      final message = Map<String, dynamic>.from(item);
      final seq = (message['seq'] as num?)?.toInt() ?? nextSeq;
      message['seq'] = seq;
      nextSeq = seq + 1;
      seeded.add(message);
    }
    final instance = FakeChatServer._(
      server,
      seeded,
      pageSize,
      [for (final m in seenMembers) Map<String, dynamic>.from(m)],
      Map<String, int>.from(readCursors),
      [for (final bot in bots) Map<String, dynamic>.from(bot)],
      [for (final task in pendingTasks) Map<String, dynamic>.from(task)],
      [for (final member in members) Map<String, dynamic>.from(member)],
      [for (final device in devices) Map<String, dynamic>.from(device)],
      ownerTerminalId,
      [for (final topic in topics) Map<String, dynamic>.from(topic)],
    );
    instance._nextSeq = nextSeq;
    unawaited(instance._serve());
    return instance;
  }

  /// Worker 地址，客户端直接当服务器地址用。
  String get url => 'http://127.0.0.1:${_server.port}';

  Future<void> close() async {
    await _socket?.close();
    await _server.close(force: true);
  }

  /// 主动推一条消息给客户端。
  void pushMessage({
    required String text,
    String fromId = 'term_b',
    String fromName = '终端 B',
    String fromAvatar = '',
    String topicId = '',
    String kind = 'text',
    bool isBot = false,
    Map<String, dynamic>? card,
  }) {
    _messageSeq++;
    final message = {
      'id': 'm$_messageSeq',
      'room': 'lobby',
      'from': {
        'id': fromId,
        'name': fromName,
        'avatar': fromAvatar,
        if (isBot) 'isBot': true,
      },
      'kind': kind,
      'text': text,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'seq': _nextSeq++,
      if (topicId.isNotEmpty) 'topicId': topicId,
      if (card != null) 'card': card,
    };
    _history.add(message);
    _send({'type': 'message', 'message': message});
  }

  /// 造一批历史消息，用来把消息列表撑到可滚动。
  static List<Map<String, dynamic>> buildHistory(int count) {
    return [
      for (var index = 0; index < count; index++)
        {
          'id': 'h$index',
          'room': 'lobby',
          'from': {'id': 'term_b', 'name': '终端 B'},
          'kind': 'text',
          'text': '历史消息 $index',
          'createdAt': DateTime.now()
              .subtract(Duration(minutes: count - index))
              .millisecondsSinceEpoch,
          'seq': index + 1,
        },
    ];
  }

  /// 主动广播一份成员列表，用来验证客户端会不会同步自己的名字。
  void pushMembers({required String name, String? id, String avatar = ''}) {
    _send({
      'type': 'members',
      'members': [
        {'id': id ?? _terminalId, 'name': name, 'avatar': avatar},
      ],
    });
  }

  /// 主动广播一份主题列表，模拟服务端推送 `topics_updated`。
  void pushTopics(List<Map<String, dynamic>> topics) {
    _topics = [for (final topic in topics) Map<String, dynamic>.from(topic)];
    _send({'type': 'topics_updated', 'topics': _topics});
  }

  /// 主动广播一条 `recalled` 帧，模拟服务端确认撤回后通知全房。
  void pushRecalled({required String id}) {
    _send({'type': 'recalled', 'id': id});
  }

  /// 主动广播一条 `read` 帧，模拟某成员读到 lastSeq；同时记进名册与游标表。
  void pushRead({
    required String readerId,
    required int lastSeq,
    String name = '',
    String avatar = '',
  }) {
    if (lastSeq > (_cursors[readerId] ?? 0)) {
      _cursors[readerId] = lastSeq;
    }
    if (!_seen.any((m) => m['id'] == readerId)) {
      _seen.add({
        'id': readerId,
        'name': name.isEmpty ? readerId : name,
        'avatar': avatar,
      });
    }
    _send({'type': 'read', 'readerId': readerId, 'lastSeq': lastSeq});
  }

  /// 主动回一条 `error` 帧，模拟服务端拒绝（如撤回失败）。
  ///
  /// 带 [clientId] 时等价于服务端拒绝某条出站消息（如主题不可见 / 当前轮次进行中）。
  void pushError({
    required String code,
    required String message,
    String clientId = '',
  }) {
    _send({
      'type': 'error',
      'code': code,
      'message': message,
      if (clientId.isNotEmpty) 'clientId': clientId,
    });
  }

  /// 主动回一条 `message_ack` 帧，模拟服务端确认某条出站消息已落库。
  void pushMessageAck({required String id, int? seq, String topicId = ''}) {
    _send({
      'type': 'message_ack',
      'id': id,
      if (seq != null) 'seq': seq,
      if (topicId.isNotEmpty) 'topicId': topicId,
    });
  }

  /// 主动推送一份设备就绪快照，模拟设备上线/下线或任务变化后的 `device_status`。
  void pushDeviceStatus(List<Map<String, dynamic>> devices) {
    _devices = [
      for (final device in devices) Map<String, dynamic>.from(device),
    ];
    _send({'type': 'device_status', 'devices': _devices});
  }

  /// 主动下发一条任务进度。
  void pushBotTaskProgress({
    required String taskId,
    String botId = '',
    String status = 'running',
    String note = '',
    String actionId = '',
    String app = '',
    String phase = '',
    int seq = 0,
    Map<String, dynamic>? event,
    List<Map<String, dynamic>> events = const <Map<String, dynamic>>[],
    Map<String, dynamic>? artifact,
    List<Map<String, dynamic>> artifacts = const <Map<String, dynamic>>[],
  }) {
    _send({
      'type': 'bot_task_progress',
      'taskId': taskId,
      'botId': botId,
      'actionId': actionId,
      if (app.isNotEmpty) 'app': app,
      'status': status,
      'note': note,
      ...(phase.isEmpty
          ? <String, dynamic>{}
          : <String, dynamic>{'phase': phase}),
      ...(seq == 0 ? <String, dynamic>{} : <String, dynamic>{'seq': seq}),
      if (event != null) 'event': event,
      if (events.isNotEmpty) 'events': events,
      if (artifact != null) 'artifact': artifact,
      if (artifacts.isNotEmpty) 'artifacts': artifacts,
      'at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// 主动下发「触发者取消」，模拟服务端转发。
  void pushBotTaskCancel(String taskId) {
    _send({'type': 'bot_task_cancel', 'taskId': taskId});
  }

  /// 主动下发一条 `bot_task` 帧，模拟服务端定向投递。
  void pushBotTask({
    required String taskId,
    required String botId,
    String instruction = '',
    String requesterId = 'term_a',
    String triggerMessageId = 'm1',
    List<String> context = const [],
    String actionId = '',
    Map<String, dynamic> args = const {},
  }) {
    _send({
      'type': 'bot_task',
      'taskId': taskId,
      'botId': botId,
      'instruction': instruction,
      'requesterId': requesterId,
      'triggerMessageId': triggerMessageId,
      'context': context,
      if (actionId.isNotEmpty) 'actionId': actionId,
      if (args.isNotEmpty) 'args': args,
    });
  }

  /// 主动下发一条 `bot_parse` 帧，模拟主终端 Agent 收到的解析请求。
  void pushBotParse({
    required String parseId,
    required String targetBotId,
    String targetName = '',
    String instruction = '',
    String approvalMode = 'confirm',
    List<Map<String, dynamic>> capabilities = const [],
    List<String> context = const [],
  }) {
    _send({
      'type': 'bot_parse',
      'parseId': parseId,
      'targetBotId': targetBotId,
      'targetName': targetName,
      'instruction': instruction,
      'approvalMode': approvalMode,
      'capabilities': capabilities,
      'context': context,
    });
  }

  /// 主动广播一份机器人名册，模拟设备上线/下线或改名后的 `bots_updated`。
  void pushBotsUpdated(List<Map<String, dynamic>> bots) {
    _send({'type': 'bots_updated', 'bots': bots});
  }

  /// 主动推送一条 `message_update`，模拟确认卡片状态变化。
  void pushMessageUpdate(Map<String, dynamic> message) {
    _send({'type': 'message_update', 'message': message});
  }

  /// 主动下发一条 `bot_confirm_result`，模拟终端表态后服务端通知 owner 代理。
  void pushBotConfirmResult({
    required String confirmId,
    required bool approved,
    String responderName = '',
  }) {
    _send({
      'type': 'bot_confirm_result',
      'confirmId': confirmId,
      'approved': approved,
      'responderName': responderName,
    });
  }

  /// 上传/下载的假文件存储：文件名 → 字节。
  ///
  /// 只实现聊天内核用到的两个端点：`POST /files`（multipart 上传）与
  /// `GET /files/<name>`（下载）。够用来验证「上传拿元数据、下载回落字节」。
  final Map<String, List<int>> uploadedFiles = <String, List<int>>{};

  Future<void> _handleHttp(HttpRequest request) async {
    final path = request.uri.path;
    if (request.method == 'POST' && path == '/files') {
      final body = await request.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      final text = latin1.decode(body, allowInvalid: true);
      final nameMatches = RegExp(r'filename="([^"]*)"')
          .allMatches(text)
          .toList();
      final nameMatch = nameMatches.isEmpty ? null : nameMatches.last;
      final name = nameMatch?.group(1) ?? 'file.bin';
      // 从**文件段**的头部结束处取正文：前面还有 room / topicId 字段，
      // 直接用第一个 \r\n\r\n 会把表单字段一起吞进来。
      final headerEnd = nameMatch == null
          ? -1
          : text.indexOf('\r\n\r\n', nameMatch.end);
      final tail = text.lastIndexOf('\r\n--');
      final content = headerEnd >= 0 && tail > headerEnd
          ? body.sublist(headerEnd + 4, tail)
          : <int>[];
      uploadedFiles[name] = content;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(<String, Object?>{
          'message': <String, Object?>{
            'file': <String, Object?>{
              'id': 'f_$name',
              'name': name,
              'size': content.length,
              'contentType': 'application/octet-stream',
              'url': '/files/$name',
            },
          },
        }),
      );
      await request.response.close();
      return;
    }
    if (request.method == 'GET' && path.startsWith('/files/')) {
      final name = request.uri.pathSegments.isEmpty
          ? ''
          : request.uri.pathSegments.last;
      final bytes = uploadedFiles[name];
      if (bytes == null) {
        request.response.statusCode = 404;
        await request.response.close();
        return;
      }
      request.response.headers.contentType = ContentType.binary;
      request.response.add(bytes);
      await request.response.close();
      return;
    }
    request.response.statusCode = 404;
    await request.response.close();
  }

  Future<void> _serve() async {
    await for (final request in _server) {
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        await _handleHttp(request);
        continue;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      _socket = socket;
      socket.listen((data) {
        if (data is! String) {
          return;
        }
        final decoded = jsonDecode(data);
        if (decoded is! Map) {
          return;
        }
        _handle(socket, Map<String, dynamic>.from(decoded));
      });
    }
  }

  void _handle(WebSocket socket, Map<String, dynamic> frame) {
    final type = frame['type'];
    if (type == 'projects_report') {
      projectsReportFrames.add(frame);
      return;
    }
    if (type == 'auth') {
      authFrames.add(frame);
      role = frame['role'] as String? ?? '';
      _terminalId = frame['terminalId'] as String? ?? '';
      _displayName = frame['displayName'] as String? ?? '';
      _avatar = frame['avatar'] as String? ?? '';
      final start = _history.length > pageSize ? _history.length - pageSize : 0;
      final page = _history.sublist(start);
      if (!_seen.any((m) => m['id'] == _terminalId)) {
        _seen.add(_selfMember());
      }
      final cursorList = _cursors.entries
          .map((e) => {'memberId': e.key, 'lastSeq': e.value})
          .toList();
      _send({
        'type': 'ready',
        'room': frame['room'],
        'self': _selfMember(),
        'members': [
          _selfMember(),
          for (final member in _members)
            if (member['id'] != _terminalId) member,
        ],
        'history': page,
        'historyHasMore': start > 0,
        'historyCursor': page.isEmpty ? null : page.first['seq'],
        'readCursors': cursorList,
        'bots': _bots,
        'devices': _devices,
        'topics': _topics,
        'ownerTerminalId': ?_ownerTerminalId,
        if (_pendingTasks.isNotEmpty) 'pendingTasks': _pendingTasks,
      });
      return;
    }
    if (type == 'history') {
      historyFrames.add(frame);
      final before = (frame['before'] as num?)?.toInt();
      final limit = (frame['limit'] as num?)?.toInt() ?? pageSize;
      final eligible = before == null
          ? _history
          : _history
                .where((message) => (message['seq'] as num).toInt() < before)
                .toList();
      final start = eligible.length > limit ? eligible.length - limit : 0;
      _send({
        'type': 'history',
        'messages': eligible.sublist(start),
        'hasMore': start > 0,
      });
      return;
    }
    if (type == 'message') {
      messageFrames.add(frame);
      if (echoMessages) {
        // 模拟服务端广播：使用客户端提供的 id 回播。
        final id = frame['id'] as String? ?? 'echo_${++_messageSeq}';
        final message = {
          'id': id,
          'room': 'lobby',
          'from': _selfMember(),
          'kind': 'text',
          'text': frame['text'] ?? '',
          'createdAt': DateTime.now().millisecondsSinceEpoch,
          'seq': _nextSeq++,
        };
        _history.add(message);
        _send({'type': 'message', 'message': message});
      }
      return;
    }
    if (type == 'rename') {
      renameFrames.add(frame);
      _displayName = frame['displayName'] as String? ?? _displayName;
      _send({
        'type': 'members',
        'members': [_selfMember()],
      });
      return;
    }
    if (type == 'avatar') {
      avatarFrames.add(frame);
      _avatar = frame['avatar'] as String? ?? '';
      _send({
        'type': 'members',
        'members': [_selfMember()],
      });
      return;
    }
    if (type == 'read') {
      readFrames.add(frame);
      final seq = (frame['lastSeq'] as num?)?.toInt() ?? 0;
      if (seq > (_cursors[_terminalId] ?? 0)) {
        _cursors[_terminalId] = seq;
      }
      return;
    }
    if (type == 'readStatus') {
      readStatusFrames.add(frame);
      final seq = (frame['seq'] as num?)?.toInt() ?? 0;
      final readers = <Map<String, dynamic>>[];
      final unread = <Map<String, dynamic>>[];
      for (final m in _seen) {
        final id = m['id'] as String? ?? '';
        if (id.isEmpty || id == _terminalId) {
          continue;
        }
        final entry = {
          'id': id,
          'name': m['name'] as String? ?? id,
          'avatar': m['avatar'] as String? ?? '',
        };
        if ((_cursors[id] ?? -1) >= seq) {
          readers.add(entry);
        } else {
          unread.add(entry);
        }
      }
      _send({
        'type': 'readStatus',
        'seq': seq,
        'readers': readers,
        'unread': unread,
      });
      return;
    }
    if (type == 'recall') {
      recallFrames.add(frame);
      return;
    }
    if (type == 'topic_list') {
      topicListFrames.add(frame);
      _send({'type': 'topic_list', 'topics': _topics});
      return;
    }
    if (type == 'topic_create') {
      topicCreateFrames.add(frame);
      if (topicCreateError.isNotEmpty) {
        _send({'type': 'error', 'code': 'topic', 'message': topicCreateError});
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final created = <String, dynamic>{
        'id': 'top_${_topics.length + 1}',
        'name': frame['name'] ?? '',
        'nameSource': 'user',
        'origin': 'manual',
        'kind': frame['kind'] ?? 'group',
        'appId': frame['appId'] ?? '',
        'actionId': frame['actionId'] ?? '',
        'projectId': frame['projectId'] ?? '',
        'participants': frame['participants'] ?? const <String>[],
        'invokeArgs': frame['invokeArgs'] is Map
            ? Map<String, dynamic>.from(frame['invokeArgs'] as Map)
            : const <String, dynamic>{},
        'status': 'open',
        'createdBy': _terminalId,
        'createdAt': now,
        'lastActiveAt': now,
      };
      _topics = [..._topics, created];
      // 与真实服务端同序：先整份名册，再给创建者单条 `topic_created`。
      _send({'type': 'topics_updated', 'topics': _topics});
      _send({'type': 'topic_created', 'topic': created});
      return;
    }
    if (type == 'topic_update') {
      topicUpdateFrames.add(frame);
      final topicId = frame['topicId'] as String? ?? '';
      _topics = [
        for (final topic in _topics)
          if (topic['id'] == topicId)
            {
              ...topic,
              if (frame['status'] is String) 'status': frame['status'],
              if (frame['participants'] is List)
                'participants': frame['participants'],
              if (frame['appId'] is String) 'appId': frame['appId'],
              if (frame['actionId'] is String) 'actionId': frame['actionId'],
              if (frame['projectId'] is String) 'projectId': frame['projectId'],
              if (frame['invokeArgs'] is Map)
                'invokeArgs': Map<String, dynamic>.from(
                  frame['invokeArgs'] as Map,
                ),
            }
          else
            topic,
      ];
      _send({'type': 'topics_updated', 'topics': _topics});
      return;
    }
    if (type == 'topic_messages') {
      topicMessagesFrames.add(frame);
      final topicId = frame['topicId'] as String? ?? '';
      final before = (frame['before'] as num?)?.toInt();
      final limit = (frame['limit'] as num?)?.toInt() ?? pageSize;
      final eligible = _history
          .where((message) => message['topicId'] == topicId)
          .where(
            (message) =>
                before == null || (message['seq'] as num).toInt() < before,
          )
          .toList();
      final start = eligible.length > limit ? eligible.length - limit : 0;
      _send({
        'type': 'topic_messages',
        'topicId': topicId,
        'messages': eligible.sublist(start),
        'hasMore': start > 0,
      });
      return;
    }
    if (type == 'bot_task_status') {
      botTaskStatusFrames.add(frame);
      return;
    }
    if (type == 'bot_response') {
      botResponseFrames.add(frame);
      return;
    }
    if (type == 'bot_confirm_request') {
      botConfirmRequestFrames.add(frame);
      return;
    }
    if (type == 'bot_confirm_response') {
      botConfirmResponseFrames.add(frame);
      return;
    }
    if (type == 'bot_task_dispatch') {
      botTaskDispatchFrames.add(frame);
      return;
    }
    if (type == 'bot_task_cancel') {
      botTaskCancelFrames.add(frame);
      return;
    }
    if (type == 'bot_task_query') {
      botTaskQueryFrames.add(frame);
      _send(<String, dynamic>{
        'type': 'bot_task_list',
        'botId': frame['botId'] ?? '',
        'tasks': botTaskListTasks,
      });
      return;
    }
    if (type == 'bot_parse_result') {
      botParseResultFrames.add(frame);
      return;
    }
    if (type == 'bot_plan_submit') {
      botPlanSubmitFrames.add(frame);
      return;
    }
    if (type == 'bot_plan_finish') {
      botPlanFinishFrames.add(frame);
      return;
    }
    if (type == 'primary.follow') {
      primaryFollowFrames.add(frame);
      return;
    }
    if (type == 'bot_preflight') {
      botPreflightFrames.add(frame);
      _send(<String, dynamic>{
        'type': 'bot_preflight_result',
        'requestId': frame['requestId'],
        'ok': preflightOk,
        'facts': preflightFacts,
        'error': preflightError,
      });
      return;
    }
    if (type == 'device_config') {
      deviceConfigFrames.add(frame);
    }
  }

  Map<String, dynamic> _selfMember() {
    return {
      'id': _terminalId,
      // 客户端没给名字时，服务端按设备名兜底。
      'name': _displayName.isEmpty ? '测试终端' : _displayName,
      'avatar': _avatar,
    };
  }

  void _send(Map<String, dynamic> payload) {
    final socket = _socket;
    if (socket == null) {
      return;
    }
    try {
      socket.add(jsonEncode(payload));
    } catch (_) {
      // 客户端已断开：测试收尾阶段可能还有异步回包，忽略即可。
    }
  }
}
