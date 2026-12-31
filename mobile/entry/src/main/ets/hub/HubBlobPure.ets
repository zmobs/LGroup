/**
 * Hub 附件分块协议纯逻辑（不依赖任何 @kit 模块，供本地纯逻辑测试引用）。
 *
 * 常量与帧形状对齐：
 * - core/chat_core/lib/src/hub_protocol.dart
 * - core/hub_core/lib/src/attachment/hub_blob_staging_frames.dart
 */

export const HUB_BLOB_CHUNK_SIZE: number = 256 * 1024;
export const HUB_BLOB_MAX_CHUNK_BYTES: number = 256 * 1024;
export const HUB_BLOB_STAGING_THRESHOLD_BYTES: number = 4 * 1024 * 1024;
export const HUB_BLOB_STAGING_MAX_BYTES: number = 90 * 1024 * 1024;
export const HUB_ATTACHMENT_MAX_BYTES: number = 90 * 1024 * 1024;
export const HUB_ATTACHMENT_URL_PREFIX: string = 'hub://attachment/';

export const HUB_FRAME_BLOB_PUT_BEGIN: string = 'blob_put_begin';
export const HUB_FRAME_BLOB_PUT_CHUNK: string = 'blob_put_chunk';
export const HUB_FRAME_BLOB_PUT_END: string = 'blob_put_end';
export const HUB_FRAME_BLOB_PUT_ACK: string = 'blob_put_ack';
export const HUB_FRAME_BLOB_GET_BEGIN: string = 'blob_get_begin';
export const HUB_FRAME_BLOB_GET_CHUNK: string = 'blob_get_chunk';
export const HUB_FRAME_BLOB_GET_ACK: string = 'blob_get_ack';
export const HUB_FRAME_BLOB_ABORT: string = 'blob_abort';
export const HUB_FRAME_BLOB_STAGE_REQUEST: string = 'blob_stage_request';
export const HUB_FRAME_BLOB_STAGE_OFFER: string = 'blob_stage_offer';
export const HUB_FRAME_BLOB_STAGE_ACK: string = 'blob_stage_ack';

export const HUB_STAGE_DIRECTION_DOWNLOAD: string = 'download';
export const HUB_STAGE_DIRECTION_UPLOAD: string = 'upload';
export const HUB_STAGE_STATE_OFFERED: string = 'offered';
export const HUB_STAGE_STATE_STORED: string = 'stored';
export const HUB_STAGE_STATE_UPLOADED: string = 'uploaded';
export const HUB_STAGE_STATE_RECEIVED: string = 'received';
export const HUB_STAGE_STATE_SKIPPED: string = 'skipped';
export const HUB_STAGE_STATE_DISABLED: string = 'disabled';
export const HUB_STAGE_STATE_TOO_LARGE: string = 'too_large';
export const HUB_STAGE_STATE_EXPIRED: string = 'expired';
export const HUB_STAGE_STATE_FAILED: string = 'failed';

export const HUB_BLOB_ERROR_BAD_FRAME: string = 'bad_frame';
export const HUB_BLOB_ERROR_BLOB_TOO_LARGE: string = 'blob_too_large';
export const HUB_BLOB_ERROR_DIGEST_MISMATCH: string = 'blob_digest_mismatch';
export const HUB_BLOB_ERROR_NOT_FOUND: string = 'not_found';
export const HUB_BLOB_ERROR_CONFLICT: string = 'conflict';

export function isSha256Hex(value: string): boolean {
  const normalized = value.trim().toLowerCase();
  if (normalized.length !== 64) {
    return false;
  }
  const pattern = /^[0-9a-f]{64}$/;
  return pattern.test(normalized);
}

export function hubAttachmentUrl(attachmentId: string): string {
  return HUB_ATTACHMENT_URL_PREFIX + attachmentId.trim();
}

export function hubAttachmentIdFromUrl(url: string): string {
  const trimmed = url.trim();
  if (!trimmed.startsWith(HUB_ATTACHMENT_URL_PREFIX)) {
    return '';
  }
  return trimmed.substring(HUB_ATTACHMENT_URL_PREFIX.length).trim();
}

export function isHubAttachmentUrl(url: string): boolean {
  return hubAttachmentIdFromUrl(url).length > 0;
}

export function isValidBlobChunkSize(chunkSize: number): boolean {
  return chunkSize > 0 && chunkSize <= HUB_BLOB_MAX_CHUNK_BYTES;
}

