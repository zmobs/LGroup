import { hilog } from '@kit.PerformanceAnalysisKit';
import { DB_APP_VERSION, DbFileRef, DbInteraction, DbMember, DbMessage } from '../common/DbTypes';
import { DbStore } from '../store/DbStore';
import { DbConnectionPolicy } from '../net/DbConnectionPolicy';
import {
  DbTopic,
  HubConfig,
  HubFrame,
  HubProtocolException
} from './HubTypes';
import {
  appendHubIdQuery,
  buildLanUrl,
  HUB_ERROR_UNTRUSTED_PEER,
  HUB_FRAME_HUB_ERROR,
  HUB_FRAME_RELAY_ATTACH,
  HUB_FRAME_RELAY_ENVELOPE,
  HUB_FRAME_VERSION,
  HUB_LAN_CLIENT_PORT,
  HUB_LAN_PATH,
  HUB_PROTOCOL_MAJOR,
  isValidHubId,
  normalizeRelayUrl
} from './HubPure';
import {
  base64Decode,
  base64Encode,
  HubIdentity,
  randomHex,
  utf8Bytes,
  utf8Text
} from './HubCrypto';
import { HubLinkSession } from './HubLinkSession';
import { HubBlobClient } from './HubBlobClient';
import { HubEpochBinding, HubKeyStore, HubIdentityRecord } from './HubKeyStore';
import { HubWs } from './HubWs';

const HUB_LINK_PURPOSE: string = 'lan';
const HUB_PENDING_CALL_TTL_MS: number = 20000;

class HubPendingCall {
  reqId: string;
  kind: string;
  targetId: string;
  submittedAt: number;

  constructor(reqId: string, kind: string, targetId: string, submittedAt: number) {
    this.reqId = reqId;
    this.kind = kind;
    this.targetId = targetId;
    this.submittedAt = submittedAt;
  }
}

class RelayEnvelopeState {
  hubId: string;
  peerId: string;
  sid: string;
  seq: number = 0;

  constructor(hubId: string, peerId: string, sid: string) {
    this.hubId = hubId;
    this.peerId = peerId;
    this.sid = sid;
  }

  wrap(frame: Record<string, Object>): Record<string, Object> {
    const q = this.seq;
    this.seq += 1;
    const payload = utf8Bytes(JSON.stringify(frame));
    const envelope: Record<string, Object> = {
      'type': HUB_FRAME_RELAY_ENVELOPE,
      'v': HUB_FRAME_VERSION,
      'hubId': this.hubId,
      'peerId': this.peerId,
      'sid': this.sid,
      'seq': q,
      'payload': base64Encode(payload)
    };
    return envelope;
  }
}

function parseFrame(text: string): HubFrame | null {
  try {
    const decoded = JSON.parse(text) as HubFrame;
    if (decoded === null || typeof decoded !== 'object') {
      return null;
    }
    return decoded;
  } catch (err) {
    return null;
  }
}

/**
 * 手机端 Primary Hub 客户端：一对已配对 Hub 的连接层。
 *
 * - 传输：LAN WebSocket（默认 `ws://host:48987/hub-link`）优先，失败时回退云端
 *   relay（`wss://.../api/hub/relay`，外层 `relay_envelope` 不透传业务语义）；
 * - 握手与加密：与 HubLinkSession.forPeer 对等（双向 pin、Ed25519 transcript 签名、
 *   X25519 ECDH + HKDF-SHA256、AES-256-GCM）；
 * - 业务帧：文本消息、历史、主题（按 design §6.1 的 chat_core 语义帧）。
 */
export class HubClient {
  config: HubConfig = new HubConfig();
  identity: HubIdentity = new HubIdentity();
  blob: HubBlobClient;

  onStatus: (state: string, transport: string, message: string) => void = () => {};
  onMessage: (message: DbMessage) => void = () => {};
  onHistory: (messages: DbMessage[], hasMore: boolean, latestSeq: number, topicId: string) => void = () => {};
  onTopics: (topics: DbTopic[]) => void = () => {};
  onTopic: (topic: DbTopic) => void = () => {};
  onAck: (id: string, seq: number, reqId: string) => void = () => {};
  onError: (message: string) => void = () => {};
  onInteractionResolved: (
    taskId: string,
    interactionId: string,
    status: string,
    answer: string,
    interaction: DbInteraction | undefined,
    reqId: string
  ) => void = () => {};
  onHubError: (code: string, message: string, fatal: boolean, reqId: string) => void = () => {};
  onEpoch: (
    remoteEpoch: number,
    lastSeenEpoch: number,
    previousLastSeenEpoch: number,
    kind: string
  ) => void = () => {};
  onPinMismatch: (
    candidateHubId: string,
    candidateHubKey: string,
    candidateKeyId: string,
    oldHubPublicKey: string,
    message: string
  ) => void = () => {};

