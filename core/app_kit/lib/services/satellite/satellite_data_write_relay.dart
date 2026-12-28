import 'dart:convert';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../library_service.dart';
import 'satellite_data_write_service.dart';
import 'terminal_write_key_store.dart';

/// 主终端侧处理独立分身经云端中继发来的写入/上传帧。
///
/// 服务端只转发密文信封；这里用主终端私钥解密，再交给
/// [SatelliteDataWriteService]（含主终端确认、落库与审计）。
class SatelliteDataWriteRelay {
  SatelliteDataWriteRelay({
    required this.dataDirectory,
    required this.service,
    required this.keyStore,
    this.clock,
  });

  final Directory dataDirectory;
  final SatelliteDataWriteService service;
  final TerminalWriteKeyStore keyStore;
  final DateTime Function()? clock;

  static const Duration _uploadTtl = Duration(minutes: 10);

  final Map<String, _PendingUpload> _uploads = <String, _PendingUpload>{};

  DateTime get _now => (clock ?? DateTime.now)();

  Future<Map<String, Object?>> handleFrame(Map<String, dynamic> frame) async {
    final type = frame['type'] is String ? frame['type'] as String : '';
    try {
      switch (type) {
        case DataWriteFrame.write:
          return await _handleWrite(frame);
        case DataWriteFrame.uploadBegin:
          return await _handleUploadBegin(frame);
        case DataWriteFrame.uploadChunk:
          return await _handleUploadChunk(frame);
        case DataWriteFrame.uploadFinish:
          return await _handleUploadFinish(frame);
      }
      return const <String, Object?>{'ok': false, 'code': 'invalid_op'};
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'SatelliteWrite',
        '处理云端写入帧失败：$type',
        error: error,
        stackTrace: stackTrace,
      );
      return const <String, Object?>{'ok': false, 'code': 'failed'};
    }
  }

  Future<Map<String, Object?>> _handleWrite(Map<String, dynamic> frame) async {
    final capabilityId = canonicalDataWriteCapabilityId(
      '${frame['capabilityId'] ?? ''}',
    );
    if (capabilityId.isEmpty) {
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    if (capabilityId == 'data.library.import') {
      return const <String, Object?>{
        'ok': false,
        'code': 'invalid_arguments',
        'message': '独立分身导入资料库请使用分片上传接口',
      };
    }
    final envelope = frame['envelope'] is String
        ? frame['envelope'] as String
        : '';
    if (envelope.isEmpty) {
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    final pair = await keyStore.loadOrCreate();
    final payload = await openTerminalJson(
      envelope,
      privateKey: pair.privateKey,
    );
    if (payload == null) {
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    final capability = _localCapabilityId(capabilityId);
    final result = await service.execute(
      capabilityId: capability,
      args: payload,
      requesterTerminalId: '${frame['requesterTerminalId'] ?? ''}',
      requesterName: '${frame['requesterName'] ?? ''}',
      requestId: '${frame['requestId'] ?? ''}',
      transport: 'cloud',
    );
    return result.toJson();
  }

  Future<Map<String, Object?>> _handleUploadBegin(
    Map<String, dynamic> frame,
  ) async {
    _pruneUploads();
    final requestId = '${frame['requestId'] ?? ''}'.trim();
    final envelope = frame['envelope'] is String
        ? frame['envelope'] as String
        : '';
    if (requestId.isEmpty || envelope.isEmpty) {
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    if (_uploads.containsKey(requestId)) {
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    final pair = await keyStore.loadOrCreate();
    final meta = await openTerminalJson(envelope, privateKey: pair.privateKey);
    if (meta == null) {
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    final rawName = meta['fileName'];
    final fileName = rawName is String ? p.basename(rawName.trim()) : '';
    final sizeBytes = meta['sizeBytes'];
    final chunkCount = meta['chunkCount'];
    if (fileName.isEmpty ||
        sizeBytes is! int ||
        sizeBytes <= 0 ||
        sizeBytes > LibraryService.maxFileBytes ||
        chunkCount is! int ||
        chunkCount <= 0 ||
        chunkCount > 4096) {
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    final tempDir = await Directory.systemTemp.createTemp('lgroup_upload_');
    final tempFile = File(p.join(tempDir.path, 'upload.bin'));
    final sink = tempFile.openWrite();
    _uploads[requestId] = _PendingUpload(
      tempDir: tempDir,
      tempFile: tempFile,
      sink: sink,
      fileName: fileName,
      sizeBytes: sizeBytes,
      chunkCount: chunkCount,
      receivedBytes: 0,
      nextIndex: 0,
      expiresAt: _now.add(_uploadTtl),
    );
    return const <String, Object?>{'ok': true};
  }

  Future<Map<String, Object?>> _handleUploadChunk(
    Map<String, dynamic> frame,
  ) async {
    _pruneUploads();
    final requestId = '${frame['requestId'] ?? ''}'.trim();
    final upload = _uploads[requestId];
    if (upload == null) {
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    final index = frame['index'];
    final envelope = frame['envelope'] is String
        ? frame['envelope'] as String
        : '';
    if (index is! int || index != upload.nextIndex || envelope.isEmpty) {
      await _discardUpload(requestId);
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    final pair = await keyStore.loadOrCreate();
    final bytes = await openTerminalPayload(
      envelope,
      privateKey: pair.privateKey,
    );
    if (bytes == null) {
      await _discardUpload(requestId);
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    if (upload.receivedBytes + bytes.length > upload.sizeBytes ||
        bytes.length > dataUploadChunkBytes) {
      await _discardUpload(requestId);
      return const <String, Object?>{'ok': false, 'code': 'too_large'};
    }
    upload.sink.add(bytes);
    upload.receivedBytes += bytes.length;
    upload.nextIndex++;
    return const <String, Object?>{'ok': true};
  }

  Future<Map<String, Object?>> _handleUploadFinish(
    Map<String, dynamic> frame,
  ) async {
    _pruneUploads();
    final requestId = '${frame['requestId'] ?? ''}'.trim();
    final upload = _uploads[requestId];
    if (upload == null) {
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    if (upload.nextIndex != upload.chunkCount ||
        upload.receivedBytes != upload.sizeBytes) {
      await _discardUpload(requestId);
      return const <String, Object?>{'ok': false, 'code': 'invalid_arguments'};
    }
    await upload.sink.flush();
    await upload.sink.close();
    _uploads.remove(requestId);
    final result = await service.importUploadedFile(
      tempFile: upload.tempFile,
      fileName: upload.fileName,
      requesterTerminalId: '${frame['requesterTerminalId'] ?? ''}',
      requesterName: '${frame['requesterName'] ?? ''}',
      requestId: requestId,
    );
    await _cleanupDir(upload.tempDir);
    return result.toJson();
  }

  String _localCapabilityId(String canonicalId) => switch (canonicalId) {
    'data.vault.entry.create' => kVaultEntryCreateCapability,
    'data.library.import' => kLibraryImportCapability,
    _ => canonicalId,
  };

  void _pruneUploads() {
    final now = _now;
    final expired = <String>[];
    for (final entry in _uploads.entries) {
      if (!entry.value.expiresAt.isAfter(now)) {
        expired.add(entry.key);
      }
    }
    for (final id in expired) {
      unawaited(_discardUpload(id));
    }
  }

  Future<void> _discardUpload(String requestId) async {
    final upload = _uploads.remove(requestId);
    if (upload == null) {
      return;
    }
    try {
      await upload.sink.close();
    } catch (_) {}
    await _cleanupDir(upload.tempDir);
  }

  Future<void> _cleanupDir(Directory dir) async {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

class _PendingUpload {
  _PendingUpload({
    required this.tempDir,
    required this.tempFile,
    required this.sink,
    required this.fileName,
    required this.sizeBytes,
    required this.chunkCount,
    required this.receivedBytes,
    required this.nextIndex,
    required this.expiresAt,
  });

  final Directory tempDir;
  final File tempFile;
  final IOSink sink;
  final String fileName;
  final int sizeBytes;
  final int chunkCount;
  int receivedBytes;
  int nextIndex;
  final DateTime expiresAt;
}

/// 把未捕捉的异步异常吞掉，避免 `_discardUpload` 在清理路径中断流程。
void unawaited(Future<void> future) {
  future.catchError((_) {});
}

/// 供测试读取的 json 信封构造帮助。
String encodeUploadMeta({
  required String fileName,
  required int sizeBytes,
  required int chunkCount,
}) => jsonEncode(<String, Object?>{
  'fileName': fileName,
  'sizeBytes': sizeBytes,
  'chunkCount': chunkCount,
});
