# 内置模块：写能力、触发范围与账号同步方案

> 状态：实施中（2026-12-18 起；进度见 §8，待评审项不变）
> 范围：侧栏「内置模块」三项——提醒中心、任务中心、数据大盘
> 关联：[capability-module-plan.md](./capability-module-plan.md)、
> [device-task-snapshot.md](./device-task-snapshot.md)、
> [account-server-feasibility.md](./account-server-feasibility.md)、
> [ui-conventions.md](./ui-conventions.md)

> 修订（2026-12-18 21:00）：拍板**任务定义纯本机**——不进账号同步，也不进加密备份
> （`automation_tasks.json` 不加进 `backup_scanner.dart`）；换机 / 重装后按需重建。
>
> 修订（2026-12-18 20:40）：撤回「计划任务定义 / 脚本随账号同步」。
> 任务定义（含脚本、能力、httpHosts）**归设备级，不同步**；账号级只同步真正跨设备同义的
> 数据（提醒、条件提醒规则、大盘面板配置）。原「E2EE 同步脚本」与 `localPaused` 拆分
> 随之取消（见 §1、§3.2、§4）。

## 0. 已定口径

1. 分组名「内置模块」（已改；内部 id `NavSectionGroup.builtin` 不变）。
2. 定位：CLI 优先、能力在 cube 声明（`builtin.*`）、数据面在纯 Dart 内核；
   UI 与 CLI 是同一内核的两个前端，不各写一套读写逻辑。
3. 数据以账号为维度同步，换设备还在；未登录完整可用（本地优先、不做启动门禁）。
   同步范围按「跨设备是否同义」判定（§1）：提醒、条件规则、大盘面板配置同步；
   **计划任务定义与脚本、执行记录不同步，也不进加密备份（纯本机）**。
4. 关闭任务 = ①本机停用计划任务 ②取消本机运行中的执行；**不删除记录**；
   两者都只能作用于本机，不能操作别的终端的任务。
5. 触发范围 `runOn`：默认一台设备，可设为全部。适用于账号级到点事项（提醒、条件提醒规则）。
6. 提醒 / 任务分工（已确认，与同步解耦，可先做）：任务中心去掉「计划中」桶
   （`TaskBucket.planned`，生产代码从未写入 pending 记录）；提醒触发的
   `TaskRecordSource.reminder` 不再出现在任务中心主列表（折叠到系统后台或不再写入）。

## 1. 数据归属与同步边界

一句话：**整文件不同步，按字段分三层**——账号级走配置镜像（本地权威 + outbox +
revision + LWW + 墓碑，沿用 account-server-feasibility 的 Option B）；设备级不出本机；
本机派生的不参与。

