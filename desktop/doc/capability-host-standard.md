# 能力宿主标准与 app.invoke 下沉方案

> 状态：设计稿（待实施）｜2026-12-14
> 关联：[agent-host-api.md](./agent-host-api.md)｜[capability-module-plan.md](./capability-module-plan.md)｜[complex-task.md](./complex-task.md)｜[terminal-management.md](./terminal-management.md)

## 1. 结论先行

**终端的一切原始能力由无头 Agent（daemon）提供；Flutter（主力端 / 分身 UI）只做界面与控制面客户端，不再实现第二套能力。**

`app.invoke` 是调用本机已登记的外部 CLI（WorkBuddy / OpenCode / TRAE CLI 等），不是 DoBuilder 内置页面。它必须和无头 Agent 的其他能力一样，注册在 daemon 里，并从账号级配置获得白名单。

已确定的两个口径：

- **迁移方式：分层迁移。** 分身 UI 立即收敛为纯控制面；主力端暂时保留进程内执行，但必须复用同一份纯 Dart 执行器，后续再切本地 daemon。
- **配置粒度：只同步启用清单。** 账号级 `user_apps` 只表达允许哪些应用；工作目录、`skipPermissions`、`resumeSession` 等运行选项留在设备本地，由 daemon 自己维护。

## 2. 为什么现在的状态是缺陷

| 现象 | 根因 |
| --- | --- |
| 终端显示 Mac mini 在线，但复杂任务提示没有可用终端 | 无头 Agent 没有 `app.invoke`；在线只代表 presence |
| 同一台设备换一个宿主就多出/少掉能力 | 能力实现分散在 Flutter `BotCapabilities` 与 daemon `AgentCapabilities` 两套 |
| 应用页配置了应用，分身看不到 | 主终端没有上传 `user_apps`；客户端 `CloudInventory` 丢掉了 `apps`；daemon 不拉清单 |
| 复杂任务无法绑定 daemon 上的工程 | daemon 不上报 `projects`，账号目录没有它的 presence |
| 复杂任务派发带了 `projectId/sessionId`，daemon 却不用 | `AgentTask` 解析时丢掉这些字段，执行上下文没有传进能力 |

这不是单点 bug，而是“能力宿主”没有定标准。修复必须先把契约立住，再补能力。

## 3. 标准

### 3.1 唯一执行面

- 一台终端最多一条 `role=agent` 连接，只允许 daemon 持有。
- 分身 UI 通过本机控制面（Unix socket / Windows named pipe）读取状态、调用能力；不得直接 `Process.start`、不得直接读写 daemon 的私有配置。
- 主力端在过渡期可以进程内执行，但执行器必须来自共享纯 Dart 包，不允许在 Flutter 里维护第二份参数校验/argv 渲染/进程执行。

### 3.2 配置分两层

| 层 | 存放 | 语义 |
| --- | --- | --- |
| 账号层 | 服务端 `user_apps` / `user_projects` / `user_plugins` | 允许用哪些应用与工程，是授权真源 |
| 设备层 | daemon 数据目录的 `apps/`、安装探测、平台支持、本机策略、运行选项 | 这台机器实际能做什么 |

**有效能力 = 账号授权 ∩ 本机已安装 ∩ 平台支持 ∩ 本机策略。**

三者不能互相替代：

- 配置了但没安装：调用返回 `notInstalled`，不是“没授权”。
- 安装了但未配置：不进入账号白名单，不允许远程调用。
- 账号没配置但本机想临时用：只能通过本机 CLI `--confirmed` 走本地调用，不进入远程能力面。

### 3.3 能力目录单一真源

- 描述符与参数 Schema 只写在 `packages/capability_core`（或由 `packages/app_core` 生成后投影）。
- daemon 负责执行器；Flutter 只消费描述符做表单/展示。
- 对外唯一入口是 CLI：
  - `dobuilder-agent cap list --json`
  - `dobuilder-agent cap describe <id> --json`
  - `dobuilder-agent cap invoke <id> --args '<json>' [--confirmed]`
  - `dobuilder-agent cap docs --format ...`
- UI 通过控制面复用同一份目录：`ctl capabilities` / `ctl capabilityCatalog` / 新增 `ctl apps.list`。

### 3.4 app.invoke 语义

