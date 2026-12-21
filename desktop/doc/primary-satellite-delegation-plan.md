# 主终端分身模式托管执行实施计划（复用平台分身产物）

> 状态：P0–P3 已落地（2026-12-20）；剩 P4 清理与 macOS/Linux 评估。
> 目标读者：实施本计划的开发者 / Agent
> 相关文档：[satellite-runtime-architecture.md](./satellite-runtime-architecture.md)、
> [dual-artifact-design.md](./dual-artifact-design.md)、
> [multi-primary-terminal-plan.md](./multi-primary-terminal-plan.md)、
> [agent-deploy.md](./agent-deploy.md)、[windows-agent-plan.md](./windows-agent-plan.md)

## 0. 一句话结论

主终端进入「分身模式」后**不再在 UI 进程内执行 `role=agent`**，而是由主终端拉起
**随主终端同版本发布的本机分身产物**（Windows 首发：`dobuilder-agent.exe` +
`dobuilder-runtime.exe` + `libdobuilder_qjs.dll`）。daemon 使用主终端席位签发的
**短期委托票据**接管同一 `terminalId` 的唯一执行连接；主终端退为
`role=chat` + 数据能力宿主 + 写确认 UI。

- 不新增终端、不占分身名额、不改变主终端产物/席位/机器人 id。
- 独立分身（独立凭据、独立名额、扫码配对）完全不受影响。
- 先 Windows 落地；macOS / Linux 的分身模式暂不切换。
- 迁移期保留进程内执行作为开关回退，稳定后删除分身模式的进程内执行路径。

## 1. 目标与非目标

### 1.1 目标

1. 分身模式的执行器只剩一套：daemon + sidecar，不再由主终端进程内
   `RemoteBotAgent` + `BotCapabilities` 执行分身任务。
2. 执行语义统一：`runtime/workspaces/<runId>/`、`runtime/runs/`、`sandbox/`、
   `runtime_policy.json`、路径 jail、写前快照与回滚都由 daemon/sidecar 提供。
3. 身份语义不变：服务端看到的仍是主终端名额（`slot.is_primary=1`）、
   `owner`、`bot_id = bot_<slotId>`，不消耗「每账号 3 台分身」。
4. 主终端独有的数据 / UI 能力与写确认不丢：通过本机控制面中继给 daemon，
   写操作仍由主终端按现有 `BotWritePolicy` 确认。
5. 产物一次构建、按平台复用：Windows 主终端发布包携带同 SHA 的 worker 产物并校验版本；
   开发期可指定本地 worker 目录。
6. 可观测、可回滚：控制台能区分「未启动 / 启动中 / 就绪 / 降级 / 失败」，
   失败时可回退旧进程内执行。

### 1.2 非目标

- 不把 daemon 合进主终端进程；不改变「只有一个进程持有 `role=agent`」
  「不可信脚本不进持身份进程」两条不变量（见 `satellite-runtime-architecture.md`）。
- 不改变主终端**非分身模式**的本机助手实现（`RemoteBotAgent` 继续保留给主终端模式）。
- 不做 Windows 独立 Flutter 分身 UI；Windows 的分身产物就是 headless worker，
  主终端分身模式是它的控制台。独立分身仍按现有 macOS / Linux 路线。
- macOS / Linux 分身模式本轮不切到 daemon：macOS 暂无 sidecar，切过去会丢掉
  现有 `runtime.*` 能力，需先补齐 worker 能力对等。
- 不新增跨进程通道：远端仍是 `role=agent` WS，本机仍是控制面
  （Unix socket / Windows 回环 TCP + token）。
- 不顺手改配对、账号体系、终端页其他终端管理流程。

## 2. 现状与差距