| 数据 | 现位置 | 层级 | 策略 |
| --- | --- | --- | --- |
| 提醒定义（文案、scheduledAt、remindDaily、kind、delivery） | `<data>/reminders/reminders.json`（`ReminderStore` / `ReminderCenter`） | 账号级 | 同步；按 id LWW，删除写墓碑；`delivery` 为空表示跟随本机全局默认 |
| 提醒状态 `pending → done` | 同上 `status` | 账号级（单调） | 同步；`done` 不可被旧 `pending` 覆盖（§1.2）；附 `ackedAt/ackedBy` |
| 条件提醒规则定义 | 与提醒同存 `<data>/reminders/reminders.json`（`kind=condition`） | 账号级 | 随提醒同步；本机缺数据源或平台能力时显示「本机不可用」，不静默触发 |
| 条件提醒运行态（phase / 最近触发 / 待确认事件） | `dashboard_rules.json` | 设备级 | 不同步，按设备各自维护 |
| 数据大盘面板配置（选择/排序/顶部槽位） | `<data>/modules/<accountId>/dashboard_panels.json`（`DashboardPanelStore`） | 账号级 | 同步（P3 补齐）；单条记录 `home_panels` 整份 LWW |
| 提醒触发事实（哪台设备触发、通知结果） | 运行期 | 设备级 | 不同步 |
| 已完成提醒历史（`done`） | 同上 reminders 文件 | 低优先级 | v1 不同步（或只留本机最近 N 条），避免历史互顶与无用流量 |
| **计划任务定义**（id/name/script/trigger/httpHosts/capabilities/enabled） | `<data>/automation_tasks.json` | **设备级** | **不同步、不进备份**（§4）；脚本绑定本机能力/应用/路径，换台设备本来就跑不了 |
| 调度状态 `lastRunAt / nextRunAt` | 同上记录 | 设备级 | 不同步，本机按定义重算 |
| 任务执行记录（runId、artifactPath、logPath、commit 指纹） | `TaskCenterService` / `TaskRecordDatabase` | 设备级 | **不同步**；跨设备查状态走设备快照 |
| 运行实例、取消句柄、进度 | 进程内存（新登记表 §3.3） | 设备级 | 不同步 |
| 数据大盘指标、采集结果、`dashboard/snapshot.json` | 各数据源 / 快照 | 本机派生 | 不同步，各设备现采 |
| 机器人 / AI / 第三方凭据 | 凭据库 | — | 永不同步（沿用既有结论） |

明确**不同步**的还有：日志、`tasks/snapshot.json`、`dashboard/snapshot.json`、
脚本运行产物、工程内容。跨设备**只读**查看某台设备的任务（定义 + 执行记录）继续走
已有设备快照 / 终端通道（`tasks/snapshot.json`、`tasks.list`、设备档案），不靠同步。

### 1.1 未登录 / 账号隔离

账号级文件按账号分目录：`<data>/modules/<accountId>/…`；**未登录沿用数据目录本身**
（`<data>/reminders/`、`<data>/dashboard_rules.json`），不新建 `modules/local`：
历史数据本来就在根目录，这样升级零迁移、CLI / daemon 未登录照旧可用。模块统一经
`moduleDataRoot()`（`reminder_core`，读 `<data>/account/session.json` 的 `user.id`）
取根目录，不各自拼路径（涉及 `reminders/`、条件规则 `dashboard_rules.json`、数据大盘
面板配置 `dashboard_panels.json`；任务数据不参与，保持原位）。

- 首次登录：提示「将本机现有提醒并入此账号」（按 id 合并，账号已有的不覆盖；旧的
  无 `runOn` 提醒绑到当前设备避免多端重复弹）；每账号问一次；不并入则原样留在未登录
  位置（可匿名可见）。已并入后未登录仍能看到原数据（复制合并，不移动）。
- 退出登录：切回未登录位置；A 账号的文件在 `modules/A`，不暴露给 B。
- 本地优先不变：未登录、离线都读写当前 `moduleDataRoot()`，同步后台走 outbox。
- 加密备份扫描同时覆盖未登录位置与 `modules/*/reminders/reminders.json`，登录后不漏。
- 无界面 worker（CLI / daemon）没有账号登录态：本地用实例目录本身（`<实例>/reminders/`），
  同步用配对得到的终端凭据（`x-terminal-id` + `x-terminal-token`），服务端按终端归属
  解析到账号；首次启动在实例目录生成 `device.json`（与主力端同格式 `dev_<hex>`）作为
  本机 `runOn` 与同步 LWW 的 deviceId。

### 1.2 合并规则

- 定义类：记录级 LWW，`updatedAt`（毫秒）+ `deviceId` 字典序决胜；删除写墓碑保留 30 天。
- 提醒状态：`done` 是单调位——`pending` 不能覆盖 `done`，否则旧设备同步回来会把
  已确认提醒复活。`ack` 是唯一单向迁移。
- 提醒重复触发：沿用「先落 `notifiedAt` 再弹通知」的既有顺序 + 同步收敛；
  `runOn=all` 时仍有极小重复窗口（§2）。

