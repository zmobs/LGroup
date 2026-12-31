import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import {
  DB_APP_VERSION,
  DB_DEFAULT_SERVER,
  DbBotChip,
  DbBotDef,
  DbChatLine,
  DbControlLease,
  DbDeviceChip,
  DbDeviceStatus,
  DbFileRef,
  DbFrame,
  DbLlmConfig,
  DbMember,
  DbMessage,
  DbPrimaryState,
  DbScreen
} from '../common/DbTypes';
import {
  dbClip,
  dbControlLabel,
  dbDeviceKindLabel,
  dbDeviceLabel,
  dbFormatSize,
  dbFormatTime,
  dbIsImageFile,
  dbIsVideoFile,
  dbNewId,
  dbNormalizeCode,
  dbPrimaryKindLabel,
  dbShortName
} from '../common/DbFormat';
import { DbHttp } from '../net/DbHttp';
import { DbLink } from '../net/DbLink';
import { DbFileService, DbUploadOutcome } from '../net/DbFiles';
import { DbAttachmentCard } from '../components/DbAttachmentCard';
import { DbAgent } from '../services/DbAgent';
import { DbStore } from '../store/DbStore';
import { HubClient } from '../hub/HubClient';
import { DbTopic } from '../hub/HubTypes';
import {
  DB_CUSTOM_LLM_PROVIDER,
  DB_LLM_PROVIDERS,
  DbLlmProvider,
  dbLlmProviderByBaseUrl,
  dbLlmProviderById
} from '../common/DbLlmProviders';
import {
  DB_COLOR_CARD,
  DB_COLOR_DANGER,
  DB_COLOR_MUTED,
  DB_COLOR_ON_PRIMARY,
  DB_COLOR_OUTLINE,
  DB_COLOR_PRIMARY,
  DB_COLOR_PRIMARY_CONTAINER,
  DB_COLOR_ON_PRIMARY_CONTAINER,
  DB_COLOR_SUCCESS,
  DB_COLOR_SURFACE,
  DB_COLOR_SURFACE_CONTAINER,
  DB_COLOR_SURFACE_HIGH,
  DB_COLOR_TEXT,
  DB_COLOR_WARNING_BG,
  DB_COLOR_WARNING_TEXT,
  DB_RADIUS_CARD,
  DB_RADIUS_LG,
  DB_RADIUS_MD,
  DB_RADIUS_PILL,
  DB_SPACE_LG,
  DB_SPACE_MD,
  DB_SPACE_PAGE,
  DB_SPACE_SM,
  DB_SPACE_XL,
  DB_SPACE_XS,
  DB_TEXT_BODY,
  DB_TEXT_BODY_LARGE,
  DB_TEXT_CAPTION,
  DB_TEXT_DISPLAY,
  DB_TEXT_HEADING,
  DB_TEXT_HEADLINE,
  DB_TEXT_SMALL,
  DB_TEXT_TITLE,
  DB_TEXT_TITLE_LARGE
} from '../common/DbTheme';

const COLOR_PRIMARY: string = DB_COLOR_PRIMARY;
const COLOR_BG: string = DB_COLOR_SURFACE;
const COLOR_TEXT: string = DB_COLOR_TEXT;
const COLOR_MUTED: string = DB_COLOR_MUTED;
const COLOR_DANGER: string = DB_COLOR_DANGER;
const COLOR_CARD: string = DB_COLOR_CARD;
const COLOR_OK: string = DB_COLOR_SUCCESS;
const COLOR_WARN_BG: string = DB_COLOR_WARNING_BG;
const COLOR_WARN_TEXT: string = DB_COLOR_WARNING_TEXT;
const COLOR_SURFACE_CONTAINER: string = DB_COLOR_SURFACE_CONTAINER;

@Entry
@Component
struct Index {
  @State screen: DbScreen = DbScreen.Home;
  @State busy: boolean = false;
  @State errorText: string = '';
  @State noticeText: string = '';
  @State email: string = '';
  @State totpCode: string = '';
  @State accountEmail: string = '';
  @State loggedIn: boolean = false;
  @State terminalName: string = '';
  @State chatConnected: boolean = false;
  @State agentConnected: boolean = false;
  @State selfId: string = '';
  @State chatLines: DbChatLine[] = [];
  @State deviceChips: DbDeviceChip[] = [];
  @State botChips: DbBotChip[] = [];
  @State control: DbControlLease = {};
  @State controlText: string = '';
  @State primaryState: DbPrimaryState = {};
  @State composeText: string = '';
  @State llmBaseUrl: string = '';
  @State llmModel: string = '';
  @State llmApiKey: string = '';
  @State llmProviderId: string = DB_CUSTOM_LLM_PROVIDER.id;
  @State llmProviderLabel: string = DB_CUSTOM_LLM_PROVIDER.label;
  @State llmModels: string[] = [];
  @State llmCustomProvider: boolean = true;
  @State llmCustomModel: boolean = true;
  @State llmHint: string = '';
  @State onlineCount: number = 0;
  @State desktopOnline: boolean = false;
  @State uploading: boolean = false;
  @State uploadText: string = '';
  @State answering: boolean = false;
  @State videoPlaying: boolean = false;
  @State videoUri: string = '';
  @State videoTitle: string = '';
  @State imageViewerVisible: boolean = false;
  @State imageViewerTitle: string = '';
  @State imageViewerThumb: image.PixelMap | undefined = undefined;
  @State imageViewerFull: image.PixelMap | undefined = undefined;
  @State imageViewerLoading: boolean = false;
  @State imageViewerScale: number = 1;
  @State imageViewerOffsetX: number = 0;
  @State imageViewerOffsetY: number = 0;
  @State imageViewerSaving: boolean = false;
  @State hubMode: boolean = false;
  @State hubId: string = '';
  @State hubPublicKey: string = '';
  @State hubKeyId: string = '';
  @State hubLanHost: string = '';
  @State hubLanPortText: string = '48987';
  @State hubRelayUrl: string = '';
  @State hubRelayToken: string = '';
  @State hubConnected: boolean = false;
  @State hubTransport: string = '';
  @State hubStatusText: string = '未启用 Primary Hub';
  @State hubTopics: DbTopic[] = [];
  @State hubActiveTopicId: string = '';
  @State hubDeviceId: string = '';
  @State hubLocalPublicKey: string = '';
  @State hubLocalKeyId: string = '';

  private store: DbStore = new DbStore();
  private chatLink: DbLink = new DbLink();
  private agentLink: DbLink = new DbLink();
  private hubClient: HubClient = new HubClient();
  private agent: DbAgent = new DbAgent(this.agentLink, (): DbLlmConfig => this.currentLlmConfig());
  private access: string = '';
  private deviceId: string = '';
  private terminalId: string = '';
  private terminalToken: string = '';
  private room: string = '';
  private scroller: Scroller = new Scroller();
  private viewerPinchBaseScale: number = 1;
  private viewerPanBaseX: number = 0;
  private viewerPanBaseY: number = 0;
  private viewerFile: DbFileRef | undefined = undefined;

  aboutToAppear(): void {
    this.agent.onNotice = (text: string) => {
      this.noticeText = text;
    };
    this.agent.onError = (text: string) => {
      this.errorText = text;
    };
    this.bootstrap().catch((err: Error) => {
      this.errorText = err.message;
    });
  }

  aboutToDisappear(): void {
    this.chatLink.stop();
    this.agentLink.stop();
    this.hubClient.stop();
  }

