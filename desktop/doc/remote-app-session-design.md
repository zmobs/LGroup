# 远程应用会话：按应用定制参数与资格收紧（设计稿）

> 状态：**已按设计实施**（2026-12-17，基线 `main`；实施记录见 §10）。本文补充并部分取代
> [complex-task.md](./complex-task.md) 中「复杂任务」的交互与参数约定；
> 核心定位不变：**主终端 LLM 不参与，消息直达分身上绑定的远程应用**。
> **后续补充**：[satellite-dialog-design.md](./satellite-dialog-design.md)（2026-12-20，已实施）
> 在本文之上做了更名与扩展：远程应用会话并入「分身对话」，会话带 `dialogMode`
> （`remote_agent` / `controller`）与稳定 `instanceId`；本文 §10 列为「不在本期」的
> 长时运行、取消、流式进度由该文 §6 补齐（`AppInvoker` 流式化、phase 帧 / 状态徽标 / 取消）。
> 两文冲突时以新文为准，本文保留作为远程应用会话资格与参数约定的来源。
> 相关：[apps-capability-plan.md](./apps-capability-plan.md)、
> [workbuddy-invoke-design.md](./workbuddy-invoke-design.md)、
> [ui-conventions.md](./ui-conventions.md)。

## 1. 命名、定义与范围

- 界面术语：**远程应用会话**。不再叫「复杂任务」，也不叫「代理任务」。
  内部 `ChatTopicKind.complex`、`kind = 'complex'` 与协议/落库字段保持不动，
  避免迁移和两端兼容问题。
- 定义：主终端在一台执行分身上绑定**一个已适配的文本型 CLI 应用动作**、
  **一个已登记工程**、**一组运行参数**，之后每条消息原样作为 `instruction`
  交给该应用。应用的自身 agent 负责理解、规划、工具调用与会话上下文；
  LGroup 主终端不编排、不参与推理。
- 本期目标：
  1. 只有明确适配的 CLI 应用可以进入（当前 OpenCode、WorkBuddy、Qoder CN）。
  2. 参数按应用定制，绑定在会话上，与每条消息的 `instruction` 分离。
  3. 目录只能是账号里已登记的工程，继续走 `projectId` 绑定。
  4. 资格、目录、会话续接等能力由执行端上报，主终端与服务端按同一份数据校验。
- 非目标：
  - 不做 LGroup 侧任务状态机、主终端多步编排、任务中心生命周期。
  - 不支持主终端传任意目录或任意 CLI 开关。
  - 不支持自动安装；不改任务群与 `@` 派发路径。
  - 长时运行/取消/流式进度不在本期（见 §10）。

## 2. 现状

- 会话：`ChatTopic.kind = 'complex'`，字段 `appId / actionId / projectId /
  participants / appSessionId`；每条消息在服务端 `dispatchComplexMessage`
  里直接变成一次 `app.invoke`，`args` 固定为 `{instruction: 消息文本}`。
- 资格：UI 候选只看「`instruction` 必填 + 本地 `ManagedApp.supportsComplexTask`」，
  服务端 `complexActionError` 只看 `instruction`；目录、会话续接能力没有校验，
  也没有上报给主终端。
- 能力上报：`ChatCapabilityAction` 目前只有 `id / description / parameters`；
  `app_core` 里的 `supportsSessionResume`、`supportsProjectDirectory`、
  `captureOutput` 没有随 action 上报。
- 应用差异（已核对）：
  - `workbuddy.run` 已声明 `supportsSessionResume` / `supportsProjectDirectory`，
    `--resume` 与 `-y` 都由执行端代码追加；`allowedTools` 是只读工具集。
  - `opencode.run` 有 `supportsProjectDirectory`，但未声明会话续接；
    其 `argvTemplate` 里的 `--allowedTools` 在本机安装的 OpenCode 1.19.5
    的 `run --help` 中不存在（该版本提供 `-s/--session`、`-m/--model`、
    `--agent`、`--variant`、`--format json`、`--fork`、`--auto`、`--dir` 等）。
  - `AppInvoker` 的会话续接是固定形状：`--resume <id>` + 从 stdout 的单个
    JSON 对象里取 `session_id/sessionId`，只匹配 WorkBuddy，不匹配 OpenCode
    的 JSON 事件流。
  - 复杂任务结果目前直接回传 `app.invoke` 的包装 JSON；对 OpenCode 事件流
    会又长又难读，需要按应用提取最终回复。
