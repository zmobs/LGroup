# 大盘模块重构方案（提醒 + 实时面板）

> 状态：**已实施（2026-12-11）**。Phase 0–4 核心已落地，后续「插件贡献 + 条件提醒 + 数据大盘命名」演进见 [`data-dashboard-plan.md`](./data-dashboard-plan.md)；两文冲突时以后者为准。
> 目标：把「大盘」从“插件面板的展示壳”重构为真正的业务模块，负责所有需要占用用户注意力的功能：提醒、实时信息面板，以及它们的数据采集、整理、汇总与展示。
> 已确认：
> 1. 大盘页采用「概览 + 提醒」两个区段。
> 2. 提醒数据初期继续放在现有 `diary_annotations.db` 的 `reminders` 表，只做逻辑归属迁移，不做数据库搬迁。
> 3. 音乐进度、系统信息流这类高频连续数据按“数据源订阅”处理；只有离散的到点动作（提醒触发、拉取型面板刷新）才走任务模块。

---

## 1. 定位与边界

大盘模块回答的是：**什么信息值得在什么时候占用用户注意力。**

它包含：

- 提醒：创建、编辑、到期触发、顺延/推迟、每日提前提醒、历史记录。
- 实时信息面板：面板目录、选择与排序、首页顶部展示、大盘页集中展示、管理入口。
- 数据层：各面板的数据采集、整理、汇总成统一快照。
- 展示层：首页实时面板、提醒横幅、大盘页、提醒列表/编辑弹窗。

它不包含：

- 任务调度机制与执行记录。定时任务、延迟任务、周期任务的“什么时候触发、触发后记一条执行记录”属于任务模块。
- 日记正文与标签本身。日记仍然产生和展示提醒标记，但提醒的归属、调度和触发在大盘。
- 插件页（工具入口）。插件页仍负责“打开工具 / 配置”，只是可以贡献大盘数据源。

一句话：

```text
大盘声明“我要在什么时候关注什么”，任务模块负责“到点把它叫醒并记录”。
```

依赖方向：

```text
UI / composition
   │
   ├── dashboard（大盘：提醒 + 实时面板 + 采集/整理/汇总）
   ├── plugins（工具入口，可贡献面板数据源）
   └── task（任务：通用调度 + 执行记录）
   │
data / core / AppConfig
```

约束：

- `dashboard` 可以依赖 `task`。
- `task` **不得** import `dashboard`、`reminder`、`screens`、插件页面。
- `plugins` 不得再拥有提醒、首页实时面板等注意力入口；只能作为工具或数据源提供者。

---

## 2. 现状与差距

### 2.1 现状

| 能力 | 现状 | 问题 |
| --- | --- | --- |
| 任务模块 | `TaskCenterService` 只有执行记录；`AutomationTaskScheduler` 是自动化脚本专用轮询 | 没有面向内部模块的通用定时/延迟调度入口 |
| 提醒 | `DiaryReminderService` 自己持有 `Timer.periodic`、自己 `checkDue`、自己写 `TaskCenter` | 调度、业务、执行记录三合一，且归在日记语义下 |
| 实时面板 | `DashboardService` 自己持有 `Timer`，只刷新声明了 `refreshDashboard` 的插件 | 采集分散在各卡片里，系统信息、提醒、座右铭等各自启停 |
| 数据整理/汇总 | 没有统一的快照或指标模型 | 卡片自己取数、自己格式化、自己排版 |
| 模块归属 | 面板服务在 `services/plugins`，页面在 `screens/`，卡片在 `widgets/`，注册在 `composition/` | 逻辑上是一个模块，物理上没有模块目录 |
| 首页 | 首页顶部实时面板与大盘页共用 `DashboardService`，但分别挂载 | 逻辑已关联，归属和生命周期不统一 |

关键代码位置：

