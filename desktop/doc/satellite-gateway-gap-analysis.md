# 分身对标 OpenClaw Gateway：差距与取舍记录

日期：2026-12-19
对象：`dobuilder-agent-worker`（独立仓）+ 主仓 `room.ts` / `app_kit` 编排层
基线：OpenClaw v2026.12.x 文档（gateway protocol / operator scopes / node pairing / security）

## 0. 一句话结论

当前分身对标 OpenClaw 时，缺的不是功能数量，而是**定位**：分身实现的是 OpenClaw 的
`node`（无头执行端），而不是 `gateway`（持有大脑的中心进程）。真正与 gateway 对位的能力
被拆到了两处：LLM 推理 / prompt 装配 / 审批在 Flutter 主终端（`chat_bot_runner.dart`
的 `_systemPrompt` / `_remoteSystemPrompt`），路由 / 鉴权 / 任务簿记在云端 `server/src/room.ts`。

**用户已确认：这个路线错位是设计如此，不列为待补差距。** 分身保持「node + 云端控制面 +
主终端大脑」的组合形态，不追求改造成全功能 gateway。

## 1. 现状盘点（已具备，属优势项）

| 能力 | 落地位置 | 说明 |
|---|---|---|
| 能力契约 | `capability_core` 的 `CapabilitySpec` | JSON Schema + risk/write/approval/exposures/permissions；md/llm/mcp/prompt 多形态渲染 |
| 远程暴露面二次校验 | `agent/lib/src/runtime.dart` | 派发前对 remote exposure fail-closed 复核 |
| 安全隔离 | worker 四盒子（cube/daemon/sidecar/primary） | QuickJS 独立 sidecar、无网络、路径 jail、git guard、改动快照可回滚 |
| 凭据保护 | worker 凭据层 | DPAPI/keychain + AES + 轮换 |
| 写操作审批 | 主终端 + 服务端 `settleAgentStep` | 人工 / LLM 复核 / 完全信任三档 + 执行端二次确认；confirm 模式每步人工确认 |
| 预演分级 | preflight | L0–L3 分级 |
| 通信健壮性 | `runtime_core` ws_client / control_server | 心跳 + pong 半死判定 + 退避重连 + 终态重放；本机 JSON-Lines 控制面 + token 定长比较 |
| 上下文装配雏形 | `agent_doc.dart` | 挂载时生成 `AGENTS.md` / `SKILL.md` 给外部 agent 看（当前仅保险箱目录） |

五条不变量见主仓 `doc/satellite-runtime-architecture.md`。

## 2. 差距清单（用户已逐项认可）

### P1 — 补齐可显著接近 gateway

| # | 维度 | 现状 | OpenClaw 对标 | 决定 |
|---|---|---|---|---|
| 4 | 多 Agent | `AgentBotRegistry` = 名额 + 能力白名单，`@分身` 由主终端 LLM 解析派发 | 子 Agent 派生 / 委派 / 隔离工作区 / `sessions_spawn` | 待补，但需明确「名额」与「真子 Agent」边界 |
| 5 | 渠道层与 bindings | 只有 DoBuilder 自有聊天室（room=lobby）| 多 IM 渠道 + 按渠道/账号/对端的 bindings 路由 | 待评估：自定义 IM 接入是否在本产品范围 |
| 6 | 统一调度 | 提醒 timer + 账号同步 + 条件规则，碎片化 | 统一 scheduler + cron + hooks + heartbeat | 待补，先做统一 scheduler 抽象 |
| 7 | Skills 体系 | 能力 ≈ tool；保险箱挂载有 SKILL.md | SKILL.md 指令包 + 技能目录 + 按需加载 / 热更新 | 部分已有，待体系化（见 §3 落地） |

### P2 — 协议与运维 hardening

| # | 维度 | 现状 | 对标 |
|---|---|---|---|
| 8 | 控制面协议 | JSON-Lines，无 schema 校验 / 代码生成 / 幂等键；事件无 seq / stateVersion | TypeBox 生成 schema + 幂等键 + 每客户端 seq（fail-closed） |
| 9 | 配对安全 | 6 位一次性码 | `connect.challenge` nonce 签名 + 设备身份（密钥对指纹）+ 元数据 pinning + token 轮换/撤销 |
| 10 | 权限作用域 | 能力级 risk/write/approval 三档；无 operator 分层、无能力声明审批握手 | 见 §4 |
| 11 | 插件生命周期 | 只能预装 | 运行时 install / reload / allow 白名单 |
| 12 | 自检命令 | 无 | `security audit` / `doctor --fix` / policy 展示 |
| 13 | 推理与展示面 | 无 HTTP 推理接口；无 Canvas / A2UI | HTTP `/api` 推理面 + Canvas 托管 |
| 14 | 远程访问模型 | 出站连云端，天然不暴露端口（**优势**）| loopback + Tailscale / 隧道 | 不照搬，保留出站模型 |