- 已知问题：同主题上一条任务还在执行时用户又发一条，服务端在派发第二条时
  已把当时可能为空的 `appSessionId` 写入任务，第二条不会续上刚建立的会话。

## 3. 资格模型（哪些应用能进）

### 3.1 动作级前置条件（全部满足）

1. `parameters.required` 包含 `instruction`（文本输入）。
2. 动作显式声明 `remoteSession`：这是「文本进、文本出、可对话的 CLI 动作」
   的唯一 opt-in 标记，必须同时满足 `captureOutput = true`。
3. `supportsSessionResume`：能续接上一次 CLI 会话。
4. `supportsProjectDirectory`：支持在绑定工程目录里执行。
5. 目标分身平台受支持，且执行端已上报该动作。

### 3.2 唯一真源与上报

- `AppInvokeSpec` 增加 `remoteSession`（默认 false）；现有
  `ManagedApp.supportsComplexTask` 不再作为资格来源（实施时清理其引用，
  由动作级 `remoteSession` 取代）。
- `ChatCapabilityAction` 增加三个布尔字段并随 `app.invoke` 的 `actions`
  上报：`remoteSession`、`sessionResume`、`projectDirectory`。
  Flutter `BotCapabilities` 与 daemon `AppInvokeService.actions()` 都要填，
  服务器原样保存/转发，`packages/chat_core` 解析保留。
- 资格判定公式（Dart 候选/就绪与服务器校验共用同一口径）：
  `remoteSession && sessionResume && projectDirectory &&
  required.contains('instruction')`。
- 主终端不再用本地应用目录猜资格；旧版执行端没有这些字段即不满足，
  界面提示「分身端版本过旧 / 未适配远程应用会话」，不允许创建。

### 3.3 本期应用清单

| 应用动作 | remoteSession | sessionResume | projectDirectory | 备注 |
|---|---|---|---|---|
| `opencode.run` | true（本期补齐后） | true（本期补 `-s/--session`） | true | 按 1.19.5 校准参数与输出 |
| `workbuddy.run` | true | true | true | 已具备 |
| `qodercn.run` | true | true（`--resume`，owner 开启） | true | `-p --output-format json --permission-mode dont_ask`，只读工具集 |
| `traecli.run` 等其他 CLI 动作 | 不标记 | 不满足 | true | 不进入，除非逐项适配 |
| `rustdesk.*` 等非文本 CLI 动作 | 不标记 | — | — | 不进入 |

## 4. 数据模型与协议

### 4.1 `ChatTopic` 增加 `invokeArgs`

- 字段：`invokeArgs: Map<String, dynamic>`，默认 `{}`，仅 complex 使用；
  **不包含 `instruction`**。
- JSON：`ChatTopic` 序列化键为 `invokeArgs`（对象）；缺失按 `{}` 处理。
- 服务端：Room `Topic / TopicRow` 与 Room DO SQLite `topics.invoke_args TEXT
  NOT NULL DEFAULT '{}'`（CREATE TABLE 与 `ensureColumn` 两处都加；旧库补列，
  读取时对空/损坏 JSON 归一化为 `{}`，不能因坏行崩溃）。
- 帧：`topic_create` / `topic_update` 接受可选对象 `invokeArgs`；
  主题列表/创建/更新下发都带它。旧客户端不传时按 `{}`，行为不变。

### 4.2 服务端校验

- 仅对 `kind = 'complex'` 保存 `invokeArgs`；其他 kind 忽略并归一化为 `{}`。
- 按目标分身 `app.invoke` 能力清单里该 `actionId` 的 `parameters` schema 校验：
  - 必须是 JSON object；
  - 键必须在该动作 `properties` 中，拒绝 `instruction`；
  - 其他必填项若既无显式值也无 `default` 则拒绝（`instruction` 豁免）；
  - 类型/枚举/长度/数组 items 与 `AppInvoker.validate` 同规则
    （string / integer / array；如新增 boolean 需两端同步）；
  - 总量设上限（建议 16 KB），沿用 schema 的字符串长度上限；
  - 失败走现有 `error.code = 'topic'` 返回，创建/编辑弹窗直接显示。
