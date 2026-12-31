/**
 * HubLink 纯逻辑工具（不依赖任何 @kit 模块，供本地纯逻辑测试直接引用）。
 *
 * 协议对齐 core/hub_core/lib/src/link/hub_handshake.dart 与
 * core/chat_core/lib/src/hub_protocol.dart。
 */

export const HUB_PROTOCOL_MAJOR: number = 1;
export const HUB_FRAME_VERSION: number = 1;
export const HUB_LAN_CLIENT_PORT: number = 48987;
export const HUB_LAN_PATH: string = '/hub-link';
export const HUB_HEARTBEAT_SECONDS: number = 20;

export const HUB_CIPHER_NAME: string = 'aes-256-gcm';

export const HUB_FRAME_HUB_HELLO: string = 'hub_hello';
export const HUB_FRAME_HUB_AUTH: string = 'hub_auth';
export const HUB_FRAME_HUB_READY: string = 'hub_ready';
export const HUB_FRAME_HUB_ERROR: string = 'hub_error';
export const HUB_FRAME_HUB_ENCRYPTED: string = 'hub_encrypted';

export const HUB_FRAME_RELAY_ATTACH: string = 'relay_attach';
export const HUB_FRAME_RELAY_ENVELOPE: string = 'relay_envelope';
export const HUB_FRAME_RELAY_PEER_STATE: string = 'relay_peer_state';
export const HUB_FRAME_RELAY_PEER_JOINED: string = 'relay_peer_joined';
export const HUB_FRAME_RELAY_PEER_LEFT: string = 'relay_peer_left';
export const HUB_FRAME_RELAY_PEER_OFFLINE: string = 'relay_peer_offline';

export const HUB_ERROR_PROTOCOL_VERSION: string = 'protocol_version';
export const HUB_ERROR_BAD_FRAME: string = 'bad_frame';
export const HUB_ERROR_UNTRUSTED_PEER: string = 'untrusted_peer';
export const HUB_ERROR_AUTH_FAILED: string = 'auth_failed';

export interface HubTranscriptInput {
  v: number;
  hubId: string;
  deviceId: string;
  nonceH: string;
  nonceD: string;
  tsH: number;
  tsD: number;
  purpose: string;
  hubKey: string;
  deviceKey: string;
  ephH: string;
  ephD: string;
}

/**
 * 握手 transcript 的规范化 JSON 串。
 * 字段顺序必须与 Dart `_buildTranscript` 完全一致，否则双方签名不一致。
 */
export function buildTranscript(input: HubTranscriptInput): string {
  const ordered: HubTranscriptInput = {
    v: input.v,
    hubId: input.hubId,
    deviceId: input.deviceId,
    nonceH: input.nonceH,
    nonceD: input.nonceD,
    tsH: input.tsH,
    tsD: input.tsD,
    purpose: input.purpose,
    hubKey: input.hubKey,
    deviceKey: input.deviceKey,
    ephH: input.ephH,
    ephD: input.ephD
  };
  return JSON.stringify(ordered);
}

function writeUint32BE(target: Uint8Array, offset: number, value: number): void {
  target[offset] = Math.floor(value / 16777216) % 256;
  target[offset + 1] = Math.floor(value / 65536) % 256;
  target[offset + 2] = Math.floor(value / 256) % 256;
  target[offset + 3] = value % 256;
}

/**
 * 会话帧确定性 nonce：前缀 `LGH1` + 64 位大端 seq（与 Dart `HubSessionCipher._nonceFor` 一致）。
 */
export function buildGcmNonce(seq: number): Uint8Array {
  const nonce = new Uint8Array(12);
  nonce[0] = 0x4c;
  nonce[1] = 0x47;
  nonce[2] = 0x48;
  nonce[3] = 0x31;
  const hi = Math.floor(seq / 4294967296);
  const lo = seq - hi * 4294967296;
  writeUint32BE(nonce, 4, hi);
  writeUint32BE(nonce, 8, lo);
  return nonce;
}

export function buildSessionAad(sessionId: string, dir: string, seq: number): string {
  return sessionId + '|' + dir + '|' + seq.toString();
}

export function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) {
    return false;
  }
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff === 0;
}

export function isValidHubId(value: string): boolean {
  if (value.length === 0 || value.length > 128) {
    return false;
  }
  const pattern = /^[A-Za-z0-9._:-]+$/;
  return pattern.test(value);
}

/**
 * 把用户输入的 relay 地址规范化成 `/api/hub/relay` 的 ws/wss 地址。
 * 支持 `wss://host/api/hub/relay`、`https://host`、`host`。
 */
export function normalizeRelayUrl(raw: string): string {
  let value = raw.trim();
  if (value.length === 0) {
    return '';
  }
  if (value.startsWith('http://')) {
    value = 'ws://' + value.substring(7);
  } else if (value.startsWith('https://')) {
    value = 'wss://' + value.substring(8);
  } else if (!value.startsWith('ws://') && !value.startsWith('wss://')) {
    value = 'wss://' + value;
  }
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  const schemeEnd = value.indexOf('://');
  const pathStart = value.indexOf('/', schemeEnd + 3);
  if (pathStart < 0) {
    value = value + '/api/hub/relay';
  }
  return value;
}

export function appendHubIdQuery(url: string, hubId: string): string {
  const sep = url.indexOf('?') >= 0 ? '&' : '?';
  return url + sep + 'hubId=' + encodeURIComponent(hubId);
}

