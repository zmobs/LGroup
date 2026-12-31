import { DbSocket } from '../net/DbSocket';

/**
 * Hub 链路 WebSocket 薄封装：在 DbSocket 上增加「等待 open/失败/超时」与自定义头。
 * 不负责心跳与重连，由 HubClient 统一驱动。
 */
export class HubWs {
  private socket: DbSocket = new DbSocket();
  private opened: boolean = false;

  onText: (text: string) => void = () => {};
  onClose: (reason: string) => void = () => {};

  open(
    url: string,
    headers: Record<string, string> | undefined,
    timeoutMs: number
  ): Promise<boolean> {
    return new Promise<boolean>((resolve: (value: boolean) => void) => {
      let settled = false;
      let timer: number = -1;
      const finish = (ok: boolean): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (timer !== -1) {
          clearTimeout(timer);
          timer = -1;
        }
        resolve(ok);
      };
      this.socket.onOpen = () => {
        this.opened = true;
        finish(true);
      };
      this.socket.onText = (text: string) => {
        this.onText(text);
      };
      this.socket.onClose = (reason: string) => {
        this.opened = false;
        finish(false);
        this.onClose(reason);
      };
      this.socket.onError = (message: string) => {
        const wasOpen = this.opened;
        this.opened = false;
        finish(false);
        if (wasOpen) {
          this.onClose(message);
        }
      };
      timer = setTimeout(() => {
        finish(false);
        this.socket.close();
      }, timeoutMs);
      this.socket.connect(url, headers);
    });
  }

  send(text: string): boolean {
    if (!this.opened) {
      return false;
    }
    this.socket.send(text);
    return true;
  }

  close(): void {
    this.opened = false;
    this.socket.close();
  }

  isOpen(): boolean {
    return this.opened;
  }
}
