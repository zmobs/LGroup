# 分身运行时架构（四盒子与五条不变量）

本文只回答一个问题：**分身这套东西由哪几层组成、边界在哪、哪些约束不能破。**
实现细节看各模块文档；这里给的是评审时用来判断「这个改动越界了没有」的那一页。

## 一句话

> **cube 是说明书，daemon 和 sidecar 是照着说明书干活的两个人，UI 只是仪表盘。**
> 网络在 daemon，引擎在 sidecar，cube 谁都不在里面。

## 四个盒子

| 盒子 | 是什么 | 有实现吗 | 有网络吗 | 有 QuickJS 吗 |
| --- | --- | --- | --- | --- |
| **cube** | 能力契约库：`CapabilitySpec` / 注册表 / 可用性 / 文档渲染 / 会话 | ❌ 只有元数据 | ❌ | ❌ |
| **daemon** | `dobuilder-agent` 常驻进程 | ✅ `os.*` / `app.*` / `plugin.*` / `sandbox.*` 执行器 | ✅ 远端 ws + 本地控制面 | ❌ |
| **sidecar** | `dobuilder-runtime` 按需子进程 | ✅ `fs.*` / `exec.*` / `project.*` / `git.*` 执行器 | ❌ 只走 stdio | ✅ |
| **主终端** | Flutter 桌面应用 | ✅ `system.power`、数据类能力、UI 会话能力 | ✅ | ✅（插件脚本） |

分层：

```
契约层（跨端，不属于任何进程）
  capability_core(cube) · plugin_core · chat_core · task_core · agent_protocol

执行宿主（cube 的实现者们）
  daemon     os/app/plugin/sandbox 执行器 + 远端 ws + 本地控制面 + 数据/凭据
  sidecar    fs/exec/project/git 执行器 + QuickJS（无网络）
  primary    system.power / 数据能力 / UI 会话能力

产物
  dobuilder-agent        = daemon
  dobuilder-runtime      = sidecar（macOS 暂不提供）
  DoBuilder Agent.app    = UI（仅 macOS）
```

**cube 里没有「实现端」，只有「实现者」。** 执行器一律留在宿主，理由见
[capability-module-plan.md](./capability-module-plan.md) §2.1：`fs.*` / `exec.*` /
`project.*` / `git.*` 依赖路径 jail、工作区、快照等运行时上下文，不属于通用能力注册表。

## 五条不变量

这五条是这套架构的**原因**，不是结论。任何一条被推翻，盒子结构就该跟着改。

### 1. 只有一个进程持有远端身份

`role=agent` 的令牌只存在 daemon 里。控制面与心跳不在子进程。

- 证据：sidecar 入口 `dobuilder-agent-worker/agent/bin/runtime_exec.dart` 的全部 import
  里没有 `ws_client` / `http` / socket；它只读 `dart:io` 的 stdin/stdout。
- 推论：一台机器只能有一条 `role=agent`，否则会抢任务、重复执行
  （`packages/app_kit/lib/services/agent/agent_runtime.dart:251`）。

### 2. 不可信脚本不在持身份进程内执行

sidecar 崩了，daemon 只收到非零退出码，回一条失败结果，连接与心跳无损。

- QuickJS 是 C：死循环能被 interrupt handler 掐掉，但段错误、堆爆、原生栈溢出掐不掉。
- 所以 daemon 不 import QuickJS FFI（`doc/satellite-runtime-engine-plan.md:102-103`）。
- 副作用：`pair` / `status` 这类命令不需要加载原生库，产物可拆分部署。

### 3. cube 只放契约与元数据，不放执行器

`capability_core` 是纯 Dart 包，必须能被 Flutter 与无头 daemon 同时 import。

- 门禁：`packages/capability_core/test/no_flutter_import_test.dart`。
- 「具体系统能力」在 cube 里只是 descriptor（参数、可用性、暴露面），没有一行执行代码。
- 宿主自报实现级别：daemon 目前只实现 `system.clipboard.*` / `system.input`，
  主终端只实现 `system.power` / 数据类能力（`packages/capability_core/lib/src/shared_capability_specs.dart:10-17`）。

### 4. UI / CLI / remote 收敛到同一套能力注册表

