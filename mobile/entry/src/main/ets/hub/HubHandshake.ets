import { HubFrame, HubProtocolException } from './HubTypes';
import {
  buildTranscript,
  evaluateHubEpoch,
  HUB_CIPHER_NAME,
  HUB_EPOCH_KIND_ABSENT,
  HUB_ERROR_AUTH_FAILED,
  HUB_ERROR_BAD_FRAME,
  HUB_ERROR_PROTOCOL_VERSION,
  HUB_ERROR_UNTRUSTED_PEER,
  HUB_FRAME_HUB_AUTH,
  HUB_FRAME_HUB_HELLO,
  HUB_FRAME_HUB_READY,
  HUB_FRAME_VERSION,
  HUB_PROTOCOL_MAJOR,
  parseHubProtocolVersion
} from './HubPure';
import {
  base64Decode,
  EphemeralKey,
  generateX25519Ephemeral,
  hkdfSha256,
  HubIdentity,
  randomHex,
  sha256,
  utf8Bytes,
  x25519SharedSecret
} from './HubCrypto';

const CLOCK_SKEW_MS: number = 5 * 60 * 1000;

/**
 * 手机/客户端侧 HubLink 握手状态机（peer 角色）。
 *
 * 顺序：
 * 1. Hub  → Peer: `hub_hello`
 * 2. Peer → Hub: `hub_hello`（携带 nonceD / ephKey / profile）
 * 3. Hub  → Peer: `hub_auth`（Hub 对 transcript 的 Ed25519 签名）
 * 4. Peer → Hub: `hub_auth`（设备对 transcript 的 Ed25519 签名）
 * 5. Hub  → Peer: `hub_ready`（会话就绪）
 */
export class HubHandshake {
  private identity: HubIdentity;
  private hubId: string;
  private hubPublicKey: string;
  private deviceId: string;
  private purpose: string;
  private profile: Record<string, Object>;
  private clockSkewMs: number = CLOCK_SKEW_MS;
  private lastSeenEpochValue: number = 0;
  private remoteEpochValue: number = 0;
  private epochKindValue: string = HUB_EPOCH_KIND_ABSENT;
  private candidateHubIdValue: string = '';
  private candidateHubKeyValue: string = '';
  private candidateKeyIdValue: string = '';

  private phase: number = 0;
  private completeFlag: boolean = false;
  private nonceH: string = '';
  private nonceD: string = '';
  private tsH: number = 0;
  private tsD: number = 0;
  private hubKey: string = '';
  private deviceKey: string = '';
  private ephH: string = '';
  private ephD: string = '';
  private ephemeral: EphemeralKey | null = null;
  private transcript: string = '';
  private sessionIdValue: string = '';
  private sendKeyValue: Uint8Array = new Uint8Array(0);
  private receiveKeyValue: Uint8Array = new Uint8Array(0);
  private pendingHubToPeer: Uint8Array | null = null;
  private pendingPeerToHub: Uint8Array | null = null;

  constructor(
    identity: HubIdentity,
    hubId: string,
    hubPublicKey: string,
    deviceId: string,
    purpose: string,
    profile: Record<string, Object>,
    lastSeenEpoch: number = 0
  ) {
    this.identity = identity;
    this.hubId = hubId;
    this.hubPublicKey = hubPublicKey;
    this.deviceId = deviceId;
    this.purpose = purpose;
    this.profile = profile;
    this.lastSeenEpochValue = lastSeenEpoch > 0 ? Math.floor(lastSeenEpoch) : 0;
  }

  get isComplete(): boolean {
    return this.completeFlag;
  }

  get sessionId(): string {
    return this.sessionIdValue;
  }

  /** 发送方向密钥（peer → hub）。 */
  get sendKey(): Uint8Array {
    return this.sendKeyValue;
  }

  /** 接收方向密钥（hub → peer）。 */
  get receiveKey(): Uint8Array {
    return this.receiveKeyValue;
  }

  get hubPublicKeyBase64(): string {
    return this.hubPublicKey;
  }

  /** 对端 Hub 在 hello/ready 中上报的 epoch；0 表示未上报。 */
  get remoteEpoch(): number {
    return this.remoteEpochValue;
  }

  get lastSeenEpoch(): number {
    return this.lastSeenEpochValue;
  }

  /** 相对本地 lastSeenEpoch 的 epoch 关系（absent/first/same/advanced）。 */
  get epochKind(): string {
    return this.epochKindValue;
  }

  /** pin 不匹配时 Hub hello 上报的候选身份，供 UI 手动确认新公钥。 */
  get candidateHubId(): string {
    return this.candidateHubIdValue;
  }

  get candidateHubKey(): string {
    return this.candidateHubKeyValue;
  }