**P2 实施结论（2026-12-20）**：

- **#8 部分完成**：控制面协议升到 v3，新增事件单调 `seq` / 响应 `stateVersion`，客户端
  `detectSequenceGap` 检测订阅丢帧；写命令支持 `idempotencyKey`（服务端 128 条 / 10 分钟
  LRU 缓存，只缓存成功响应，回放带 `replayed:true`）。全部向后兼容：旧客户端忽略新字段，
  不带 key 的请求行为不变。改动在主仓 `packages/agent_protocol` + worker 仓 `control_server.dart`。
  **仍未做**：schema 校验/代码生成（TypeBox 那套）——本机回环面收益有限，暂缓。
- **#9 明确不做**：`connect.challenge` nonce 签名 + 设备身份 pinning。控制面是本机回环通道
  （Unix socket 0600 / Windows 回环 TCP + 令牌文件 + 定长比较），能连上已是本机同用户；
  OpenClaw 的 nonce/pinning 防的是**跨网 MITM 与重放**，威胁模型不匹配，照搬即安全剧场。
  6 位码配对本身在本产品里一次性且短时效，暂无替代需求。

## 3. 上下文与记忆：补在主终端（大脑侧），分身保持无状态

**结论：分身不持有记忆。** 记忆与上下文装配属于 gateway（大脑）职责，本产品的大脑在主终端，
所以补在主终端侧；分身继续做无状态执行端。

理由：

1. 只有主终端跑 LLM、装配 system prompt（`chat_bot_runner.dart:1030/1070`），记忆必须就近注入；
2. 项目不变量「只有一个进程持有远端身份」——主终端是身份与会话的权威；
3. 主终端已有装配抓手：`agent_doc.dart` 会生成 `AGENTS.md` / `SKILL.md`，扩展即可；
4. 服务端 `messages` 表（room.ts:6819）已是聊天真相源，重复在分身另建一套只会分叉。

建议分三层，职责互不重叠：

- **短期上下文**：当前群最近 N 条消息（`buildBotContext`，已实现）。保持。
- **长期记忆**：主终端本地新建「记忆层」，结构化事实（项目约定 / 用户偏好 / 历史决定）+
  摘要，每轮按 token 预算注入 `_systemPrompt`。写入口：用户显式「记住」+ 会话结束自动提炼；
  不落进 `messages` 表。
- **工作区上下文**：把 `agent_doc.dart` 的挂载说明生成机制从保险箱扩展到分身工作区，
  随任务附带 `AGENTS.md`（约定）+ `SKILL.md`（技能步骤），由主终端装配、分身只读消费。

落地顺序：先做「长期记忆」的最小闭环（本地文件/SQLite + 摘要注入 + 显式记忆入口），
再把 `agent_doc` 机制推广到分身任务；不建议动 worker 的状态模型。

**实施状态（2026-12-19）**：最小闭环 + 会话结束自动提炼均已实现，全部在主终端：
- `data/agent_memory_store.dart`：本地记忆存储（配置根目录、原子写、去重、上限、损坏降级）；
- `services/chat/agent_memory.dart`：按 scope + token 预算编译注入 `_systemPrompt`；
- `services/chat/agent_memory_distiller.dart`：会话结束自动提炼（信号词预筛 + 无工具 LLM
  调用 + JSON 容错解析 + `source=auto` 去重写入），异步不阻塞回执；
- `chat_bot_runner.dart` / `chat_page.dart`：可选挂载，本地助手专属，分身/远程路径默认关闭。

**多 Agent 边界决定（2026-12-20）**：用户确认「路线问题是设计如此」——worker = node、大脑在主终端是刻意取舍，
不做动态派生子 Agent（P1-4 的 `sessions_spawn` 那套）。「每个分身一个独立 agent」的实质是：主终端侧每个 bot
名额有独立的 `systemPrompt`/`capabilities`/`approvalMode` + 独立记忆分区，分身始终无状态。
在「分身无 LLM + 一次性任务模型」前提下，选择 **A 被动记忆**（每轮编译摘要注入 + 任务成功后提炼），
不做 B 主动会话（逐字历史 + 连续多轮）——B 需要把一次性任务系统重构成会话系统，且用户要的是
「别重复交代背景」，摘要足够。

