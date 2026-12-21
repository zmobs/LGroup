# WorkBuddy 调用能力设计（`workbuddy.invoke`）

状态：**已被 [apps-capability-plan.md](./apps-capability-plan.md) 取代**。本文保留的只是 WorkBuddy CLI 事实与当时的风险判断；能力 id 已统一为 `app.invoke`（机器人）/ `app.status`（只读），调用文档由 `AppInvokeSpec` 单一真源维护。目标不变：让 Win 通过云端聊天室 @ Mac 助手，由 Mac 本机受控调用 WorkBuddy Code CLI 并把结果回广播。

现状：端到端链路与 owner 运行选项（`-y` / `--resume`）已实施；后者默认关闭，由「应用 → 运行选项」本机配置，不进模型参数。

> 依据：`doc/cross-device-bot-design.md` 的能力层与安全边界；WorkBuddy 官方 CLI 文档《CLI 参考》《无头模式》（2026-12-08 核对）。

## 0. 已确认的 CLI 事实

- 命令名：`codebuddy`，别名 `cbc`。
- 无头执行：`codebuddy -p "<prompt>"`，非交互模式必须加 `-y`（`--dangerously-skip-permissions`）才能执行需要授权的工具；文档也给出 `--permission-mode acceptEdits` 与 `--allowedTools` 做细粒度控制。
- 输出：`--output-format text|json|stream-json`；`json` 包含 `result` / `structured_output` / `session_id` / usage 元数据。
- 目录控制：`--add-dir <dirs...>` 声明允许访问的额外目录。
- 工具白名单：`--allowedTools "Read,Grep,WebSearch"`、`--disallowedTools ...`。
- 会话复用：`--resume <sessionId>`、`--continue`，可把多轮指令串成同一任务。
- MCP：`--mcp-config <file|json>`、`--strict-mcp-config`。
- 稳定性：单发 `-p` 模式不支持后台任务；设置 `CODEBUDDY_CODE_DISABLE_BACKGROUND_TASKS=1` 可关闭后台事件，避免输出流里混入 `task_notification`。

结论：**CLI 足以作为本地桥**。风险点集中在 `-y` 的授权范围，因此 DoBuilder 不能直接把模型给的任意参数透传给 CLI。

## 1. 能力定义

在 `lib/services/chat/bot_capability_catalog.dart` 增加：

```dart
BotCapabilityInfo(
  id: 'workbuddy.invoke',
  label: '调用 WorkBuddy',
  description: '在 Mac 本机调用 WorkBuddy CLI 执行一条受控任务；结果回聊天室。',
  risk: BotCapabilityRisk.write,
  defaultEnabled: false,
)
```

默认关闭，需要 owner 在「本机助手 → 能力设置」显式打开。同时加入 `BotWritePolicy.alwaysConfirmActionIds`：**不允许免确认**，即使配置了信任成员也不跳过确认卡片。

参数（由 LLM 按 JSON Schema 填，执行端再校验）：

| 参数 | 类型 | 约束 |
|---|---|---|
| `instruction` | string | 必填，1–4000 字；用于拼 `-p` 的 prompt |
| `allowedTools` | string[] | 可选，默认 `Read,Grep,WebSearch`；只能从服务端白名单里选 |
| `projectId` | string | 可选，Mac 上已知工程 id；执行端映射成绝对路径，模型不能传任意路径 |
| `timeoutSeconds` | int | 可选，30–300，默认 120 |
| `resumeSessionId` | string | 可选，仅当 owner 在设置里允许会话复用 |
| `outputFormat` | string | 固定 `json`，不接受模型指定 |

**明确不接受**：任意 `--mcp-config`、`--settings`、`--dangerously-skip-permissions`、`--add-dir` 原始路径、环境变量覆盖、shell 元字符。

## 2. 执行链路

```
Win 聊天室 @Mac助手 "调用 WorkBuddy 生成周报"
  → 服务端路由到 Mac 常驻代理
  → LLM 选择 workbuddy.invoke 并填参数
  → BotCapabilities 校验白名单 + 能力开关 + 确认策略
  → 发写操作确认卡片（强制，不可免确认）
  → 任意终端点确认
  → 定位 codebuddy（AppsPage 的 WorkBuddy 条目）
  → 构造受控 argv，Process.run 执行，超时即 kill
  → 解析 JSON，截断结果，回 bot_response
```