export function safeAttachmentFileName(name: string, fallback: string): string {
  const cleaned = name.replace(/[\\/:*?"<>|]+/g, '_').replace(/[\r\n]+/g, ' ').trim();
  if (cleaned.length === 0 || cleaned === '.' || cleaned === '..') {
    return fallback;
  }
  return cleaned.length <= 80 ? cleaned : cleaned.substring(0, 80);
}

export function blobErrorText(code: string, fallback: string): string {
  if (code === HUB_BLOB_ERROR_BLOB_TOO_LARGE) {
    return '附件超过 Hub 允许的大小上限';
  }
  if (code === HUB_BLOB_ERROR_DIGEST_MISMATCH) {
    return '附件摘要校验失败';
  }
  if (code === HUB_BLOB_ERROR_NOT_FOUND) {
    return '附件不存在或字节已丢失';
  }
  if (code === HUB_BLOB_ERROR_CONFLICT) {
    return '该附件正在上传中，请稍后重试';
  }
  if (code === HUB_BLOB_ERROR_BAD_FRAME) {
    return '附件分块帧格式非法';
  }
  return code.length > 0 ? ('附件传输失败（' + code + '）') : fallback;
}

export function buildBlobPutBeginFrame(
  blobId: string,
  size: number,
  chunkSize: number
): Record<string, Object> {
  const frame: Record<string, Object> = {
    'type': HUB_FRAME_BLOB_PUT_BEGIN,
    'v': 1,
    'blobId': blobId,
    'size': size,
    'chunkSize': chunkSize
  };
  return frame;
}

export function buildBlobPutChunkFrame(
  blobId: string,
  index: number,
  dataBase64: string
): Record<string, Object> {
  const frame: Record<string, Object> = {
    'type': HUB_FRAME_BLOB_PUT_CHUNK,
    'v': 1,
    'blobId': blobId,
    'index': index,
    'data': dataBase64
  };
  return frame;
}

export function buildBlobPutEndFrame(blobId: string): Record<string, Object> {
  const frame: Record<string, Object> = {
    'type': HUB_FRAME_BLOB_PUT_END,
    'v': 1,
    'blobId': blobId
  };
  return frame;
}

export function buildBlobGetBeginFrame(
  blobId: string,
  attachmentId: string
): Record<string, Object> {
  const frame: Record<string, Object> = {
    'type': HUB_FRAME_BLOB_GET_BEGIN,
    'v': 1
  };
  if (blobId.length > 0) {
    frame['blobId'] = blobId;
  }
  if (attachmentId.length > 0) {
    frame['attachmentId'] = attachmentId;
  }
  return frame;
}

export function buildBlobGetAckFrame(
  blobId: string,
  receivedBytes: number,
  ok: boolean
): Record<string, Object> {
  const frame: Record<string, Object> = {
    'type': HUB_FRAME_BLOB_GET_ACK,
    'v': 1,
    'blobId': blobId,
    'receivedBytes': receivedBytes,
    'ok': ok
  };
  return frame;
}

export function buildBlobAbortFrame(blobId: string, reason: string): Record<string, Object> {
  const frame: Record<string, Object> = {
    'type': HUB_FRAME_BLOB_ABORT,
    'v': 1,
    'blobId': blobId
  };
  if (reason.length > 0) {
    frame['reason'] = reason;
  }
  return frame;
}

export function buildBlobStageRequestFrame(
  reqId: string,
  hubId: string,
  direction: string,
  attachmentId: string,
  sha256: string,
  size: number,
  name: string,
  mime: string
): Record<string, Object> {
  const frame: Record<string, Object> = {
    'type': HUB_FRAME_BLOB_STAGE_REQUEST,
    'v': 1,
    'reqId': reqId,
    'hubId': hubId,
    'direction': direction
  };
  if (attachmentId.length > 0) {
    frame['attachmentId'] = attachmentId;
  }
  if (sha256.length > 0) {
    frame['sha256'] = sha256;
  }
  if (size > 0) {
    frame['size'] = size;
  }
  if (name.length > 0) {
    frame['name'] = name;
  }
  if (mime.length > 0) {
    frame['mime'] = mime;
  }
  return frame;
}

export function buildBlobStageAckFrame(
  reqId: string,
  direction: string,
  ok: boolean,
  state: string,
  attachmentId: string,
  error: string,
  message: string
): Record<string, Object> {
  const frame: Record<string, Object> = {
    'type': HUB_FRAME_BLOB_STAGE_ACK,
    'v': 1,
    'reqId': reqId,
    'direction': direction,
    'ok': ok,
    'state': state
  };
  if (attachmentId.length > 0) {
    frame['attachmentId'] = attachmentId;
  }
  if (error.length > 0) {
    frame['error'] = error;
  }
  if (message.length > 0) {
    frame['message'] = message;
  }
  return frame;
}

export function sliceBytes(bytes: Uint8Array, offset: number, length: number): Uint8Array {
  const start = offset < 0 ? 0 : offset;
  const end = start + length > bytes.length ? bytes.length : start + length;
  if (end <= start) {
    return new Uint8Array(0);
  }
  return bytes.slice(start, end);
}
