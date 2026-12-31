import 'dart:async';

import 'package:crypto/crypto.dart' as crypto;

import 'hub_attachment_store.dart';
import 'hub_blob_staging.dart';
import 'hub_blob_staging_frames.dart';

typedef HubBlobStagingPeerSender = Future<bool> Function(
  Map<String, dynamic> frame,
);
typedef HubBlobStagingClientFactory = HubBlobStagingClient Function(
  Uri baseUri,
);

/// Peer 侧一次暂存操作结果。
class HubBlobStagingPeerResult {
  const HubBlobStagingPeerResult({
    required this.ok,
    required this.state,
    this.error = '',
    this.message = '',
    this.attachment,
    this.attachmentId = '',
    this.sha256 = '',
    this.size = 0,
  });

  final bool ok;
  final String state;
  final String error;
  final String message;
  final HubAttachment? attachment;
  final String attachmentId;
  final String sha256;
  final int size;

  /// Hub 未启用暂存，或当前链路/大小不适用：调用方应回退链路分块。
  bool get fallbackToLink =>
      !ok &&
      (state == HubBlobStagingState.disabled ||
          state == HubBlobStagingState.skipped);
}

/// Peer（worker / 分身）侧 R2 暂存处理器：
///
/// - 收到 Hub 的 `blob_stage_offer(get)`：凭 ticket 从云端取密文，
///   用 HubLink 帧里带来的端侧密钥解密，校验 sha256/大小后写入本地附件仓，
///   并回 `blob_stage_ack`。
/// - 收到 `blob_stage_offer(put)`：把先前登记的明文端侧加密后上传到 put ticket，
///   回 ack；Hub 取回并落仓后再回最终 ack（received/failed）。
/// - 本地过期/超限/解密失败都映射为明确状态并回传，不静默吞错。
class HubBlobStagingPeerHandler {
  HubBlobStagingPeerHandler({
    required this.store,
    required this.send,
    HubBlobStagingClientFactory? clientFactory,
    this.maxBytes = kHubBlobStagingDefaultMaxBytes,
    this.requestTimeout = const Duration(minutes: 5),
    DateTime Function()? clock,
  }) : _clientFactory = clientFactory,
       _clock = clock ?? DateTime.now;

  final HubAttachmentStore store;
  final HubBlobStagingPeerSender send;
  final HubBlobStagingClientFactory? _clientFactory;
  final int maxBytes;
  final Duration requestTimeout;
  final DateTime Function() _clock;

  final Map<String, HubAttachment> _byServerAttachmentId =
      <String, HubAttachment>{};
  final Map<String, HubAttachment> _bySha256 = <String, HubAttachment>{};
  final Map<String, Completer<HubBlobStagingPeerResult>> _pendingRequests =
      <String, Completer<HubBlobStagingPeerResult>>{};
  final Map<String, _OutgoingUpload> _pendingUploads =
      <String, _OutgoingUpload>{};
  int _seq = 0;

  HubAttachment? attachmentFor(String serverAttachmentId) =>
      _byServerAttachmentId[serverAttachmentId.trim()];

  HubAttachment? attachmentForSha(String sha256) =>
      _bySha256[sha256.trim().toLowerCase()];

  /// 处理入站暂存帧；返回 true 表示属于暂存协议并已消费。
  Future<bool> handleFrame(Map<String, dynamic> frame) async {
    final type = frame['type'];
    if (type == HubBlobStagingFrameType.offer) {
      await _handleOffer(frame);
      return true;
    }
    if (type == HubBlobStagingFrameType.ack) {
      _handleAck(frame);
      return true;
    }
    return false;
  }