- `lib/services/diary_reminder_service.dart:46`：`DiaryReminderService`；`:204` 自建定时器；`:466` `checkDue`；`:500` 直接写任务记录。
- `lib/services/plugins/dashboard_service.dart:17`：`DashboardService`；`:278` 自建定时器；`:202` `refreshNow`。
- `lib/services/task_center_service.dart:20`：只有执行记录。
- `lib/services/automation/task_scheduler.dart:21`：自动化脚本专用调度，不是通用调度。
- `lib/models/task/task_definition.dart:8`、`lib/models/task/task_run.dart:11`：已有任务定义/运行实例抽象，可复用。
- `lib/composition/plugin_registry.dart:64`：面板与插件混在同一注册表；提醒面板在 `:263`。
- `lib/services/device_task_registry.dart:16`：当前直接读取提醒服务的 `scheduledAt` 来聚合计划任务。

### 2.2 结论

方向正确，但当前实现还没有落成“任务基础层 + 大盘业务层”的结构。需要先把任务模块的通用调度补出来，再把提醒和实时面板收进大盘。

---

## 3. 任务模块：通用调度与执行记录

### 3.1 职责

任务模块负责：

- 注册、更新、取消定时/延迟/周期任务。
- 维护下次触发时间，到点分发。
- 暂停、恢复、立即执行。
- 单个任务失败不影响同轮其他任务。
- 为每次分发写执行记录。
- 提供可注入的时钟与定时器，便于测试。

任务模块不负责：

- 提醒内容、面板选择、数据格式化。
- 业务定义的持久化。业务定义仍由各模块自己保存；应用启动时由各模块重新注册调度。
- 高频连续数据流。音乐进度、系统信息流等由数据源自己订阅/推送，不进入任务调度。

### 3.2 目标目录

```text
lib/modules/task/
  models/
    task_definition.dart        # 复用现有
    task_run.dart               # 复用现有
    task_schedule.dart          # 新增：一次性延迟 / 周期
  scheduler/
    scheduled_job.dart          # 新增：id / owner / schedule / onRun
    task_scheduler.dart         # 新增：通用调度与分发
  records/
    task_center_service.dart    # 从 services/ 迁入
```

### 3.3 调度模型

```dart
enum TaskScheduleKind { oneShot, interval }

class TaskSchedule {
  const TaskSchedule.oneShot(DateTime this.runAt)
    : kind = TaskScheduleKind.oneShot, interval = null;

  const TaskSchedule.interval(Duration this.interval)
    : kind = TaskScheduleKind.interval, runAt = null;

  final TaskScheduleKind kind;
  final DateTime? runAt;
  final Duration? interval;
}

class ScheduledJob {
  const ScheduledJob({
    required this.id,
    required this.owner,
    required this.label,
    required this.schedule,
    required this.onRun,
  });

  final String id;        // 稳定 id，如 'reminder:<id>' / 'panel:opencode_quota'
  final String owner;     // 归属模块，如 'dashboard.reminder'
  final String label;     // 执行记录展示名
  final TaskSchedule schedule;
  final Future<TaskOutcome> Function() onRun;
}
```

约定：

- `id` 全局唯一且稳定，跨模块关联、取消、查询都按 id，不用列表下标。
- `owner` 用于执行记录归类与诊断。
- 调度器只持有内存中的待触发任务；业务模块是调度意图的唯一真相。应用启动时由大盘从自己的数据重新注册提醒和面板刷新任务。
- 执行记录持久化仍由 `TaskCenterService` 负责，跨会话可查。
- 周期任务触发后自动计算下一次；一次性任务触发后移除。
- 同一个任务上一次还没结束时，下一次到期只记跳过/排队，不并发执行。
- 支持 `runNow(id)` 供“立即刷新”“测试提醒”等手动入口使用。

### 3.4 与现有任务实现的关系

- `TaskCenterService` 保留，迁入任务模块目录，作为“执行记录”子模块。
- `AutomationTaskScheduler` 暂时不动。它继续服务 QuickJS 自动化；后续可改为通用调度器的消费者。
- 本次不把 `AutoBackupScheduler` 纳入迁移，避免范围过大。
- `task` 目录保持纯 Dart（可依赖 `dart:async`、日志、配置），不 import Flutter UI。若确需 `ChangeNotifier`，只允许 `package:flutter/foundation.dart`，不允许 `material.dart`。

### 3.5 何时不走任务模块

以下情况保持数据源自管理：

- 音乐播放进度、系统信息流、正在播放状态等高频连续数据：由数据源的订阅/推送更新，不做“每 N 秒建一个任务”。
- UI 动画、倒计时数字刷新：由展示层自己驱动。
- 任务模块只承载**离散到点动作**：提醒到点、拉取型面板刷新、延迟通知。

