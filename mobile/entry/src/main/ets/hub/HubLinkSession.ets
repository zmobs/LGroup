import { HubFrame, HubProtocolException } from './HubTypes';
import {
  HUB_ERROR_AUTH_FAILED,
  HUB_ERROR_BAD_FRAME,
  HUB_FRAME_HUB_ENCRYPTED,
  HUB_FRAME_HUB_ERROR,
  HUB_FRAME_VERSION,
  buildGcmNonce,
  buildSessionAad,
  bytesEqual
} from './HubPure';
import {
  aesGcmDecrypt,
  aesGcmEncrypt,
  base64Decode,
  base64Encode,
  HubIdentity,
  utf8Bytes,
  utf8Text
} from './HubCrypto';
import { HubHandshake } from './HubHandshake';

export const HUB_LINK_STATE_IDLE: string = 'idle';
export const HUB_LINK_STATE_HANDSHAKING: string = 'handshaking';
export const HUB_LINK_STATE_READY: string = 'ready';
export const HUB_LINK_STATE_CLOSED: string = 'closed';
export const HUB_LINK_STATE_ERROR: string = 'error';

function toProtocolError(error: Object): HubProtocolException {
  if (error instanceof HubProtocolException) {
    return error as HubProtocolException;
  }
  return new HubProtocolException(HUB_ERROR_BAD_FRAME, '' + error);
}

/**
 * 已完成握手的单条 Hub Link 会话：握手态收发明文帧，就绪后所有业务帧走
 * AES-256-GCM 的 `hub_encrypted` 信封（按方向独立密钥、确定性序号 nonce）。
 */
export class HubLinkSession {
  private handshake: HubHandshake;
  private sender: (frame: Record<string, Object>) => void;
  private stateValue: string = HUB_LINK_STATE_IDLE;
  private sessionIdValue: string = '';
  private sendKey: Uint8Array = new Uint8Array(0);
  private receiveKey: Uint8Array = new Uint8Array(0);
  private sendSeq: number = 0;
  private recvSeq: number = 0;
  private readyResolver: ((value: boolean) => void) | null = null;
  private doneResolver: (() => void) | null = null;
  private readyTimer: number = -1;
  private lastErrorValue: HubProtocolException | null = null;

  onFrame: (frame: HubFrame) => void = () => {};
  onError: (error: HubProtocolException) => void = () => {};
  onReady: () => void = () => {};
  onClosed: () => void = () => {};

  constructor(
    identity: HubIdentity,
    hubId: string,
    hubPublicKey: string,
    deviceId: string,
    purpose: string,
    profile: Record<string, Object>,
    sender: (frame: Record<string, Object>) => void,
    lastSeenEpoch: number = 0
  ) {
    this.handshake = new HubHandshake(
      identity,
      hubId,
      hubPublicKey,
      deviceId,
      purpose,
      profile,
      lastSeenEpoch
    );
    this.sender = sender;
  }

  get state(): string {
    return this.stateValue;
  }

  get isReady(): boolean {
    return this.stateValue === HUB_LINK_STATE_READY;
  }

  get sessionId(): string {
    return this.sessionIdValue;
  }

  get lastError(): HubProtocolException | null {
    return this.lastErrorValue;
  }

  get remoteEpoch(): number {
    return this.handshake.remoteEpoch;
  }

  get epochKind(): string {
    return this.handshake.epochKind;
  }

  get candidateHubId(): string {
    return this.handshake.candidateHubId;
  }

  get candidateHubKey(): string {
    return this.handshake.candidateHubKey;
  }

  get candidateKeyId(): string {
    return this.handshake.candidateKeyId;
  }