三个入口不能各写一份动作表，否则「UI 有、CLI 没有」或「声明了却执行不了」。

- 契约：`AgentCapability` 的「声明 + 执行器」一起注册，spec 与执行入口同源
  （`dobuilder-agent-worker/agent/lib/src/capabilities.dart:36-40`）。
- 跨端对齐：`kSharedCapabilitySpecs` 是聊天能力 spec 的唯一真源，两端各实现执行器，
  parity 由测试守（`shared_capability_specs.dart:58-62`）。

### 5. 跨进程边界只有两种

- **远端**：`role=agent` 的 WebSocket；
- **本地**：控制面 `worker.sock`（Windows 为回环 TCP + `worker.port`）。

sidecar 与 daemon 之间只有一种：**stdio 上的一行 JSON 请求 / 一行 JSON 结果**
（`dobuilder-agent-worker/agent/lib/src/runtime/runtime_client.dart:79-100`）。
不要新增第三种通道。

## 数据能力跨端中继

分身**不持有**日记、资料库、曲库。`diary.*` / `music.*` / `library.*` 是查询中继：

- worker 侧只是发 `<domain>.query` 帧，用 `queryId` 关联结果帧；
- 授权由主终端执行器按发起方 `terminalId` 单点判定；
- 查询参数不携带任何长期凭据；
- 日记三条标 `sensitive`，替身接管期间不派发。

证据：`dobuilder-agent-worker/agent/lib/src/data_query.dart:43-44`、`:210`；
`dobuilder-agent-worker/agent/lib/src/diary_query.dart:55`。

所以「两套系统」是错觉：**契约整合、执行不整合**——数据永远在它所属的那台机器上执行。

## 为什么不用单进程（daemon + QuickJS 合一）

这个方案更简单，但代价是硬的：

| 维度 | 合并后 | 现在 |
| --- | --- | --- |
| 脚本崩溃 | 带走心跳、连接、其他任务 | 只丢一次执行 |
| 内存/超时 | 只能靠 JS 层自律 | 子进程可被 OS 硬杀 |
| 身份 | 执行不可信代码的进程持有令牌 | 分离 |
| 平台 | 主终端只有 Windows / 鸿蒙 | Linux 服务器可跑 daemon |
| 发版 | 执行逻辑与 UI 同版 | 各自独立产物与回滚 |

如果脚本信任度提高到「只跑自己审过的脚本」，合并是合理的简化；当前定位是
「主终端 LLM 现场编写、可审批执行」（`doc/satellite-runtime-engine-plan.md:19`），
两个前提都不成立，所以保留隔离。

## 词汇表（避免「runtime」一词三义）

| 词 | 含义 | 不要混用成 |
| --- | --- | --- |
| **cube** | 能力契约库（`packages/capability_core`） | 「引擎」 |
| **daemon** | `dobuilder-agent` 常驻进程 | 「runtime」 |
| **sidecar** | `dobuilder-runtime` 子进程 | 「daemon」 |
| **engine** | sidecar 里的 `RuntimeEngine`（QuickJS） | 整个方案 |
| **分身模式** | 桌面主终端借用执行内核、临时作为设备执行的状态 | 独立产物 |
| **worker** | 仓库 / 产物集合（daemon + sidecar + 可选 UI） | 单个进程 |

## 两条产物共用一份执行内核

桌面主终端的分身模式（服务端下发 `primary.state`）由
`SatelliteModeConsole` 接管界面。**执行已收敛到 worker**：主终端先把合并连接降为
纯 `chat` 释放 executor，再拉起随主终端发布的内置 worker（`serve --delegated`），
由 daemon/sidecar 以同一 `terminalId`、短期委托票据接管唯一 `role=agent` 连接。

```
主终端 = UI / 数据能力宿主 / 写确认 UI / chat 连接 / DelegatedExecutorSupervisor
worker = runtime_core + 本机 host_api 执行器 + sidecar + 控制面
```

主终端独有的数据能力（`diary.*` / `music.*` / `reminder.*` / `system.power` 等）
经控制面 `host.register` / `host.invoke` / `confirm.request` 中继给 daemon；执行类
能力（`runtime.*` / `project.*` / `app.*` / `plugin.invoke` / `os.*`）由 worker
自己注册和执行。两边不得声明同一个能力 id。