---

## 4. 大盘模块：内部结构

### 4.1 目标目录

```text
lib/modules/dashboard/
  domain/
    reminder.dart               # 提醒领域模型（初期复用 DiaryReminder）
    dashboard_panel.dart        # 面板定义，不含 Widget
    dashboard_snapshot.dart     # 采集结果 / 汇总模型
    dashboard_data_source.dart  # 数据源契约
  application/
    reminder_service.dart       # 从 DiaryReminderService 迁入
    reminder_scheduler.dart     # 提醒 ↔ 任务模块
    dashboard_service.dart      # 面板选择、数据源编排、快照汇总
    panel_scheduler.dart        # 拉取型面板刷新 ↔ 任务模块
  data/
    panel_selection_store.dart  # 现有 AppConfig 的 dashboardPlugins 等
    reminder_repository.dart    # 复用现有 DiaryReminderRepository
    reminder_state_store.dart   # 复用现有 fired 指纹
  presentation/
    dashboard_page.dart         # 大盘页：只做数据面板展示
    dashboard_panel.dart        # 首页顶部实时信息
    dashboard_manager_dialog.dart
    cards/                      # 各类面板卡片
    reminders/
      reminder_banner.dart
      reminder_format.dart              # 提醒排序/倒计时/日期文案纯函数
      reminder_center_page.dart         # 提醒中心（侧栏独立分区）
      reminder_dialog.dart
      reminder_panel_dialog.dart
```

### 4.2 注意力对象

大盘内部把“需要用户注意力”的对象统一看待，但初期不强行合并数据模型：

| 对象 | 说明 | 生命周期 |
| --- | --- | --- |
| 提醒（Reminder） | 某个时间点或每日提前提醒 | 创建 → 待触发 → 触发/完成 → 历史 |
| 实时面板（Live Panel） | 需要长期关注的信息卡片 | 选中 → 采集/订阅 → 展示 → 取消选中 |

`attention_item.dart` 可作为后续统一提醒、告警、待办的扩展点；本期先用提醒与面板两个具体模型，避免为抽象而抽象。

### 4.3 实时面板

#### 数据源契约

```dart
abstract class DashboardDataSource {
  String get id;
  String get title;
  String get description;
  IconData get icon;

  /// 流式数据源：选中/可见时开始订阅，取消选中/不可见时停止。
  Future<void> start();
  Future<void> stop();

  /// 拉取型数据源：由任务模块按间隔调度。
  /// 流式数据源返回 null。
  Duration? get refreshInterval;
  Future<DashboardRefreshResult> refresh();

  /// 数据变化通知；卡片只读它的快照/状态。
  Listenable get listenable;
}
```

约定：

- 流式数据源（系统信息、音乐正在播放）不声明 `refreshInterval`，`start/stop` 管理订阅。
- 拉取型数据源（OpenCode 额度、未来 HTTP 面板）声明刷新间隔，由 `panel_scheduler` 注册周期任务。
- 卡片不再自己启动进程、发请求、跑定时器；只从数据源读取状态并渲染。
- `DashboardService` 维护 `DashboardSnapshot`，负责把多个数据源的最新结果汇总给页面。
- 首页顶部和大盘页消费同一份快照，不再各自实例化采集逻辑。

#### 面板定义与展示分离

现状 `app_plugin.dart` 里的 `DashboardItem` 同时包含 id、标题、就绪判断和 `buildCard` 闭包，导致数据契约与 Flutter 展示绑死。

目标拆分：

- `DashboardPanel`：id、标题、描述、图标、数据源 id、是否拉取型、刷新间隔。放在 domain/application。
- `DashboardCardBinding`：面板 id → `Widget Function(BuildContext)`。放在 composition/presentation。
- 插件如仍提供面板，只贡献 `DashboardDataSource` 与可选的卡片绑定；不直接拥有首页/大盘页。

#### 面板目录归属