  /// 向 Hub 请求下载附件（跨网大文件时由 Hub 暂存到 R2）。
  Future<HubBlobStagingPeerResult> requestDownload({
    required String hubId,
    required String attachmentId,
    String sha256 = '',
    int size = 0,
    String? reqId,
  }) {
    final id = (reqId ?? _newReqId()).trim();
    final completer = Completer<HubBlobStagingPeerResult>();
    _pendingRequests[id] = completer;
    final frame = HubBlobStagingFrames.request(
      reqId: id,
      hubId: hubId,
      direction: HubBlobStagingRequestDirection.download,
      attachmentId: attachmentId,
      sha256: sha256,
      size: size,
    );
    unawaited(_sendAndAwait(frame, id, completer));
    return completer.future.timeout(
      requestTimeout,
      onTimeout: () {
        _pendingRequests.remove(id);
        return const HubBlobStagingPeerResult(
          ok: false,
          state: HubBlobStagingState.failed,
          error: 'timeout',
          message: '等待 Hub 暂存通知超时',
        );
      },
    );
  }

  /// 把本地明文经 R2 put ticket 上传到 Hub（反向：产物/附件 → Hub）。
  Future<HubBlobStagingPeerResult> uploadToHub({
    required String hubId,
    required List<int> plaintext,
    String name = '',
    String mime = '',
    String attachmentId = '',
    String? reqId,
  }) async {
    if (plaintext.length > maxBytes) {
      return const HubBlobStagingPeerResult(
        ok: false,
        state: HubBlobStagingState.tooLarge,
        error: 'blob_too_large',
        message: '附件超过暂存上限',
      );
    }
    final digest = _sha256Hex(plaintext);
    final id = (reqId ?? _newReqId()).trim();
    final completer = Completer<HubBlobStagingPeerResult>();
    _pendingRequests[id] = completer;
    _pendingUploads[id] = _OutgoingUpload(
      plaintext: plaintext,
      name: name,
      mime: mime,
      attachmentId: attachmentId,
      sha256: digest,
      size: plaintext.length,
    );
    final frame = HubBlobStagingFrames.request(
      reqId: id,
      hubId: hubId,
      direction: HubBlobStagingRequestDirection.upload,
      attachmentId: attachmentId,
      sha256: digest,
      size: plaintext.length,
      name: name,
      mime: mime,
    );
    unawaited(_sendAndAwait(frame, id, completer));
    return completer.future.timeout(
      requestTimeout,
      onTimeout: () {
        _pendingRequests.remove(id);
        _pendingUploads.remove(id);
        return const HubBlobStagingPeerResult(
          ok: false,
          state: HubBlobStagingState.failed,
          error: 'timeout',
          message: '等待 Hub 上传 ticket 超时',
        );
      },
    );
  }

  Future<void> _sendAndAwait(
    Map<String, dynamic> frame,
    String reqId,
    Completer<HubBlobStagingPeerResult> completer,
  ) async {
    bool sent;
    try {
      sent = await send(frame);
    } on Object {
      sent = false;
    }
    if (!sent && !completer.isCompleted) {
      _pendingRequests.remove(reqId);
      _pendingUploads.remove(reqId);
      completer.complete(
        const HubBlobStagingPeerResult(
          ok: false,
          state: HubBlobStagingState.failed,
          error: 'link_unavailable',
          message: '暂存请求发送失败',
        ),
      );
    }
  }

