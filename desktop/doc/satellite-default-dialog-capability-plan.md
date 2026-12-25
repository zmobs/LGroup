# 分身「默认可对话能力」与能力面统一方案

- **状态**：P0 / P1 / P2 / P3 已实施（2026-12-24，协议 v2 一步到位；两端必须同时升级）。服务端执行清单见 [satellite-default-dialog-server-changes.md](./satellite-default-dialog-server-changes.md)。
- **范围**：`LGroup`（主终端判定、`BotCapabilities`、`app_core`）、`lg-agent-worker`（daemon 能力装配与上报）、`lg-server`（能力清洗与账号清单）
- **关联**：[satellite-runtime-architecture.md](./satellite-runtime-architecture.md)、[capability-module-plan.md](./capability-module-plan.md)、[capability-unification-plan.md](./capability-unification-plan.md)、[apps-capability-plan.md](./apps-capability-plan.md)、[complex-task.md](./complex-task.md)

## 0. 一句话

现象是「mac-mini-2 分身在线，但主终端显示『无可对话动作』」。代码层面确认：**分身确实有 cube 能力面与网络通道，但「可对话」不是 cube 里的默认能力，而是由账号订阅应用过滤出来的 `app.invoke` 子动作决定的；且 auth 帧上报的不是 cube 目录，而是另一张旧能力表。** 本方案给出「单一能力真源 + 默认可对话能力 + 修掉服务端截断」的收敛路径，并把需要设备确认的部分单独列出（设备数据只用于定因，不阻塞 P0）。

---

## 1. 现象与判定口径

主终端对「能否承接远程应用会话」只有一个判定函数：`core/app_kit/lib/services/chat/complex_task_readiness.dart:117-174`。

| 状态 | 界面标签 | 触发条件（按顺序） |
| --- | --- | --- |
| `ready` | 可执行远程应用会话 | 有 `app.invoke` spec，且存在 `required` 含 `instruction`、带 `remoteSession` + `sessionResume` + `projectDirectory` 的动作 |
| `offline` | 离线 | `device.online == false` |
| `noAgent` | 执行代理未接入 | 房间里没有该设备的能力快照 |
| `appInvokeOff` | 未开放「调用应用」 | 能力清单里没有 `app.invoke` |
| `actionSpecsMissing` | 能力清单过旧 | 有 `app.invoke` 但 `actions` 为空 |
| **`instructionMissing`** | **无可对话动作** | **`actions` 非空，但没有任何动作的 `parameters.required` 包含 `instruction`**（`:140-148`） |

因此「无可对话动作」只说明一件事：**这台设备上报了 `app.invoke` 和子动作，但子动作里没有一条能接一段自然语言。** 它不是「能力没注册」，也不是「网络不通」。

---

## 2. 现状链路

### 2.1 分身有两套能力面，auth 帧用的是旧表

`lg-agent-worker/agent/lib/src/cli.dart:560-614`：

| 面 | 产物 | 用途 |
| --- | --- | --- |
| 旧能力表 | `buildCliCapabilities(...)` → `AgentCapabilities` | **auth 帧上报**（`core/runtime_core/lib/src/ws_client.dart:245` 的 `capabilitySpecs: capabilities.specs`）；聊天派发的双重白名单与执行入口 |
| cube 目录 | `buildSystemCapabilityHost(...)` → `CapabilityHost` / `CapabilityRegistry` | 能力手册、`cap docs`、远程派发前的 `remote` 暴露面判定；`unifiedDescriptorsFromLegacy` 把旧表投影进来（过渡桥，见 `cli.dart:611-613` 注释与 `capability/legacy_capability_bridge.dart`） |

结论：**主终端拿到的能力面 ≠ cube 目录**。cube 里「有这条能力」不代表主终端能派发；旧表里没注册的能力，cube 里列了也不会被执行。

### 2.2 `app.invoke` 的子动作 = 账号启用应用 ∩ 应用目录

| 宿主 | 生成点 | 过滤条件 |
| --- | --- | --- |
| 无头 worker | `lg-agent-worker/agent/lib/src/app_invoke_service.dart:45-69` | `builtinAppCatalog` 中 `_appAllowed(app.id)`；`_appAllowed` 只认 `/api/me/inventory` 的 `user_apps.enabled`（`account_inventory.dart:75-78`，注入点 `cli.dart:477`） |
| Flutter 分身回退 | `core/app_kit/lib/services/chat/bot_capabilities.dart:971-988` | `_invokeAppsForCurrentPlatform()`，其来源是 `appCatalog.subscribedApps`（`services/apps/app_catalog_store.dart:164-166`，即账号订阅清单） |

