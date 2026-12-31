import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../daemon/hub_logger.dart';
import '../storage/hub_database.dart';
import 'hub_backup_crypto.dart';

/// 备份上传批次（对齐设计稿 §6.3 `backup_push` / `backup_ack` 语义的 HTTP 化）。
///
/// 云端只接触 `items[].ciphertext`（端侧 AES-256-GCM 密文块），不解析、不落明文。
class HubBackupBatch {
  const HubBackupBatch({
    required this.batchId,
    required this.hubId,
    required this.prevCursor,
    required this.nextCursor,
    required this.items,
  });

  final String batchId;
  final String hubId;
  final String prevCursor;
  final String nextCursor;
  final List<HubBackupItem> items;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'batchId': batchId,
    'hubId': hubId,
    'prevCursor': prevCursor,
    'nextCursor': nextCursor,
    'items': <Map<String, dynamic>>[for (final item in items) item.toJson()],
  };
}

class HubBackupItem {
  const HubBackupItem({
    required this.entity,
    required this.id,
    required this.op,
    required this.rev,
    required this.ciphertext,
  });

  final String entity;
  final String id;
  final String op;
  final int rev;
  final String ciphertext;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'entity': entity,
    'id': id,
    'op': op,
    'rev': rev,
    'ciphertext': ciphertext,
  };

  factory HubBackupItem.fromJson(Map<String, dynamic> json) {
    final entity = _text(json['entity']);
    final id = _text(json['id']);
    final op = _text(json['op']);
    final rev = json['rev'];
    final ciphertext = _text(json['ciphertext']);
    if (entity.isEmpty ||
        id.isEmpty ||
        (op != 'upsert' && op != 'delete') ||
        rev is! int ||
        ciphertext.isEmpty) {
      throw const HubBackupException('bad_response', '备份条目字段不完整');
    }
    return HubBackupItem(
      entity: entity,
      id: id,
      op: op,
      rev: rev,
      ciphertext: ciphertext,
    );
  }
}

class HubBackupAck {
  const HubBackupAck({
    required this.batchId,
    required this.cursor,
    required this.accepted,
    required this.atMs,
    this.idempotent = false,
  });

  final String batchId;
  final String cursor;
  final int accepted;
  final int atMs;
  final bool idempotent;

  factory HubBackupAck.fromJson(Map<String, dynamic> json) {
    final batchId = _text(json['batchId']);
    final cursor = _text(json['cursor']);
    final accepted = json['accepted'];
    final at = json['at'];
    if (batchId.isEmpty || accepted is! int || at is! int) {
      throw const HubBackupException('bad_response', '云端 ack 字段不完整');
    }
    return HubBackupAck(
      batchId: batchId,
      cursor: cursor,
      accepted: accepted,
      atMs: at,
      idempotent: json['idempotent'] == true,
    );
  }
}

class HubBackupPullResult {
  const HubBackupPullResult({required this.items, required this.cursor});

  final List<HubBackupItem> items;
  final String cursor;
}

/// Hub 可选加密备份的云端客户端；默认未配置端点时不创建、不产生任何流量。
class HubBackupClient {
  HubBackupClient({
    required this.baseUri,
    Map<String, dynamic> headers = const <String, dynamic>{},
    http.Client? httpClient,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _client = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _headers = <String, String>{
         for (final entry in headers.entries)
           if ('${entry.value}'.isNotEmpty) entry.key: '${entry.value}',
       };

  final Uri baseUri;
  final Duration requestTimeout;
  final http.Client _client;
  final bool _ownsClient;
  final Map<String, String> _headers;

  String get _basePath {
    final path = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    return '$path/api/hub/backup';
  }

  Uri _endpoint(String suffix) =>
      baseUri.replace(path: '$_basePath/$suffix', query: '', fragment: '');

  Future<HubBackupAck> push(HubBackupBatch batch) async {
    final request = http.Request('POST', _endpoint('push'))
      ..headers.addAll(_headers)
      ..headers['content-type'] = 'application/json; charset=utf-8'
      ..body = jsonEncode(batch.toJson());
    final response = await _send(request);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _errorFromResponse(response);
    }
    return HubBackupAck.fromJson(_decodeJsonObject(response.bodyBytes));
  }

  Future<HubBackupPullResult> pull({
    required String hubId,
    String? token,
  }) async {
    final headers = Map<String, String>.of(_headers);
    final trimmedToken = token?.trim() ?? '';
    if (trimmedToken.isNotEmpty) {
      headers['authorization'] = 'Bearer $trimmedToken';
    }
    final request = http.Request('POST', _endpoint('pull'))
      ..headers.addAll(headers)
      ..headers['content-type'] = 'application/json; charset=utf-8'
      ..body = jsonEncode(<String, dynamic>{'hubId': hubId});
    final response = await _send(request);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _errorFromResponse(response);
    }
    final decoded = _decodeJsonObject(response.bodyBytes);
    final rawItems = decoded['items'];
    final items = <HubBackupItem>[];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is! Map) {
          throw const HubBackupException('bad_response', '云端返回的条目不是对象');
        }
        items.add(HubBackupItem.fromJson(Map<String, dynamic>.from(raw)));
      }
    }
    return HubBackupPullResult(items: items, cursor: _text(decoded['cursor']));
  }

  void dispose() {
    if (_ownsClient) {
      _client.close();
    }
  }

  Future<http.Response> _send(http.Request request) async {
    final streamed = await _client.send(request).timeout(requestTimeout);
    return http.Response.fromStream(streamed).timeout(requestTimeout);
  }

  HubBackupException _errorFromResponse(http.Response response) {
    String code = 'http_${response.statusCode}';
    String message = '云端备份请求失败（HTTP ${response.statusCode}）';
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map) {
        final serverCode = decoded['code'];
        final serverMessage = decoded['error'];
        if (serverCode is String && serverCode.isNotEmpty) {
          code = serverCode;
        }
        if (serverMessage is String && serverMessage.isNotEmpty) {
          message = serverMessage;
        }
      }
    } on Object {
      // 非 JSON 错误体保留默认文案。
    }
    return HubBackupException(code, message, statusCode: response.statusCode);
  }

  static Map<String, dynamic> _decodeJsonObject(List<int> bytes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const HubBackupException('bad_response', '云端响应不是合法 JSON');
    }
    if (decoded is! Map) {
      throw const HubBackupException('bad_response', '云端响应不是 JSON 对象');
    }
    return Map<String, dynamic>.from(decoded);
  }
}