- 内置注意力面板（提醒、系统信息、OpenCode 额度、座右铭、DeepSeek、正在播放）由大盘模块维护目录。
- 插件页只保留“工具入口 / 配置入口”。
- 仅作为面板存在的插件（例如提醒）从插件页移除；仍有独立工具页或配置能力的插件（系统信息、额度、座右铭、DeepSeek）继续保留插件入口，但面板声明归大盘。
- `composition/plugin_registry.dart` 不再堆叠面板实现，只负责把插件提供的数据源/配置入口交给组合根。

### 4.4 提醒

#### 归属

- 提醒整体迁入大盘：模型、服务、调度、UI、管理入口。
- 日记页保留“提醒”快捷入口、日期标记和当日提醒列表；点击后调用大盘的提醒服务与编辑器。
- 日记不拥有提醒调度；跨模块跳转按稳定 id，不按下标。

#### 存储

- 初期继续使用现有 `diary_annotations.db` 的 `reminders` 表与标签关联。
- 通过 `ReminderRepository` 隔离；后续如需彻底解耦，再单独迁移数据库，不在本期。
- 保留现有 `remindDaily`、`status`、`notifiedAt`、`dateKey` 语义，避免迁移风险。

#### 调度

删除 `DiaryReminderService` 内部 `Timer`，改为：

1. 应用启动：从数据库加载提醒，为每条待触发提醒计算“下一次需要占用注意力的时间”。
2. 向任务模块注册一次性任务：
   - 到点提醒：`scheduledAt`；
   - 每日提前提醒：下一次到达当天设定时刻；
   - 同一提醒取两者中更早的时间。
3. 新增、编辑、顺延、推迟、完成、删除提醒时，重新注册或取消对应任务。
4. 任务触发时：
   - 再次校验提醒是否仍待触发、是否已触发，避免重复；
   - 发应用内提醒（横幅/通知通道）；
   - 更新提醒状态、去重指纹；
   - 若仍需每日提前提醒，注册下一次任务。
5. 手动入口（如测试提醒）通过任务模块 `runNow`。

任务 id 约定：

```text
reminder:<reminderId>
```

执行记录：

- 由任务模块统一写 `TaskRecordSource.reminder`。
- `ReminderService` 不再直接调用 `TaskCenterService.recordFinished`。
- 记录 label 使用提醒文案，detail 区分“到点提醒 / 每日提前提醒 / 发送失败原因”。

#### 生命周期

- `initialize()`：加载数据并注册任务。
- `suspend()`：暂停/取消本模块注册的任务（切换数据目录、恢复前）。
- `resume()`：重新加载并注册。
- `updateDirectory()`：换目录后重建 repository、清空旧任务、重新注册。
- `checkDue()`：保留为手动/测试/补跑入口，内部逻辑复用任务触发处理。

#### 对外接口

为降低迁移风险，`ReminderService` 初期保留 `DiaryReminderService` 的主要公开方法签名：`addReminder`、`addReminderIn`、`updateReminder`、`removeReminder`、`markDone`、`snooze`、`postpone`、`remindersFor`、`remindersCreatedOn`、`stats`、`tagsFor`、`notices` 等。

调用方需要同步更新：

- `lib/main.dart`、`lib/app.dart` 的创建与生命周期。
- `lib/services/device_task_registry.dart` 的计划任务聚合。
- `lib/services/chat/bot_capabilities.dart` / `RemoteBotAgent` 的 `reminder.create`。
- 日记页、横幅、提醒卡片、提醒弹窗的导入路径。

### 4.5 大盘 UI

#### 大盘页

一级导航仍为「大盘」，不新增导航项。页面采用两个区段：

1. **概览**：全部已选实时面板，网格集中展示；页头提供“管理面板 / 立即刷新”。
2. **提醒**：待提醒列表、历史记录、创建/编辑入口。

页头统一操作：

- 管理面板（打开 `DashboardManagerDialog`）。
- 立即刷新（刷新所有拉取型数据源）。
- 新建提醒（打开提醒编辑器）。

待提醒数量可作为导航徽标候选；本期先不做，避免影响 `NavBadgeKind` 的现有语义。

#### 首页

- 顶部实时面板：`dashboard_panel.dart` 迁入大盘 presentation，仍只取已选前 `maxWidgets` 块。
- 提醒横幅：由大盘 presentation 提供，`HomeShell` 只负责挂载，不拥有数据。
- 首页与大盘页共用同一个 `DashboardService` 与提醒服务。