  private async bootstrap(): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (context !== undefined) {
      await this.store.init(context);
    }
    this.deviceId = await this.store.getString('deviceId');
    if (this.deviceId.length === 0) {
      this.deviceId = 'harmony-' + dbNewId();
      await this.store.putString('deviceId', this.deviceId);
    }
    const savedServer = await this.store.getString('serverUrl');
    if (savedServer.length > 0) {
      await this.store.remove('serverUrl');
    }
    this.accountEmail = await this.store.getString('accountEmail');
    this.access = await this.store.getString('accountAccess');
    this.terminalId = await this.store.getString('terminalId');
    this.terminalToken = await this.store.getString('terminalToken');
    this.room = await this.store.getString('terminalRoom');
    this.terminalName = await this.store.getString('terminalName');
    this.llmBaseUrl = await this.store.getString('llmBaseUrl');
    this.llmModel = await this.store.getString('llmModel');
    this.llmApiKey = await this.store.getString('llmApiKey');
    const savedProvider = await this.store.getString('llmProviderId');
    this.applyLlmProviderState(savedProvider);
    const hubLabel = this.terminalName.length > 0 ? this.terminalName : dbClip(dbDeviceLabel(), 32);
    await this.hubClient.load(
      this.store,
      this.deviceId,
      hubLabel,
      this.access,
      this.terminalId,
      this.terminalToken
    );
    this.applyHubStates();
    const cloudLoggedIn = this.terminalId.length > 0 && this.terminalToken.length > 0 && this.room.length > 0;
    const hubUsable = this.hubMode && this.hubClient.validateConfig().length === 0;
    this.selfId = hubUsable ? this.hubClient.config.deviceId : this.terminalId;
    this.controlText = dbControlLabel(this.control, this.selfId);
    if (hubUsable) {
      this.loggedIn = cloudLoggedIn;
      this.connectHub();
      this.screen = DbScreen.Chat;
    } else if (cloudLoggedIn) {
      this.loggedIn = true;
      this.connectLinks();
      this.screen = DbScreen.Chat;
    }
  }

  private applyHubStates(): void {
    const cfg = this.hubClient.config;
    this.hubMode = cfg.mode === 'hub';
    this.hubId = cfg.hubId;
    this.hubPublicKey = cfg.hubPublicKey;
    this.hubKeyId = cfg.hubKeyId;
    this.hubLanHost = cfg.lanHost;
    this.hubLanPortText = cfg.lanPort.toString();
    this.hubRelayUrl = cfg.relayUrl;
    this.hubRelayToken = cfg.relayToken;
    this.hubDeviceId = cfg.deviceId;
    this.hubLocalPublicKey = this.hubClient.identity.signingPublicBase64;
    this.hubLocalKeyId = this.hubClient.identity.keyId;
  }

  private connectHub(): void {
    this.hubClient.onStatus = (state: string, transport: string, message: string) => {
      this.hubConnected = state === 'ready';
      this.hubTransport = transport;
      if (state === 'ready') {
        this.hubStatusText = transport === 'relay' ? '主终端已连接（中转）' : '主终端已连接（局域网）';
        this.hubClient.requestTopics(true);
        this.hubClient.requestHistory('lobby', this.hubActiveTopicId, 0, 0, 50);
      } else if (state === 'connecting') {
        this.hubStatusText = '正在连接主终端…';
      } else {
        this.hubStatusText = message.length > 0 ? ('未连接主终端：' + message) : '未连接主终端';
      }
    };
    this.hubClient.onError = (message: string) => {
      this.errorText = message;
    };
    this.hubClient.onMessage = (message: DbMessage) => {
      this.applyMessage(message);
    };
    this.hubClient.onTopics = (topics: DbTopic[]) => {
      this.hubTopics = topics;
    };
    this.hubClient.onTopic = (topic: DbTopic) => {
      this.mergeHubTopic(topic);
    };
    this.hubClient.onHistory = (
      messages: DbMessage[],
      hasMore: boolean,
      latestSeq: number,
      topicId: string
    ) => {
      if (topicId.length > 0 && topicId !== this.hubActiveTopicId) {
        return;
      }
      const lines: DbChatLine[] = [];
      for (let i = 0; i < messages.length; i++) {
        lines.push(this.toLine(messages[i]));
      }
      this.chatLines = lines;
      this.scrollToBottom();
    };
    this.selfId = this.hubClient.config.deviceId;
    this.hubClient.start();
  }

  private mergeHubTopic(topic: DbTopic): void {
    const id = topic.id ?? '';
    if (id.length === 0) {
      return;
    }
    const copy = this.hubTopics.slice();
    const index = copy.findIndex((item: DbTopic): boolean => (item.id ?? '') === id);
    if (index >= 0) {
      copy[index] = topic;
    } else {
      copy.unshift(topic);
    }
    this.hubTopics = copy;
  }

  private async saveHubConfig(): Promise<void> {
    const port = Number.parseInt(this.hubLanPortText.trim());
    const cfg = this.hubClient.config;
    cfg.mode = this.hubMode ? 'hub' : 'cloud';
    cfg.hubId = this.hubId.trim();
    cfg.hubPublicKey = this.hubPublicKey.trim();
    cfg.hubKeyId = this.hubKeyId.trim();
    cfg.lanHost = this.hubLanHost.trim();
    cfg.lanPort = Number.isNaN(port) || port <= 0 ? 48987 : port;
    cfg.lanPath = '/hub-link';
    cfg.relayUrl = this.hubRelayUrl.trim();
    cfg.relayToken = this.hubRelayToken.trim();
    cfg.accessToken = this.access;
    cfg.terminalId = this.terminalId;
    cfg.terminalToken = this.terminalToken;
    cfg.displayName = cfg.deviceName;
    if (cfg.mode === 'hub') {
      const error = this.hubClient.validateConfig();
      if (error.length > 0) {
        this.errorText = error;
        return;
      }
    }
    await this.hubClient.saveSettings(this.store);
    this.hubConnected = false;
    this.hubMode = cfg.mode === 'hub';
    this.chatLink.stop();
    this.agentLink.stop();
    this.chatConnected = false;
    this.agentConnected = false;
    this.hubClient.stop();
    this.errorText = '';
    if (this.hubMode) {
      this.connectHub();
      this.selfId = cfg.deviceId;
      this.hubStatusText = '正在连接主终端…';
      this.screen = DbScreen.Chat;
    } else {
      this.hubStatusText = '未启用 Primary Hub';
      this.selfId = this.terminalId;
      if (this.terminalId.length > 0 && this.terminalToken.length > 0 && this.room.length > 0) {
        this.loggedIn = true;
        this.connectLinks();
      } else {
        this.screen = DbScreen.Home;
      }
    }
  }

  private canOpenChat(): boolean {
    return this.loggedIn || (this.hubMode && this.hubClient.validateConfig().length === 0);
  }

  private currentLlmConfig(): DbLlmConfig {
    const config = new DbLlmConfig();
    config.baseUrl = this.llmBaseUrl;
    config.model = this.llmModel;
    config.apiKey = this.llmApiKey;
    return config;
  }

  private applyLlmProviderState(savedId: string): void {
    let provider = dbLlmProviderById(savedId);
    if (provider.custom && savedId.trim().length === 0) {
      provider = dbLlmProviderByBaseUrl(this.llmBaseUrl);
    }
    this.applyLlmProvider(provider, false);
  }

  private applyLlmProvider(provider: DbLlmProvider, resetModel: boolean): void {
    this.llmProviderId = provider.id;
    this.llmProviderLabel = provider.label;
    this.llmModels = provider.models;
    this.llmCustomProvider = provider.custom;
    if (!provider.custom) {
      this.llmBaseUrl = provider.baseUrl;
    }
    if (provider.models.length === 0) {
      this.llmCustomModel = true;
      return;
    }
    if (resetModel || this.llmModel.length === 0) {
      this.llmModel = provider.models[0];
      this.llmCustomModel = false;
      return;
    }
    this.llmCustomModel = provider.models.indexOf(this.llmModel) < 0;
  }

  private selectLlmProvider(index: number): void {
    if (index < 0 || index >= DB_LLM_PROVIDERS.length) {
      return;
    }
    this.applyLlmProvider(DB_LLM_PROVIDERS[index], true);
    this.llmHint = '';
  }

  private providerIndex(): number {
    for (let i = 0; i < DB_LLM_PROVIDERS.length; i++) {
      if (DB_LLM_PROVIDERS[i].id === this.llmProviderId) {
        return i;
      }
    }
    return DB_LLM_PROVIDERS.length - 1;
  }

  private selectLlmModel(index: number): void {
    if (index >= this.llmModels.length) {
      this.llmCustomModel = true;
      this.llmHint = '';
      return;
    }
    this.llmModel = this.llmModels[index];
    this.llmCustomModel = false;
    this.llmHint = '';
  }

  private modelIndex(): number {
    if (this.llmCustomModel) {
      return this.llmModels.length;
    }
    const index = this.llmModels.indexOf(this.llmModel);
    return index >= 0 ? index : 0;
  }

  private providerOptions(): SelectOption[] {
    const options: SelectOption[] = [];
    for (let i = 0; i < DB_LLM_PROVIDERS.length; i++) {
      options.push({ value: DB_LLM_PROVIDERS[i].label });
    }
    return options;
  }

  private hubModeOptions(): SelectOption[] {
    const options: SelectOption[] = [];
    options.push({ value: '云端 Room（兼容）' });
    options.push({ value: 'Primary Hub' });
    return options;
  }

  private modelOptions(): SelectOption[] {
    const options: SelectOption[] = [];
    for (let i = 0; i < this.llmModels.length; i++) {
      options.push({ value: this.llmModels[i] });
    }
    options.push({ value: '自定义…' });
    return options;
  }

  private connectLinks(): void {
    const label = this.terminalName.length > 0 ? this.terminalName : dbClip(dbDeviceLabel(), 32);
    this.terminalName = label;
    const display = dbShortName(this.accountEmail);
    this.chatLink.onFrame = (frame: DbFrame) => {
      this.handleChatFrame(frame);
    };
    this.chatLink.onMessage = (message: DbMessage) => {
      this.applyMessage(message);
    };
    this.chatLink.onError = (message: string) => {
      this.errorText = message;
    };
    this.chatLink.onStatus = (status: string) => {
      this.chatConnected = status === 'connected';
      if (status === 'failed') {
        this.errorText = '聊天连接多次失败，请检查网络后重试';
      }
    };
    this.chatLink.configure(
      DB_DEFAULT_SERVER,
      this.room,
      'chat',
      this.terminalId,
      this.terminalToken,
      display,
      label,
      'harmonyos'
    );
    this.chatLink.start();

    this.agentLink.onFrame = (frame: DbFrame) => {
      if ((frame.type ?? '') === 'bot_parse') {
        this.answering = true;
        this.agent.handleParse(frame).catch((err: Error) => {
          this.errorText = err.message;
        }).finally(() => {
          this.answering = false;
        });
      }
    };
    this.agentLink.onError = (message: string) => {
      this.errorText = message;
    };
    this.agentLink.onStatus = (status: string) => {
      this.agentConnected = status === 'connected';
    };
    this.agentLink.configure(
      DB_DEFAULT_SERVER,
      this.room,
      'agent',
      this.terminalId,
      this.terminalToken,
      '',
      label,
      'harmonyos'
    );
    this.agentLink.start();
  }

  private handleChatFrame(frame: DbFrame): void {
    const type = frame.type ?? '';
    if (type === 'ready') {
      const self = frame.self;
      if (self !== undefined) {
        this.selfId = self.id ?? this.terminalId;
      }
      const lease = frame.control;
      this.control = lease !== undefined ? lease : {};
      hilog.info(0x0000, 'DbPrimary', 'ready self=%{public}s holder=%{public}s epoch=%{public}d',
        this.selfId, this.control.holderTerminalId ?? '', this.control.epoch ?? 0);
      this.applyPrimaryState(frame.primaryState);
      this.controlText = dbControlLabel(this.control, this.selfId);
      this.updateDevices(frame.devices ?? []);
      this.updateBots(frame.bots ?? []);
      const history = frame.history ?? [];
      const lines: DbChatLine[] = [];
      for (let i = 0; i < history.length; i++) {
        lines.push(this.toLine(history[i]));
      }
      this.chatLines = lines;
      this.chatConnected = true;
      this.scrollToBottom();
      return;
    }
    if (type === 'control.state' || type === 'control.available' ||
      type === 'control.lost' || type === 'control.revoked') {
      const lease: DbControlLease = {
        holder: frame.holder ?? '',
        holderTerminalId: frame.holderTerminalId ?? '',
        holderOnline: frame.holderOnline === true,
        epoch: frame.epoch ?? 0,
        updatedAt: frame.updatedAt ?? 0,
        deviceLabel: frame.deviceLabel ?? ''
      };
      hilog.info(0x0000, 'DbPrimary', 'control type=%{public}s holder=%{public}s self=%{public}s epoch=%{public}d',
        type, lease.holderTerminalId ?? '', this.selfId, lease.epoch ?? 0);
      this.control = lease;
      this.controlText = dbControlLabel(lease, this.selfId);
      if (type === 'control.lost' || type === 'control.revoked') {
        const reason = frame.reason ?? '';
        this.noticeText = reason.length > 0 ? reason : '控制权已变更';
      }
      return;
    }
    if (type === 'primary.state') {
      this.applyPrimaryState({
        selfKind: frame.selfKind ?? '',
        selfTerminalId: frame.selfTerminalId ?? '',
        controllerKind: frame.controllerKind ?? '',
        controllerTerminalId: frame.controllerTerminalId ?? '',
        mobileOnline: frame.mobileOnline === true,
        mode: frame.mode ?? '',
        prompt: frame.prompt === true,
        followState: frame.followState ?? '',
        revision: frame.revision ?? 0,
        epoch: frame.epoch ?? 0,
        reason: frame.reason ?? ''
      });
      return;
    }
    if (type === 'device_status') {
      this.updateDevices(frame.devices ?? []);
      return;
    }
    if (type === 'bots_updated') {
      this.updateBots(frame.bots ?? []);
      return;
    }
  }

  private applyPrimaryState(state: DbPrimaryState | undefined): void {
    if (state === undefined) {
      return;
    }
    this.primaryState = state;
    hilog.info(0x0000, 'DbPrimary',
      'primary.state selfKind=%{public}s controllerKind=%{public}s mobileOnline=%{public}s mode=%{public}s',
      state.selfKind ?? '', state.controllerKind ?? '',
      state.mobileOnline === true ? 'true' : 'false', state.mode ?? '');
  }

  private updateDevices(list: DbDeviceStatus[]): void {
    const chips: DbDeviceChip[] = [];
    const controllerId = this.controllerId();
    let online = 0;
    let desktopOnline = false;
    for (let i = 0; i < list.length; i++) {
      const device = list[i];
      const terminalId = device.terminalId ?? '';
      if (terminalId.length === 0) {
        continue;
      }
      const isOnline = device.online === true;
      const isSelf = terminalId === this.terminalId;
      const kind = device.kind ?? '';
      const platform = device.platform ?? '';
      if (isOnline && !isSelf && kind === 'primary' && !this.isMobilePlatform(platform)) {
        desktopOnline = true;
      }
      if (isOnline && kind === 'satellite') {
        online += 1;
      }
      let subtitle = dbDeviceKindLabel(kind);
      if (platform.length > 0) {
        subtitle = subtitle + ' · ' + platform;
      }
      if (terminalId === controllerId) {
        subtitle = subtitle + ' · 控制器';
      } else if (kind === 'primary') {
        subtitle = subtitle + ' · 观察者';
      }
      const task = device.currentTask ?? '';
      if (task.length > 0) {
        subtitle = subtitle + ' · ' + task;
      } else if (!isOnline) {
        subtitle = subtitle + ' · 离线';
      }
      let title = device.name ?? '设备';
      if (isSelf) {
        title = title + '（本机）';
      }
      chips.push({
        id: terminalId,
        title: title,
        subtitle: subtitle,
        online: isOnline,
        controller: terminalId === controllerId,
        self: isSelf
      });
    }
    this.deviceChips = chips;
    this.onlineCount = online;
    this.desktopOnline = desktopOnline;
  }

  private isMobilePlatform(platform: string): boolean {
    const value = platform.toLowerCase();
    return value === 'harmonyos' || value === 'harmony' || value === 'android' || value === 'ios';
  }

  private updateBots(list: DbBotDef[]): void {
    const chips: DbBotChip[] = [];
    for (let i = 0; i < list.length; i++) {
      const bot = list[i];
      const id = bot.id ?? '';
      if (id.length === 0) {
        continue;
      }
      const kind = bot.kind ?? '';
      if (kind.length > 0 && kind !== 'satellite') {
        continue;
      }
      if (kind.length === 0 && (bot.type ?? '') !== 'remote') {
        continue;
      }
      chips.push({
        id: id,
        name: bot.name ?? id,
        online: bot.online === true
      });
    }
    this.botChips = chips;
  }

  private applyMessage(message: DbMessage): void {
    const line = this.toLine(message);
    const index = this.chatLines.findIndex((item: DbChatLine): boolean => item.id === line.id);
    if (index >= 0) {
      const copy = this.chatLines.slice();
      copy[index] = line;
      this.chatLines = copy;
    } else {
      this.chatLines = this.chatLines.concat([line]);
      this.scrollToBottom();
    }
  }

  private toLine(message: DbMessage): DbChatLine {
    const from = message.from;
    const senderId = from !== undefined ? (from.id ?? '') : '';
    let sender = from !== undefined ? (from.name ?? '') : '';
    if (sender.length === 0) {
      sender = '未知';
    }
    const kind = message.kind ?? 'text';
    const confirm = message.confirm;
    let text = message.text ?? '';
    if (kind === 'system' && text.length === 0) {
      text = '系统消息';
    }
    if (kind === 'confirm' && text.length === 0) {
      text = '需要确认的操作';
    }
    const mine = this.selfId.length > 0 && senderId === this.selfId;
    const file = message.file;
    const fileName = file !== undefined ? (file.name ?? '') : '';
    const line: DbChatLine = {
      id: message.id ?? dbNewId(),
      sender: sender,
      text: text,
      timeText: dbFormatTime(message.createdAt ?? 0),
      mine: mine,
      kind: kind,
      confirmId: message.id ?? '',
      confirmStatus: confirm !== undefined ? (confirm.status ?? '') : '',
      confirmLabel: confirm !== undefined ? (confirm.actionLabel ?? '') : '',
      confirmTarget: confirm !== undefined ? (confirm.target ?? '') : '',
      confirmExpired: confirm !== undefined && (confirm.expiresAt ?? 0) > 0 &&
        (confirm.expiresAt ?? 0) < Date.now(),
      fileName: fileName,
      fileSizeText: file !== undefined ? dbFormatSize(file.size ?? 0) : '',
      fileUrl: file !== undefined ? (file.url ?? '') : '',
      fileType: file !== undefined ? (file.contentType ?? '') : ''
    };
    return line;
  }

  private scrollToBottom(): void {
    setTimeout(() => {
      this.scroller.scrollEdge(Edge.Bottom);
    }, 60);
  }

  private async doLogin(): Promise<void> {
    const server = DB_DEFAULT_SERVER;
    const mail = this.email.trim();
    const code = dbNormalizeCode(this.totpCode);
    if (mail.length === 0 || code.length !== 6) {
      this.errorText = '请填写邮箱和 6 位动态码';
      return;
    }
    this.busy = true;
    this.errorText = '';
    const outcome = await DbHttp.login(server, mail, code, dbDeviceLabel());
    if (!outcome.ok) {
      this.busy = false;
      this.errorText = outcome.error;
      return;
    }
    const terminal = await DbHttp.provision(server, outcome.access, this.deviceId, dbClip(dbDeviceLabel(), 32));
    this.busy = false;
    if (!terminal.ok) {
      this.errorText = terminal.error;
      return;
    }
    this.access = outcome.access;
    this.terminalId = terminal.terminalId;
    this.terminalToken = terminal.token;
    this.room = terminal.room;
    this.selfId = terminal.terminalId;
    this.accountEmail = mail;
    this.totpCode = '';
    this.loggedIn = true;
    await this.store.putString('accountEmail', mail);
    await this.store.putString('accountAccess', outcome.access);
    await this.store.putString('terminalId', terminal.terminalId);
    await this.store.putString('terminalToken', terminal.token);
    await this.store.putString('terminalRoom', terminal.room);
    await this.store.putString('deviceId', this.deviceId);
    await this.store.putString('terminalName', dbClip(dbDeviceLabel(), 32));
    this.terminalName = dbClip(dbDeviceLabel(), 32);
    if (this.hubMode) {
      this.hubClient.config.accessToken = outcome.access;
      this.hubClient.config.terminalId = terminal.terminalId;
      this.hubClient.config.terminalToken = terminal.token;
      this.hubClient.config.displayName = this.hubClient.config.deviceName;
      await this.hubClient.saveSettings(this.store);
      this.hubClient.stop();
      this.connectHub();
      this.screen = DbScreen.Chat;
      return;
    }
    this.connectLinks();
    this.screen = DbScreen.Chat;
  }

  private sendMessage(): void {
    const text = this.composeText.trim();
    if (text.length === 0) {
      return;
    }
    if (this.hubMode) {
      if (!this.hubConnected) {
        this.errorText = '未连接主终端，请检查 Hub 地址与配对公钥';
        return;
      }
      const id = dbNewId();
      const sent = this.hubClient.sendMessage(text, id, 'lobby', this.hubActiveTopicId);
      if (!sent) {
        this.errorText = '发送失败，链路尚未就绪';
        return;
      }
      const cfg = this.hubClient.config;
      const self: DbMember = {
        id: cfg.deviceId,
        name: cfg.displayName.length > 0 ? cfg.displayName : cfg.deviceName
      };
      const optimistic: DbMessage = {
        id: id,
        room: 'lobby',
        from: self,
        kind: 'text',
        text: text,
        createdAt: Date.now(),
        seq: 0,
        topicId: this.hubActiveTopicId
      };
      this.applyMessage(optimistic);
      this.composeText = '';
      this.errorText = '';
      return;
    }
    if (!this.chatConnected) {
      this.errorText = '连接尚未就绪，请稍后重试';
      return;
    }
    this.chatLink.sendText(text, dbNewId());
    this.composeText = '';
    this.errorText = '';
  }

  private respondConfirm(line: DbChatLine, approved: boolean): void {
    if (line.confirmId.length === 0 || line.confirmStatus !== 'pending') {
      return;
    }
    if (this.hubMode) {
      this.hubClient.respondConfirm(line.confirmId, approved);
    } else {
      this.chatLink.sendConfirmResponse(line.confirmId, approved);
    }
    this.noticeText = approved ? '已批准，等待设备执行' : '已拒绝该操作';
  }

  private mentionBot(bot: DbBotChip): void {
    const prefix = this.composeText.length > 0 ? this.composeText + ' ' : '';
    this.composeText = prefix + '@' + bot.name + ' ';
  }

  private isHolder(): boolean {
    const holder = this.controllerId();
    return this.selfId.length > 0 && holder === this.selfId;
  }

  private controllerId(): string {
    const stateId = this.primaryState.controllerTerminalId ?? '';
    if (stateId.length > 0) {
      return stateId;
    }
    return this.control.holderTerminalId ?? '';
  }

  private controllerKind(): string {
    const kind = this.primaryState.controllerKind ?? '';
    if (kind.length > 0) {
      return kind;
    }
    return this.isHolder() ? 'mobile' : '';
  }

  private controllerLabel(): string {
    const holderId = this.controllerId();
    if (holderId.length === 0) {
      return '暂无主终端持权';
    }
    const kindLabel = dbPrimaryKindLabel(this.controllerKind());
    if (this.isHolder()) {
      return kindLabel + '（本机）';
    }
    const holderName = this.control.deviceLabel ?? '';
    if (holderName.length > 0) {
      return kindLabel + '「' + holderName + '」';
    }
    return kindLabel;
  }

  private controlBannerText(): string {
    return '控制权：' + this.controllerLabel();
  }

  private observerHint(): string {
    if (!this.isHolder()) {
      return '本机当前是观察者，只接收聊天；派发任务与审批由持权主终端处理。';
    }
    if (this.primaryState.mode === 'satellite') {
      return '桌面主终端已进入分身模式（观察者），控制权在本机。';
    }
    if (this.desktopOnline) {
      return '桌面主终端在线，可选择进入分身模式（观察者）；当前控制权在本机。';
    }
    return '本机持权，可派发任务并处理待确认操作。';
  }

  private canAttachFile(): boolean {
    return !this.hubMode && this.chatConnected && !this.uploading;
  }

  private async pickAttachment(fromGallery: boolean): Promise<void> {
    if (this.hubMode) {
      this.errorText = 'Primary Hub 模式暂不支持附件上传，请切换到云端 Room 模式';
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.errorText = '无法获取应用上下文';
      return;
    }
    this.uploading = true;
    this.uploadText = fromGallery ? '正在选择图片或视频…' : '正在选择文件…';
    this.errorText = '';
    const onProgress = (sent: number, total: number): void => {
      if (total <= 0) {
        this.uploadText = '正在上传…';
        return;
      }
      const percent = Math.floor((sent * 100) / total);
      this.uploadText = '正在上传… ' + percent.toString() + '%';
    };
    let outcome: DbUploadOutcome;
    if (fromGallery) {
      outcome = await DbFileService.pickMediaAndUpload(
        context,
        DB_DEFAULT_SERVER,
        this.terminalId,
        this.terminalToken,
        this.room,
        onProgress
      );
    } else {
      outcome = await DbFileService.pickAndUpload(
        context,
        DB_DEFAULT_SERVER,
        this.terminalId,
        this.terminalToken,
        this.room,
        onProgress
      );
    }
    this.uploading = false;
    if (outcome.canceled) {
      this.uploadText = '';
      return;
    }
    if (!outcome.ok) {
      this.uploadText = '';
      this.errorText = outcome.error;
      return;
    }
    this.uploadText = '已上传：' + outcome.fileName;
    setTimeout(() => {
      this.uploadText = '';
    }, 4000);
  }

  private startPick(fromGallery: boolean): void {
    this.pickAttachment(fromGallery).catch((err: Error) => {
      this.uploading = false;
      this.uploadText = '';
      this.errorText = err.message;
    });
  }

  private openFile(line: DbChatLine): void {
    if (line.fileUrl.length === 0) {
      return;
    }
    if (dbIsImageFile(line.fileType, line.fileName)) {
      this.openImageViewer(line);
      return;
    }
    this.previewFile(line).catch((err: Error) => {
      this.errorText = err.message;
    });
  }

  private openImageViewer(line: DbChatLine): void {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.errorText = '无法获取应用上下文';
      return;
    }
    this.imageViewerTitle = line.fileName;
    this.imageViewerThumb = undefined;
    this.releaseViewerFull();
    this.resetViewerTransform();
    this.imageViewerLoading = true;
    this.imageViewerVisible = true;
    const file: DbFileRef = {
      name: line.fileName,
      url: line.fileUrl,
      contentType: line.fileType
    };
    this.viewerFile = file;
    DbFileService.loadThumbnail(
      context,
      DB_DEFAULT_SERVER,
      this.terminalId,
      this.terminalToken,
      file
    ).then((thumb: image.PixelMap | undefined) => {
      if (this.imageViewerVisible && thumb !== undefined) {
        this.imageViewerThumb = thumb;
      }
    }).catch(() => {
      // 缩略图不可用时直接等待原图。
    });
    DbFileService.loadFullImage(
      DB_DEFAULT_SERVER,
      this.terminalId,
      this.terminalToken,
      file
    ).then((full: image.PixelMap | undefined) => {
      this.imageViewerLoading = false;
      if (!this.imageViewerVisible) {
        if (full !== undefined) {
          full.release().catch(() => {
            // 关闭后释放原图失败可忽略。
          });
        }
        return;
      }
      if (full === undefined) {
        this.errorText = '图片加载失败，请稍后重试';
        return;
      }
      this.releaseViewerFull();
      this.imageViewerFull = full;
    }).catch(() => {
      this.imageViewerLoading = false;
      this.errorText = '图片加载失败，请稍后重试';
    });
  }

  private closeImageViewer(): void {
    this.imageViewerVisible = false;
    this.imageViewerTitle = '';
    this.imageViewerThumb = undefined;
    this.viewerFile = undefined;
    this.releaseViewerFull();
    this.imageViewerLoading = false;
    this.imageViewerSaving = false;
    this.resetViewerTransform();
  }

  private showToast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message: message });
  }

  private async saveViewerImageToGallery(): Promise<void> {
    const file = this.viewerFile;
    if (file === undefined || this.imageViewerSaving) {
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.errorText = '无法获取应用上下文';
      return;
    }
    this.imageViewerSaving = true;
    const error = await DbFileService.saveImageToGallery(
      context,
      DB_DEFAULT_SERVER,
      this.terminalId,
      this.terminalToken,
      file
    );
    this.imageViewerSaving = false;
    if (error.length > 0) {
      this.errorText = error;
      this.showToast(error);
      return;
    }
    this.noticeText = '图片已保存到相册';
    this.showToast('已保存到相册');
  }

  private async downloadViewerImage(): Promise<void> {
    const file = this.viewerFile;
    if (file === undefined || this.imageViewerSaving) {
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.errorText = '无法获取应用上下文';
      return;
    }
    this.imageViewerSaving = true;
    const error = await DbFileService.saveToUserPick(
      context,
      DB_DEFAULT_SERVER,
      this.terminalId,
      this.terminalToken,
      file
    );
    this.imageViewerSaving = false;
    if (error.length > 0) {
      this.errorText = error;
      this.showToast(error);
      return;
    }
    this.noticeText = '图片已下载到所选位置';
    this.showToast('已保存到所选位置');
  }

  private async saveAttachment(line: DbChatLine): Promise<void> {
    if (line.fileUrl.length === 0) {
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.errorText = '无法获取应用上下文';
      return;
    }
    const file: DbFileRef = {
      name: line.fileName,
      url: line.fileUrl,
      contentType: line.fileType
    };
    this.noticeText = '正在保存 ' + line.fileName + '…';
    const error = await DbFileService.saveToUserPick(
      context,
      DB_DEFAULT_SERVER,
      this.terminalId,
      this.terminalToken,
      file
    );
    this.noticeText = '';
    if (error.length > 0) {
      this.errorText = error;
      this.showToast(error);
      return;
    }
    this.showToast('已保存到所选位置');
  }

  private releaseViewerFull(): void {
    const full = this.imageViewerFull;
    this.imageViewerFull = undefined;
    if (full !== undefined) {
      full.release().catch(() => {
        // 释放失败不影响界面。
      });
    }
  }

  private resetViewerTransform(): void {
    this.imageViewerScale = 1;
    this.imageViewerOffsetX = 0;
    this.imageViewerOffsetY = 0;
    this.viewerPinchBaseScale = 1;
    this.viewerPanBaseX = 0;
    this.viewerPanBaseY = 0;
  }

  private async previewFile(line: DbChatLine): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.errorText = '无法获取应用上下文';
      return;
    }
    this.noticeText = '正在打开 ' + line.fileName + '…';
    const file: DbFileRef = {
      name: line.fileName,
      url: line.fileUrl,
      contentType: line.fileType
    };
    if (dbIsVideoFile(line.fileType, line.fileName)) {
      const uri = await DbFileService.preparePlayback(
        context,
        DB_DEFAULT_SERVER,
        this.terminalId,
        this.terminalToken,
        file
      );
      this.noticeText = '';
      if (uri.length === 0) {
        this.errorText = '视频加载失败，请稍后重试';
        return;
      }
      this.videoTitle = line.fileName;
      this.videoUri = uri;
      this.videoPlaying = true;
      return;
    }
    const error = await DbFileService.downloadAndPreview(
      context,
      DB_DEFAULT_SERVER,
      this.terminalId,
      this.terminalToken,
      file
    );
    if (error.length > 0) {
      this.errorText = error;
      this.noticeText = '';
      return;
    }
    this.noticeText = '';
  }

  private async saveSettings(): Promise<void> {
    if (!this.llmCustomProvider) {
      this.llmBaseUrl = dbLlmProviderById(this.llmProviderId).baseUrl;
    }
    if (this.llmBaseUrl.trim().length === 0 || this.llmModel.trim().length === 0) {
      this.llmHint = '请先选择供应商和模型';
      return;
    }
    await this.store.putString('llmProviderId', this.llmProviderId);
    await this.store.putString('llmBaseUrl', this.llmBaseUrl.trim());
    await this.store.putString('llmModel', this.llmModel.trim());
    await this.store.putString('llmApiKey', this.llmApiKey.trim());
    this.llmHint = '已保存';
    this.noticeText = '设置已保存';
  }

  private async logout(): Promise<void> {
    this.chatLink.stop();
    this.agentLink.stop();
    this.hubClient.stop();
    this.hubConnected = false;
    this.hubStatusText = '未启用 Primary Hub';
    this.access = '';
    this.terminalId = '';
    this.terminalToken = '';
    this.room = '';
    this.selfId = '';
    this.loggedIn = false;
    this.chatConnected = false;
    this.agentConnected = false;
    this.chatLines = [];
    this.deviceChips = [];
    this.botChips = [];
    this.control = {};
    this.controlText = '';
    this.primaryState = {};
    this.desktopOnline = false;
    this.uploading = false;
    this.uploadText = '';
    this.videoPlaying = false;
    this.videoUri = '';
    this.videoTitle = '';
    this.closeImageViewer();
    this.onlineCount = 0;
    await this.store.remove('accountAccess');
    await this.store.remove('terminalId');
    await this.store.remove('terminalToken');
    await this.store.remove('terminalRoom');
    this.screen = DbScreen.Login;
  }

  private connectionLabel(): string {
    if (this.hubMode) {
      if (this.hubConnected) {
        return this.hubTransport === 'relay' ? '主终端已连接（中转）' : '主终端已连接（局域网）';
      }
      return this.hubStatusText.length > 0 ? this.hubStatusText : '未连接主终端';
    }
    if (this.chatConnected && this.agentConnected) {
      return '云端已连接';
    }
    if (this.chatConnected) {
      return '聊天已连接，任务通道重连中';
    }
    return '正在连接云端…';
  }

  private statusColor(): string {
    if (this.hubMode) {
      return this.hubConnected ? COLOR_OK : COLOR_MUTED;
    }
    return (this.chatConnected && this.agentConnected) ? COLOR_OK : COLOR_MUTED;
  }

  private loginLabel(): string {
    return this.busy ? '登录中…' : '登录并接入';
  }

  @Builder
  HomeView(): void {
    Scroll() {
      Column({ space: DB_SPACE_LG }) {
        Row() {
          Column({ space: DB_SPACE_XS }) {
            Text('LGroup')
              .fontSize(DB_TEXT_DISPLAY)
              .fontWeight(FontWeight.Bold)
              .fontColor(COLOR_TEXT)
            Text('鸿蒙主终端 · 固定控制器')
              .fontSize(DB_TEXT_BODY)
              .fontColor(COLOR_MUTED)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Text('主终端')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(DB_COLOR_ON_PRIMARY_CONTAINER)
            .padding({
              left: DB_SPACE_SM,
              right: DB_SPACE_SM,
              top: DB_SPACE_XS,
              bottom: DB_SPACE_XS
            })
            .backgroundColor(DB_COLOR_PRIMARY_CONTAINER)
            .borderRadius(DB_RADIUS_PILL)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Column({ space: DB_SPACE_SM }) {
          Row({ space: DB_SPACE_SM }) {
            Row()
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor(this.statusColor())
            Text(this.canOpenChat() || this.hubMode ? this.connectionLabel() : '尚未登录')
              .fontSize(DB_TEXT_TITLE)
              .fontWeight(FontWeight.Medium)
              .fontColor(DB_COLOR_ON_PRIMARY_CONTAINER)
              .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Text(this.accountEmail.length > 0 ? '账号：' + this.accountEmail : '登录后同步账号、设备与分身')
            .fontSize(DB_TEXT_BODY)
            .fontColor(DB_COLOR_ON_PRIMARY_CONTAINER)
          if (this.terminalName.length > 0) {
            Text('本机：' + this.terminalName + ' · ' + dbControlLabel(this.control, this.selfId))
              .fontSize(DB_TEXT_BODY)
              .fontColor(DB_COLOR_ON_PRIMARY_CONTAINER)
          }
          if (this.loggedIn) {
            Text('在线分身：' + this.onlineCount.toString() + ' 台')
              .fontSize(DB_TEXT_BODY)
              .fontColor(DB_COLOR_ON_PRIMARY_CONTAINER)
          }
        }
        .width('100%')
        .padding(DB_SPACE_LG)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(DB_COLOR_PRIMARY_CONTAINER)
        .borderRadius(DB_RADIUS_CARD)

        Column({ space: DB_SPACE_SM }) {
          Row() {
            Column({ space: DB_SPACE_XS }) {
              Text('聊天室')
                .fontSize(DB_TEXT_HEADING)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT)
              Text(this.hubMode ? '经 LAN / 中转连接已配对主终端' : (this.loggedIn ? '进入主终端聊天室，@分身下发任务' : '先登录账号，再进入聊天室'))
                .fontSize(DB_TEXT_BODY)
                .fontColor(COLOR_MUTED)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text('›')
              .fontSize(DB_TEXT_HEADLINE)
              .fontColor(COLOR_MUTED)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .padding(DB_SPACE_LG)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(COLOR_CARD)
        .borderRadius(DB_RADIUS_CARD)
        .border({ width: 1, color: DB_COLOR_OUTLINE })
        .onClick(() => {
          this.errorText = '';
          if (this.canOpenChat()) {
            this.screen = DbScreen.Chat;
          } else {
            this.screen = DbScreen.Login;
          }
        })

        Column({ space: DB_SPACE_SM }) {
          Row() {
            Column({ space: DB_SPACE_XS }) {
              Text('设置')
                .fontSize(DB_TEXT_HEADING)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_TEXT)
              Text('大模型接口与 Key')
                .fontSize(DB_TEXT_BODY)
                .fontColor(COLOR_MUTED)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Text('›')
              .fontSize(DB_TEXT_HEADLINE)
              .fontColor(COLOR_MUTED)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .padding(DB_SPACE_LG)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(COLOR_CARD)
        .borderRadius(DB_RADIUS_CARD)
        .border({ width: 1, color: DB_COLOR_OUTLINE })
        .onClick(() => {
          this.errorText = '';
          this.llmHint = '';
          this.screen = DbScreen.Settings;
        })

        if (this.errorText.length > 0) {
          Text(this.errorText)
            .fontSize(DB_TEXT_BODY)
            .fontColor(COLOR_DANGER)
        }
      }
      .width('100%')
      .padding({
        left: DB_SPACE_XL,
        right: DB_SPACE_XL,
        top: DB_SPACE_PAGE,
        bottom: DB_SPACE_XL
      })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .align(Alignment.TopStart)
  }

  @Builder
  LoginView(): void {
    Scroll() {
      Column({ space: DB_SPACE_LG }) {
        Row() {
          Text('‹ 返回')
            .fontSize(DB_TEXT_TITLE)
            .fontColor(COLOR_PRIMARY)
            .onClick(() => {
              this.errorText = '';
              this.screen = DbScreen.Home;
            })
          Blank()
          Text('登录主终端')
            .fontSize(DB_TEXT_TITLE_LARGE)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT)
          Blank()
          Text('      ')
            .fontSize(DB_TEXT_TITLE)
        }
        .width('100%')
        .padding({ top: DB_SPACE_MD })

        Column({ space: DB_SPACE_SM }) {
          Text('账号登录')
            .fontSize(DB_TEXT_HEADLINE)
            .fontWeight(FontWeight.Bold)
            .fontColor(COLOR_TEXT)
          Text('用邮箱和认证器里的 6 位动态码登录。每账号可登录一台桌面主终端与一台移动主终端。')
            .fontSize(DB_TEXT_BODY_LARGE)
            .fontColor(COLOR_MUTED)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        Column({ space: DB_SPACE_SM }) {
          Text('邮箱')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          TextInput({ text: this.email, placeholder: 'you@example.com' })
            .type(InputType.Email)
            .height(48)
            .backgroundColor(COLOR_SURFACE_CONTAINER)
            .borderRadius(DB_RADIUS_MD)
            .onChange((value: string) => {
              this.email = value;
            })
          Text('6 位动态码')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          TextInput({ text: this.totpCode, placeholder: '123456' })
            .type(InputType.Number)
            .maxLength(6)
            .height(48)
            .backgroundColor(COLOR_SURFACE_CONTAINER)
            .borderRadius(DB_RADIUS_MD)
            .onChange((value: string) => {
              this.totpCode = dbNormalizeCode(value);
            })
          Button(this.loginLabel())
            .width('100%')
            .height(48)
            .backgroundColor(COLOR_PRIMARY)
            .fontColor(DB_COLOR_ON_PRIMARY)
            .borderRadius(DB_RADIUS_MD)
            .enabled(!this.busy)
            .margin({ top: DB_SPACE_SM })
            .onClick(() => {
              this.doLogin().catch((err: Error) => {
                this.busy = false;
                this.errorText = err.message;
              });
            })
          if (this.errorText.length > 0) {
            Text(this.errorText)
              .fontSize(DB_TEXT_BODY)
              .fontColor(COLOR_DANGER)
          }
        }
        .width('100%')
        .padding(DB_SPACE_LG)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(COLOR_CARD)
        .borderRadius(DB_RADIUS_CARD)
        .border({ width: 1, color: DB_COLOR_OUTLINE })
      }
      .width('100%')
      .padding({
        left: DB_SPACE_XL,
        right: DB_SPACE_XL,
        top: DB_SPACE_MD,
        bottom: DB_SPACE_XL
      })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .align(Alignment.TopStart)
  }

  @Builder
  FileCard(line: DbChatLine): void {
    DbAttachmentCard({
      fileName: line.fileName,
      fileSizeText: line.fileSizeText,
      fileType: line.fileType,
      fileUrl: line.fileUrl,
      mine: line.mine,
      serverUrl: DB_DEFAULT_SERVER,
      terminalId: this.terminalId,
      terminalToken: this.terminalToken,
      onOpen: () => {
        this.openFile(line);
      },
      onSaveFile: () => {
        this.saveAttachment(line).catch((err: Error) => {
          this.noticeText = '';
          this.errorText = err.message;
        });
      }
    })
  }

  @Builder
  ChatView(): void {
    Column() {
      Row() {
        Text('‹ 首页')
          .fontSize(DB_TEXT_TITLE)
          .fontColor(COLOR_PRIMARY)
          .onClick(() => {
            this.errorText = '';
            this.screen = DbScreen.Home;
          })
        Blank()
        Column({ space: DB_SPACE_XS / 2 }) {
          Text('主终端聊天室')
            .fontSize(DB_TEXT_TITLE_LARGE)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT)
          Text(this.hubMode ? (this.hubConnected ? this.hubStatusText : '正在连接主终端…') : (this.chatConnected ? '云端连接正常' : '正在连接…'))
            .fontSize(DB_TEXT_CAPTION)
            .fontColor(COLOR_MUTED)
        }
        Blank()
        Text('设置')
          .fontSize(DB_TEXT_TITLE)
          .fontColor(COLOR_PRIMARY)
          .onClick(() => {
            this.llmHint = '';
            this.screen = DbScreen.Settings;
          })
      }
      .width('100%')
      .height(56)
      .padding({ left: DB_SPACE_LG, right: DB_SPACE_LG })
      .backgroundColor(COLOR_CARD)
      .border({ width: { bottom: 1 }, color: DB_COLOR_OUTLINE })
      Column({ space: DB_SPACE_XS }) {
        Text(this.controlBannerText())
          .fontSize(DB_TEXT_SMALL)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.isHolder() ? DB_COLOR_ON_PRIMARY : COLOR_WARN_TEXT)
        Text(this.observerHint())
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(this.isHolder() ? DB_COLOR_PRIMARY_CONTAINER : COLOR_WARN_TEXT)
      }
      .width('100%')
      .padding(DB_SPACE_MD)
      .alignItems(HorizontalAlign.Start)
      .backgroundColor(this.isHolder() ? COLOR_PRIMARY : COLOR_WARN_BG)
      .borderRadius(DB_RADIUS_MD)
      .margin({ top: DB_SPACE_SM })
      if (this.errorText.length > 0) {
        Text(this.errorText)
          .fontSize(12)
          .fontColor(COLOR_DANGER)
          .padding({ left: 16, right: 16, top: 6 })
      }
      if (this.noticeText.length > 0) {
        Text(this.noticeText)
          .fontSize(12)
          .fontColor(COLOR_MUTED)
          .padding({ left: 16, right: 16, top: 4 })
      }
      if (this.hubMode && this.hubTopics.length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            Text('大厅')
              .fontSize(DB_TEXT_SMALL)
              .fontColor(this.hubActiveTopicId.length === 0 ? DB_COLOR_ON_PRIMARY : COLOR_TEXT)
              .padding({
                left: DB_SPACE_MD,
                right: DB_SPACE_MD,
                top: DB_SPACE_SM,
                bottom: DB_SPACE_SM
              })
              .backgroundColor(this.hubActiveTopicId.length === 0 ? COLOR_PRIMARY : COLOR_CARD)
              .borderRadius(DB_RADIUS_PILL)
              .border({ width: 1, color: DB_COLOR_OUTLINE })
              .onClick(() => {
                this.hubActiveTopicId = '';
                this.chatLines = [];
                this.hubClient.requestHistory('lobby', '', 0, 0, 50);
              })
            ForEach(this.hubTopics, (topic: DbTopic) => {
              Text('#' + (topic.name ?? (topic.id ?? '')))
                .fontSize(DB_TEXT_SMALL)
                .fontColor((topic.id ?? '') === this.hubActiveTopicId ? DB_COLOR_ON_PRIMARY : COLOR_TEXT)
                .padding({
                  left: DB_SPACE_MD,
                  right: DB_SPACE_MD,
                  top: DB_SPACE_SM,
                  bottom: DB_SPACE_SM
                })
                .backgroundColor((topic.id ?? '') === this.hubActiveTopicId ? COLOR_PRIMARY : COLOR_CARD)
                .borderRadius(DB_RADIUS_PILL)
                .border({ width: 1, color: DB_COLOR_OUTLINE })
                .onClick(() => {
                  const id = topic.id ?? '';
                  this.hubActiveTopicId = id;
                  this.chatLines = [];
                  this.hubClient.requestHistory('lobby', id, 0, 0, 50);
                })
            }, (topic: DbTopic): string => topic.id ?? '')
          }
          .padding({ left: DB_SPACE_LG, right: DB_SPACE_LG, top: DB_SPACE_SM })
        }
        .scrollable(ScrollDirection.Horizontal)
        .width('100%')
      }
      if (this.deviceChips.length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.deviceChips, (device: DbDeviceChip) => {
              Row({ space: 6 }) {
                Row()
                  .width(7)
                  .height(7)
                  .borderRadius(4)
                  .backgroundColor(device.online ? COLOR_OK : DB_COLOR_OUTLINE)
                Column({ space: 1 }) {
                  Text(device.title)
                    .fontSize(DB_TEXT_SMALL)
                    .fontColor(COLOR_TEXT)
                  Text(device.subtitle)
                    .fontSize(DB_TEXT_CAPTION)
                    .fontColor(COLOR_MUTED)
                }
                .alignItems(HorizontalAlign.Start)
              }
              .padding({
                left: DB_SPACE_MD,
                right: DB_SPACE_MD,
                top: DB_SPACE_SM,
                bottom: DB_SPACE_SM
              })
              .backgroundColor(COLOR_CARD)
              .borderRadius(DB_RADIUS_PILL)
              .border({ width: 1, color: DB_COLOR_OUTLINE })
            }, (device: DbDeviceChip): string => device.id)
          }
          .padding({ left: DB_SPACE_LG, right: DB_SPACE_LG, top: DB_SPACE_SM })
        }
        .scrollable(ScrollDirection.Horizontal)
        .width('100%')
      }
      if (this.isHolder() && this.botChips.length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.botChips, (bot: DbBotChip) => {
              Row({ space: DB_SPACE_XS }) {
                Text('@' + bot.name)
                  .fontSize(DB_TEXT_SMALL)
                  .fontColor(bot.online ? COLOR_PRIMARY : COLOR_MUTED)
              }
              .padding({
                left: DB_SPACE_MD,
                right: DB_SPACE_MD,
                top: DB_SPACE_SM,
                bottom: DB_SPACE_SM
              })
              .backgroundColor(COLOR_CARD)
              .borderRadius(DB_RADIUS_PILL)
              .border({ width: 1, color: DB_COLOR_OUTLINE })
              .onClick(() => {
                this.mentionBot(bot);
              })
            }, (bot: DbBotChip): string => bot.id)
          }
          .padding({ left: DB_SPACE_LG, right: DB_SPACE_LG, top: DB_SPACE_SM })
        }
        .scrollable(ScrollDirection.Horizontal)
        .width('100%')
      }
      List({ space: 12, scroller: this.scroller }) {
        ForEach(this.chatLines, (line: DbChatLine) => {
          ListItem() {
            if (line.kind === 'system') {
              Row() {
                Text(line.text)
                  .fontSize(DB_TEXT_SMALL)
                  .fontColor(COLOR_MUTED)
                  .copyOption(CopyOptions.LocalDevice)
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
            } else if (line.kind === 'confirm') {
              Column({ space: DB_SPACE_SM }) {
                Text('待确认操作')
                  .fontSize(DB_TEXT_SMALL)
                  .fontColor(COLOR_WARN_TEXT)
                Text(line.confirmLabel.length > 0 ? line.confirmLabel : line.text)
                  .fontSize(DB_TEXT_TITLE)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(COLOR_TEXT)
                  .copyOption(CopyOptions.LocalDevice)
                if (line.confirmTarget.length > 0) {
                  Text(line.confirmTarget)
                    .fontSize(DB_TEXT_SMALL)
                    .fontColor(COLOR_MUTED)
                    .copyOption(CopyOptions.LocalDevice)
                    .maxLines(6)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                if (line.confirmStatus === 'pending' && this.isHolder()) {
                  Row({ space: DB_SPACE_SM }) {
                    Button('批准')
                      .height(36)
                      .fontSize(DB_TEXT_BODY)
                      .backgroundColor(COLOR_PRIMARY)
                      .fontColor(DB_COLOR_ON_PRIMARY)
                      .borderRadius(DB_RADIUS_MD)
                      .onClick(() => {
                        this.respondConfirm(line, true);
                      })
                    Button('拒绝')
                      .height(36)
                      .fontSize(DB_TEXT_BODY)
                      .backgroundColor(DB_COLOR_SURFACE_HIGH)
                      .fontColor(COLOR_TEXT)
                      .borderRadius(DB_RADIUS_MD)
                      .onClick(() => {
                        this.respondConfirm(line, false);
                      })
                    Blank()
                  }
                  .width('100%')
                } else if (line.confirmStatus === 'pending') {
                  Text('等待持权主终端确认')
                    .fontSize(DB_TEXT_SMALL)
                    .fontColor(COLOR_MUTED)
                } else {
                  Text(this.confirmStatusText(line.confirmStatus))
                    .fontSize(DB_TEXT_SMALL)
                    .fontColor(COLOR_MUTED)
                }
              }
              .alignItems(HorizontalAlign.Start)
              .padding(DB_SPACE_MD)
              .backgroundColor(COLOR_WARN_BG)
              .borderRadius(DB_RADIUS_CARD)
              .constraintSize({ maxWidth: '92%' })
            } else if (line.kind === 'file') {
              Row() {
                if (!line.mine) {
                  Column({ space: DB_SPACE_XS }) {
                    Text(line.sender)
                      .fontSize(DB_TEXT_SMALL)
                      .fontColor(COLOR_MUTED)
                    this.FileCard(line)
                    Text(line.timeText)
                      .fontSize(DB_TEXT_CAPTION)
                      .fontColor(COLOR_MUTED)
                  }
                  .alignItems(HorizontalAlign.Start)
                  Blank()
                } else {
                  Blank()
                  Column({ space: DB_SPACE_XS }) {
                    this.FileCard(line)
                    Text(line.timeText)
                      .fontSize(DB_TEXT_CAPTION)
                      .fontColor(DB_COLOR_PRIMARY_CONTAINER)
                  }
                  .alignItems(HorizontalAlign.End)
                }
              }
              .width('100%')
            } else if (line.mine) {
              Row() {
                Blank()
                Column({ space: DB_SPACE_XS }) {
                  Text(line.text)
                    .fontSize(DB_TEXT_BODY_LARGE)
                    .fontColor(DB_COLOR_ON_PRIMARY)
                    .copyOption(CopyOptions.LocalDevice)
                  Text(line.timeText)
                    .fontSize(DB_TEXT_CAPTION)
                    .fontColor(DB_COLOR_PRIMARY_CONTAINER)
                }
                .alignItems(HorizontalAlign.End)
                .padding(DB_SPACE_MD)
                .backgroundColor(COLOR_PRIMARY)
                .borderRadius(DB_RADIUS_CARD)
                .constraintSize({ maxWidth: '76%' })
              }
              .width('100%')
            } else {
              Row() {
                Column({ space: DB_SPACE_XS }) {
                  Text(line.sender)
                    .fontSize(DB_TEXT_SMALL)
                    .fontColor(COLOR_MUTED)
                  Text(line.text)
                    .fontSize(DB_TEXT_BODY_LARGE)
                    .fontColor(COLOR_TEXT)
                    .copyOption(CopyOptions.LocalDevice)
                  Text(line.timeText)
                    .fontSize(DB_TEXT_CAPTION)
                    .fontColor(COLOR_MUTED)
                }
                .alignItems(HorizontalAlign.Start)
                .padding(DB_SPACE_MD)
                .backgroundColor(COLOR_CARD)
                .borderRadius(DB_RADIUS_CARD)
                .border({ width: 1, color: DB_COLOR_OUTLINE })
                .constraintSize({ maxWidth: '82%' })
                Blank()
              }
              .width('100%')
            }
          }
        }, (line: DbChatLine): string => line.id)
      }
      .layoutWeight(1)
      .width('100%')
      .padding({ left: 16, right: 16, top: 8 })
      if (this.answering) {
        Text('主终端正在解析 @分身 指令…')
          .fontSize(DB_TEXT_SMALL)
          .fontColor(COLOR_PRIMARY)
          .padding({ left: DB_SPACE_LG, right: DB_SPACE_LG, top: DB_SPACE_XS })
      }
      if (this.uploadText.length > 0) {
        Text(this.uploadText)
          .fontSize(DB_TEXT_SMALL)
          .fontColor(COLOR_MUTED)
          .padding({ left: DB_SPACE_LG, right: DB_SPACE_LG, bottom: DB_SPACE_XS })
      }
      Row({ space: DB_SPACE_SM }) {
        Button(this.uploading ? '…' : '＋')
          .width(46)
          .height(46)
          .fontSize(DB_TEXT_HEADING)
          .backgroundColor(COLOR_SURFACE_CONTAINER)
          .fontColor(COLOR_TEXT)
          .borderRadius(DB_RADIUS_PILL)
          .enabled(this.canAttachFile())
          .bindMenu([
            {
              value: '发送文件',
              action: () => {
                this.startPick(false);
              }
            },
            {
              value: '发送图片 / 视频',
              action: () => {
                this.startPick(true);
              }
            }
          ])
        TextInput({ text: this.composeText, placeholder: '@分身 查看磁盘占用' })
          .layoutWeight(1)
          .height(46)
          .backgroundColor(COLOR_SURFACE_CONTAINER)
          .borderRadius(DB_RADIUS_PILL)
          .onChange((value: string) => {
            this.composeText = value;
          })
          .onSubmit(() => {
            this.sendMessage();
          })
        Button('发送')
          .height(46)
          .backgroundColor(COLOR_PRIMARY)
          .fontColor(DB_COLOR_ON_PRIMARY)
          .borderRadius(DB_RADIUS_PILL)
          .enabled(this.hubMode ? this.hubConnected : this.chatConnected)
          .onClick(() => {
            this.sendMessage();
          })
      }
      .width('100%')
      .padding({
        left: DB_SPACE_LG,
        right: DB_SPACE_LG,
        top: DB_SPACE_SM,
        bottom: DB_SPACE_LG
      })
      .backgroundColor(COLOR_CARD)
    }
    .width('100%')
    .height('100%')
  }

  private confirmStatusText(status: string): string {
    if (status === 'approved') {
      return '已批准';
    }
    if (status === 'rejected') {
      return '已拒绝';
    }
    if (status === 'expired') {
      return '已过期';
    }
    return status;
  }

  @Builder
  SettingsView(): void {
    Scroll() {
      Column({ space: DB_SPACE_LG }) {
        Row() {
          Text('‹ 返回')
            .fontSize(DB_TEXT_TITLE)
            .fontColor(COLOR_PRIMARY)
            .onClick(() => {
              this.errorText = '';
              this.screen = DbScreen.Home;
            })
          Blank()
          Text('设置')
            .fontSize(DB_TEXT_TITLE_LARGE)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT)
          Blank()
          Text('      ')
            .fontSize(DB_TEXT_TITLE)
        }
        .width('100%')
        .padding({ top: DB_SPACE_MD })

        Column({ space: DB_SPACE_SM }) {
          Text('大模型解析')
            .fontSize(DB_TEXT_TITLE_LARGE)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT)
          Text('选择供应商后自动填入接口地址；模型可从推荐列表选择，也可以手填。Key 只保存在本机，不上传服务器。')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          Text('供应商')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          Select(this.providerOptions())
            .selected(this.providerIndex())
            .value(this.llmProviderLabel)
            .width('100%')
            .backgroundColor(COLOR_SURFACE_CONTAINER)
            .borderRadius(DB_RADIUS_LG)
            .onSelect((index: number) => {
              this.selectLlmProvider(index);
            })
          if (this.llmCustomProvider) {
            Text('API 地址')
              .fontSize(DB_TEXT_SMALL)
              .fontColor(COLOR_MUTED)
            TextInput({ text: this.llmBaseUrl, placeholder: 'https://api.example.com/v1' })
              .height(48)
              .backgroundColor(COLOR_SURFACE_CONTAINER)
              .borderRadius(DB_RADIUS_LG)
              .onChange((value: string) => {
                this.llmBaseUrl = value;
              })
          }
          Text('API Key（可为空）')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          TextInput({ text: this.llmApiKey, placeholder: '本地模型可以不填写' })
            .type(InputType.Password)
            .height(48)
            .backgroundColor(COLOR_SURFACE_CONTAINER)
            .borderRadius(DB_RADIUS_LG)
            .onChange((value: string) => {
              this.llmApiKey = value;
            })
          Text('模型')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          if (this.llmModels.length > 0 && !this.llmCustomModel) {
            Select(this.modelOptions())
              .selected(this.modelIndex())
              .value(this.llmModel)
              .width('100%')
              .backgroundColor(COLOR_SURFACE_CONTAINER)
              .borderRadius(DB_RADIUS_LG)
              .onSelect((index: number) => {
                this.selectLlmModel(index);
              })
          } else {
            TextInput({ text: this.llmModel, placeholder: '例如 gpt-4o-mini、deepseek-chat' })
              .height(48)
              .backgroundColor(COLOR_SURFACE_CONTAINER)
              .borderRadius(DB_RADIUS_LG)
              .onChange((value: string) => {
                this.llmModel = value;
              })
          }
          if (this.llmModels.length > 0 && this.llmCustomModel) {
            Text('从推荐列表选择')
              .fontSize(DB_TEXT_SMALL)
              .fontColor(COLOR_PRIMARY)
              .onClick(() => {
                this.selectLlmModel(0);
              })
          }
        }
        .width('100%')
        .padding(DB_SPACE_LG)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(COLOR_CARD)
        .borderRadius(DB_RADIUS_CARD)
        .border({ width: 1, color: DB_COLOR_OUTLINE })

        Button('保存设置')
          .width('100%')
          .height(48)
          .backgroundColor(COLOR_PRIMARY)
          .fontColor(DB_COLOR_ON_PRIMARY)
          .borderRadius(DB_RADIUS_LG)
          .onClick(() => {
            this.saveSettings().catch((err: Error) => {
              this.errorText = err.message;
            });
          })
        if (this.llmHint.length > 0) {
          Text(this.llmHint)
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_OK)
        }
        if (this.errorText.length > 0) {
          Text(this.errorText)
            .fontSize(DB_TEXT_BODY)
            .fontColor(COLOR_DANGER)
        }

        Column({ space: DB_SPACE_SM }) {
          Text('Primary Hub 接入')
            .fontSize(DB_TEXT_TITLE_LARGE)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT)
          Text('已配对主终端可走局域网 48987 /hub-link，跨网走云端 relay；云端不可达时仍可经 LAN 通信。')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          Text('接入模式')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          Select(this.hubModeOptions())
            .selected(this.hubMode ? 1 : 0)
            .value(this.hubMode ? 'Primary Hub' : '云端 Room（兼容）')
            .width('100%')
            .backgroundColor(COLOR_SURFACE_CONTAINER)
            .borderRadius(DB_RADIUS_LG)
            .onSelect((index: number) => {
              this.hubMode = index === 1;
            })
          Text('Hub ID')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          TextInput({ text: this.hubId, placeholder: 'hub_xxxxxxxx' })
            .height(44)
            .backgroundColor(COLOR_SURFACE_CONTAINER)
            .borderRadius(DB_RADIUS_LG)
            .onChange((value: string) => {
              this.hubId = value;
            })
          Text('Hub 公钥（base64 Ed25519，32 字节）')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          TextInput({ text: this.hubPublicKey, placeholder: 'base64 公钥' })
            .height(44)
            .backgroundColor(COLOR_SURFACE_CONTAINER)
            .borderRadius(DB_RADIUS_LG)
            .onChange((value: string) => {
              this.hubPublicKey = value;
            })
          Text('LAN 地址（主机或完整 ws://host:port/hub-link）')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          Row({ space: DB_SPACE_SM }) {
            TextInput({ text: this.hubLanHost, placeholder: '192.168.1.10' })
              .layoutWeight(1)
              .height(44)
              .backgroundColor(COLOR_SURFACE_CONTAINER)
              .borderRadius(DB_RADIUS_LG)
              .onChange((value: string) => {
                this.hubLanHost = value;
              })
            TextInput({ text: this.hubLanPortText, placeholder: '48987' })
              .type(InputType.Number)
              .width(96)
              .height(44)
              .backgroundColor(COLOR_SURFACE_CONTAINER)
              .borderRadius(DB_RADIUS_LG)
              .onChange((value: string) => {
                this.hubLanPortText = value;
              })
          }
          .width('100%')
          Text('Relay 地址（可选，如 https://chat.laizutuan.com）')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          TextInput({ text: this.hubRelayUrl, placeholder: 'wss://host/api/hub/relay' })
            .height(44)
            .backgroundColor(COLOR_SURFACE_CONTAINER)
            .borderRadius(DB_RADIUS_LG)
            .onChange((value: string) => {
              this.hubRelayUrl = value;
            })
          Text('Relay 凭据（可选；留空复用账号/终端凭据）')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          TextInput({ text: this.hubRelayToken, placeholder: 'Bearer token' })
            .type(InputType.Password)
            .height(44)
            .backgroundColor(COLOR_SURFACE_CONTAINER)
            .borderRadius(DB_RADIUS_LG)
            .onChange((value: string) => {
              this.hubRelayToken = value;
            })
          Text('本机设备 ID：' + this.hubDeviceId)
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
            .copyOption(CopyOptions.LocalDevice)
          Text('本机配对公钥：' + this.hubLocalPublicKey)
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
            .copyOption(CopyOptions.LocalDevice)
          Text('本机 Key ID：' + this.hubLocalKeyId)
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
            .copyOption(CopyOptions.LocalDevice)
          Button('保存并连接')
            .width('100%')
            .height(44)
            .backgroundColor(COLOR_PRIMARY)
            .fontColor(DB_COLOR_ON_PRIMARY)
            .borderRadius(DB_RADIUS_LG)
            .onClick(() => {
              this.saveHubConfig().catch((err: Error) => {
                this.errorText = err.message;
              });
            })
          Button('断开主终端')
            .width('100%')
            .height(40)
            .backgroundColor(DB_COLOR_SURFACE_HIGH)
            .fontColor(COLOR_TEXT)
            .borderRadius(DB_RADIUS_LG)
            .onClick(() => {
              this.hubClient.stop();
              this.hubConnected = false;
              this.hubStatusText = '未连接主终端';
            })
          Text(this.hubStatusText)
            .fontSize(DB_TEXT_SMALL)
            .fontColor(this.hubConnected ? COLOR_OK : COLOR_MUTED)
        }
        .width('100%')
        .padding(DB_SPACE_LG)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(COLOR_CARD)
        .borderRadius(DB_RADIUS_CARD)
        .border({ width: 1, color: DB_COLOR_OUTLINE })

        Column({ space: DB_SPACE_SM }) {
          Text('账号')
            .fontSize(DB_TEXT_TITLE_LARGE)
            .fontWeight(FontWeight.Medium)
            .fontColor(COLOR_TEXT)
          Text(this.accountEmail.length > 0 ? '当前账号：' + this.accountEmail : '尚未登录账号')
            .fontSize(DB_TEXT_BODY)
            .fontColor(COLOR_MUTED)
          if (this.loggedIn) {
            Button('退出登录')
              .width('100%')
              .height(44)
              .backgroundColor(DB_COLOR_SURFACE_HIGH)
              .fontColor(COLOR_DANGER)
              .borderRadius(DB_RADIUS_LG)
              .onClick(() => {
                this.logout().catch((err: Error) => {
                  this.errorText = err.message;
                });
              })
          }
          Text('鸿蒙主终端 · v' + DB_APP_VERSION)
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
            .margin({ top: DB_SPACE_SM })
        }
        .width('100%')
        .padding(DB_SPACE_LG)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(COLOR_CARD)
        .borderRadius(DB_RADIUS_CARD)
        .border({ width: 1, color: DB_COLOR_OUTLINE })
      }
      .width('100%')
      .padding({
        left: DB_SPACE_XL,
        right: DB_SPACE_XL,
        top: DB_SPACE_MD,
        bottom: DB_SPACE_XL
      })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .align(Alignment.TopStart)
  }

  onBackPress(): boolean {
    if (this.imageViewerVisible) {
      this.closeImageViewer();
      return true;
    }
    if (this.videoPlaying) {
      this.videoPlaying = false;
      this.videoUri = '';
      this.videoTitle = '';
      return true;
    }
    return false;
  }

  @Builder
  VideoPlayerView(): void {
    Column() {
      Row() {
        Text('关闭')
          .fontSize(DB_TEXT_TITLE)
          .fontColor('#FFFFFF')
          .onClick(() => {
            this.videoPlaying = false;
            this.videoUri = '';
            this.videoTitle = '';
          })
        Blank()
        Text(this.videoTitle)
          .fontSize(DB_TEXT_TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '60%' })
        Blank()
        Text('      ')
          .fontSize(DB_TEXT_TITLE)
      }
      .width('100%')
      .height(56)
      .padding({ left: DB_SPACE_LG, right: DB_SPACE_LG })
      .alignItems(VerticalAlign.Center)
      Video({ src: this.videoUri })
        .width('100%')
        .layoutWeight(1)
        .controls(true)
        .autoPlay(true)
        .loop(false)
        .objectFit(ImageFit.Contain)
        .onError(() => {
          this.videoPlaying = false;
          this.videoUri = '';
          this.errorText = '视频无法播放，可能格式不受支持';
        })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }

  private viewerSource(): image.PixelMap | Resource {
    if (this.imageViewerFull !== undefined) {
      return this.imageViewerFull;
    }
    if (this.imageViewerThumb !== undefined) {
      return this.imageViewerThumb;
    }
    return $r('app.media.app_icon');
  }

  @Builder
  ImageViewerView(): void {
    Column() {
      Row() {
        Text('关闭')
          .fontSize(DB_TEXT_TITLE)
          .fontColor('#FFFFFF')
          .onClick(() => {
            this.closeImageViewer();
          })
        Blank()
        Text(this.imageViewerTitle.length > 0 ? this.imageViewerTitle : '查看图片')
          .fontSize(DB_TEXT_TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '60%' })
        Blank()
        Text('      ')
          .fontSize(DB_TEXT_TITLE)
      }
      .width('100%')
      .height(56)
      .padding({ left: DB_SPACE_LG, right: DB_SPACE_LG })
      .alignItems(VerticalAlign.Center)
      Stack({ alignContent: Alignment.Center }) {
        if (this.imageViewerFull !== undefined || this.imageViewerThumb !== undefined) {
          Image(this.viewerSource())
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .scale({ x: this.imageViewerScale, y: this.imageViewerScale })
            .translate({ x: this.imageViewerOffsetX, y: this.imageViewerOffsetY })
            .gesture(
              GestureGroup(GestureMode.Parallel,
                PinchGesture({ fingers: 2 })
                  .onActionStart(() => {
                    this.viewerPinchBaseScale = this.imageViewerScale;
                  })
                  .onActionUpdate((event: GestureEvent) => {
                    const next = this.viewerPinchBaseScale * event.scale;
                    this.imageViewerScale = Math.min(4, Math.max(1, next));
                  })
                  .onActionEnd(() => {
                    if (this.imageViewerScale <= 1.02) {
                      this.imageViewerScale = 1;
                      this.imageViewerOffsetX = 0;
                      this.imageViewerOffsetY = 0;
                    }
                  }),
                PanGesture({ fingers: 1, distance: 8 })
                  .onActionStart(() => {
                    this.viewerPanBaseX = this.imageViewerOffsetX;
                    this.viewerPanBaseY = this.imageViewerOffsetY;
                  })
                  .onActionUpdate((event: GestureEvent) => {
                    if (this.imageViewerScale <= 1) {
                      return;
                    }
                    this.imageViewerOffsetX = this.viewerPanBaseX + event.offsetX;
                    this.imageViewerOffsetY = this.viewerPanBaseY + event.offsetY;
                  }),
                TapGesture({ count: 2 })
                  .onAction(() => {
                    if (this.imageViewerScale > 1) {
                      this.imageViewerScale = 1;
                      this.imageViewerOffsetX = 0;
                      this.imageViewerOffsetY = 0;
                    } else {
                      this.imageViewerScale = 2.5;
                    }
                  })
              )
            )
        } else {
          LoadingProgress()
            .width(56)
            .height(56)
            .color('#FFFFFF')
        }
      }
      .width('100%')
      .layoutWeight(1)
      if (this.imageViewerLoading) {
        Text('正在加载原图…')
          .fontSize(DB_TEXT_SMALL)
          .fontColor('#DDDDDD')
          .padding({ top: DB_SPACE_SM, bottom: DB_SPACE_SM })
      }
      Row({ space: DB_SPACE_MD }) {
        Button(this.imageViewerSaving ? '保存中…' : '下载')
          .height(40)
          .fontSize(DB_TEXT_BODY)
          .backgroundColor('#33FFFFFF')
          .fontColor('#FFFFFF')
          .borderRadius(DB_RADIUS_PILL)
          .onClick(() => {
            this.downloadViewerImage().catch((err: Error) => {
              this.imageViewerSaving = false;
              this.errorText = err.message;
            });
          })
        SaveButton({
          icon: SaveIconStyle.FULL_FILLED,
          text: SaveDescription.SAVE_IMAGE,
          buttonType: ButtonType.Capsule
        })
          .height(40)
          .onClick((event: ClickEvent, result: SaveButtonOnClickResult) => {
            if (result === SaveButtonOnClickResult.SUCCESS) {
              this.saveViewerImageToGallery().catch((err: Error) => {
                this.imageViewerSaving = false;
                this.errorText = err.message;
              });
            } else {
              this.showToast('未获得相册保存授权');
            }
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ top: DB_SPACE_SM, bottom: DB_SPACE_LG })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }

  build() {
    Stack() {
      Column() {
        if (this.screen === DbScreen.Home) {
          this.HomeView()
        } else if (this.screen === DbScreen.Login) {
          this.LoginView()
        } else if (this.screen === DbScreen.Chat) {
          this.ChatView()
        } else {
          this.SettingsView()
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Start)
      .alignItems(HorizontalAlign.Start)
      .backgroundColor(COLOR_BG)
      if (this.videoPlaying) {
        this.VideoPlayerView()
      }
      if (this.imageViewerVisible) {
        this.ImageViewerView()
      }
    }
    .width('100%')
    .height('100%')
  }
}
