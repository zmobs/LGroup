# 分身任务（App Session）架构补齐方案

> 状态：**实施中**（2026-12-31）。
> 本文把「分身任务」当作主终端用户操作本机/远端智能应用的完整代理 UI 来设计：
> 任务 → `app.invoke` → 执行端 → 回传的主链路不变，在它之上补齐 **App 会话契约**
> （参数、附件、运行事件、提问/权限交互），并让 **Hub（主终端中心化）路径** 对齐。
> 相关：[satellite-dialog-design.md](./satellite-dialog-design.md)、
> [remote-app-session-design.md](./remote-app-session-design.md)、
> [primary-hub-design.md](./primary-hub-design.md)、
> [workbuddy-invoke-design.md](./workbuddy-invoke-design.md)。

## 1. 问题定性

当前链路把智能应用建模成「只接受 `instruction` 字符串、只返回一段 `reply` 的一次性调用」，
过程只有粗粒度 `phase`。缺的是协议与数据模型层面的 **App 会话契约**，不是几个 UI 控件：

| 维度 | 现状 | 目标 |
|---|---|---|
| 参数 | `AppInvokeSpec.parameters` 有 JSON Schema，服务端也校验 `topic.invokeArgs`；但 2026-12-27 后创建/编辑任务时 UI 明确清空 `invokeArgs`，不展示也不能改 | 能力镜像：CLI 可用选项全量进 Schema，由 Schema 驱动 UI；参数绑定在任务上，可回显、可编辑 |
| 文件 | 输入区上传只产生聊天室 `kind=file` 消息；`dispatchComplexMessage` 只取 `message.text`，文件不进任务 | 附件成为任务输入的一部分，执行端落到工作区并交给应用；应用产物回传 |
| 进度 | worker 把 stdout 行事件压成 `thinking/tool_call/working`，只原地刷新一张 `prog_<taskId>` 进度卡 | 结构化运行事件流（阶段、工具调用、阶段性文本、产物），持久化、重连可恢复、时间线展示 |
| 提问/权限 | 只有 LGroup 自己的写确认卡；应用运行中无法向用户提问，stdin 未使用 | 双向交互协议：交互卡（问题 / 权限请求）→ 回答回传执行端，进程继续或按回退策略续接 |
| Hub | Hub 模式只有主题/消息落库，`chat.message.send` 不派发，`invokeArgs` 无人消费 | P6：Hub 补 `remote_agent` 派发、任务事件投影、交互与附件，与 Room 共用同一份契约 |

## 2. 已拍板决策

1. **提问必须通过交互卡回答**：任务处于 `waiting_input` 时输入框不接收新任务，不能直接打字当回答；回答只走交互卡（`bot_task_input`，带 `interactionId`，幂等、先答者生效）。最终回复里的反问仍走普通续聊，并标出「待你回复」。
2. **权限请求也做成交互卡**：`kind = permission`，展示工具名、命令/目标路径/差异摘要，按钮为 允许 / 拒绝（可带「本轮总是允许」）。与 LGroup 自己的写确认卡（`ChatConfirmBody`）是两种卡，互不嵌套触发。
3. **CLI 支持的能力都通过 UI 开放给用户**：参数契约是「能力镜像」。此前 owner-only 的 `-y` / `--resume` / `--permission-mode` 等全部开放到任务级，带 `x-lgroup.risk` 与显式确认；边界不变——只能选已声明的结构化字段，argv 仍由模板拼装，执行端白名单校验保留，不接受任意路径/任意开关字符串。
4. **Hub 路径纳入本期**：作为 P6，把主终端中心化的 `remote_agent` 派发与投影补齐，与 Room 共用同一套契约。

## 3. 目标架构

### 3.1 参数契约（能力镜像 + Schema 驱动 UI）

- **唯一真源**：`core/app_core/lib/src/app_invoke_spec.dart` 的 `AppInvokeSpec.parameters`，经 `AppActionReport.parameters` → `ChatCapabilityAction.parameters` 原样上报给主终端与桌面端，不写死应用字段。
- **UI 元数据**：在参数 schema 里写命名空间扩展 `x-lgroup`，执行端/服务端校验时忽略未知键：
  - `group`：分组（模型 / 权限 / 工具 / 高级 …）
  - `widget`：`select` / `segmented` / `multiSelect` / `switch` / `text` / `number`（可省，按 schema 推断）
  - `advanced`：默认折叠
  - `risk`：`low` / `medium` / `high`
  - `requiresConfirm`：保存/派发前需显式确认
  - `riskyValues`：枚举里的高危取值（如 `bypass_permissions`、`auto`），选中即需确认
  - `optionLabels`：枚举值的中文标签映射
  - `order`：组内顺序