final RegExp _entityPattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,63}$');

class _DecodedRestoreItem {
  _DecodedRestoreItem({
    required this.entity,
    required this.id,
    required this.op,
    required this.rev,
    required this.order,
    required this.row,
  });

  final String entity;
  final String id;
  final String op;
  final int rev;
  final int order;
  final Map<String, dynamic>? row;
}

class _ScannedRow {
  _ScannedRow({
    required this.table,
    required this.rowId,
    required this.hash,
    required this.rowJson,
  });

  final String table;
  final int rowId;
  final String hash;
  final String rowJson;

  String get key => '$table|$rowId';
}

class _PendingChange {
  _PendingChange({
    required this.entity,
    required this.entityId,
    required this.op,
    required this.ciphertext,
  });

  final String entity;
  final String entityId;
  final String op;
  final String ciphertext;

  String get sortKey => '$entity|$entityId';
}

/// Hub 本地可选加密备份服务（默认不创建；只有 `hub.backup.enabled=true` 才装配）。
///
/// - 按周期把 `hub.db` 逻辑行增量加密（AES-256-GCM）写入 `backup_outbox`，
///   只在逻辑行哈希变化时产生新条目，写 `backup_state` 记录
///   `lastSnapshotAt` / `offset` / `pending` / `error` / `lastAckAt`。
/// - 云端可达时批量上传密文块（`POST /api/hub/backup/push`），ack 后删除已确认
///   出站行；失败指数退避、保留行重试，幂等上传（服务端按 hubId+entity+id upsert）。
/// - 不参与在线读写路径；所有异常收敛到状态与日志 `HubBackup`。
/// - `verify` 可在本地解密校验 outbox（或云端 pull 后的密文块），可选导出明文
///   逻辑行用于恢复前核验；密钥始终只在本机文件，未传云端。
class HubBackupService {
  HubBackupService({
    required this.db,
    required this.hubId,
    required this.key,
    this.client,
    this.logger,
    DateTime Function()? clock,
    this.batchSize = 100,
    this.maxBackoff = const Duration(minutes: 10),
  }) : _clock = clock ?? DateTime.now,
       keyId = HubBackupCrypto.keyIdOf(key);

  final HubDatabase db;
  final String hubId;
  final List<int> key;
  final HubBackupClient? client;
  final HubLogger? logger;
  final DateTime Function() _clock;
  final int batchSize;
  final Duration maxBackoff;
  final String keyId;

  Timer? _timer;
  bool _snapshotting = false;
  bool _pushing = false;
  bool _cloudReachable = false;

  static const Set<String> _excludedTables = <String>{
    'backup_outbox',
    'backup_state',
    'command_dedupe',
  };

  int _nowMs() => _clock().millisecondsSinceEpoch;

  /// 启动周期性备份（立即启一次定时器，不阻塞 daemon 启动）。
  void start(Duration interval) {
    if (_timer != null) {
      return;
    }
    _timer = Timer.periodic(interval, (_) {
      unawaited(_tick());
    });
  }

  Future<void> _tick() async {
    try {
      await runOnce();
    } on Object catch (error) {
      logger?.warn('HubBackup', '定时备份失败：$error');
    }
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    stop();
    client?.dispose();
  }

  /// 诊断快照（`status.json` 的 `hub.backup` 区块口径）。
  Map<String, dynamic> statusJson() {
    final pending = pendingCount();
    return <String, dynamic>{
      'enabled': true,
      'cloudReachable': _cloudReachable,
      'outboxPending': pending,
      'lastAckAt': _stateInt('lastAckAt'),
      'lastSnapshotAt': _stateInt('lastSnapshotAt'),
      'offset': _stateInt('offset'),
      'pending': pending,
      'error': _stateString('error'),
      'keyId': keyId,
      'endpoint': client?.baseUri.toString() ?? '',
    };
  }