- 调用对象：`packages/app_core/lib/src/catalog.dart` 里登记、且声明了 `invokes` 的外部应用。
- 动作白名单：`spec.id` 必须属于所选 `app`，参数只接受 Schema 声明的键。
- 可执行文件：由 `AppCatalog.resolveExecutable` 决定，模型/任务不能传路径或任意命令。
- 复杂任务动作必须带 `instruction`，应用必须标记 `supportsComplexTask`。
- 远程调用白名单：账号启用 ∩ 本机安装 ∩ 平台支持。

### 3.5 任务上下文

服务端 `bot_task` 已经带 `topicId / projectId / sessionId / approval`。daemon 必须：

- 解析并保留这些字段；
- 用账号清单把 `projectId` 映射到远程地址，再匹配本机工程注册表得到绝对目录；
- 把 `sessionId` 作为 `--resume` 传给 `app.invoke`；
- `topicId` 非空时 `sessionScoped=true`，不写本机按应用的全局会话。

### 3.6 审批

- daemon 不做第二套聊天确认 UI；远程任务按服务端 `approval` 放行（`trusted` / `user` / `llm`）。
- CLI 本地调用写能力必须 `--confirmed`。
- 复杂任务由主终端创建、动作固定，按现有 `approval=trusted` 执行；这是 daemon 化后的明确取舍，需在文档与界面提示中写清。

## 4. 分阶段实施

### Phase 0：共享执行器（不改行为）

**目标**：把 `app.invoke` 的纯执行逻辑从 Flutter 移到 `packages/app_core`，主力端与 daemon 共用。

新增 `packages/app_core/lib/src/app_invoker.dart`：

- `AppInvoker`：spec 归属校验、参数默认值、Schema 校验、可执行文件解析、argv 渲染、工作目录、会话续接、进程执行、输出裁剪、stderr 脱敏、session id 提取。
- 注入点：
  - `Future<ProcessResult> Function(...)` 进程执行；
  - `Future<String?> Function(ManagedApp, {String? configuredPath})` 可执行文件定位；
  - `Future<AppRuntimeOptions> Function(String appId)` 运行选项读取；
  - `Future<void> Function(String appId, AppRuntimeOptions)` 运行选项保存。
- `AppInvocationService` 改为薄包装：从 `AppManagerService` 注入 `load/saveRuntimeOptions` 与 resolver，其余逻辑全部委托。

**验证**：

- `app_core` 单测覆盖：未安装、平台不支持、参数校验、argv、超时、退出码、stderr 脱敏、`--resume`、项目目录不存在。
- 根包现有 `app_invocation_service` 测试保持通过（行为不变）。

### Phase 1：账号应用清单链路

**目标**：主终端上传“配置即启用”的应用清单；daemon 能拉到并缓存；CLI 可查询。

1. `lib/services/chat/inventory_service.dart`
   - `CloudInventory` 增加 `apps`（id / enabled / updatedAt）与 `plugins`；
   - 缓存 JSON 一并保存，保持旧缓存兼容。
2. 新增 `lib/services/apps/app_config_sync_service.dart`
   - 监听 `AppManagerService.saveInstaller/saveRuntimeOptions`（只处理 `app.invokes.isNotEmpty` 的应用）；
   - 使用 `ChatCredentialsStore` 的终端凭据 `PUT /api/me/apps/{id}`，body `{enabled: true, config: {}}`；
   - 清除安装包/运行选项时 `PUT {enabled: false}`；
   - 失败只记日志，不阻塞应用页。
3. 新增 `agent/lib/src/account_inventory.dart`
   - `AccountInventoryClient.fetch()` 用终端凭据 `GET /api/me/inventory`；
   - 缓存 `<agent 数据目录>/account/inventory.json`；
   - 提供 `rev`、`enabledAppIds`、`projectId → remoteUrl`。
4. daemon 启动时拉取；每 5 分钟或 `rev` 变化时刷新；`cap list` / `apps list` 可 `--refresh`。
5. 新增 CLI：`dobuilder-agent apps list [--json] [--refresh]`
   - 每项输出：`id / name / enabled / installed / unsupported / actions / reason`。
6. 控制面新增 `apps.list`，供分身 UI 使用。

**离线兜底**：没有缓存且拉取失败时，按旧行为开放全部目录应用并打 `WARN`；一旦拿到账号清单，立即按白名单收口。