| # | 现状 | 位置 | 影响 |
|---|---|---|---|
| 1 | 分身模式走进程内 `RemoteBotAgent` + `BotCapabilities`，同时以 `agent+chat` 角色连 WS | `packages/app_kit/lib/services/chat/remote_bot_agent.dart`、`lib/app.dart`（`_prepareSatelliteMode`） | 与 daemon 是同一语义的两份实现，能力/目录/策略持续漂移 |
| 2 | daemon 有独立 `role=agent`、sidecar、`runtime/workspaces`、jail/快照/策略 | `dobuilder-agent-worker/agent/lib/src/`、`doc/agent-deploy.md` §4.4 | 主终端分身模式没有这些目录与边界 |
| 3 | 服务端按 `terminalId` 找执行连接，同一 `terminalId` 只允许一条 executor，新连接会踢掉旧连接 | `server/src/room.ts` 的 `closeOtherExecutors`、`hasOtherSocket` | 委托需要严格的「主终端先释放 executor，再让 daemon 接入」顺序 |
| 4 | 已有同机冲突探测：daemon 与主终端 `terminalId` 相同则暂停进程内执行 | `remote_bot_agent.dart` 的 `detectLocalDaemonConflict` / `suspendExecution` | 现在是「发现就停」，没有「接管 / 生命周期管理」 |
| 5 | 服务端 `device_bots.kind` 由 slot 决定（主终端正确），但 `artifact` 取客户端上报；`pairState` 按 `artifact` 分主/分身；daemon 把 `artifact` 硬编码为 `satellite` | `room.ts:2781-2803`、`:7634-7647`；`dobuilder-agent-worker/agent/lib/src/cli.dart:725-729` | 委托 daemon 用主终端身份连上后，设备名册/配对状态可能被误判为分身 |
| 6 | 数据查询由服务端路由给 owner 执行器，且 owner 自己发查询会被拒绝（「主终端请用本地查询接口」） | `room.ts:1500-1600` | 委托 daemon 与主终端同 `terminalId`，不能走云端自查询，只能本机中继 |
| 7 | 写确认在 daemon 侧只有「发远程确认卡 / 失败关闭」，主终端有本地确认 UI 与写策略 | `bot_write_policy.dart`、worker `runtime/` 写确认路径 | 委托模式需要把确认请求送回主终端控制台 |
| 8 | worker 在主仓之外，产物按 worker 自己的 commit SHA 发布；主终端 Windows 发布没有携带 worker | `dobuilder-agent-worker/tool/build_agent_windows.ps1`、`tool/`、`.github/workflows/` | 必须锁定 worker 版本，否则只是把代码漂移换成版本漂移 |
| 9 | Windows 分身平台已置为 `ready`（2026-12-20） | `packages/app_kit/lib/core/terminal_platforms.dart`、`server/src/platforms.ts` | Windows 不做 Flutter 分身端，只出 headless worker；主终端分身模式内置同一份 `worker/windows` |
| 10 | 主终端工程清单在 `~/DoBuilder/projects`，daemon 的工程注册表在实例目录 `runtime/projects.json` | `app_kit` 工程服务、worker `ProjectRegistry` | 委托执行要跑主终端工程时，必须把工程清单与路径映射在启动时同步给 daemon |

## 3. 目标结构

```text
主终端 DoBuilder（primary artifact，保持原产物）
  ├─ UI / SatelliteModeConsole
  │    ├─ 任务记录（读 daemon 控制面 tasks + 订阅变化）
  │    ├─ 写确认卡片（沿用现有确认组件与 BotWritePolicy）
  │    └─ 状态/错误/worker 版本
  ├─ chat 连接：role=chat（同一 terminalId，主终端席位）
  ├─ host 能力宿主：data_query（diary/music/library…）、system.power 等
  │    与现有 DataQueryRegistry / BotCapabilities / 写策略
  └─ DelegatedExecutorSupervisor（新）
       ├─ 校验内置 worker 版本 / manifest
       ├─ 申请、续期、吊销委托票据
       ├─ 拉起 / 停止 delegated worker 子进程（stdin 控制生命周期）
       └─ 控制面客户端：host 能力注册、任务/事件订阅、中继请求应答
                     │ 本机控制面（现有 socket / 回环 TCP + token）
                     ▼
  delegated worker 实例（复用内置的同平台分身产物）
    ├─ dobuilder-agent：role=agent、purpose=executor、同一 terminalId（委托票据）
    ├─ dobuilder-runtime：sidecar，stdio JSON，执行 fs/exec/project/git/QuickJS
    └─ 实例目录 <主终端 config root>/delegated-worker/
         runtime/{projects.json,runs/,workspaces/<runId>/}
         sandbox/{temp,persist}/  logs/  runtime_policy.json
         控制面端点 + 控制令牌（文件权限仅当前用户）
```

### 3.1 对外（云端）看到的不变量

- `terminals` 行、slot、`owner`、`bot_id`、设备名、配额与独立分身路径都不变。
- 连接身份仍是主终端 `terminalId`，但认证凭证是委托票据；连接 attachment 标记
  `delegated=true`，只允许 `role=agent`、`purpose=executor`。