**实施状态（2026-12-20）**：远程派发路径已接上记忆：
- `AgentMemoryStore.shared()`：按规范化路径缓存单一实例，聊天页与常驻远程代理共用，消除
  `load→modify→save` 写队列竞争（各自持实例会互相覆盖丢记忆）；
- `remote_bot_agent.dart`：主终端构造时注入共享 store，派发 runner 传 `memoryScope: bot.id`，
  每个分身名额有独立记忆；任务成功后按 `shouldDistill` 预筛异步提炼（`source=auto`）；
  分身端（`structuredOnly`）不装配，distiller 在 `stop()` 单独释放。
- 分身侧零改动，仍是无状态执行端。

**评估后不做（2026-12-20）**：把 `agent_doc` 的 AGENTS.md/SKILL.md 机制推广到分身工作区上下文。理由：AGENTS.md 的读者是有 LLM 的 agent，分身无 LLM 不读它；真正读它的是 `app.invoke` 调用的外部 coding agent（opencode/workbuddy/trae），它们会自动读取工程里已有的 AGENTS.md。往分身真实工程目录（持久目录，非保险箱临时挂载）生成文件，有覆盖用户已有文件、污染 git 工作区的风险，收益边缘。记忆闭环无实际缺口：需要上下文的 LLM 都在主终端，已由 `memoryCompiler` + `request.context` 覆盖。

## 4. 权限模型：借鉴「声明 + 批准 + 分层」，不是「启动即全开」

**用户设想「分身一旦启动就准备所有权限」——OpenClaw 恰好相反。** 其安全立场是
「访问控制先于智能」：身份优先、范围其次、模型最后；假设模型可被操纵，把爆炸半径压到最小。

OpenClaw 的实际机制：

- 节点在 **connect 时声明** `caps`（高级类别）/ `commands`（允许列表）/ `permissions`（细粒度开关），
  这些只是 **claims（声明）**，Gateway 在服务端强制 allowlist，**默认零权限**；
- 角色分层：`operator`（控制面，read/write/admin/pairing/approvals/questions）vs `node`（能力宿主）；
  方法 scope 只是第一道关卡，参数级还会再推导（如 `system.run` 需 pairing+admin）；
- 能力扩展要重新审批：`node.pair.requested` 生成 pending 请求，**断线/重启不过期**，未批准前
  无有效命令；危险命令需 `gateway.nodes.commands.allow` 显式选择启用，`tools.exec.security=allowlist`；
- 设备 token 绑定 role + scopes，可 `rotate` / `revoke`；所有连接必须签 `connect.challenge` nonce。

映射到本产品的建议（分身 = node，主终端/云端 = gateway 控制面）：

| OpenClaw 机制 | 分身当前 | 建议 |
|---|---|---|
| 启动声明 caps/commands/permissions | 启动时装配 `CapabilityCatalog`（已有） | 把现有能力清单升级为**显式声明帧**，随 connect 上报 |
| 服务端强制 allowlist | remote exposure 二次校验（已有，fail-closed） | 增加**按名额/设备的 commands 白名单**快照，由控制面批准 |
| operator 分层 scope | 只有能力级三档审批 | 引入 `read/write/admin` 控制面分层，尤其保护 confirm / 配置写入 |
| 能力扩展重新审批 | 无 | 新增能力 -> pending 请求，人工批准后才生效；断线不过期 |
| token 轮换/撤销 + nonce 签名 | 6 位配对码，无 nonce | 补 challenge 签名 + 设备身份指纹 + token rotate/revoke |

关键取舍：**已有能力不要推倒**——`CapabilitySpec` 的 risk/write/approval + 远程二次校验 +
confirm 三档，比 OpenClaw 的执行端更细；缺的是把它们**从「声明」变成「经控制面批准的声明」**
这一层握手，以及控制面自身的 scope 分层。

## 5. 明确不做的项

- 不把 worker 改造成带 LLM 的 gateway（P0 定位，用户确认按设计保留）。
- 不照搬 Tailscale / 隧道远程访问（出站连接是优势）。
- 不在分身另建会话/记忆真相源（服务端 `messages` 表 + 主终端记忆层已是权威）。