动作定义里带 `instruction` 的应用当前只有 4 个：`opencode.run` / `workbuddy.run` / `qodercn.run` / `traecli.run`（`core/app_core/lib/src/app_runtime_contract.dart`）。其余动作（`rustdesk.connect`、`deskflow.*`、`git.*`、`wrangler.*`、`server_manager.*`）都不带 `instruction`。

### 2.3 服务端清洗会二次削减子动作

`lg-server/src/room.ts` 的 `sanitizeCapabilitySpecs` / `sanitizeCapabilityActions`：

| 规则 | 常量 | 位置 | 后果 |
| --- | --- | --- | --- |
| 子动作条数上限 | `MAX_CAPABILITY_ACTION_COUNT = 12` | `:579`，截断 `:9954` | 按分身上报顺序取前 12 条；`builtin_app_snapshot.g.dart` 的应用顺序里 `server_manager`（10 条）排在 `traecli` / `workbuddy` 之前，智能应用会被挤掉 |
| 子动作 schema 上限 | `MAX_CAPABILITY_SCHEMA_LENGTH = 2000` | `:577`，处理 `:9941-9945` | 超长时把 `parameters` 整个替换成 `{}`，`required: ['instruction']` 随之丢失 → 判成 `instructionMissing` |
| 父能力 schema 超长 | 同上 | `:9888` | 整条 `app.invoke` 被丢弃 → 判成 `appInvokeOff` |

---

## 3. 根因结论

### A. 架构原因（主因）

1. **双能力真源**：cube（`core/capability_core`）是契约库，只提供描述/可用性/文档，不是上报面；上报仍走旧表。这是 `capability-unification-plan.md` 里已知的过渡态，但对「分身能不能对话」这类判定没有做兼容。
2. **「可对话」没有建模成能力**：`core/capability_core/lib/src/shared_capability_specs.dart` 里没有任何带 `instruction` 参数的能力；`runtime.run` 收的是脚本。于是「自然语言进、结果出」只能依赖外部 CLI 应用的 `app.invoke` 子动作。
3. **默认值不存在**：服务端只在用户手动 enable 时写 `user_apps`（`lg-server/src/inventory.ts:795-805`），没有「新账号/新设备默认具备」的预置；分身端也没有兜底动作。

净效果：**「分身有 cube 能力 + 网络通道」成立，但「分身默认能对话」不成立**——对话能力是账号订阅状态的函数，与分身自身的定位（替主终端在别的设备上干活）解耦失败。

### B. 实现放大器（次级）

4. 服务端 12 条截断按顺序丢弃，会把智能应用动作挤掉。
5. 子动作 schema 超 2000 字符被清成 `{}`，必填项契约丢失。
6. 分身端账号清单缓存（`account/inventory.json`）拉取失败/401 时沿用旧集合（`account_inventory.dart:220-244`），只有 `cached == null` 才 fail-open 放行全量，容易出现「主终端以为已启用、分身本地还是旧清单」。

---

## 4. 与设计定位的偏差

| 设计要求 | 现状 |
| --- | --- |
| 分身 = 主终端在异地干活，必须具备 cube 能力面 | 成立（host_api / 数据 / runtime / 工程 / app.* 都进了旧表） |
| 分身必须具备网络通道 | 成立（`role=agent` 执行连接 + `role=chat`） |
| 分身默认应能承接一段自然语言指令 | **不成立**，取决于账号启用了哪个智能应用、清单是否同步、服务端是否截断 |
| 能力面单一真源、声明即可派发 | **不成立**，auth 帧与 cube 目录两张表 |

---

## 5. 目标架构

### 5.1 单一真源

- 分身只维护一份能力目录：cube `CapabilityHost`（描述符 + 可用性 + 暴露面 + 执行器绑定）。
- auth 帧改为上报 cube 目录的可执行投影（能力 id、description、parameters、write、risk、exposures、`actions` 子动作），旧的 `AgentCapabilities` 退化为「cube 目录的本地执行器实现」，不再单独生成 spec。
- 主终端的 `complexTaskReadinessOf` 读同一份投影，不再只识别 `app.invoke` 一个 id。