  Future<void> _handleOffer(Map<String, dynamic> frame) async {
    final reqId = HubBlobStagingFrames.text(frame['reqId']);
    final direction = HubBlobStagingFrames.text(frame['direction']);
    final attachmentId = HubBlobStagingFrames.text(frame['attachmentId']);
    final sha256 = HubBlobStagingFrames.text(frame['sha256']).toLowerCase();
    final size = HubBlobStagingFrames.intValue(frame['size']);
    final name = HubBlobStagingFrames.text(frame['name']);
    final mime = HubBlobStagingFrames.text(frame['mime']);
    try {
      final key = HubBlobStagingFrames.decodeKey(frame['key']);
      final rawTicket = frame['ticket'];
      if (rawTicket is! Map) {
        throw const HubBlobStagingException('invalid_args', 'offer 缺少 ticket');
      }
      final ticket = HubBlobStagingTicket.fromJson(
        Map<String, dynamic>.from(rawTicket),
      );
      if (ticket.direction != direction) {
        throw const HubBlobStagingException(
          'binding_mismatch',
          'offer 方向与 ticket 不一致',
        );
      }
      final baseUri = _resolveBaseUri(frame, ticket);
      if (baseUri == null) {
        throw const HubBlobStagingException(
          'invalid_args',
          'offer 缺少可用的云端暂存地址',
        );
      }
      if (direction == 'get') {
        await _handleDownloadOffer(
          reqId: reqId,
          attachmentId: attachmentId,
          ticket: ticket,
          key: key,
          baseUri: baseUri,
          name: name,
          mime: mime,
          declaredSha256: sha256,
          declaredSize: size,
        );
        return;
      }
      if (direction == 'put') {
        await _handleUploadOffer(
          reqId: reqId,
          attachmentId: attachmentId,
          ticket: ticket,
          key: key,
          baseUri: baseUri,
        );
        return;
      }
      throw HubBlobStagingException('invalid_args', '未知 ticket 方向：$direction');
    } on HubBlobStagingException catch (error) {
      final state = HubBlobStagingFrames.stateForError(error.code);
      await _sendAck(
        reqId: reqId,
        direction: direction.isEmpty ? 'get' : direction,
        ok: false,
        state: state,
        attachmentId: attachmentId,
        error: error.code,
        message: error.message,
      );
      _complete(
        reqId,
        HubBlobStagingPeerResult(
          ok: false,
          state: state,
          error: error.code,
          message: error.message,
          attachmentId: attachmentId,
          sha256: sha256,
          size: size,
        ),
      );
    } on Object catch (error) {
      await _sendAck(
        reqId: reqId,
        direction: direction.isEmpty ? 'get' : direction,
        ok: false,
        state: HubBlobStagingState.failed,
        attachmentId: attachmentId,
        error: 'failed',
        message: '$error',
      );
      _complete(
        reqId,
        HubBlobStagingPeerResult(
          ok: false,
          state: HubBlobStagingState.failed,
          error: 'failed',
          message: '$error',
          attachmentId: attachmentId,
          sha256: sha256,
          size: size,
        ),
      );
    }
  }

  Future<void> _handleDownloadOffer({
    required String reqId,
    required String attachmentId,
    required HubBlobStagingTicket ticket,
    required List<int> key,
    required Uri baseUri,
    required String name,
    required String mime,
    required String declaredSha256,
    required int declaredSize,
  }) async {
    if (ticket.size > maxBytes) {
      throw const HubBlobStagingException('blob_too_large', '暂存附件超过本地大小上限');
    }
    if (declaredSize > 0 && declaredSize != ticket.size) {
      throw const HubBlobStagingException(
        'size_mismatch',
        'offer 声明大小与 ticket 不一致',
      );
    }
    if (declaredSha256.isNotEmpty &&
        declaredSha256.toLowerCase() != ticket.sha256) {
      throw const HubBlobStagingException(
        'binding_mismatch',
        'offer 声明摘要与 ticket 不一致',
      );
    }
    final client = _createClient(baseUri);
    try {
      final plaintext = await client.downloadAndDecrypt(
        ticket: ticket,
        key: key,
      );
      final attachment = await store.putBytes(
        plaintext,
        mime: mime,
        name: name.isEmpty ? ticket.attachmentId : name,
        source: 'staging:r2:peer',
      );
      if (attachment.sha256 != ticket.sha256 ||
          attachment.size != ticket.size) {
        throw const HubBlobStagingException(
          'blob_digest_mismatch',
          '解密落盘后的摘要/大小与 ticket 不一致',
        );
      }
      _remember(attachmentId, attachment);
      await _sendAck(
        reqId: reqId,
        direction: 'get',
        ok: true,
        state: HubBlobStagingState.stored,
        attachmentId: attachmentId.isEmpty ? attachment.id : attachmentId,
        attachment: attachment.toJson(),
      );
      _complete(
        reqId,
        HubBlobStagingPeerResult(
          ok: true,
          state: HubBlobStagingState.stored,
          attachment: attachment,
          attachmentId: attachmentId.isEmpty ? attachment.id : attachmentId,
          sha256: attachment.sha256,
          size: attachment.size,
        ),
      );
    } finally {
      _disposeClient(client);
    }
  }