## 2. `runOn` 触发范围

适用于账号级到点事项（提醒定义、条件提醒规则），形状共用：

```json
"runOn": { "scope": "one", "deviceId": "dev_abc123" }
"runOn": { "scope": "all" }
```

- `scope`: `one`（默认）| `all`；`one` 必带 `deviceId`，取 `<data>/device.json`
  （`DeviceIdentityService`，`dev_<hex>`）。
- 创建时默认 `{"scope":"one","deviceId":"<本机 deviceId>"}`，即创建它的终端。
- 触发判定（调度器入口）：`scope == all || deviceId == 本机 deviceId`；不满足直接
  跳过，**不记跳过记录、不补跑**（离线期间错过的时刻作废）。
- 字段随定义同步；被解绑的设备立即停止触发。
- `builtin.reminder.create` 增加可选 `runOn` 参数（缺省按上规则），返回的 reminder 带 `runOn`。
- `all` 的告知义务：提醒设为 `all` 表示多台设备都会到点处理，靠状态同步去重但存在
  并发窗口可能多弹一次；UI 选 `all` 时直接写出这句提示。
- **计划任务没有 `runOn`**：定义只存在于创建它的设备，天然只在本机触发；要别的设备也跑，
  就在那台设备上建，或走「下发任务」（§4）。

提醒默认绑定创建它的设备，与「通过 CLI 让 mac mini 分身添加提醒」一致：mac mini 到点
触发、经 `ProcessChatNotifier` / 通知投递；定义同时随账号同步，主终端提醒中心也能看到
这条待确认项。若想让提醒只在桌面端弹，显式传 `runOn: {"scope":"all"}` 或指定设备。

## 3. 关闭任务：本机停用 + 本机取消

### 3.1 两种关闭

| 动作 | 能力（新增） | 写什么 | 不写 / 不动 | 作用范围 |
| --- | --- | --- | --- | --- |
| 本机停用 / 恢复计划任务 | `builtin.tasks.disable` / `builtin.tasks.enable` | 本机定义的 `enabled` | 脚本、历史记录、其他设备 | 仅本机 |
| 取消运行中的执行 | `builtin.tasks.cancel` | 本机运行实例 → 终态 `cancelled` | 任务定义、其他历史记录、其他终端的运行 | 仅本机 |

**不提供**「移除记录」能力（不做 `tasks.remove` / `tasks.dismiss`）：记录是历史，保留。

### 3.2 作用域为什么天然是本机

任务定义不参与账号同步，`automation_tasks.json` 只存在于本机；`disable/enable` 直接改
本机定义的 `enabled`，与任务面板现有 toggle（`upsertTask(enabled: !enabled)`，
`automation_task_panel.dart:57`）一致，不存在跨设备传播。原先设想的 `localPaused`
拆分随「任务定义同步」一起撤回，不引入新字段。

- `enable` 针对本机不存在或已删除的任务 id：返回 `failed` + 「找不到任务」，不新建空记录。
- `disable` 后保留定义与历史；`nextRunAt` 清空、调度器跳过；再次 `enable` 按当前时间重算下次触发（不补跑）。
- 取消见 §3.3，同样只查本机登记表。

### 3.3 取消运行中的执行

**只在本机持有运行实例的宿主进程内成立**。新增进程内登记表（纯 Dart）：

```
RunRegistry.register(runId, {recordId, definitionId, source, cancel})
RunRegistry.cancel(runId) -> accepted / notFound / notCancelable
RunRegistry.canCancel(runId)
```

- 取消先置 `TaskStatus.stopping` → 调 `cancel()` → 引擎 / 进程收尾时
  `completeRun(cancelled)`；收尾前状态为 `stopping`（运行态已有该枚举）。
- 任务快照 `TaskEntry.cancelable` 不再恒 false：
  `kind=record && status.isActive && RunRegistry.canCancel(runId)`；
  字段集合不变（`test/task_contract_parity_test.dart` 不增字段）。
