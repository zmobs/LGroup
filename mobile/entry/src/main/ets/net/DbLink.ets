import { hilog } from '@kit.PerformanceAnalysisKit';
import { DB_APP_VERSION, DbErrorFrame, DbFrame, DbMessage, DbTypeOnly } from '../common/DbTypes';
import { dbWsUrl } from '../common/DbFormat';
import { DbConnectionPolicy } from './DbConnectionPolicy';
import { DbProtocol } from '../protocol/DbProtocol';
import { DbSocket } from './DbSocket';

/** 连续失败到这个次数后提示一次「请检查网络」；之后仍按上限持续重试。 */
const RECONNECT_NOTICE_ATTEMPT: number = 6;

export class DbLink {
  private socket: DbSocket = new DbSocket();
  private policy: DbConnectionPolicy = new DbConnectionPolicy();
  private pingTimer: number = -1;
  private reconnectTimer: number = -1;
  private reconnectAttempt: number = 0;
  private lastPongAt: number = 0;
  private closedByUser: boolean = false;
  private serverUrl: string = '';
  private room: string = 'lobby';
  private role: string = 'chat';
  private terminalId: string = '';
  private token: string = '';
  private displayName: string = '';
  private deviceName: string = '';
  private platform: string = 'harmonyos';

  connected: boolean = false;

  onFrame: (frame: DbFrame) => void = () => {};
  onMessage: (message: DbMessage) => void = () => {};
  onError: (message: string) => void = () => {};
  onStatus: (status: string) => void = () => {};

  constructor() {
    this.socket.onOpen = () => {
      this.connected = true;
      this.lastPongAt = Date.now();
      this.sendAuth();
      this.startPing();
      this.onStatus('connected');
    };
    this.socket.onText = (text: string) => {
      this.handleText(text);
    };
    this.socket.onClose = (reason: string) => {
      this.connected = false;
      this.stopPing();
      if (this.closedByUser) {
        return;
      }
      this.onStatus('closed');
      this.scheduleReconnect();
    };
    this.socket.onError = (message: string) => {
      this.connected = false;
      this.stopPing();
      this.onError(message);
      if (this.closedByUser) {
        return;
      }
      // 建连失败 / 连接异常不一定伴随 onClose（例如 connect 直接被拒）：
      // 主动关掉这条 socket 并按退避重连，避免停在「掉线但永不重试」。
      this.socket.close();
      this.scheduleReconnect();
    };
  }

  configure(
    serverUrl: string,
    room: string,
    role: string,
    terminalId: string,
    token: string,
    displayName: string,
    deviceName: string,
    platform: string
  ): void {
    this.serverUrl = serverUrl;
    this.room = room.length > 0 ? room : 'lobby';
    this.role = role;
    this.terminalId = terminalId;
    this.token = token;
    this.displayName = displayName;
    this.deviceName = deviceName;
    this.platform = platform;
  }

  start(): void {
    this.closedByUser = false;
    this.connected = false;
    this.reconnectAttempt = 0;
    this.stopPing();
    this.clearReconnect();
    this.onStatus('connecting');
    this.socket.connect(dbWsUrl(this.serverUrl, this.room));
  }

  stop(): void {
    this.closedByUser = true;
    this.connected = false;
    this.stopPing();
    this.clearReconnect();
    this.socket.close();
  }

  sendRaw(text: string): void {
    if (!this.connected) {
      return;
    }
    this.socket.send(text);
  }

  sendText(text: string, id: string): void {
    this.sendRaw(DbProtocol.message(text, id));
  }

  sendControlTakeover(epoch: number): void {
    this.sendRaw(DbProtocol.controlTakeover(epoch));
  }

  sendControlRelease(): void {
    this.sendRaw(DbProtocol.controlRelease());
  }

  sendControlState(): void {
    this.sendRaw(DbProtocol.controlStateRequest());
  }

  sendConfirmResponse(confirmId: string, approved: boolean): void {
    this.sendRaw(DbProtocol.confirmResponse(confirmId, approved));
  }