  Future<void> _handleUploadOffer({
    required String reqId,
    required String attachmentId,
    required HubBlobStagingTicket ticket,
    required List<int> key,
    required Uri baseUri,
  }) async {
    final upload = _pendingUploads[reqId];
    if (upload == null) {
      throw HubBlobStagingException('not_found', '没有待上传的本地内容（reqId=$reqId）');
    }
    if (upload.size > maxBytes) {
      throw const HubBlobStagingException('blob_too_large', '待上传附件超过大小上限');
    }
    if (upload.sha256 != ticket.sha256 || upload.size != ticket.size) {
      throw const HubBlobStagingException(
        'binding_mismatch',
        '待上传内容与 put ticket 不一致',
      );
    }
    final client = _createClient(baseUri);
    try {
      await client.uploadEncryptedToPutTicket(
        ticket: ticket,
        plaintext: upload.plaintext,
        key: key,
      );
      _pendingUploads.remove(reqId);
      await _sendAck(
        reqId: reqId,
        direction: 'put',
        ok: true,
        state: HubBlobStagingState.uploaded,
        attachmentId: attachmentId,
        attachment: <String, dynamic>{
          'sha256': upload.sha256,
          'size': upload.size,
          if (upload.name.isNotEmpty) 'name': upload.name,
          if (upload.mime.isNotEmpty) 'mime': upload.mime,
        },
      );
      // 等 Hub 取回并落本地仓后的最终 ack（received / failed）。
    } on HubBlobStagingException catch (error) {
      _pendingUploads.remove(reqId);
      await _sendAck(
        reqId: reqId,
        direction: 'put',
        ok: false,
        state: HubBlobStagingFrames.stateForError(error.code),
        attachmentId: attachmentId,
        error: error.code,
        message: error.message,
      );
      _complete(
        reqId,
        HubBlobStagingPeerResult(
          ok: false,
          state: HubBlobStagingFrames.stateForError(error.code),
          error: error.code,
          message: error.message,
          attachmentId: attachmentId,
          sha256: upload.sha256,
          size: upload.size,
        ),
      );
    } finally {
      _disposeClient(client);
    }
  }

  void _handleAck(Map<String, dynamic> frame) {
    final reqId = HubBlobStagingFrames.text(frame['reqId']);
    if (reqId.isEmpty) {
      return;
    }
    final completer = _pendingRequests[reqId];
    if (completer == null || completer.isCompleted) {
      return;
    }
    final direction = HubBlobStagingFrames.text(frame['direction']);
    final ok = frame['ok'] == true;
    final state = HubBlobStagingFrames.text(frame['state']);
    // Put 流程中保证 offer 已脱手；若 Hub 回的是失败态则清掉悬挂上传源。
    if (direction == 'put' && !ok) {
      _pendingUploads.remove(reqId);
    }
    HubAttachment? attachment;
    final rawAttachment = frame['attachment'];
    if (rawAttachment is Map) {
      attachment = _attachmentFromJson(
        Map<String, dynamic>.from(rawAttachment),
      );
    }
    _pendingRequests.remove(reqId);
    completer.complete(
      HubBlobStagingPeerResult(
        ok: ok,
        state: state.isEmpty
            ? (ok ? HubBlobStagingState.received : HubBlobStagingState.failed)
            : state,
        error: HubBlobStagingFrames.text(frame['error']),
        message: HubBlobStagingFrames.text(frame['message']),
        attachment: attachment,
        attachmentId: HubBlobStagingFrames.text(frame['attachmentId']),
        sha256: attachment?.sha256 ?? '',
        size: attachment?.size ?? 0,
      ),
    );
  }

