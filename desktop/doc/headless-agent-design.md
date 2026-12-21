# 无头 Agent 设计（只读能力 + 凭据加密 + 轮换推送）

> 已被 [headless-agent-architecture.md](./headless-agent-architecture.md) 取代：
> 协议与执行核心已迁到 `packages/agent_protocol` / `packages/agent_core`，CLI 只是宿主；
> 轮换推送按新文档的决策删除，只保留吊销 + 重签。

## 目标与边界

远端 Debian 服务器没有桌面，不搬完整 Flutter GUI。无头 Agent 是一个**独立 Dart 子包**，
复用云端终端的 WebSocket 协议和名额白名单，只做「连上 → 心跳 → 接任务」。

- 产物：`agent/`，独立 `pubspec.yaml`，`dart compile exe` 产出单文件二进制。
- **不 import 主仓库 `lib/`**：那条链全量依赖 Flutter（`AppLogger`、`ChatService`、
  `RemoteBotAgent` 都在用 `flutter/foundation.dart`），编译会拖拽整个 SDK 与插件。
- 协议模型现阶段在 `agent/lib/src/protocol.dart` 里做最小实现；等能力接入时再统一迁移到
  纯 Dart 共享包，避免一次性改动 40 处 Flutter import。
- SSH 不在协议里：只用于部署二进制、写 systemd 单元、注入凭据。

## 目录

```
agent/
├── pubspec.yaml                 # cryptography / http / path；dev: test
├── bin/dobuilder_agent.dart     # CLI 入口
├── lib/src/
│   ├── cli.dart                 # pair / serve / status / rekey
│   ├── bot_registry.dart        # ready/bots_updated 里的机器人能力名册
│   ├── capabilities.dart        # 只读能力白名单 + 参数校验 + 执行
│   ├── config.dart              # 配置、Token、状态快照
│   ├── credential_crypto.dart   # PBKDF2 + AES-GCM 凭据 envelope
│   ├── logger.dart              # stderr 日志（journald 收集）
│   ├── metrics.dart             # /proc 只读 CPU/内存/uptime 采样
│   ├── pairing_client.dart      # POST /api/pair/claim
│   ├── protocol.dart            # URL/码/帧的最小协议实现
│   ├── runtime.dart             # 任务分发：白名单校验 + 状态回报
│   ├── task_feed.dart           # 内存任务快照（tasks.list 数据源）
│   └── ws_client.dart           # auth / ready / ping / bot_task，自动重连
├── deploy/
│   ├── dobuilder-agent.service
│   └── install.sh
└── test/                        # 纯 Dart 单测
tool/build_agent_linux.sh        # dart compile exe → dist/linux/dobuilder-agent
```

## 配置与凭据

默认目录 `/var/lib/dobuilder-agent`（可用 `DOBUILDER_AGENT_CONFIG_DIR` 覆盖）：

```
config.json         # Worker、room、terminalId、slotId、显示名（0600）
credentials.json    # Token 或加密 envelope，pair 时写入（0600）
state.json          # serve 进程的在线状态快照（0600）
```

Token 读取优先级：`DOBUILDER_AGENT_TOKEN` → `DOBUILDER_AGENT_CREDENTIAL_FILE`
（systemd `LoadCredential=`）→ `credentials.json`。外部注入时 `pair` 不再落本地文件。

需要落盘时用口令加密：`pair --passphrase-file FILE`（或环境变量
`DOBUILDER_AGENT_PASSPHRASE` / `DOBUILDER_AGENT_PASSPHRASE_FILE`）写出 envelope：
PBKDF2-HMAC-SHA256（21 万次，随机 16 字节盐）派生 256 位密钥，AES-256-GCM
加密 Token，最后把 salt/nonce/ciphertext/MAC 以 Base64 存成 JSON。
`serve` 读加密文件时必须提供同一口令；`rekey` 可升级历史明文凭据或换口令。
Linux 上没有钥匙串，不要指望 `SecretProtector`（它在非 Windows/macOS 上是明文）。

## CLI

```bash
dobuilder-agent pair 'dobuilder://pair?u=https%3A%2F%2F...&c=123456' --name debian
dobuilder-agent pair 123456 --server https://worker.example --name debian
dobuilder-agent serve --verbose --passphrase-file /etc/dobuilder-agent/passphrase
dobuilder-agent status
dobuilder-agent rekey --passphrase-file NEW --old-passphrase-file OLD
```

- `pair`：用一次性码认领名额。服务端原子占码 + 原子占名额，一个名额只能绑一台终端。
- `serve`：`role=agent` 常驻连接；25s 一次 `ping`；认证失败停止重连，其余断线指数退避。
- `status`：读本地快照，不打印 Token；会显示凭据是否加密。
- `rekey`：把明文凭据升级成加密，或换口令重新加密；不重新配对。

## 协议帧