### 5.2 默认可对话能力

在 cube 里新增一个默认能力（暂名 `builtin.dialog.dispatch`，或给 `app.invoke` 增加一条默认子动作），语义：

- 输入：`instruction`（必填）、可选 `engine`（智能应用 id）。
- 行为：按本机已订阅/已安装的智能应用择优执行；没有智能应用时返回结构化原因（`noDialogEngine` + 可选引擎清单），而不是让能力整体缺席。
- 默认上报，不受账号 `user_apps` 过滤；账号清单只决定「能选哪些引擎」，不决定「有没有对话能力」。
- 声明 `remoteSession` / `sessionResume` / `projectDirectory` 交由引擎适配器补齐；主终端就绪判定改为「存在可对话动作」而不是「存在 `app.invoke` 且子动作带 instruction」。

同时保留现有 `app.invoke` 语义：具体引擎动作继续作为子动作暴露，供模型精确选择。

### 5.3 上限与截断

- 子动作按「应用」分组截断，而不是全局按顺序取 12 条；至少保证「带 `instruction` 的动作」在预算内优先保留。
- schema 超限时优先压缩非必填字段（`description` / `maxLength`），保留 `required` 与类型；无法压缩才降级，并打日志。
- 分身端在上报前对子动作排序：带 `instruction` → `remoteSession` → 其余，减少被截断影响。

### 5.4 账号清单的降级

- 清单拉取失败、401、404 时明确上报 `inventoryStale: true`（设备档案字段），主终端提示「清单未同步」而不是「无可对话动作」。
- 缓存超过阈值（建议 24h）时按 fail-open 处理（与 `cached == null` 一致）。

---

## 6. 实施阶段与落点

### P0 最小修复（可独立上线，1~2 天）

| 项 | 落点 | 说明 |
| --- | --- | --- |
| 修子动作截断 | `lg-server/src/room.ts:9921-9959` | 按应用分组、优先保留带 `instruction` 的动作；补单测 |
| 修 schema 清空 | `lg-server/src/room.ts:9941-9945` | 先压缩可选字段，保留 `required`；补单测 |
| 上报子动作排序 | `lg-agent-worker/agent/lib/src/app_invoke_service.dart:45-64`；`core/app_kit/lib/services/chat/bot_capabilities.dart:971-988` | 带 `instruction` 的排前 |
| 就绪文案补诊断 | `core/app_kit/lib/services/chat/complex_task_readiness.dart` | 「无可对话动作」展开为「已上报 N 个动作，其中 X 个应用无文本输入」 |

### P1 默认对话能力（3~5 天）

| 项 | 落点 |
| --- | --- |
| cube 新增默认对话 spec（含 `instruction`、`remoteSession` 等标志） | `core/capability_core/lib/src/shared_capability_specs.dart` + `capability_catalog.dart` |
| daemon 注册默认对话能力与执行器（择优选择智能应用） | `lg-agent-worker/agent/lib/src/app_capability.dart`、`app_invoke_service.dart`、`capability/app_plugin_descriptors.dart` |
| Flutter 分身回退路径同源实现 | `core/app_kit/lib/services/chat/bot_capabilities.dart` |
| 就绪判定改为「存在可对话动作」，不再绑定 `app.invoke` | `complex_task_readiness.dart`、`desktop/lib/screens/topics_page.dart`（候选与空态文案） |
| 主终端解析提示词同步新能力 | `core/bot_parser/lib/src/prompts.dart`、`lg-server/src/room.ts` 的 `capabilitySpecsFor` |

### P2 能力真源统一（协议 v2，1~2 周）

| 项 | 落点 |
| --- | --- |
| 能力目录新增 `projectionForRemote()`：把 cube 描述符投影成 auth 帧结构 | `core/capability_core` |
| auth 帧改由 cube 目录生成，旧表只保留执行器 | `core/runtime_core/lib/src/ws_client.dart`、`protocol.dart`；`lg-agent-worker/agent/lib/src/runtime.dart` |
| 删除 `legacy_capability_bridge.dart` 与 Flutter 侧 `BotCapabilities.specs` 的第二份 spec 组装 | `lg-agent-worker/agent/lib/src/capability/legacy_capability_bridge.dart`、`core/app_kit/lib/services/chat/bot_capabilities.dart:606-628` |
| 服务端按 canonical id 透传，不再出现「旧 id 白名单 / 新目录」双份判定 | `lg-server/src/room.ts` |