  private policy: DbConnectionPolicy = new DbConnectionPolicy();
  private stateValue: string = 'idle';
  private transportValue: string = '';
  private session: HubLinkSession | null = null;
  private socket: HubWs | null = null;
  private stopped: boolean = true;
  private reconnectAttempt: number = 0;
  private reconnectTimer: number = -1;
  private delayResolver: (() => void) | null = null;
  private lastError: string = '';
  private keyStore: HubKeyStore | null = null;
  private storeRef: DbStore | null = null;
  private pendingCalls: Map<string, HubPendingCall> = new Map<string, HubPendingCall>();
  private lastSeenEpochValue: number = 0;
  private remoteEpochValue: number = 0;
  private epochHubIdValue: string = '';
  private pinBlocked: boolean = false;
  private pinCandidateHubId: string = '';
  private pinCandidateHubKey: string = '';
  private pinCandidateKeyId: string = '';
  private pinMismatchMessage: string = '';
  private pinOldHubPublicKey: string = '';
  private pinBackupHubId: string = '';
  private pinBackupHubPublicKey: string = '';
  private pinBackupHubKeyId: string = '';

  constructor() {
    this.blob = new HubBlobClient(
      (frame: Record<string, Object>): boolean => this.send(frame),
      (): string => this.transportValue,
      (): string => this.config.hubId.trim()
    );
  }

  async load(
    store: DbStore,
    fallbackDeviceId: string,
    deviceName: string,
    accessToken: string,
    terminalId: string,
    terminalToken: string
  ): Promise<void> {
    const cfg = this.config;
    const mode = await store.getString('hubMode');
    cfg.mode = mode.length > 0 ? mode : 'cloud';
    cfg.hubId = await store.getString('hubId');
    cfg.hubPublicKey = await store.getString('hubPublicKey');
    cfg.hubKeyId = await store.getString('hubKeyId');
    cfg.hubName = await store.getString('hubName');
    cfg.lanHost = await store.getString('hubLanHost');
    const port = await store.getNumber('hubLanPort');
    cfg.lanPort = port > 0 ? port : HUB_LAN_CLIENT_PORT;
    const path = await store.getString('hubLanPath');
    cfg.lanPath = path.length > 0 ? path : HUB_LAN_PATH;
    cfg.relayUrl = await store.getString('hubRelayUrl');
    cfg.relayToken = await store.getString('hubRelayToken');
    let deviceId = await store.getString('deviceId');
    if (deviceId.length === 0) {
      deviceId = fallbackDeviceId;
    }
    cfg.deviceId = deviceId;
    if (deviceName.length > 0) {
      cfg.deviceName = deviceName;
      cfg.displayName = deviceName;
    } else {
      const savedName = await store.getString('terminalName');
      cfg.deviceName = savedName.length > 0 ? savedName : '鸿蒙手机';
      cfg.displayName = cfg.deviceName;
    }
    cfg.accessToken = accessToken;
    cfg.terminalId = terminalId;
    cfg.terminalToken = terminalToken;
    this.storeRef = store;
    await this.loadOrCreateIdentity(store);
    await this.loadEpochState();
    this.pinBackupHubId = await store.getString('hubPinBackupHubId');
    this.pinBackupHubPublicKey = await store.getString('hubPinBackupHubPublicKey');
    this.pinBackupHubKeyId = await store.getString('hubPinBackupHubKeyId');
  }

  private async loadEpochState(): Promise<void> {
    const cfg = this.config;
    const hubId = cfg.hubId.trim();
    this.lastSeenEpochValue = 0;
    this.epochHubIdValue = hubId;
    cfg.lastSeenEpoch = 0;
    const keyStore = this.keyStore;
    if (keyStore === null || hubId.length === 0) {
      return;
    }
    const binding = await keyStore.loadEpochBinding();
    if (binding !== null && binding.isValid() && binding.hubId === hubId) {
      this.lastSeenEpochValue = binding.lastSeenEpoch;
      cfg.lastSeenEpoch = binding.lastSeenEpoch;
    }
  }

  private async persistEpochState(remoteEpoch: number): Promise<void> {
    const cfg = this.config;
    const hubId = cfg.hubId.trim();
    const keyStore = this.keyStore;
    if (hubId.length === 0 || remoteEpoch <= 0) {
      return;
    }
    this.lastSeenEpochValue = remoteEpoch;
    this.epochHubIdValue = hubId;
    cfg.lastSeenEpoch = remoteEpoch;
    if (keyStore === null) {
      return;
    }
    const binding = new HubEpochBinding();
    binding.hubId = hubId;
    binding.lastSeenEpoch = remoteEpoch;
    binding.updatedAt = Date.now();
    await keyStore.saveEpochBinding(binding);
  }

  private async loadOrCreateIdentity(store: DbStore): Promise<void> {
    const keyStore = new HubKeyStore(store);
    this.keyStore = keyStore;
    const record = await keyStore.load();
    if (record !== null) {
      try {
        this.identity = HubIdentity.fromSeeds(
          record.signingSeed,
          record.agreementSeed,
          record.signingPublic,
          record.agreementPublic
        );
        return;
      } catch (err) {
        hilog.warn(0x0000, 'HubClient', '设备密钥读取失败，将重新生成：%{public}s', '' + err);
      }
    }
    this.identity = HubIdentity.generate();
    await this.saveIdentity(keyStore);
  }

  private async saveIdentity(keyStore: HubKeyStore): Promise<void> {
    const record = new HubIdentityRecord();
    record.signingSeed = base64Encode(this.identity.signingSeed);
    record.agreementSeed = base64Encode(this.identity.agreementSeed);
    record.signingPublic = this.identity.signingPublicBase64;
    record.agreementPublic = this.identity.agreementPublicBase64;
    await keyStore.save(record);
  }

