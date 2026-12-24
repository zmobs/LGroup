# 分身默认可对话能力：服务端改动清单

> 本文是 [satellite-default-dialog-capability-plan.md](./satellite-default-dialog-capability-plan.md) 的**服务端执行清单**，供在有 `lg-server` 代码的设备上直接实施。
> 客户端（LGroup / lg-agent-worker）侧改动已在本工作区完成，见文末「客户端已完成部分」。
> 行号引自方案撰写时的 `lg-server/src/room.ts`，实施时请以实际代码为准。

## 1. 背景与现象

主终端判定分身能否承接远程应用会话的核心函数是 `core/app_kit/lib/services/chat/complex_task_readiness.dart:complexTaskReadinessOf`。出现「分身在线，但主终端显示『无可对话动作』（`instructionMissing`）」时，说明设备**已上报** `app.invoke` 与子动作，但子动作里没有 `parameters.required` 含 `instruction` 的条目。

根因之一是服务端清洗二次削减子动作：

| 规则 | 常量 | 位置 | 后果 |
| --- | --- | --- | --- |
| 子动作条数上限 | `MAX_CAPABILITY_ACTION_COUNT = 12` | `room.ts:579`，截断约 `:9954` | 按上报顺序取前 12 条；`server_manager`（10 条）排在智能应用前时，`opencode.run` / `workbuddy.run` / `qodercn.run` / `traecli.run` 会被挤掉 |
| 子动作 schema 上限 | `MAX_CAPABILITY_SCHEMA_LENGTH = 2000` | `room.ts:577`，处理约 `:9941-9945` | 超长时把 `parameters` 整个替换为 `{}`，`required: ['instruction']` 丢失 → 判成 `instructionMissing` |
| 父能力 schema 超长 | 同上 | 约 `:9888` | 整条 `app.invoke` 被丢弃 → 判成 `appInvokeOff` |

客户端已把带 `instruction` 的子动作排到上报顺序最前（稳定排序），但服务端仍需按下面的策略修复，避免依赖上报顺序的脆弱性。

## 2. 必须修改的落点

### 2.1 `sanitizeCapabilityActions`：按「应用分组 + 可对话优先」截断

位置：`lg-server/src/room.ts` 约 `:9921-9959`（`MAX_CAPABILITY_ACTION_COUNT = 12` 附近）。

现状：对 `actions` 数组按上报顺序 `slice(0, 12)`。

目标策略（保持总条数上限 12 不变，不改变对外协议）：

1. 把子动作按 `id` 前缀（第一段，例如 `opencode.run` → `opencode`、`server_manager.env` → `server_manager`）分组，保持组内与组间的原始相对顺序。
2. 优先级排序：
   - P0：带 `instruction` 必填参数的动作（`parameters.required` 包含 `'instruction'`）；
   - P1：声明 `remoteSession == true` 的动作；
   - P2：其余动作。
3. 预算分配：先按优先级把 P0 组完整纳入（即使某应用有多条动作，也要保证至少保留该应用的一条代表动作）；再按应用轮转（round-robin）从 P1、P2 组补足剩余名额，避免单个应用（如 `server_manager` 的 10 条）独占全部预算。
4. 输出顺序建议仍按「P0 → P1 → P2，组内保持目录原顺序」，便于主终端与解析模型先看到可对话动作。
5. 截断发生时打一条结构化日志，记录 `totalActions` / `keptActions` / `truncatedActionIds`，便于现场定因。

> 若 `app.invoke` 子动作里包含客户端新增的默认动作 `dialog.dispatch`（见 §3），它属于 P0，必须优先保留。

### 2.2 `sanitizeCapabilityActions`：schema 超限时压缩而非清空

位置：`lg-server/src/room.ts` 约 `:9941-9945`（`MAX_CAPABILITY_SCHEMA_LENGTH = 2000` 附近）。

现状：`JSON.stringify(parameters).length > MAX_CAPABILITY_SCHEMA_LENGTH` 时直接把 `parameters = {}`。

目标策略（按序降级，尽量保住契约）：