  Uri? _resolveBaseUri(
    Map<String, dynamic> frame,
    HubBlobStagingTicket ticket,
  ) {
    final endpoint = HubBlobStagingFrames.text(frame['stagingEndpoint']);
    if (endpoint.isNotEmpty) {
      final parsed = Uri.tryParse(endpoint);
      if (parsed != null && _isHttp(parsed)) {
        return parsed;
      }
    }
    final ticketUrl = ticket.url.trim();
    if (ticketUrl.isNotEmpty) {
      final parsed = Uri.tryParse(ticketUrl);
      if (parsed != null && _isHttp(parsed)) {
        // 绝对 ticket URL：取 origin 作为 client baseUri。
        return Uri(
          scheme: parsed.scheme,
          host: parsed.host,
          port: parsed.hasPort ? parsed.port : null,
        );
      }
    }
    return null;
  }

  bool _isHttp(Uri uri) => uri.scheme == 'http' || uri.scheme == 'https';

  HubBlobStagingClient _createClient(Uri baseUri) {
    final factory = _clientFactory;
    return factory != null
        ? factory(baseUri)
        : HubBlobStagingClient(baseUri: baseUri);
  }

  void _disposeClient(HubBlobStagingClient client) {
    // 只关闭自有默认客户端；工厂创建的客户端由调用方管理。
    if (_clientFactory == null) {
      client.dispose();
    }
  }

  Future<void> _sendAck({
    required String reqId,
    required String direction,
    required bool ok,
    required String state,
    String attachmentId = '',
    String error = '',
    String message = '',
    Map<String, dynamic>? attachment,
  }) async {
    final frame = HubBlobStagingFrames.ack(
      reqId: reqId,
      direction: direction,
      ok: ok,
      state: state,
      attachmentId: attachmentId,
      error: error,
      message: message,
      attachment: attachment,
    );
    try {
      await send(frame);
    } on Object {
      // ack 发送失败由调用方超时/重试兜底。
    }
  }

  void _complete(String reqId, HubBlobStagingPeerResult result) {
    if (reqId.isEmpty) {
      return;
    }
    final completer = _pendingRequests.remove(reqId);
    if (completer != null && !completer.isCompleted) {
      completer.complete(result);
    }
  }

  void _remember(String serverAttachmentId, HubAttachment attachment) {
    if (serverAttachmentId.trim().isNotEmpty) {
      _byServerAttachmentId[serverAttachmentId.trim()] = attachment;
    }
    _bySha256[attachment.sha256] = attachment;
  }

  String _newReqId() => 'stg_${_clock().microsecondsSinceEpoch}_${_seq++}';

  static String _sha256Hex(List<int> bytes) =>
      crypto.sha256.convert(bytes).toString();

  static HubAttachment? _attachmentFromJson(Map<String, dynamic> json) {
    final id = HubBlobStagingFrames.text(json['id']);
    final sha256 = HubBlobStagingFrames.text(json['sha256']).toLowerCase();
    if (id.isEmpty || sha256.isEmpty) {
      return null;
    }
    return HubAttachment(
      id: id,
      sha256: sha256,
      size: HubBlobStagingFrames.intValue(json['size']),
      mime: HubBlobStagingFrames.text(json['mime']),
      name: HubBlobStagingFrames.text(json['name']),
      localPath: HubBlobStagingFrames.text(json['localPath']),
      state: HubBlobStagingFrames.text(json['state']),
      source: HubBlobStagingFrames.text(json['source']),
      createdAtMs: HubBlobStagingFrames.intValue(json['createdAt']),
      lastUsedAtMs: json['lastUsedAt'] is num
          ? (json['lastUsedAt'] as num).toInt()
          : null,
    );
  }
}

class _OutgoingUpload {
  const _OutgoingUpload({
    required this.plaintext,
    required this.name,
    required this.mime,
    required this.attachmentId,
    required this.sha256,
    required this.size,
  });

  final List<int> plaintext;
  final String name;
  final String mime;
  final String attachmentId;
  final String sha256;
  final int size;
}