- 支持取消的对象：
  - 进程型（工程构建脚本、安装类子进程）：结束进程树。
  - QuickJS 脚本任务：当前 `flutter_qjs_next` 锁在 1.5.2，`evaluate` 无外部中断入口；
    1.6.0 已提供 `JsInterruptHandle` / `IsolateQjs.interrupt()` 与
    `JsInterruptReason.cancelled`。需升级依赖并让 `QuickJsAutomationEngine` 持有中断
    句柄（升级与回归单列一步）。
  - 未登记句柄的运行（提醒、备份等）→ 返回 `failed` + 明确文案
    「当前运行不支持中断」，不假装成功。
- **跨进程限制**：运行实例在哪个进程，取消就只能在哪个进程生效。
  `dobuilder-agent cap invoke` 已优先经控制面 socket 路由到运行中的 daemon
  （`agent/lib/src/cli.dart` `_capInvoke`），daemon 作为宿主时成立；daemon 不在、
  退化为 CLI 本地一次性进程时，看不到界面进程里的运行实例，应返回明确失败
  （「未找到本机可取消的运行：它可能在其他宿主进程中」）。Flutter 主终端由界面内
  调用或云端派发即命中同进程；给 Flutter 宿主补控制面列为后续项。
- 归属校验：`cancel` 只查本机登记表；别的设备的 `runId` 天然查不到，也不得经远端
  接口去取消别的终端运行。

### 3.4 能力形状（spec 在 `capability_core`，执行在 `module_core`）

| 能力 | 参数 | 成功返回 | 主要错误 |
| --- | --- | --- | --- |
| `builtin.tasks.disable` | `id`（任务定义 id） | `{id, enabled:false, nextRunAt:null, scope:"device"}` | `invalid_arguments` / `not_installed` / `confirmation_required` / `denied` / `failed` |
| `builtin.tasks.enable` | `id` | `{id, enabled:true, nextRunAt:"ISO", scope:"device"}` | 同上 |
| `builtin.tasks.cancel` | `runId` 或 `taskId` 二选一（`taskId` 取本机该定义当前运行；0 条返回 `failed` 说明无运行，>1 条返回 `invalid_arguments` 要求用 `runId`） | `{runId, recordId, state:"stopping"}`（随后记录转 `cancelled`） | `invalid_arguments` / `not_installed` / `confirmation_required` / `denied` / `failed`（本机无此运行或不支持中断） |

三者 `write: true`、`approval: localOrServer`、`exposures: cli/remote/ui`、
`platforms: windows/macos/linux`，与 `builtin.reminder.*` 写能力同款；成功返回带
`scope:"device"`，让调用方一眼看到「只影响本机」。

### 3.5 分层落点

现在 `builtin.tasks.records` 在 daemon 读 `<data>/tasks/snapshot.json`
（`FileModuleBackends`），在 Flutter 走 `FlutterModuleBackends`
（`BotCapabilities` 里 `_moduleCapabilities = ModuleCapabilityService(
FlutterModuleBackends(reminders: reminderService))`）。写能力要两边都能用，先做一次下沉：

1. `AutomationTask` 定义模型 + `AutomationTaskStore` 从 `packages/app_kit` 下沉到纯 Dart 包
   （建议 `task_core`；`app_kit` 留 `export` 转发，守住包边界）。
2. `ModuleBackends` 增加 `setTaskEnabled(id, enabled)` / `cancelTaskRun(...)`；
   参数校验与错误映射只在 `module_core` 做一次；`FileModuleBackends`（CLI / daemon）
   与 `FlutterModuleBackends`（主终端、Flutter 分身）分别实现，共用同一定义文件与 `RunRegistry`。