- **控件推断**：

| schema | 控件 |
|---|---|
| `string` + `enum` | 下拉 / 分段选择（非必填带「默认」空选项） |
| `boolean` | 开关 |
| `array` + `items.enum` | 多选 chips（如 WorkBuddy `allowedTools`） |
| `integer` | 数字输入（min/max） |
| `string` | 输入框（pattern / minLength / maxLength） |

- **布尔开关如何进 argv**：`AppInvokeSpec.flagArgvGroups`（`Map<String, List<String>>`）声明「该布尔参数为 true 时追加的字面量片段」，例如 `{'auto': ['--auto']}`；校验时要求 key 是 schema 里声明的 boolean 参数。
- **归属**：参数属于「这个任务怎么跑这个应用」，绑定在 `topic.invokeArgs`，与每条消息的 `instruction` 分离。修改普通参数不清 `appSessionId`；改目标/应用/工程/动作才清（服务端现有逻辑）。
- **三层校验**：桌面端表单 → 服务端 `validateComplexInvokeArgs` → 执行端 `AppInvoker.validate`，规则一致（类型、enum、长度、pattern、必填与默认值）。
- **入口**：
  - 新建/编辑任务表单：应用选择区下方「运行参数」区，与指挥台共用同一表单组件。
  - 任务指挥台：显示非默认参数 chips（如 `模型：anthropic/claude…`、`自动批准：开`），点击齿轮/「参数」打开面板就地修改（`topic_update` 带 `invokeArgs`）。
- **首批能力盘点**（P0 实测，以本机 CLI 实际 `--help` 为准）：
  - **OpenCode 1.19.5**（`opencode run --help`）：`-m/--model`、`--agent`、`--variant`、`--format json`（固定）、`--title`、`--auto`（危险：自动批准未显式拒绝的权限）、`--thinking`、`-f/--file`（附件，见 §3.2）、`-s/--session`（续接，固定由系统管理）。首批开放：`model`、`agent`、`variant`、`title`、`auto`（high risk + requiresConfirm）；`--thinking` 仅影响默认格式，暂不开放。
  - **Qoder CN**（`qoderclicn --help`，本机实测）：`-p/--print`、`-m/--model`、`--permission-mode <default|accept_edits|bypass_permissions|dont_ask|auto>`、`--allowed-tools`、`--attachment <file>`、`-r/--resume [id]`、`--agent <name>`、`--append-system-prompt <text>`、`--max-output-tokens <size>`、`--max-model-request-retries`、`--name`、`--output-format`、`-o`。**没有** `--reasoning-effort` / `--thinking` / `--thinking-budget`（不开放）。首批开放：`model`、`allowedTools`、`permissionMode`（默认 `dont_ask`，argv `--permission-mode {permissionMode}`，`bypass_permissions` / `auto` 为 high risk + requiresConfirm）、`agent`、`maxOutputTokens`（advanced）、`appendSystemPrompt`（advanced）；`--dangerously-skip-permissions`、`--mcp-config`、`--settings`、`--add-dir`、`--system-prompt`、`--agents`、`--tools` 保持代码写死不开放。
  - **WorkBuddy / codebuddy**：待真机 `--help` 与实测补全（当前 spec：`allowedTools`、`--permission-mode acceptEdits` 固定、`-y` owner 开关、`--resume`）。P1 先把 `-y` 以结构化布尔参数 `skipPermissions`（`flagArgvGroups: {'skipPermissions': ['-y']}`，high risk + requiresConfirm）开放给任务级 UI，owner 级 `runtime.skipPermissions` 仍保留且执行端对 `-y` 去重；其余 flag 不凭猜测写，实测结论回填到本节。

### 3.2 附件契约（文件链路）