### P3 账号清单与默认值（与 P1 并行）

| 项 | 落点 |
| --- | --- |
| 新账号默认启用智能应用（或明确默认不启用但提供「一键启用对话引擎」） | `lg-server/src/inventory.ts`、`lg-server/src/accounts.ts` |
| 清单陈旧标记 `inventoryStale` | `lg-agent-worker/agent/lib/src/account_inventory.dart`、设备档案上报、主终端终端详情 |
| 分身端缓存过期 fail-open | 同上 |

---

## 7. 验收标准

1. 主终端能看到该设备 `app.invoke` 子动作数量与其中带 `instruction` 的数量（诊断可见）。
2. mac-mini-2 在「未订阅任何智能应用」时，界面显示「未启用对话引擎 + 一键启用」，而不是「无可对话动作」。
3. 账号启用 opencode（或 workbuddy/qodercn/traecli）后，同账号任意分身无需重启即可回到「可执行远程应用会话」。
4. 应用目录动作总数超过 20 条时，智能应用动作仍在服务端下发结果里（不被 12 条上限挤掉）。
5. `opencode.run` 等长 schema 动作下发后 `required` 仍包含 `instruction`。
6. 单测：`lg-server` 的 `sanitizeCapabilityActions` 新增用例；`capability_core` 默认对话 spec 的 parity 用例；`bot_capabilities_test.dart` 的 240 字预算用例继续通过；`complex_task_readiness_test.dart` 覆盖新判定。

---

## 8. mac-mini-2 现场确认清单（只定因，不阻塞 P0）

在 mac-mini-2 上执行：

```bash
# 1) cube 目录：确认分身确实有 app.* / os.* / runtime.* 能力
dobuilder-agent cap list --json | jq '.capabilities[] | {id, available, exposures}'

# 2) 账号清单缓存：确认启用了哪些应用
cat ~/.dobuilder-agent/account/inventory.json | jq '.apps'

# 3) 服务端真值：确认账号启用了哪些应用（会覆盖缓存）
#    在主终端用同账号请求 /api/me/inventory，或看主终端「应用」页已订阅列表
```

判定表：

| 观察 | 结论 | 优先修 |
| --- | --- | --- |
| `inventory.json` 里 `apps` 为空 | 分身能力面被账号清单清空 | P3 + P1（默认能力兜底） |
| `apps` 里只有 rustdesk/deskflow/git 等、没有 opencode/workbuddy/qodercn/traecli | 当前就是「无对话引擎」 | P1（默认能力 + 明确文案） |
| `apps` 里有智能应用 | 问题在 P0：服务端截断或 schema 清空 | P0 |
| `cap list` 里没有 `app.*` | 分身产物过旧或能力装配分支不对 | 先升级分身产物再复测 |

> 前三行都不影响 P0 的两处服务端修复；P0 可以先做，设备数据用于选择 P1 的默认引擎策略。

---

## 9. 风险与回滚

- **P0** 只改服务端清洗与上报排序，风险低；截断策略变化会让主终端看到更多子动作，需要确认解析提示词长度预算（`capabilitySpecsFor` 的 240 字截断仍按条生效）。
- **P1** 新增默认对话能力会改变「哪些能力可被远程派发」，必须套用 `CapabilityHost.exposureBlockReason` 的 `remote` 白名单，写操作仍进 `BotWritePolicy.alwaysConfirmActionIds`，不允许默认放行外部进程执行。
- **P2** 协议 v2 需要两端同时升级；旧分身按旧表上报时主终端保留兼容读取（能力 id 别名表），否则会出现「升级主终端后旧分身不可派发」。
- 回滚：P1 用一个开关（`dialog.defaultEngine.enabled`）控制默认对话能力是否上报；关闭即回到当前行为。已实现：daemon `AgentConfig.dialogDefaultEngineEnabled`（`config.json` + 控制面 `settings.set`）、Flutter 分身回退 `BotCapabilitySettings.dialogDefaultEngineKey`（`chat/bot_capabilities.json`，`forceAll` 亦尊重显式关闭）。

---

## 10. 未决问题

