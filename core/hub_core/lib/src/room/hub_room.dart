import 'dart:convert';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

import '../daemon/hub_event_bus.dart';
import '../storage/hub_database.dart';

/// Hub Room 业务校验/权限错误（命令层转成 `HubControlException`）。
class HubRoomException implements Exception {
  const HubRoomException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'HubRoomException($code): $message';
}

final Random _roomRandom = Random.secure();

String _randomHex(int bytes) {
  final buffer = StringBuffer();
  for (var i = 0; i < bytes; i++) {
    buffer.write(_roomRandom.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

Map<String, dynamic>? _decodeJsonMap(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) {
    return null;
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
  } on FormatException {
    // 损坏的 JSON 列按缺失处理，不让一条坏消息阻断历史读取。
  }
  return null;
}

List<Map<String, dynamic>>? _decodeJsonList(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) {
    return null;
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return <Map<String, dynamic>>[
        for (final item in decoded)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    }
  } on FormatException {
    // 损坏的 JSON 列按缺失处理。
  }
  return null;
}

String? _encodeJsonMap(Map<String, dynamic>? value) =>
    value == null ? null : jsonEncode(value);

/// Hub 本地消息：`messages.local_seq` 是全序，`id` 是发送方/ Hub 生成的稳定业务 ID。
///
/// [toJson] 同时对齐客户端 `ChatMessage.tryParse` 的线协议形状（`from` / `seq` /
/// `createdAt` 毫秒），桌面 UI 的 Hub 客户端可以直接复用现有消息模型。
class HubMessage {
  const HubMessage({
    required this.id,
    required this.localSeq,
    required this.room,
    required this.topicId,
    required this.senderId,
    required this.senderName,
    required this.senderAvatar,
    required this.kind,
    required this.text,
    required this.createdAtMs,
    required this.updatedAtMs,
    required this.rev,
    this.file,
    this.card,
    this.progress,
    this.meta,
    this.attachments,
    this.interaction,
    this.recalled = false,
    this.recalledAtMs,
  });

  final String id;
  final int localSeq;
  final String room;
  final String topicId;
  final String senderId;
  final String senderName;
  final String senderAvatar;
  final String kind;
  final String text;
  final Map<String, dynamic>? file;
  final Map<String, dynamic>? card;
  final Map<String, dynamic>? progress;
  final Map<String, dynamic>? meta;
  final List<Map<String, dynamic>>? attachments;
  final Map<String, dynamic>? interaction;
  final int createdAtMs;
  final int updatedAtMs;
  final bool recalled;
  final int? recalledAtMs;
  final int rev;

  bool get isBot =>
      meta?['isBot'] == true || kind == 'bot' || senderId.startsWith('bot_');

  Map<String, dynamic> toJson() {
    final confirm = meta?['confirm'];
    return <String, dynamic>{
      'id': id,
      'localSeq': localSeq,
      'seq': localSeq,
      'room': room,
      'topicId': topicId,
      'from': <String, dynamic>{
        'id': senderId,
        'name': senderName,
        'avatar': senderAvatar,
        'isBot': isBot,
      },
      'senderId': senderId,
      'senderName': senderName,
      'senderAvatar': senderAvatar,
      'kind': kind,
      'text': text,
      if (file != null) 'file': file,
      if (card != null) 'card': card,
      if (progress != null) 'progress': progress,
      if (confirm != null) 'confirm': confirm,
      if (attachments != null && attachments!.isNotEmpty)
        'attachments': attachments,
      if (interaction != null) 'interaction': interaction,
      if (meta != null) 'meta': meta,
      'createdAt': createdAtMs,
      'updatedAt': updatedAtMs,
      'recalled': recalled,
      if (recalledAtMs != null) 'recalledAt': recalledAtMs,
      'rev': rev,
    };
  }

  factory HubMessage.fromJson(Map<String, dynamic> json) {
    final from = json['from'];
    final fromMap = from is Map ? Map<String, dynamic>.from(from) : null;
    int readInt(Object? value, [int fallback = 0]) =>
        value is num ? value.toInt() : fallback;
    Map<String, dynamic>? readMap(Object? value) =>
        value is Map ? Map<String, dynamic>.from(value) : null;
    final seq = readInt(json['localSeq'] ?? json['seq']);
    final rawAttachments = json['attachments'];
    final attachments = rawAttachments is List
        ? <Map<String, dynamic>>[
            for (final item in rawAttachments)
              if (item is Map) Map<String, dynamic>.from(item),
          ]
        : null;
    return HubMessage(
      id: '${json['id'] ?? ''}',
      localSeq: seq,
      room: '${json['room'] ?? ''}',
      topicId: '${json['topicId'] ?? ''}',
      senderId: '${json['senderId'] ?? fromMap?['id'] ?? ''}',
      senderName: '${json['senderName'] ?? fromMap?['name'] ?? ''}',
      senderAvatar: '${json['senderAvatar'] ?? fromMap?['avatar'] ?? ''}',
      kind: '${json['kind'] ?? 'text'}',
      text: '${json['text'] ?? ''}',
      file: readMap(json['file']),
      card: readMap(json['card']),
      progress: readMap(json['progress']),
      meta: readMap(json['meta']),
      attachments: attachments,
      interaction: readMap(json['interaction']),
      createdAtMs: readInt(json['createdAt']),
      updatedAtMs: readInt(json['updatedAt'] ?? json['createdAt']),
      recalled: json['recalled'] == true,
      recalledAtMs: json['recalledAt'] is num
          ? (json['recalledAt'] as num).toInt()
          : null,
      rev: readInt(json['rev'], 1),
    );
  }
}

/// 一页历史消息：`messages` 按 `localSeq` 升序。
class HubHistoryPage {
  const HubHistoryPage({
    required this.messages,
    required this.latestSeq,
    required this.hasMore,
  });

  final List<HubMessage> messages;

  /// 该作用域当前最大 `local_seq`（没有消息时为 0），用作重连补拉游标。
  final int latestSeq;

  /// 沿当前查询方向（更早 / 更新的方向）是否还有更多消息。
  final bool hasMore;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'messages': <Map<String, dynamic>>[for (final m in messages) m.toJson()],
    'latestSeq': latestSeq,
    'hasMore': hasMore,
  };
}

