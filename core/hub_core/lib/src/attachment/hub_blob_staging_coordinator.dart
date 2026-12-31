import 'dart:async';

import '../link/hub_link_manager.dart';
import '../link/hub_link_session.dart';
import 'hub_attachment_store.dart';
import 'hub_blob_staging.dart';
import 'hub_blob_staging_frames.dart';

/// Hub 侧发送一帧暂存通知/应答（经 HubLink 会话加密，密钥不经云端）。
typedef HubBlobStagingSender = Future<bool> Function(
  String peerId,
  HubLinkTransport transport,
  Map<String, dynamic> frame,
);

/// 一次暂存协调的结果（daemon 诊断/事件与测试用）。
class HubBlobStagingResult {
  const HubBlobStagingResult({
    required this.ok,
    required this.reqId,
    required this.direction,
    required this.state,
    this.attachmentId = '',
    this.error = '',
    this.message = '',
    this.attachment,
  });

  final bool ok;
  final String reqId;
  final String direction;
  final String state;
  final String attachmentId;
  final String error;
  final String message;
  final HubAttachment? attachment;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ok': ok,
    'reqId': reqId,
    'direction': direction,
    'state': state,
    if (attachmentId.isNotEmpty) 'attachmentId': attachmentId,
    if (error.isNotEmpty) 'error': error,
    if (message.isNotEmpty) 'message': message,
    if (attachment != null) 'attachment': attachment!.toJson(),
  };
}

/// Hub 侧 R2 临时暂存协调器。
///
/// - `blob_stage_request(download)`：Hub 把附件加密暂存到 R2，经 HubLink 把
///   ticket + 端侧密钥发给 peer；peer 取回后回 `blob_stage_ack`。
/// - `blob_stage_request(upload)`：Hub 签发 put ticket 并把 ticket + 密钥发给
///   peer；peer 上传密文后 Hub 取回解密入本地附件仓。
/// - 只在非 LAN（relay）且大小达到阈值时走暂存；LAN / 小文件回 ack
///   `skipped`，由 peer 继续走既有 `blob_get_*` 分块。
/// - 失败/过期/超限明确回 ack，失败时尽力 abort ticket 清理暂存对象。
class HubBlobStagingCoordinator {
  HubBlobStagingCoordinator({
    required this.store,
    required this.send,
    required this.client,
    this.hubId = '',
    this.thresholdBytes = kHubBlobStagingDefaultThresholdBytes,
    this.maxBytes = kHubBlobStagingDefaultMaxBytes,
    this.ttlSeconds,
    DateTime Function()? clock,
    this.onResult,
  }) : _clock = clock ?? DateTime.now;

  final HubAttachmentStore store;
  final HubBlobStagingSender send;
  final HubBlobStagingClient client;
  final String hubId;
  final int thresholdBytes;
  final int maxBytes;
  final int? ttlSeconds;
  final DateTime Function() _clock;
  final void Function(HubBlobStagingResult result)? onResult;

  final Map<String, _PendingDownloadOffer> _pendingDownloadOffers =
      <String, _PendingDownloadOffer>{};
  final Map<String, _PendingUploadTicket> _pendingUploadTickets =
      <String, _PendingUploadTicket>{};

  int _seq = 0;

  /// 生成稳定的请求 id（Hub 主动发起时用）。
  String newReqId() => 'stg_${_clock().microsecondsSinceEpoch}_${_seq++}';

  bool get hasPending =>
      _pendingDownloadOffers.isNotEmpty || _pendingUploadTickets.isNotEmpty;

  int get pendingCount =>
      _pendingDownloadOffers.length + _pendingUploadTickets.length;

  /// 处理入站暂存帧；返回 true 表示属于暂存协议并已消费。
  Future<bool> handleFrame(HubLinkFrame linkFrame) async {
    final frame = linkFrame.frame;
    final type = frame['type'];
    if (type == HubBlobStagingFrameType.request) {
      await _handleRequest(linkFrame);
      return true;
    }
    if (type == HubBlobStagingFrameType.ack) {
      await _handleAck(linkFrame);
      return true;
    }
    return false;
  }