- 同一时刻同一 `terminalId` 只能有一条 executor：委托 daemon 在线时，主终端
  的聊天连接必须是纯 `role=chat`（不带 `agent`）。
- 设备名册与配对状态按 slot 的 `is_primary` 推导主/分身，不再被客户端上报的
  `artifact` 带偏；委托连接上报 `artifact=primary`（或由服务端按 slot 规范化）。

## 4. 关键设计决策

### D1 委托身份：短期票据，不传递主终端长期 token

**决策**：服务端新增「主终端执行委托票据」。

- 新增 D1 migration `0032_terminal_delegations.sql`（当前最高为 `0031`）：

  ```sql
  CREATE TABLE terminal_delegations (
    id TEXT PRIMARY KEY,
    terminal_id TEXT NOT NULL,
    token_hash TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    revoked_at INTEGER,
    created_at INTEGER NOT NULL
  );
  CREATE INDEX terminal_delegations_terminal ON terminal_delegations(terminal_id);
  ```

- 新增终端鉴权 HTTP 接口（沿用现有 `x-terminal-id` / `x-terminal-token` 头）：
  - `POST /api/terminals/self/delegation`：只有 `slot.is_primary=1` 且未吊销的
    主终端可调用；返回 `{delegationId, ticket, expiresAt}`。同一 `terminalId`
    再签发时吊销旧票据（只保留最新一张）。
  - `DELETE /api/terminals/self/delegation/:id`：主动吊销。
- WS 认证帧（`packages/runtime_core` / worker 各自的 auth 构造）在委托模式下：
  `terminalId` 仍为主终端 id，`token` 填票据，附带 `delegationId` 与
  `purpose=executor`；服务端 `verifyTerminal` 分支校验
  `terminal_delegations` 行未过期/未吊销/哈希匹配，并拒绝 `chat` 角色。
- 不把主终端长期 token 交给 daemon：避免第二份长期秘密、轮换与吊销失配。
- 不给委托 daemon 单独开分身名额：否则消耗 3 台配额且改变席位/机器人归属。
- 委托票据只能用于 `/ws` 认证，不能调 `/api/me/*`、`/api/terminals/slots*`
  等 REST 接口，也不能在委托模式下走 token 轮换写回主终端凭据。

**备选与否决原因**：

- 复用主终端原始 token（即使只放内存）→ daemon 崩溃转储/内存读取即可拿到
  长期主终端凭据，且无法单独吊销；否决。
- 委托 daemon 当独立分身配对 → 占名额、`bot_id` 变化、终端页多一台设备，
  违背「分身模式保留主终端席位」语义；否决。

### D2 委托 worker 实例与生命周期

- **独立实例目录**：`<主终端 config root>/delegated-worker/`
  （Windows 默认 `%APPDATA%\DoBuilder\delegated-worker`；macOS
  `~/Library/Application Support/DoBuilder/delegated-worker`）。
  不复用用户的 `%LOCALAPPDATA%\DoBuilderAgent` 或 `~/.dobuilder-agent`，
  避免和独立分身 daemon 抢实例锁/配置/账号。
- **启动方式**：主终端以子进程拉起内置 worker：
  `dobuilder-agent serve --delegated --config-dir <实例目录> --no-chat`。
  委托引导信息（`serverUrl`、`room`、`terminalId`、`delegationId`、`ticket`、
  `ticketExpiresAt`、`parentPid` 等）通过**子进程 stdin 一行 JSON** 传入，
  不写磁盘、不进命令行参数（避免进程列表泄露），不写日志。
- **父子生命周期**：主终端保持 stdin 管道打开；daemon 读到 stdin EOF 即优雅退出
  （清理控制面端点/令牌文件）。主终端退出/崩溃时 OS 关闭管道，daemon 自动退出，
  不留下孤儿 executor。主终端正常退出前另外调用控制面 `shutdown` 并等待退出，
  超时才强杀。
- **票据续期**：daemon 需要重连时向主终端控制面请求新票据
  （`delegation.renew`），主终端续签后下发 `delegation.update`；
  daemon 不得自己读主终端凭据文件。主终端不存在则 daemon 退出。
- **单实例**：沿用 worker 实例锁；启动前主终端探测实例目录控制面，
  残留端点先清理。daemon 启动后先 `ping/status`，确认 `terminalId` 与
  委托一致、连接状态为已连接、版本正确，才算就绪。