/// Hub 本地主题/任务群/分身对话（对齐 `topics` 表与客户端 `ChatTopic.tryParse` 形状）。
class HubTopic {
  const HubTopic({
    required this.id,
    required this.room,
    required this.name,
    required this.nameSource,
    required this.origin,
    required this.kind,
    required this.dialogMode,
    required this.instanceId,
    required this.appId,
    required this.actionId,
    required this.projectId,
    required this.scopeType,
    required this.scopeId,
    required this.appSessionId,
    required this.invokeArgs,
    required this.status,
    required this.createdBy,
    required this.createdAtMs,
    required this.lastActiveAtMs,
    this.seedSeq,
    this.archivedAtMs,
    this.participants = const <String>[],
  });

  final String id;
  final String room;
  final String name;
  final String nameSource;
  final String origin;
  final String kind;
  final String dialogMode;
  final String instanceId;
  final String appId;
  final String actionId;
  final String projectId;
  final String scopeType;
  final String scopeId;
  final String appSessionId;
  final Map<String, dynamic> invokeArgs;
  final String status;
  final String createdBy;
  final int createdAtMs;
  final int lastActiveAtMs;
  final int? seedSeq;
  final int? archivedAtMs;
  final List<String> participants;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'room': room,
    'name': name,
    'nameSource': nameSource,
    'origin': origin,
    'kind': kind,
    'dialogMode': dialogMode,
    'instanceId': instanceId,
    'appId': appId,
    'actionId': actionId,
    'projectId': projectId,
    'scopeType': scopeType,
    'scopeId': scopeId,
    'appSessionId': appSessionId,
    'invokeArgs': invokeArgs,
    'status': status,
    'createdBy': createdBy,
    'createdAt': createdAtMs,
    'lastActiveAt': lastActiveAtMs,
    if (seedSeq != null) 'seedSeq': seedSeq,
    if (archivedAtMs != null) 'archivedAt': archivedAtMs,
    'participants': participants,
  };
}

/// 已读水位：`principal` 在 `scope`（`room:<room>` / `topic:<topicId>`）上读到的最大 `local_seq`。
class HubReadState {
  const HubReadState({
    required this.principalId,
    required this.scope,
    required this.lastSeq,
    required this.updatedAtMs,
  });

  final String principalId;
  final String scope;
  final int lastSeq;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'principalId': principalId,
    'scope': scope,
    'lastSeq': lastSeq,
    'updatedAt': updatedAtMs,
  };
}