  async saveSettings(store: DbStore): Promise<void> {
    const cfg = this.config;
    const hubId = cfg.hubId.trim();
    if (hubId !== this.epochHubIdValue) {
      cfg.lastSeenEpoch = 0;
      this.lastSeenEpochValue = 0;
      this.epochHubIdValue = hubId;
    }
    await store.putString('hubMode', cfg.mode);
    await store.putString('hubId', cfg.hubId.trim());
    await store.putString('hubPublicKey', cfg.hubPublicKey.trim());
    await store.putString('hubKeyId', cfg.hubKeyId.trim());
    await store.putString('hubName', cfg.hubName.trim());
    await store.putString('hubLanHost', cfg.lanHost.trim());
    await store.putNumber('hubLanPort', cfg.lanPort);
    await store.putString('hubLanPath', cfg.lanPath.trim());
    await store.putString('hubRelayUrl', cfg.relayUrl.trim());
    await store.putString('hubRelayToken', cfg.relayToken.trim());
    let keyStore = this.keyStore;
    if (keyStore === null) {
      keyStore = new HubKeyStore(store);
      this.keyStore = keyStore;
    }
    await this.saveIdentity(keyStore);
    if (hubId.length > 0 && cfg.lastSeenEpoch > 0) {
      const binding = new HubEpochBinding();
      binding.hubId = hubId;
      binding.lastSeenEpoch = cfg.lastSeenEpoch;
      binding.updatedAt = Date.now();
      await keyStore.saveEpochBinding(binding);
    }
  }

  validateConfig(): string {
    const cfg = this.config;
    if (!isValidHubId(cfg.hubId.trim())) {
      return 'Hub ID 格式非法（仅允许字母、数字、. _ : -，最长 128 位）';
    }
    try {
      const keyBytes = base64Decode(cfg.hubPublicKey.trim());
      if (keyBytes.length !== 32) {
        return 'Hub 公钥必须是 32 字节 Ed25519 公钥（base64）';
      }
    } catch (err) {
      return 'Hub 公钥不是合法 base64';
    }
    if (cfg.lanHost.trim().length === 0 && cfg.relayUrl.trim().length === 0) {
      return '请至少填写 Hub 的 LAN 地址或 Relay 地址';
    }
    if (cfg.lanPort <= 0 || cfg.lanPort > 65535) {
      return 'LAN 端口非法';
    }
    return '';
  }

  get state(): string {
    return this.stateValue;
  }

  get transport(): string {
    return this.transportValue;
  }

  isReady(): boolean {
    return this.stateValue === 'ready' && this.session !== null;
  }

  get remoteEpoch(): number {
    return this.remoteEpochValue;
  }

  get lastSeenEpoch(): number {
    return this.lastSeenEpochValue;
  }

  get pinMismatchPending(): boolean {
    return this.pinBlocked;
  }

  get pinProbeHubId(): string {
    return this.pinCandidateHubId;
  }

  get pinProbeHubKey(): string {
    return this.pinCandidateHubKey;
  }

  get pinProbeKeyId(): string {
    return this.pinCandidateKeyId;
  }

  get pinMismatchText(): string {
    return this.pinMismatchMessage;
  }

  get pinBackupId(): string {
    return this.pinBackupHubId;
  }

  get pinBackupKey(): string {
    return this.pinBackupHubPublicKey;
  }

  get pinBackupKeyId(): string {
    return this.pinBackupHubKeyId;
  }

  start(): void {
    if (!this.stopped) {
      return;
    }
    this.stopped = false;
    this.reconnectAttempt = 0;
    this.lastError = '';
    this.pinBlocked = false;
    this.pinCandidateHubId = '';
    this.pinCandidateHubKey = '';
    this.pinCandidateKeyId = '';
    this.pinMismatchMessage = '';
    this.runLoop().catch((err: Error) => {
      this.onError(err.message);
    });
  }

  stop(): void {
    this.stopped = true;
    this.pendingCalls.clear();
    this.blob.onDisconnected('连接已停止');
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
    const resolveDelay = this.delayResolver;
    this.delayResolver = null;
    if (resolveDelay !== null) {
      resolveDelay();
    }
    const session = this.session;
    this.session = null;
    if (session !== null) {
      session.close();
    }
    const socket = this.socket;
    this.socket = null;
    if (socket !== null) {
      socket.close();
    }
    this.stateValue = 'idle';
    this.transportValue = '';
  }

  /** 手动确认新主终端公钥：校验与本次候选公钥一致、备份旧配置、更新 pin 并持久化（不自动 start）。 */
  async confirmPinChange(
    newHubPublicKey: string,
    newHubId: string = '',
    newHubKeyId: string = ''
  ): Promise<string> {
    const store = this.storeRef;
    if (store === null) {
      return '设置存储尚未初始化';
    }
    const cfg = this.config;
    const key = newHubPublicKey.trim();
    try {
      const keyBytes = base64Decode(key);
      if (keyBytes.length !== 32) {
        return '新主终端公钥必须是 32 字节 Ed25519 公钥（base64）';
      }
    } catch (err) {
      return '新主终端公钥不是合法 base64';
    }
    const candidate = this.pinCandidateHubKey.trim();
    if (candidate.length > 0 && key !== candidate) {
      return '输入公钥与本次握手观察到的新主终端公钥不一致，已拒绝更新';
    }
    let nextHubId = newHubId.trim();
    if (nextHubId.length === 0) {
      nextHubId = this.pinCandidateHubId.trim().length > 0
        ? this.pinCandidateHubId.trim()
        : cfg.hubId.trim();
    }
    if (!isValidHubId(nextHubId)) {
      return 'Hub ID 格式非法';
    }
    this.pinBackupHubId = cfg.hubId.trim();
    this.pinBackupHubPublicKey = cfg.hubPublicKey.trim();
    this.pinBackupHubKeyId = cfg.hubKeyId.trim();
    await store.putString('hubPinBackupHubId', this.pinBackupHubId);
    await store.putString('hubPinBackupHubPublicKey', this.pinBackupHubPublicKey);
    await store.putString('hubPinBackupHubKeyId', this.pinBackupHubKeyId);
    cfg.hubId = nextHubId;
    cfg.hubPublicKey = key;
    cfg.hubKeyId = newHubKeyId.trim().length > 0
      ? newHubKeyId.trim()
      : this.pinCandidateKeyId.trim();
    await this.saveSettings(store);
    this.clearPinMismatchState();
    this.stop();
    return '';
  }