- **与独立 daemon 的关系**：若探测到本机有独立 daemon 已经在用**同一个主终端
  `terminalId`**，拒绝启动委托并给出明确错误（不能静默顶掉），保留现有防护；
  用其他身份的独立 daemon 不受影响。
- **状态机**：`disabled → checking → starting → ready → (degraded | stopping)`
  。控制台展示稳定错误码与日志入口；daemon 崩溃时自动重试（退避，最多 N 次），
  仍失败则按开关决定回退进程内执行或停在错误态。

### D3 能力归属、数据中继与写确认

在 `packages/app_kit/lib/services/chat/bot_capabilities.dart` 与能力清单层把能力
显式分成两类（新增分类表并加测试，禁止两边都声明同一 id）：

- **执行类（委托模式下由 daemon/sidecar 提供）**：
  `runtime.shell` / `script.run` / `project.*` / `git.*` / `app.*` / `plugin.invoke` /
  `system.open_url` / `system.metrics` 等本机执行与设备操作；
  以及 worker 既有的 `os.*` / `sandbox.*` / `fs.*` / `exec.*` / `native.*`。
- **宿主类（委托模式下由主终端提供，经控制面暴露给 daemon）**：
  数据能力（`diary.*`、`music.*`、`library.*` 等 `DataQueryRegistry` 域）、
  `system.power`、提醒/自动化/任务/备份等依赖主终端数据与 UI 会话的能力。

中继机制（只用现有本机控制面，不新增通道）：

1. 主终端启动委托 daemon 后，通过控制面 `host.register` 下发宿主能力描述符、
   `BotWritePolicy` 快照、以及本机工程清单（`id/name/remote/localPath` 仅本机控制面传输，
   daemon 写入 delegated 实例的 `runtime/projects.json`，上报远端时仍只报非敏感字段）。
   主终端能力或工程变化时重新下发并触发 daemon `refreshRegistration`。
2. daemon 注册自己的执行能力 + 代理的宿主能力，一起上报服务端；服务端名册与
   现有派发逻辑不变。
3. daemon 收到命中宿主能力的调用时，通过控制面事件发 `host.invoke`
   （`requestId/actionId/args/timeoutMs`）；主终端用现有能力实现/数据查询执行器执行，
   回 `host.respond`。超时/主终端不可用返回 `host_unavailable`，**不回退云端查询**。
4. 数据查询（`diary`/`music`/`library`）在委托模式下直接走本机中继，不经过
   `room.ts` 的 `owner` 查询路由（那份路由保持给独立分身用）。
5. 写确认：daemon 把确认请求通过控制面 `confirm.request` 推给主终端控制台，
   主终端复用现有写策略与确认弹窗，回 `confirm.respond`；超时按现有策略
   （默认 fail-closed）处理。**不能因为同机就自动放行。**
6. 任务/事件展示：主终端 `SatelliteModeConsole` 不再读进程内 `RemoteBotAgent`
   的任务表，改读 `AgentDaemonBridge.tasks()` + `subscribe()`（复用
   `AgentRuntime` 控制台模式与 `RuntimeTaskFeedAdapter` / `task_core` 契约）。
   聊天仍由主终端自己的 `role=chat` 连接承载，委托 daemon 强制 `--no-chat`。

### D4 主终端连接角色交接顺序

进入分身模式（严格串行，任一步失败可恢复）：

1. 收到 `primary.state` 的 `mode=satellite`；检查开关、平台、内置 worker manifest。
2. 预检同机独立 daemon 是否占用同一 `terminalId`；有则报错，不抢。
3. 主终端释放 executor：把 `RemoteBotAgent` 的合并连接切为纯 `chat` 连接
   （或断开重连为 `role=chat`），确认本地不再有 `role=agent` 连接。
4. 申请委托票据 → 拉起 delegated worker → 等控制面 `ping/status` 且连接就绪。
5. 主终端注册宿主能力/工程/策略；控制台切到 daemon 任务源；进程内执行保持停止。
6. 失败：停止 worker、吊销票据、恢复主终端 `agent+chat` 合并连接；
   若开关允许回退则恢复进程内执行并在控制台显示降级原因，否则显示错误。

退出分身模式：

1. 吊销票据，控制面 `shutdown` daemon，等待子进程退出（超时强杀）。
2. 切换控制台/解绑任务源，恢复主终端合并连接与进程内执行。

### D5 Worker 构建与版本锁定