- 服务端不填默认值；未显式提供的参数由执行端 `AppInvoker` 补默认（现状）。
- 编辑：只改 `invokeArgs` 不清 `app_session_id`；改
  `appId / actionId / projectId / participants` 仍按现状清空会话。

### 4.3 派发

```
args: {
  app: topic.appId,
  action: topic.actionId,
  args: { ...topic.invokeArgs, instruction: 消息文本 },
}
```

- `instruction` 最后写入，消息正文永远优先，绑定参数不能覆盖它。
- 可见性、服务端 `approval: 'trusted'`、审批卡、`appSessionId` 回写等均不变。
- 关联修复（已实施）：同主题排队消息的 `appSessionId` 一致性。服务端在同一
  远程应用会话有未终态任务（`pending / pending_approval / dispatched / running`）
  时拒绝新消息（在落库前返回 `error.code='topic'`），用户等本轮完成后再发；
  这样下一轮一定读到刚回写的 `appSessionId`。执行端本地队列仍保留作任务串行。

## 5. 按应用定制

### 5.1 参数来源与渲染

- 唯一真源是 `AppInvokeSpec.parameters`（JSON Schema），经
  `ChatCapabilityAction.parameters` 上报；主终端按它生成「运行参数」区：
  - 枚举 → 下拉；数组枚举 → 多选；字符串 → 输入（pattern/maxLength）；
    整数 → 数字输入（min/max）；如需要还有布尔开关。
  - 展示 `description` 与 `default`；未填的参数不写入 `invokeArgs`，
    由执行端补默认值。
  - 未知类型、未声明键不渲染、不允许手填；不在 UI 写死应用字段。
- 新增一个可对话 CLI：在 `app_core` 声明动作的 schema、`argvTemplate`、
  `remoteSession`、`supportsProjectDirectory`、`supportsSessionResume`，
  再补该应用的会话/输出适配即可，不改服务端与表单结构。

### 5.2 应用适配层（除参数外的差异）

每个可进入远程应用会话的动作都必须声明/实现：

- **文本入**：`instruction` 在 argv 模板中的位置与附加约束（现有机制）。
- **会话续接**：续接参数模板与输出中 session id 的提取方式。当前
  `AppInvoker` 写死 `--resume <id>` 且只认单个 JSON 对象的
  `session_id/sessionId`；需要变成每个应用可声明的适配（例如
  `resumeArgvTemplate` + `sessionIdExtractor`/`sessionFormat`）。
- **目录**：`supportsProjectDirectory`；由执行端按 `projectId` 解析成本机
  目录后作为进程 cwd，不通过 `--dir` / `--add-dir` 传路径。
- **输出整理**：按应用把 CLI 输出转换为回复文本与 session id，而不是把
  `app.invoke` 包装 JSON 或 CLI 原始事件流整段贴进聊天室。

安全约束不变：argv 仍是独立参数数组、不经 shell、可执行文件由应用目录解析、
参数只接受 schema 声明的键。

### 5.3 OpenCode（按本机 1.19.5 核对）

- 已知 CLI：`run` 支持 `-s/--session`、`-m/--model`、`--agent`、
  `--variant`、`--format json`、`--fork`、`--auto`、`--dir` 等；
  **没有 `--allowedTools`**。
- 修正：
  - 去掉 `argvTemplate` 中 `--allowedTools {allowedTools}` 与对应参数
    （同步改 `allowedValues` 测试）；若未来要兼容旧版需按版本适配，
    本期按当前 CLI 定 spec。
  - 增加 `supportsSessionResume: true` 与 `-s <sessionId>` 续接；
    待实测确认 `--format json` 事件流中 session id 的位置与最终回复提取方式
    （当前 `AppInvoker` 的单个 JSON 假设不适用）。
  - 参数候选（安全项，逐步加）：`model`（`-m`，校验 `provider/model`）、
    `agent`（`--agent`）、`variant`（`--variant`）；如加 `fork` 先补 boolean。
  - 不暴露：`--auto`（§5.5）、`--dir`（目录固定由工程绑定）、`--attach`、
    `--port`、`--password`、`--username`、`--file`、`--interactive` 等。
  - 输出整理：从 JSON 事件流提取最终回复文本，不把事件流原文回聊天室。

### 5.4 WorkBuddy / codebuddy