#### 日记

- 保留提醒日期标记、当日提醒列表和新建入口。
- 新建/编辑提醒调用大盘模块的 `ReminderService` 与提醒编辑器。
- 日记页不再直接依赖 `DiaryReminderService` 的调度细节。

#### 设置

- 现有设置里的“实时信息”改为“大盘”管理入口，或嵌入大盘管理组件。
- 文案统一为“大盘 / 实时信息 / 提醒”，不再把“实时信息”当成独立模块。

---

## 5. 数据流示例

### 5.1 提醒到点

```text
ReminderService 启动
  → 计算 nextAttentionAt(reminder)
  → TaskScheduler.register(ScheduledJob(id: reminder:<id>, oneShot))
  → 任务模块到点分发
  → ReminderService.handleDue(reminderId)
  → 校验状态 → 发通知 → 更新提醒/去重
  → TaskScheduler 写执行记录（reminder）
  → 若还有每日提前提醒，注册下一次
```

### 5.2 拉取型面板刷新

```text
DashboardService.attach
  → 选中面板中 refreshInterval != null 的数据源
  → TaskScheduler.register(ScheduledJob(id: panel:<id>, interval))
  → 到点 → DashboardDataSource.refresh()
  → DashboardService 汇总快照 → notifyListeners
  → 任务模块写执行记录（dashboardRefresh）
```

### 5.3 流式面板

```text
DashboardService.attach
  → 选中流式数据源 → dataSource.start()
  → 数据源订阅系统信息/音乐状态 → 推送自己的 notifier
  → 卡片只监听数据源，不再自建定时器
DashboardService.detach
  → dataSource.stop()
```

---

## 6. 文件迁移映射

| 当前 | 目标 | 说明 |
| --- | --- | --- |
| `lib/services/task_center_service.dart` | `lib/modules/task/records/task_center_service.dart` | 执行记录 |
| `lib/models/task/*` | `lib/modules/task/models/*` | 任务定义/运行实例 |
| 新增 | `lib/modules/task/scheduler/task_scheduler.dart` | 通用调度器 |
| 新增 | `lib/modules/task/scheduler/scheduled_job.dart` | 调度任务 |
| `lib/services/diary_reminder_service.dart` | `lib/modules/dashboard/application/reminder_service.dart` | 去掉内部 `Timer`，接入任务模块 |
| `lib/data/diary_reminder_repository.dart` | 保持位置，由大盘 data 层引用 | 初期不迁数据库 |
| `lib/data/diary_reminder_state_store.dart` | 保持位置，由大盘 data 层引用 | 去重指纹 |
| `lib/models/diary_reminder.dart` | 初期保留并 re-export；后续可迁入 dashboard/domain | 降低改名风险 |
| `lib/services/plugins/dashboard_service.dart` | `lib/modules/dashboard/application/dashboard_service.dart` | 面板选择/快照/编排 |
| `lib/services/plugins/dashboard_refresh_result.dart` | `lib/modules/dashboard/domain/dashboard_refresh_result.dart` | 刷新结果 |
| `lib/screens/dashboard_page.dart` | `lib/modules/dashboard/presentation/dashboard_page.dart` | 概览 + 提醒 |
| `lib/widgets/dashboard_panel.dart` | `lib/modules/dashboard/presentation/dashboard_panel.dart` | 首页顶部 |
| `lib/widgets/dashboard_manager_dialog.dart` | `lib/modules/dashboard/presentation/dashboard_manager_dialog.dart` | 管理面板 |
| `lib/widgets/diary_reminder_banner.dart` | `lib/modules/dashboard/presentation/reminders/reminder_banner.dart` | 提醒横幅 |
| `lib/widgets/diary_reminder_dialog.dart` | `lib/modules/dashboard/presentation/reminders/reminder_dialog.dart` | 提醒编辑 |
| `lib/widgets/reminder_dashboard_card.dart` | `lib/modules/dashboard/presentation/reminders/reminder_format.dart` | 提醒排序/格式化纯函数（卡片 Widget 已移除） |
| `lib/widgets/reminder_panel_dialog.dart` | `lib/modules/dashboard/presentation/reminders/reminder_panel_dialog.dart` | 全部提醒 |
| `lib/services/plugins/app_plugin.dart` 中的 `DashboardItem` | `lib/modules/dashboard/domain/dashboard_panel.dart` + presentation 绑定 | 数据/展示分离 |
| `lib/composition/plugin_registry.dart` 中的面板声明 | 大盘内置面板目录 + 插件贡献 | 插件页只保留工具 |
| 各类面板卡片 | `lib/modules/dashboard/presentation/cards/` | 纯展示 |

