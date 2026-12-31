import 'dart:convert';

import 'hub_blob_staging.dart';

/// HubLink 上 R2 临时加密投递的专用帧类型（走会话加密，云端中继不可见）。
///
/// 与既有 `blob_put_*` / `blob_get_*` 链路分块帧并存：
/// - LAN 或小文件继续走链路分块；
/// - 仅跨网（relay）且附件达到阈值时经 `blob_stage_request` / `blob_stage_offer`
///   协调 R2 暂存；端侧密钥只出现在这些 HubLink 加密帧里，绝不进入云端请求。
abstract final class HubBlobStagingFrameType {
  /// Peer → Hub：请求把 Hub 附件暂存到 R2（`download`）或申请上传 ticket（`upload`）。
  static const String request = 'blob_stage_request';

  /// Hub → Peer：携带一次性 ticket 与端侧密钥的暂存通知。
  static const String offer = 'blob_stage_offer';

  /// Peer ↔ Hub：阶段结果/错误（stored / uploaded / received / expired / too_large …）。
  static const String ack = 'blob_stage_ack';

  static const Set<String> all = <String>{request, offer, ack};
}

/// 暂存请求方向（`blob_stage_request.direction`）。
abstract final class HubBlobStagingRequestDirection {
  /// Hub → Peer 下载：Hub 落 R2 密文，Peer 取回解密入本地仓。
  static const String download = 'download';

  /// Peer → Hub 上传：Hub 签发 put ticket，Peer 加密上传后 Hub 取回落仓。
  static const String upload = 'upload';
}

/// 暂存状态（`blob_stage_ack.state`）。
abstract final class HubBlobStagingState {
  static const String offered = 'offered';
  static const String stored = 'stored';
  static const String uploaded = 'uploaded';
  static const String received = 'received';
  static const String skipped = 'skipped';
  static const String disabled = 'disabled';
  static const String tooLarge = 'too_large';
  static const String expired = 'expired';
  static const String failed = 'failed';
}

/// 暂存单对象默认上限（与桌面上传 90 MB 对齐）。
const int kHubBlobStagingDefaultMaxBytes = 90 * 1024 * 1024;

/// 暂存帧构造与解析。字段严格校验，未知字段忽略（同主版本滚动升级）。
abstract final class HubBlobStagingFrames {
  static Map<String, dynamic> request({
    required String reqId,
    required String hubId,
    required String direction,
    String attachmentId = '',
    String sha256 = '',
    int size = 0,
    String name = '',
    String mime = '',
  }) {
    if (reqId.trim().isEmpty) {
      throw const HubBlobStagingException('invalid_args', '缺少 reqId');
    }
    if (hubId.trim().isEmpty) {
      throw const HubBlobStagingException('invalid_args', '缺少 hubId');
    }
    if (direction != HubBlobStagingRequestDirection.download &&
        direction != HubBlobStagingRequestDirection.upload) {
      throw HubBlobStagingException(
        'invalid_args',
        'direction 只能是 download 或 upload：$direction',
      );
    }
    return <String, dynamic>{
      'type': HubBlobStagingFrameType.request,
      'v': 1,
      'reqId': reqId.trim(),
      'hubId': hubId.trim(),
      'direction': direction,
      if (attachmentId.trim().isNotEmpty) 'attachmentId': attachmentId.trim(),
      if (sha256.trim().isNotEmpty) 'sha256': sha256.trim().toLowerCase(),
      if (size > 0) 'size': size,
      if (name.trim().isNotEmpty) 'name': name.trim(),
      if (mime.trim().isNotEmpty) 'mime': mime.trim(),
    };
  }

  static Map<String, dynamic> offer({
    required String reqId,
    required String hubId,
    required HubBlobStagingTicket ticket,
    required List<int> key,
    required String stagingEndpoint,
    String name = '',
    String mime = '',
  }) {
    if (reqId.trim().isEmpty) {
      throw const HubBlobStagingException('invalid_args', '缺少 reqId');
    }
    if (hubId.trim().isEmpty) {
      throw const HubBlobStagingException('invalid_args', '缺少 hubId');
    }
    if (key.length != HubBlobStagingCrypto.keyBytes) {
      throw HubBlobStagingException(
        'invalid_args',
        'key 必须是 ${HubBlobStagingCrypto.keyBytes} 字节',
      );
    }
    if (stagingEndpoint.trim().isEmpty) {
      throw const HubBlobStagingException('invalid_args', '缺少 stagingEndpoint');
    }
    return <String, dynamic>{
      'type': HubBlobStagingFrameType.offer,
      'v': 1,
      'reqId': reqId.trim(),
      'hubId': hubId.trim(),
      'direction': ticket.direction,
      'attachmentId': ticket.attachmentId,
      'sha256': ticket.sha256,
      'size': ticket.size,
      'cipherSize': ticket.cipherSize,
      'ticket': ticket.toJson(),
      'key': _base64(key),
      'stagingEndpoint': stagingEndpoint.trim(),
      if (name.trim().isNotEmpty) 'name': name.trim(),
      if (mime.trim().isNotEmpty) 'mime': mime.trim(),
    };
  }

  static Map<String, dynamic> ack({
    required String reqId,
    required String direction,
    required bool ok,
    required String state,
    String attachmentId = '',
    String error = '',
    String message = '',
    Map<String, dynamic>? attachment,
  }) {
    return <String, dynamic>{
      'type': HubBlobStagingFrameType.ack,
      'v': 1,
      'reqId': reqId.trim(),
      'direction': direction,
      'ok': ok,
      'state': state,
      if (attachmentId.trim().isNotEmpty) 'attachmentId': attachmentId.trim(),
      if (error.trim().isNotEmpty) 'error': error.trim(),
      if (message.trim().isNotEmpty) 'message': message.trim(),
      if (attachment != null) 'attachment': attachment,
    };
  }

  static String text(Object? raw) => raw is String ? raw.trim() : '';

  static int intValue(Object? raw, [int fallback = 0]) =>
      raw is num ? raw.toInt() : fallback;

  static List<int> decodeKey(Object? raw) {
    final encoded = text(raw);
    if (encoded.isEmpty) {
      throw const HubBlobStagingException('invalid_args', '缺少 key');
    }
    final List<int> key;
    try {
      key = _decodeBase64(encoded);
    } on FormatException {
      throw const HubBlobStagingException('invalid_args', 'key 不是合法 base64');
    }
    if (key.length != HubBlobStagingCrypto.keyBytes) {
      throw HubBlobStagingException(
        'invalid_args',
        'key 必须是 ${HubBlobStagingCrypto.keyBytes} 字节',
      );
    }
    return key;
  }

  static String stateForError(String code) => switch (code) {
    'expired' || 'consumed' => HubBlobStagingState.expired,
    'blob_too_large' ||
    'too_large' ||
    'size_mismatch' => HubBlobStagingState.tooLarge,
    'staging_disabled' => HubBlobStagingState.disabled,
    _ => HubBlobStagingState.failed,
  };
}

String _base64(List<int> bytes) => base64Encode(bytes);

List<int> _decodeBase64(String value) => base64Decode(value);