- 已核对事实（2026-12-08）：`-p <prompt>`、`--output-format json`
  （`result` / `structured_output` / `session_id` / usage）、`--allowedTools`、
  `--permission-mode acceptEdits`、`--resume`、`-y`。
- 保留 `allowedTools` 作为该应用参数（数组枚举，维持只读工具集默认值）；
  `--resume` 已可用。
- 扩充：在装有 `codebuddy` 的设备上按 `--help` 实测后再新增显式参数
  （模型、审批/权限策略等如有对应 flag 且可白名单化）；不要凭文档或猜测
  直接写 flag 进模板。
- 注意：`--permission-mode acceptEdits` 目前是固定字面量；`allowedTools`
  目前只列只读工具。若开放写工具/权限模式需一并定义并标注风险。

### 5.5 自动审批类参数（本期不开放）

- 含义：让 CLI 跳过自身逐次权限确认的开关，不是工具白名单；开启后应用可在
  分包/工程范围内无需人工逐次批准地执行工具（可能改文件、跑命令）。
  - OpenCode：`--auto`（`auto-approve permissions that are not explicitly
    denied (dangerous!)`）；当前未使用。
  - WorkBuddy：`-y` / `--dangerously-skip-permissions`；当前仅执行端 owner
    在「应用 → 运行选项」开启 `skipPermissions` 后由 `AppInvoker` 追加
    （默认关闭，主终端/模型不可见）。同族的 `--permission-mode` 当前固定
    `acceptEdits`。
- 若开放任务级设置：必须是显式语义化参数（如 `approvalMode` 枚举），
  由适配器映射为 flag，不把 `-y`/`--auto` 作为原始占位符；UI 给风险提示；
  默认关闭；且须叠加执行端 owner 总开关（任务请求 + 分身本机允许，双闸门）。
- **本期决定：不开放任务级自动审批，保持 owner-only**；设计上预留语义化
  参数与双闸门，下一期再决定（§10）。

## 6. 目录（只允许已登记工程）

- 主题必须绑定 `projectId`（已有）；只有 `projectDirectory` 为 true 的动作
  才能作为远程应用会话（§3.1）。
- 主终端只传 `projectId`，不传路径；执行端按账号工程记录在本机 registry
  中解析绝对路径。创建/编辑的服务端、UI 资格校验保持一致。
- 执行时解析不到工程目录直接失败，不回落 owner 运行选项/进程默认目录；
  目录通过进程 cwd 生效，不通过 `--dir` / `--add-dir` 参数传入。
- 本期不做任意目录、目录选择器、目录资源、符号链接越权策略。

## 7. UI、文案与术语

- 术语表加入 **远程应用会话**：连接执行分身上的一个已适配文本 CLI 应用，
  按工程绑定并续接应用会话；每条消息直达应用。
- 替换范围：主题列表分段标题、新建/编辑入口与标题、空态与错误提示、
  默认名称兜底（从「复杂任务」改为「远程应用会话」或应用名，评审时定，
  建议兜底「远程应用会话」）、终端实例下的任务段标题、用户聊天室列表说明、
  能力描述里提到「复杂任务」的地方、文档与测试断言。
- 表单字段顺序：**执行分身 → 应用 → 动作 → 工程 → 运行参数 → 名称（可选）**；
  仍允许离线先建后配，就绪统一走 `complexTaskReadinessOf`。
- 就绪空态按原因分档：未上报 `remoteSession`（应用未适配/分身端过旧）、
  缺会话续接、缺目录支持、缺 `instruction`、工程未下载、离线、无 `app.invoke` 等。
- 同步 [ui-conventions.md](./ui-conventions.md) 术语表与
  [complex-task.md](./complex-task.md)（实施后以本文为准或合并）。

## 8. 兼容、安全与迁移

- 落库 `kind` 仍为 `complex`；旧主题 `invoke_args = '{}'`，行为等同旧版。
- 旧客户端不传 `invokeArgs`：按 `{}`；旧服务端不认识 `invokeArgs` 时不保存
  （参数丢失），发布时需注意服务端/客户端版本配套。
- 旧分身端不上报新 flags → 不满足资格 → 不允许创建/编辑为远程应用会话，
  给出明确升级提示；不会误放行。
