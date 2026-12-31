import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:lgroup_chat_core/lgroup_chat_core.dart'
    show kHubBlobChunkSize, kHubBlobMaxChunkBytes;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../hub_paths.dart';
import '../storage/hub_database.dart';

/// 附件仓业务错误（摘要非法、分块乱序、校验失败等）。
class HubAttachmentException implements Exception {
  const HubAttachmentException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'HubAttachmentException($code): $message';
}

final RegExp _digestPattern = RegExp(r'^[0-9a-f]{64}$');
final Random _attachmentRandom = Random.secure();

String _newAttachmentId(int nowMs) {
  final suffix = List<int>.generate(
    6,
    (_) => _attachmentRandom.nextInt(256),
  ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return 'att_${nowMs.toRadixString(36)}_$suffix';
}

String _safeAttachmentName(String raw, String sha256) {
  final base = p.basename(raw.trim());
  if (base.isEmpty || base == '.' || base == '..') {
    return sha256.substring(0, 12);
  }
  return base.length <= 120 ? base : base.substring(0, 120);
}

/// 附件索引（`attachments` 表）；字节在主终端本地内容寻址仓。
class HubAttachment {
  const HubAttachment({
    required this.id,
    required this.sha256,
    required this.size,
    required this.mime,
    required this.name,
    required this.localPath,
    required this.state,
    required this.source,
    required this.createdAtMs,
    this.lastUsedAtMs,
  });

  final String id;
  final String sha256;
  final int size;
  final String mime;
  final String name;

  /// 内容寻址仓内的相对路径 `<sha[0:2]>/<sha>`。
  final String localPath;

  /// `local` / `uploading` / `failed`。
  final String state;
  final String source;
  final int createdAtMs;
  final int? lastUsedAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'sha256': sha256,
    'size': size,
    'mime': mime,
    'name': name,
    'localPath': localPath,
    'state': state,
    'source': source,
    'createdAt': createdAtMs,
    if (lastUsedAtMs != null) 'lastUsedAt': lastUsedAtMs,
  };
}

/// 附件分块（与 `hub_protocol.dart` 的 blob_put/get 分块帧对齐）。
class HubAttachmentChunk {
  const HubAttachmentChunk({
    required this.index,
    required this.data,
    required this.last,
  });

  final int index;
  final List<int> data;
  final bool last;
}

class _PendingUpload {
  _PendingUpload({
    required this.sha256,
    required this.expectedSize,
    required this.chunkSize,
    required this.tempFile,
  });

  final String sha256;
  final int expectedSize;
  final int chunkSize;
  final File tempFile;
  int receivedBytes = 0;
  int nextIndex = 0;
}

