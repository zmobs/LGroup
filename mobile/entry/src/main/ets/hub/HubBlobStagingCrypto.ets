import {
  aesGcmDecrypt,
  aesGcmEncrypt,
  base64Decode,
  base64Encode,
  bytesToHex,
  randomBytes,
  sha256,
  utf8Bytes
} from './HubCrypto';
import {
  HUB_BLOB_MAX_CHUNK_BYTES,
  HUB_BLOB_STAGING_KEY_BYTES,
  HUB_BLOB_STAGING_MAGIC,
  HUB_BLOB_STAGING_NONCE_BYTES,
  HubBlobStagingFrameView,
  encodeHubBlobStagingFrame,
  hubBlobStagingAad,
  hubBlobStagingCipherSizeFor,
  isValidBlobChunkSize,
  parseHubBlobStagingContainer
} from './HubBlobPure';

export class HubStagingError extends Error {
  code: string;

  constructor(code: string, message: string) {
    super(message);
    this.code = code;
  }
}

/**
 * 与 core/hub_core `HubBlobStagingCrypto` 兼容的 HUBBLOB1 分块 AES-256-GCM 容器。
 *
 * 格式：`HUBBLOB1` + 若干帧；每帧 `[4B 大端帧长][12B 随机 nonce][密文][16B MAC]`，
 * AAD 为 `hub-blob-staging-v1|<index>`。
 */
export class HubBlobStagingCrypto {
  static generateKey(): Uint8Array {
    return randomBytes(HUB_BLOB_STAGING_KEY_BYTES);
  }

  static encodeKey(key: Uint8Array): string {
    HubBlobStagingCrypto.validateKey(key);
    return base64Encode(key);
  }

  static decodeKey(encoded: string): Uint8Array {
    const text = encoded.trim();
    if (text.length === 0) {
      throw new HubStagingError('invalid_args', '缺少 key');
    }
    let key: Uint8Array;
    try {
      key = base64Decode(text);
    } catch (err) {
      throw new HubStagingError('invalid_args', 'key 不是合法 base64');
    }
    if (key.length !== HUB_BLOB_STAGING_KEY_BYTES) {
      throw new HubStagingError('invalid_args', 'key 必须是 32 字节');
    }
    return key;
  }

  static cipherSizeFor(
    plaintextSize: number,
    chunkSize: number = 256 * 1024
  ): number {
    try {
      return hubBlobStagingCipherSizeFor(plaintextSize, chunkSize);
    } catch (err) {
      throw new HubStagingError('invalid_args', '明文大小或分块大小非法');
    }
  }

  static encrypt(
    plaintext: Uint8Array,
    key: Uint8Array,
    chunkSize: number = 256 * 1024
  ): Uint8Array {
    HubBlobStagingCrypto.validateKey(key);
    if (!isValidBlobChunkSize(chunkSize) || chunkSize > HUB_BLOB_MAX_CHUNK_BYTES) {
      throw new HubStagingError('invalid_args', '分块大小超出范围');
    }
    const out: Uint8Array[] = [];
    out.push(new Uint8Array(HUB_BLOB_STAGING_MAGIC));
    let index = 0;
    if (plaintext.length === 0) {
      out.push(HubBlobStagingCrypto.encryptChunk(new Uint8Array(0), key, index));
    } else {
      let offset = 0;
      while (offset < plaintext.length) {
        const end = offset + chunkSize < plaintext.length
          ? offset + chunkSize
          : plaintext.length;
        const chunk = plaintext.slice(offset, end);
        out.push(HubBlobStagingCrypto.encryptChunk(chunk, key, index));
        offset = end;
        index++;
      }
    }
    let total = 0;
    for (let i = 0; i < out.length; i++) {
      total += out[i].length;
    }
    const container = new Uint8Array(total);
    let cursor = 0;
    for (let i = 0; i < out.length; i++) {
      container.set(out[i], cursor);
      cursor += out[i].length;
    }
    return container;
  }

  static decrypt(ciphertext: Uint8Array, key: Uint8Array): Uint8Array {
    HubBlobStagingCrypto.validateKey(key);
    let frames: HubBlobStagingFrameView[];
    try {
      frames = parseHubBlobStagingContainer(ciphertext);
    } catch (err) {
      throw new HubStagingError('bad_container', '密文容器格式非法');
    }
    const parts: Uint8Array[] = [];
    for (let i = 0; i < frames.length; i++) {
      const frame = frames[i];
      const aad = utf8Bytes(hubBlobStagingAad(frame.index));
      try {
        parts.push(aesGcmDecrypt(key, frame.nonce, aad, frame.cipherText, frame.mac));
      } catch (err) {
        throw new HubStagingError('decrypt_failed', '密文认证失败（密钥错误或数据被篡改）');
      }
    }
    if (parts.length === 1) {
      return parts[0];
    }
    let total = 0;
    for (let i = 0; i < parts.length; i++) {
      total += parts[i].length;
    }
    const plaintext = new Uint8Array(total);
    let cursor = 0;
    for (let i = 0; i < parts.length; i++) {
      plaintext.set(parts[i], cursor);
      cursor += parts[i].length;
    }
    return plaintext;
  }

  static verifyPlaintext(
    plaintext: Uint8Array,
    expectedSha256: string,
    expectedSize: number
  ): void {
    if (expectedSize >= 0 && plaintext.length !== expectedSize) {
      throw new HubStagingError(
        'size_mismatch',
        '解密后大小 ' + plaintext.length.toString() + ' 与声明 ' + expectedSize.toString() + ' 不一致'
      );
    }
    const expected = expectedSha256.trim().toLowerCase();
    if (expected.length > 0) {
      const actual = bytesToHex(sha256(plaintext));
      if (actual !== expected) {
        throw new HubStagingError('blob_digest_mismatch', '解密后摘要与声明不一致');
      }
    }
  }

  private static encryptChunk(chunk: Uint8Array, key: Uint8Array, index: number): Uint8Array {
    const nonce = randomBytes(HUB_BLOB_STAGING_NONCE_BYTES);
    const aad = utf8Bytes(hubBlobStagingAad(index));
    const gcm = aesGcmEncrypt(key, nonce, aad, chunk);
    return encodeHubBlobStagingFrame(nonce, gcm.ciphertext, gcm.tag);
  }

  private static validateKey(key: Uint8Array): void {
    if (key.length !== HUB_BLOB_STAGING_KEY_BYTES) {
      throw new HubStagingError('invalid_args', '端侧加密密钥必须是 32 字节');
    }
  }
}