- 安全：只有 schema 声明的键可传；`instruction` 不可被绑定参数覆盖；
  不接受任意开关；执行端 `AppInvoker.validate` 仍二次校验；owner-only
  运行选项（`skipPermissions`、全局 `resumeSession`、`workingDirectory`）
  仍只在本机设置，不进主题/下发。
- 能力文档：`AppInvokeSpec` 描述/参数或能力标志变化后重新生成
  `doc/capabilities.generated.md` / `capabilities.prompt.md` /
  `capabilities.html`（`tool/check.ps1` 与 CI 会检查漂移）。

## 9. 测试计划

- `packages/app_core`：spec 约束更新（OpenCode 去掉 `--allowedTools`；
  `remoteSession` 仅给合规动作；OpenCode 续接参数与输出解析；参数默认值/校验）。
- `packages/chat_core`：`ChatTopic.invokeArgs` 往返与缺省、旧数据兼容；
  `ChatCapabilityAction` 新字段往返；topic 帧缺省。
- 服务端：创建/编辑时 `invokeArgs` 合法/非法/含 `instruction`/超限/必填拒绝；
  派发合并与 `instruction` 优先；改参数不清 `appSessionId`、改绑定清；
  资格校验（无 `remoteSession`、缺目录、缺会话、旧版无 flags）；旧客户端兼容；
  同一会话执行中再发消息被拒绝、不落库。
- 主终端 UI：schema 参数表单（枚举/数组/字符串/数字/默认值/错误）、
  空态分档、改名；更新 `test/chat_page_test.dart` 等相关断言。
- 双端一致性：Flutter 与 daemon 上报的 action flags 字段集合一致。
- 真机/集成：OpenCode 1.19.5 第一轮生成 session id、第二轮续接同一会话；
  改普通参数保留会话；WorkBuddy 同等验证；目录解析失败不回落；
  非适配 CLI 不可创建；旧版端点被挡。
- 文档：术语表、能力文档生成漂移检查。

## 10. 实施记录与后续

实际实施（2026-12-17）：

1. **契约与资格**：`AppInvokeSpec.remoteSession`、`resumeFlag`、`outputFormat`、
   `optionalArgvGroups`；`ChatTopic.invokeArgs` 与 `ChatCapabilityAction`
   的三个业务标志（`remoteSession` / `sessionResume` / `projectDirectory`）；
   topic 帧、Room SQLite `topics.invoke_args`、服务端校验/存储/下发；
   UI 与服务端资格收紧（只认动作级上报标志）。
2. **应用适配**：
   - OpenCode：按本机 1.19.5 去掉不存在的 `--allowedTools`，开放 `model` /
     `agent` / `variant`；补 `--session` 续接、JSON 事件流的 session id 与
     回复提取；`remoteSession: true`。
   - WorkBuddy：保留 `allowedTools` / `--resume` / `-y` 的 owner-only 逻辑，
     补 JSON 对象的 `reply` 提取与 `remoteSession: true`；其余 CLI 参数需
     在装有 `codebuddy` 的设备上实测后再加，本期未凭猜测扩充。
   - `AppInvoker` 支持可选参数组、按应用的续接 flag、按输出格式提取
     `sessionId` 与 `reply`；`AppInvokeReply` 由 Flutter 与 daemon 共用。
   - 输出整理：会话消息显示 `reply`，不再整段展示 `app.invoke` 包装 JSON；
     失败/无 reply 时保留原始结果。
3. **UI 与文档**：schema 参数表单（字符串/枚举/数组/整数/布尔）、工程目录
   强校验、术语改名「远程应用会话」、`ui-conventions.md` 更新、能力文档
   重新生成。
4. **验证**：见 §9；长时运行/取消/流式进度不在本期。

实施中的决定：

- **自动审批类参数**保持执行端 owner-only，不对主终端开放（§5.5）。
- 同主题执行中再发消息采用「落库前拒绝」而不是排队（§4.3）。
- OpenCode 的 1.19.5 CLI 事实按本机 `--help` 写进 spec；开放参数首期只收
  `model` / `agent` / `variant`，`--auto` 等自动审批开关不开放。
- 旧版执行端没有新标志时一律不可创建远程应用会话，界面给出升级提示。

后续不在本期：长时运行/取消/流式进度、WorkBuddy 更多 CLI 参数的实测扩充、
`--fork` 等布尔参数（若需要先给 `AppInvoker` 补 boolean 支持）。