  /// 做一次增量快照（有变化才加密入队），可选紧接着上传待发送密文块。
  Future<Map<String, dynamic>> runOnce({bool upload = true}) async {
    if (_snapshotting) {
      return <String, dynamic>{
        'skipped': true,
        'reason': 'busy',
        'status': statusJson(),
      };
    }
    _snapshotting = true;
    try {
      final snapshot = await _snapshotIncremental();
      Map<String, dynamic>? pushResult;
      String? pushError;
      if (upload && client != null) {
        try {
          pushResult = await pushPending();
        } on HubBackupException catch (error) {
          pushError = error.message;
          logger?.warn('HubBackup', '备份上传失败（已安排重试）：${error.message}');
        }
      }
      return <String, dynamic>{
        ...snapshot,
        if (pushResult != null) 'push': pushResult,
        if (pushError != null) 'error': pushError,
        'status': statusJson(),
      };
    } finally {
      _snapshotting = false;
    }
  }

  /// 增量扫描 `hub.db` 逻辑行并与上次 manifest 比较。
  Future<Map<String, dynamic>> _snapshotIncremental() async {
    final now = _nowMs();
    final previous = _readManifest();
    final scanned = _scanRows();
    final changes = <_PendingChange>[];
    final upserts = <_ScannedRow>[];
    for (final entry in scanned.entries) {
      final old = previous[entry.key];
      if (old != entry.value.hash) {
        upserts.add(entry.value);
      }
    }
    final deletes = <String>[];
    for (final key in previous.keys) {
      if (!scanned.containsKey(key)) {
        deletes.add(key);
      }
    }
    if (upserts.isEmpty && deletes.isEmpty) {
      db.transaction(() {
        _writeState('lastSnapshotAt', '$now');
        _writeState('pending', '${pendingCount()}');
        _writeState('error', '');
      });
      return <String, dynamic>{
        'snapshotAt': now,
        'changes': 0,
        'inserted': 0,
        'offset': _stateInt('offset') ?? 0,
        'pending': pendingCount(),
      };
    }

    final seq = (_stateInt('seq') ?? 0) + 1;
    for (final row in upserts) {
      final aad = HubBackupCrypto.aadFor(
        entity: row.table,
        entityId: '${row.rowId}',
        op: 'upsert',
        rev: seq,
      );
      final cipher = await HubBackupCrypto.encryptItem(
        plaintext: utf8.encode(row.rowJson),
        key: key,
        aad: aad,
      );
      changes.add(
        _PendingChange(
          entity: row.table,
          entityId: '${row.rowId}',
          op: 'upsert',
          ciphertext: base64Encode(cipher),
        ),
      );
    }
    for (final manifestKey in deletes) {
      final separator = manifestKey.lastIndexOf('|');
      final table = manifestKey.substring(0, separator);
      final entityId = manifestKey.substring(separator + 1);
      final aad = HubBackupCrypto.aadFor(
        entity: table,
        entityId: entityId,
        op: 'delete',
        rev: seq,
      );
      final cipher = await HubBackupCrypto.encryptItem(
        plaintext: const <int>[],
        key: key,
        aad: aad,
      );
      changes.add(
        _PendingChange(
          entity: table,
          entityId: entityId,
          op: 'delete',
          ciphertext: base64Encode(cipher),
        ),
      );
    }
    changes.sort((a, b) => a.sortKey.compareTo(b.sortKey));

    final manifest = <String, String>{
      for (final entry in scanned.entries) entry.key: entry.value.hash,
    };
    final offset = (_stateInt('offset') ?? 0) + changes.length;
    db.transaction(() {
      for (final change in changes) {
        db.raw.execute(
          'INSERT INTO backup_outbox '
          '(entity, entity_id, op, rev, payload_json, created_at, attempts, '
          'next_attempt_at) VALUES (?, ?, ?, ?, ?, ?, 0, ?)',
          <Object?>[
            change.entity,
            change.entityId,
            change.op,
            seq,
            jsonEncode(<String, dynamic>{
              'v': 1,
              'alg': 'aes-256-gcm',
              'ciphertext': change.ciphertext,
            }),
            now,
            now,
          ],
        );
      }
      _writeState('manifest', jsonEncode(manifest));
      _writeState('seq', '$seq');
      _writeState('offset', '$offset');
      _writeState('lastSnapshotAt', '$now');
      _writeState('pending', '${pendingCount()}');
      _writeState('error', '');
    });
    logger?.info(
      'HubBackup',
      '增量快照完成 seq=$seq upserts=${upserts.length} '
          'deletes=${deletes.length} pending=${pendingCount()}',
    );
    return <String, dynamic>{
      'snapshotAt': now,
      'changes': changes.length,
      'inserted': changes.length,
      'offset': offset,
      'pending': pendingCount(),
    };
  }