/// 主终端本地 Room/Storage：消息、主题、已读水位的唯一权威存储（`hub.db`）。
///
/// 所有写入都在 Hub 数据库事务内完成，成功提交后通过 [events] 广播；
/// 云端连通性、Flutter 层与桌面 UI 是否运行都不参与这里的任何判断。
class HubRoom {
  HubRoom(this.db, {HubEventBus? events, DateTime Function()? clock})
    : events = events ?? HubEventBus(),
      _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final HubEventBus events;
  final DateTime Function() _clock;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  /// 生成稳定业务 ID：`<prefix>_<时间 base36>_<随机 hex>`。
  String newId(String prefix) =>
      '${prefix}_${_nowMs().toRadixString(36)}_${_randomHex(6)}';

  // ---------------------------------------------------------------------------
  // 消息
  // ---------------------------------------------------------------------------

  /// 追加消息。发送方生成稳定 `id`：同 `id` 重发幂等返回已有消息（不占新 seq、不广播）。
  HubMessage appendMessage({
    String? id,
    String room = 'lobby',
    String topicId = '',
    required String senderId,
    String senderName = '',
    String senderAvatar = '',
    String kind = 'text',
    String text = '',
    Map<String, dynamic>? file,
    Map<String, dynamic>? card,
    Map<String, dynamic>? progress,
    Map<String, dynamic>? meta,
    List<Map<String, dynamic>>? attachments,
    Map<String, dynamic>? interaction,
    int? createdAtMs,
    String? reqId,
  }) {
    final sender = senderId.trim();
    if (sender.isEmpty) {
      throw const HubRoomException('invalid_args', 'senderId 不能为空');
    }
    final messageId = (id == null || id.trim().isEmpty)
        ? newId('msg')
        : id.trim();
    final now = _nowMs();
    final created = createdAtMs ?? now;
    final normalizedMeta = meta == null
        ? null
        : Map<String, dynamic>.from(meta);
    final duplicate = _findMessage(messageId);
    if (duplicate != null) {
      return duplicate;
    }
    final message = db.transaction(() {
      db.raw.execute(
        'INSERT INTO messages (id, room, topic_id, sender_id, sender_name, '
        'sender_avatar, kind, text, file_json, meta_json, card_json, '
        'progress_json, attachments_json, interaction_json, created_at, '
        'updated_at, recalled, rev) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 1)',
        <Object?>[
          messageId,
          room,
          topicId,
          sender,
          senderName,
          senderAvatar,
          kind,
          text,
          _encodeJsonMap(file),
          _encodeJsonMap(normalizedMeta),
          _encodeJsonMap(card),
          _encodeJsonMap(progress),
          attachments == null || attachments.isEmpty
              ? null
              : jsonEncode(attachments),
          interaction == null ? null : jsonEncode(interaction),
          created,
          now,
        ],
      );
      final seq = db.raw.lastInsertRowId;
      if (topicId.isNotEmpty) {
        db.raw.execute(
          'UPDATE topics SET last_active_at = ? WHERE id = ?',
          <Object?>[now, topicId],
        );
      }
      return HubMessage(
        id: messageId,
        localSeq: seq,
        room: room,
        topicId: topicId,
        senderId: sender,
        senderName: senderName,
        senderAvatar: senderAvatar,
        kind: kind,
        text: text,
        file: file == null ? null : Map<String, dynamic>.from(file),
        card: card == null ? null : Map<String, dynamic>.from(card),
        progress: progress == null ? null : Map<String, dynamic>.from(progress),
        meta: normalizedMeta,
        attachments: attachments == null
            ? null
            : <Map<String, dynamic>>[
                for (final item in attachments) Map<String, dynamic>.from(item),
              ],
        interaction: interaction == null
            ? null
            : Map<String, dynamic>.from(interaction),
        createdAtMs: created,
        updatedAtMs: now,
        rev: 1,
      );
    });
    events.emit('message.created', <String, dynamic>{
      'message': message.toJson(),
      if (reqId != null && reqId.isNotEmpty) 'reqId': reqId,
    });
    return message;
  }

  HubMessage? getMessage(String id) => _findMessage(id);

  HubMessage? _findMessage(String id) {
    final rows = db.raw.select('SELECT * FROM messages WHERE id = ?', <Object?>[
      id,
    ]);
    return rows.isEmpty ? null : _messageFromRow(rows.first);
  }