  /** 重新配对：清空当前 pin 公钥并保留/切换到候选 Hub ID，等待用户填写新公钥后保存。 */
  async beginRepairPin(): Promise<void> {
    const store = this.storeRef;
    const cfg = this.config;
    const candidateHubId = this.pinCandidateHubId.trim();
    if (isValidHubId(candidateHubId)) {
      cfg.hubId = candidateHubId;
    }
    cfg.hubPublicKey = '';
    cfg.hubKeyId = '';
    this.clearPinMismatchState();
    this.stop();
    if (store !== null) {
      await this.saveSettings(store);
    }
  }

  cancelPinMismatch(): void {
    this.clearPinMismatchState();
  }

  async restorePinBackup(): Promise<string> {
    const store = this.storeRef;
    if (store === null) {
      return '设置存储尚未初始化';
    }
    const backupKey = this.pinBackupHubPublicKey.trim();
    if (backupKey.length === 0) {
      return '没有旧主终端公钥备份';
    }
    try {
      const keyBytes = base64Decode(backupKey);
      if (keyBytes.length !== 32) {
        return '旧主终端公钥备份已损坏';
      }
    } catch (err) {
      return '旧主终端公钥备份已损坏';
    }
    const cfg = this.config;
    if (isValidHubId(this.pinBackupHubId.trim())) {
      cfg.hubId = this.pinBackupHubId.trim();
    }
    cfg.hubPublicKey = backupKey;
    cfg.hubKeyId = this.pinBackupHubKeyId.trim();
    await this.saveSettings(store);
    await store.remove('hubPinBackupHubId');
    await store.remove('hubPinBackupHubPublicKey');
    await store.remove('hubPinBackupHubKeyId');
    this.pinBackupHubId = '';
    this.pinBackupHubPublicKey = '';
    this.pinBackupHubKeyId = '';
    this.clearPinMismatchState();
    this.stop();
    return '';
  }

  private clearPinMismatchState(): void {
    this.pinBlocked = false;
    this.pinCandidateHubId = '';
    this.pinCandidateHubKey = '';
    this.pinCandidateKeyId = '';
    this.pinMismatchMessage = '';
    this.pinOldHubPublicKey = '';
  }

  private isPinCandidateMismatch(session: HubLinkSession): boolean {
    const candidateKey = session.candidateHubKey.trim();
    const candidateHubId = session.candidateHubId.trim();
    const cfg = this.config;
    if (candidateKey.length === 0) {
      return false;
    }
    if (candidateKey !== cfg.hubPublicKey.trim()) {
      return true;
    }
    return candidateHubId.length > 0 && candidateHubId !== cfg.hubId.trim();
  }

  private markPinMismatch(session: HubLinkSession, message: string): void {
    const cfg = this.config;
    this.pinBlocked = true;
    this.pinCandidateHubId = session.candidateHubId;
    this.pinCandidateHubKey = session.candidateHubKey;
    this.pinCandidateKeyId = session.candidateKeyId;
    this.pinMismatchMessage = message;
    this.pinOldHubPublicKey = cfg.hubPublicKey.trim();
    this.onPinMismatch(
      this.pinCandidateHubId,
      this.pinCandidateHubKey,
      this.pinCandidateKeyId,
      this.pinOldHubPublicKey,
      message
    );
  }

  sendMessage(text: string, id: string, room: string, topicId: string): boolean {
    const cfg = this.config;
    const frame: Record<string, Object> = {
      'type': 'message',
      'id': id,
      'text': text,
      'room': room.length > 0 ? room : 'lobby',
      'senderId': cfg.deviceId,
      'senderName': cfg.displayName.length > 0 ? cfg.displayName : cfg.deviceName,
      'createdAt': Date.now(),
      'reqId': id
    };
    if (topicId.length > 0) {
      frame['topicId'] = topicId;
    }
    return this.send(frame);
  }

  sendFileMessage(
    text: string,
    id: string,
    room: string,
    topicId: string,
    file: DbFileRef
  ): boolean {
    const cfg = this.config;
    const fileRecord: Record<string, Object> = {
      'id': file.id ?? '',
      'name': file.name ?? 'file',
      'size': file.size ?? 0,
      'contentType': file.contentType ?? '',
      'url': file.url ?? ''
    };
    const sha = file.sha256 ?? '';
    if (sha.length > 0) {
      fileRecord['sha256'] = sha;
    }
    const frame: Record<string, Object> = {
      'type': 'message',
      'id': id,
      'kind': 'file',
      'text': text,
      'room': room.length > 0 ? room : 'lobby',
      'senderId': cfg.deviceId,
      'senderName': cfg.displayName.length > 0 ? cfg.displayName : cfg.deviceName,
      'createdAt': Date.now(),
      'reqId': id,
      'file': fileRecord
    };
    if (topicId.length > 0) {
      frame['topicId'] = topicId;
    }
    return this.send(frame);
  }

