import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import {
  DB_APP_VERSION,
  DB_DEFAULT_SERVER,
  DbBotChip,
  DbBotDef,
  DbChatLine,
  DbCardField,
  DbConfirm,
  DbControlLease,
  DbDeviceChip,
  DbDeviceStatus,
  DbFileRef,
  DbFrame,
  DbInteraction,
  DbInteractionDetails,
  DbInteractionOption,
  DbLlmConfig,
  DbMember,
  DbMessage,
  DbPrimaryState,
  DbProgressStep,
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
import { DbInteractionCard } from '../components/DbInteractionCard';
import { DbAgent } from '../services/DbAgent';
import { DbStore } from '../store/DbStore';
import { HubClient } from '../hub/HubClient';
import { hubKeyFingerprint } from '../hub/HubCrypto';
import {
  HUB_EPOCH_KIND_ADVANCED,
  HUB_EPOCH_KIND_FIRST
} from '../hub/HubPure';
import { DbTopic } from '../hub/HubTypes';
import { HubUploadResult } from '../hub/HubBlobClient';
import { HubClientCacheStore } from '../hub/HubClientCache';
import {
  HubClientCacheSnapshot,
  HubClientCacheTopicScope
} from '../hub/HubClientCachePure';
import {
  hubAttachmentIdFromUrl,
  isHubAttachmentUrl
} from '../hub/HubBlobPure';
import {
  HubInteractionResolution,
  hubApplyInteractionResolution,
  hubConfirmBotIdOf,
  hubConfirmIdOf,
  hubConfirmOf,
  hubConfirmStatusLabel,
  hubConfirmTaskIdOf,
  hubHubErrorText,
  hubInteractionAllowFreeText,
  hubInteractionIdOf,
  hubInteractionIsExpired,
  hubInteractionKindLabel,
  hubInteractionOptions,
  hubInteractionStatusLabel,
  hubInteractionTaskIdOf,
  hubNormalizeConfirmStatus,
  hubNormalizeInteractionStatus,
  hubProgressPhaseLabel,
  hubProgressStatusLabel,
  hubProgressStatusTone
} from '../hub/HubMessagePure';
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
const HUB_INTERACTION_TIMEOUT_MS: number = 20000;
const HUB_CONFIRM_TIMEOUT_MS: number = 20000;
const HUB_CACHE_SAVE_DELAY_MS: number = 300;

class HubPendingInteraction {
  reqId: string;
  lineId: string;
  interactionId: string;
  answer: string;
  submittedAt: number;
  timer: number = -1;

  constructor(
    reqId: string,
    lineId: string,
    interactionId: string,
    answer: string,
    submittedAt: number
  ) {
    this.reqId = reqId;
    this.lineId = lineId;
    this.interactionId = interactionId;
    this.answer = answer;
    this.submittedAt = submittedAt;
  }
}

class HubPendingConfirm {
  reqId: string;
  lineId: string;
  confirmId: string;
  submittedAt: number;
  timer: number = -1;

  constructor(reqId: string, lineId: string, confirmId: string, submittedAt: number) {
    this.reqId = reqId;
    this.lineId = lineId;
    this.confirmId = confirmId;
    this.submittedAt = submittedAt;
  }
}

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
  @State hubHasMore: boolean = false;
  @State hubLoadingOlder: boolean = false;
  @State hubOfflineCache: boolean = false;
  @State hubCacheTimeText: string = '';
  @State hubCacheHasData: boolean = false;
  @State hubRemoteEpoch: number = 0;
  @State hubLastSeenEpoch: number = 0;
  @State hubEpochNotice: string = '';
  @State hubPinMismatch: boolean = false;
  @State hubPinMismatchText: string = '';
  @State hubPinCandidateHubId: string = '';
  @State hubPinCandidateKey: string = '';
  @State hubPinCandidateKeyId: string = '';
  @State hubPinOldFingerprint: string = '';
  @State hubPinNewFingerprint: string = '';
  @State hubPinConfirmInput: string = '';
  @State hubPairingCodeInput: string = '';
  @State hubPinActionError: string = '';
  @State hubPinBackupHubId: string = '';
  @State hubPinBackupPublicKey: string = '';
  @State hubPinBackupKeyId: string = '';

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
  private viewerLocalPath: string = '';
  private hubEverReady: boolean = false;
  private hubOldestSeq: number = 0;
  private hubLatestSeq: number = 0;
  private hubCatchupCursor: number = 0;
  private hubHistoryMode: string = 'initial';
  private hubHistoryLoading: boolean = false;
  private hubDownloadingIds: Set<string> = new Set<string>();
  private hubLocalPaths: Map<string, string> = new Map<string, string>();
  private hubDownloadTasks: Map<string, Promise<string>> = new Map<string, Promise<string>>();
  private hubCacheStore: HubClientCacheStore | null = null;
  private hubCacheSnapshot: HubClientCacheSnapshot | null = null;
  private hubScopeMessages: Map<string, DbMessage[]> = new Map<string, DbMessage[]>();
  private hubCacheSaveTimer: number = -1;
  private hubLoadedFromCache: boolean = false;
  private hubPendingInteractions: Map<string, HubPendingInteraction> =
    new Map<string, HubPendingInteraction>();
  private hubPendingConfirms: Map<string, HubPendingConfirm> = new Map<string, HubPendingConfirm>();
  private hubReqSeq: number = 0;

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
    this.hubRemoteEpoch = this.hubClient.remoteEpoch;
    this.hubLastSeenEpoch = this.hubClient.lastSeenEpoch;
    this.hubPinBackupHubId = this.hubClient.pinBackupId;
    this.hubPinBackupPublicKey = this.hubClient.pinBackupKey;
    this.hubPinBackupKeyId = this.hubClient.pinBackupKeyId;
  }

  private connectHub(): void {
    const hostContext = this.getUIContext().getHostContext();
    if (hostContext !== undefined) {
      this.hubClient.blob.setCacheDir(hostContext.cacheDir);
      if (this.hubCacheStore === null) {
        this.hubCacheStore = new HubClientCacheStore(hostContext.filesDir);
        this.hubCacheStore.cleanupExpired();
      }
    }
    if (this.hubCacheStore !== null && !this.hubEverReady && this.hubCacheSnapshot === null) {
      this.restoreHubCache(this.hubClient.config.hubId);
    }
    this.hubClient.blob.onCacheEvicted = (attachmentId: string, _path: string) => {
      this.hubLocalPaths.delete(attachmentId);
      this.updateHubFileLines(attachmentId, '', '缓存已清理，点击重新下载');
    };
    this.hubClient.blob.onNotice = (message: string) => {
      this.noticeText = message;
    };
    this.hubClient.blob.onProgress = (text: string) => {
      this.uploadText = text;
    };
    this.hubClient.blob.onError = (message: string) => {
      this.errorText = message;
    };
    this.hubClient.onStatus = (state: string, transport: string, message: string) => {
      this.hubConnected = state === 'ready';
      this.hubTransport = transport;
      if (state === 'pin_mismatch') {
        this.hubStatusText = '主终端公钥与本地 pin 不一致（需重新配对或确认新公钥）';
        this.failAllPending('主终端身份待确认，请重新配对或确认新公钥后重连');
        this.refreshOfflineCacheFlag();
        return;
      }
      if (state === 'ready') {
        this.hubStatusText = transport === 'relay' ? '主终端已连接（中转）' : '主终端已连接（局域网）';
        this.hubOfflineCache = false;
        this.errorText = '';
        this.hubClient.requestTopics(true);
        if (this.hubEverReady && this.hubLatestSeq > 0) {
          this.hubCatchupCursor = this.hubLatestSeq;
          this.noticeText = '主终端已重连，正在补齐断线期间消息…';
          this.requestHubHistory(0, this.hubCatchupCursor, 100, 'catchup');
        } else {
          if (this.hubLoadedFromCache) {
            this.prepareAuthorityRefresh();
          }
          this.requestHubHistory(0, 0, 50, this.hubEverReady ? 'topic' : 'initial');
        }
        this.hubEverReady = true;
      } else if (state === 'connecting') {
        this.hubStatusText = '正在连接主终端…';
      } else {
        this.hubStatusText = message.length > 0 ? ('未连接主终端：' + message) : '未连接主终端';
        this.failAllPending('与主终端的连接已断开，请重连后重试');
        this.refreshOfflineCacheFlag();
      }
    };
    this.hubClient.onError = (message: string) => {
      this.errorText = message;
    };
    this.hubClient.onMessage = (message: DbMessage) => {
      if (this.hubMode) {
        this.updateHubSeqFromMessage(message);
        this.recordHubMessage(message, this.hubActiveTopicId);
        this.settlePendingByMessage(message);
      }
      this.applyMessage(message);
      if (this.hubMode) {
        this.maybeAutoDownloadHubFile(message.file);
        this.scheduleHubCacheSave();
      }
    };
    this.hubClient.onTopics = (topics: DbTopic[]) => {
      this.hubTopics = topics;
      if (this.hubMode) {
        this.scheduleHubCacheSave();
      }
    };
    this.hubClient.onTopic = (topic: DbTopic) => {
      this.mergeHubTopic(topic);
      if (this.hubMode) {
        this.scheduleHubCacheSave();
      }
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
      this.applyHubHistory(messages, hasMore, latestSeq);
    };
    this.hubClient.onInteractionResolved = (
      taskId: string,
      interactionId: string,
      status: string,
      answer: string,
      interaction: DbInteraction | undefined,
      reqId: string
    ) => {
      this.handleInteractionResolved(
        taskId,
        interactionId,
        status,
        answer,
        interaction,
        reqId
      );
    };
    this.hubClient.onHubError = (
      code: string,
      message: string,
      fatal: boolean,
      reqId: string
    ) => {
      this.handleHubError(code, message, fatal, reqId);
    };
    this.hubClient.onEpoch = (
      remoteEpoch: number,
      lastSeenEpoch: number,
      previousLastSeenEpoch: number,
      kind: string
    ) => {
      this.hubRemoteEpoch = remoteEpoch;
      this.hubLastSeenEpoch = lastSeenEpoch;
      if (kind === HUB_EPOCH_KIND_ADVANCED) {
        const notice = '主终端已迁移 / epoch 更新：lastSeenEpoch ' +
          previousLastSeenEpoch.toString() + ' → ' + lastSeenEpoch.toString() +
          '（已更新本地记录，连接不阻断）';
        this.hubEpochNotice = notice;
        this.noticeText = notice;
      } else if (kind === HUB_EPOCH_KIND_FIRST) {
        const notice = '已首次记录主终端 epoch=' + lastSeenEpoch.toString();
        this.hubEpochNotice = notice;
        this.noticeText = notice;
      } else if (remoteEpoch > 0) {
        this.hubEpochNotice = '主终端 epoch=' + remoteEpoch.toString() +
          '（本地 lastSeenEpoch=' + lastSeenEpoch.toString() + '）';
      } else {
        this.hubEpochNotice = '主终端未上报 epoch（本地 lastSeenEpoch=' +
          lastSeenEpoch.toString() + '）';
      }
    };
    this.hubClient.onPinMismatch = (
      candidateHubId: string,
      candidateHubKey: string,
      candidateKeyId: string,
      oldHubPublicKey: string,
      message: string
    ) => {
      this.hubConnected = false;
      this.hubPinMismatch = true;
      this.hubPinMismatchText = message.length > 0
        ? message
        : '主终端可能已更换，需要重新配对或确认新公钥';
      this.hubPinCandidateHubId = candidateHubId;
      this.hubPinCandidateKey = candidateHubKey;
      this.hubPinCandidateKeyId = candidateKeyId;
      this.hubPinOldFingerprint = hubKeyFingerprint(oldHubPublicKey);
      this.hubPinNewFingerprint = hubKeyFingerprint(candidateHubKey);
      this.hubPinConfirmInput = '';
      this.hubPairingCodeInput = '';
      this.hubPinActionError = '';
      this.hubPinBackupHubId = this.hubClient.pinBackupId;
      this.hubPinBackupPublicKey = this.hubClient.pinBackupKey;
      this.hubPinBackupKeyId = this.hubClient.pinBackupKeyId;
      this.errorText = '主终端可能已更换，需要重新配对或确认新公钥';
    };
    this.selfId = this.hubClient.config.deviceId;
    this.hubClient.start();
  }

  private requestHubHistory(before: number, afterSeq: number, limit: number, mode: string): void {
    if (!this.hubConnected) {
      return;
    }
    this.hubHistoryMode = mode;
    this.hubHistoryLoading = true;
    const sent = this.hubClient.requestHistory('lobby', this.hubActiveTopicId, before, afterSeq, limit);
    if (!sent) {
      this.hubHistoryLoading = false;
      this.hubLoadingOlder = false;
      this.errorText = '历史请求发送失败：链路尚未就绪';
    }
  }

  private applyHubHistory(messages: DbMessage[], hasMore: boolean, latestSeq: number): void {
    const incoming: DbChatLine[] = [];
    for (let i = 0; i < messages.length; i++) {
      incoming.push(this.toLine(messages[i]));
      this.recordHubMessage(messages[i], this.hubActiveTopicId);
    }
    this.hubLoadedFromCache = false;
    const mode = this.hubHistoryMode;
    this.chatLines = this.mergeLines(this.chatLines, incoming);
    this.hubHistoryLoading = false;
    this.hubLoadingOlder = false;
    if (latestSeq > this.hubLatestSeq) {
      this.hubLatestSeq = latestSeq;
    }
    if (mode === 'catchup') {
      let cursor = this.hubCatchupCursor;
      for (let i = 0; i < messages.length; i++) {
        const seq = messages[i].seq ?? 0;
        if (seq > cursor) {
          cursor = seq;
        }
      }
      this.hubCatchupCursor = cursor;
      if (cursor > this.hubLatestSeq) {
        this.hubLatestSeq = cursor;
      }
      if (hasMore && cursor > 0) {
        this.requestHubHistory(0, cursor, 100, 'catchup');
      } else {
        this.noticeText = '';
      }
    } else {
      this.hubHasMore = hasMore;
    }
    this.updateHubSeqBounds(messages);
    if (mode !== 'older') {
      this.scrollToBottom();
    }
    if (this.hubMode) {
      for (let i = 0; i < messages.length; i++) {
        this.maybeAutoDownloadHubFile(messages[i].file);
      }
      this.scheduleHubCacheSave();
    }
  }

  // ---------------------------------------------------------------------------
  // 离线只读缓存（按 hubId 隔离；只保存消息/主题投影，不保存凭据）
  // ---------------------------------------------------------------------------

  private restoreHubCache(hubId: string): void {
    const store = this.hubCacheStore;
    if (store === null) {
      return;
    }
    let snapshot: HubClientCacheSnapshot | null = null;
    const trimmed = hubId.trim();
    if (trimmed.length > 0) {
      snapshot = store.loadHub(trimmed);
    } else {
      snapshot = store.loadActive();
    }
    if (snapshot === null) {
      this.hubCacheHasData = false;
      return;
    }
    this.hubCacheSnapshot = snapshot;
    this.hubLoadedFromCache = true;
    this.hubCacheHasData = true;
    this.hubCacheTimeText = dbFormatTime(snapshot.updatedAt);
    this.hubTopics = snapshot.topics;
    this.hubScopeMessages.clear();
    this.hubScopeMessages.set('', snapshot.lobbyMessages);
    for (let i = 0; i < snapshot.topicMessages.length; i++) {
      const scope = snapshot.topicMessages[i];
      this.hubScopeMessages.set(scope.topicId, scope.messages);
    }
    this.showCachedTopic(this.hubActiveTopicId, false);
    this.hubOfflineCache = true;
  }

  private showCachedTopic(topicId: string, announce: boolean): void {
    const cached = this.hubScopeMessages.get(topicId) ?? [];
    const lines: DbChatLine[] = [];
    for (let i = 0; i < cached.length; i++) {
      lines.push(this.toLine(cached[i]));
    }
    this.chatLines = this.mergeLines([], lines);
    this.hubHasMore = false;
    this.hubOldestSeq = 0;
    this.hubLatestSeq = 0;
    this.updateHubSeqBounds(cached);
    if (announce) {
      if (lines.length === 0) {
        this.noticeText = '该主题暂无离线缓存';
      } else {
        this.noticeText = '只读缓存 / 未连接主终端';
      }
    }
  }

  private prepareAuthorityRefresh(): void {
    const topicId = this.hubActiveTopicId;
    this.hubScopeMessages.delete(topicId);
    this.chatLines = [];
    this.hubHasMore = false;
    this.hubOldestSeq = 0;
    this.hubLatestSeq = 0;
    this.hubCatchupCursor = 0;
  }

  private refreshOfflineCacheFlag(): void {
    if (!this.hubMode) {
      this.hubOfflineCache = false;
      return;
    }
    this.hubOfflineCache = !this.hubConnected &&
      (this.hubCacheHasData || this.hubCacheSnapshot !== null || this.hubScopeMessages.size > 0);
    if (this.hubOfflineCache && this.hubCacheTimeText.length === 0 &&
      this.hubCacheSnapshot !== null) {
      this.hubCacheTimeText = dbFormatTime(this.hubCacheSnapshot.updatedAt);
    }
  }

  private recordHubMessage(message: DbMessage, fallbackTopicId: string): void {
    if (!this.hubMode) {
      return;
    }
    const msgTopic = (message.topicId ?? '').trim();
    const key = msgTopic.length > 0 ? msgTopic : fallbackTopicId;
    const current = this.hubScopeMessages.get(key) ?? [];
    const next: DbMessage[] = [];
    let replaced = false;
    let id = (message.id ?? '').trim();
    if (id.length === 0) {
      id = dbNewId();
    }
    for (let i = 0; i < current.length; i++) {
      if ((current[i].id ?? '') === id) {
        next.push(message);
        replaced = true;
      } else {
        next.push(current[i]);
      }
    }
    if (!replaced) {
      next.push(message);
    }
    if (next.length > 300) {
      next.splice(0, next.length - 300);
    }
    this.hubScopeMessages.set(key, next);
  }

  private replaceHubMessage(message: DbMessage): void {
    const msgTopic = (message.topicId ?? '').trim();
    const key = msgTopic.length > 0 ? msgTopic : this.hubActiveTopicId;
    const current = this.hubScopeMessages.get(key);
    if (current === undefined) {
      return;
    }
    const next: DbMessage[] = [];
    for (let i = 0; i < current.length; i++) {
      if ((current[i].id ?? '') === (message.id ?? '')) {
        next.push(message);
      } else {
        next.push(current[i]);
      }
    }
    this.hubScopeMessages.set(key, next);
  }

  private scheduleHubCacheSave(): void {
    if (!this.hubMode || this.hubCacheStore === null) {
      return;
    }
    if (this.hubCacheSaveTimer !== -1) {
      clearTimeout(this.hubCacheSaveTimer);
    }
    this.hubCacheSaveTimer = setTimeout(() => {
      this.hubCacheSaveTimer = -1;
      this.persistHubCache();
    }, HUB_CACHE_SAVE_DELAY_MS);
  }

  private persistHubCache(): void {
    const store = this.hubCacheStore;
    if (!this.hubMode || !this.hubConnected || store === null) {
      return;
    }
    const hubId = this.hubClient.config.hubId.trim();
    if (hubId.length === 0) {
      return;
    }
    const lobby = this.hubScopeMessages.get('') ?? [];
    const scopes: HubClientCacheTopicScope[] = [];
    this.hubScopeMessages.forEach((messages: DbMessage[], key: string) => {
      if (key.trim().length > 0 && messages.length > 0) {
        scopes.push({ 'topicId': key, 'messages': messages });
      }
    });
    const snapshot: HubClientCacheSnapshot = {
      'hubId': hubId,
      'updatedAt': Date.now(),
      'lobbyMessages': lobby,
      'topicMessages': scopes,
      'topics': this.hubTopics
    };
    store.save(snapshot);
    this.hubCacheSnapshot = snapshot;
    this.hubCacheHasData = true;
    this.hubCacheTimeText = dbFormatTime(snapshot.updatedAt);
  }

  private clearHubRuntimeCacheState(): void {
    if (this.hubCacheSaveTimer !== -1) {
      clearTimeout(this.hubCacheSaveTimer);
      this.hubCacheSaveTimer = -1;
    }
    this.hubScopeMessages.clear();
    this.hubCacheSnapshot = null;
    this.hubLoadedFromCache = false;
    this.hubCacheHasData = false;
    this.hubCacheTimeText = '';
    this.hubOfflineCache = false;
    this.hubTopics = [];
    this.chatLines = [];
    this.hubActiveTopicId = '';
    this.hubHasMore = false;
    this.hubLoadingOlder = false;
    this.hubHistoryLoading = false;
    this.hubOldestSeq = 0;
    this.hubLatestSeq = 0;
    this.hubCatchupCursor = 0;
  }

  private reconnectHub(): void {
    this.errorText = '';
    this.noticeText = '正在重连主终端…';
    this.hubClient.stop();
    this.hubConnected = false;
    this.refreshOfflineCacheFlag();
    this.connectHub();
  }

  private hubPinFingerprintText(publicKey: string): string {
    const fp = hubKeyFingerprint(publicKey);
    if (fp.length === 0) {
      return '（无/非法公钥）';
    }
    const groups: string[] = [];
    for (let i = 0; i < fp.length; i += 4) {
      groups.push(fp.substring(i, i + 4));
    }
    return groups.join(' ');
  }

  private hubPinConfirmCode(): string {
    const fp = hubKeyFingerprint(this.hubPinCandidateKey);
    return fp.length >= 8 ? fp.substring(0, 8).toUpperCase() : '';
  }

  private async hubConfirmNewPin(): Promise<void> {
    const trimmedKey = this.hubPinConfirmInput.trim();
    const trimmedCode = this.hubPairingCodeInput.trim().toUpperCase();
    let newKey = trimmedKey;
    if (newKey.length === 0) {
      const expectedCode = this.hubPinConfirmCode();
      if (trimmedCode.length === 0) {
        this.hubPinActionError = '请输入新的主终端公钥，或输入新公钥指纹确认码（前 8 位）';
        return;
      }
      if (expectedCode.length === 0 || trimmedCode !== expectedCode) {
        this.hubPinActionError = '确认码不匹配（应为新公钥指纹前 8 位）';
        return;
      }
      newKey = this.hubPinCandidateKey;
    } else if (trimmedCode.length > 0 && trimmedCode !== this.hubPinConfirmCode()) {
      this.hubPinActionError = '确认码不匹配（应为新公钥指纹前 8 位）';
      return;
    }
    if (newKey.length === 0) {
      this.hubPinActionError = '未获取到候选新公钥，请改用「重新配对」填写公钥';
      return;
    }
    const error = await this.hubClient.confirmPinChange(
      newKey,
      this.hubPinCandidateHubId,
      this.hubPinCandidateKeyId
    );
    if (error.length > 0) {
      this.hubPinActionError = error;
      return;
    }
    this.applyHubStates();
    this.hubPinMismatch = false;
    this.hubPinMismatchText = '';
    this.hubPinActionError = '';
    this.hubPinConfirmInput = '';
    this.hubPairingCodeInput = '';
    this.hubEpochNotice = '';
    this.errorText = '';
    this.hubConnected = false;
    this.hubStatusText = '正在连接主终端…';
    this.noticeText = '已确认新主终端公钥并更新本地 pin，正在重新连接…';
    this.connectHub();
  }

  private async hubRepairPair(): Promise<void> {
    await this.hubClient.beginRepairPin();
    this.applyHubStates();
    this.hubPinMismatch = false;
    this.hubPinMismatchText = '';
    this.hubPinActionError = '';
    this.hubPinConfirmInput = '';
    this.hubPairingCodeInput = '';
    this.hubConnected = false;
    this.errorText = '';
    this.hubStatusText = '已清空旧 pin，请填写新主终端公钥后保存并连接';
    this.noticeText = '重新配对：请在下方填写新主终端公钥并点击「保存并连接」';
  }

  private hubCancelPinChange(): void {
    this.hubClient.cancelPinMismatch();
    this.hubPinMismatch = false;
    this.hubPinMismatchText = '';
    this.hubPinActionError = '';
    this.hubPinConfirmInput = '';
    this.hubPairingCodeInput = '';
    this.errorText = '';
    this.noticeText = '已取消公钥变更，保留原主终端配置与 pin';
  }

  private async hubRestorePinBackup(): Promise<void> {
    const error = await this.hubClient.restorePinBackup();
    if (error.length > 0) {
      this.hubPinActionError = error;
      return;
    }
    this.applyHubStates();
    this.hubPinMismatch = false;
    this.hubPinMismatchText = '';
    this.hubPinActionError = '';
    this.hubEpochNotice = '';
    this.errorText = '';
    this.hubConnected = false;
    this.hubStatusText = '正在连接主终端…';
    this.noticeText = '已恢复旧主终端公钥备份，正在重新连接…';
    this.connectHub();
  }

  // ---------------------------------------------------------------------------
  // 交互/确认回包、超时与错误处理
  // ---------------------------------------------------------------------------

  private nextHubReqId(prefix: string): string {
    this.hubReqSeq += 1;
    return prefix + '_' + Date.now().toString() + '_' + this.hubReqSeq.toString();
  }

  private updateInteractionFeedback(
    lineId: string,
    submitting: boolean,
    error: string,
    retryAnswer: string
  ): void {
    const index = this.chatLines.findIndex((item: DbChatLine): boolean => item.id === lineId);
    if (index < 0) {
      return;
    }
    const copy = this.chatLines.slice();
    const line = this.cloneLine(copy[index]);
    line.interactionSubmitting = submitting;
    line.interactionError = error;
    line.interactionRetryAnswer = retryAnswer;
    copy[index] = line;
    this.chatLines = copy;
  }

  private clearInteractionPending(reqId: string): void {
    if (reqId.length === 0) {
      return;
    }
    const pending = this.hubPendingInteractions.get(reqId);
    if (pending === undefined) {
      return;
    }
    if (pending.timer !== -1) {
      clearTimeout(pending.timer);
    }
    this.hubPendingInteractions.delete(reqId);
  }

  private clearConfirmPending(reqId: string): void {
    if (reqId.length === 0) {
      return;
    }
    const pending = this.hubPendingConfirms.get(reqId);
    if (pending === undefined) {
      return;
    }
    if (pending.timer !== -1) {
      clearTimeout(pending.timer);
    }
    this.hubPendingConfirms.delete(reqId);
  }

  private failInteractionPending(reqId: string, message: string): void {
    const pending = this.hubPendingInteractions.get(reqId);
    if (pending === undefined) {
      return;
    }
    this.clearInteractionPending(reqId);
    this.updateInteractionFeedback(pending.lineId, false, message, pending.answer);
  }

  private failConfirmPending(reqId: string, message: string): void {
    const pending = this.hubPendingConfirms.get(reqId);
    if (pending === undefined) {
      return;
    }
    this.clearConfirmPending(reqId);
    this.updateConfirmSubmitting(pending.lineId, false);
    if (message.length > 0) {
      this.errorText = message;
    }
  }

  private failAllPending(message: string): void {
    const interactionKeys: string[] = [];
    this.hubPendingInteractions.forEach((_value: HubPendingInteraction, key: string) => {
      interactionKeys.push(key);
    });
    for (let i = 0; i < interactionKeys.length; i++) {
      this.failInteractionPending(interactionKeys[i], message);
    }
    const confirmKeys: string[] = [];
    this.hubPendingConfirms.forEach((_value: HubPendingConfirm, key: string) => {
      confirmKeys.push(key);
    });
    for (let i = 0; i < confirmKeys.length; i++) {
      this.failConfirmPending(confirmKeys[i], message);
    }
  }

  private settlePendingByMessage(message: DbMessage): void {
    const interaction = message.interaction;
    if (interaction !== undefined) {
      const iid = (interaction.interactionId ?? '').trim().length > 0
        ? (interaction.interactionId ?? '').trim()
        : (message.id ?? '');
      const status = hubNormalizeInteractionStatus(interaction.status ?? 'pending');
      if (status !== 'pending' && iid.length > 0) {
        const matched: string[] = [];
        this.hubPendingInteractions.forEach((pending: HubPendingInteraction, key: string) => {
          if (pending.interactionId === iid) {
            matched.push(key);
          }
        });
        for (let i = 0; i < matched.length; i++) {
          this.clearInteractionPending(matched[i]);
        }
      }
    }
    const confirm = hubConfirmOf(message);
    if (confirm !== undefined) {
      const status = hubNormalizeConfirmStatus(confirm.status ?? 'pending');
      if (status !== 'pending') {
        const cid = hubConfirmIdOf(message);
        const matched: string[] = [];
        this.hubPendingConfirms.forEach((pending: HubPendingConfirm, key: string) => {
          if (pending.confirmId === cid) {
            matched.push(key);
          }
        });
        for (let i = 0; i < matched.length; i++) {
          this.clearConfirmPending(matched[i]);
        }
      }
    }
  }

  private handleInteractionResolved(
    taskId: string,
    interactionId: string,
    status: string,
    answer: string,
    interaction: DbInteraction | undefined,
    reqId: string
  ): void {
    const matchedReq: string[] = [];
    this.hubPendingInteractions.forEach((pending: HubPendingInteraction, key: string) => {
      if ((reqId.length > 0 && pending.reqId === reqId) ||
        (interactionId.length > 0 && pending.interactionId === interactionId)) {
        matchedReq.push(key);
      }
    });
    for (let i = 0; i < matchedReq.length; i++) {
      this.clearInteractionPending(matchedReq[i]);
    }
    const resolvedBy = interaction !== undefined ? (interaction.answeredBy ?? '') : '';
    const answeredAt = interaction !== undefined && (interaction.answeredAt ?? 0) > 0
      ? (interaction.answeredAt ?? 0)
      : Date.now();
    const resolution: HubInteractionResolution = {
      'interactionId': interactionId,
      'status': status,
      'answer': answer,
      'answeredBy': resolvedBy,
      'answeredAt': answeredAt,
      'interaction': interaction
    };
    let updated = false;
    const next: DbChatLine[] = [];
    for (let i = 0; i < this.chatLines.length; i++) {
      const line = this.chatLines[i];
      if (interactionId.length > 0 && line.interactionId === interactionId) {
        const copy = this.cloneLine(line);
        const normalized = hubNormalizeInteractionStatus(
          status.length > 0
            ? status
            : (interaction !== undefined ? (interaction.status ?? '') : line.interactionStatus)
        );
        copy.interactionStatus = normalized;
        if (answer.length > 0) {
          copy.interactionAnswer = answer;
        } else if (interaction !== undefined && (interaction.answer ?? '').length > 0) {
          copy.interactionAnswer = interaction.answer ?? '';
        }
        if (resolvedBy.length > 0) {
          copy.interactionResponder = resolvedBy;
        }
        if (normalized !== 'pending') {
          copy.interactionExpired = false;
        }
        copy.interactionSubmitting = false;
        copy.interactionError = '';
        copy.interactionRetryAnswer = '';
        next.push(copy);
        updated = true;
      } else {
        next.push(line);
      }
    }
    if (updated) {
      this.chatLines = next;
    }
    if (interactionId.length > 0) {
      this.updateCachedInteractionResolution(interactionId, resolution);
    }
    this.errorText = '';
    const statusLabel = hubInteractionStatusLabel(
      status.length > 0 ? status : (interaction !== undefined ? (interaction.status ?? '') : ''),
      false
    );
    this.noticeText = '交互回答已确认：' + statusLabel;
    this.scheduleHubCacheSave();
  }

  private updateCachedInteractionResolution(
    interactionId: string,
    resolution: HubInteractionResolution
  ): void {
    const keys: string[] = [];
    this.hubScopeMessages.forEach((_messages: DbMessage[], key: string) => {
      keys.push(key);
    });
    for (let k = 0; k < keys.length; k++) {
      const key = keys[k];
      const messages = this.hubScopeMessages.get(key);
      if (messages === undefined) {
        continue;
      }
      const next: DbMessage[] = [];
      let changed = false;
      for (let i = 0; i < messages.length; i++) {
        const msg = messages[i];
        const iid = msg.interaction !== undefined ? hubInteractionIdOf(msg.interaction) : '';
        if (iid === interactionId || (iid.length === 0 && (msg.id ?? '') === interactionId)) {
          next.push(hubApplyInteractionResolution(msg, resolution));
          changed = true;
        } else {
          next.push(msg);
        }
      }
      if (changed) {
        this.hubScopeMessages.set(key, next);
      }
    }
  }

  private handleHubError(code: string, message: string, fatal: boolean, reqId: string): void {
    const text = hubHubErrorText(code, message);
    this.errorText = text;
    let handled = false;
    if (reqId.length > 0) {
      const interaction = this.hubPendingInteractions.get(reqId);
      if (interaction !== undefined) {
        this.failInteractionPending(reqId, text);
        handled = true;
      } else {
        const confirm = this.hubPendingConfirms.get(reqId);
        if (confirm !== undefined) {
          this.failConfirmPending(reqId, text);
          handled = true;
        }
      }
    }
    if (!handled && reqId.length === 0 && !fatal) {
      const normalized = code.trim().toLowerCase();
      const requestScoped = normalized === 'not_found' || normalized === 'invalid_args' ||
        normalized === 'bad_frame';
      if (requestScoped) {
        let latestReqId = '';
        let latestAt = -1;
        let latestIsInteraction = false;
        this.hubPendingInteractions.forEach((pending: HubPendingInteraction, key: string) => {
          if (pending.submittedAt > latestAt) {
            latestAt = pending.submittedAt;
            latestReqId = key;
            latestIsInteraction = true;
          }
        });
        this.hubPendingConfirms.forEach((pending: HubPendingConfirm, key: string) => {
          if (pending.submittedAt > latestAt) {
            latestAt = pending.submittedAt;
            latestReqId = key;
            latestIsInteraction = false;
          }
        });
        if (latestReqId.length > 0) {
          if (latestIsInteraction) {
            this.failInteractionPending(latestReqId, text);
          } else {
            this.failConfirmPending(latestReqId, text);
          }
        }
      }
    }
    // 非致命 hub_error 不关闭会话、不改 hubConnected；仅提示并按待处理请求回滚等待态。
  }

  private updateHubSeqFromMessage(message: DbMessage): void {
    const msgTopic = message.topicId ?? '';
    if (msgTopic !== this.hubActiveTopicId) {
      return;
    }
    const seq = message.seq ?? 0;
    if (seq > 0) {
      if (seq > this.hubLatestSeq) {
        this.hubLatestSeq = seq;
      }
      if (this.hubOldestSeq === 0 || seq < this.hubOldestSeq) {
        this.hubOldestSeq = seq;
      }
    }
  }

  private updateHubSeqBounds(messages: DbMessage[]): void {
    for (let i = 0; i < messages.length; i++) {
      const seq = messages[i].seq ?? 0;
      if (seq <= 0) {
        continue;
      }
      if (this.hubOldestSeq === 0 || seq < this.hubOldestSeq) {
        this.hubOldestSeq = seq;
      }
      if (seq > this.hubLatestSeq) {
        this.hubLatestSeq = seq;
      }
    }
  }

  private selectHubTopic(topicId: string): void {
    this.hubActiveTopicId = topicId;
    this.hubHasMore = false;
    this.hubOldestSeq = 0;
    this.hubLatestSeq = 0;
    this.hubHistoryLoading = false;
    this.hubLoadingOlder = false;
    this.errorText = '';
    if (!this.hubConnected) {
      this.showCachedTopic(topicId, true);
      return;
    }
    this.chatLines = [];
    this.requestHubHistory(0, 0, 50, 'topic');
  }

  private loadOlderHubHistory(): void {
    if (!this.hubMode || this.hubLoadingOlder || this.hubHistoryLoading) {
      return;
    }
    if (!this.hubHasMore || this.hubOldestSeq <= 0) {
      return;
    }
    if (!this.hubConnected) {
      this.errorText = '未连接主终端，无法加载更早消息';
      return;
    }
    this.hubLoadingOlder = true;
    this.requestHubHistory(this.hubOldestSeq, 0, 50, 'older');
  }

  private mergeLines(existing: DbChatLine[], incoming: DbChatLine[]): DbChatLine[] {
    const byId: Map<string, DbChatLine> = new Map<string, DbChatLine>();
    for (let i = 0; i < existing.length; i++) {
      byId.set(existing[i].id, existing[i]);
    }
    for (let i = 0; i < incoming.length; i++) {
      byId.set(incoming[i].id, incoming[i]);
    }
    const merged: DbChatLine[] = [];
    byId.forEach((value: DbChatLine, key: string) => {
      merged.push(value);
    });
    merged.sort((a: DbChatLine, b: DbChatLine): number => {
      if (a.seq > 0 && b.seq > 0) {
        return a.seq - b.seq;
      }
      if (a.seq > 0 && b.seq <= 0) {
        return -1;
      }
      if (a.seq <= 0 && b.seq > 0) {
        return 1;
      }
      return a.createdAtMs - b.createdAtMs;
    });
    return merged;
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
    const previousHubId = cfg.hubId.trim();
    const previousMode = cfg.mode;
    const nextMode = this.hubMode ? 'hub' : 'cloud';
    const nextHubId = this.hubId.trim();
    cfg.mode = nextMode;
    cfg.hubId = nextHubId;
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
    this.hubPinMismatch = false;
    this.hubPinMismatchText = '';
    this.hubPinActionError = '';
    this.hubEpochNotice = '';
    this.hubRemoteEpoch = 0;
    this.hubLastSeenEpoch = this.hubClient.lastSeenEpoch;
    this.hubPinBackupHubId = this.hubClient.pinBackupId;
    this.hubPinBackupPublicKey = this.hubClient.pinBackupKey;
    this.hubPinBackupKeyId = this.hubClient.pinBackupKeyId;
    this.hubMode = cfg.mode === 'hub';
    this.chatLink.stop();
    this.agentLink.stop();
    this.chatConnected = false;
    this.agentConnected = false;
    this.failAllPending('已切换/保存 Hub 配置，请等待重新连接后重试');
    this.hubClient.stop();
    const hubChanged = previousHubId !== nextHubId ||
      (previousMode === 'hub') !== (nextMode === 'hub');
    if (hubChanged && previousHubId.length > 0 && this.hubCacheStore !== null) {
      this.hubCacheStore.clearHub(previousHubId);
    }
    if (hubChanged) {
      this.clearHubRuntimeCacheState();
      this.hubEverReady = false;
    } else if (this.hubMode) {
      this.restoreHubCache(nextHubId);
    }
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
    let kind = message.kind ?? 'text';
    const progress = message.progress;
    const hasProgress = progress !== undefined && (progress.label ?? '').trim().length > 0;
    const interaction = message.interaction;
    const confirm = hubConfirmOf(message);
    const card = message.card;
    if (hasProgress) {
      kind = 'progress';
    } else if (interaction !== undefined && kind !== 'system') {
      kind = 'interaction';
    } else if (confirm !== undefined && kind !== 'system') {
      kind = 'confirm';
    } else if (card !== undefined && (card.title ?? '').trim().length > 0) {
      kind = 'card';
    }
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
    const fileUrl = file !== undefined ? (file.url ?? '') : '';
    const fileType = file !== undefined ? (file.contentType ?? '') : '';
    const fileSize = file !== undefined ? (file.size ?? 0) : 0;
    const fileId = file !== undefined
      ? ((file.id ?? '').trim().length > 0 ? (file.id ?? '').trim() : hubAttachmentIdFromUrl(fileUrl))
      : '';
    let fileLocalPath = '';
    let fileStateText = '';
    if (this.hubMode && isHubAttachmentUrl(fileUrl)) {
      const cachedPath = this.hubLocalPaths.get(fileId);
      if (cachedPath !== undefined) {
        fileLocalPath = cachedPath;
        fileStateText = '已缓存到沙箱';
      } else if (this.hubDownloadingIds.has(fileId)) {
        fileStateText = '正在下载…';
      } else if (!this.hubConnected) {
        fileStateText = '离线缓存（未下载）';
      }
    }
    const confirmStatus = confirm !== undefined
      ? hubNormalizeConfirmStatus(confirm.status ?? 'pending')
      : '';
    const confirmExpiresAt = confirm !== undefined ? (confirm.expiresAt ?? 0) : 0;
    const confirmExpired = confirm !== undefined && confirmStatus === 'pending' &&
      confirmExpiresAt > 0 && confirmExpiresAt < Date.now();
    const progressLabel = progress !== undefined ? (progress.label ?? '') : '';
    const progressStatus = progress !== undefined ? (progress.status ?? '') : '';
    let progressSteps: DbProgressStep[] = [];
    if (progress !== undefined && progress.steps !== undefined) {
      progressSteps = progress.steps;
    }
    let cardFields: DbCardField[] = [];
    if (card !== undefined && card.fields !== undefined) {
      cardFields = card.fields;
    }
    const interactionStatus = interaction !== undefined
      ? hubNormalizeInteractionStatus(interaction.status ?? 'pending')
      : '';
    const interactionExpired = interaction !== undefined &&
      hubInteractionIsExpired(interaction, Date.now());
    let interactionId = interaction !== undefined ? hubInteractionIdOf(interaction) : '';
    if (interaction !== undefined && interactionId.length === 0) {
      interactionId = message.id ?? '';
    }
    const interactionTaskId = interaction !== undefined ? hubInteractionTaskIdOf(message) : '';
    const interactionPrompt = interaction !== undefined
      ? ((interaction.prompt ?? '').trim().length > 0 ? (interaction.prompt ?? '').trim() : text)
      : '';
    const interactionOptions: DbInteractionOption[] =
      interaction !== undefined ? hubInteractionOptions(interaction) : [];
    const interactionAllowFreeText = interaction !== undefined
      ? hubInteractionAllowFreeText(interaction)
      : false;
    const details: DbInteractionDetails | undefined =
      interaction !== undefined ? interaction.details : undefined;
    let interactionPaths: string[] = [];
    if (details !== undefined && details.paths !== undefined) {
      interactionPaths = details.paths;
    }
    const line: DbChatLine = {
      id: message.id ?? dbNewId(),
      sender: sender,
      text: text,
      timeText: dbFormatTime(message.createdAt ?? 0),
      mine: mine,
      kind: kind,
      seq: message.seq ?? 0,
      topicId: message.topicId ?? '',
      createdAtMs: message.createdAt ?? 0,
      confirmId: confirm !== undefined ? hubConfirmIdOf(message) : (message.id ?? ''),
      confirmStatus: confirmStatus,
      confirmLabel: confirm !== undefined ? (confirm.actionLabel ?? '') : '',
      confirmTarget: confirm !== undefined ? (confirm.target ?? '') : '',
      confirmRequester: confirm !== undefined ? (confirm.requesterName ?? '') : '',
      confirmResponder: confirm !== undefined ? (confirm.responderName ?? '') : '',
      confirmExpired: confirmExpired,
      confirmBotId: confirm !== undefined ? hubConfirmBotIdOf(message) : '',
      confirmTaskId: confirm !== undefined ? hubConfirmTaskIdOf(message) : '',
      confirmSubmitting: false,
      progressRunId: progress !== undefined ? (progress.runId ?? '') : '',
      progressTaskId: progress !== undefined ? (progress.taskId ?? '') : '',
      progressActionId: progress !== undefined ? (progress.actionId ?? '') : '',
      progressLabel: progressLabel,
      progressStatus: progressStatus,
      progressRunStatus: progress !== undefined ? (progress.runStatus ?? '') : '',
      progressNote: progress !== undefined ? (progress.note ?? '') : '',
      progressPhase: progress !== undefined ? (progress.phase ?? '') : '',
      progressText: progress !== undefined ? (progress.text ?? '') : '',
      progressSteps: progressSteps,
      cardTitle: card !== undefined ? (card.title ?? '') : '',
      cardSubtitle: card !== undefined ? (card.subtitle ?? '') : '',
      cardTone: card !== undefined ? (card.tone ?? 'neutral') : 'neutral',
      cardFields: cardFields,
      fileName: fileName,
      fileSize: fileSize,
      fileSizeText: file !== undefined ? dbFormatSize(fileSize) : '',
      fileUrl: fileUrl,
      fileType: fileType,
      fileId: fileId,
      fileLocalPath: fileLocalPath,
      fileStateText: fileStateText,
      interactionId: interactionId,
      interactionTaskId: interactionTaskId,
      interactionKind: interaction !== undefined ? (interaction.kind ?? 'question') : '',
      interactionPrompt: interactionPrompt,
      interactionStatus: interactionStatus,
      interactionAnswer: interaction !== undefined ? (interaction.answer ?? '') : '',
      interactionExpired: interactionExpired,
      interactionSubmitting: false,
      interactionAllowFreeText: interactionAllowFreeText,
      interactionMultiSelect: interaction !== undefined && interaction.multiSelect === true,
      interactionOptions: interactionOptions,
      interactionTool: details !== undefined ? (details.tool ?? '') : '',
      interactionCommand: details !== undefined ? (details.command ?? '') : '',
      interactionPaths: interactionPaths,
      interactionDiffSummary: details !== undefined ? (details.diffSummary ?? '') : '',
      interactionResponder: interaction !== undefined ? (interaction.answeredBy ?? '') : '',
      interactionError: '',
      interactionRetryAnswer: ''
    };
    return line;
  }

  private cloneLine(line: DbChatLine): DbChatLine {
    const copy: DbChatLine = {
      id: line.id,
      sender: line.sender,
      text: line.text,
      timeText: line.timeText,
      mine: line.mine,
      kind: line.kind,
      seq: line.seq,
      topicId: line.topicId,
      createdAtMs: line.createdAtMs,
      confirmId: line.confirmId,
      confirmStatus: line.confirmStatus,
      confirmLabel: line.confirmLabel,
      confirmTarget: line.confirmTarget,
      confirmRequester: line.confirmRequester,
      confirmResponder: line.confirmResponder,
      confirmExpired: line.confirmExpired,
      confirmBotId: line.confirmBotId,
      confirmTaskId: line.confirmTaskId,
      confirmSubmitting: line.confirmSubmitting,
      progressRunId: line.progressRunId,
      progressTaskId: line.progressTaskId,
      progressActionId: line.progressActionId,
      progressLabel: line.progressLabel,
      progressStatus: line.progressStatus,
      progressRunStatus: line.progressRunStatus,
      progressNote: line.progressNote,
      progressPhase: line.progressPhase,
      progressText: line.progressText,
      progressSteps: line.progressSteps,
      cardTitle: line.cardTitle,
      cardSubtitle: line.cardSubtitle,
      cardTone: line.cardTone,
      cardFields: line.cardFields,
      fileName: line.fileName,
      fileSize: line.fileSize,
      fileSizeText: line.fileSizeText,
      fileUrl: line.fileUrl,
      fileType: line.fileType,
      fileId: line.fileId,
      fileLocalPath: line.fileLocalPath,
      fileStateText: line.fileStateText,
      interactionId: line.interactionId,
      interactionTaskId: line.interactionTaskId,
      interactionKind: line.interactionKind,
      interactionPrompt: line.interactionPrompt,
      interactionStatus: line.interactionStatus,
      interactionAnswer: line.interactionAnswer,
      interactionExpired: line.interactionExpired,
      interactionSubmitting: line.interactionSubmitting,
      interactionAllowFreeText: line.interactionAllowFreeText,
      interactionMultiSelect: line.interactionMultiSelect,
      interactionOptions: line.interactionOptions,
      interactionTool: line.interactionTool,
      interactionCommand: line.interactionCommand,
      interactionPaths: line.interactionPaths,
      interactionDiffSummary: line.interactionDiffSummary,
      interactionResponder: line.interactionResponder,
      interactionError: line.interactionError,
      interactionRetryAnswer: line.interactionRetryAnswer
    };
    return copy;
  }

  private updateConfirmSubmitting(lineId: string, submitting: boolean): void {
    const index = this.chatLines.findIndex((item: DbChatLine): boolean => item.id === lineId);
    if (index < 0) {
      return;
    }
    const copy = this.chatLines.slice();
    const line = this.cloneLine(copy[index]);
    line.confirmSubmitting = submitting;
    copy[index] = line;
    this.chatLines = copy;
  }

  private updateInteractionSubmitting(lineId: string, submitting: boolean): void {
    const index = this.chatLines.findIndex((item: DbChatLine): boolean => item.id === lineId);
    if (index < 0) {
      return;
    }
    const copy = this.chatLines.slice();
    const line = this.cloneLine(copy[index]);
    line.interactionSubmitting = submitting;
    copy[index] = line;
    this.chatLines = copy;
  }

  private updateHubFileLines(attachmentId: string, localPath: string, stateText: string): void {
    if (attachmentId.length === 0) {
      return;
    }
    let changed = false;
    const next: DbChatLine[] = [];
    for (let i = 0; i < this.chatLines.length; i++) {
      const item = this.chatLines[i];
      const itemId = item.fileId.length > 0
        ? item.fileId
        : hubAttachmentIdFromUrl(item.fileUrl);
      if (itemId === attachmentId) {
        const copy = this.cloneLine(item);
        copy.fileLocalPath = localPath;
        copy.fileStateText = stateText;
        next.push(copy);
        changed = true;
      } else {
        next.push(item);
      }
    }
    if (changed) {
      this.chatLines = next;
    }
  }

  private maybeAutoDownloadHubFile(file: DbFileRef | undefined): void {
    if (!this.hubMode || !this.hubConnected || file === undefined) {
      return;
    }
    const url = file.url ?? '';
    if (!isHubAttachmentUrl(url)) {
      return;
    }
    const id = (file.id ?? '').trim().length > 0
      ? (file.id ?? '').trim()
      : hubAttachmentIdFromUrl(url);
    if (id.length === 0 || this.hubLocalPaths.has(id)) {
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    this.ensureHubDownload(
      context.cacheDir,
      id,
      file.name ?? 'file',
      file.contentType ?? '',
      file.size ?? 0
    ).catch((err: Error) => {
      this.errorText = '附件下载失败：' + err.message;
    });
  }

  private ensureHubDownload(
    cacheDir: string,
    attachmentId: string,
    fileName: string,
    contentType: string,
    size: number
  ): Promise<string> {
    const existing = this.hubDownloadTasks.get(attachmentId);
    if (existing !== undefined) {
      return existing;
    }
    const cached = this.hubLocalPaths.get(attachmentId);
    if (cached !== undefined) {
      return Promise.resolve(cached);
    }
    this.hubDownloadingIds.add(attachmentId);
    this.updateHubFileLines(attachmentId, '', '正在下载…');
    const task = this.hubClient.blob.downloadAttachment(
      cacheDir,
      attachmentId,
      fileName,
      contentType,
      size
    ).then((path: string): string => {
      this.hubDownloadTasks.delete(attachmentId);
      this.hubDownloadingIds.delete(attachmentId);
      this.hubLocalPaths.set(attachmentId, path);
      this.updateHubFileLines(attachmentId, path, '已缓存到沙箱');
      return path;
    }).catch((err: Error): string => {
      this.hubDownloadTasks.delete(attachmentId);
      this.hubDownloadingIds.delete(attachmentId);
      this.updateHubFileLines(attachmentId, '', '下载失败：' + err.message);
      throw new Error(err.message);
    });
    this.hubDownloadTasks.set(attachmentId, task);
    return task;
  }

  private async ensureHubLocalFile(line: DbChatLine): Promise<string> {
    if (line.fileLocalPath.length > 0) {
      return line.fileLocalPath;
    }
    if (!this.hubConnected) {
      throw new Error('未连接主终端（只读缓存），无法下载附件');
    }
    const id = line.fileId.length > 0 ? line.fileId : hubAttachmentIdFromUrl(line.fileUrl);
    if (id.length === 0) {
      throw new Error('附件地址非法');
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      throw new Error('无法获取应用上下文');
    }
    return this.ensureHubDownload(
      context.cacheDir,
      id,
      line.fileName,
      line.fileType,
      line.fileSize
    );
  }

  private async openHubFile(line: DbChatLine): Promise<void> {
    const localPath = await this.ensureHubLocalFile(line);
    if (dbIsImageFile(line.fileType, line.fileName)) {
      this.openHubImageViewer(line, localPath);
      return;
    }
    if (dbIsVideoFile(line.fileType, line.fileName)) {
      this.videoTitle = line.fileName;
      this.videoUri = DbFileService.localPlaybackUri(localPath);
      this.videoPlaying = true;
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.errorText = '无法获取应用上下文';
      return;
    }
    this.noticeText = '正在打开 ' + line.fileName + '…';
    const error = await DbFileService.openLocalFilePreview(
      context,
      localPath,
      line.fileName,
      line.fileType
    );
    this.noticeText = '';
    if (error.length > 0) {
      this.errorText = error;
    }
  }

  private openHubImageViewer(line: DbChatLine, localPath: string): void {
    this.imageViewerTitle = line.fileName;
    this.imageViewerThumb = undefined;
    this.releaseViewerFull();
    this.resetViewerTransform();
    this.imageViewerLoading = true;
    this.imageViewerVisible = true;
    this.viewerLocalPath = localPath;
    this.viewerFile = {
      name: line.fileName,
      url: line.fileUrl,
      contentType: line.fileType
    };
    DbFileService.loadLocalImage(localPath, false).then((full: image.PixelMap | undefined) => {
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
        this.errorText = '未连接主终端（只读缓存），无法发送消息';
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
      this.recordHubMessage(optimistic, this.hubActiveTopicId);
      this.scheduleHubCacheSave();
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
    if (line.confirmId.length === 0 || line.confirmStatus !== 'pending' ||
      line.confirmSubmitting || line.confirmExpired) {
      return;
    }
    if (this.hubMode) {
      if (!this.hubConnected) {
        this.errorText = '未连接主终端，无法提交确认';
        return;
      }
      const reqId = this.nextHubReqId('creq');
      const sent = this.hubClient.respondConfirm(
        line.confirmId,
        approved,
        line.confirmBotId,
        reqId
      );
      if (!sent) {
        this.errorText = '确认响应发送失败：链路尚未就绪';
        return;
      }
      this.errorText = '';
      this.noticeText = approved
        ? '已提交批准，等待主终端确认状态更新'
        : '已提交拒绝，等待主终端确认状态更新';
      this.updateConfirmSubmitting(line.id, true);
      const pending = new HubPendingConfirm(reqId, line.id, line.confirmId, Date.now());
      pending.timer = setTimeout(() => {
        this.failConfirmPending(reqId, '确认提交超时，请重试');
      }, HUB_CONFIRM_TIMEOUT_MS);
      this.hubPendingConfirms.set(reqId, pending);
      return;
    }
    this.chatLink.sendConfirmResponse(line.confirmId, approved);
    this.noticeText = approved ? '已批准，等待设备执行' : '已拒绝该操作';
  }

  private respondInteraction(line: DbChatLine, answer: string): void {
    const trimmed = answer.trim();
    if (line.interactionId.length === 0 || line.interactionTaskId.length === 0 ||
      line.interactionStatus !== 'pending' || line.interactionSubmitting ||
      line.interactionExpired || trimmed.length === 0) {
      return;
    }
    if (!this.hubMode) {
      this.errorText = '交互卡回答仅在 Primary Hub 模式下可用';
      return;
    }
    if (!this.hubConnected) {
      this.errorText = '未连接主终端（只读缓存），无法提交回答';
      return;
    }
    const reqId = this.nextHubReqId('ireq');
    const sent = this.hubClient.sendInteractionResponse(
      line.interactionTaskId,
      line.interactionId,
      trimmed,
      reqId
    );
    if (!sent) {
      this.errorText = '交互回答发送失败：链路尚未就绪';
      this.updateInteractionFeedback(line.id, false, '交互回答发送失败：链路尚未就绪', trimmed);
      return;
    }
    this.errorText = '';
    this.noticeText = '已提交回答，等待主终端确认状态更新';
    this.updateInteractionFeedback(line.id, true, '', '');
    const pending = new HubPendingInteraction(
      reqId,
      line.id,
      line.interactionId,
      trimmed,
      Date.now()
    );
    pending.timer = setTimeout(() => {
      this.failInteractionPending(reqId, '交互回答超时，请重试');
    }, HUB_INTERACTION_TIMEOUT_MS);
    this.hubPendingInteractions.set(reqId, pending);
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
    if (this.hubMode) {
      return this.hubConnected && !this.uploading;
    }
    return this.chatConnected && !this.uploading;
  }

  private async pickAttachment(fromGallery: boolean): Promise<void> {
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.errorText = '无法获取应用上下文';
      return;
    }
    if (this.hubMode) {
      if (!this.hubConnected) {
        this.errorText = '未连接主终端（只读缓存），无法上传附件';
        return;
      }
      this.uploading = true;
      this.uploadText = fromGallery ? '正在选择图片或视频…' : '正在选择文件…';
      this.errorText = '';
      const result: HubUploadResult = await this.hubClient.blob.pickAndUpload(context, fromGallery);
      this.uploading = false;
      if (result.canceled) {
        this.uploadText = '';
        return;
      }
      if (!result.ok) {
        this.uploadText = '';
        this.errorText = result.error.length > 0 ? result.error : '上传失败';
        return;
      }
      const id = dbNewId();
      const caption = this.composeText.trim();
      const file: DbFileRef = {
        id: result.attachmentId,
        name: result.name,
        size: result.size,
        contentType: result.contentType,
        url: result.url
      };
      const sent = this.hubClient.sendFileMessage(caption, id, 'lobby', this.hubActiveTopicId, file);
      if (!sent) {
        this.errorText = '附件已上传到主终端，但消息发送失败：链路尚未就绪';
        this.uploadText = '已上传：' + result.name;
        return;
      }
      if (result.localPath.length > 0) {
        this.hubLocalPaths.set(result.attachmentId, result.localPath);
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
        kind: 'file',
        text: caption,
        createdAt: Date.now(),
        seq: 0,
        topicId: this.hubActiveTopicId,
        file: file
      };
      this.applyMessage(optimistic);
      this.recordHubMessage(optimistic, this.hubActiveTopicId);
      this.scheduleHubCacheSave();
      this.composeText = '';
      this.uploadText = '已上传：' + result.name;
      this.noticeText = '';
      this.errorText = '';
      setTimeout(() => {
        this.uploadText = '';
      }, 4000);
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
    if (this.hubMode) {
      this.openHubFile(line).catch((err: Error) => {
        this.errorText = err.message;
      });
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
    this.viewerLocalPath = '';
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
    this.viewerLocalPath = '';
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
    if ((this.hubMode ? this.viewerLocalPath.length === 0 : file === undefined) ||
      this.imageViewerSaving) {
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.errorText = '无法获取应用上下文';
      return;
    }
    this.imageViewerSaving = true;
    let error = '';
    if (this.hubMode) {
      error = await DbFileService.saveLocalImageToGallery(
        context,
        this.viewerLocalPath,
        this.imageViewerTitle
      );
    } else if (file !== undefined) {
      error = await DbFileService.saveImageToGallery(
        context,
        DB_DEFAULT_SERVER,
        this.terminalId,
        this.terminalToken,
        file
      );
    }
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
    if ((this.hubMode ? this.viewerLocalPath.length === 0 : file === undefined) ||
      this.imageViewerSaving) {
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.errorText = '无法获取应用上下文';
      return;
    }
    this.imageViewerSaving = true;
    let error = '';
    if (this.hubMode) {
      error = await DbFileService.saveLocalFileToUserPick(
        context,
        this.viewerLocalPath,
        this.imageViewerTitle
      );
    } else if (file !== undefined) {
      error = await DbFileService.saveToUserPick(
        context,
        DB_DEFAULT_SERVER,
        this.terminalId,
        this.terminalToken,
        file
      );
    }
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
    this.noticeText = '正在保存 ' + line.fileName + '…';
    let error = '';
    if (this.hubMode) {
      const localPath = await this.ensureHubLocalFile(line);
      error = await DbFileService.saveLocalFileToUserPick(
        context,
        localPath,
        line.fileName
      );
    } else {
      const file: DbFileRef = {
        name: line.fileName,
        url: line.fileUrl,
        contentType: line.fileType
      };
      error = await DbFileService.saveToUserPick(
        context,
        DB_DEFAULT_SERVER,
        this.terminalId,
        this.terminalToken,
        file
      );
    }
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
    this.failAllPending('已退出登录');
    this.hubClient.stop();
    this.hubConnected = false;
    const context = this.getUIContext().getHostContext();
    if (context !== undefined && this.hubCacheStore === null) {
      this.hubCacheStore = new HubClientCacheStore(context.filesDir);
    }
    if (this.hubCacheStore !== null) {
      this.hubCacheStore.clearAll();
    }
    this.clearHubRuntimeCacheState();
    this.hubEverReady = false;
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

  private hubOfflineBannerText(): string {
    if (this.hubCacheHasData) {
      if (this.hubCacheTimeText.length > 0) {
        return '只读缓存 / 未连接主终端（缓存于 ' + this.hubCacheTimeText + '）';
      }
      return '只读缓存 / 未连接主终端';
    }
    return '未连接主终端（离线只读，暂无缓存）';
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
      localPath: line.fileLocalPath,
      hubMode: this.hubMode,
      stateText: line.fileStateText,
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
      if (this.hubMode && this.hubPinMismatch) {
        Row({ space: DB_SPACE_SM }) {
          Text('主终端可能已更换，需要重新配对或确认新公钥')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_DANGER)
            .layoutWeight(1)
          Button('去处理')
            .height(32)
            .fontSize(DB_TEXT_SMALL)
            .backgroundColor(COLOR_DANGER)
            .fontColor(DB_COLOR_ON_PRIMARY)
            .borderRadius(DB_RADIUS_MD)
            .onClick(() => {
              this.screen = DbScreen.Settings;
            })
        }
        .width('100%')
        .padding({ left: DB_SPACE_LG, right: DB_SPACE_LG, top: DB_SPACE_SM })
        .alignItems(VerticalAlign.Center)
      }
      if (this.hubMode) {
        Text('epoch：remote=' + this.hubRemoteEpoch.toString() +
          ' / lastSeen=' + this.hubLastSeenEpoch.toString())
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(COLOR_MUTED)
          .padding({ left: 16, right: 16, top: 4 })
        Text('公钥指纹：' + this.hubPinFingerprintText(this.hubPublicKey))
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(COLOR_MUTED)
          .padding({ left: 16, right: 16, top: 2 })
        if (this.hubEpochNotice.length > 0) {
          Text(this.hubEpochNotice)
            .fontSize(DB_TEXT_CAPTION)
            .fontColor(COLOR_WARN_TEXT)
            .padding({ left: 16, right: 16, top: 2 })
        }
      }
      if (this.hubMode && !this.hubConnected) {
        Row({ space: DB_SPACE_SM }) {
          Text(this.hubOfflineBannerText())
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_WARN_TEXT)
            .layoutWeight(1)
          Button('重连主终端')
            .height(32)
            .fontSize(DB_TEXT_SMALL)
            .backgroundColor(COLOR_PRIMARY)
            .fontColor(DB_COLOR_ON_PRIMARY)
            .borderRadius(DB_RADIUS_MD)
            .onClick(() => {
              this.reconnectHub();
            })
        }
        .width('100%')
        .padding({ left: DB_SPACE_LG, right: DB_SPACE_LG, top: DB_SPACE_SM })
        .alignItems(VerticalAlign.Center)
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
                this.selectHubTopic('');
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
                  this.selectHubTopic(id);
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
      if (this.hubMode && (this.hubHasMore || this.hubLoadingOlder)) {
        Row() {
          Text(this.hubLoadingOlder ? '正在加载更早消息…' : '加载更早消息')
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_PRIMARY)
            .padding({ top: DB_SPACE_XS, bottom: DB_SPACE_XS })
            .onClick(() => {
              this.loadOlderHubHistory();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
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
            } else if (line.kind === 'progress') {
              Column({ space: DB_SPACE_SM }) {
                Row() {
                  Text(line.progressLabel.length > 0 ? line.progressLabel : '任务进度')
                    .fontSize(DB_TEXT_SMALL)
                    .fontColor(COLOR_MUTED)
                    .layoutWeight(1)
                  Text(this.progressStatusText(line.progressStatus))
                    .fontSize(DB_TEXT_SMALL)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.progressStatusColor(line.progressStatus))
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                if (line.progressPhase.length > 0) {
                  Text('阶段：' + hubProgressPhaseLabel(line.progressPhase))
                    .fontSize(DB_TEXT_CAPTION)
                    .fontColor(COLOR_MUTED)
                }
                if (line.progressNote.length > 0) {
                  Text(line.progressNote)
                    .fontSize(DB_TEXT_BODY)
                    .fontColor(COLOR_TEXT)
                    .copyOption(CopyOptions.LocalDevice)
                } else if (line.progressText.length > 0) {
                  Text(line.progressText)
                    .fontSize(DB_TEXT_BODY)
                    .fontColor(COLOR_TEXT)
                    .copyOption(CopyOptions.LocalDevice)
                }
                if (line.progressSteps.length > 0) {
                  ForEach(line.progressSteps, (step: DbProgressStep, index: number) => {
                    Row({ space: DB_SPACE_SM }) {
                      Text('步骤 ' + (step.seq ?? index + 1).toString())
                        .fontSize(DB_TEXT_CAPTION)
                        .fontColor(COLOR_MUTED)
                      Text((step.status ?? '') + (step.summary !== undefined && step.summary.length > 0
                        ? ' · ' + step.summary : ''))
                        .fontSize(DB_TEXT_CAPTION)
                        .fontColor(COLOR_TEXT)
                        .layoutWeight(1)
                        .maxLines(2)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .width('100%')
                  }, (step: DbProgressStep, index: number): string =>
                    (step.seq ?? index).toString() + ':' + (step.actionId ?? '') + ':' + (step.status ?? ''))
                }
                Text(line.sender + ' · ' + line.timeText)
                  .fontSize(DB_TEXT_CAPTION)
                  .fontColor(COLOR_MUTED)
              }
              .alignItems(HorizontalAlign.Start)
              .padding(DB_SPACE_MD)
              .backgroundColor(COLOR_CARD)
              .borderRadius(DB_RADIUS_CARD)
              .border({ width: 1, color: DB_COLOR_OUTLINE })
              .constraintSize({ maxWidth: '92%' })
            } else if (line.kind === 'card') {
              Column({ space: DB_SPACE_SM }) {
                Text(line.cardTitle)
                  .fontSize(DB_TEXT_TITLE)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(COLOR_TEXT)
                if (line.cardSubtitle.length > 0) {
                  Text(line.cardSubtitle)
                    .fontSize(DB_TEXT_SMALL)
                    .fontColor(this.cardToneColor(line.cardTone))
                }
                ForEach(line.cardFields, (field: DbCardField, index: number) => {
                  Row({ space: DB_SPACE_SM }) {
                    Text((field.label ?? '') + '：')
                      .fontSize(DB_TEXT_SMALL)
                      .fontColor(COLOR_MUTED)
                    Text(field.value ?? '')
                      .fontSize(DB_TEXT_SMALL)
                      .fontColor(COLOR_TEXT)
                      .layoutWeight(1)
                      .copyOption(CopyOptions.LocalDevice)
                  }
                  .width('100%')
                }, (field: DbCardField, index: number): string =>
                  index.toString() + ':' + (field.label ?? ''))
                Text(line.sender + ' · ' + line.timeText)
                  .fontSize(DB_TEXT_CAPTION)
                  .fontColor(COLOR_MUTED)
              }
              .alignItems(HorizontalAlign.Start)
              .padding(DB_SPACE_MD)
              .backgroundColor(COLOR_CARD)
              .borderRadius(DB_RADIUS_CARD)
              .border({ width: 1, color: DB_COLOR_OUTLINE })
              .constraintSize({ maxWidth: '92%' })
            } else if (line.kind === 'interaction') {
              DbInteractionCard({
                kindLabel: hubInteractionKindLabel(line.interactionKind),
                prompt: line.interactionPrompt,
                statusLabel: line.interactionSubmitting && line.interactionStatus === 'pending'
                  ? '已提交，等待主终端确认'
                  : hubInteractionStatusLabel(line.interactionStatus, line.interactionExpired),
                status: line.interactionStatus,
                answer: line.interactionAnswer,
                responder: line.interactionResponder,
                expired: line.interactionExpired,
                actionable: this.hubMode && this.hubConnected &&
                  line.interactionStatus === 'pending' && !line.interactionExpired &&
                  !line.interactionSubmitting && line.interactionTaskId.length > 0,
                allowFreeText: line.interactionAllowFreeText,
                multiSelect: line.interactionMultiSelect,
                submitting: line.interactionSubmitting,
                errorText: line.interactionError,
                retryAnswer: line.interactionRetryAnswer,
                options: line.interactionOptions,
                tool: line.interactionTool,
                command: line.interactionCommand,
                pathsText: line.interactionPaths.join('、'),
                diffSummary: line.interactionDiffSummary,
                onAnswer: (answer: string) => {
                  this.respondInteraction(line, answer);
                },
                onRetry: () => {
                  this.respondInteraction(line, line.interactionRetryAnswer);
                }
              })
            } else if (line.kind === 'confirm') {
              Column({ space: DB_SPACE_SM }) {
                Text(line.confirmStatus === 'submitting' ? '已提交确认' : '待确认操作')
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
                if (line.confirmRequester.length > 0 || line.confirmResponder.length > 0) {
                  Text((line.confirmRequester.length > 0 ? '发起：' + line.confirmRequester : '') +
                    (line.confirmResponder.length > 0 ? ' · 处理：' + line.confirmResponder : ''))
                    .fontSize(DB_TEXT_CAPTION)
                    .fontColor(COLOR_MUTED)
                }
                if (line.confirmStatus === 'pending' && line.confirmSubmitting) {
                  Text('已提交，等待主终端确认状态更新')
                    .fontSize(DB_TEXT_SMALL)
                    .fontColor(COLOR_MUTED)
                } else if (line.confirmStatus === 'pending' && line.confirmExpired) {
                  Text('已过期')
                    .fontSize(DB_TEXT_SMALL)
                    .fontColor(COLOR_MUTED)
                } else if (line.confirmStatus === 'pending' &&
                  ((this.hubMode && this.hubConnected) || (!this.hubMode && this.isHolder()))) {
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
                } else if (line.confirmStatus === 'pending' && this.hubMode && !this.hubConnected) {
                  Text('只读缓存 / 未连接主终端，无法提交确认')
                    .fontSize(DB_TEXT_SMALL)
                    .fontColor(COLOR_MUTED)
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
        TextInput({
          text: this.composeText,
          placeholder: this.hubMode && !this.hubConnected
            ? '只读缓存 / 未连接主终端'
            : '@分身 查看磁盘占用'
        })
          .layoutWeight(1)
          .height(46)
          .backgroundColor(COLOR_SURFACE_CONTAINER)
          .borderRadius(DB_RADIUS_PILL)
          .enabled(this.hubMode ? this.hubConnected : true)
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
    return hubConfirmStatusLabel(status);
  }

  private progressStatusText(status: string): string {
    return hubProgressStatusLabel(status);
  }

  private progressStatusColor(status: string): string {
    const tone = hubProgressStatusTone(status);
    if (tone === 'success') {
      return COLOR_OK;
    }
    if (tone === 'danger') {
      return COLOR_DANGER;
    }
    if (tone === 'warning') {
      return COLOR_WARN_TEXT;
    }
    return COLOR_PRIMARY;
  }

  private cardToneColor(tone: string): string {
    if (tone === 'success') {
      return COLOR_OK;
    }
    if (tone === 'error') {
      return COLOR_DANGER;
    }
    if (tone === 'warning') {
      return COLOR_WARN_TEXT;
    }
    return COLOR_MUTED;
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
              this.failAllPending('已断开主终端，请重连后重试');
              this.hubClient.stop();
              this.hubConnected = false;
              this.hubStatusText = '未连接主终端（只读缓存）';
              this.refreshOfflineCacheFlag();
            })
          if (this.hubMode && this.hubId.trim().length > 0) {
            Button('清除离线缓存')
              .width('100%')
              .height(40)
              .backgroundColor(DB_COLOR_SURFACE_HIGH)
              .fontColor(DB_COLOR_DANGER)
              .borderRadius(DB_RADIUS_LG)
              .onClick(() => {
                const context = this.getUIContext().getHostContext();
                if (context !== undefined && this.hubCacheStore === null) {
                  this.hubCacheStore = new HubClientCacheStore(context.filesDir);
                }
                if (this.hubCacheStore !== null) {
                  this.hubCacheStore.clearHub(this.hubId.trim());
                }
                this.clearHubRuntimeCacheState();
                this.noticeText = '已清除该 Hub 的离线缓存';
              })
          }
          Text(this.hubStatusText)
            .fontSize(DB_TEXT_SMALL)
            .fontColor(this.hubConnected ? COLOR_OK : COLOR_MUTED)
          Text('主终端 epoch：remote=' + this.hubRemoteEpoch.toString() +
            ' / 本地 lastSeenEpoch=' + this.hubLastSeenEpoch.toString())
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
          Text('主终端公钥指纹：' + this.hubPinFingerprintText(this.hubPublicKey))
            .fontSize(DB_TEXT_SMALL)
            .fontColor(COLOR_MUTED)
            .copyOption(CopyOptions.LocalDevice)
          if (this.hubEpochNotice.length > 0) {
            Text(this.hubEpochNotice)
              .fontSize(DB_TEXT_SMALL)
              .fontColor(COLOR_WARN_TEXT)
          }
          if (this.hubPinMismatch) {
            Column({ space: DB_SPACE_SM }) {
              Text('主终端可能已更换，需要重新配对或确认新公钥')
                .fontSize(DB_TEXT_BODY)
                .fontWeight(FontWeight.Medium)
                .fontColor(COLOR_DANGER)
              if (this.hubPinMismatchText.length > 0) {
                Text(this.hubPinMismatchText)
                  .fontSize(DB_TEXT_SMALL)
                  .fontColor(COLOR_DANGER)
              }
              Text('旧公钥指纹：' + this.hubPinFingerprintText(this.hubPublicKey))
                .fontSize(DB_TEXT_SMALL)
                .fontColor(COLOR_MUTED)
              Text('新公钥指纹：' + this.hubPinFingerprintText(this.hubPinCandidateKey))
                .fontSize(DB_TEXT_SMALL)
                .fontColor(COLOR_MUTED)
              if (this.hubPinCandidateHubId.length > 0 && this.hubPinCandidateHubId !== this.hubId.trim()) {
                Text('新 Hub ID：' + this.hubPinCandidateHubId)
                  .fontSize(DB_TEXT_SMALL)
                  .fontColor(COLOR_MUTED)
              }
              Text('新主终端公钥（base64，可复制核对）：' + this.hubPinCandidateKey)
                .fontSize(DB_TEXT_SMALL)
                .fontColor(COLOR_MUTED)
                .copyOption(CopyOptions.LocalDevice)
              Text('手动确认新公钥：输入完整公钥，或输入确认码（新指纹前 8 位 ' +
                this.hubPinConfirmCode() + '）')
                .fontSize(DB_TEXT_SMALL)
                .fontColor(COLOR_MUTED)
              TextInput({ text: this.hubPinConfirmInput, placeholder: '粘贴新主终端 base64 公钥（可与确认码二选一）' })
                .height(44)
                .backgroundColor(COLOR_SURFACE_CONTAINER)
                .borderRadius(DB_RADIUS_LG)
                .onChange((value: string) => {
                  this.hubPinConfirmInput = value;
                })
              TextInput({ text: this.hubPairingCodeInput, placeholder: '确认码/配对码：新公钥指纹前 8 位' })
                .height(44)
                .backgroundColor(COLOR_SURFACE_CONTAINER)
                .borderRadius(DB_RADIUS_LG)
                .onChange((value: string) => {
                  this.hubPairingCodeInput = value;
                })
              if (this.hubPinActionError.length > 0) {
                Text(this.hubPinActionError)
                  .fontSize(DB_TEXT_SMALL)
                  .fontColor(COLOR_DANGER)
              }
              Button('手动确认新公钥并重连')
                .width('100%')
                .height(44)
                .backgroundColor(COLOR_PRIMARY)
                .fontColor(DB_COLOR_ON_PRIMARY)
                .borderRadius(DB_RADIUS_LG)
                .onClick(() => {
                  this.hubConfirmNewPin().catch((err: Error) => {
                    this.hubPinActionError = err.message;
                  });
                })
              Row({ space: DB_SPACE_SM }) {
                Button('重新配对')
                  .layoutWeight(1)
                  .height(40)
                  .backgroundColor(DB_COLOR_SURFACE_HIGH)
                  .fontColor(COLOR_TEXT)
                  .borderRadius(DB_RADIUS_LG)
                  .onClick(() => {
                    this.hubRepairPair().catch((err: Error) => {
                      this.hubPinActionError = err.message;
                    });
                  })
                Button('取消')
                  .layoutWeight(1)
                  .height(40)
                  .backgroundColor(DB_COLOR_SURFACE_HIGH)
                  .fontColor(COLOR_TEXT)
                  .borderRadius(DB_RADIUS_LG)
                  .onClick(() => {
                    this.hubCancelPinChange();
                  })
              }
              .width('100%')
            }
            .width('100%')
            .padding(DB_SPACE_MD)
            .alignItems(HorizontalAlign.Start)
            .backgroundColor(DB_COLOR_WARNING_BG)
            .borderRadius(DB_RADIUS_MD)
          }
          if (this.hubPinBackupPublicKey.length > 0) {
            Text('旧主终端配置备份：Hub ID=' +
              (this.hubPinBackupHubId.length > 0 ? this.hubPinBackupHubId : '（空）') +
              '，公钥指纹=' + this.hubPinFingerprintText(this.hubPinBackupPublicKey))
              .fontSize(DB_TEXT_SMALL)
              .fontColor(COLOR_MUTED)
            Button('恢复旧公钥备份')
              .width('100%')
              .height(40)
              .backgroundColor(DB_COLOR_SURFACE_HIGH)
              .fontColor(COLOR_TEXT)
              .borderRadius(DB_RADIUS_LG)
              .onClick(() => {
                this.hubRestorePinBackup().catch((err: Error) => {
                  this.hubPinActionError = err.message;
                });
              })
          }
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