  /// 批量上传待发送密文块；成功 ack 后删除已确认行，失败指数退避。
  Future<Map<String, dynamic>> pushPending() async {
    final cloud = client;
    if (cloud == null) {
      return <String, dynamic>{
        'pushed': 0,
        'skipped': true,
        'reason': 'no_cloud',
        'pending': pendingCount(),
      };
    }
    if (_pushing) {
      return <String, dynamic>{
        'pushed': 0,
        'skipped': true,
        'reason': 'busy',
        'pending': pendingCount(),
      };
    }
    _pushing = true;
    final now = _nowMs();
    final rows = db.raw.select(
      'SELECT id, entity, entity_id, op, rev, payload_json, attempts '
      'FROM backup_outbox WHERE next_attempt_at <= ? ORDER BY id LIMIT ?',
      <Object?>[now, batchSize],
    );
    try {
      if (rows.isEmpty) {
        db.transaction(() {
          _writeState('pending', '${pendingCount()}');
        });
        return <String, dynamic>{'pushed': 0, 'pending': pendingCount()};
      }
      final items = <HubBackupItem>[];
      for (final row in rows) {
        final id = row['id'] as int;
        final payloadRaw = row['payload_json'] as String;
        final Object? decoded;
        try {
          decoded = jsonDecode(payloadRaw);
        } on FormatException {
          throw HubBackupException('bad_payload', '出站备份行 $id 密文载荷损坏');
        }
        if (decoded is! Map) {
          throw HubBackupException('bad_payload', '出站备份行 $id 载荷不是对象');
        }
        final ciphertext = _text(decoded['ciphertext']);
        if (ciphertext.isEmpty) {
          throw HubBackupException('bad_payload', '出站备份行 $id 缺少密文');
        }
        items.add(
          HubBackupItem(
            entity: row['entity'] as String,
            id: row['entity_id'] as String,
            op: row['op'] as String,
            rev: row['rev'] as int,
            ciphertext: ciphertext,
          ),
        );
      }
      final lastId = rows.last['id'] as int;
      final prevCursor = _stateString('cursor');
      final nextCursor = '$lastId';
      final signature =
          '$hubId|$prevCursor|${rows.map((r) => r['id']).join(',')}';
      final batchId =
          'bak_${crypto.sha256.convert(utf8.encode(signature)).toString().substring(0, 24)}';
      final ack = await cloud.push(
        HubBackupBatch(
          batchId: batchId,
          hubId: hubId,
          prevCursor: prevCursor,
          nextCursor: nextCursor,
          items: items,
        ),
      );
      final cursor = ack.cursor.isNotEmpty ? ack.cursor : nextCursor;
      db.transaction(() {
        db.raw.execute('DELETE FROM backup_outbox WHERE id <= ?', <Object?>[
          lastId,
        ]);
        _writeState('cursor', cursor);
        _writeState('lastAckAt', '${ack.atMs}');
        _writeState('pending', '${pendingCount()}');
        _writeState('error', '');
      });
      _cloudReachable = true;
      logger?.info(
        'HubBackup',
        '上传备份批次 batch=$batchId items=${items.length} '
            'pending=${pendingCount()}',
      );
      return <String, dynamic>{
        'pushed': items.length,
        'batchId': batchId,
        'cursor': cursor,
        'pending': pendingCount(),
      };
    } on HubBackupException catch (error) {
      _cloudReachable = false;
      _recordPushFailure(
        rows.map((row) => Map<String, Object?>.from(row)).toList(),
        error.message,
        now,
      );
      rethrow;
    } on Object catch (error) {
      _cloudReachable = false;
      final wrapped = HubBackupException('network', '备份上传失败：$error');
      _recordPushFailure(
        rows.map((row) => Map<String, Object?>.from(row)).toList(),
        wrapped.message,
        now,
      );
      throw wrapped;
    } finally {
      _pushing = false;
    }
  }

  void _recordPushFailure(
    List<Map<String, Object?>> rows,
    String message,
    int now,
  ) {
    db.transaction(() {
      for (final row in rows) {
        final id = row['id'] as int;
        final attempts = ((row['attempts'] as int?) ?? 0) + 1;
        final delay = _backoffFor(attempts);
        db.raw.execute(
          'UPDATE backup_outbox SET attempts = ?, next_attempt_at = ? WHERE id = ?',
          <Object?>[attempts, now + delay.inMilliseconds, id],
        );
      }
      _writeState('error', message);
      _writeState('pending', '${pendingCount()}');
    });
  }

  Duration _backoffFor(int attempts) {
    final exponent = (attempts - 1).clamp(0, 10);
    final millis = 5000 * (1 << exponent);
    final capped = millis > maxBackoff.inMilliseconds
        ? maxBackoff.inMilliseconds
        : millis;
    return Duration(milliseconds: capped);
  }