3. `RunRegistry` 放纯 Dart 包导出的单例，按宿主进程天然隔离。
4. `dobuilder-agent-worker/` 是独立仓库，`packages/*` 由 `.sync-source` 同步；
   下沉后需同步两仓并通过各自门禁；新增 spec 后按 `dobuilder-agent cap docs` 重新生成
   `doc/capabilities.generated.md`（CI 守漂移）。

## 4. 脚本与任务定义不上行

原方案曾写「脚本是用户资产，必须随账号同步，并需 E2EE 信封」——**撤回**。
按已拍板的场景（CLI 在 mac mini 上建提醒；任务结束后关闭任务；账号级数据换设备还在），
没有一个需要把脚本传到别的设备。唯一会让脚本跨设备出现的三种情况，各有更合适的通道：

| 想要的效果 | 是否需要同步脚本 | 更合适的做法 |
| --- | --- | --- |
| 在 A 写脚本，指定 B 定时跑（跨设备编排） | 否 | 这是「下发任务」而非配置镜像：A 生成脚本 → 目标 B 确认脚本与能力 → 落到 B 本机定义。可复用已有派发/确认链路，且 B 必须在场确认，不静默落地 |
| `runOn=all` 同一脚本多设备各跑一次 | 否 | 任务定义设备级后不存在「同一定义多端跑」；需要就在各设备分别建，或分别下发 |
| 换机 / 重装后任务还在 | 否 | **已拍板不做**：任务定义只存在于本机，不上行账号同步，也不纳入加密备份；换机 / 重装后需重建任务，脚本由用户自存 |

因此在当前范围里：`automation_tasks.json` **纯本机**——不进账号同步，也不进加密备份
扫描（`backup_scanner.dart` 保持现状），脚本没有任何上行通道，不需要 E2EE 信封，
也不存在「同步层漏剥明文」的风险。若将来真要做「主终端集中编排多设备」，
按上表第一行走独立的「任务下发」设计（目标设备确认、脚本不落服务端明文），而不是
把任务塞进账号配置镜像。

## 5. 实施顺序

- **P0 拆分前置（与同步解耦，先做）**：任务中心去 `planned` 桶；过滤 `reminder` 来源
  记录；纯 Dart 下沉 `AutomationTask` / `AutomationTaskStore`；三个 spec + cube 能力；
  `runOn` 字段与触发判定（仅提醒 / 条件规则）。
- **P1 取消可用**：`RunRegistry` + 进程型取消 + `cancelable` 进快照；QuickJS 升 1.6.0
  接中断句柄（单独回归，不随 P0 一起升）。
- **P2 数据分层**：`moduleDataRoot()` 按账号分目录（提醒 / 大盘配置）+ 首次登录并入
  提醒的提示 + 登出隔离；`FileModuleBackends` 写面在 daemon / CLI 落地；两仓同步发布。
- **P3 账号同步**：范围表落地；提醒定义 / 状态、条件规则、大盘面板配置同步；
  LWW + 墓碑 + 提醒 ack 单调；`runOn` 随定义同步。
- **P4 后续**：数据大盘其余写面（槽位 / 规则 CRUD 的 CLI 能力；面板选择与顺序已随 P3
  迁出并同步）；提醒历史低优先级同步（如需要）；任务下发（若要做跨设备编排）；
  Flutter 宿主控制面。

> 已拍板：任务定义纯本机，不纳入账号同步，也不纳入加密备份。

## 6. 验收

- `builtin.tasks.disable` 后：本机 `nextRunAt` 清空、不再触发，定义与历史保留；
  别的设备看不到也改不到这条任务（定义不同步）。
- `builtin.tasks.enable` 对不存在 / 已删除的 id 明确失败，不改任何文件；
  对已存在任务启用后按当前时间重算 `nextRunAt`，不补跑离线时段。
- `builtin.tasks.cancel`：本机运行任务记录经历 `stopping` → `cancelled`，历史留存；
  别的设备 / 不存在的 `runId` 返回失败；不支持中断的运行返回明确文案。
