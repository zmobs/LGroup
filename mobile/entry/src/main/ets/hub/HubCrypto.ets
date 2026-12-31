import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { buffer, util } from '@kit.ArkTS';
import { HubProtocolException } from './HubTypes';
import {
  HUB_ERROR_BAD_FRAME,
  HUB_ERROR_AUTH_FAILED,
  bytesEqual
} from './HubPure';

const ED25519_PRIV_PREFIX: Uint8Array = new Uint8Array([
  0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70,
  0x04, 0x22, 0x04, 0x20
]);
const ED25519_PUB_PREFIX: Uint8Array = new Uint8Array([
  0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00
]);
const X25519_PRIV_PREFIX: Uint8Array = new Uint8Array([
  0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x6e,
  0x04, 0x22, 0x04, 0x20
]);
const X25519_PUB_PREFIX: Uint8Array = new Uint8Array([
  0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x6e, 0x03, 0x21, 0x00
]);

const base64Helper: util.Base64Helper = new util.Base64Helper();

export function utf8Bytes(text: string): Uint8Array {
  return new Uint8Array(buffer.from(text, 'utf-8').buffer);
}

export function utf8Text(bytes: Uint8Array): string {
  return buffer.from(bytes).toString('utf-8');
}

export function base64Encode(bytes: Uint8Array): string {
  return base64Helper.encodeToStringSync(bytes);
}

export function base64Decode(text: string): Uint8Array {
  try {
    return base64Helper.decodeSync(text);
  } catch (err) {
    throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'base64 解码失败');
  }
}

export function bytesToHex(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    const hex = bytes[i].toString(16);
    out += hex.length === 1 ? '0' + hex : hex;
  }
  return out;
}

/** Hub Ed25519 公钥指纹（SHA-256 前 16 字节 hex，小写）。非法 base64 返回空串。 */
export function hubKeyFingerprint(publicKeyBase64: string): string {
  const trimmed = publicKeyBase64.trim();
  if (trimmed.length === 0) {
    return '';
  }
  try {
    const raw = base64Decode(trimmed);
    if (raw.length !== 32) {
      return '';
    }
    return bytesToHex(sha256(raw)).substring(0, 32);
  } catch (err) {
    return '';
  }
}

export function concatBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

function takeLast(bytes: Uint8Array, count: number): Uint8Array {
  if (bytes.length <= count) {
    return bytes.slice();
  }
  return bytes.slice(bytes.length - count, bytes.length);
}

function wrapDer(prefix: Uint8Array, raw: Uint8Array): Uint8Array {
  return concatBytes(prefix, raw);
}

export function randomBytes(len: number): Uint8Array {
  const rnd = cryptoFramework.createRandom();
  return rnd.generateRandomSync(len).data;
}

export function randomHex(bytes: number): string {
  return bytesToHex(randomBytes(bytes));
}

export function sha256(bytes: Uint8Array): Uint8Array {
  const md = cryptoFramework.createMd('SHA256');
  md.updateSync({ data: bytes });
  return md.digestSync().data;
}

export class Sha256Stream {
  private md: cryptoFramework.Md;

  constructor() {
    this.md = cryptoFramework.createMd('SHA256');
  }

  update(bytes: Uint8Array): void {
    this.md.updateSync({ data: bytes });
  }

  digestHex(): string {
    return bytesToHex(this.md.digestSync().data);
  }
}

export function hkdfSha256(secret: Uint8Array, salt: Uint8Array, info: string): Uint8Array {
  const spec: cryptoFramework.HKDFSpec = {
    algName: 'HKDF',
    key: secret,
    salt: salt,
    info: utf8Bytes(info),
    keySize: 32
  };
  const kdf = cryptoFramework.createKdf('HKDF|SHA256|EXTRACT_AND_EXPAND');
  return kdf.generateSecretSync(spec).data;
}

export class GcmOutput {
  ciphertext: Uint8Array = new Uint8Array(0);
  tag: Uint8Array = new Uint8Array(0);
}

