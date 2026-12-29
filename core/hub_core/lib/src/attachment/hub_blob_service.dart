import 'dart:async';
import 'dart:convert';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import '../link/hub_link_manager.dart';
import '../link/hub_link_session.dart';
import 'hub_attachment_store.dart';

typedef HubBlobFrameSender = Future<bool> Function(
  String peerId,
  HubLinkTransport transport,
  Map<String, dynamic> frame,
);

/// HubLink 上的附件分块传输（`blob_put_*` / `blob_get_*` / `blob_abort`）。
///
/// - 收到 `blob_put_begin/chunk/end`：按块写入本地附件仓并回 `blob_put_ack`（带 attachmentId）；
/// - 收到 `blob_get_begin`：把本地内容寻址仓的分块流经当前 Link 发回（会话加密由链路层负责）；
/// - 任何错误回 `blob_put_ack(ok:false, error:code)` 或 `blob_abort`，不静默丢数据。
class HubBlobTransferService {
  HubBlobTransferService({
    required this.store,
    required this.send,
    this.chunkSize = kHubBlobChunkSize,
  }) {
    if (chunkSize <= 0 || chunkSize > kHubBlobMaxChunkBytes) {
      throw ArgumentError.value(chunkSize, 'chunkSize', '分块大小超出范围');
    }
  }

  final HubAttachmentStore store;
  final HubBlobFrameSender send;
  final int chunkSize;

  final Set<String> _activeGets = <String>{};

  /// 处理一条入站帧；返回 true 表示属于附件分块协议并已消费。
  Future<bool> handleFrame(HubLinkFrame linkFrame) async {
    final frame = linkFrame.frame;
    final type = frame['type'];
    switch (type) {
      case HubFrameType.blobPutBegin:
        await _handlePutBegin(linkFrame);
        return true;
      case HubFrameType.blobPutChunk:
        await _handlePutChunk(linkFrame);
        return true;
      case HubFrameType.blobPutEnd:
        await _handlePutEnd(linkFrame);
        return true;
      case HubFrameType.blobAbort:
        final blobId = frame['blobId'];
        if (blobId is String && blobId.isNotEmpty) {
          try {
            await store.abortUpload(blobId);
          } on HubAttachmentException {
            // 未知摘要忽略。
          }
        }
        return true;
      case HubFrameType.blobGetBegin:
        await _handleGetBegin(linkFrame);
        return true;
      case HubFrameType.blobGetAck:
        final blobId = frame['blobId'];
        if (blobId is String) {
          _activeGets.remove(blobId);
        }
        return true;
      case HubFrameType.blobPutAck:
        return true;
      default:
        return false;
    }
  }

  Future<void> _handlePutBegin(HubLinkFrame linkFrame) async {
    final frame = linkFrame.frame;
    final blobId = _text(frame['blobId']);
    final size = frame['size'];
    final chunk = frame['chunkSize'];
    try {
      if (blobId.isEmpty || size is! int) {
        throw const HubAttachmentException('bad_frame', 'blob_put_begin 字段缺失');
      }
      store.beginUpload(
        sha256: blobId,
        size: size,
        chunkSize: chunk is int ? chunk : chunkSize,
      );
    } on HubAttachmentException catch (error) {
      await _sendAck(
        linkFrame,
        HubProtocol.blobPutAck(
          blobId: _validDigestOr(blobId),
          ok: false,
          error: error.code,
        ),
      );
    }
  }