迁移时优先使用 re-export/兼容别名，避免一次性改动过多调用方；等调用点稳定后再删除旧路径。

---

## 7. 模块与调用方改动清单

### 7.1 入口与生命周期

- `lib/main.dart`
  - 任务调度器初始化。
  - `ReminderService` 创建与 `initialize()`。
  - `DashboardService.registerPlugins` 改为组合根注入面板目录/数据源。
- `lib/app.dart`
  - 数据目录恢复、保险箱解锁前后 `suspend/resume` 改为大盘服务接口。
- `lib/screens/home_shell.dart`
  - 首页顶部 `DashboardPanel` 与提醒横幅改为大盘 presentation 引用。
  - 大盘页构造参数保持 service 注入，不直接读全局单例。
- `lib/screens/settings_page.dart`
  - “实时信息”入口改为大盘管理。

### 7.2 任务相关

- `lib/services/device_task_registry.dart`
  - 计划任务从任务模块查询 `nextRunAt`，提醒条目通过 `ReminderService` 暴露的计划视图获取。
- `lib/services/chat/bot_capabilities.dart`
  - `reminder.create` 继续调用大盘提醒服务，接口保持稳定。
- `lib/services/automation/*`
  - 本期不改，避免和 QuickJS 自动化调度混在一起。

### 7.3 日记

- `lib/screens/diary_page.dart`
  - 提醒相关字段改为大盘服务类型。
- `lib/widgets/diary_side_panel.dart`、`lib/widgets/diary_special_footer.dart`、`lib/widgets/month_calendar.dart`
  - 只依赖提醒模型的最小字段，保持导入路径兼容。

---

## 8. 测试计划

### 8.1 任务模块

- 一次性延迟任务到点触发。
- 周期任务重复触发并在取消后停止。
- `runNow` 立即执行且不破坏下一次计划。
- 暂停/恢复后不丢失计划。
- 单任务抛异常不影响同轮到期的其他任务。
- 执行记录写入 `TaskCenterService`，失败原因可见。
- 可注入假时钟，避免真实等待。

### 8.2 提醒

- 新增提醒后注册任务；编辑时间后重新注册；删除后取消。
- 到点触发只触发一次，重复 `checkDue` 不重复通知。
- 每日提前提醒在正确时间触发并注册下一次。
- 顺延/推迟后旧任务取消、新任务生效。
- 应用重启后从数据库恢复并重新注册。
- 数据目录切换 `suspend/resume` 后任务不串目录。
- 发送失败写失败记录，提醒状态不被错误标记完成。

### 8.3 大盘面板

- 选择/取消面板后，数据源 start/stop 与任务注册/取消正确。
- 首页顶部只取前 `maxWidgets` 块，大盘页展示全部已选。
- 拉取型面板到点刷新并汇总快照。
- 流式面板不注册任务，仅随 attach/detach 启停。
- “立即刷新”覆盖所有拉取型数据源。
- 首页与大盘页共享同一份快照，不重复实例化采集。

### 8.4 回归

- 现有 `dashboard_service_test.dart`、`dashboard_page_test.dart`、`dashboard_refresh_records_test.dart` 继续通过。
- 提醒相关测试、`device_task_registry_test.dart`、机器人 `reminder.create` 测试继续通过。
- `./tool/check.ps1` 全绿。

---

## 9. 风险与缓解