- **输入**：输入区支持发送前暂存附件（chips）；发送时 `instruction + attachments[]` 一起派发。上传仍走现有 `/files`（R2）或 Hub 附件仓；`dispatchComplexMessage` 不再只取 `message.text`，还要读取该消息关联的附件（`kind=file` 消息的 `file` 字段）。
- **任务携带**：`bot_task` 帧新增 `attachments: [{id, name, size, contentType, url}]`（白名单字段），服务端落任务时写入 `args` 之外的独立字段或 `args.attachments`，执行端不把它当应用参数校验。
- **执行端**：worker 按 task 把附件下载到运行目录 `<workspace>/.lgroup/attachments/<taskId>/<safeName>`（清洗文件名防路径穿越、限制单文件与总大小、按 task 隔离）。适配器决定如何交给应用：
  - 支持原生附件参数的 CLI 直接加 argv：OpenCode `-f <path>`、Qoder CN `--attachment <path>`；
  - 否则在 instruction 后追加「附件已就绪」清单（绝对路径 + 类型），配合工具集里的 Read。
- **输出**：适配器识别应用产物（事件中的文件 / 变更清单），作为 `artifact` 事件回传并支持下载；项目 diff 展示后置。
- **约束**：上传但未发消息的附件不触发任务；下载失败给出明确失败/提示，不静默继续。

### 3.3 运行事件契约（进度反馈）

- **模型**：`AppRunEvent { seq, kind, ... }`，`kind`：`phase`（thinking/tool_call/working/…）、`assistant_text`（阶段性文本）、`tool_call` / `tool_result`（工具名 + 短摘要，不回灌原始输出/文件内容）、`interaction`（见 §3.4）、`artifact`、`result` / `error`。
- **适配器**：`core/app_core` 内按 `AppInvokeOutputFormat` 实现事件适配器，把 WorkBuddy `stream-json` / OpenCode `--format json` 行事件归一为 `AppRunEvent`；现有 `_phaseFromEventLine` / `_replyFromJsonEvents` 收进适配器。
- **传输**：worker → 服务端沿用 `bot_task_status(progress)` 通道传输结构化事件（或新增 `bot_task_event`）；服务端校验 `seq` 单调、限流截断、落库 `bot_task_events`（按 task 保留，条数与体积上限）并广播给会话可见成员。
- **客户端**：`chat_core` 维护运行块模型，按事件增量更新；现有 `prog_<taskId>` 终态卡保留兼容旧客户端与历史；重进会话从事件表恢复时间线。
- **状态机**：`queued → running(thinking/tool_call/working) → waiting_input / waiting_approval → done / failed / canceled / timeout`；`waiting_*` 仍算在途，同一会话同时只跑一轮。
- **长任务**：`AppInvokeSpec.timeout` 从固定 120s 改为按动作声明 + 可配置空闲超时/心跳；取消终止进程树（已有）。

### 3.4 交互契约（提问与权限）

- **模型**：`AppInteraction { interactionId, kind: question|permission, prompt, options[], multiSelect, allowFreeText, details{tool, command, paths, diffSummary}, status: pending|answered|rejected|expired|canceled, answer, answeredBy, answeredAt, expiresAt }`。
- **上行**：适配器从应用事件识别提问/权限请求 → `interaction` 事件 → 服务端把交互卡落到会话消息（新增 `ChatInteractionBody`，类似确认卡但独立）并把任务置为 `waiting_input` / `waiting_approval`。
- **下行**：新帧 `bot_task_input { taskId, interactionId, answer, byId }` → 服务端校验（任务在途、interaction 属于该任务、仍 pending、权限）→ 先答者生效、幂等 → 更新卡片状态 → 转发给执行端；其他端在线收到状态更新。
- **执行端应答方式**（P0 实测确定，适配器封装）：
  - CLI 支持运行中协议输入（stream-json 控制请求 / 交互式 stdin）：同一进程内应答；
  - CLI 只能非交互运行：回退「终止本轮 → 带原 sessionId + 回答续接」，可能丢失本轮现场，是否可行按应用实测后声明能力标志。
- **超时**：交互独立超时（或任务 TTL）；到期自动过期并通知执行端；取消任务时挂起的问题一并终止。
- **与确认卡关系**：LGroup 设备写确认继续走 `ChatConfirmBody` 原路径；应用工具权限请求是新的 `permission` 交互，不混用。

### 3.5 Hub 对齐（P6）