  /// 恢复前校验：解密校验本地 outbox 或云端 pull 回来的密文块。
  ///
  /// [source] 为 `outbox`（默认）或 `cloud`；可选 [exportPath] 把校验通过的
  /// 明文逻辑行导出为本地 JSON 供恢复流程使用（不写回当前活动 `hub.db`）。
  Future<Map<String, dynamic>> verify({
    String source = 'outbox',
    String? exportPath,
  }) async {
    final List<HubBackupItem> items;
    if (source == 'cloud') {
      final cloud = client;
      if (cloud == null) {
        throw const HubBackupException(
          'backup_cloud_disabled',
          '未配置云端备份端点（--backup-url）',
        );
      }
      final pulled = await cloud.pull(hubId: hubId);
      items = pulled.items;
    } else if (source == 'outbox') {
      final rows = db.raw.select(
        'SELECT entity, entity_id, op, rev, payload_json '
        'FROM backup_outbox ORDER BY id',
      );
      items = <HubBackupItem>[];
      for (final row in rows) {
        final Object? decoded;
        try {
          decoded = jsonDecode(row['payload_json'] as String);
        } on FormatException {
          throw const HubBackupException('verify_failed', '出站备份行载荷不是合法 JSON');
        }
        if (decoded is! Map) {
          throw const HubBackupException('verify_failed', '出站备份行载荷不是对象');
        }
        items.add(
          HubBackupItem(
            entity: row['entity'] as String,
            id: row['entity_id'] as String,
            op: row['op'] as String,
            rev: row['rev'] as int,
            ciphertext: _text(decoded['ciphertext']),
          ),
        );
      }
    } else {
      throw HubBackupException(
        'invalid_args',
        'source 只能是 outbox 或 cloud：$source',
      );
    }

    final decodedRows = <Map<String, dynamic>>[];
    var rowCount = 0;
    var deleteCount = 0;
    final tables = <String>{};
    try {
      for (final item in items) {
        final cipherBytes = base64Decode(item.ciphertext);
        final plaintext = await HubBackupCrypto.decryptItem(
          ciphertext: cipherBytes,
          key: key,
          aad: HubBackupCrypto.aadFor(
            entity: item.entity,
            entityId: item.id,
            op: item.op,
            rev: item.rev,
          ),
        );
        if (item.op == 'delete') {
          deleteCount++;
        } else {
          final parsed = jsonDecode(utf8.decode(plaintext));
          if (parsed is! Map) {
            throw HubBackupException(
              'verify_failed',
              '${item.entity}/${item.id} 解密后不是行对象',
            );
          }
          rowCount++;
          tables.add(item.entity);
          decodedRows.add(<String, dynamic>{
            'entity': item.entity,
            'id': item.id,
            'op': item.op,
            'rev': item.rev,
            'row': Map<String, dynamic>.from(parsed),
          });
        }
      }
    } on HubBackupException {
      rethrow;
    } on Object catch (error) {
      throw HubBackupException('verify_failed', '备份校验失败：$error');
    }

    String? exported;
    final target = exportPath?.trim() ?? '';
    if (target.isNotEmpty) {
      final file = File(target);
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode(<String, dynamic>{
          'version': 1,
          'hubId': hubId,
          'exportedAt': _nowMs(),
          'source': source,
          'items': decodedRows,
        }),
        flush: true,
      );
      exported = file.path;
    }
    final sortedTables = tables.toList()..sort();
    return <String, dynamic>{
      'ok': true,
      'source': source,
      'items': items.length,
      'rows': rowCount,
      'deletes': deleteCount,
      'tables': sortedTables,
      'pending': pendingCount(),
      'lastSnapshotAt': _stateInt('lastSnapshotAt'),
      'offset': _stateInt('offset'),
      if (exported != null) 'exportPath': exported,
    };
  }

  /// 用户发起的恢复写回（默认不自动执行）。
  ///
  /// 解密全部密文块并校验版本/完整性/冲突后再在单个事务内写回 `hub.db`；
  /// 冲突策略固定为按 `entity + entity_id + rev` 单调：更高 rev 应用，
  /// 同 rev 幂等跳过，低 rev 作为过期条目跳过并汇报。`dry-run` 只校验并返回
  /// 报告，不写目标库（也不更新冲突状态）。失败时事务整体回滚，不破坏现有数据。
  Future<Map<String, dynamic>> restore({
    String source = 'outbox',
    bool dryRun = false,
    String? targetPath,
    String? hubId,
    String? token,
    String conflictPolicy = 'monotonic_rev',
  }) async {
    if (conflictPolicy != 'monotonic_rev') {
      throw HubBackupException(
        'invalid_args',
        '冲突策略仅支持 monotonic_rev：$conflictPolicy',
      );
    }
    final overrideHubId = hubId?.trim() ?? '';
    final effectiveHubId = overrideHubId.isEmpty ? this.hubId : overrideHubId;
    final items = await _collectRestoreItems(source, effectiveHubId, token);
    final decoded = await _decodeRestoreItems(items);

    HubDatabase? ownedTarget;
    Directory? tempDir;
    final HubDatabase target;
    final String targetLabel;
    final trimmedTarget = targetPath?.trim() ?? '';
    if (trimmedTarget.isEmpty) {
      target = db;
      targetLabel = db.path;
    } else {
      final file = File(trimmedTarget);
      if (dryRun && !await file.exists()) {
        tempDir = await Directory.systemTemp.createTemp('hub_backup_restore_');
        ownedTarget = HubDatabase.open(File(p.join(tempDir.path, 'hub.db')));
        target = ownedTarget;
      } else {
        ownedTarget = HubDatabase.open(file);
        target = ownedTarget;
      }
      targetLabel = file.path;
    }

    try {
      final applied = _readRestoreApplied(target);
      final working = Map<String, int>.of(applied);
      var upsertsApplied = 0;
      var deletesApplied = 0;
      var planned = 0;
      var idempotent = 0;
      var stale = 0;
      final skippedItems = <Map<String, dynamic>>[];
      final tables = <String>{};
      final toApply = <_DecodedRestoreItem>[];

      for (final item in decoded) {
        _validateRestoreItem(target, item);
        final key = '${item.entity}|${item.id}';
        final current = working[key];
        if (current != null && item.rev == current) {
          idempotent++;
          skippedItems.add(<String, dynamic>{
            'entity': item.entity,
            'id': item.id,
            'rev': item.rev,
            'op': item.op,
            'reason': 'idempotent',
          });
          continue;
        }
        if (current != null && item.rev < current) {
          stale++;
          skippedItems.add(<String, dynamic>{
            'entity': item.entity,
            'id': item.id,
            'rev': item.rev,
            'op': item.op,
            'reason': 'stale',
            'currentRev': current,
          });
          continue;
        }
        planned++;
        tables.add(item.entity);
        toApply.add(item);
        working[key] = item.rev;
        if (item.op == 'delete') {
          deletesApplied++;
        } else {
          upsertsApplied++;
        }
      }

      if (!dryRun && toApply.isNotEmpty) {
        try {
          target.transaction(() {
            for (final item in toApply) {
              _applyRestoreItem(target, item);
            }
            _writeRestoreApplied(target, working);
          });
        } on HubBackupException {
          rethrow;
        } on Object catch (error) {
          throw HubBackupException('restore_failed', '恢复写回失败（已回滚）：$error');
        }
      }

      final sortedTables = tables.toList()..sort();
      final result = <String, dynamic>{
        'ok': true,
        'source': source,
        'hubId': effectiveHubId,
        'dryRun': dryRun,
        'target': targetLabel,
        'conflictPolicy': conflictPolicy,
        'keyId': keyId,
        'items': decoded.length,
        'upserts': decoded.where((item) => item.op == 'upsert').length,
        'deletes': decoded.where((item) => item.op == 'delete').length,
        'applied': dryRun ? 0 : planned,
        'wouldApply': planned,
        'upserted': dryRun ? 0 : upsertsApplied,
        'deleted': dryRun ? 0 : deletesApplied,
        'idempotent': idempotent,
        'stale': stale,
        'skipped': idempotent + stale,
        'skippedItems': skippedItems,
        'tables': sortedTables,
      };
      logger?.info(
        'HubBackup',
        '恢复${dryRun ? '预检' : '写回'}完成 source=$source items=${decoded.length} '
            'applied=$planned idempotent=$idempotent stale=$stale '
            'target=$targetLabel',
      );
      return result;
    } finally {
      if (ownedTarget != null && !ownedTarget.isClosed) {
        ownedTarget.close();
      }
      if (tempDir != null && tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    }
  }

  Future<List<HubBackupItem>> _collectRestoreItems(
    String source,
    String effectiveHubId,
    String? token,
  ) async {
    if (source == 'cloud') {
      final cloud = client;
      if (cloud == null) {
        throw const HubBackupException(
          'backup_cloud_disabled',
          '未配置云端备份端点（--backup-url）',
        );
      }
      final pulled = await cloud.pull(hubId: effectiveHubId, token: token);
      return pulled.items;
    }
    if (source != 'outbox') {
      throw HubBackupException(
        'invalid_args',
        'source 只能是 outbox 或 cloud：$source',
      );
    }
    final rows = db.raw.select(
      'SELECT entity, entity_id, op, rev, payload_json '
      'FROM backup_outbox ORDER BY id',
    );
    final items = <HubBackupItem>[];
    for (final row in rows) {
      final Object? decoded;
      try {
        decoded = jsonDecode(row['payload_json'] as String);
      } on FormatException {
        throw const HubBackupException('verify_failed', '出站备份行载荷不是合法 JSON');
      }
      if (decoded is! Map) {
        throw const HubBackupException('verify_failed', '出站备份行载荷不是对象');
      }
      final payload = Map<String, dynamic>.from(decoded);
      final version = payload['v'];
      if (version != null && version != 1) {
        throw HubBackupException('unsupported_version', '备份载荷版本不支持：$version');
      }
      final alg = payload['alg'];
      if (alg != null && '${alg}'.trim() != 'aes-256-gcm') {
        throw HubBackupException('unsupported_version', '备份加密算法不支持：$alg');
      }
      final ciphertext = _text(payload['ciphertext']);
      if (ciphertext.isEmpty) {
        throw const HubBackupException('verify_failed', '出站备份行缺少密文');
      }
      items.add(
        HubBackupItem(
          entity: row['entity'] as String,
          id: row['entity_id'] as String,
          op: row['op'] as String,
          rev: row['rev'] as int,
          ciphertext: ciphertext,
        ),
      );
    }
    return items;
  }

  Future<List<_DecodedRestoreItem>> _decodeRestoreItems(
    List<HubBackupItem> items,
  ) async {
    final decoded = <_DecodedRestoreItem>[];
    for (var index = 0; index < items.length; index++) {
      final item = items[index];
      if (item.rev < 0) {
        throw HubBackupException(
          'verify_failed',
          '${item.entity}/${item.id} 的 rev 非法：${item.rev}',
        );
      }
      if (!_entityPattern.hasMatch(item.entity)) {
        throw HubBackupException(
          'verify_failed',
          '备份条目 entity 非法：${item.entity}',
        );
      }
      if (int.tryParse(item.id) == null) {
        throw HubBackupException(
          'verify_failed',
          '备份条目 id 必须是整数 rowid：${item.id}',
        );
      }
      final List<int> cipherBytes;
      try {
        cipherBytes = base64Decode(item.ciphertext);
      } on Object catch (error) {
        throw HubBackupException(
          'verify_failed',
          '${item.entity}/${item.id} 密文不是合法 base64：$error',
        );
      }
      final plaintext = await HubBackupCrypto.decryptItem(
        ciphertext: cipherBytes,
        key: key,
        aad: HubBackupCrypto.aadFor(
          entity: item.entity,
          entityId: item.id,
          op: item.op,
          rev: item.rev,
        ),
      );
      Map<String, dynamic>? row;
      if (item.op == 'upsert') {
        final Object? parsed;
        try {
          parsed = jsonDecode(utf8.decode(plaintext));
        } on Object catch (error) {
          throw HubBackupException(
            'verify_failed',
            '${item.entity}/${item.id} 解密后不是合法行 JSON：$error',
          );
        }
        if (parsed is! Map) {
          throw HubBackupException(
            'verify_failed',
            '${item.entity}/${item.id} 解密后不是行对象',
          );
        }
        row = Map<String, dynamic>.from(parsed);
      }
      decoded.add(
        _DecodedRestoreItem(
          entity: item.entity,
          id: item.id,
          op: item.op,
          rev: item.rev,
          order: index,
          row: row,
        ),
      );
    }
    decoded.sort((a, b) {
      final entityCmp = a.entity.compareTo(b.entity);
      if (entityCmp != 0) {
        return entityCmp;
      }
      final idCmp = a.id.compareTo(b.id);
      if (idCmp != 0) {
        return idCmp;
      }
      final revCmp = a.rev.compareTo(b.rev);
      if (revCmp != 0) {
        return revCmp;
      }
      return a.order.compareTo(b.order);
    });
    return decoded;
  }

  void _validateRestoreItem(HubDatabase target, _DecodedRestoreItem item) {
    if (item.entity.startsWith('sqlite_') ||
        _excludedTables.contains(item.entity)) {
      throw HubBackupException('restore_failed', '不允许恢复内部表：${item.entity}');
    }
    final tableRows = target.raw.select(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      <Object?>[item.entity],
    );
    if (tableRows.isEmpty) {
      throw HubBackupException('restore_failed', '目标库缺少表：${item.entity}');
    }
    if (item.op == 'delete') {
      return;
    }
    final row = item.row;
    if (row == null || row.isEmpty) {
      throw HubBackupException(
        'restore_failed',
        '${item.entity}/${item.id} 缺少行数据',
      );
    }
    final columns = <String>{};
    for (final column in target.raw.select(
      'PRAGMA table_info("${item.entity.replaceAll('"', '""')}")',
    )) {
      final name = '${column['name'] ?? ''}';
      if (name.isNotEmpty) {
        columns.add(name);
      }
    }
    for (final key in row.keys) {
      if (key == '__hub_rowid' || !columns.contains(key)) {
        throw HubBackupException(
          'restore_failed',
          '${item.entity}/${item.id} 含未知列：$key',
        );
      }
    }
  }

  void _applyRestoreItem(HubDatabase target, _DecodedRestoreItem item) {
    final table = '"${item.entity.replaceAll('"', '""')}"';
    final rowId = int.parse(item.id);
    if (item.op == 'delete') {
      target.raw.execute('DELETE FROM $table WHERE rowid = ?', <Object?>[
        rowId,
      ]);
      return;
    }
    final row = item.row!;
    final columns = row.keys.toList()..sort();
    final values = <Object?>[
      for (final column in columns) _decodeRestoreValue(row[column]),
    ];
    final existing = target.raw.select(
      'SELECT 1 FROM $table WHERE rowid = ?',
      <Object?>[rowId],
    );
    if (existing.isNotEmpty) {
      final assignments = columns
          .map((column) => '"${column.replaceAll('"', '""')}" = ?')
          .join(', ');
      target.raw.execute(
        'UPDATE $table SET $assignments WHERE rowid = ?',
        <Object?>[...values, rowId],
      );
    } else {
      final columnSql = columns
          .map((column) => '"${column.replaceAll('"', '""')}"')
          .join(', ');
      final placeholders = List<String>.filled(columns.length, '?').join(', ');
      target.raw.execute(
        'INSERT INTO $table (rowid, $columnSql) VALUES (?, $placeholders)',
        <Object?>[rowId, ...values],
      );
    }
  }

  Object? _decodeRestoreValue(Object? value) {
    if (value is Map) {
      if (value.length == 1 && value.containsKey('\$blob')) {
        final raw = '${value['\$blob'] ?? ''}'.trim();
        try {
          return Uint8List.fromList(base64Decode(raw));
        } on Object catch (error) {
          throw HubBackupException('restore_failed', '备份 blob 字段非法：$error');
        }
      }
      return jsonEncode(Map<String, dynamic>.from(value));
    }
    if (value is List) {
      return jsonEncode(value);
    }
    return value;
  }

  Map<String, int> _readRestoreApplied(HubDatabase target) {
    final rows = target.raw.select(
      'SELECT value FROM backup_state WHERE key = ?',
      <Object?>['restore.applied'],
    );
    if (rows.isEmpty) {
      return <String, int>{};
    }
    final raw = '${rows.first['value'] ?? ''}'.trim();
    if (raw.isEmpty) {
      return <String, int>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const HubBackupException('restore_failed', '恢复冲突状态损坏（不是合法 JSON）');
    }
    if (decoded is! Map) {
      throw const HubBackupException('restore_failed', '恢复冲突状态损坏（不是对象）');
    }
    final out = <String, int>{};
    for (final entry in decoded.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || value is! int) {
        throw const HubBackupException('restore_failed', '恢复冲突状态字段非法');
      }
      out[key] = value;
    }
    return out;
  }

  void _writeRestoreApplied(HubDatabase target, Map<String, int> applied) {
    target.raw.execute(
      'INSERT INTO backup_state (key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      <Object?>['restore.applied', jsonEncode(applied)],
    );
  }

  /// 当前 pending 出站行数（只读，不产生副作用）。
  int pendingCount() {
    final rows = db.raw.select('SELECT COUNT(*) AS c FROM backup_outbox');
    return rows.isEmpty ? 0 : (rows.first['c'] as int? ?? 0);
  }

  String _stateString(String key, {String fallback = ''}) {
    final rows = db.raw.select(
      'SELECT value FROM backup_state WHERE key = ?',
      <Object?>[key],
    );
    if (rows.isEmpty) {
      return fallback;
    }
    return (rows.first['value'] as String?) ?? fallback;
  }

  int? _stateInt(String key) {
    final raw = _stateString(key).trim();
    if (raw.isEmpty) {
      return null;
    }
    return int.tryParse(raw);
  }

  void _writeState(String key, String value) {
    db.raw.execute(
      'INSERT INTO backup_state (key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      <Object?>[key, value],
    );
  }

  Map<String, String> _readManifest() {
    final raw = _stateString('manifest').trim();
    if (raw.isEmpty) {
      return <String, String>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return <String, String>{};
    }
    if (decoded is! Map) {
      return <String, String>{};
    }
    return <String, String>{
      for (final entry in decoded.entries)
        if (entry.key is String && entry.value is String)
          entry.key as String: entry.value as String,
    };
  }

  Map<String, _ScannedRow> _scanRows() {
    final result = <String, _ScannedRow>{};
    final tableRows = db.raw.select(
      "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
    );
    for (final tableRow in tableRows) {
      final name = tableRow['name'] as String? ?? '';
      if (name.isEmpty ||
          name.startsWith('sqlite_') ||
          _excludedTables.contains(name)) {
        continue;
      }
      final quoted = name.replaceAll('"', '""');
      List<Map<String, Object?>> rows;
      try {
        rows = db.raw
            .select(
              'SELECT rowid AS __hub_rowid, * FROM "$quoted" ORDER BY rowid',
            )
            .map((row) => Map<String, Object?>.from(row))
            .toList();
      } on Object {
        // 没有 rowid 的表（如 WITHOUT ROWID）跳过，不影响其余业务表。
        continue;
      }
      for (final row in rows) {
        final rowIdRaw = row['__hub_rowid'];
        if (rowIdRaw is! int) {
          continue;
        }
        final normalized = _normalizeRow(row);
        final rowJson = jsonEncode(normalized);
        final hash = crypto.sha256.convert(utf8.encode(rowJson)).toString();
        final scanned = _ScannedRow(
          table: name,
          rowId: rowIdRaw,
          hash: hash,
          rowJson: rowJson,
        );
        result[scanned.key] = scanned;
      }
    }
    return result;
  }

  Map<String, dynamic> _normalizeRow(Map<String, Object?> row) {
    final keys = row.keys.where((key) => key != '__hub_rowid').toList()..sort();
    final out = <String, dynamic>{};
    for (final key in keys) {
      out[key] = _normalizeValue(row[key]);
    }
    return out;
  }

  Object? _normalizeValue(Object? value) {
    if (value is Uint8List) {
      return <String, dynamic>{'\$blob': base64Encode(value)};
    }
    if (value is List<int>) {
      return <String, dynamic>{'\$blob': base64Encode(value)};
    }
    if (value is Map) {
      return Map<String, dynamic>.from(value);
    }
    if (value is List) {
      return List<dynamic>.of(value);
    }
    return value;
  }
}

String _text(Object? raw) => raw is String ? raw.trim() : '';