1. 默认对话能力的 id 用 `builtin.dialog.dispatch`（新能力）还是给 `app.invoke` 加默认子动作（改动更小，但语义更含糊）？**已决（2026-12-24）：采用 B 形态（`app.invoke` 默认子动作 `dialog.dispatch`）**——A 需要改 `chat_core` 协议模型与服务端派发映射且 `topics_page.dart` 候选链路强依赖 `appId:actionId` 两层级，属 P2 范畴；B 完全复用现有协议与 UI，服务端只需 P0 两处清洗修复。
2. 新账号是否默认启用智能应用？如果默认启用，`user_apps` 需要服务端 seed + 审计记录。
3. P1 是否要求「没有智能应用时也能对话」（例如让 worker 用本机 shell 执行只读指令），还是只做「明确提示 + 一键启用」？前者涉及安全边界，建议另行立项。

## 11. P2 / P3 实施记录（2026-12-24）

按「一步到位删旧表」策略落地协议 v2：

- **canonical id 单一真源**：`core/capability_core/lib/src/canonical_capability_ids.dart` 收口旧聊天 id → canonical id 映射（含 `data.*` / `runtime.*` / `device.*` / `os.*` / `builtin.*`）；`runtime_core` 的 `AgentCapabilities` 在注册、查找、执行与 spec 输出时统一归一。
- **cube 投影 auth 帧**：新增 `CapabilityHost` 的 `projectCapabilitiesForRemote()`（`core/capability_core/lib/src/remote_projection.dart`）；worker 的 `buildSystemCapabilityHost(agentCapabilities: ...)` 把旧表执行器以 canonical id 注册进同一份 cube 目录，`agent/lib/src/cli.dart` 每次握手现算投影（含 `app.invoke` 动态子动作与紧凑索引），`AgentWsClient` 由 `capabilityProjectionProvider` 生成 auth 帧。删除 `legacy_capability_bridge.dart` 与桌面端 `BotCapabilities.specs` 的第二份 spec 组装。
- **P3 清单陈旧与默认引擎**：`AccountInventoryClient` 增加 `isStale` / `shouldFailOpen`（拉取失败、401/404 或缓存超 24h）；auth 帧上报 `inventoryStale`，服务端 `device_bots.inventory_stale` 落库并在 `device_status` 的 `reasons` 里输出「账号清单未同步」；`createUser` 为新账号 seed `opencode` / `qodercn` / `traecli` / `workbuddy` 并记审计日志。
- **兼容边界**：协议 v2 要求主终端与执行分身同步升级；未升级的旧分身仍按旧 id 上报，升级后的服务端不再做旧 id 别名映射，旧分身需先升级 worker 才能继续派发。

## 12. 就绪判定收口与「默认对话已关闭」（2026-12-25）

- **承载面单一常量**：`core/app_kit/lib/services/chat/complex_task_readiness.dart` 新增 `kDialogueCarrierCapabilityIds` 与 `dialogueCarrierSpecsOf()`，就绪判定与 `remoteAppSessionActionsOf()` 不再各自硬编码 `app.invoke`。新增承载能力时只改这一处，且必须同时补派发路径（服务端远程应用会话只接受 `app.invoke` 的子动作）。
- **专属就绪态**：新增 `ComplexTaskReadiness.dialogDisabled`（标签「默认对话已关闭」）。触发条件是上报了对话承载能力但没有任何带 `instruction` 的动作，且分身显式关闭了默认对话子动作；旧分身/旧服务端不上报该字段时按开启处理，仍显示原来的「无可对话动作」。
- **wire / 落库**：auth 帧新增 `device.dialogDefaultEngineEnabled`（`runtime_core/protocol.dart`、`ws_client.dart`），worker 由 `AgentConfig.dialogDefaultEngineEnabled` 提供，Flutter 分身随 `device_profile` 上报；`lg-server` 新增 `device_bots.dialog_default_engine`（`ensureColumn`，默认 1；老客户端不带字段时保留上次值）并在 `device_status` 下发 `dialogDefaultEngineEnabled`；`chat_core` 的 `ChatDeviceStatus` 增加同名字段（缺省 true）。
- **提示词跟随回滚开关**：worker `agent/lib/src/app_capability.dart` 的 `_invokeParameters` 在开关关闭时不再把 `dialog` 列进 `app` 枚举，避免模型选中一个必然被拒的动作（Flutter 侧原本就已跟随开关）。
- **测试**：`desktop/test/complex_task_readiness_test.dart` 增加「关闭默认对话」两例；`runtime_core/test/protocol_test.dart` 断言新字段；worker `agent/test/app_capability_test.dart` 断言枚举跟随开关。