- 现状：`hub_chat_runtime.dart` 只有 `chat.* / memory / llm` 命令，`_sendMessage` 只 `room.appendMessage`；`hub_chat_controller.dart` 的 `createTopic` 会写 `invokeArgs` 但无人消费；Hub 设计 §7.4（分身对话）仍是设计。
- P6 目标：
  - `hub.db` 增加 `task_events` / 交互字段（schema 已在 `primary-hub-design.md` 预留 `task_events(seq)`）；
  - Hub `remote_agent` 派发：收到 topic 消息 → 校验 `invokeArgs`（复用 Dart 侧校验）→ 组装 `app.invoke` → `HubTaskEngine` 生成 `bot_task`（带 `topicId/appSessionId/invokeArgs/attachments`）经 Link 发到分身；
  - 事件/交互投影：`bot_task_progress` / 新事件帧 → topic 运行块与交互卡；`bot_task_input` 由 Hub 转为执行端输入帧；
  - 附件：复用 Hub 附件仓，任务下发时由 Hub 将附件投递给执行端；
  - 桌面 Hub 模式（`HubChatController`）补齐 `sendMessage` 在分身 task 话题下的派发语义与参数编辑入口。
- 协议帧与模型定义在 `chat_core`，Room 与 Hub 各自适配，不在 Room 里写死。

## 4. 改动面

| 仓库 / 包 | 改动 |
|---|---|
| `LGroup/core/app_core` | `AppInvokeSpec` +`flagArgvGroups`、参数元数据；事件/交互/附件模型与适配器；`AppInvoker` 事件流、输入通道、附件参数 |
| `lg-agent-worker/packages/app_core` | 与上同步（`tool/sync_packages.*`） |
| `lg-agent-worker/agent` | `AppInvokeService` / `runtime.dart` 上报结构化事件与交互、接收 `bot_task_input`、下载附件、能力上报带元数据 |
| `lg-server/src/room.ts`、`room_schema.ts` | 派发带附件；事件帧校验/落库/广播；交互持久化、超时、回答转发；`waiting_*` 状态；`validateComplexInvokeArgs` 新类型 |
| `LGroup/core/chat_core` | 运行事件/交互模型与帧、`run` 状态、交互卡消息体、参数 helper |
| `LGroup/core/hub_core` + `app_kit/.../hub_chat_controller.dart` | P6：`remote_agent` 派发、事件/交互投影、附件投递 |
| `LGroup/core/app_kit` + `LGroup/desktop` | Schema 参数表单与 chips、任务时间线运行块、交互卡与回答、附件暂存与进度、Hub 模式补齐 |
| 文档 | 本文件、`satellite-dialog-design.md`、协议章节、能力文档再生 |

## 5. 分期与验收

| 期 | 内容 | 验收 |
|---|---|---|
| **P0 能力盘点 + 协议冻结** | 每个接入 CLI 的完整能力清单（本机 `--help` + 实测，见 §3.1）；`AppRunEvent` / `AppInteraction` / `bot_task_input` / 附件字段 / 状态机的协议草案（本文 §3） | 每个待接入应用有实测记录；未确认能力不写进 spec |
| **P1 参数全量映射** | `flagArgvGroups` 与 `x-lgroup` 元数据；三应用参数补齐；桌面 Schema 表单（新建/编辑表单 + 指挥台 chips/面板）；服务端/执行端校验对齐；同步 worker app_core 副本 | 不写死应用字段；WorkBuddy `allowedTools` 呈现为多选 chips 并可恢复默认；OpenCode `model/agent/variant/title/auto`、Qoder `model/allowedTools/permissionMode/...` 可配；非法参数三层都拒绝；改普通参数不清 `appSessionId` |
| **P2 附件输入闭环** | 输入区暂存附件 → 随任务派发 → worker 下载入工作区 → 适配器交给应用（原生 `-f/--attachment` 或附件清单）；输出产物回传 | OpenCode/Qoder 任务带文件+指令，应用能读到文件内容；大小/路径安全有测试 |
| **P3 运行事件与进度时间线** | 适配器归一事件；worker 上报；服务端事件表 + 广播 + 重连恢复；桌面时间线运行块 | 一轮任务按序展示思考/工具调用/阶段文本/结果；断线重进恢复；旧客户端仍显示进度 |
| **P4 提问与权限交互卡** | `waiting_input/waiting_approval`、交互卡、`bot_task_input` 往返、超时/取消/多端幂等、输入框锁定；按 P0 实测接传输方式；长任务超时与心跳 | 应用运行中提问/权限请求显示为交互卡，回答后同一轮继续；拒绝/过期/取消完整；最终回复中的反问标「待回复」 |
| **P5 产物回传与收尾** | 产物事件/下载、权限请求展示优化、兼容、文档、端到端测试 | 产物可下载；旧数据可读 |
| **P6 Hub 对齐** | §3.5：Hub `remote_agent` 派发、事件/交互投影、附件、Hub 模式桌面端 | 打开 `hub.enabled`：分身任务消息能派发到分身、事件/交互/附件可用；断云端（LAN）路径同样通过 |