  requestHistory(
    room: string,
    topicId: string,
    before: number,
    afterSeq: number,
    limit: number
  ): boolean {
    const frame: Record<string, Object> = {
      'type': 'history',
      'room': room.length > 0 ? room : 'lobby'
    };
    if (topicId.length > 0) {
      frame['topicId'] = topicId;
    }
    if (before > 0) {
      frame['before'] = before;
    }
    if (afterSeq > 0) {
      frame['afterSeq'] = afterSeq;
    }
    frame['limit'] = limit > 0 ? limit : 50;
    return this.send(frame);
  }

  requestTopics(includeArchived: boolean): boolean {
    const frame: Record<string, Object> = {
      'type': 'topic_list',
      'includeArchived': includeArchived
    };
    return this.send(frame);
  }

  createTopic(name: string, room: string, reqId: string): boolean {
    const frame: Record<string, Object> = {
      'type': 'topic_create',
      'name': name,
      'room': room.length > 0 ? room : 'lobby',
      'createdBy': this.config.deviceId,
      'reqId': reqId
    };
    return this.send(frame);
  }

  sendRead(lastSeq: number, room: string, topicId: string): boolean {
    const frame: Record<string, Object> = {
      'type': 'read',
      'lastSeq': lastSeq,
      'room': room.length > 0 ? room : 'lobby'
    };
    if (topicId.length > 0) {
      frame['topicId'] = topicId;
    }
    return this.send(frame);
  }

  respondConfirm(
    confirmId: string,
    approved: boolean,
    botId: string = '',
    reqId: string = ''
  ): boolean {
    const frame: Record<string, Object> = {
      'type': 'bot_confirm_response',
      'id': confirmId,
      'confirmId': confirmId,
      'approved': approved,
      'resolvedBy': this.config.deviceId
    };
    if (botId.length > 0) {
      frame['botId'] = botId;
    }
    const trimmedReqId = reqId.trim();
    if (trimmedReqId.length > 0) {
      frame['reqId'] = trimmedReqId;
    }
    const sent = this.send(frame);
    if (sent && trimmedReqId.length > 0) {
      this.rememberPendingCall(trimmedReqId, 'confirm', confirmId.trim());
    }
    return sent;
  }

  sendInteractionResponse(
    taskId: string,
    interactionId: string,
    answer: string,
    reqId: string = ''
  ): boolean {
    if (interactionId.trim().length === 0 || answer.trim().length === 0) {
      return false;
    }
    const frame: Record<string, Object> = {
      'type': 'bot_task_input',
      'taskId': taskId.trim(),
      'interactionId': interactionId.trim(),
      'answer': answer.trim(),
      'byId': this.config.deviceId,
      'id': interactionId.trim()
    };
    const trimmedReqId = reqId.trim();
    if (trimmedReqId.length > 0) {
      frame['reqId'] = trimmedReqId;
    }
    const sent = this.send(frame);
    if (sent && trimmedReqId.length > 0) {
      this.rememberPendingCall(trimmedReqId, 'interaction', interactionId.trim());
    }
    return sent;
  }

  private rememberPendingCall(reqId: string, kind: string, targetId: string): void {
    this.prunePendingCalls();
    this.pendingCalls.set(reqId, new HubPendingCall(reqId, kind, targetId, Date.now()));
  }

  private prunePendingCalls(): void {
    const now = Date.now();
    const expired: string[] = [];
    this.pendingCalls.forEach((pending: HubPendingCall, key: string) => {
      if (now - pending.submittedAt > HUB_PENDING_CALL_TTL_MS) {
        expired.push(key);
      }
    });
    for (let i = 0; i < expired.length; i++) {
      this.pendingCalls.delete(expired[i]);
    }
  }

  private clearPendingCallByReqId(reqId: string): void {
    if (reqId.length > 0) {
      this.pendingCalls.delete(reqId);
    }
  }

  private clearPendingCallByTarget(kind: string, targetId: string): void {
    if (targetId.length === 0) {
      return;
    }
    const matched: string[] = [];
    this.pendingCalls.forEach((pending: HubPendingCall, key: string) => {
      if (pending.kind === kind && pending.targetId === targetId) {
        matched.push(key);
      }
    });
    for (let i = 0; i < matched.length; i++) {
      this.pendingCalls.delete(matched[i]);
    }
  }

  private latestPendingReqId(): string {
    this.prunePendingCalls();
    let latestReqId = '';
    let latestAt = -1;
    this.pendingCalls.forEach((pending: HubPendingCall, key: string) => {
      if (pending.submittedAt > latestAt) {
        latestAt = pending.submittedAt;
        latestReqId = key;
      }
    });
    return latestReqId;
  }