/**
 * 拼 LAN 地址：默认 `ws://<host>:<port>/hub-link`。
 * host 也可以是完整的 `ws://host:port/path`。
 */
export const HUB_EPOCH_KIND_ABSENT: string = 'absent';
export const HUB_EPOCH_KIND_FIRST: string = 'first';
export const HUB_EPOCH_KIND_SAME: string = 'same';
export const HUB_EPOCH_KIND_ADVANCED: string = 'advanced';

export class HubEpochParseResult {
  present: boolean = false;
  valid: boolean = false;
  value: number = 0;
}

/** 解析 Hub 帧可选 epoch（正整数）；缺省不算错误。 */
export function parseHubEpoch(raw: Object | null | undefined): HubEpochParseResult {
  const result = new HubEpochParseResult();
  if (raw === null || raw === undefined) {
    result.valid = true;
    return result;
  }
  result.present = true;
  if (typeof raw !== 'number') {
    result.valid = false;
    return result;
  }
  const value = raw as number;
  if (!Number.isFinite(value) || Math.floor(value) !== value || value < 1) {
    result.valid = false;
    return result;
  }
  result.valid = true;
  result.value = value;
  return result;
}

export class HubEpochDecision {
  accepted: boolean = true;
  code: string = '';
  message: string = '';
  epoch: number = 0;
  kind: string = HUB_EPOCH_KIND_ABSENT;
  previousLastSeen: number = 0;
}

/**
 * 对齐 Hub 侧 `HubHandshake._checkRemoteEpoch`：
 * - epoch 缺省：接受；
 * - epoch 非法（非正整数）：bad_frame；
 * - 低于本地 lastSeenEpoch：untrusted_peer（疑似旧主机回退/抢回权威）；
 * - 同一次握手 hello/ready 的 epoch 不一致：bad_frame；
 * - 首次/相同/增大：接受，增大时 kind=advanced（调用方持久化并提示迁移）。
 */
export function evaluateHubEpoch(
  raw: Object | null | undefined,
  lastSeenEpoch: number,
  handshakeEpoch: number,
  frameName: string
): HubEpochDecision {
  const decision = new HubEpochDecision();
  const seen = lastSeenEpoch > 0 ? Math.floor(lastSeenEpoch) : 0;
  decision.previousLastSeen = seen;
  const parsed = parseHubEpoch(raw);
  if (!parsed.present) {
    decision.kind = HUB_EPOCH_KIND_ABSENT;
    return decision;
  }
  if (!parsed.valid) {
    decision.accepted = false;
    decision.code = HUB_ERROR_BAD_FRAME;
    decision.message = frameName + ' 的 epoch 非法（需为正整数）';
    return decision;
  }
  const value = parsed.value;
  decision.epoch = value;
  if (seen > 0 && value < seen) {
    decision.accepted = false;
    decision.code = HUB_ERROR_UNTRUSTED_PEER;
    decision.message = frameName + ' 的 epoch=' + value.toString() +
      ' 低于本地已见 epoch=' + seen.toString() + '（疑似旧主机回退攻击或抢回权威）';
    return decision;
  }
  if (handshakeEpoch > 0 && handshakeEpoch !== value) {
    decision.accepted = false;
    decision.code = HUB_ERROR_BAD_FRAME;
    decision.message = frameName + ' 的 epoch=' + value.toString() +
      ' 与握手开始时 epoch=' + handshakeEpoch.toString() + ' 不一致';
    return decision;
  }
  if (seen <= 0) {
    decision.kind = HUB_EPOCH_KIND_FIRST;
  } else if (value === seen) {
    decision.kind = HUB_EPOCH_KIND_SAME;
  } else {
    decision.kind = HUB_EPOCH_KIND_ADVANCED;
  }
  return decision;
}

export class HubProtocolParseResult {
  present: boolean = false;
  valid: boolean = false;
  value: number = 0;
}

/** 解析 Hub 协议主版本（正整数；缺失或非法分别由 present/valid 表达）。 */
export function parseHubProtocolVersion(raw: Object | null | undefined): HubProtocolParseResult {
  const result = new HubProtocolParseResult();
  if (raw === null || raw === undefined) {
    return result;
  }
  result.present = true;
  if (typeof raw !== 'number') {
    return result;
  }
  const value = raw as number;
  if (!Number.isFinite(value) || Math.floor(value) !== value || value < 1) {
    return result;
  }
  result.valid = true;
  result.value = value;
  return result;
}

export function buildLanUrl(hostRaw: string, port: number, pathRaw: string): string {
  let host = hostRaw.trim();
  if (host.length === 0) {
    return '';
  }
  let path = pathRaw.trim();
  if (path.length === 0) {
    path = HUB_LAN_PATH;
  }
  if (!path.startsWith('/')) {
    path = '/' + path;
  }
  if (host.startsWith('ws://') || host.startsWith('wss://')) {
    let base = host;
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    const schemeEnd = base.indexOf('://');
    if (base.indexOf('/', schemeEnd + 3) >= 0) {
      return base;
    }
    return base + path;
  }
  if (host.startsWith('http://')) {
    host = host.substring(7);
  } else if (host.startsWith('https://')) {
    host = host.substring(8);
  }
  while (host.endsWith('/')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.indexOf(':') < 0) {
    host = host + ':' + port.toString();
  }
  return 'ws://' + host + path;
}