1. 先尝试**无损压缩 JSON**：移除缩进/多余空白（若原本有格式化）；保持键与值不变。
2. 仍超限则**压缩非必填字段**：
   - 缩短或删除 `properties.*.description`、`title` 等说明性字段；
   - 放宽 `maxLength` / `minLength` / 过长的 `enum` 列表（保留 `type`）；
   - 严禁删除 `required` 数组，严禁改变任何参数的 `type`，严禁删除 `properties` 中 `required` 列出的键。
3. 反复压缩并重新计算长度，直到不超过 `MAX_CAPABILITY_SCHEMA_LENGTH`。
4. 只有在 `required` 本身或必填字段的 `type` 定义就超长等极端情况下才降级为 `{}`，并打错误日志（含 `actionId`、`originalLength`、`required`）。
5. 父能力 `app.invoke` 的 schema 约 `:9888` 同样适用「先压缩可选字段、保留 `required`」的策略，避免整条能力被丢弃。

### 2.3 `capabilitySpecsFor`：确认 240 字描述预算不变

- 描述字段仍按 240 字截断投给解析模型，**不要扩大预算**。
- 客户端已压缩 `app.invoke` 的紧凑索引（前缀「应用动作必填参数：」，省略无必填参数的空括号）以适配该预算；服务端只需保持现有按条截断逻辑。
- 新增 `dialog.dispatch` 后，确认它的动作 id 与必填参数 `instruction` 出现在描述索引中，不会被截断。

## 3. P1 默认子动作的配合确认

客户端在 `app.invoke` 的 `actions` 中无条件追加了一条默认对话子动作（不受账号 `user_apps` 过滤）：

- `id`: `dialog.dispatch`
- `parameters`: `type: object`，`required: ['instruction']`，可选 `engine`（智能应用 id）
- `remoteSession` / `sessionResume` / `projectDirectory`: 均为 `true`
- `description`: 说明按本机已订阅/已安装的智能应用择优执行；无引擎时返回 `noDialogEngine` + 可选引擎清单

服务端无需新增 canonical id 或派发映射：它仍是 `app.invoke` 的一个子动作，派发形式沿用 `actionId: 'app.invoke'`、`args: { app: 'dialog', action: 'dialog.dispatch', args: { instruction: '...' } }`。

需要确认的两点：

1. `sanitizeCapabilitySpecs` / `sanitizeCapabilityActions` **不要**按账号 `user_apps` 或应用目录过滤掉 `app: 'dialog'` / `dialog.dispatch`；账号清单只决定「能选哪些引擎」，不决定「有没有对话能力」。
2. 若服务端有对 `args.app` 的枚举校验，需允许 `dialog` 这个值。

## 4. 单测用例清单

在 `lg-server` 的 `sanitizeCapabilityActions` 单测文件中新增：

1. **动作总数 > 20 时保留智能应用动作**：构造 `server_manager.*` 10 条 + `rustdesk.*` / `deskflow.*` / `git.*` / `wrangler.*` 若干 + `opencode.run` / `workbuddy.run` / `dialog.dispatch` 等带 `instruction` 动作，断言清洗结果包含全部带 `instruction` 的动作且长度 ≤ 12。
2. **单个应用不独占预算**：同一应用 10 条动作 + 其他 4 个应用各 1 条，断言其他应用至少有代表动作保留。
3. **schema 超 2000 字符时保留 required**：构造 `parameters` 含大量 `description` 与必填 `instruction`，断言清洗后 `parameters.required` 仍包含 `'instruction'`，`properties.instruction.type == 'string'`，且序列化长度 ≤ 2000。
4. **父能力 schema 超长时不整条丢弃**：断言清洗后 `app.invoke` 仍存在且 `actions` 非空。
5. **默认子动作透传**：包含 `dialog.dispatch` 的清单经清洗后仍存在，且 `remoteSession` / `sessionResume` / `projectDirectory` 三个标志未被剥离。
6. **极端降级打日志**：必填字段自身超限时，`parameters` 降级为 `{}` 并产生错误日志。

## 5. 验收标准

对应主方案 §7：