- 主仓新增 `scripts/worker_release.json`（或 `.lock`）钉住
  `dobuilder-agent-worker` 的 commit SHA、Windows 产物名与 SHA256。
- 发布 / 构建 Windows 主终端时按该 commit 获取或构建 worker 产物
  （优先复用 worker 仓库 `satellite-artifacts` 中该 SHA 的 zip，取不到再在
  worker 仓库构建），复制到主终端可执行文件旁的 `worker/windows/`：
  `dobuilder-agent.exe`、`dobuilder-runtime.exe`、`libdobuilder_qjs.dll`、
  `manifest.json`（worker commit、`AgentBuildInfo.label`、文件 SHA256）。
- 主终端启动委托前校验 manifest、文件存在与哈希，并用控制面 `status`
  读取 worker 构建标签与协议版本；不匹配拒绝启动并记录 `ERROR`。
- 开发期允许显式 `DOBUILDER_WORKER_DIR` 指向本地 `dist/windows`；
  **仅 debug 构建生效**，release 只认内置 manifest 路径。
- 共享包（`agent_protocol` / `runtime_core` / `chat_core` / `task_core` /
  `capability_core`）的协议版本在 manifest/握手里对齐；worker 控制面协议版本
  不兼容直接拒绝。

## 5. 分阶段实施

依赖顺序：P0 服务端契约 → P1 worker 委托模式 → P2 主终端监督/交接/中继 →
P3 打包与 Windows 默认启用 → P4 清理收敛。P0 与 P1 在接口敲定后可并行。

### P0 服务端委托票据与身份语义

改动：

- `server/migrations/0032_terminal_delegations.sql`。
- `server/src/index.ts`：挂载 `POST /api/terminals/self/delegation`、
  `DELETE /api/terminals/self/delegation/:id`，放在 `/api/terminals` 其他路由之前。
- `server/src/auth.ts` / 新模块：签发/吊销/校验委托票据，单 terminal 只保留最新一张；
  仅允许主终端签发；过期/吊销拒绝。
- `server/src/room.ts`：
  - WS auth 识别委托票据（`delegationId` + 票据 token），标记 `delegated=true`，
    拒绝 `chat` 角色；仍走 executor 路径写 presence/bot/projects；
  - 设备名册 `artifact`/`pairState` 主分身归类以 slot `is_primary` 为准，
    不被委托连接上报值带偏；`ready.slot` 补 `isPrimary`（向后兼容新增字段）；
  - `closeOtherExecutors` 保持单 executor；委托连接断开/吊销后的离线判定一致。
- 测试：`server/test/` 增委托票据生命周期、非主终端拒绝、过期/吊销、
  同 terminal 单 executor、委托连接不能带 chat/不能调管理 REST、
  主终端席位与 botId 不变、旧客户端行为不变。

验收：

- `cd server && npm test && npm run typecheck` 通过。
- 旧版本主终端/独立分身/daemon 不传新字段照常工作。
- 委托 daemon（测试客户端）用票据连上后，名册里仍是原主终端 slot/bot。

### P1 Worker 委托执行模式

改动（`dobuilder-agent-worker`，改协议时同步主仓 `packages/agent_protocol` 等）：

- `agent/lib/src/cli.dart`：
  - 新增 `serve --delegated`：从 stdin 读一行引导 JSON；不读/不写
    `credential.json` 长期凭据，不写 `onTokenRotated` 到磁盘；强制 `--no-chat`；
    禁用 `pair` / 独立设置写入；监听 stdin EOF 优雅退出；
  - 委托模式 endpoint 上报 `artifact: 'primary'`（或由服务端按 slot 规范化），
    实例目录用 `--config-dir`，默认相对路径落在实例工作区；
  - `data_query` 域命中宿主中继时改走控制面 `host.invoke`，不走云端查询；
  - `runtime_policy.json` 使用委托实例目录内的策略，由主终端下发/维护。
- `agent/lib/src/control_server.dart`：协议版本递增，新增：
  - 命令：`host.register`（宿主能力描述符 + 写策略 + 工程清单）、
    `delegation.update`、`host.respond`、`confirm.respond`；
  - 事件：`host.invoke`、`confirm.request`（沿用 `events.subscribe` 通道与序号）。
- 写确认：委托模式下写执行器使用控制面确认器，未连接/超时 fail-closed。
- 工程注册：委托实例写入主终端下发的工程路径映射，支持
  `project.*` / `runtime.*` 在对应目录执行；上报远端仍不泄露绝对路径。