  requestHistory(before: number): void {
    this.sendRaw(DbProtocol.history(before, 50));
  }

  private sendAuth(): void {
    hilog.info(0x0000, 'DbLink', '%{public}s auth terminal=%{public}s room=%{public}s',
      this.role, this.terminalId, this.room);
    if (this.role === 'agent') {
      this.socket.send(DbProtocol.authAgent(
        this.terminalId,
        this.token,
        this.room,
        this.deviceName,
        this.platform,
        DB_APP_VERSION
      ));
      return;
    }
    this.socket.send(DbProtocol.authChat(
      this.terminalId,
      this.token,
      this.room,
      this.displayName
    ));
  }

  private scheduleReconnect(): void {
    if (this.closedByUser || this.reconnectTimer !== -1) {
      return;
    }
    const delay = this.policy.delayForAttempt(this.reconnectAttempt);
    this.reconnectAttempt += 1;
    if (this.reconnectAttempt === RECONNECT_NOTICE_ATTEMPT) {
      this.onStatus('failed');
    }
    hilog.warn(0x0000, 'DbLink', '%{public}s 连接断开，%{public}dms 后重连 attempt=%{public}d',
      this.role, delay, this.reconnectAttempt);
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      if (this.closedByUser) {
        return;
      }
      this.onStatus('connecting');
      this.socket.connect(dbWsUrl(this.serverUrl, this.room));
    }, delay);
  }

  private clearReconnect(): void {
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
  }

  private startPing(): void {
    this.stopPing();
    this.lastPongAt = Date.now();
    this.pingTimer = setInterval(() => {
      this.heartbeatTick();
    }, this.policy.pingIntervalMs);
  }

  private heartbeatTick(): void {
    if (!this.connected) {
      this.stopPing();
      return;
    }
    if (Date.now() - this.lastPongAt > this.policy.pongSilenceTimeoutMs) {
      hilog.warn(0x0000, 'DbLink', '%{public}s pong 静默超时，主动断开并重连', this.role);
      this.handlePongSilence();
      return;
    }
    this.socket.send(DbProtocol.ping());
  }

  private handlePongSilence(): void {
    this.connected = false;
    this.stopPing();
    // 主动 close 不触发 onClose（DbSocket.close 会先摘监听），这里自己排重连。
    this.socket.close();
    if (this.closedByUser) {
      return;
    }
    this.onStatus('closed');
    this.scheduleReconnect();
  }

  private stopPing(): void {
    if (this.pingTimer !== -1) {
      clearInterval(this.pingTimer);
      this.pingTimer = -1;
    }
  }

  private handleText(raw: string): void {
    let frameType = '';
    try {
      const parsed = JSON.parse(raw) as DbTypeOnly;
      frameType = parsed.type ?? '';
    } catch (err) {
      return;
    }
    hilog.debug(0x0000, 'DbLink', '%{public}s frame=%{public}s', this.role, frameType);
    if (frameType === 'pong') {
      this.lastPongAt = Date.now();
      return;
    }
    if (frameType === 'ready') {
      // 与 Dart 侧 markReady 一致：真正就绪后才清零重连退避计数。
      this.reconnectAttempt = 0;
    }
    if (frameType === 'error') {
      let message = '云端返回错误';
      let code = '';
      try {
        const errorFrame = JSON.parse(raw) as DbErrorFrame;
        message = errorFrame.message ?? message;
        code = errorFrame.code ?? '';
      } catch (err) {
        message = '云端返回错误';
      }
      hilog.warn(0x0000, 'DbLink', '%{public}s error code=%{public}s msg=%{public}s',
        this.role, code, message);
      if (code === 'auth') {
        this.closedByUser = true;
      }
      this.onError(message);
      return;
    }
    try {
      const frame = JSON.parse(raw) as DbFrame;
      if (frameType === 'message' || frameType === 'message_update') {
        const message = frame.message;
        if (message !== undefined) {
          this.onMessage(message);
        }
        return;
      }
      this.onFrame(frame);
    } catch (err) {
      return;
    }
  }
}