  private clearPendingCallFromMessage(message: DbMessage): void {
    const meta = message.meta;
    const confirm = message.confirm !== undefined
      ? message.confirm
      : (meta !== undefined ? meta.confirm : undefined);
    if (confirm === undefined) {
      return;
    }
    const status = (confirm.status ?? '').trim().toLowerCase();
    if (status === 'pending' || status.length === 0) {
      return;
    }
    let confirmId = (meta !== undefined ? (meta.confirmationId ?? '') : '').trim();
    if (confirmId.length === 0) {
      confirmId = (confirm.confirmationId ?? '').trim();
    }
    if (confirmId.length === 0) {
      confirmId = (message.id ?? '').trim();
    }
    this.clearPendingCallByTarget('confirm', confirmId);
  }

  send(frame: Record<string, Object>): boolean {
    const session = this.session;
    if (session === null || !session.isReady) {
      return false;
    }
    return session.send(frame);
  }

  private emitStatus(state: string, transport: string, message: string): void {
    this.onStatus(state, transport, message);
  }

  private async runLoop(): Promise<void> {
    while (!this.stopped) {
      this.stateValue = 'connecting';
      this.transportValue = '';
      this.emitStatus('connecting', '', '');
      const linked = await this.connectOnce();
      if (this.stopped) {
        break;
      }
      if (linked === null) {
        if (this.pinBlocked) {
          this.stateValue = 'pin_mismatch';
          this.emitStatus(
            'pin_mismatch',
            '',
            this.pinMismatchMessage.length > 0
              ? this.pinMismatchMessage
              : '主终端可能已更换，需要重新配对或确认新公钥'
          );
          break;
        }
        this.stateValue = 'closed';
        this.reconnectAttempt += 1;
        this.emitStatus('closed', '', this.lastError.length > 0 ? this.lastError : '连接失败');
        await this.sleep(this.policy.delayForAttempt(this.reconnectAttempt - 1));
        continue;
      }
      this.reconnectAttempt = 0;
      this.stateValue = 'ready';
      this.emitStatus('ready', this.transportValue, '');
      await this.applyRemoteEpoch(linked);
      await linked.waitDone();
      if (this.stopped) {
        break;
      }
      const lostTransport = this.transportValue;
      this.session = null;
      this.socket = null;
      this.blob.onDisconnected('链路已断开');
      this.pendingCalls.clear();
      this.stateValue = 'closed';
      this.emitStatus('closed', lostTransport, '链路已断开');
      this.reconnectAttempt += 1;
      await this.sleep(this.policy.delayForAttempt(this.reconnectAttempt - 1));
    }
    if (!this.pinBlocked) {
      this.stateValue = 'idle';
    }
  }

  private async applyRemoteEpoch(session: HubLinkSession): Promise<void> {
    const remote = session.remoteEpoch;
    this.remoteEpochValue = remote;
    const previous = this.lastSeenEpochValue;
    if (remote <= 0) {
      this.onEpoch(0, previous, previous, session.epochKind);
      return;
    }
    if (remote > previous) {
      await this.persistEpochState(remote);
      this.onEpoch(remote, remote, previous, session.epochKind);
      return;
    }
    this.onEpoch(remote, previous, previous, session.epochKind);
  }

  private sleep(ms: number): Promise<void> {
    if (this.stopped) {
      return Promise.resolve();
    }
    return new Promise<void>((resolve: () => void) => {
      this.delayResolver = resolve;
      this.reconnectTimer = setTimeout(() => {
        this.reconnectTimer = -1;
        this.delayResolver = null;
        resolve();
      }, ms);
    });
  }

  private async connectOnce(): Promise<HubLinkSession | null> {
    this.lastError = '';
    const lan = await this.tryLan();
    if (lan !== null) {
      return lan;
    }
    if (this.stopped || this.pinBlocked) {
      return null;
    }
    const relay = await this.tryRelay();
    if (relay !== null) {
      return relay;
    }
    return null;
  }

  private profile(): Record<string, Object> {
    const caps: string[] = [];
    const profile: Record<string, Object> = {
      'name': this.config.deviceName,
      'platform': 'harmonyos',
      'kind': 'mobile',
      'version': DB_APP_VERSION,
      'capabilities': caps
    };
    return profile;
  }

  private async tryLan(): Promise<HubLinkSession | null> {
    const host = this.config.lanHost.trim();
    if (host.length === 0) {
      return null;
    }
    const url = buildLanUrl(host, this.config.lanPort, this.config.lanPath);
    const ws = new HubWs();
    const opened = await ws.open(url, undefined, 5000);
    if (!opened) {
      ws.close();
      this.lastError = 'LAN 连接失败：' + url;
      return null;
    }
    const session = this.handshakeOver(ws, 'lan', url);
    const ready = await session.waitReady(10000);
    if (!ready) {
      ws.close();
      session.close();
      const err = session.lastError;
      if (err !== null) {
        this.lastError = 'LAN 握手失败：' + err.code + ' ' + err.message;
        if (err.code === HUB_ERROR_UNTRUSTED_PEER && this.isPinCandidateMismatch(session)) {
          this.markPinMismatch(
            session,
            '主终端可能已更换，需要重新配对或确认新公钥：' + err.message
          );
        }
      } else {
        this.lastError = 'LAN 握手超时：' + url;
      }
      return null;
    }
    this.session = session;
    this.socket = ws;
    this.transportValue = 'lan';
    return session;
  }