- 测试：委托引导解析、不落盘凭据、EOF 退出、强制无 chat、宿主能力代理往返/
  超时、确认往返/fail-closed、工程映射、workspace 目录语义、控制面兼容门禁。

验收：

- worker 仓 `dart format --output=none --set-exit-if-changed . && dart analyze && dart test` 通过。
- 手工：用开发服务器签发的票据启动 delegated daemon，同一 `terminalId`
  作为唯一 executor 上线，任务落在实例 `runtime/workspaces/<runId>/`；
  数据查询/写确认经假主终端中继成功。

### P2 主终端监督器、角色交接与中继

改动：

- 新增 `packages/app_kit/lib/services/agent/delegated_executor_supervisor.dart`
  （或 `services/delegated/`）：平台启动器接口、Windows 定位内置 worker、manifest/
  版本校验、spawn + stdin 引导/保活、控制面探测、票据申请/续期/吊销、
  状态机、崩溃重启退避、日志（不得打印票据）。
- 主终端交接（`remote_bot_agent.dart`、`lib/main.dart`、`lib/app.dart`）：
  - 分身模式不再只调用 `suspendExecution`；改为释放 executor 角色 → 启动托管 →
    成功停止进程内执行 / 失败恢复；
  - `detectLocalDaemonConflict` 区分「独立 daemon 占用同 terminalId」（拒绝）
    与「本程序拉起的 delegated 实例」（预期）；
  - 纯 `chat` 连接路径保持 `primary.state`、聊天、`ready.slot` 正常。
- 控制台（`lib/screens/satellite_mode_console.dart`）：
  - 任务源切到 `AgentDaemonBridge`（或统一的任务源接口），展示 delegate 状态、
    worker 版本、错误码与重试；确认卡片复用现有写确认组件。
- 宿主能力中继：新增宿主能力分类与 `host.register` / `host.invoke` /
  `confirm.request` 主终端侧处理器；注册 `DataQueryRegistry` 域、`system.power`
  等宿主能力；同步工程清单与写策略。
- 特性开关：`satelliteDelegatedExecution`（Windows 默认关闭，P3 打开）；
  关闭时保持当前进程内实现。`AgentRuntime`（独立 Flutter 分身 UI）逻辑不动。

验收：

- 单测/组件测试覆盖：进入/退出顺序（先释放 agent 再让 daemon 认证）、
  失败回退、daemon 崩溃重启、主终端崩溃后 daemon EOF 退出、同身份独立 daemon
  拒绝、能力分类无重复/无遗漏、数据中继与确认卡片、纯 chat 连接仍收
  `primary.state` / 聊天消息。
- `./tool/check.ps1` 与相关 app_kit 测试通过；Windows 手工全流程可切换并恢复。

### P3 Windows 打包、版本校验与默认启用

改动：

- 新增 `scripts/worker_release.json` 与 Windows 打包步骤（构建/发布脚本或文档化命令），
  把同 SHA worker 三件套 + `manifest.json` 放到主终端发布目录的 `worker/windows/`；
  校验脚本检查文件、SHA、构建标签。
- 主终端启动校验 worker manifest/version；release 不读 `DOBUILDER_WORKER_DIR`。
- 打开 Windows `satelliteDelegatedExecution` 默认值；保留回退开关与显著降级提示。
- 文档同步：`doc/agent-deploy.md`、`doc/dual-artifact-design.md`、
  `doc/satellite-runtime-architecture.md`（目标态落地说明）、
  `doc/terminal-management.md` 的 Windows 分身产物说明（headless worker，
  由主终端分身模式托管；不再列为需要独立 Flutter UI 的 `planned` 平台）。

验收：

- 干净 Windows 机器仅安装主终端发布包即可进入分身模式：自动拉起内置 worker，
  终端页不新增分身实例、不占配额；退出后主终端恢复。
- 删除/篡改 worker 文件或版本不匹配时拒绝启动并给出可诊断错误，可回退。
- 打包校验纳入发布前检查；README/部署文档步骤可复现。

### P4 稳定后清理

- 删除分身模式下的进程内执行分支与旧冲突暂停逻辑（`RemoteBotAgent` 仅保留给
  主终端正常模式本机助手）；合并重复的任务源/确认路径。
- 更新架构文档与 AGENTS 约定：分身模式执行归 daemon；Windows 分身产物 = worker；
  主终端只保留宿主能力。