  /// 更新已有消息（进度卡 / 确认卡 / 撤回等），`rev` 单调自增并广播 `message.updated`。
  ///
  /// 可空字段传 `null` 表示保持原值；需要清空时使用 [recallMessage] 或传空 Map。
  HubMessage? updateMessage(
    String id, {
    String? kind,
    String? text,
    Map<String, dynamic>? file,
    Map<String, dynamic>? card,
    Map<String, dynamic>? progress,
    Map<String, dynamic>? meta,
    Map<String, dynamic>? interaction,
    String? reqId,
  }) {
    final existing = _findMessage(id);
    if (existing == null) {
      return null;
    }
    final now = _nowMs();
    final nextRev = existing.rev + 1;
    final updated = db.transaction(() {
      db.raw.execute(
        'UPDATE messages SET kind = ?, text = ?, file_json = ?, card_json = ?, '
        'progress_json = ?, meta_json = ?, interaction_json = ?, updated_at = ?, '
        'rev = ? WHERE id = ?',
        <Object?>[
          kind ?? existing.kind,
          text ?? existing.text,
          file == null ? _encodeJsonMap(existing.file) : _encodeJsonMap(file),
          card == null ? _encodeJsonMap(existing.card) : _encodeJsonMap(card),
          progress == null
              ? _encodeJsonMap(existing.progress)
              : _encodeJsonMap(progress),
          meta == null ? _encodeJsonMap(existing.meta) : _encodeJsonMap(meta),
          interaction == null
              ? _encodeJsonMap(existing.interaction)
              : _encodeJsonMap(interaction),
          now,
          nextRev,
          id,
        ],
      );
      return HubMessage(
        id: existing.id,
        localSeq: existing.localSeq,
        room: existing.room,
        topicId: existing.topicId,
        senderId: existing.senderId,
        senderName: existing.senderName,
        senderAvatar: existing.senderAvatar,
        kind: kind ?? existing.kind,
        text: text ?? existing.text,
        file: file ?? existing.file,
        card: card ?? existing.card,
        progress: progress ?? existing.progress,
        meta: meta ?? existing.meta,
        attachments: existing.attachments,
        interaction: interaction ?? existing.interaction,
        createdAtMs: existing.createdAtMs,
        updatedAtMs: now,
        recalled: existing.recalled,
        recalledAtMs: existing.recalledAtMs,
        rev: nextRev,
      );
    });
    events.emit('message.updated', <String, dynamic>{
      'message': updated.toJson(),
      if (reqId != null && reqId.isNotEmpty) 'reqId': reqId,
    });
    return updated;
  }

  /// 撤回消息（仅发送者本人）：保留墓碑行与 `local_seq`，清空正文/文件/卡片/进度。
  HubMessage recallMessage(String id, {required String byId, String? reqId}) {
    final existing = _findMessage(id);
    if (existing == null) {
      throw const HubRoomException('not_found', '消息不存在');
    }
    if (existing.senderId != byId) {
      throw const HubRoomException('forbidden', '只能撤回自己发送的消息');
    }
    if (existing.recalled) {
      return existing;
    }
    final now = _nowMs();
    final nextRev = existing.rev + 1;
    final updated = db.transaction(() {
      db.raw.execute(
        'UPDATE messages SET text = \'\', file_json = NULL, card_json = NULL, '
        'progress_json = NULL, recalled = 1, recalled_at = ?, updated_at = ?, '
        'rev = ? WHERE id = ?',
        <Object?>[now, now, nextRev, id],
      );
      return HubMessage(
        id: existing.id,
        localSeq: existing.localSeq,
        room: existing.room,
        topicId: existing.topicId,
        senderId: existing.senderId,
        senderName: existing.senderName,
        senderAvatar: existing.senderAvatar,
        kind: existing.kind,
        text: '',
        meta: existing.meta,
        createdAtMs: existing.createdAtMs,
        updatedAtMs: now,
        recalled: true,
        recalledAtMs: now,
        rev: nextRev,
      );
    });
    events.emit('message.updated', <String, dynamic>{
      'message': updated.toJson(),
      if (reqId != null && reqId.isNotEmpty) 'reqId': reqId,
    });
    return updated;
  }

