export const DB_DEFAULT_SERVER: string = 'https://chat.laizutuan.com';
export const DB_APP_VERSION: string = '0.1.0';
export const DB_SERVER_OWNER_ROLE: string = 'primary';

export enum DbScreen {
  Home = 0,
  Login = 1,
  Chat = 2,
  Settings = 3
}

export interface DbMember {
  id?: string;
  name?: string;
  avatar?: string;
  isBot?: boolean;
}

export interface DbConfirm {
  status?: string;
  actionLabel?: string;
  target?: string;
  requesterName?: string;
  botId?: string;
  taskId?: string;
  expiresAt?: number;
  approval?: boolean;
  responderName?: string;
}

export interface DbFileRef {
  id?: string;
  name?: string;
  size?: number;
  contentType?: string;
  url?: string;
}

export interface DbMessage {
  id?: string;
  room?: string;
  from?: DbMember;
  kind?: string;
  text?: string;
  createdAt?: number;
  seq?: number;
  topicId?: string;
  recalled?: boolean;
  confirm?: DbConfirm;
  file?: DbFileRef;
}

export interface DbPrimaryState {
  selfKind?: string;
  selfTerminalId?: string;
  controllerKind?: string;
  controllerTerminalId?: string;
  mobileOnline?: boolean;
  mode?: string;
  prompt?: boolean;
  followState?: string;
  revision?: number;
  epoch?: number;
  reason?: string;
}

export interface DbLeaseLike {
  holder?: string;
  holderTerminalId?: string;
  holderOnline?: boolean;
  deviceLabel?: string;
  epoch?: number;
  updatedAt?: number;
}

export interface DbControlLease extends DbLeaseLike {
}

export interface DbDeviceStatus {
  terminalId?: string;
  botId?: string;
  slotId?: string;
  name?: string;
  kind?: string;
  platform?: string;
  approvalMode?: string;
  version?: string;
  online?: boolean;
  ready?: boolean;
  reasons?: string[];
  currentTask?: string;
  capabilities?: string[];
  writeCapabilities?: string[];
}

export interface DbBotDef {
  id?: string;
  name?: string;
  kind?: string;
  type?: string;
  ownerTerminalId?: string;
  platform?: string;
  online?: boolean;
  approvalMode?: string;
  capabilities?: string[];
  writeCapabilities?: string[];
}

export interface DbCapabilitySpec {
  id?: string;
  description?: string;
  parameters?: Record<string, Object>;
  write?: boolean;
  risk?: string;
  platforms?: string[];
}

export interface DbReadCursor {
  memberId?: string;
  lastSeq?: number;
}

export interface DbFrame {
  type?: string;
  room?: string;
  self?: DbMember;
  ownerTerminalId?: string;
  control?: DbControlLease;
  members?: DbMember[];
  devices?: DbDeviceStatus[];
  bots?: DbBotDef[];
  history?: DbMessage[];
  message?: DbMessage;
  historyHasMore?: boolean;
  readCursors?: DbReadCursor[];
  code?: string;
  reason?: string;
  messageText?: string;
  holder?: string;
  holderTerminalId?: string;
  holderOnline?: boolean;
  epoch?: number;
  updatedAt?: number;
  deviceLabel?: string;
  parseId?: string;
  targetBotId?: string;
  targetName?: string;
  targetPlatform?: string;
  instruction?: string;
  approvalMode?: string;
  allowWriteAuto?: boolean;
  allowMediumAuto?: boolean;
  context?: string[];
  capabilities?: DbCapabilitySpec[];
  runtimePolicy?: Record<string, Object>;
  runId?: string;
  slot?: DbSlotInfo;
  primaryState?: DbPrimaryState;
  selfKind?: string;
  selfTerminalId?: string;
  controllerKind?: string;
  controllerTerminalId?: string;
  mobileOnline?: boolean;
  mode?: string;
  prompt?: boolean;
  followState?: string;
  revision?: number;
}

export interface DbSlotInfo {
  id?: string;
  botId?: string;
  label?: string;
  platform?: string;
  chatEnabled?: boolean;
  approvalMode?: string;
}

export interface DbTypeOnly {
  type?: string;
}

export interface DbErrorFrame {
  code?: string;
  message?: string;
}

export interface DbChatLine {
  id: string;
  sender: string;
  text: string;
  timeText: string;
  mine: boolean;
  kind: string;
  confirmId: string;
  confirmStatus: string;
  confirmLabel: string;
  confirmTarget: string;
  confirmExpired: boolean;
  fileName: string;
  fileSizeText: string;
  fileUrl: string;
  fileType: string;
}

export interface DbDeviceChip {
  id: string;
  title: string;
  subtitle: string;
  online: boolean;
  controller: boolean;
  self: boolean;
}

export interface DbBotChip {
  id: string;
  name: string;
  online: boolean;
}

export interface DbLoginResponse {
  ok?: boolean;
  user?: DbUser;
  access?: string;
  refresh?: string;
  accessExpiresAt?: number;
  refreshExpiresAt?: number;
  error?: string;
  code?: string;
}

export interface DbUser {
  id?: string;
  email?: string;
  role?: string;
}

export interface DbTerminalResponse {
  ok?: boolean;
  terminalId?: string;
  token?: string;
  room?: string;
  slotId?: string;
  artifact?: string;
  rotated?: boolean;
  error?: string;
  code?: string;
}

export interface DbOkResponse {
  ok?: boolean;
  error?: string;
  code?: string;
}

export class DbLoginOutcome {
  ok: boolean = false;
  error: string = '';
  access: string = '';
  refresh: string = '';
  email: string = '';
  role: string = '';
  accessExpiresAt: number = 0;
  refreshExpiresAt: number = 0;
}

export class DbTerminalOutcome {
  ok: boolean = false;
  error: string = '';
  authFailed: boolean = false;
  terminalId: string = '';
  token: string = '';
  room: string = '';
  slotId: string = '';
  rotated: boolean = false;
}

export class DbLlmConfig {
  baseUrl: string = '';
  model: string = '';
  apiKey: string = '';

  isConfigured(): boolean {
    return this.baseUrl.trim().length > 0 && this.model.trim().length > 0;
  }
}

export class DbLlmResult {
  ok: boolean = false;
  text: string = '';
  error: string = '';
}

export interface DbParseRaw {
  type?: string;
  action?: string;
  args?: Record<string, Object>;
  command?: string;
  cwd?: string;
  timeoutSec?: number;
  note?: string;
  text?: string;
  reason?: string;
}

export interface DbTextPart {
  text?: string;
}

export interface DbChatChoiceMessage {
  content?: string | Object[];
}

export interface DbChatChoice {
  message?: DbChatChoiceMessage;
}

export interface DbChatResponse {
  choices?: DbChatChoice[];
  error?: DbErrorFrame;
}