- 评估 macOS / Linux 是否切到委托模式：先补齐 macOS sidecar / `runtime.*` 与
  Windows 的能力对等，再做独立开关，不与本轮混做。
- 清理不再使用的开关或改为只读诊断。

## 6. 验收总表（端到端）

1. **身份/配额**：Windows 主终端进入分身模式，服务端只有一条 `role=agent`
   连接，terminalId 为主终端、slot `is_primary=1`、`bot_id` 不变；
   终端页主终端实例数/分身实例数不变。
2. **执行落点**：任务在 delegated 实例的 `runtime/workspaces/<runId>/` 执行；
   脚本崩溃只影响 sidecar；写前快照/回滚/路径 jail 生效。
3. **宿主能力**：`diary.*` 等数据查询在本机中继成功，主终端不在线/中继超时则
   `host_unavailable`，不出现云端自查询或静默降级。
4. **写确认**：写操作弹出主终端确认卡片，走 `BotWritePolicy`；超时 fail-closed。
5. **生命周期**：退出分身模式恢复主终端执行；杀 daemon 自动重试/降级；
   杀主终端 daemon 随 stdin EOF 退出；重启无残留 executor/端口/令牌。
6. **隔离**：其他身份的独立 daemon / 独立分身不受影响；同身份独立 daemon
   触发明确拒绝而不是互相踢。
7. **版本**：manifest/SHA/构建标签/控制面协议版本不匹配时拒绝启动并可回退；
   开发覆盖只在 debug 生效。
8. **兼容/回滚**：关闭开关即回到现有进程内分身模式；服务端新增字段/表对旧客户端无感。

## 7. 风险与对策

| 风险 | 对策 |
|---|---|
| 交接瞬间两条 executor 抢任务 / 主终端 chat 被踢 | 严格「先释放 agent（切纯 chat）→ 再启动 daemon」；服务端单 executor 兜底；失败恢复顺序有集成测试 |
| 同机独立 daemon 抢同一 `terminalId` | 启动前探测并拒绝；委托实例用独立目录/控制面，不复用独立 daemon 实例 |
| 主终端崩溃留下孤儿 daemon 持身份 | stdin 管道 EOF 自动退出 + 委托票据 TTL + 主终端下次启动清理残留 |
| 能力清单重复或遗漏导致“声明了没人执行” | 主终端显式能力分类表 + parity/无交集测试；daemon 只上报已注册可执行能力；中继不可用时不虚报 |
| 写确认被同机信任绕过 | 委托确认必须经控制面回主终端，复用现有策略；超时 fail-closed；加测试 |
| 版本漂移（主终端/worker/共享包） | 钉 worker commit + manifest SHA + 握手构建标签/控制协议版本校验；release 不认外部目录 |
| 数据/工程路径暴露 | 目标路径映射只走本机控制面；远端上报沿用现有去敏口径（不报绝对路径） |
| Windows 无侧车 / macOS 缺 sidecar 的平台差异 | Windows 首发带齐三件套；macOS/Linux 本轮不切，能力对等后再评估 |

## 8. 实施默认值（无需再确认即可照此开工）

- 委托票据 TTL 默认 12 小时；重连前通过控制面向主终端续签；同一 terminal 仅一张有效。
- 委托实例目录固定 `<主终端 config root>/delegated-worker/`。
- 委托 daemon 不允许 chat 角色；聊天始终留在主终端。
- 中继超时默认与现有能力调用超时一致；宿主不在线返回 `host_unavailable`。
- Windows 先做；macOS/Linux 分身模式保持现状。
- 迁移期保留 `satelliteDelegatedExecution` 回退开关，P4 再清理。

## 9. 实施进度（2026-12-20）

已落地：

- **P0 服务端**：`0032_terminal_delegations.sql`、`delegations.ts`、`auth.ts`
  `verifyDelegatedExecutor`、`room.ts` 委托认证/单 executor/名册按 slot 归类；
  `server/test/delegation.test.ts` 覆盖票据可用性，`npm test` / `npm run typecheck` 通过。
- **P1 worker**：
  - `serve --delegated`：stdin 一行引导、强制无 chat、不读写长期凭据、EOF 退出；
  - 控制面 `host.register` / `host.invoke` / `host.respond` / `confirm.request` /
    `confirm.respond` / `delegation.update`；
  - 宿主能力代理（执行走控制面中继，超时 `host_unavailable`）、工程清单整体替换、
    委托写确认 fail-closed、`runtime_core` 委托票据 auth 字段与运行期能力注册；
  - `agent/test/delegation_test.dart` + 控制面委托命令测试通过。