```jsonc
// → 服务端
{"type":"auth","terminalId":"term_…","token":"…","room":"lobby",
 "displayName":"debian","avatar":"","role":"agent",
 "device":{"name":"debian","platform":"linux","artifact":"satellite",
           "version":"0.1.0",
           "capabilities":["tasks.list","device.runtime.status","system.metrics"],
           "capabilitySpecs":[…],"writeCapabilities":[],"rustdeskId":""}}

{"type":"ping"}
{"type":"bot_task_status","taskId":"tsk_…","status":"running","note":"…"}
{"type":"bot_response","botId":"bot_…","taskId":"tsk_…","replyToId":"m_…",
 "text":"{…JSON…}","preview":"{…}","fullText":"{…}"}
```

服务端回 `ready`（就绪）、`pong`、`bot_task`、`bot_task_cancel`、`bots_updated`、`error`，
以及凭据轮换帧：

```jsonc
// ← 服务端（主终端轮换该名额凭据后，由房间 DO 推给在线 agent）
{"type":"token_rotated","terminalId":"term_…","slotId":"slot_…",
 "token":"新的64位Hex","at":1234567890}
```

Agent 校验 terminalId/slotId 归属后先把新 Token 写回本地（加密或外部注入源除外），
随即用新 Token 立即重连；离线设备收不到推送，仍用轮换结果里的 Token 手工更新。
`artifact=satellite` 让服务端把它注册成分身类设备助手，而不是会聊天的设备。
成功终态只能由 `bot_response` 表达；`bot_task_status(success)` 服务端会忽略。
`ready.pendingTasks` 里的离线任务与在线 `bot_task` 走同一条执行链。

## 只读能力（第 3 步）

| 动作 id | 数据源 | 说明 |
| --- | --- | --- |
| `tasks.list` | 内存任务快照 | 与主终端共用 `packages/task_core` 的 `TaskEntry` / `TaskSnapshot`；`scope=planned` 恒为空，`limit` 1~50 |
| `device.runtime.status` | 进程自身 | 明确标记无保险箱/自动化/提醒/备份调度，不谎报主力端状态 |
| `system.metrics` | `/proc/stat`、`/proc/meminfo`、`/proc/uptime` | 不执行命令、不读进程命令行；非 Linux 返回带 note 的空采样 |

执行前做**双重白名单**：本机 `AgentCapabilities.readOnlyIds` + `ready.bots` 里该机器人声明的
`capabilities`；还要校验任务的 `ownerTerminalId` 是本机。写操作（`app.invoke`、
`automation.run`、`reminder.create`）、自然语言任务、未知能力一律回 `failed`。

## 服务端依赖

1. 必须先执行 `npm run db:migrate:remote` 应用 `0006_terminal_slots.sql`，
   否则新签发的终端进不了白名单。
2. `verifyTerminal` 已加名额校验与房间一致性校验：名额只在其 `room` 内有效，
   WS / 配对码 / 名额管理 / 文件上传下载都按目标房间校验；主终端（owner）例外，
   保留跨房间管理能力。`POST /api/terminals` 在认领 owner 后关闭。
   0006 回填的 `lobby` 兼容名额在首次连上真实房间时自动归属，之后不再跨房间。
3. `room.ts` 心跳补丁：名额卡片的在线状态取自 `terminals.last_seen_at`，
   原来只在 auth 时写一次，长连接两分钟后会显示离线；现在 `ping` 按 30s 节流续期。
4. 轮换凭据时 `slots.ts` 通过房间 DO 的 `/token/rotate` 把新 Token 推给该终端的
   agent 连接，响应里的 `pushed` 是实际送达的连接数；`pushError` 非空表示推送失败。

## 部署

```bash
# 在目标 Debian（或 Linux CI）上
bash tool/build_agent_linux.sh
sudo bash agent/deploy/install.sh --binary dist/linux/dobuilder-agent \
  --passphrase-file /path/to/secret
sudo -u dobuilder /usr/local/bin/dobuilder-agent pair '<配对串>' \
  --name "$(hostname)" --passphrase-file /etc/dobuilder-agent/passphrase
sudo systemctl start dobuilder-agent
sudo journalctl -u dobuilder-agent -f
```

验收：主终端「设置 → 云端服务 → 终端名额」里对应 slot 显示**在线**；
`dobuilder-agent status` 显示 `connected: true`。

## 当前限制（后续步骤）

- **只接了三项只读能力**：`system.processes` / `network.info` / `system.software` 属于隐私能力，
  写操作（`app.invoke` / `automation.run` / `reminder.create`）与依赖桌面的 `notify` 均未接。
- **口令由部署方保管**：加密强度取决于口令质量；口令泄漏等同于 Token 泄漏。
  推荐 systemd `LoadCredential` 注入，不要把口令写进 unit 的 Environment。
- **名额房间一次性归属**：0006 回填的存量名额首次连到非 lobby 房间时会写入该房间，
  之后该终端只能在本房间使用；要换房间需主终端解绑后重新配对。
- **离线设备轮换**：推送只对在线 agent 连接有效；离线设备仍需手工写入轮换结果里的 Token。
  外部注入 Token 的模式只能更新内存，需同步更新注入源，否则重启后用旧 Token 认证失败。
- **跨平台**：`dart compile exe` 不支持交叉编译，Linux 产物必须在 Linux 上构建。
