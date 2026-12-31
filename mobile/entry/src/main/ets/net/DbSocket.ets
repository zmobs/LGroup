import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';

/**
 * 单条 WebSocket 的薄封装：只负责建连 / 收发 / 关闭与事件转发。
 *
 * 心跳、半死判定与重连退避不在这里，统一由 DbLink 按 DbConnectionPolicy 驱动
 * （对应 Dart 侧 ChatConnection 的职责划分）；所有回调都带 socket 身份校验，
 * 避免旧连接的迟到事件干扰新连接的状态。
 */
export class DbSocket {
  private ws: webSocket.WebSocket | null = null;
  private opened: boolean = false;

  onOpen: () => void = () => {};
  onText: (text: string) => void = () => {};
  onClose: (reason: string) => void = () => {};
  onError: (message: string) => void = () => {};

  connect(url: string, headers?: Record<string, string>): void {
    this.close();
    const socket = webSocket.createWebSocket();
    this.ws = socket;
    this.opened = false;
    const isCurrent = (): boolean => this.ws === socket;
    socket.on('open', (err: BusinessError, value: Object) => {
      if (!isCurrent()) {
        return;
      }
      if (err !== undefined && err.code !== 0) {
        this.onError(err.message);
        return;
      }
      this.opened = true;
      this.onOpen();
    });
    socket.on('message', (err: BusinessError, data: string | ArrayBuffer) => {
      if (!isCurrent()) {
        return;
      }
      if (err !== undefined && err.code !== 0) {
        return;
      }
      if (typeof data === 'string') {
        this.onText(data);
      }
    });
    socket.on('close', (err: BusinessError, value: webSocket.CloseResult) => {
      if (!isCurrent()) {
        return;
      }
      this.ws = null;
      this.opened = false;
      let reason = '';
      if (value !== undefined) {
        reason = value.reason;
      }
      this.onClose(reason);
    });
    socket.on('error', (err: BusinessError) => {
      if (!isCurrent()) {
        return;
      }
      this.onError(err.message);
    });
    if (headers !== undefined) {
      const options: webSocket.WebSocketRequestOptions = { header: headers };
      socket.connect(url, options).catch((err: BusinessError) => {
        if (!isCurrent()) {
          return;
        }
        this.onError(err.message);
      });
      return;
    }
    socket.connect(url).catch((err: BusinessError) => {
      if (!isCurrent()) {
        return;
      }
      this.onError(err.message);
    });
  }

  send(text: string): void {
    const socket = this.ws;
    if (socket === null || !this.opened) {
      return;
    }
    socket.send(text).catch((err: BusinessError) => {
      if (this.ws !== socket) {
        return;
      }
      this.onError(err.message);
    });
  }

  close(): void {
    const socket = this.ws;
    this.ws = null;
    this.opened = false;
    if (socket === null) {
      return;
    }
    socket.off('open');
    socket.off('message');
    socket.off('close');
    socket.off('error');
    socket.close().catch((err: BusinessError) => {
      return;
    });
  }

  isOpen(): boolean {
    return this.opened;
  }
}