  /// 历史分页 / 重连增量补拉。
  ///
  /// - `topicId` 非空：查该主题时间线；否则按 `room`（空串表示全部）查大厅（`topic_id = ''`）。
  /// - `afterSeq > 0`：取 `local_seq > afterSeq` 的最早 `limit` 条（升序，重连补拉）；
  /// - `beforeSeq > 0`：取 `local_seq < beforeSeq` 的最近 `limit` 条（向前翻页）；
  /// - 都不传：取该作用域最近 `limit` 条。
  HubHistoryPage listMessages({
    String room = '',
    String topicId = '',
    int afterSeq = 0,
    int beforeSeq = 0,
    int limit = 50,
  }) {
    final effectiveLimit = limit.clamp(1, 500);
    final scopeClauses = <String>[];
    final scopeParams = <Object?>[];
    if (topicId.isNotEmpty) {
      scopeClauses.add('topic_id = ?');
      scopeParams.add(topicId);
    } else if (room.isNotEmpty) {
      scopeClauses.add("topic_id = ''");
      scopeClauses.add('room = ?');
      scopeParams.add(room);
    }
    final scopeWhere = scopeClauses.isEmpty
        ? ''
        : 'WHERE ${scopeClauses.join(' AND ')}';
    final latestRows = db.raw.select(
      'SELECT COALESCE(MAX(local_seq), 0) AS latest FROM messages $scopeWhere',
      scopeParams,
    );
    final latestSeq = (latestRows.first['latest'] as int?) ?? 0;

    final where = <String>[...scopeClauses];
    final params = <Object?>[...scopeParams];
    final String order;
    final bool backwards;
    if (afterSeq > 0) {
      where.add('local_seq > ?');
      params.add(afterSeq);
      order = 'ASC';
      backwards = false;
    } else if (beforeSeq > 0) {
      where.add('local_seq < ?');
      params.add(beforeSeq);
      order = 'DESC';
      backwards = true;
    } else {
      order = 'DESC';
      backwards = true;
    }
    params.add(effectiveLimit + 1);
    final rows = db.raw.select(
      'SELECT * FROM messages '
      '${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')} '}'
      'ORDER BY local_seq $order LIMIT ?',
      params,
    );
    final hasMore = rows.length > effectiveLimit;
    final pageRows = rows.length > effectiveLimit
        ? rows.sublist(0, effectiveLimit)
        : rows;
    final messages = <HubMessage>[
      for (final row in pageRows) _messageFromRow(row),
    ];
    if (backwards) {
      // DESC 查询取到的是最近的 N 条，展示按时间升序。
      return HubHistoryPage(
        messages: messages.reversed.toList(growable: false),
        latestSeq: latestSeq,
        hasMore: hasMore,
      );
    }
    return HubHistoryPage(
      messages: messages,
      latestSeq: latestSeq,
      hasMore: hasMore,
    );
  }

  int latestSeq({String room = '', String topicId = ''}) {
    final List<Row> rows;
    if (topicId.isNotEmpty) {
      rows = db.raw.select(
        'SELECT COALESCE(MAX(local_seq), 0) AS latest FROM messages '
        'WHERE topic_id = ?',
        <Object?>[topicId],
      );
    } else if (room.isNotEmpty) {
      rows = db.raw.select(
        "SELECT COALESCE(MAX(local_seq), 0) AS latest FROM messages "
        "WHERE topic_id = '' AND room = ?",
        <Object?>[room],
      );
    } else {
      rows = db.raw.select(
        'SELECT COALESCE(MAX(local_seq), 0) AS latest FROM messages',
      );
    }
    return (rows.first['latest'] as int?) ?? 0;
  }

  int messageCount() {
    final rows = db.raw.select('SELECT COUNT(*) AS c FROM messages');
    return (rows.first['c'] as int?) ?? 0;
  }

  HubMessage _messageFromRow(Row row) {
    return HubMessage(
      id: row['id'] as String,
      localSeq: row['local_seq'] as int,
      room: (row['room'] as String?) ?? '',
      topicId: (row['topic_id'] as String?) ?? '',
      senderId: row['sender_id'] as String,
      senderName: (row['sender_name'] as String?) ?? '',
      senderAvatar: (row['sender_avatar'] as String?) ?? '',
      kind: (row['kind'] as String?) ?? 'text',
      text: (row['text'] as String?) ?? '',
      file: _decodeJsonMap(row['file_json']),
      card: _decodeJsonMap(row['card_json']),
      progress: _decodeJsonMap(row['progress_json']),
      meta: _decodeJsonMap(row['meta_json']),
      attachments: _decodeJsonList(row['attachments_json']),
      interaction: _decodeJsonMap(row['interaction_json']),
      createdAtMs: row['created_at'] as int,
      updatedAtMs: (row['updated_at'] as int?) ?? row['created_at'] as int,
      recalled: (row['recalled'] as int? ?? 0) == 1,
      recalledAtMs: row['recalled_at'] as int?,
      rev: (row['rev'] as int?) ?? 1,
    );
  }

  // ---------------------------------------------------------------------------
  // 主题
  // ---------------------------------------------------------------------------

  List<HubTopic> listTopics({String room = '', bool includeArchived = true}) {
    final where = <String>[];
    final params = <Object?>[];
    if (room.isNotEmpty) {
      where.add('room = ?');
      params.add(room);
    }
    if (!includeArchived) {
      where.add("status != 'archived'");
    }
    final rows = db.raw.select(
      'SELECT * FROM topics ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')} '}'
      'ORDER BY last_active_at DESC, created_at DESC, id ASC',
      params,
    );
    return <HubTopic>[for (final row in rows) _topicFromRow(row)];
  }

  HubTopic? getTopic(String id) {
    final rows = db.raw.select('SELECT * FROM topics WHERE id = ?', <Object?>[
      id,
    ]);
    return rows.isEmpty ? null : _topicFromRow(rows.first);
  }

  HubTopic createTopic({
    String? id,
    String room = 'lobby',
    required String name,
    String kind = 'group',
    String dialogMode = '',
    String instanceId = '',
    String appId = '',
    String actionId = '',
    String projectId = '',
    String scopeType = '',
    String scopeId = '',
    Map<String, dynamic>? invokeArgs,
    String createdBy = '',
    List<String> participants = const <String>[],
    int? seedSeq,
  }) {
    final topicName = name.trim();
    if (topicName.isEmpty) {
      throw const HubRoomException('invalid_args', '主题名称不能为空');
    }
    final topicId = (id == null || id.trim().isEmpty)
        ? newId('topic')
        : id.trim();
    final now = _nowMs();
    final topic = db.transaction(() {
      db.raw.execute(
        'INSERT INTO topics (id, room, name, name_source, origin, kind, '
        'dialog_mode, instance_id, app_id, action_id, project_id, scope_type, '
        'scope_id, app_session_id, invoke_args, status, created_by, created_at, '
        'seed_seq, last_active_at, archived_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)',
        <Object?>[
          topicId,
          room,
          topicName,
          'user',
          'manual',
          kind,
          dialogMode,
          instanceId,
          appId,
          actionId,
          projectId,
          scopeType,
          scopeId,
          '',
          jsonEncode(invokeArgs ?? const <String, dynamic>{}),
          'open',
          createdBy,
          now,
          seedSeq,
          now,
        ],
      );
      _replaceTopicParticipants(topicId, participants);
      return _requireTopic(topicId);
    });
    events.emit('topic.created', <String, dynamic>{'topic': topic.toJson()});
    return topic;
  }

  HubTopic updateTopic(
    String id, {
    String? name,
    String? appId,
    String? actionId,
    String? projectId,
    String? scopeType,
    String? scopeId,
    String? appSessionId,
    Map<String, dynamic>? invokeArgs,
    List<String>? participants,
  }) {
    final existing = getTopic(id);
    if (existing == null) {
      throw const HubRoomException('not_found', '主题不存在');
    }
    final nextName = name?.trim() ?? existing.name;
    if (nextName.isEmpty) {
      throw const HubRoomException('invalid_args', '主题名称不能为空');
    }
    final now = _nowMs();
    final topic = db.transaction(() {
      db.raw.execute(
        'UPDATE topics SET name = ?, app_id = ?, action_id = ?, project_id = ?, '
        'scope_type = ?, scope_id = ?, app_session_id = ?, invoke_args = ?, '
        'last_active_at = ? WHERE id = ?',
        <Object?>[
          nextName,
          appId ?? existing.appId,
          actionId ?? existing.actionId,
          projectId ?? existing.projectId,
          scopeType ?? existing.scopeType,
          scopeId ?? existing.scopeId,
          appSessionId ?? existing.appSessionId,
          jsonEncode(invokeArgs ?? existing.invokeArgs),
          now,
          id,
        ],
      );
      if (participants != null) {
        _replaceTopicParticipants(id, participants);
      }
      if (nextName != existing.name) {
        _insertTopicNameHistory(
          topicId: id,
          oldName: existing.name,
          newName: nextName,
          byId: existing.createdBy,
          atMs: now,
        );
      }
      return _requireTopic(id);
    });
    events.emit('topic.updated', <String, dynamic>{'topic': topic.toJson()});
    return topic;
  }

  /// 持久化分身应用会话续接上下文：更新主题当前 `app_session_id`，
  /// 并按 `(topic_id, terminal_id)` 记录 `topic_app_sessions`。
  HubTopic setTopicAppSession({
    required String topicId,
    required String terminalId,
    required String appSessionId,
    String? reqId,
  }) {
    final existing = getTopic(topicId);
    if (existing == null) {
      throw const HubRoomException('not_found', '主题不存在');
    }
    final sessionId = appSessionId.trim();
    if (sessionId.isEmpty) {
      return existing;
    }
    final terminal = terminalId.trim();
    final now = _nowMs();
    final topic = db.transaction(() {
      db.raw.execute(
        'UPDATE topics SET app_session_id = ?, last_active_at = ? WHERE id = ?',
        <Object?>[sessionId, now, topicId],
      );
      if (terminal.isNotEmpty) {
        db.raw.execute(
          'INSERT INTO topic_app_sessions (topic_id, terminal_id, '
          'app_session_id, updated_at) VALUES (?, ?, ?, ?) '
          'ON CONFLICT(topic_id, terminal_id) DO UPDATE SET '
          'app_session_id = excluded.app_session_id, '
          'updated_at = excluded.updated_at',
          <Object?>[topicId, terminal, sessionId, now],
        );
      }
      return _requireTopic(topicId);
    });
    events.emit('topic.updated', <String, dynamic>{
      'topic': topic.toJson(),
      if (reqId != null && reqId.isNotEmpty) 'reqId': reqId,
    });
    return topic;
  }

  /// 读取主题下各终端持久化的应用会话（`topic_app_sessions`）。
  Map<String, String> listTopicAppSessions(String topicId) {
    final rows = db.raw.select(
      'SELECT terminal_id, app_session_id FROM topic_app_sessions '
      'WHERE topic_id = ? ORDER BY terminal_id ASC',
      <Object?>[topicId.trim()],
    );
    return <String, String>{
      for (final row in rows)
        row['terminal_id'] as String: row['app_session_id'] as String,
    };
  }

  HubTopic renameTopic(
    String id,
    String name, {
    String byId = '',
    String? reqId,
  }) {
    final existing = getTopic(id);
    if (existing == null) {
      throw const HubRoomException('not_found', '主题不存在');
    }
    final nextName = name.trim();
    if (nextName.isEmpty) {
      throw const HubRoomException('invalid_args', '主题名称不能为空');
    }
    if (nextName == existing.name) {
      return existing;
    }
    final now = _nowMs();
    final topic = db.transaction(() {
      db.raw.execute(
        "UPDATE topics SET name = ?, name_source = 'user', last_active_at = ? "
        'WHERE id = ?',
        <Object?>[nextName, now, id],
      );
      _insertTopicNameHistory(
        topicId: id,
        oldName: existing.name,
        newName: nextName,
        byId: byId,
        atMs: now,
      );
      return _requireTopic(id);
    });
    events.emit('topic.updated', <String, dynamic>{
      'topic': topic.toJson(),
      if (reqId != null && reqId.isNotEmpty) 'reqId': reqId,
    });
    return topic;
  }

  HubTopic archiveTopic(String id, {String? reqId}) {
    final existing = getTopic(id);
    if (existing == null) {
      throw const HubRoomException('not_found', '主题不存在');
    }
    if (existing.status == 'archived') {
      return existing;
    }
    final now = _nowMs();
    final topic = db.transaction(() {
      db.raw.execute(
        "UPDATE topics SET status = 'archived', archived_at = ?, "
        'last_active_at = ? WHERE id = ?',
        <Object?>[now, now, id],
      );
      return _requireTopic(id);
    });
    events.emit('topic.updated', <String, dynamic>{
      'topic': topic.toJson(),
      if (reqId != null && reqId.isNotEmpty) 'reqId': reqId,
    });
    return topic;
  }

  HubTopic _requireTopic(String id) {
    final topic = getTopic(id);
    if (topic == null) {
      throw HubRoomException('not_found', '主题不存在：$id');
    }
    return topic;
  }

  void _replaceTopicParticipants(String topicId, List<String> participants) {
    db.raw.execute('DELETE FROM topic_terminals WHERE topic_id = ?', <Object?>[
      topicId,
    ]);
    for (final terminalId in participants) {
      final value = terminalId.trim();
      if (value.isEmpty) {
        continue;
      }
      db.raw.execute(
        'INSERT OR IGNORE INTO topic_terminals (topic_id, terminal_id) '
        'VALUES (?, ?)',
        <Object?>[topicId, value],
      );
    }
  }

  void _insertTopicNameHistory({
    required String topicId,
    required String oldName,
    required String newName,
    required String byId,
    required int atMs,
  }) {
    db.raw.execute(
      'INSERT INTO topic_name_history (topic_id, old_name, new_name, at, by_id) '
      'VALUES (?, ?, ?, ?, ?)',
      <Object?>[topicId, oldName, newName, atMs, byId],
    );
  }

  HubTopic _topicFromRow(Row row) {
    final id = row['id'] as String;
    final participantRows = db.raw.select(
      'SELECT terminal_id FROM topic_terminals WHERE topic_id = ? '
      'ORDER BY terminal_id',
      <Object?>[id],
    );
    final invokeRaw = row['invoke_args'];
    Map<String, dynamic> invokeArgs = const <String, dynamic>{};
    if (invokeRaw is String && invokeRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(invokeRaw);
        if (decoded is Map) {
          invokeArgs = Map<String, dynamic>.from(decoded);
        }
      } on FormatException {
        // 保持空参数。
      }
    }
    return HubTopic(
      id: id,
      room: (row['room'] as String?) ?? 'lobby',
      name: (row['name'] as String?) ?? '',
      nameSource: (row['name_source'] as String?) ?? 'auto',
      origin: (row['origin'] as String?) ?? 'auto',
      kind: (row['kind'] as String?) ?? 'group',
      dialogMode: (row['dialog_mode'] as String?) ?? '',
      instanceId: (row['instance_id'] as String?) ?? '',
      appId: (row['app_id'] as String?) ?? '',
      actionId: (row['action_id'] as String?) ?? '',
      projectId: (row['project_id'] as String?) ?? '',
      scopeType: (row['scope_type'] as String?) ?? '',
      scopeId: (row['scope_id'] as String?) ?? '',
      appSessionId: (row['app_session_id'] as String?) ?? '',
      invokeArgs: invokeArgs,
      status: (row['status'] as String?) ?? 'open',
      createdBy: (row['created_by'] as String?) ?? '',
      createdAtMs: (row['created_at'] as int?) ?? 0,
      lastActiveAtMs: (row['last_active_at'] as int?) ?? 0,
      seedSeq: row['seed_seq'] as int?,
      archivedAtMs: row['archived_at'] as int?,
      participants: <String>[
        for (final p in participantRows) p['terminal_id'] as String,
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // 已读水位
  // ---------------------------------------------------------------------------

  /// 已读水位作用域：主题为 `topic:<id>`，大厅/房间为 `room:<room>`。
  static String readScope({String room = '', String topicId = ''}) {
    if (topicId.trim().isNotEmpty) {
      return 'topic:${topicId.trim()}';
    }
    final effectiveRoom = room.trim().isEmpty ? 'lobby' : room.trim();
    return 'room:$effectiveRoom';
  }

  /// 推进已读水位（只增不减），返回更新后的水位。
  HubReadState markRead({
    required String principalId,
    String room = '',
    String topicId = '',
    required int seq,
    String? reqId,
  }) {
    final principal = principalId.trim();
    if (principal.isEmpty) {
      throw const HubRoomException('invalid_args', 'principalId 不能为空');
    }
    final scope = readScope(room: room, topicId: topicId);
    final now = _nowMs();
    final existing = getReadSeq(
      principalId: principal,
      room: room,
      topicId: topicId,
    );
    final next = seq > existing ? seq : existing;
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO hub_read_state (principal_id, scope, last_seq, updated_at) '
        'VALUES (?, ?, ?, ?) '
        'ON CONFLICT(principal_id, scope) DO UPDATE SET '
        'last_seq = excluded.last_seq, updated_at = excluded.updated_at',
        <Object?>[principal, scope, next, now],
      );
    });
    final state = HubReadState(
      principalId: principal,
      scope: scope,
      lastSeq: next,
      updatedAtMs: now,
    );
    events.emit('read.updated', <String, dynamic>{
      ...state.toJson(),
      if (reqId != null && reqId.isNotEmpty) 'reqId': reqId,
    });
    return state;
  }

  int getReadSeq({
    required String principalId,
    String room = '',
    String topicId = '',
  }) {
    final scope = readScope(room: room, topicId: topicId);
    final rows = db.raw.select(
      'SELECT last_seq FROM hub_read_state WHERE principal_id = ? AND scope = ?',
      <Object?>[principalId.trim(), scope],
    );
    if (rows.isEmpty) {
      return 0;
    }
    return (rows.first['last_seq'] as int?) ?? 0;
  }

  List<HubReadState> readStates(String principalId) {
    final rows = db.raw.select(
      'SELECT principal_id, scope, last_seq, updated_at FROM hub_read_state '
      'WHERE principal_id = ? ORDER BY scope',
      <Object?>[principalId.trim()],
    );
    return <HubReadState>[
      for (final row in rows)
        HubReadState(
          principalId: row['principal_id'] as String,
          scope: row['scope'] as String,
          lastSeq: (row['last_seq'] as int?) ?? 0,
          updatedAtMs: (row['updated_at'] as int?) ?? 0,
        ),
    ];
  }
}
