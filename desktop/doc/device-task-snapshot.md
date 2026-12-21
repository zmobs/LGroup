# 设备任务快照：机器人可读的任务全景

> 目标：让远程机器人能回答「这台设备上现在有什么在跑、什么将要跑、刚才跑完了什么」。
> 本轮只做第 1、2 步：**统一只读快照**与**运行时状态能力**，不改任何模块的存储格式，也不新增写操作。

## 背景与问题

任务模块目前有两条线：

- 执行记录：`TaskCenterService` 写 `task_records.json`，只记录「已经发生的执行」；
- 计划任务：`AutomationTaskScheduler` 写 `automation_tasks.json`，只记录「将来要触发的定义」。

机器人侧现有的 `tasks.list` 只读 `TaskCenterService.records`，看不到提醒、定时备份和计划任务的下次触发时间；`reminder.create` / `automation.run` 能写能执行，却没有一个统一的只读入口做全景查询。

结论：**缺的是一个聚合视图，不是一个新的存储**。

## 设计原则

1. **只读聚合，不改存储**：`TaskCenterService` 继续做执行台账，各模块继续拥有自己的持久化；聚合层只做拉取与归一化。
2. **统一标识，不用下标**：跨模块关联一律用 `id` / `runId` / `source`，与项目约定一致。
3. **不暴露脚本原文**：快照只给任务名、来源、状态、触发时间、进度摘要；LLM 生成的脚本原文不通过机器人能力外发。
4. **状态要诚实**：所有调度器都只在应用进程存活时 tick；运行时状态必须把生命周期、锁箱状态一起报出来，避免机器人给出「应用没开也会提醒」这种错误承诺。
5. **向后兼容**：`tasks.list` 不传 `scope` 时行为与现在一致（返回最近的记录）。

## 新增模型

契约在纯 Dart 包 `packages/task_core`（`dobuilder_task_core`）：主终端、无头 agent 与分身控制台读同一份形状。主仓 `lib/models/device_task_snapshot.dart` 只做转发，保留本机运行态 `DeviceRuntimeStatus`。

### `TaskScope`

| 值 | 含义 |
|---|---|
| `running` | 未结束的执行记录（`pending` + 启动中 / 运行中 / 正在退出）；无头端入队即出现 |
| `planned` | 将来会触发的定义：计划任务、待触发提醒、已启用的定时备份 |
| `finished` | 终态执行记录（成功 / 失败 / 超时 / 取消 / 跳过） |
| `all` | 全部执行记录，不含定义；保持旧 `tasks.list` 语义 |

### `TaskEntry`

| 字段 | 说明 |
|---|---|
| `id` | 稳定标识；执行记录用 `TaskRecord.id`，定义用各自的 id |
| `state` | 契约状态 id：`pending` / `starting` / `running` / `stopping` / `succeeded` / `failed` / `cancelled` / `skipped` / `timeout`；定义统一为 `pending` |
| `stateLabel` | 状态中文文案，只用于展示，**不要拿它做判断** |
| `kind` | `schedule`（计划定义）/ `record`（执行记录），取代旧的 `owner` 魔法字符串 |
| `source` | 展示用来源文案，兼容旧 `tasks.list` 字段 |
| `sourceId` | 稳定来源 id：`automation` / `reminder` / `autoBackup` / 各 `TaskRecordSource.id` |
| `label` | 展示名称 |
| `triggerAt` | 下次触发时间；执行记录为 `null` |
| `triggerDescription` | 人类可读的触发说明，如「每 30 分钟」「每天 09:00」 |
| `progressCompleted` / `progressTotal` | 来自 `TaskRecord`，定义为空 |
| `startedAt` / `finishedAt` | 来自 `TaskRecord` |
| `runId` | 执行记录关联的运行实例 id，用于反查定义 |
| `cancelable` | 当前阶段一律 `false`；取消是后续步骤 |

### `TaskSnapshot`

`entries` + `generatedAt` + `counts`（按 scope 统计）。计数与裁剪只在 `TaskSnapshot.fromEntries` 里实现一次，主终端与无头端共用；`toJson()` 供机器人能力直接序列化。


### `DeviceRuntimeStatus`

| 字段 | 说明 |
|---|---|
| `processRunning` | 恒为 `true`——能力在应用进程内执行，能返回就说明进程存活 |
| `lifecycle` | `AppLifecycleTracker` 观测到的生命周期（resumed / inactive / paused 等） |
| `vaultUnlocked` | `VaultKeyGuard.isUnlocked` |
| `automation` | `initialized` / `checkIntervalSeconds` / `lastCheckAt` |
| `reminders` | `pendingCount` / `checkIntervalSeconds` / `lastCheckAt` |
| `autoBackup` | `initialized` / `enabled` / `times` / `nextRunAt` / `lastCheckAt` |
| `generatedAt` | 快照生成时间 |