  /// Hub 主动把本地附件暂存给 peer（供任务附件派发 / 测试直接编排）。
  Future<HubBlobStagingResult> pushDownloadToPeer({
    required String peerId,
    required HubLinkTransport transport,
    required String attachmentId,
    String? reqId,
  }) {
    final id = (reqId ?? newReqId()).trim();
    return _stageDownload(
      peerId: peerId,
      transport: transport,
      reqId: id,
      hubId: hubId,
      attachmentId: attachmentId,
    );
  }

  /// Hub 向 peer 申请一个附件上传（反向：执行端产物/附件 → Hub）。
  Future<HubBlobStagingResult> requestUploadFromPeer({
    required String peerId,
    required HubLinkTransport transport,
    required String attachmentId,
    required String sha256,
    required int size,
    String name = '',
    String mime = '',
    String? reqId,
  }) async {
    final id = (reqId ?? newReqId()).trim();
    return _issueUploadTicket(
      peerId: peerId,
      transport: transport,
      reqId: id,
      hubId: hubId.isEmpty ? 'hub' : hubId,
      attachmentId: attachmentId,
      sha256: sha256,
      size: size,
      name: name,
      mime: mime,
    );
  }

  Future<void> _handleRequest(HubLinkFrame linkFrame) async {
    final frame = linkFrame.frame;
    final reqId = HubBlobStagingFrames.text(frame['reqId']);
    final direction = HubBlobStagingFrames.text(frame['direction']);
    final frameHubId = HubBlobStagingFrames.text(frame['hubId']);
    final effectiveHubId = frameHubId.isNotEmpty ? frameHubId : hubId;
    if (reqId.isEmpty || direction.isEmpty) {
      await _replyAck(
        linkFrame,
        HubBlobStagingFrames.ack(
          reqId: reqId.isEmpty ? newReqId() : reqId,
          direction: direction.isEmpty ? 'get' : direction,
          ok: false,
          state: HubBlobStagingState.failed,
          error: 'invalid_args',
          message: '暂存请求缺少 reqId 或 direction',
        ),
      );
      return;
    }
    if (direction == HubBlobStagingRequestDirection.download) {
      final result = await _stageDownload(
        peerId: linkFrame.peerId,
        transport: linkFrame.transport,
        reqId: reqId,
        hubId: effectiveHubId,
        attachmentId: HubBlobStagingFrames.text(frame['attachmentId']),
        sha256: HubBlobStagingFrames.text(frame['sha256']),
      );
      if (!result.ok && result.state != HubBlobStagingState.offered) {
        // 请求阶段失败（找不到附件 / 禁用 / 超限 / 跳过）立即回 ack。
        await _replyAck(
          linkFrame,
          HubBlobStagingFrames.ack(
            reqId: reqId,
            direction: 'get',
            ok: false,
            state: result.state,
            attachmentId: result.attachmentId,
            error: result.error,
            message: result.message,
          ),
        );
      }
      return;
    }
    if (direction == HubBlobStagingRequestDirection.upload) {
      final result = await _issueUploadTicket(
        peerId: linkFrame.peerId,
        transport: linkFrame.transport,
        reqId: reqId,
        hubId: effectiveHubId,
        attachmentId: HubBlobStagingFrames.text(frame['attachmentId']),
        sha256: HubBlobStagingFrames.text(frame['sha256']),
        size: HubBlobStagingFrames.intValue(frame['size']),
        name: HubBlobStagingFrames.text(frame['name']),
        mime: HubBlobStagingFrames.text(frame['mime']),
      );
      if (!result.ok && result.state != HubBlobStagingState.offered) {
        await _replyAck(
          linkFrame,
          HubBlobStagingFrames.ack(
            reqId: reqId,
            direction: 'put',
            ok: false,
            state: result.state,
            attachmentId: result.attachmentId,
            error: result.error,
            message: result.message,
          ),
        );
      }
      return;
    }
    await _replyAck(
      linkFrame,
      HubBlobStagingFrames.ack(
        reqId: reqId,
        direction: 'get',
        ok: false,
        state: HubBlobStagingState.failed,
        error: 'invalid_args',
        message: '未知暂存方向：$direction',
      ),
    );
  }