  Future<void> _handlePutChunk(HubLinkFrame linkFrame) async {
    final frame = linkFrame.frame;
    final blobId = _text(frame['blobId']);
    final index = frame['index'];
    final rawData = frame['data'];
    try {
      if (blobId.isEmpty ||
          index is! int ||
          rawData is! String ||
          rawData.isEmpty) {
        throw const HubAttachmentException('bad_frame', 'blob_put_chunk 字段缺失');
      }
      final List<int> data;
      try {
        data = base64Decode(rawData);
      } on FormatException {
        throw const HubAttachmentException('bad_frame', '分块数据不是合法 base64');
      }
      await store.putChunk(sha256: blobId, index: index, data: data);
    } on HubAttachmentException catch (error) {
      if (blobId.isNotEmpty) {
        try {
          await store.abortUpload(blobId);
        } on HubAttachmentException {
          // 摘要本身非法时无需清理。
        }
      }
      await _sendAck(
        linkFrame,
        HubProtocol.blobPutAck(
          blobId: _validDigestOr(blobId),
          ok: false,
          error: error.code,
        ),
      );
    }
  }

  Future<void> _handlePutEnd(HubLinkFrame linkFrame) async {
    final frame = linkFrame.frame;
    final blobId = _text(frame['blobId']);
    try {
      final attachment = await store.finishUpload(
        sha256: blobId,
        source: 'link:${linkFrame.peerId}',
      );
      await _sendAck(linkFrame, <String, dynamic>{
        ...HubProtocol.blobPutAck(blobId: blobId, ok: true),
        'attachmentId': attachment.id,
        'name': attachment.name,
        'mime': attachment.mime,
        'size': attachment.size,
      });
    } on HubAttachmentException catch (error) {
      await _sendAck(
        linkFrame,
        HubProtocol.blobPutAck(
          blobId: _validDigestOr(blobId),
          ok: false,
          error: error.code,
        ),
      );
    }
  }

  Future<void> _handleGetBegin(HubLinkFrame linkFrame) async {
    final frame = linkFrame.frame;
    final blobId = _text(frame['blobId']);
    if (blobId.isEmpty) {
      return;
    }
    if (_activeGets.contains(blobId)) {
      await _sendFrame(
        linkFrame,
        HubProtocol.blobAbort(blobId: blobId, reason: 'busy'),
      );
      return;
    }
    final HubAttachment? attachment;
    try {
      attachment = store.findBySha(blobId);
      if (attachment == null) {
        throw const HubAttachmentException('not_found', '附件不存在');
      }
      final file = store.fileOf(attachment);
      if (file == null) {
        throw const HubAttachmentException('not_found', '附件字节已丢失');
      }
    } on HubAttachmentException catch (error) {
      await _sendFrame(
        linkFrame,
        HubProtocol.blobAbort(blobId: blobId, reason: error.code),
      );
      return;
    }
    _activeGets.add(blobId);
    unawaited(_streamAttachment(linkFrame, attachment));
  }

  Future<void> _streamAttachment(
    HubLinkFrame linkFrame,
    HubAttachment attachment,
  ) async {
    final blobId = attachment.sha256;
    try {
      await for (final chunk in store.readChunks(
        attachment.id,
        chunkSize: chunkSize,
      )) {
        if (chunk.data.isEmpty) {
          continue;
        }
        final sent = await _sendFrame(
          linkFrame,
          HubProtocol.blobGetChunk(
            blobId: blobId,
            index: chunk.index,
            data: chunk.data,
            last: chunk.last,
          ),
        );
        if (!sent) {
          break;
        }
      }
    } on HubAttachmentException catch (error) {
      await _sendFrame(
        linkFrame,
        HubProtocol.blobAbort(blobId: blobId, reason: error.code),
      );
    } finally {
      _activeGets.remove(blobId);
    }
  }

  Future<void> _sendAck(
    HubLinkFrame linkFrame,
    Map<String, dynamic> frame,
  ) async {
    await _sendFrame(linkFrame, frame);
  }

  Future<bool> _sendFrame(
    HubLinkFrame linkFrame,
    Map<String, dynamic> frame,
  ) async {
    try {
      return await send(linkFrame.peerId, linkFrame.transport, frame);
    } on Object {
      return false;
    }
  }

  static String _text(Object? raw) => raw is String ? raw.trim() : '';

  static String _validDigestOr(String raw) {
    final value = raw.trim().toLowerCase();
    if (RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
      return value;
    }
    return '0' * 64;
  }
}