export function aesGcmEncrypt(
  keyBytes: Uint8Array,
  nonce: Uint8Array,
  aad: Uint8Array,
  plaintext: Uint8Array
): GcmOutput {
  const symGen = cryptoFramework.createSymKeyGenerator('AES256');
  const symKey = symGen.convertKeySync({ data: keyBytes });
  const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
  const params: cryptoFramework.GcmParamsSpec = {
    iv: { data: nonce },
    aad: { data: aad },
    authTag: { data: new Uint8Array(16) },
    algName: 'GcmParamsSpec'
  };
  cipher.initSync(cryptoFramework.CryptoMode.ENCRYPT_MODE, symKey, params);
  const cipherText = plaintext.length > 0
    ? cipher.updateSync({ data: plaintext }).data
    : new Uint8Array(0);
  const tag = cipher.doFinalSync(null).data;
  const out = new GcmOutput();
  out.ciphertext = cipherText;
  out.tag = tag;
  return out;
}

export function aesGcmDecrypt(
  keyBytes: Uint8Array,
  nonce: Uint8Array,
  aad: Uint8Array,
  cipherText: Uint8Array,
  tag: Uint8Array
): Uint8Array {
  const symGen = cryptoFramework.createSymKeyGenerator('AES256');
  const symKey = symGen.convertKeySync({ data: keyBytes });
  const cipher = cryptoFramework.createCipher('AES256|GCM|NoPadding');
  const params: cryptoFramework.GcmParamsSpec = {
    iv: { data: nonce },
    aad: { data: aad },
    authTag: { data: tag },
    algName: 'GcmParamsSpec'
  };
  cipher.initSync(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, params);
  if (cipherText.length === 0) {
    return cipher.doFinalSync(null).data;
  }
  return cipher.doFinalSync({ data: cipherText }).data;
}

export class EphemeralKey {
  publicKeyRaw: Uint8Array = new Uint8Array(0);
  publicKeyBase64: string = '';
  privateKey: cryptoFramework.PriKey | null = null;
}

export function generateX25519Ephemeral(): EphemeralKey {
  const gen = cryptoFramework.createAsyKeyGenerator('X25519');
  const pair = gen.generateKeyPairSync();
  const pubEncoded = pair.pubKey.getEncoded().data;
  const raw = takeLast(pubEncoded, 32);
  const out = new EphemeralKey();
  out.publicKeyRaw = raw;
  out.publicKeyBase64 = base64Encode(raw);
  out.privateKey = pair.priKey;
  return out;
}

export function x25519SharedSecret(
  localPrivateKey: cryptoFramework.PriKey,
  remotePublicRaw: Uint8Array
): Uint8Array {
  if (remotePublicRaw.length !== 32) {
    throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'X25519 公钥长度非法');
  }
  const gen = cryptoFramework.createAsyKeyGenerator('X25519');
  const pubPair = gen.convertKeySync(
    { data: wrapDer(X25519_PUB_PREFIX, remotePublicRaw) },
    null
  );
  const agreement = cryptoFramework.createKeyAgreement('X25519');
  const secret = agreement.generateSecretSync(localPrivateKey, pubPair.pubKey);
  return secret.data;
}

/**
 * 手机端长期设备密钥（Ed25519 签名 + X25519 协商），与 Hub 侧 `HubIdentityKeys` 同格式。
 * 私钥种子只保存在本机 preferences，不离开设备。
 */
export class HubIdentity {
  keyId: string = '';
  signingSeed: Uint8Array = new Uint8Array(0);
  agreementSeed: Uint8Array = new Uint8Array(0);
  signingPublic: Uint8Array = new Uint8Array(0);
  agreementPublic: Uint8Array = new Uint8Array(0);
  signingPublicBase64: string = '';
  agreementPublicBase64: string = '';
  private signingPriKey: cryptoFramework.PriKey | null = null;
  private agreementPriKey: cryptoFramework.PriKey | null = null;

  static generate(): HubIdentity {
    const edGen = cryptoFramework.createAsyKeyGenerator('Ed25519');
    const edPair = edGen.generateKeyPairSync();
    const xGen = cryptoFramework.createAsyKeyGenerator('X25519');
    const xPair = xGen.generateKeyPairSync();
    const identity = new HubIdentity();
    identity.signingSeed = takeLast(edPair.priKey.getEncoded().data, 32);
    identity.agreementSeed = takeLast(xPair.priKey.getEncoded().data, 32);
    identity.signingPublic = takeLast(edPair.pubKey.getEncoded().data, 32);
    identity.agreementPublic = takeLast(xPair.pubKey.getEncoded().data, 32);
    identity.finishInit(edPair.priKey, xPair.priKey);
    return identity;
  }