  start(): void {
    if (this.stateValue !== HUB_LINK_STATE_IDLE) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'HubLinkSession 已启动');
    }
    this.stateValue = HUB_LINK_STATE_HANDSHAKING;
    try {
      const outbound = this.handshake.start();
      for (let i = 0; i < outbound.length; i++) {
        this.sender(outbound[i]);
      }
    } catch (err) {
      this.fail(toProtocolError(err as Object));
    }
  }

  handleIncoming(frame: HubFrame): void {
    if (this.stateValue !== HUB_LINK_STATE_HANDSHAKING &&
      this.stateValue !== HUB_LINK_STATE_READY) {
      return;
    }
    const type = frame.type ?? '';
    if (type === HUB_FRAME_HUB_ERROR) {
      const errMessage = typeof frame.message === 'string' ? (frame.message as string) : '';
      // 业务层非致命 hub_error（如交互/确认参数错误）只回传业务分派，不关闭会话；
      // 握手阶段或 fatal=true 的协议错误仍按链路失败处理。
      if (this.stateValue === HUB_LINK_STATE_READY && frame.fatal !== true) {
        this.onFrame(frame);
        return;
      }
      this.fail(new HubProtocolException(
        frame.code ?? HUB_ERROR_BAD_FRAME,
        errMessage
      ));
      return;
    }
    if (this.stateValue === HUB_LINK_STATE_HANDSHAKING) {
      let replies: Record<string, Object>[];
      try {
        replies = this.handshake.handleFrame(frame);
      } catch (err) {
        this.fail(toProtocolError(err as Object));
        return;
      }
      try {
        for (let i = 0; i < replies.length; i++) {
          this.sender(replies[i]);
        }
      } catch (err) {
        this.fail(toProtocolError(err as Object));
        return;
      }
      if (this.handshake.isComplete) {
        this.sessionIdValue = this.handshake.sessionId;
        this.sendKey = this.handshake.sendKey;
        this.receiveKey = this.handshake.receiveKey;
        this.stateValue = HUB_LINK_STATE_READY;
        this.resolveReady(true);
        this.onReady();
      }
      return;
    }
    if (type !== HUB_FRAME_HUB_ENCRYPTED) {
      this.fail(new HubProtocolException(HUB_ERROR_BAD_FRAME, '握手完成后收到未加密的帧'));
      return;
    }
    let opened: HubFrame;
    try {
      opened = this.decryptFrame(frame);
    } catch (err) {
      this.fail(toProtocolError(err as Object));
      return;
    }
    this.onFrame(opened);
  }

  waitReady(timeoutMs: number): Promise<boolean> {
    if (this.stateValue === HUB_LINK_STATE_READY) {
      return Promise.resolve(true);
    }
    if (this.stateValue === HUB_LINK_STATE_CLOSED || this.stateValue === HUB_LINK_STATE_ERROR) {
      return Promise.resolve(false);
    }
    return new Promise<boolean>((resolve: (value: boolean) => void) => {
      let settled = false;
      const finish = (value: boolean): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (this.readyTimer !== -1) {
          clearTimeout(this.readyTimer);
          this.readyTimer = -1;
        }
        this.readyResolver = null;
        resolve(value);
      };
      this.readyResolver = finish;
      this.readyTimer = setTimeout(() => {
        finish(false);
      }, timeoutMs);
    });
  }

  waitDone(): Promise<void> {
    if (this.stateValue === HUB_LINK_STATE_CLOSED || this.stateValue === HUB_LINK_STATE_ERROR) {
      return Promise.resolve();
    }
    return new Promise<void>((resolve: () => void) => {
      this.doneResolver = resolve;
    });
  }

  send(frame: Record<string, Object>): boolean {
    if (this.stateValue !== HUB_LINK_STATE_READY) {
      return false;
    }
    try {
      const sealed = this.encryptFrame(frame);
      this.sender(sealed);
      return true;
    } catch (err) {
      this.fail(toProtocolError(err as Object));
      return false;
    }
  }

  notifyClosed(reason: string): void {
    if (this.stateValue === HUB_LINK_STATE_CLOSED || this.stateValue === HUB_LINK_STATE_ERROR) {
      return;
    }
    this.stateValue = HUB_LINK_STATE_CLOSED;
    this.resolveReady(false);
    this.resolveDone();
    this.onClosed();
  }

  close(): void {
    this.notifyClosed('closed');
  }

  private resolveReady(value: boolean): void {
    const resolver = this.readyResolver;
    this.readyResolver = null;
    if (this.readyTimer !== -1) {
      clearTimeout(this.readyTimer);
      this.readyTimer = -1;
    }
    if (resolver !== null) {
      resolver(value);
    }
  }

  private resolveDone(): void {
    const resolver = this.doneResolver;
    this.doneResolver = null;
    if (resolver !== null) {
      resolver();
    }
  }

  private fail(error: HubProtocolException): void {
    if (this.stateValue === HUB_LINK_STATE_CLOSED || this.stateValue === HUB_LINK_STATE_ERROR) {
      return;
    }
    this.lastErrorValue = error;
    this.stateValue = HUB_LINK_STATE_ERROR;
    try {
      const errFrame: Record<string, Object> = {
        'type': HUB_FRAME_HUB_ERROR,
        'v': HUB_FRAME_VERSION,
        'code': error.code,
        'message': error.message,
        'fatal': true
      };
      this.sender(errFrame);
    } catch (err) {
      // 对端已断开时忽略。
    }
    this.resolveReady(false);
    this.resolveDone();
    this.onError(error);
    this.onClosed();
  }

  private encryptFrame(frame: Record<string, Object>): Record<string, Object> {
    const seq = this.sendSeq + 1;
    const nonce = buildGcmNonce(seq);
    const aad = utf8Bytes(buildSessionAad(this.sessionIdValue, 'p2h', seq));
    const plaintext = utf8Bytes(JSON.stringify(frame));
    const gcm = aesGcmEncrypt(this.sendKey, nonce, aad, plaintext);
    this.sendSeq = seq;
    const sealed: Record<string, Object> = {
      'type': HUB_FRAME_HUB_ENCRYPTED,
      'v': HUB_FRAME_VERSION,
      'sid': this.sessionIdValue,
      'dir': 'p2h',
      'seq': seq,
      'nonce': base64Encode(nonce),
      'ciphertext': base64Encode(gcm.ciphertext),
      'mac': base64Encode(gcm.tag)
    };
    return sealed;
  }

  private decryptFrame(sealed: HubFrame): HubFrame {
    if ((sealed.type ?? '') !== HUB_FRAME_HUB_ENCRYPTED) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '不是 hub_encrypted 帧');
    }
    if (sealed.sid !== this.sessionIdValue) {
      throw new HubProtocolException(HUB_ERROR_AUTH_FAILED, '会话 id 不匹配');
    }
    if (sealed.dir !== 'h2p') {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '会话帧方向不匹配');
    }
    const seq = sealed.seq;
    if (typeof seq !== 'number' || seq <= 0) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '会话帧序号非法');
    }
    const seqNumber = seq as number;
    if (seqNumber !== this.recvSeq + 1) {
      throw new HubProtocolException(HUB_ERROR_AUTH_FAILED, '会话帧序号重放或乱序');
    }
    if (typeof sealed.nonce !== 'string' || typeof sealed.ciphertext !== 'string' ||
      typeof sealed.mac !== 'string') {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '会话帧缺少密文字段');
    }
    const nonce = base64Decode(sealed.nonce as string);
    const cipherText = base64Decode(sealed.ciphertext as string);
    const mac = base64Decode(sealed.mac as string);
    const expectedNonce = buildGcmNonce(seqNumber);
    if (!bytesEqual(nonce, expectedNonce)) {
      throw new HubProtocolException(HUB_ERROR_AUTH_FAILED, '会话帧 nonce 非法（疑似重放）');
    }
    const aad = utf8Bytes(buildSessionAad(this.sessionIdValue, 'h2p', seqNumber));
    let clearText: Uint8Array;
    try {
      clearText = aesGcmDecrypt(this.receiveKey, nonce, aad, cipherText, mac);
    } catch (err) {
      throw new HubProtocolException(HUB_ERROR_AUTH_FAILED, '会话帧认证失败');
    }
    let decoded: HubFrame;
    try {
      const text = utf8Text(clearText);
      decoded = JSON.parse(text) as HubFrame;
    } catch (err) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '会话帧明文不是合法 JSON');
    }
    if (decoded === null || typeof decoded !== 'object') {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '会话帧明文不是 JSON 对象');
    }
    this.recvSeq = seqNumber;
    return decoded;
  }
}