边界不变：worker 仍是服务进程，主终端仍是 GUI 进程；只是代码共用，不合并进程。
`runtime_core` 同样不得持有用户数据，也不得引入 Flutter。

### 回退与诊断（迁移期保留）

- release 默认启用委托执行；worker 缺失、manifest/哈希/协议不匹配、控制面未就绪
  时，监督器进入 `degraded`，控制台展示错误码，并按开关回退**进程内执行**。
- 进程内 `RemoteBotAgent` 执行只作为回退与主终端非分身模式的本机助手保留，不再是
  分身模式的目标路径；日志会带「回退」上下文，排查时不要把它当默认实现。
- 同机独立 daemon 占用同一 `terminalId` 时仍明确拒绝，不静默顶掉；委托实例使用
  `<数据目录>/delegated-worker/` 独立目录与控制面。

### 落地：`packages/runtime_core`

| 模块 | 作用 | 注入点 |
| --- | --- | --- |
| `capabilities.dart` | `AgentCapability` / `AgentCapabilities`：声明 + 执行器 + 双重白名单 | `statusInfo`（构建标签）、`metricsReader`、注入的 `capabilities` |
| `protocol.dart` | 握手 / 任务 / 查询帧与地址规范化 | `RuntimeEndpointInfo`（version / artifact / platform / purpose） |
| `ws_client.dart` | `AgentWsClient`：心跳、重连、凭据轮换 | `RuntimeConnectionConfig` + `ChatLogger`（传输仍复用 `chat_core`） |
| `pairing_client.dart` | 配对码换凭据 | `userAgent` |
| `credential_crypto.dart` | AES-GCM 凭据 envelope | 无 |
| `task_feed.dart` / `bot_registry.dart` / `host_info.dart` / `metrics.dart` | 任务快照、机器人名册、本机信息、系统采样 | 无 |

- worker 改为依赖该包：`agent/lib/src/` 不再保留同名实现，`AgentConfig` 通过
  `toConnectionConfig()` 适配，`AgentChatLogger(logger)` 注入连接日志。
- 主终端非分身模式：`BotCapabilities.toRuntimeCapabilities()` 把本机动作表投影成
  `AgentCapability`，设备档案与结构化任务分发都走 `AgentCapabilities`
  （执行器、写确认、敏感能力规则仍在 `BotCapabilities` 里）。
- 分身模式任务工作台：`DelegatedExecutorSupervisor` 订阅 daemon 控制面
  `tasks` 快照与 `task` 事件，`SatelliteModeConsole` 在就绪后读这份任务源；
  进程内 `AgentTaskFeed` 只在回退/非分身模式使用。
- 委托协议：worker auth 帧带 `delegationId`，服务端按短期票据校验并标记
  `delegated=true`；数据查询被服务端拒绝 `delegated_local_only`，必须走
  `host.invoke` 本机中继。详见
  [primary-satellite-delegation-plan.md](./primary-satellite-delegation-plan.md)。
- 同机双执行：进入分身模式时 `AgentDaemonBridge.probe` + 状态里的 `terminalId`
  先比对；命中同一身份就拒绝委托并在控制台提示「不做第二份」。
- 帧语义在 `chat_core` 的 `ChatSession` 里已经共用（`sendBotResponse` /
  `sendBotTaskStatus` / `RemoteBotTask.tryParse`），`runtime_core` 只负责
  worker 侧独立连接的握手与鉴权帧，不重复实现一套 socket。

门禁：`packages/runtime_core` 走纯 Dart 门禁（format + analyze + test +
`no_flutter_import_test`），另有 `protocol_frame_parity_test` 逐字段断言帧形状，
保证「只搬实现、不改协议」。

## 相关文档

- 运行时引擎设计：[satellite-runtime-engine-plan.md](./satellite-runtime-engine-plan.md)
- 能力模块（cube）：[capability-module-plan.md](./capability-module-plan.md)
- 宿主 API 与沙箱：[agent-host-api.md](./agent-host-api.md)
- CLI 优先收敛：[satellite-cli-first-consolidation.md](./satellite-cli-first-consolidation.md)
- 部署与自检：[agent-deploy.md](./agent-deploy.md)
