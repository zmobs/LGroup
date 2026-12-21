/**
 * 云端连接策略（ArkTS 侧镜像）。
 *
 * 数值必须与 packages/chat_core/lib/src/chat_connection.dart 的
 * ChatConnectionPolicy.standard 同值：25s 心跳、75s 无 pong 判半死、
 * 1s 起指数退避且上限 30s。两侧没有共享代码，改任一侧都要同步另一侧；
 * 数值漂移由 packages/chat_core/test/chat_connection_test.dart 门禁拦截。
 */
export class DbConnectionPolicy {
  /** 心跳（ping）发送间隔。 */
  readonly pingIntervalMs: number = 25000;

  /** 连续这么久没收到 pong 即判定连接半死（75s = 3 个心跳周期）。 */
  readonly pongSilenceTimeoutMs: number = 75000;

  /** 重连退避基数：第 0 次等待 1s，之后逐次翻倍。 */
  readonly reconnectBaseMs: number = 1000;

  /** 重连退避上限。 */
  readonly reconnectMaxMs: number = 30000;

  /**
   * 第 attempt 次重连（从 0 起）前的等待毫秒：1s、2s、4s、8s、16s、30s…
   * 与 Dart 侧 ChatConnectionPolicy.delayForAttempt 同一公式。
   */
  delayForAttempt(attempt: number): number {
    let ms = this.reconnectBaseMs;
    for (let i = 0; i < attempt && ms < this.reconnectMaxMs; i++) {
      ms *= 2;
    }
    if (ms > this.reconnectMaxMs) {
      ms = this.reconnectMaxMs;
    }
    return ms;
  }
}