## 6. 风险与兼容

- 旧客户端忽略新帧/新字段；`prog_<taskId>` 终态卡保留；`topic.invokeArgs` 旧数据（多为空）按默认值执行。
- 新增参数有默认值，缺省行为与现网一致（如 Qoder `permissionMode` 默认 `dont_ask`）。
- 高风险参数（`--auto`、`bypass_permissions`、owner 级开关）必须带 `risk`/`requiresConfirm`，确认文案写清风险。
- Hub 与 Room 不双写：Hub 启用后以 Hub 为权威，协议共用 `chat_core` 模型。

## 7. 实施状态

- [x] P0：OpenCode 1.19.5 / Qoder CN 本机 `--help` 能力盘点（见 §3.1）；WorkBuddy 待真机实测
- [x] P1：参数全量映射——`flagArgvGroups` + `x-lgroup` 元数据 + `AppParamSchema`（`core/app_core`，worker 副本已同步）；OpenCode `model/agent/variant/title/auto`、Qoder CN `model/allowedTools/permissionMode/agent/maxOutputTokens/appendSystemPrompt`、WorkBuddy `allowedTools/skipPermissions`；服务端 `validateComplexArgValue` 补 `boolean`；`AppParamForm`/`AppParamChips`/`confirmAppParamRisks`/`showAppParamEditorDialog` 接入新建/编辑表单与指挥台，`topic.invokeArgs` 不再被清空；测试见 `core/app_core/test/app_param_meta_test.dart`、`core/app_kit/test/app_param_form_test.dart`、`desktop/test/app_invoke_specs_test.dart`（P1 未做：WorkBuddy CLI 真机实测）
- [x] P2：附件输入闭环——协议/存储/执行端下载与适配器交接已落地（`attachment_downloader.dart`、`AppInvokeSpec.attachmentArgv`、`room.ts` 派发带 `attachments`、桌面输入区暂存 chips 与 `defer` 上传）；待真机 OpenCode/Qoder 带附件端到端验证
- [x] P3：运行事件与进度时间线——`AppRunEvent` + 适配器、worker `bot_task_status(event)` 上报、服务端 `bot_task_events` 落库/广播/恢复、客户端 `ChatProgressBody.events` 与桌面时间线已落地
- [x] P4：提问与权限交互卡——`AppInteraction` 模型与事件解析、worker stdin 输入通道、服务端 `bot_task_interactions`/`bot_task_input` 幂等转发/超时与取消收尾、客户端 `ChatInteractionBody` 交互卡与输入区锁定、最终回复“待回复”标记已落地；`waiting_input`/`waiting_approval` 状态已贯通 Room/Hub/执行端/客户端；交互过期通过 `bot_task_interaction_expired` 通知执行端并终止本轮；`AppInvokeSpec.interactionTransport` 声明应答通道，`resumeFallback` 已实现（最多 2 轮续接）。剩余：各 CLI 真实交互事件与通道需真机实测回填 `interactionTransport`
- [x] P5：产物回传与收尾——`AppRunArtifact` + 产物事件解析、worker 上传产物到文件仓、服务端 `bot_task_artifacts` 落库/广播/恢复、`ChatProgressBody.artifacts` 与桌面进度卡下载入口已落地（兼容旧数据：缺失字段按空处理）；worker 出站帧按任务 FIFO 串行，终态等待产物上传完成，上传失败明确文案不再发缺 url 的 artifact
- [x] P6：Hub 对齐——`hub.db` v3/v6 新增消息附件/交互字段、任务会话与工程范围字段、`task_interactions`/`task_artifacts`、`task_input_deliveries`；`remote_agent` 消息派发到 `HubTaskEngine`（正文非空、动作资格与 `invokeArgs` Schema 校验、projectId/scope 透传）；入站事件/交互/产物落库与投影（seq 去重、事件裁剪、时间线取最新）；waiting 状态与交互过期通知；`task.interaction.resolve` 交互回答命令与 `HubChatController.respondInteraction`；桌面 Hub 模式复用同一套交互卡/进度卡。限制：Hub 排期/回答权限仅靠本机控制面与 HubLink 配对身份，未做按主题可见性校验；Hub 附件以 `hub://attachment/<id>` 元数据透传并由执行端经 R2 暂存或 blob 分块取回