  private async tryRelay(): Promise<HubLinkSession | null> {
    const base = normalizeRelayUrl(this.config.relayUrl);
    if (base.length === 0) {
      if (this.lastError.length === 0) {
        this.lastError = '未配置 Hub 地址';
      }
      return null;
    }
    const url = appendHubIdQuery(base, this.config.hubId.trim());
    const headers = this.buildRelayHeaders();
    const ws = new HubWs();
    const opened = await ws.open(url, headers, 8000);
    if (!opened) {
      ws.close();
      this.lastError = 'Relay 连接失败：' + url;
      return null;
    }
    const attach: Record<string, Object> = {
      'type': HUB_FRAME_RELAY_ATTACH,
      'v': HUB_FRAME_VERSION,
      'role': 'client',
      'hubId': this.config.hubId.trim(),
      'peerId': this.config.deviceId,
      'deviceId': this.config.deviceId
    };
    if (!ws.send(JSON.stringify(attach))) {
      ws.close();
      this.lastError = 'Relay attach 发送失败';
      return null;
    }
    const sid = 'sid_' + this.config.deviceId + '_' + randomHex(4);
    const session = this.handshakeOver(ws, 'relay', sid);
    const ready = await session.waitReady(10000);
    if (!ready) {
      ws.close();
      session.close();
      const err = session.lastError;
      if (err !== null) {
        this.lastError = 'Relay 握手失败：' + err.code + ' ' + err.message;
        if (err.code === HUB_ERROR_UNTRUSTED_PEER && this.isPinCandidateMismatch(session)) {
          this.markPinMismatch(
            session,
            '主终端可能已更换，需要重新配对或确认新公钥：' + err.message
          );
        }
      } else {
        this.lastError = 'Relay 握手超时（Hub 可能未连中继）：' + url;
      }
      return null;
    }
    this.session = session;
    this.socket = ws;
    this.transportValue = 'relay';
    return session;
  }

  private buildRelayHeaders(): Record<string, string> | undefined {
    const headers: Record<string, string> = {};
    let hasHeader = false;
    const cfg = this.config;
    if (cfg.terminalId.trim().length > 0 && cfg.terminalToken.trim().length > 0) {
      headers['x-terminal-id'] = cfg.terminalId.trim();
      headers['x-terminal-token'] = cfg.terminalToken.trim();
      hasHeader = true;
    }
    const bearer = cfg.relayToken.trim().length > 0
      ? cfg.relayToken.trim()
      : cfg.accessToken.trim();
    if (bearer.length > 0) {
      headers['Authorization'] = 'Bearer ' + bearer;
      hasHeader = true;
    }
    return hasHeader ? headers : undefined;
  }

  private handshakeOver(
    ws: HubWs,
    transport: string,
    relayOrUrl: string
  ): HubLinkSession {
    const relayState = transport === 'relay'
      ? new RelayEnvelopeState(
          this.config.hubId.trim(),
          this.config.deviceId,
          relayOrUrl
        )
      : null;
    const session = new HubLinkSession(
      this.identity,
      this.config.hubId.trim(),
      this.config.hubPublicKey.trim(),
      this.config.deviceId,
      HUB_LINK_PURPOSE,
      this.profile(),
      (frame: Record<string, Object>) => {
        if (relayState === null) {
          ws.send(JSON.stringify(frame));
          return;
        }
        const envelope = relayState.wrap(frame);
        ws.send(JSON.stringify(envelope));
      },
      this.config.lastSeenEpoch
    );
    session.onFrame = (frame: HubFrame) => {
      this.handleBusinessFrame(frame);
    };
    session.onError = (error: HubProtocolException) => {
      this.lastError = error.code + ': ' + error.message;
    };
    ws.onText = (text: string) => {
      const outer = parseFrame(text);
      if (outer === null) {
        return;
      }
      if (relayState === null) {
        session.handleIncoming(outer);
        return;
      }
      this.handleRelayInbound(outer, session);
    };
    ws.onClose = (reason: string) => {
      session.notifyClosed(reason);
    };
    session.start();
    return session;
  }

  private handleRelayInbound(frame: HubFrame, session: HubLinkSession): void {
    const type = frame.type ?? '';
    if (type === HUB_FRAME_HUB_ERROR) {
      session.handleIncoming(frame);
      return;
    }
    if (type !== HUB_FRAME_RELAY_ENVELOPE) {
      return;
    }
    const hubId = frame.hubId ?? '';
    if (hubId !== this.config.hubId.trim()) {
      return;
    }
    const peerId = frame.peerId ?? '';
    if (peerId.length > 0 && peerId !== this.config.deviceId) {
      return;
    }
    if (typeof frame.payload !== 'string') {
      return;
    }
    let inner: HubFrame | null = null;
    try {
      const bytes = base64Decode(frame.payload as string);
      inner = parseFrame(utf8Text(bytes));
    } catch (err) {
      return;
    }
    if (inner === null) {
      return;
    }
    session.handleIncoming(inner);
  }