/// 主终端附件仓（§5.2 方案 A）：字节存 `<数据目录>/hub/attachments/<sha[0:2]>/<sha>`，
/// `attachments` 表是索引。内容寻址天然幂等去重；清空云端不会影响附件。
///
/// - 负责：落盘/读取/分块上传接收/分块读出/统计；
/// - 不负责：R2 临时投递（P4）与消息引用（上层投影）。
class HubAttachmentStore {
  HubAttachmentStore(this.db, {required this.paths, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final HubPaths paths;
  final DateTime Function() _clock;
  final Map<String, _PendingUpload> _uploads = <String, _PendingUpload>{};

  int _nowMs() => _clock().millisecondsSinceEpoch;

  Directory get attachmentsDirectory => paths.attachmentsDirectory;

  Directory get tempDirectory =>
      Directory(p.join(attachmentsDirectory.path, '.tmp'));

  int get localCount {
    final rows = db.raw.select(
      "SELECT COUNT(*) AS c FROM attachments WHERE state = 'local'",
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  int get localBytes {
    final rows = db.raw.select(
      "SELECT COALESCE(SUM(size), 0) AS total FROM attachments "
      "WHERE state = 'local'",
    );
    return (rows.first['total'] as int?) ?? 0;
  }

  HubAttachment? getById(String id) {
    final rows = db.raw.select(
      'SELECT * FROM attachments WHERE id = ?',
      <Object?>[id.trim()],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  HubAttachment? findBySha(String sha256) {
    final rows = db.raw.select(
      'SELECT * FROM attachments WHERE sha256 = ?',
      <Object?>[sha256.trim().toLowerCase()],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  List<HubAttachment> listAttachments({int limit = 100}) {
    final rows = db.raw.select(
      'SELECT * FROM attachments ORDER BY created_at DESC, id DESC LIMIT ?',
      <Object?>[limit.clamp(1, 500)],
    );
    return <HubAttachment>[for (final row in rows) _fromRow(row)];
  }

  /// 附件字节文件；索引记录在但字节缺失时返回 null。
  File? fileOf(HubAttachment attachment) {
    final file = _contentFile(attachment.sha256);
    return file != null && file.existsSync() ? file : null;
  }

  /// 直接写入字节（同 sha256 幂等去重，重复写入不重复占空间）。
  Future<HubAttachment> putBytes(
    List<int> bytes, {
    String mime = '',
    String name = '',
    String source = '',
  }) async {
    final data = Uint8List.fromList(bytes);
    final sha = crypto.sha256.convert(data).toString();
    final target = _contentFile(sha)!;
    await target.parent.create(recursive: true);
    final needsWrite =
        !await target.exists() || await target.length() != data.length;
    if (needsWrite) {
      final tmp = File(p.join(target.parent.path, '.$sha.${_nowMs()}.tmp'));
      await tmp.writeAsBytes(data, flush: true);
      if (await target.exists()) {
        await target.delete();
      }
      await tmp.rename(target.path);
    }
    return _upsertRecord(
      sha256: sha,
      size: data.length,
      mime: mime,
      name: name,
      source: source,
    );
  }

  // ---- 分块上传（blob_put_*） ----

  /// 开始一次分块上传；同 sha 重复开始视为冲突，需要先 abort。
  void beginUpload({
    required String sha256,
    required int size,
    int chunkSize = kHubBlobChunkSize,
  }) {
    final digest = _requireDigest(sha256);
    if (size < 0) {
      throw const HubAttachmentException('invalid_args', '附件大小不能为负');
    }
    if (chunkSize <= 0 || chunkSize > kHubBlobMaxChunkBytes) {
      throw const HubAttachmentException('invalid_args', '分块大小超出范围');
    }
    if (_uploads.containsKey(digest)) {
      throw const HubAttachmentException('conflict', '该附件分块上传已在进行');
    }
    tempDirectory.createSync(recursive: true);
    final tempFile = File(p.join(tempDirectory.path, '$digest.part'));
    _uploads[digest] = _PendingUpload(
      sha256: digest,
      expectedSize: size,
      chunkSize: chunkSize,
      tempFile: tempFile,
    );
  }

  /// 追加第 [index] 块；必须按序，乱序/越界拒绝。
  Future<void> putChunk({
    required String sha256,
    required int index,
    required List<int> data,
  }) async {
    final digest = _requireDigest(sha256);
    final pending = _uploads[digest];
    if (pending == null) {
      throw const HubAttachmentException('not_found', '没有进行中的附件上传');
    }
    if (index != pending.nextIndex) {
      throw HubAttachmentException(
        'bad_frame',
        '附件分块乱序：期望 ${pending.nextIndex}，收到 $index',
      );
    }
    if (data.isEmpty || data.length > kHubBlobMaxChunkBytes) {
      throw const HubAttachmentException('bad_frame', '分块数据为空或超过上限');
    }
    if (pending.receivedBytes + data.length > pending.expectedSize) {
      throw const HubAttachmentException('blob_too_large', '附件分块超过声明大小');
    }
    await pending.tempFile.writeAsBytes(
      data,
      mode: FileMode.append,
      flush: true,
    );
    pending.receivedBytes += data.length;
    pending.nextIndex++;
  }

  /// 完成分块上传：校验大小与 sha256 后移入内容仓并落索引。
  Future<HubAttachment> finishUpload({
    required String sha256,
    String mime = '',
    String name = '',
    String source = '',
  }) async {
    final digest = _requireDigest(sha256);
    final pending = _uploads.remove(digest);
    if (pending == null) {
      throw const HubAttachmentException('not_found', '没有进行中的附件上传');
    }
    try {
      if (pending.receivedBytes != pending.expectedSize) {
        throw HubAttachmentException(
          'bad_frame',
          '附件分块不完整：收到 ${pending.receivedBytes} / ${pending.expectedSize} 字节',
        );
      }
      final bytes = await pending.tempFile.readAsBytes();
      final actual = crypto.sha256.convert(bytes).toString();
      if (actual != digest) {
        throw const HubAttachmentException('blob_digest_mismatch', '附件摘要校验失败');
      }
      final target = _contentFile(digest)!;
      await target.parent.create(recursive: true);
      if (await target.exists()) {
        await pending.tempFile.delete();
      } else {
        await pending.tempFile.rename(target.path);
      }
      return _upsertRecord(
        sha256: digest,
        size: pending.expectedSize,
        mime: mime,
        name: name,
        source: source,
      );
    } on HubAttachmentException {
      await _deleteQuietly(pending.tempFile);
      rethrow;
    }
  }

  Future<void> abortUpload(String sha256) async {
    final digest = _requireDigest(sha256);
    final pending = _uploads.remove(digest);
    if (pending != null) {
      await _deleteQuietly(pending.tempFile);
    }
  }

  /// 清理上次进程遗留的半截上传临时文件。
  void cleanupTemp() {
    final dir = tempDirectory;
    if (!dir.existsSync()) {
      return;
    }
    for (final entity in dir.listSync()) {
      if (entity is File) {
        try {
          entity.deleteSync();
        } on Object {
          // 单个临时文件删除失败不影响其它清理。
        }
      }
    }
  }

  // ---- 分块读出（blob_get_*） ----

  /// 按块流式读取附件字节；索引在但字节缺失返回空流并抛 `not_found`。
  Stream<HubAttachmentChunk> readChunks(
    String attachmentId, {
    int chunkSize = kHubBlobChunkSize,
  }) async* {
    if (chunkSize <= 0 || chunkSize > kHubBlobMaxChunkBytes) {
      throw const HubAttachmentException('invalid_args', '分块大小超出范围');
    }
    final attachment = getById(attachmentId);
    if (attachment == null) {
      throw HubAttachmentException('not_found', '附件不存在：$attachmentId');
    }
    final file = fileOf(attachment);
    if (file == null) {
      throw HubAttachmentException('not_found', '附件字节已丢失：$attachmentId');
    }
    final total = await file.length();
    if (total == 0) {
      yield const HubAttachmentChunk(index: 0, data: <int>[], last: true);
      return;
    }
    final handle = await file.open(mode: FileMode.read);
    try {
      var offset = 0;
      var index = 0;
      while (offset < total) {
        final toRead = min(chunkSize, total - offset);
        final data = await handle.read(toRead);
        if (data.isEmpty) {
          break;
        }
        offset += data.length;
        yield HubAttachmentChunk(
          index: index,
          data: data,
          last: offset >= total,
        );
        index++;
      }
    } finally {
      await handle.close();
    }
  }

  /// 按序号读取单个分块（控制端点分块下载用，避免整文件读入内存）。
  Future<HubAttachmentChunk> readChunk(
    String attachmentId,
    int index, {
    int chunkSize = kHubBlobChunkSize,
  }) async {
    if (chunkSize <= 0 || chunkSize > kHubBlobMaxChunkBytes) {
      throw const HubAttachmentException('invalid_args', '分块大小超出范围');
    }
    if (index < 0) {
      throw HubAttachmentException('bad_frame', '分块序号非法：$index');
    }
    final attachment = getById(attachmentId);
    if (attachment == null) {
      throw HubAttachmentException('not_found', '附件不存在：$attachmentId');
    }
    final file = fileOf(attachment);
    if (file == null) {
      throw HubAttachmentException('not_found', '附件字节已丢失：$attachmentId');
    }
    final total = await file.length();
    if (total == 0) {
      if (index == 0) {
        return const HubAttachmentChunk(index: 0, data: <int>[], last: true);
      }
      throw HubAttachmentException('bad_frame', '分块序号越界：$index');
    }
    final offset = index * chunkSize;
    if (offset >= total) {
      throw HubAttachmentException('bad_frame', '分块序号越界：$index');
    }
    final toRead = min(chunkSize, total - offset);
    final handle = await file.open(mode: FileMode.read);
    try {
      await handle.setPosition(offset);
      final data = await handle.read(toRead);
      return HubAttachmentChunk(
        index: index,
        data: data,
        last: offset + data.length >= total,
      );
    } finally {
      await handle.close();
    }
  }

  /// 打开附件读取全文字节（小文件/测试用；大文件走 [readChunks]）。
  Future<Uint8List> readBytes(String attachmentId) async {
    final attachment = getById(attachmentId);
    if (attachment == null) {
      throw HubAttachmentException('not_found', '附件不存在：$attachmentId');
    }
    final file = fileOf(attachment);
    if (file == null) {
      throw HubAttachmentException('not_found', '附件字节已丢失：$attachmentId');
    }
    return file.readAsBytes();
  }

  HubAttachment _upsertRecord({
    required String sha256,
    required int size,
    required String mime,
    required String name,
    required String source,
  }) {
    final now = _nowMs();
    final existing = findBySha(sha256);
    final localPath = '${sha256.substring(0, 2)}/$sha256';
    if (existing != null) {
      db.transaction(() {
        db.raw.execute(
          'UPDATE attachments SET size = ?, mime = ?, name = ?, local_path = ?, '
          "state = 'local', source = ?, last_used_at = ? WHERE id = ?",
          <Object?>[
            size,
            mime.trim().isEmpty ? existing.mime : mime.trim(),
            name.trim().isEmpty
                ? existing.name
                : _safeAttachmentName(name, sha256),
            localPath,
            source.trim().isEmpty ? existing.source : source.trim(),
            now,
            existing.id,
          ],
        );
      });
      return getById(existing.id)!;
    }
    final id = _newAttachmentId(now);
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO attachments (id, sha256, size, mime, name, local_path, '
        'state, source, created_at, last_used_at) '
        "VALUES (?, ?, ?, ?, ?, ?, 'local', ?, ?, ?)",
        <Object?>[
          id,
          sha256,
          size,
          mime.trim(),
          _safeAttachmentName(name, sha256),
          localPath,
          source.trim(),
          now,
          now,
        ],
      );
    });
    return getById(id)!;
  }

  File? _contentFile(String sha256) {
    if (!_digestPattern.hasMatch(sha256)) {
      return null;
    }
    return paths.attachmentFile(sha256);
  }

  static String _requireDigest(String raw) {
    final value = raw.trim().toLowerCase();
    if (!_digestPattern.hasMatch(value)) {
      throw HubAttachmentException(
        'bad_frame',
        'blobId 必须是 64 位小写 sha256 hex：$raw',
      );
    }
    return value;
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on Object {
      // 清理失败不影响主流程。
    }
  }

  HubAttachment _fromRow(Row row) => HubAttachment(
    id: row['id'] as String,
    sha256: (row['sha256'] as String?) ?? '',
    size: (row['size'] as int?) ?? 0,
    mime: (row['mime'] as String?) ?? '',
    name: (row['name'] as String?) ?? '',
    localPath: (row['local_path'] as String?) ?? '',
    state: (row['state'] as String?) ?? 'local',
    source: (row['source'] as String?) ?? '',
    createdAtMs: (row['created_at'] as int?) ?? 0,
    lastUsedAtMs: row['last_used_at'] as int?,
  );
}