| 风险 | 缓解 |
| --- | --- |
| 一次性迁移文件过多，调用点断裂 | 先建新目录与 re-export 兼容层，分批迁移导入 |
| 提醒调度从轮询改为一次性任务，漏触发 | 启动/恢复时统一 `checkDue` 补跑；任务触发后再次校验状态 |
| 任务模块与业务定义双份状态漂移 | 业务模块是唯一真相；任务模块只持有内存调度，启动时重新注册 |
| 面板卡片仍有隐式定时器 | 迁移验收时全局搜索 `Timer.periodic`；只允许展示层倒计时保留 |
| 首页与大盘页重复实例化 | 统一由 `DashboardService` 管理数据源生命周期，通过引用计数 attach/detach |
| 提醒数据库归属争议 | 本期保持 `diary_annotations.db`，用 repository 隔离，后续再评估搬迁 |
| 自动化任务被误改 | 本期不迁移 `AutomationTaskScheduler`，只在任务模块预留通用调度 |

---

## 10. 分阶段实施

### Phase 0：文档

- 新增本文档。
- 在 `doc/README.md` 登记。
- 不改业务代码。

### Phase 1：任务基础层

1. 新增 `TaskScheduler`、`TaskSchedule`、`ScheduledJob`。
2. 迁移 `TaskCenterService`、`models/task/*` 到 `modules/task/`。
3. 补任务调度测试。
4. 不改 UI 行为。

### Phase 2：提醒迁入大盘

1. 建立 `modules/dashboard/` 目录。
2. 迁移 `DiaryReminderService` → `ReminderService`，保留公开方法。
3. 删除内部 `Timer`，接入任务模块。
4. 迁移提醒相关 UI 到 dashboard presentation。
5. 更新 `main.dart`、`app.dart`、`device_task_registry.dart`、机器人能力引用。
6. 把提醒从插件注册表移到大盘内置面板。

### Phase 3：实时面板迁入大盘

1. 迁移 `DashboardService`、页面、首页面板、管理弹窗、卡片。
2. 引入 `DashboardDataSource` / `DashboardSnapshot`。
3. 拉取型面板刷新接入任务模块。
4. 流式数据源改为 start/stop 生命周期。
5. 面板目录从插件注册表迁入大盘；插件页只保留工具入口。

### Phase 4：UI 统一

1. 大盘页增加「提醒」区段。
2. 首页实时面板、提醒横幅统一由大盘模块提供。
3. 设置页“实时信息”改为大盘入口。
4. 更新导航、文案与测试。

### Phase 5：清理与可选扩展

- 删除旧路径与 re-export 兼容层。
- 评估把提醒表迁到独立数据库。
- 评估把 `AutomationTaskScheduler` / `AutoBackupScheduler` 迁到通用任务调度。
- 为分身端/无头端提供纯 Dart 的任务与提醒接口。

---

## 11. 验收标准

- 全项目搜索提醒或面板自己的 `Timer.periodic`，只允许展示层倒计时保留。
- `ReminderService` / `DashboardService` 不直接写 `TaskCenterService`；执行记录由任务调度统一产生。
- `modules/task/` 不 import `dashboard`、`reminder`、`screens`、`material.dart`。
- 大盘可以独立回答：有哪些面板、最近一次采集结果、有哪些提醒、下一次触发时间。
- 首页实时面板与大盘页展示同一份快照。
- 取消选中/隐藏面板后，对应数据源停止、拉取任务取消。
- 提醒的新增、编辑、顺延、推迟、完成、删除都能正确重排任务。
- 现有测试与 `./tool/check.ps1` 全绿。

---

## 12. 非目标

- 不做在线网盘、跨设备实时同步。
- 不做提醒的系统级 Windows 通知；本期仍以应用内横幅/通知为准。
- 不重写 QuickJS 自动化任务系统。
- 不迁移提醒数据库到独立 `dashboard.db`。
- 不把高频连续流纳入任务调度。
- 不新增一级导航项；提醒作为大盘页内部区段。

---

## 13. 实施顺序备注

按以下顺序改，避免中间态不可运行：

1. 任务模块可独立测试后，再动提醒。
2. 提醒先完成“服务迁移 + 调度替换”，再迁 UI。
3. 面板先完成“数据源/快照”，再替换卡片内部采集逻辑。
4. 最后统一首页、大盘页、设置入口，删除插件注册表里的面板声明。

## 14. 实施进度（2026-12-10）

### 已完成