  Future<HubBlobStagingResult> _stageDownload({
    required String peerId,
    required HubLinkTransport transport,
    required String reqId,
    required String hubId,
    required String attachmentId,
    String sha256 = '',
  }) async {
    if (transport == HubLinkTransport.lan) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'get',
          state: HubBlobStagingState.skipped,
          attachmentId: attachmentId,
          error: 'use_link_blob',
          message: 'LAN 链路继续使用 blob_get 分块',
        ),
      );
    }
    final effectiveHubId = hubId.trim().isEmpty ? this.hubId : hubId.trim();
    if (effectiveHubId.isEmpty) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'get',
          state: HubBlobStagingState.failed,
          attachmentId: attachmentId,
          error: 'invalid_args',
          message: '缺少 hubId',
        ),
      );
    }
    HubAttachment? attachment;
    if (attachmentId.trim().isNotEmpty) {
      attachment = store.getById(attachmentId.trim());
    }
    if (attachment == null && sha256.trim().isNotEmpty) {
      attachment = store.findBySha(sha256.trim());
    }
    if (attachment == null) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'get',
          state: HubBlobStagingState.failed,
          attachmentId: attachmentId,
          error: 'not_found',
          message: '附件不存在：$attachmentId',
        ),
      );
    }
    if (attachment.size > maxBytes) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'get',
          state: HubBlobStagingState.tooLarge,
          attachmentId: attachment.id,
          error: 'blob_too_large',
          message: '附件超过暂存上限 $maxBytes 字节',
        ),
      );
    }
    if (attachment.size < thresholdBytes) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'get',
          state: HubBlobStagingState.skipped,
          attachmentId: attachment.id,
          error: 'below_threshold',
          message: '附件未达到 R2 暂存阈值 $thresholdBytes 字节',
        ),
      );
    }
    final HubBlobStagingOffer offer;
    try {
      offer = await client.stageAttachmentDownloadFromStore(
        store: store,
        attachmentId: attachment.id,
        hubId: effectiveHubId,
        ttlSeconds: ttlSeconds,
      );
    } on HubBlobStagingException catch (error) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'get',
          state: HubBlobStagingFrames.stateForError(error.code),
          attachmentId: attachment.id,
          error: error.code,
          message: error.message,
        ),
      );
    }
    final frame = HubBlobStagingFrames.offer(
      reqId: reqId,
      hubId: effectiveHubId,
      ticket: offer.ticket,
      key: offer.key,
      stagingEndpoint: client.baseUri.toString(),
      name: attachment.name,
      mime: attachment.mime,
    );
    _pendingDownloadOffers[reqId] = _PendingDownloadOffer(
      ticket: offer.ticket,
      peerId: peerId,
      transport: transport,
      attachmentId: attachment.id,
    );
    final sent = await _sendSafe(peerId, transport, frame);
    if (!sent) {
      _pendingDownloadOffers.remove(reqId);
      await _abortQuietly(offer.ticket.ticket);
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'get',
          state: HubBlobStagingState.failed,
          attachmentId: attachment.id,
          error: 'link_unavailable',
          message: '暂存通知发送失败',
        ),
      );
    }
    return _finish(
      HubBlobStagingResult(
        ok: true,
        reqId: reqId,
        direction: 'get',
        state: HubBlobStagingState.offered,
        attachmentId: attachment.id,
        attachment: attachment,
      ),
    );
  }

  Future<HubBlobStagingResult> _issueUploadTicket({
    required String peerId,
    required HubLinkTransport transport,
    required String reqId,
    required String hubId,
    required String attachmentId,
    required String sha256,
    required int size,
    String name = '',
    String mime = '',
  }) async {
    if (transport == HubLinkTransport.lan) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'put',
          state: HubBlobStagingState.skipped,
          attachmentId: attachmentId,
          error: 'use_link_blob',
          message: 'LAN 链路继续使用 blob_put 分块',
        ),
      );
    }
    if (hubId.trim().isEmpty) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'put',
          state: HubBlobStagingState.failed,
          attachmentId: attachmentId,
          error: 'invalid_args',
          message: '缺少 hubId',
        ),
      );
    }
    final digest = sha256.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'put',
          state: HubBlobStagingState.failed,
          attachmentId: attachmentId,
          error: 'invalid_args',
          message: 'sha256 必须是 64 位小写 hex',
        ),
      );
    }
    if (size < 0 || size > maxBytes) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'put',
          state: HubBlobStagingState.tooLarge,
          attachmentId: attachmentId,
          error: 'blob_too_large',
          message: '附件大小 $size 超出暂存上限 $maxBytes 字节',
        ),
      );
    }
    if (size < thresholdBytes) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'put',
          state: HubBlobStagingState.skipped,
          attachmentId: attachmentId,
          error: 'below_threshold',
          message: '附件未达到 R2 暂存阈值 $thresholdBytes 字节',
        ),
      );
    }
    final key = HubBlobStagingCrypto.generateKey();
    final cipherSize = HubBlobStagingCrypto.cipherSizeFor(size);
    final HubBlobStagingTicket ticket;
    try {
      ticket = await client.issuePutTicket(
        hubId: hubId.trim(),
        attachmentId: attachmentId.trim().isEmpty
            ? 'att_upload'
            : attachmentId.trim(),
        sha256: digest,
        size: size,
        cipherSize: cipherSize,
        ttlSeconds: ttlSeconds,
      );
    } on HubBlobStagingException catch (error) {
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'put',
          state: HubBlobStagingFrames.stateForError(error.code),
          attachmentId: attachmentId,
          error: error.code,
          message: error.message,
        ),
      );
    }
    final frame = HubBlobStagingFrames.offer(
      reqId: reqId,
      hubId: hubId.trim(),
      ticket: ticket,
      key: key,
      stagingEndpoint: client.baseUri.toString(),
      name: name,
      mime: mime,
    );
    _pendingUploadTickets[reqId] = _PendingUploadTicket(
      ticket: ticket,
      key: key,
      peerId: peerId,
      transport: transport,
      attachmentId: attachmentId,
      name: name,
      mime: mime,
    );
    final sent = await _sendSafe(peerId, transport, frame);
    if (!sent) {
      _pendingUploadTickets.remove(reqId);
      await _abortQuietly(ticket.ticket);
      return _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'put',
          state: HubBlobStagingState.failed,
          attachmentId: attachmentId,
          error: 'link_unavailable',
          message: '上传 ticket 发送失败',
        ),
      );
    }
    return _finish(
      HubBlobStagingResult(
        ok: true,
        reqId: reqId,
        direction: 'put',
        state: HubBlobStagingState.offered,
        attachmentId: attachmentId,
      ),
    );
  }

  Future<void> _handleAck(HubLinkFrame linkFrame) async {
    final frame = linkFrame.frame;
    final reqId = HubBlobStagingFrames.text(frame['reqId']);
    final direction = HubBlobStagingFrames.text(frame['direction']);
    if (reqId.isEmpty) {
      return;
    }
    if (direction == 'get') {
      final pending = _pendingDownloadOffers.remove(reqId);
      if (pending == null) {
        return;
      }
      final ok = frame['ok'] == true;
      final state = HubBlobStagingFrames.text(frame['state']);
      String error = HubBlobStagingFrames.text(frame['error']);
      String message = HubBlobStagingFrames.text(frame['message']);
      if (!ok) {
        await _abortQuietly(pending.ticket.ticket);
        if (state.isEmpty) {
          error = error.isEmpty ? 'peer_failed' : error;
          message = message.isEmpty ? '对端暂存下载失败' : message;
        }
      }
      _finish(
        HubBlobStagingResult(
          ok: ok && state == HubBlobStagingState.stored,
          reqId: reqId,
          direction: 'get',
          state: state.isEmpty
              ? (ok ? HubBlobStagingState.stored : HubBlobStagingState.failed)
              : state,
          attachmentId: HubBlobStagingFrames.text(frame['attachmentId']).isEmpty
              ? pending.attachmentId
              : HubBlobStagingFrames.text(frame['attachmentId']),
          error: error,
          message: message,
        ),
      );
      return;
    }
    if (direction == 'put') {
      final pending = _pendingUploadTickets[reqId];
      if (pending == null) {
        return;
      }
      final state = HubBlobStagingFrames.text(frame['state']);
      final ok = frame['ok'] == true;
      if (ok && state == HubBlobStagingState.uploaded) {
        try {
          final attachment = await client.fetchStagedUploadToStore(
            store: store,
            ticket: pending.ticket,
            key: pending.key,
            mime: pending.mime,
            name: pending.name,
            source: 'staging:r2',
          );
          _pendingUploadTickets.remove(reqId);
          await _replyAck(
            linkFrame,
            HubBlobStagingFrames.ack(
              reqId: reqId,
              direction: 'put',
              ok: true,
              state: HubBlobStagingState.received,
              attachmentId: attachment.id,
              attachment: attachment.toJson(),
            ),
          );
          _finish(
            HubBlobStagingResult(
              ok: true,
              reqId: reqId,
              direction: 'put',
              state: HubBlobStagingState.received,
              attachmentId: attachment.id,
              attachment: attachment,
            ),
          );
        } on HubBlobStagingException catch (error) {
          _pendingUploadTickets.remove(reqId);
          await _abortQuietly(pending.ticket.ticket);
          final failedState = HubBlobStagingFrames.stateForError(error.code);
          await _replyAck(
            linkFrame,
            HubBlobStagingFrames.ack(
              reqId: reqId,
              direction: 'put',
              ok: false,
              state: failedState,
              attachmentId: pending.attachmentId,
              error: error.code,
              message: error.message,
            ),
          );
          _finish(
            HubBlobStagingResult(
              ok: false,
              reqId: reqId,
              direction: 'put',
              state: failedState,
              attachmentId: pending.attachmentId,
              error: error.code,
              message: error.message,
            ),
          );
        }
        return;
      }
      // Peer 上传失败主动 ack：清理 ticket 并回最终状态。
      _pendingUploadTickets.remove(reqId);
      await _abortQuietly(pending.ticket.ticket);
      final error = HubBlobStagingFrames.text(frame['error']);
      final message = HubBlobStagingFrames.text(frame['message']);
      await _replyAck(
        linkFrame,
        HubBlobStagingFrames.ack(
          reqId: reqId,
          direction: 'put',
          ok: false,
          state: state.isEmpty ? HubBlobStagingState.failed : state,
          attachmentId: pending.attachmentId,
          error: error.isEmpty ? 'peer_failed' : error,
          message: message.isEmpty ? '对端上传失败' : message,
        ),
      );
      _finish(
        HubBlobStagingResult(
          ok: false,
          reqId: reqId,
          direction: 'put',
          state: state.isEmpty ? HubBlobStagingState.failed : state,
          attachmentId: pending.attachmentId,
          error: error.isEmpty ? 'peer_failed' : error,
          message: message.isEmpty ? '对端上传失败' : message,
        ),
      );
    }
  }

  HubBlobStagingResult _finish(HubBlobStagingResult result) {
    try {
      onResult?.call(result);
    } on Object {
      // 诊断回调异常不影响主流程。
    }
    return result;
  }

  Future<bool> _sendSafe(
    String peerId,
    HubLinkTransport transport,
    Map<String, dynamic> frame,
  ) async {
    try {
      return await send(peerId, transport, frame);
    } on Object {
      return false;
    }
  }

  Future<void> _replyAck(
    HubLinkFrame linkFrame,
    Map<String, dynamic> frame,
  ) async {
    await _sendSafe(linkFrame.peerId, linkFrame.transport, frame);
  }

  Future<void> _abortQuietly(String ticket) async {
    try {
      await client.abortTicket(ticket);
    } on Object {
      // 清理尽力而为，TTL 兜底。
    }
  }
}

class _PendingDownloadOffer {
  const _PendingDownloadOffer({
    required this.ticket,
    required this.peerId,
    required this.transport,
    required this.attachmentId,
  });

  final HubBlobStagingTicket ticket;
  final String peerId;
  final HubLinkTransport transport;
  final String attachmentId;
}

class _PendingUploadTicket {
  const _PendingUploadTicket({
    required this.ticket,
    required this.key,
    required this.peerId,
    required this.transport,
    required this.attachmentId,
    required this.name,
    required this.mime,
  });

  final HubBlobStagingTicket ticket;
  final List<int> key;
  final String peerId;
  final HubLinkTransport transport;
  final String attachmentId;
  final String name;
  final String mime;
}
