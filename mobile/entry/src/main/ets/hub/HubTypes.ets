import {
  DbConfirm,
  DbFileRef,
  DbInteraction,
  DbMember,
  DbMessage,
  DbMessageMeta,
  DbTaskCard,
  DbTaskProgress
} from '../common/DbTypes';
import { HUB_LAN_CLIENT_PORT, HUB_LAN_PATH, isValidHubId } from './HubPure';

export class HubProtocolException extends Error {
  code: string;

  constructor(code: string, message: string) {
    super(message);
    this.code = code;
  }
}

export interface DbTopic {
  id?: string;
  room?: string;
  name?: string;
  nameSource?: string;
  origin?: string;
  kind?: string;
  dialogMode?: string;
  instanceId?: string;
  appId?: string;
  actionId?: string;
  projectId?: string;
  scopeType?: string;
  scopeId?: string;
  appSessionId?: string;
  invokeArgs?: Record<string, Object>;
  status?: string;
  createdBy?: string;
  createdAt?: number;
  lastActiveAt?: number;
  seedSeq?: number;
  archivedAt?: number;
  participants?: string[];
}

/**
 * HubLink / relay / 业务帧的宽松解析形状（未知字段忽略，同主版本滚动升级）。
 */
export interface HubFrame {
  type?: string;
  v?: number;
  proto?: number;
  hubId?: string;
  hubKey?: string;
  nonceH?: string;
  ts?: number;
  purpose?: string;
  ephKey?: string;
  deviceId?: string;
  keyId?: string;
  deviceKey?: string;
  nonceD?: string;
  profile?: Record<string, Object>;
  role?: string;
  sig?: string;
  epoch?: number;
  sessionId?: string;
  resume?: boolean;
  seq?: number;
  heartbeatSec?: number;
  negotiated?: Record<string, Object>;
  code?: string;
  /** hub_error 的 message 为字符串；message/message_ack 的 message 为 DbMessage 对象。 */
  message?: Object;
  fatal?: boolean;
  sid?: string;
  dir?: string;
  nonce?: string;
  ciphertext?: string;
  mac?: string;
  peerId?: string;
  payload?: string;
  reqId?: string;
  id?: string;
  text?: string;
  room?: string;
  topicId?: string;
  senderId?: string;
  senderName?: string;
  senderAvatar?: string;
  kind?: string;
  createdAt?: number;
  updatedAt?: number;
  recalled?: boolean;
  confirm?: DbConfirm;
  file?: DbFileRef;
  card?: DbTaskCard;
  progress?: DbTaskProgress;
  meta?: DbMessageMeta;
  interaction?: DbInteraction;
  attachments?: DbFileRef[];
  from?: DbMember;
  messages?: DbMessage[];
  latestSeq?: number;
  hasMore?: boolean;
  historyHasMore?: boolean;
  topics?: DbTopic[];
  topic?: DbTopic;
  name?: string;
  includeArchived?: boolean;
  before?: number;
  afterSeq?: number;
  limit?: number;
  lastSeq?: number;
  approved?: boolean;
  confirmId?: string;
  resolvedBy?: string;
  botId?: string;
  taskId?: string;
  hubAttached?: boolean;
  peers?: string[];
  rev?: number;
  localSeq?: number;
  blobId?: string;
  size?: number;
  chunkSize?: number;
  index?: number;
  data?: string;
  last?: boolean;
  receivedBytes?: number;
  ok?: boolean;
  error?: string;
  reason?: string;
  attachmentId?: string;
  mime?: string;
  sha256?: string;
  cipherSize?: number;
  direction?: string;
  state?: string;
  key?: string;
  ticket?: Record<string, Object>;
  stagingEndpoint?: string;
  attachment?: Record<string, Object>;
  byId?: string;
  answer?: string;
  interactionId?: string;
  status?: string;
  answeredBy?: string;
  answeredAt?: number;
}

export class HubConfig {
  mode: string = 'cloud';
  hubId: string = '';
  hubPublicKey: string = '';
  hubKeyId: string = '';
  hubName: string = '';
  lanHost: string = '';
  lanPort: number = HUB_LAN_CLIENT_PORT;
  lanPath: string = HUB_LAN_PATH;
  relayUrl: string = '';
  relayToken: string = '';
  deviceId: string = '';
  deviceName: string = '鸿蒙手机';
  displayName: string = '';
  platform: string = 'harmonyos';
  accessToken: string = '';
  terminalId: string = '';
  terminalToken: string = '';
  lastSeenEpoch: number = 0;

  isHubMode(): boolean {
    return this.mode === 'hub';
  }
}

export interface HubHistorySink {
  onMessages(messages: DbMessage[], hasMore: boolean, latestSeq: number, topicId: string): void;
}

export function isValidHubConfig(config: HubConfig): boolean {
  if (!isValidHubId(config.hubId.trim())) {
    return false;
  }
  if (config.hubPublicKey.trim().length === 0) {
    return false;
  }
  if (config.lanHost.trim().length === 0 && config.relayUrl.trim().length === 0) {
    return false;
  }
  if (config.lanPort <= 0 || config.lanPort > 65535) {
    return false;
  }
  return true;
}