- 应用目录动作总数超过 20 条时，带 `instruction` 的智能应用动作仍在服务端下发结果里。
- `opencode.run` 等长 schema 动作下发后 `required` 仍包含 `instruction`。
- 未订阅任何智能应用的账号，其分身上报的 `dialog.dispatch` 仍能到达主终端，界面显示「未启用对话引擎 + 一键启用」而非「无可对话动作」。
- 账号启用 `opencode` / `workbuddy` / `qodercn` / `traecli` 后，同账号任意分身无需重启即可回到「可执行远程应用会话」。

## 6. 风险与回滚

- 截断策略变化会让主终端看到更多/不同的子动作，需确认 `capabilitySpecsFor` 的 240 字描述预算仍按条生效（§2.3）。
- 本清单只改服务端清洗与透传，不改变写操作确认策略；`app.invoke` 仍是 `BotWritePolicy.alwaysConfirmActionIds` 红线动作。
- 回滚：恢复 `slice(0, 12)` 与 schema 清空逻辑即可；客户端 P0 的排序仍能缓解大部分截断问题。

## 7. 客户端已完成部分（本工作区，供对照）

- `lg-agent-worker/agent/lib/src/app_invoke_service.dart`、`LGroup/core/app_kit/lib/services/chat/bot_capabilities.dart`：子动作按「带 `instruction` → `remoteSession` → 其余」稳定排序；`app.invoke` 紧凑描述索引改为按必填参数分组（`必填→动作；…`）以适配 240 字预算。
- 两端无条件追加 `dialog.dispatch` 默认子动作（`app: 'dialog'`，`instruction` 必填，带 `remoteSession` / `sessionResume` / `projectDirectory`），执行时从已订阅/已启用智能应用中择优；无引擎返回结构化 `noDialogEngine` + 可选引擎清单。`app.invoke` 的 `app` / `action` 枚举与 daemon cube 描述符同步加入 `dialog` / `dialog.dispatch`。
- `LGroup/core/app_kit/lib/services/chat/complex_task_readiness.dart`：`ComplexTaskReadinessInfo` 增加 `reportedActionCount` / `dialogueActionCount` / `withoutInstructionCount`，「无可对话动作」展开为「已上报 N 个动作，其中 X 个带文本输入、Y 个无文本输入」；`dialog.dispatch` 天然满足就绪判定。
- `LGroup/desktop/lib/screens/topics_page.dart`：`dialog` / `dialog.dispatch` 显示中文名「默认对话」「默认对话（自动择优引擎）」。
- **P1 收口：回滚开关 `dialog.defaultEngine.enabled`**（方案 §9）：默认开，关闭后 `dialog.dispatch` 不上报、不执行，回到「可对话完全由账号 `user_apps` 决定」的旧行为。
  - daemon：`AgentConfig.dialogDefaultEngineEnabled`（`config.json` 顶层或 `dialog.defaultEngine.enabled` 嵌套写法，兼容 `runtimeEnabled` 风格），控制面 `settings.set` 支持 `dialogDefaultEngineEnabled`，`AppInvokeService` 门控上报与执行。
  - Flutter 分身回退：`BotCapabilitySettings.dialogDefaultEngineKey` 显式覆盖，`forceAll` 模式也尊重显式关闭；`BotCapabilities` 上报、参数 enum、校验与执行统一门控。
- **P1 收口：未启用对话引擎 + 一键启用**（方案 §7 验收 2）：`complexTaskReadinessOf` 增加 `hasDialogEngine` 维度与 `hasDialogEngineOf(apps)`，「未启用对话引擎」标签与「一键启用对话引擎」建议不改变 `isReady`；`topics_page.dart` 复杂任务表单显示提示条与「一键启用对话引擎」按钮（复用 `AppCatalogStore.subscribeAndSave`）；`terminal_platforms_page.dart` 用同一口径展示。
- 单测：`lg-agent-worker/agent/test/app_invoke_service_test.dart`、`config_test.dart`、`LGroup/desktop/test/bot_capabilities_test.dart`、`complex_task_readiness_test.dart`；daemon `dart test` 419 passed / 29 skipped，主终端相关 54 passed。