  static fromSeeds(
    signingSeedB64: string,
    agreementSeedB64: string,
    signingPublicB64: string,
    agreementPublicB64: string
  ): HubIdentity {
    const signingSeed = base64Decode(signingSeedB64);
    const agreementSeed = base64Decode(agreementSeedB64);
    const signingPublic = base64Decode(signingPublicB64);
    const agreementPublic = base64Decode(agreementPublicB64);
    if (signingSeed.length !== 32 || agreementSeed.length !== 32 ||
      signingPublic.length !== 32 || agreementPublic.length !== 32) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '设备密钥种子/公钥长度非法');
    }
    const edGen = cryptoFramework.createAsyKeyGenerator('Ed25519');
    const edPair = edGen.convertKeySync(
      { data: wrapDer(ED25519_PUB_PREFIX, signingPublic) },
      { data: wrapDer(ED25519_PRIV_PREFIX, signingSeed) }
    );
    const xGen = cryptoFramework.createAsyKeyGenerator('X25519');
    const xPair = xGen.convertKeySync(
      { data: wrapDer(X25519_PUB_PREFIX, agreementPublic) },
      { data: wrapDer(X25519_PRIV_PREFIX, agreementSeed) }
    );
    const derivedEdPub = takeLast(edPair.pubKey.getEncoded().data, 32);
    const derivedXPub = takeLast(xPair.pubKey.getEncoded().data, 32);
    if (!bytesEqual(derivedEdPub, signingPublic) || !bytesEqual(derivedXPub, agreementPublic)) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '设备密钥与公钥不匹配');
    }
    const identity = new HubIdentity();
    identity.signingSeed = signingSeed;
    identity.agreementSeed = agreementSeed;
    identity.signingPublic = signingPublic;
    identity.agreementPublic = agreementPublic;
    identity.finishInit(edPair.priKey, xPair.priKey);
    return identity;
  }

  private finishInit(
    signingPriKey: cryptoFramework.PriKey,
    agreementPriKey: cryptoFramework.PriKey
  ): void {
    this.signingPriKey = signingPriKey;
    this.agreementPriKey = agreementPriKey;
    this.signingPublicBase64 = base64Encode(this.signingPublic);
    this.agreementPublicBase64 = base64Encode(this.agreementPublic);
    const digest = sha256(concatBytes(this.signingPublic, this.agreementPublic));
    this.keyId = bytesToHex(digest.slice(0, 8));
  }

  signString(transcript: string): string {
    const priKey = this.signingPriKey;
    if (priKey === null) {
      throw new HubProtocolException(HUB_ERROR_AUTH_FAILED, '设备签名私钥未就绪');
    }
    const signer = cryptoFramework.createSign('Ed25519');
    signer.initSync(priKey);
    const signature = signer.signSync({ data: utf8Bytes(transcript) });
    return base64Encode(signature.data);
  }

  agreementPrivateKey(): cryptoFramework.PriKey {
    const priKey = this.agreementPriKey;
    if (priKey === null) {
      throw new HubProtocolException(HUB_ERROR_AUTH_FAILED, '设备协商私钥未就绪');
    }
    return priKey;
  }

  static verifyString(
    transcript: string,
    signatureBase64: string,
    publicKeyBase64: string
  ): boolean {
    let signature: Uint8Array;
    let publicKey: Uint8Array;
    try {
      signature = base64Decode(signatureBase64);
      publicKey = base64Decode(publicKeyBase64);
    } catch (err) {
      return false;
    }
    if (signature.length !== 64 || publicKey.length !== 32) {
      return false;
    }
    try {
      const gen = cryptoFramework.createAsyKeyGenerator('Ed25519');
      const pubPair = gen.convertKeySync(
        { data: wrapDer(ED25519_PUB_PREFIX, publicKey) },
        null
      );
      const verifier = cryptoFramework.createVerify('Ed25519');
      verifier.initSync(pubPair.pubKey);
      return verifier.verifySync(
        { data: utf8Bytes(transcript) },
        { data: signature }
      );
    } catch (err) {
      return false;
    }
  }
}