`lastCheckAt` 由各调度器在 `checkDue()` 入口记录，不新增持久化文件。

## 新增服务

文件：`lib/services/device_task_registry.dart`

```dart
class DeviceTaskRegistry {
  static final DeviceTaskRegistry instance = DeviceTaskRegistry();

  DeviceTaskRegistry({
    TaskCenterService? taskCenter,
    AutomationTaskScheduler? scheduler,
    DiaryReminderService? reminders,
    AutoBackupScheduler? autoBackup,
    DateTime Function()? clock,
  });

  Future<TaskSnapshot> snapshot({
    TaskScope scope = TaskScope.all,
    int limit = 50,
  });

  DeviceRuntimeStatus runtimeStatus();
}
```

依赖全部可注入，测试不需要启动真实定时器。`snapshot()` 先 `await _taskCenter.load()`，与现有 `_tasksList` 保持一致，避免首刷被后完成的加载清空。

### 归一化规则

- **计划任务**：遍历 `scheduler.records`，每条定义产生一条 `pending` 条目；`triggerAt = nextRunAt`，`kind = schedule`、`sourceId = automation`。禁用任务也保留，方便机器人回答「有一个任务但没启用」。
- **提醒**：遍历 `reminders.reminders`，未触发（`!isNotified`）的产生一条 `pending` 条目；`triggerAt = scheduledAt`，`sourceId = reminder`。`remindDaily` 写入 `triggerDescription`。
- **定时备份**：`autoBackup.enabled` 时用 `nextSlotAfter(now)` 产生一条 `pending` 条目；`sourceId = autoBackup`。未启用时不产生条目，但 `runtimeStatus` 会报 `enabled=false`。
- **执行记录**：`taskCenter.records` 映射成 `kind = record`，状态经 `TaskStatus.taskState` 转成契约状态；`runId` 保留，供后续步骤把运行实例关联回定义。

`limit` 只裁剪最终列表，`counts` 始终按全量计算，避免机器人看到「总数 3」但只拿到 2 条时产生误解。聚合层默认 50，机器人 `tasks.list` 保持原来的默认 20。

## 机器人能力

文件：`lib/services/chat/bot_capabilities.dart`、`lib/services/chat/bot_capability_catalog.dart`

### `tasks.list`（升级，保持兼容）

参数新增可选 `scope`：`running` / `planned` / `finished` / `all`，默认 `all`。

响应包含 `generatedAt`、`counts` 与 `tasks` 数组（`TaskEntry.toJson()`）。与旧版相比：`status` 换成稳定 id 的 `state` + 中文 `stateLabel`，`owner` 换成 `kind`，其余字段（`id / source / sourceId / label / detail / startedAt / finishedAt` 等）不变。**判断状态请读 `state`**，中文不再作为传输字段。

风险级别仍是 `standard`（只读）。

### `device.runtime.status`（新增）

无参数，返回 `DeviceRuntimeStatus.toJson()`。风险级别 `standard`（只读）。

`kBotCapabilityCatalog` 负责本机可见的能力说明与默认开关，`BotCapabilities.actionIds` 负责设备自注册上报；服务端 `BOT_DEFS` 若也维护能力白名单，需要同步补 id。写操作的风险模型和本机确认机制不变。

## 生命周期观测

新增 `lib/core/app_lifecycle_tracker.dart`：单例、`WidgetsBindingObserver`，在 `main.dart` 初始化绑定后 `attach()`。默认状态为 `resumed`，因此单元测试不初始化 Flutter binding 也能拿到可用快照。

托盘隐藏窗口时 `TrayService` 已经会派发 `AppLifecycleState.inactive`，无需额外处理。

## 配套小改动

- `AutomationTaskScheduler` / `DiaryReminderService` / `AutoBackupScheduler`：新增 `DateTime? lastCheckAt` 与 getter，在 `checkDue()` 开头记录；`AutoBackupScheduler` 另加 `initialized` getter 与 `nextSlotAfter(DateTime)`。
- 这些字段只在内存，不写盘，不影响现有 JSON 格式。

## 不包含在本轮

- 取消任务、修改任务、创建任务（写操作）；
- 定时任务定义与提醒的存储合并；
- QuickJS 引擎常驻、运行中进度实时化、日志推送；
- 系统级定时（Windows 任务计划程序）。

## 测试计划

- `test/device_task_registry_test.dart`：用假 scheduler / reminder / taskCenter 验证四种 scope 的过滤、limit 与 counts、runId 保留、脚本原文不外泄。
- `test/bot_capabilities_test.dart` 或现有机器人测试：验证 `tasks.list` 不传 scope 的兼容行为，以及 `device.runtime.status` 的字段结构。
- 调度器的 `lastCheckAt` 用现有测试覆盖 `checkDue()` 调用后非空。

质量门禁：`./tool/check.ps1`（format + analyze + test）。