- **P2 主终端**：
  - `DelegatedExecutorSupervisor`：worker 校验/SHA、票据申请/吊销、子进程 stdin
    引导、控制面就绪探测、host/confirm 中继、任务快照、退出清理；
  - `RemoteBotAgent` 进入分身模式先 `updateRoles(['chat'])` 释放 executor，再启动
    委托 worker；失败恢复 `agent+chat` 与进程内执行；
  - 宿主/执行能力分类表与测试；分身控制台展示委托状态、worker 版本，并在就绪后
    改读 daemon 任务快照；
  - `chat_core` 新增运行期 `updateRoles`。

P3 已落地：

- `scripts/worker_release.json` 钉 worker commit / 协议版本 / Windows 三件套；
- `scripts/package_worker_windows.ps1`：把 worker 产物复制到主终端发布目录的
  `worker/windows/`，写 `manifest.json`（commit / version / protocol / SHA256），
  支持 `-Build`、`-AllowDirty` 与 `-Verify`；发布前可只跑校验；
- `scripts/build_windows.ps1`：一键 `flutter build windows --release` + worker 构建
  （可选复用）+ 打包校验；发布目录直接可运行；
- release 在 Windows 默认启用委托执行（`DOBUILDER_DELEGATED_EXECUTION`
  编译期默认为 true）；debug 需显式环境变量 `DOBUILDER_DELEGATED_EXECUTION=1`；
  worker 缺失/哈希不匹配时监督器降级回退进程内执行；
- 委托票据自动续期：到期前 5 分钟（短票据留一半余量）重新申请并下发
  `delegation.update`，失败 1 分钟后重试。

还剩（P4 / 后续）：

- 删除分身模式下的进程内执行分支与旧冲突暂停逻辑，合并重复任务源；
- 同机独立 daemon 拒绝后的控制台引导与能力手册文档同步；
- macOS / Linux 能力对等后再评估是否切换委托模式。

> P4 暂缓删除回退分支：先走下面 §10 的真实端到端验收，至少跑通一轮发布包
> （服务端 + `worker/windows` + Windows 分身模式）后再删除。

## 10. Windows 端到端验收清单（P4 前置）

准备：

- 服务端已执行 `0032_terminal_delegations.sql`；
- `scripts/worker_release.json` 的 commit 与实际 worker 提交一致；
- `powershell -File scripts/build_windows.ps1` 成功，发布目录存在
  `worker/windows/{dobuilder-agent.exe,dobuilder-runtime.exe,libdobuilder_qjs.dll,manifest.json}`。

逐项验收：

1. **身份/配额**：主终端进入分身模式后，终端页仍只有原主终端实例；
   服务端只有一条 `role=agent` 连接，`terminalId` 为主终端、`bot_id` 不变。
   控制台显示「委托执行：就绪」与 worker 版本。
2. **角色交接**：进入瞬间本地先变纯 `chat`（不再有 `role=agent`），daemon 随后
   认证成功；退出分身模式后主终端恢复合并连接，daemon 退出且无残留
   `delegated-worker/worker.port|sock`/令牌文件。
3. **执行落点**：派发一个 `runtime.run` / `runtime.shell`，任务出现在
   `<数据目录>/delegated-worker/runtime/workspaces/<runId>/`；
   写前快照、jail、回滚可用；控制台任务卡来自 daemon 快照。
4. **宿主中继**：派发 `diary.*` / `reminder.create` / `system.power`（按授权），
   在主终端本机执行成功；主终端控制面断开时返回 `host_unavailable`，
   不出现云端自查询或静默降级。
5. **写确认**：派发一个写动作，主终端弹出既有确认卡；拒绝或超时任务失败，
   不因同机自动放行。
6. **崩溃/孤儿**：直接杀 daemon，主终端显示降级/重试但可用；杀主终端，
   daemon 因 stdin EOF 退出，重启后无重复 executor/端口占用。
7. **票据续期**：把服务端 TTL 临时调短（或改测试时钟），确认到期前
   `delegation.update` 换票重连成功；吊销后旧票据不能再认证。
8. **版本/回退**：删除或篡改 worker 文件 → 拒绝启动并显示可诊断错误码，
   进程内执行回退可完成一次只读任务；恢复正确产物后重新进入分身模式恢复就绪。