### Phase 2：daemon 实现 app.invoke

1. `agent/lib/src/protocol.dart`
   - `AgentTask` 增加 `topicId / projectId / appId / sessionId / approval / context`。
2. `agent/lib/src/capabilities.dart`
   - `AgentCapability.spec` 支持可选 `actions`（子动作清单）；
   - `execute` 增加 `AgentCapabilityContext`（topicId/projectId/sessionId/approval），由 `HeadlessRuntime` 传入。
3. `agent/lib/src/runtime.dart`
   - `handle` 把任务上下文传进能力执行；
   - `projectId` 解析失败时回明确失败原因（“执行端没有这个工程”）。
4. `agent/lib/src/runtime/project_registry.dart`
   - `ProjectEntry` 增加 `remoteUrl`；`project add` 时用 Git 读取远程地址；
   - 提供 `findByRemoteUrl`。
5. `agent/lib/src/ws_client.dart` + `protocol.dart`
   - auth 帧增加 `projects`（名称 + 远程地址，不含路径）；
   - 提供 `refreshRegistration()`：账号清单变化后重连并重新上报能力。
6. `agent/lib/src/app_capability.dart`
   - `appCapabilities({whitelist, invoker, projectResolver})`；
   - 注册 `app.invoke`：参数 `{app, action, args}`，`actions` 由 `AppInvoker` 可执行集合生成；
   - 执行时校验白名单、解析项目目录、传 `sessionId`、返回 `{ok, reason, stdout, sessionId}`。
7. `agent/lib/src/capability/app_plugin_descriptors.dart`
   - 增加 `app.invoke` 描述符（文档用完整目录；`cap list` 用有效白名单）；
   - 重新生成 `doc/capabilities.generated.md` / `doc/capabilities.prompt.md`。
8. daemon 启动时把 `appCapabilities()` 注入 `buildCliCapabilities`；账号清单变化时重连刷新注册。

**验证**：

- daemon `cap list --json` 出现 `app.invoke`；
- `cap invoke app.invoke --args '{"app":"workbuddy","action":"workbuddy.run","args":{"instruction":"..."}}' --confirmed` 可执行并返回 `sessionId`；
- 未启用/未安装应用被拒绝，原因是确定的（`disabled` / `notInstalled`）；
- 复杂任务派发到 daemon 后能带 `projectId/sessionId` 执行。

### Phase 3：分身 UI 收敛为纯显示

1. `lib/services/agent/agent_runtime.dart`
   - 删除无 daemon 时自建 `RemoteBotAgent` 的路径（`embeddedExecutionEnabled` 默认关闭并最终移除）；
   - 没有 daemon 时状态明确为“未检测到本机执行代理”，不宣称任何能力；
   - 保留配对、凭据、聊天展示等 UI 职责。
2. `lib/screens/agent/agent_catalog_views.dart`
   - `AgentAppsView` 改为读 `runtime.capabilities()` / `apps.list`，展示 daemon 的有效应用与动作；
   - 不再直接 `AppManagerService.detect`。
3. 检查分身侧其他直接读本机数据的页面（工程、提醒、任务），能经控制面读的一律改控制面；暂时不能的列入后续清单。

**验证**：

- 有 daemon / 无 daemon 两种状态在 UI 上可区分；
- 分身 UI 不再创建 `role=agent` 连接；
- 应用页显示的是 daemon 上报的有效集合，而不是本地目录猜测。

### Phase 4：主力端过渡收敛与文档

1. 主力端 `AppInvocationService` 已复用 `AppInvoker`；`BotCapabilities` 的
   `app.invoke` 子动作暂时仍来自完整目录（主力端是配置来源，不构成远程越权），
   「按本机配置过滤子动作」留作后续与本地 daemon 化一起做。
2. 文档：
   - 新增本文件并链接到 `doc/architecture.md`；
   - 更新 `doc/agent-host-api.md`、`doc/complex-task.md`、`doc/terminal-management.md` 的执行宿主与白名单说明；
   - 记录“主力端后续切本地 daemon”的后续项，不纳入本次实现。