- 快照 `cancelable`：可取消的在跑运行为 true，其余 false；契约字段集合不变。
- 同步：只有提醒（定义 + 状态）、条件规则、大盘面板配置上行；任务定义 / 脚本 /
  执行记录 / 快照 / 日志不在同步内容里；提醒 `done` 不被旧 `pending` 复活；墓碑生效。
- 未登录：能力与现在一致，不要求先登录；登录后首次并入提醒有提示；切账号不串数据。
- 门禁：`dart format` + `dart analyze` + `dart test`（`module_core` / `task_core` /
  `capability_core`）+ 架构门禁 + 契约测试 + 能力文档 `--check`。

## 7. 待拍板

1. 跨设备编排（在 A 写脚本让 B 定时跑）是否要做：要做则单列「任务下发」设计，
   不在本轮；不做则任务只在创建它的设备存在。
2. 已完成提醒历史：不同步，还是只同步最近 N 条摘要。
3. Flutter 宿主是否补本地控制面（让 `cap invoke` 能命中界面进程的取消 / 运行态）。
4. ~~数据大盘面板配置是否与提醒同批同步~~：已拍板（同批同步）并落地，见 §8。

## 8. 实施进展

- [x] **P0-a 提醒 / 任务分工**（`f02db1fa`）：移除 `TaskBucket.planned`（两段：进行中 /
  已完成，`pending` 归进行中）；提醒调度任务 `record: false` 不再写任务记录；
  `TaskCenterService` 按口径过滤 `reminder` 来源记录（含历史遗留），UI、设备快照与
  `tasks/snapshot.json` 一致；任务页文案更新。
- [x] **P0-b 任务定义下沉**（`b47485ff`）：`AutomationTask` / `AutomationTrigger` /
  `TaskDefinition` / `AutomationTaskStore` 移入 `task_core`（纯 Dart）；定义层 `TaskKind`
  更名 `TaskDefinitionKind`；Store 改为必传 `rootDirectory` + 可注入告警回调。
- [x] **P0-c（上）任务启停能力**（`9ae8bb23`）：`builtin.tasks.disable` / `enable` spec +
  cube 执行器；`FileModuleBackends` 改 `automation_tasks.json`，`FlutterModuleBackends`
  走调度器 `upsertTask`；停用清空 `nextRunAt`，启用按当前时间重算不补跑。
- [x] **P0-c（下）`builtin.tasks.cancel`**（`c999ee3c`）：`task_core` 新增进程内
  `RunRegistry`；cube 增加 `builtin.tasks.cancel`（runId / taskId 二选一，写确认，
  返回 `stopping` 与 `scope=device`）；找不到 / 不支持中断 / 跨进程均明确失败。
- [x] **P0-d `runOn`**（`c999ee3c`）：`reminder_core` 新增 `RunOn`（`one(deviceId)` /
  `all`）；提醒定义与条件提醒规则持久化该字段，新建默认绑定 `device.json` 的设备 id；
  提醒调度、启动补偿、`nextTriggers`、条件规则评估均跳过非本机项且不补跑；
  `builtin.reminder.create` 支持 `runOn` 入参，两个模块后端提供 `localDeviceId()`。
- [x] **P0-d 编辑界面触发范围**：提醒弹窗新增「所有设备都提醒」开关（选中时给出
  「可能重复弹一次」提示），提醒列表行标出「全部设备」；条件规则编辑器新增
  「所有设备都触发」开关；`updateReminder` 支持更新 `runOn`（不传保留原值）。
  编辑绑定在另一台设备的提醒时给出「本机不会触发」提示，保存保留原绑定（除非显式
  打开全部设备）；条件规则编辑器同样提示且保留原绑定。