  private handleBusinessFrame(frame: HubFrame): void {
    if (this.blob.handleFrame(frame)) {
      return;
    }
    const type = frame.type ?? '';
    if (type === HUB_FRAME_HUB_ERROR) {
      const code = frame.code ?? 'bad_frame';
      const errorMessage = typeof frame.message === 'string' ? frame.message : '';
      const fatal = frame.fatal === true;
      let reqId = (frame.reqId ?? '').trim();
      if (reqId.length > 0) {
        this.clearPendingCallByReqId(reqId);
      } else if (!fatal) {
        const normalized = code.trim().toLowerCase();
        const requestScoped = normalized === 'not_found' || normalized === 'invalid_args' ||
          normalized === 'bad_frame';
        if (requestScoped) {
          reqId = this.latestPendingReqId();
          if (reqId.length > 0) {
            this.clearPendingCallByReqId(reqId);
          }
        }
      }
      this.onHubError(code, errorMessage, fatal, reqId);
      return;
    }
    if (type === 'interaction_resolved') {
      const interaction = frame.interaction;
      let interactionId = (frame.interactionId ?? '').trim();
      if (interactionId.length === 0 && interaction !== undefined) {
        interactionId = (interaction.interactionId ?? '').trim();
      }
      if (interactionId.length === 0) {
        interactionId = (frame.id ?? '').trim();
      }
      const status = (frame.status ?? '').trim().length > 0
        ? (frame.status ?? '')
        : (interaction !== undefined ? (interaction.status ?? '') : '');
      const answer = (frame.answer ?? '').trim().length > 0
        ? (frame.answer ?? '')
        : (interaction !== undefined ? (interaction.answer ?? '') : '');
      const resolvedReqId = (frame.reqId ?? '').trim();
      this.clearPendingCallByReqId(resolvedReqId);
      this.clearPendingCallByTarget('interaction', interactionId);
      this.onInteractionResolved(
        (frame.taskId ?? '').trim(),
        interactionId,
        status,
        answer,
        interaction,
        resolvedReqId
      );
      return;
    }
    if (type === 'message' || type === 'message_update') {
      const message = this.messageFromFrame(frame);
      if (message !== null) {
        this.clearPendingCallFromMessage(message);
        this.onMessage(message);
      }
      return;
    }
    if (type === 'message_ack') {
      const ackMessage = this.frameMessage(frame);
      const id = frame.id ?? (ackMessage !== null ? (ackMessage.id ?? '') : '');
      const seq = frame.seq ?? 0;
      const reqId = frame.reqId ?? '';
      this.onAck(id, seq, reqId);
      if (ackMessage !== null) {
        this.onMessage(ackMessage);
      }
      return;
    }
    if (type === 'history') {
      const rawMessages = frame.messages ?? [];
      const messages: DbMessage[] = [];
      for (let i = 0; i < rawMessages.length; i++) {
        messages.push(this.normalizeMessage(rawMessages[i]));
      }
      const hasMore = frame.hasMore === true || frame.historyHasMore === true;
      this.onHistory(messages, hasMore, frame.latestSeq ?? 0, frame.topicId ?? '');
      return;
    }
    if (type === 'topic_list' || type === 'topics_updated') {
      this.onTopics(frame.topics ?? []);
      return;
    }
    if (type === 'topic_created' || type === 'topic_renamed' || type === 'topic_updated') {
      if (frame.topic !== undefined) {
        this.onTopic(frame.topic);
      } else if (frame.topics !== undefined) {
        this.onTopics(frame.topics);
      }
      return;
    }
  }

  private frameMessage(frame: HubFrame): DbMessage | null {
    if (frame.message === undefined) {
      return null;
    }
    if (typeof frame.message !== 'object') {
      return null;
    }
    return this.normalizeMessage(frame.message as DbMessage);
  }

  private normalizeMessage(message: DbMessage): DbMessage {
    if (message.confirm === undefined && message.meta !== undefined &&
      message.meta.confirm !== undefined) {
      message.confirm = message.meta.confirm;
    }
    if (message.kind === undefined || message.kind.length === 0) {
      if (message.progress !== undefined) {
        message.kind = 'bot';
      } else if (message.interaction !== undefined) {
        message.kind = 'interaction';
      } else if (message.confirm !== undefined) {
        message.kind = 'confirm';
      } else if (message.file !== undefined) {
        message.kind = 'file';
      } else {
        message.kind = 'text';
      }
    }
    return message;
  }

  private messageFromFrame(frame: HubFrame): DbMessage | null {
    const nested = this.frameMessage(frame);
    if (nested !== null) {
      return nested;
    }
    if (frame.id === undefined && frame.text === undefined) {
      return null;
    }
    const from: DbMember = frame.from !== undefined
      ? frame.from
      : {
          'id': frame.senderId ?? '',
          'name': frame.senderName ?? ''
        };
    const message: DbMessage = {
      'id': frame.id ?? '',
      'room': frame.room ?? 'lobby',
      'from': from,
      'kind': frame.kind ?? 'text',
      'text': frame.text ?? '',
      'createdAt': frame.createdAt ?? Date.now(),
      'seq': frame.seq ?? 0,
      'topicId': frame.topicId ?? '',
      'recalled': frame.recalled === true
    };
    if (frame.confirm !== undefined) {
      message.confirm = frame.confirm;
    }
    if (frame.file !== undefined) {
      message.file = frame.file;
    }
    if (frame.card !== undefined) {
      message.card = frame.card;
    }
    if (frame.progress !== undefined) {
      message.progress = frame.progress;
    }
    if (frame.meta !== undefined) {
      message.meta = frame.meta;
    }
    if (frame.interaction !== undefined) {
      message.interaction = frame.interaction;
    }
    if (frame.attachments !== undefined) {
      message.attachments = frame.attachments;
    }
    if (frame.updatedAt !== undefined) {
      message.updatedAt = frame.updatedAt;
    }
    if (frame.rev !== undefined) {
      message.rev = frame.rev;
    }
    return this.normalizeMessage(message);
  }
}