3. 门禁：
   - `cd packages/app_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test`
   - `cd agent && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test`
   - 根包 `dart format --output=none --set-exit-if-changed lib test && flutter analyze && flutter test`
   - `cd server && npm run typecheck`
   - `dart run tool/check_architecture.dart`
   - `cd agent && dart run bin/dobuilder_agent.dart cap docs --check`

## 5. 关键文件

| 文件 | 改动 |
| --- | --- |
| `packages/app_core/lib/src/app_invoker.dart` | 新增：纯 Dart 受控调用执行器 |
| `packages/app_core/lib/app_core.dart` | 导出 `AppInvoker` |
| `lib/services/apps/app_invocation_service.dart` | 改为委托 `AppInvoker` |
| `lib/services/apps/app_config_sync_service.dart` | 新增：配置变更上传 `user_apps` |
| `lib/services/chat/inventory_service.dart` | 解析并缓存 `apps` / `plugins` |
| `lib/services/agent/agent_runtime.dart` | 删除内嵌执行兜底 |
| `lib/screens/agent/agent_catalog_views.dart` | 应用视图改读 daemon |
| `agent/lib/src/account_inventory.dart` | 新增：账号清单拉取与缓存 |
| `agent/lib/src/app_capability.dart` | 注册 `app.invoke` |
| `agent/lib/src/capabilities.dart` | 子动作 + 执行上下文 |
| `agent/lib/src/runtime.dart` | 任务上下文透传 |
| `agent/lib/src/protocol.dart` / `ws_client.dart` | 任务字段、projects 上报、刷新注册 |
| `agent/lib/src/runtime/project_registry.dart` | 记录并匹配远程地址 |
| `agent/lib/src/cli.dart` | `apps list` |
| `agent/lib/src/control_server.dart` | `apps.list` |
| `agent/lib/src/capability/app_plugin_descriptors.dart` | `app.invoke` 描述符 |
| `server/src/inventory.ts` | 视需要补 app id 校验；现有接口不改语义 |
| `doc/capabilities.generated.md` / `doc/capabilities.prompt.md` | 重新生成 |

## 6. 风险与取舍

1. **审批语义变化**：daemon 不再有 Flutter 的 10 分钟本地免确认窗口；复杂任务按服务端 `approval=trusted` 放行。必须在文档和界面提示中写清。
2. **离线可用性**：账号清单拉不到时只能使用缓存；首次启动且无缓存时回退全量目录并告警，属于兼容窗口。
3. **白名单即时性**：能力变化需要重连重新上报，会有几秒窗口；不要用运行期动态改 spec 代替重连，否则服务端名册会漂移。
4. **macOS 目录差异**：UI 与 daemon 的数据目录不同；运行选项归 daemon 后，旧的 UI `apps/config.json` 需要一次性迁移或重新配置。
5. **主力端双宿主**：过渡期仍有两套宿主，但只有一份执行器；后续切本地 daemon 是独立项目，不能借这次改动偷偷扩大范围。
6. **复杂任务候选**：服务端/客户端仍读 daemon 上报的 `capabilitySpecs`；若 daemon 自己过滤白名单，必须保证 `actions` 与有效集合同步，避免“界面能选、执行被拒”。

## 7. 回滚

- 不涉及数据库 schema 变更；服务端接口保持兼容。
- 增加 daemon 能力回滚开关（例如 `apps.remoteInvoke=false`）：关闭后不注册 `app.invoke`，行为回到当前版本。
- 客户端缓存文件可删除；账号清单拉取失败自动回退。
- 已提交的终端复杂任务列表与可执行性标签不依赖本方案，可单独保留。

## 8. 实施进度

- Phase 0 已完成：`AppInvoker` 下沉到 `packages/app_core`，Flutter 改为薄包装（`fc1d98d`）。
- Phase 1 已完成：`CloudInventory` 解析 `apps/plugins`、主终端配置即上传、daemon 拉取缓存、`apps list --json`（`6ca2115`）。
- Phase 2 已完成：daemon 注册 `app.invoke`，解析 `topicId/projectId/sessionId`，上报 projects，能力文档重新生成（`3adaa63`）。
- Phase 3 已完成：分身 UI 默认不再内嵌执行，应用页只读 daemon 能力（`3a94f1e`）。
- 待办：真实设备联调（主终端配置 → Mac mini daemon `apps list` → 复杂任务跑通）；主力端后续切本地 daemon 仍为独立项目。