- [x] **P1 取消可用（进程型）**（`c999ee3c`）：快捷入口 / 工程脚本 / 远程构建登记可取消
  句柄，取消先转 `stopping` 再收尾为 `cancelled`；任务快照 `cancelable` 由
  `RunRegistry.canCancel` 判定（契约字段集合不变）；自动化脚本任务登记为不可取消。
  遗留：QuickJS 仍锁 1.5.2，脚本任务外部中断需升级到 1.6.0 接中断句柄（单列一步）；
  daemon 仓的提醒调度若要遵守 `runOn`，需同步 `packages/*` 后在 daemon 侧读 device.json。
- [x] **P2 数据分层（存储隔离）**：`reminder_core` 新增 `moduleDataRoot()` /
  `readAccountId()`；未登录沿用数据目录、登录后 `modules/<accountId>/`；
  `ReminderStore.defaultFile`、`FileModuleBackends`、提醒迁移标记、规则存储均按账号
  根目录解析；登录 / 登出 / 切换账号时界面重开提醒仓储并重载条件规则；首次登录提示
  「把本机提醒并入当前账号」（按 id 合并、无 `runOn` 绑当前设备、每账号一次）；
  备份扫描兼容 `modules/*/reminders/reminders.json`。
  遗留：数据大盘面板配置已由 P3 迁出 `config.json`；daemon / CLI 已自动跟随
  `session.json`，但 worker 仓需同步 `packages/reminder_core`、`module_core` 后发布。
- [x] **P3 账号同步（配置镜像）**：
  - 服务端：迁移 `0030_user_modules.sql`（`user_module_records` / `user_module_state`）
    + `server/src/module_sync.ts`：`GET /api/modules/<module>` 全量快照、
    `POST /api/modules/<module>/sync` 提交变更并返回 `since` 之后的合并结果；身份接受
    账号会话 Bearer 或终端凭据（`x-terminal-id` + `x-terminal-token`，按终端归属解析
    并校验账号为 active）；模块白名单 `reminders` / `attention_rules` / `dashboard_panels`；记录级 LWW
    （`updatedAt` 毫秒，相同则 `deviceId` 字典序大）、墓碑 30 天、提醒 `done` 单调
    （较新的 `pending` 不能把已确认提醒复活）、单条 payload ≤ 64KB / 每次 ≤ 200 条 /
    每模块 ≤ 1000 条。
  - 纯 Dart 内核（`module_core`，Flutter 与 worker 共用同一份）：
    - `config_sync.dart`：状态式账本 `SyncLedger`（内容摘要 + LWW 时钟 + 墓碑，等价
      outbox），`prepareSync` 对比本地得出变更与单调递增时间戳，`applySyncResponse`
      落地远端合并结果并识别「请求在途期间本地又改」的冲突（保留本地、下一轮重推）。
    - `module_sync_client.dart` / `module_sync_ledger_store.dart` / `module_sync_engine.dart`：
      HTTP 客户端（账号 Bearer 或终端凭据二选一）、账本落盘
      （`<模块根>/sync/<module>.json`，不进加密备份）与串行同步循环（定时拉取、本地
      变更只推不拉、冲突 2 秒补一轮）；适配表（读本地记录 / 落回并通知前端）由前端注入。
    - `local_device_id.dart`：读取 / 首次生成 `<data>/device.json`，供 CLI / daemon 与
      `FileModuleBackends.localDeviceId()` 共用。
    - 条件提醒模型与存储下沉：`attention_rule.dart`（规则 / 状态 / 投递方式）、
      `attention_event.dart`、`attention_rule_store.dart`（`dashboard_rules.json`，
      出错回调由前端注入）——app_kit 原文件改为带 `library;` 的转发入口。
    - `module_sync_adapters.dart`：提醒与条件规则的本地读写适配器
      （`remindersSyncAdapter` / `attentionRulesSyncAdapter`），主终端与 worker 共用；
      条件规则合并保留仍存在规则的运行状态 / 待确认事件，不改写其内容。
  - 主终端（Flutter）：`app_kit/lib/services/module_sync/module_sync_service.dart` 只保留
    账号会话与落地回调（重排提醒调度 / `AttentionRuleService.applySyncedRules` 保留未变
    规则的本地状态 / 待确认事件）。在 `lib/app.dart` 接入：登录 / 切账号 / 切数据目录后
    立即同步、每 3 分钟拉取、提醒与规则变更防抖 2 秒只推本地变更；未登录 / 离线 /
    服务端未升级（404）静默跳过。
  - worker（CLI / daemon）：`dobuilder-agent-worker` 通过 `tool/sync_packages.sh` 同步
    `packages/*`；`agent/lib/src/module_sync.dart` 用 `ModuleSyncEngine` 同步提醒、条件
    规则与面板配置三个模块（worker 不评估规则，但会像主终端一样拉取落盘 / 推送本机改动，保持账号
    镜像完整；规则的运行状态与待确认事件只在本机主终端评估）。`serve` 启动时确保
    `device.json`、立即同步一轮并每 3 分钟拉取；`DaemonReminderService` 新建提醒默认绑定
    本机 `runOn`、按 `runOn` 过滤不命中本机的提醒、同步落地后 `refresh()` 重排定时器；
    本机提醒改动（新建 / 触发确认 / `builtin.reminder.*` 写能力）防抖 2 秒推本地变更。
    新增 `dobuilder-agent sync [--json]` 立即跑一轮同步（输出本机提醒数、条件规则数与
    面板配置数）；worker 能力文档已重新生成。
  - 遗留：无界面时若 daemon 未运行，本地文件改动要等下次启动 / `dobuilder-agent sync`
    才上行。