  get candidateKeyId(): string {
    return this.candidateKeyIdValue;
  }

  start(): Record<string, Object>[] {
    if (this.phase !== 0) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '握手已启动');
    }
    const ephemeral = generateX25519Ephemeral();
    this.ephemeral = ephemeral;
    this.ephD = ephemeral.publicKeyBase64;
    this.nonceD = randomHex(16);
    this.tsD = Date.now();
    this.deviceKey = this.identity.signingPublicBase64;
    return [];
  }

  handleFrame(frame: HubFrame): Record<string, Object>[] {
    if (this.completeFlag) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '握手已完成，不再接受握手帧');
    }
    if (this.phase === 0) {
      return this.onHubHello(frame);
    }
    if (this.phase === 1) {
      return this.onHubAuth(frame);
    }
    if (this.phase === 2) {
      return this.onHubReady(frame);
    }
    throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '握手阶段异常');
  }

  private onHubHello(frame: HubFrame): Record<string, Object>[] {
    if ((frame.type ?? '') !== HUB_FRAME_HUB_HELLO) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '期望 hub_hello');
    }
    if (typeof frame.hubKey !== 'string' || typeof frame.hubId !== 'string' ||
      typeof frame.nonceH !== 'string' || typeof frame.ephKey !== 'string') {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '缺少 Hub hello 字段');
    }
    if (frame.deviceKey !== undefined) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'Hub hello 不应携带 deviceKey');
    }
    const rawProto: Object | undefined = frame.proto;
    const proto = parseHubProtocolVersion(rawProto);
    if (!proto.present) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'hub_hello 缺少协议版本');
    }
    if (!proto.valid) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'hub_hello 的协议版本非法');
    }
    if (proto.value !== HUB_PROTOCOL_MAJOR) {
      throw new HubProtocolException(
        HUB_ERROR_PROTOCOL_VERSION,
        '协议主版本不匹配：期望 ' + HUB_PROTOCOL_MAJOR.toString() + '，收到 ' + proto.value.toString()
      );
    }
    if (frame.purpose !== undefined && frame.purpose !== this.purpose) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '连接用途不匹配');
    }
    const hubId = frame.hubId as string;
    const hubKey = frame.hubKey as string;
    if (hubId !== this.hubId) {
      this.candidateHubIdValue = hubId;
      this.candidateHubKeyValue = hubKey;
      this.candidateKeyIdValue = typeof frame.keyId === 'string' ? frame.keyId : '';
      throw new HubProtocolException(
        HUB_ERROR_UNTRUSTED_PEER,
        'Hub hello 的 hubId 与本地 pin 不一致（主终端可能已更换，需要重新配对或确认新公钥）'
      );
    }
    if (hubKey !== this.hubPublicKey) {
      this.candidateHubIdValue = hubId;
      this.candidateHubKeyValue = hubKey;
      this.candidateKeyIdValue = typeof frame.keyId === 'string' ? frame.keyId : '';
      throw new HubProtocolException(
        HUB_ERROR_UNTRUSTED_PEER,
        'Hub 公钥与本地 pin 不一致（主终端可能已更换，需要重新配对或确认新公钥）'
      );
    }
    const rawEpoch: Object | undefined = frame.epoch;
    const epochDecision = evaluateHubEpoch(rawEpoch, this.lastSeenEpochValue, 0, 'hub_hello');
    if (!epochDecision.accepted) {
      throw new HubProtocolException(epochDecision.code, epochDecision.message);
    }
    if (epochDecision.kind !== HUB_EPOCH_KIND_ABSENT) {
      this.remoteEpochValue = epochDecision.epoch;
      this.epochKindValue = epochDecision.kind;
    }
    const nonceH = frame.nonceH as string;
    if (nonceH.length === 0) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'Hub hello 的 nonceH 为空');
    }
    if (nonceH === this.nonceD) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'Hub hello 复用了 Peer nonce');
    }
    if (typeof frame.ts !== 'number') {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'Hub hello 缺少时间戳');
    }
    const ts = frame.ts as number;
    if (Math.abs(Date.now() - ts) > this.clockSkewMs) {
      throw new HubProtocolException(HUB_ERROR_AUTH_FAILED, 'hub_hello 时间戳超出容差');
    }
    const ephH = frame.ephKey as string;
    const rawEphH = base64Decode(ephH);
    if (rawEphH.length !== 32) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'ephKey 长度非法');
    }
    this.nonceH = nonceH;
    this.tsH = ts;
    this.hubKey = hubKey;
    this.ephH = ephH;
    this.transcript = buildTranscript({
      v: HUB_PROTOCOL_MAJOR,
      hubId: this.hubId,
      deviceId: this.deviceId,
      nonceH: this.nonceH,
      nonceD: this.nonceD,
      tsH: this.tsH,
      tsD: this.tsD,
      purpose: this.purpose,
      hubKey: this.hubKey,
      deviceKey: this.deviceKey,
      ephH: this.ephH,
      ephD: this.ephD
    });
    this.phase = 1;
    const hello: Record<string, Object> = {
      'type': HUB_FRAME_HUB_HELLO,
      'v': HUB_FRAME_VERSION,
      'proto': HUB_PROTOCOL_MAJOR,
      'deviceId': this.deviceId,
      'keyId': this.identity.keyId,
      'deviceKey': this.deviceKey,
      'nonceD': this.nonceD,
      'ts': this.tsD,
      'profile': this.profile,
      'hubId': this.hubId,
      'purpose': this.purpose,
      'ephKey': this.ephD
    };
    return [hello];
  }

  private onHubAuth(frame: HubFrame): Record<string, Object>[] {
    if ((frame.type ?? '') !== HUB_FRAME_HUB_AUTH || frame.role !== 'hub') {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'Peer 期望 hub hub_auth');
    }
    if (typeof frame.sig !== 'string' || (frame.sig as string).length === 0) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'hub_auth 缺少签名');
    }
    const verified = HubIdentity.verifyString(
      this.transcript,
      frame.sig as string,
      this.hubPublicKey
    );
    if (!verified) {
      throw new HubProtocolException(HUB_ERROR_AUTH_FAILED, 'Hub 签名校验失败');
    }
    this.deriveKeys();
    const ownSig = this.identity.signString(this.transcript);
    this.phase = 2;
    const reply: Record<string, Object> = {
      'type': HUB_FRAME_HUB_AUTH,
      'v': HUB_FRAME_VERSION,
      'role': 'peer',
      'sig': ownSig,
      'keyId': this.identity.keyId
    };
    return [reply];
  }

  private onHubReady(frame: HubFrame): Record<string, Object>[] {
    if ((frame.type ?? '') !== HUB_FRAME_HUB_READY) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'Peer 期望 hub_ready');
    }
    if (frame.hubId !== this.hubId) {
      if (this.candidateHubIdValue.length === 0) {
        this.candidateHubIdValue = typeof frame.hubId === 'string' ? frame.hubId : '';
      }
      throw new HubProtocolException(HUB_ERROR_UNTRUSTED_PEER, 'hub_ready 的 hubId 与本机不一致');
    }
    const rawEpoch: Object | undefined = frame.epoch;
    const epochDecision = evaluateHubEpoch(
      rawEpoch,
      this.lastSeenEpochValue,
      this.remoteEpochValue,
      'hub_ready'
    );
    if (!epochDecision.accepted) {
      throw new HubProtocolException(epochDecision.code, epochDecision.message);
    }
    if (epochDecision.kind !== HUB_EPOCH_KIND_ABSENT && this.remoteEpochValue === 0) {
      this.remoteEpochValue = epochDecision.epoch;
      this.epochKindValue = epochDecision.kind;
    }
    if (typeof frame.sessionId !== 'string' || frame.sessionId.length === 0) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, 'hub_ready 缺少 sessionId');
    }
    const negotiated = frame.negotiated;
    if (negotiated !== undefined) {
      const cipher = negotiated['cipher'];
      if (typeof cipher === 'string' && cipher.length > 0 && cipher !== HUB_CIPHER_NAME) {
        throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '不支持的会话加密算法');
      }
    }
    const hubToPeer = this.pendingHubToPeer;
    const peerToHub = this.pendingPeerToHub;
    if (hubToPeer === null || peerToHub === null) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '尚未协商会话密钥');
    }
    this.sessionIdValue = frame.sessionId as string;
    this.sendKeyValue = peerToHub;
    this.receiveKeyValue = hubToPeer;
    this.pendingHubToPeer = null;
    this.pendingPeerToHub = null;
    this.phase = 3;
    this.completeFlag = true;
    return [];
  }

  private deriveKeys(): void {
    const ephemeral = this.ephemeral;
    if (ephemeral === null || ephemeral.privateKey === null) {
      throw new HubProtocolException(HUB_ERROR_BAD_FRAME, '临时密钥尚未生成');
    }
    const remoteEph = base64Decode(this.ephH);
    const shared = x25519SharedSecret(ephemeral.privateKey, remoteEph);
    const transcriptHash = sha256(utf8Bytes(this.transcript));
    const hubToPeer = hkdfSha256(
      shared,
      transcriptHash,
      'lgroup-hub-session-v1:h2p'
    );
    const peerToHub = hkdfSha256(
      shared,
      transcriptHash,
      'lgroup-hub-session-v1:p2h'
    );
    this.pendingHubToPeer = hubToPeer;
    this.pendingPeerToHub = peerToHub;
  }
}