关键实现文件（待改）：

- `lib/services/chat/bot_capability_catalog.dart`：新增能力，默认关闭。
- `lib/services/chat/bot_capabilities.dart`：注册 `_workbuddyInvoke` 动作，参数校验 + argv 构造 + 执行；所有异常写 `AppLogger`。
- `lib/services/chat/bot_write_policy.dart`：加入 `alwaysConfirmActionIds`。
- `lib/services/apps/app_manager_service.dart`：复用 WorkBuddy 条目的 `resolveExecutable`，不要另写一份路径查找。
- `lib/services/chat/remote_bot_agent.dart`：`totalBudget` 需要覆盖 CLI 超时 + 确认等待，建议提到 5 分钟。

## 3. argv 构造规则

固定模板（顺序固定，便于测试与审计）：

```
<codebuddy> -p <instruction>
  --output-format json
  --allowedTools <joined allowlist>
  --permission-mode acceptEdits
  --add-dir <resolved workdir>
  [--resume <sessionId>]
```

- `-y` 只在 owner 设置里显式开启「允许 WorkBuddy 修改文件」时追加；默认不加，拒绝需要授权的工具而不是绕过权限。
- 工作目录：从 `projectId` 映射到 Mac 本机工程路径；未给 `projectId` 时用 DoBuilder 数据目录下专门的 `workbuddy/` 子目录，避免落到任意系统目录。
- `instruction` 作为 `Process.run` 的独立参数传入，不经过 shell，不拼进字符串命令。
- 输出超过 8 KB 截断并标注；stderr 只取尾部 2 KB 且去掉疑似 token 的行。

## 4. 审计与审计面

- 每次调用写 `AppLogger`：任务 id、触发者 terminalId、工具白名单、工作目录、退出码、耗时、结果长度；**不记完整 prompt 与完整结果**。
- 写操作结果进入任务中心（沿用现有 `TaskRecordSource` 扩展一个 `workbuddy` 来源），便于在「任务」页回放。
- 确认卡片显示「谁触发 + 要执行什么指令摘要 + 允许哪些工具 + 在哪个工程目录」，与现有写操作一致。

## 5. 失败与降级

| 情况 | 行为 |
|---|---|
| WorkBuddy CLI 未安装 / 未登录 | 回「本机没有可用的 WorkBuddy 命令行入口」，不建任务 |
| 能力未开启 | 模型看不到工具，回「本机未开放调用 WorkBuddy」 |
| 参数含禁用的工具或路径 | 执行端拒绝并回明确错误，不降级为默认工具 |
| 超时 | kill 进程，回 `bot_task_status=timeout`，不产生半截结果 |
| 退出码非 0 | 回失败摘要（stderr 尾部），不把原始堆栈倒回聊天室 |
| Mac 离线 | 写操作不排队，服务端直接回绝 |

## 6. 测试清单

- `argv` 构造单测：确认顺序固定、白名单过滤、`instruction` 不被 shell 解释、禁用参数不出现。
- 能力开关单测：默认关闭；关闭时不进模型工具列表。
- 信任策略单测：`workbuddy.invoke` 即使在 `alwaysAllow` 下也返回 `false`。
- 假 CLI 单测：JSON 输出解析、超长截断、非 0 退出码、超时 kill。
- 真机验收：Win 发一条「用 WorkBuddy 总结这个项目最近git提交」，Mac 确认后结果回广播。

## 7. 与「应用」模块的分工

「应用」页只负责检测 WorkBuddy 是否安装、归档安装包、解析 `codebuddy` 可执行路径；`workbuddy.invoke` 是能力层动作。两者通过 `resolveExecutable` 连接，不把调用逻辑塞进应用页。

## 8. 已确认决策（由 apps-capability-plan.md 承接）

1. `-y` 全自动执行与 `--resume` 会话复用均为 owner 本机开关，默认禁止，模型不能传参。
2. `--allowedTools` 默认只放只读工具（`Read` / `Grep` / `Glob` / `WebSearch`），不接受 `Write` 等写工具由模型自选。
3. 不设每日调用次数上限；机器人每次调用仍走聊天室确认卡片，且 `app.invoke` 不能免确认。