- [x] **数据大盘面板配置迁出 `config.json` 并接入同一同步通道**：
  - 纯 Dart 内核：新增 `module_core/lib/src/dashboard_panel_store.dart`
    （`DashboardPanelPrefs` / `DashboardPanelStore`，文件 `<模块根>/dashboard_panels.json`，
    原子写 + 损坏回退）；`module_sync_adapters.dart` 新增 `dashboardPanelsSyncAdapter`——
    固定单条记录 `home_panels`（payload `{homePanelIds: [...]}`）整份 LWW，落盘时去重、
    截断到 4 个顶部槽位，但保留本机未安装的面板 id（不替别的设备删面板）。
  - 主终端：`DashboardService` 顶部面板选择改读写模块存储（账号隔离，未登录沿用数据目录）；
    首次读到新存储为空时一次性迁移 `config.json` 旧键 `dashboardHomePanelIds` /
    `dashboardPlugins` 并清掉旧键（`AppConfig.clearDashboardPanelSelection`）；默认前 4 个
    展示不落盘（避免把默认值当用户配置同步出去）；新增 `updateDirectory()` 跟随登录 / 切号 /
    切数据目录 / 恢复备份，`applySyncedHomePanelIds()` 供同步落地刷新；目录变化只清理本次
    明确被卸载的面板并保留远端未知 id。自动刷新开关 / 间隔仍在 `config.json`（本机运行
    偏好，不同步）。`ModuleSyncService` 增加 `dashboard_panels` 适配器与 `DashboardService`
    回调；`lib/app.dart` 在面板选择落盘后防抖 2 秒只推本地变更，切号时重绑目录。
  - worker：`AgentModuleSync` 增加 `dashboard_panels` 适配器（只做落盘镜像，worker 不展示
    面板）；`dobuilder-agent sync` 输出面板配置数；已同步 `packages/module_core` 并更新
    `.sync-source`。
  - 服务端：`SYNC_MODULES` 增加 `dashboard_panels`（沿用 `user_module_records`，无新迁移）。
- 备注：纯 Dart 包测试（`capability_core` / `module_core` / `task_core` / `reminder_core`）与
  架构门禁已过；worker 仓 `agent` 全量测试通过、`doc/capabilities.{generated.md,prompt.md,html}`
  已重新生成并通过 `--check`；`flutter test` 在本机受 MSVC 头文件缺失阻断。