- **Phase 0 文档**：本文档落地并在 `doc/README.md` 登记；`doc/architecture.md` 已同步任务基础层、大盘模块与插件职责。
- **Phase 1 任务基础层**：
  - 新增 `modules/task/scheduler/task_schedule.dart`、`scheduled_job.dart`、`task_scheduler.dart` 与 `models/task_outcome.dart`；
  - `TaskCenterService`、`models/task/*` 迁入 `modules/task/`，旧路径保留 re-export 兼容层；
  - 调度器支持一次性 / 周期任务、`runNow`、暂停 / 恢复、同 id 覆盖、上一次未结束只记跳过、单任务失败隔离、可注入时钟；
  - 测试：`test/task_scheduler_test.dart`。
- **Phase 2 提醒迁入大盘**：
  - `DiaryReminderService` → `modules/dashboard/application/reminder_service.dart`（`ReminderService`，保留 `DiaryReminderService` 别名）；
  - 删除内部 `Timer.periodic`：每条待触发提醒注册 `reminder:<id>` 一次性任务，到点由调度器分发并写执行记录；`checkDue()` 只为补跑 / 测试；
  - `initialize()` 启动自有调度器（外部注入共享调度器时由宿主启动）；`suspend()/resume()` 清空并重排任务；新增 `nextTriggers` 供设备任务快照使用；
  - 提醒 UI 迁入 `modules/dashboard/presentation/reminders/`；`main.dart` 创建共享 `TaskScheduler` 并注入；`device_task_registry`、机器人能力、日记页等调用方改用新路径；
  - 提醒从插件注册表移除，成为大盘内置面板。
- **Phase 3 实时面板迁入大盘**：
  - 新增 `domain/dashboard_panel.dart`、`dashboard_data_source.dart`、`dashboard_refresh_result.dart`、`dashboard_snapshot.dart`；
  - `DashboardService` 迁入 `modules/dashboard/application/`，删除内部 `Timer`：拉取型刷新通过 `PanelScheduler` 注册 `dashboard:refresh` 周期任务（手动刷新走 `runNow` / 临时一次性任务），执行记录由调度器写入；流式数据源随 `attach/detach` 启停；
  - 首页面板、大盘页、管理弹窗、面板卡片迁入 `modules/dashboard/presentation/`；卡片与数据契约分离，卡片通过 `DashboardCardRegistry` 按面板 id 绑定；
  - 新增 `composition/dashboard_catalog.dart`：内置面板目录、数据源（OpenCode 额度拉取型、系统信息流式）与卡片绑定；`main.dart` 调用 `DashboardCatalog.install()`；
  - `PluginRegistry` 只保留工具与配置入口，不再声明面板。
- **Phase 4 UI 统一**：
  - 大盘页为「概览 + 提醒」两个区段，页头提供「新建提醒 / 管理面板 / 立即刷新」；
  - 首页提醒横幅与顶部实时面板由大盘 presentation 提供；设置页「实时信息」改为「大盘 → 管理大盘面板」；
  - 新增测试：`test/reminder_scheduler_test.dart`、`test/dashboard_sources_test.dart`；更新 `dashboard_service_test.dart`、`dashboard_page_test.dart`、`dashboard_refresh_records_test.dart` 与插件断言测试。

### 当前偏差与后续

- 旧路径（`services/diary_reminder_service.dart`、`services/task_center_service.dart`、`services/plugins/dashboard_service.dart`、`services/plugins/dashboard_refresh_result.dart`、`screens/dashboard_page.dart`、`widgets/dashboard_*.dart`、`widgets/*card.dart`、`widgets/diary_reminder_*.dart`、`models/task/*`）暂时保留为 re-export 兼容层，Phase 5 再删除。
- `AutomationTaskScheduler`、`AutoBackupScheduler` 本期未迁移，仍各自持有轮询。
- 流式数据源目前只接入了系统信息；音乐「正在播放」、座右铭、DeepSeek 时段、提醒卡片仍是纯展示卡片（倒计时 / 轮播定时器属于展示层，符合 §11）。
- 提醒数据库仍为 `diary_annotations.db`，未新建 `dashboard.db`。
- 待办：清理兼容层、评估自动化与备份调度迁入通用调度、为分身端提供纯 Dart 的任务与提醒接口。