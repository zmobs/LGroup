# 「数据大盘」改造方案（插件贡献 + 注意力规则）

> 状态：**P0–P4 已实施（2026-12-11）**；2026-12-12 将提醒拆到独立的「提醒中心」，本文原「大盘含提醒」的定位已作废，以下第 1/6/7.4 节按拆分后的现状修订。
> **2026-12-20 更新**：`customBuiltin` 已删除，`DashboardCatalog.cardBindings` 已移除；卡片只保留“声明式 `ui.json` + 通用模板兜底”两条路径。本文中出现的 `customBuiltin` / 宿主专用 Dart 卡片描述均为历史方案。
> 2026-12-14 修订：第 1 节「插件不能提供 Widget」与「不含自定义卡片」两条决策已由 [`dashboard-widget-host-plan.md`](./dashboard-widget-host-plan.md) 反转——插件用 `ui.json` 提供卡片组件与配置界面（宿主统一渲染并约束尺寸/三态）。两文冲突时以 widget 宿主方案为准。
> 关系：本文是 [`dashboard-module-plan.md`](./dashboard-module-plan.md) 的下一阶段方案，不替代该文已完成的模块化改造；两文冲突时以本文为准，完成后回写旧文状态。
> 定位：**数据大盘**只负责用户关心的数据流整理与展示（面板目录、顶部实时面板、指标刷新）；**提醒中心**专职提醒用户（日记提醒、条件提醒、可配置的提醒方式）。

---

## 1. 目标与边界

数据大盘负责回答：**什么信息，在什么时候，以什么方式占用用户注意力。**

包含：

- 独立页面：只展示数据面板，默认优先展示前 12 个，不设面板数量上限；页面不再出现提醒入口或提醒卡片。
- 顶部实时面板：用户从全部面板中独立选择最多 4 个，作为最高曝光位。
- 插件贡献：插件声明面板元数据、指标、数据源和样式参数；不提供卡片 Widget。
- 通用卡片：数据大盘按统一规范渲染卡片，保证信息层级、空态、错误态、紧凑尺寸一致。
- 提醒：不在大盘范围内；日记提醒与基于面板指标的阈值规则提醒统一放在「提醒中心」。
- 投递：由提醒中心负责，支持轻提示、确认弹窗、托盘提醒、提示音、静默入列表，全局默认 + 单条规则覆盖。

不包含：

- 任务调度机制与执行记录，仍归 `modules/task/`。
- 插件工具页入口与配置弹窗，仍归 `composition/plugin_registry.dart` + `services/plugins/`。
- 用户注册第三方插件；插件仍是编译期声明。
- 页面级“选择哪些面板显示/隐藏”的能力；页面固定展示全部面板，只保留顶部 4 个的选择。
- 插件自由布局或完整自定义卡片；仅保留内置面板的受控自定义内容区。
- 应用完全退出后的系统级提醒；提醒依赖应用/托盘常驻进程。
- 系统级通知气泡：现有 `tray_manager` 不带通知 API，v1 用托盘图标提示文字 + 右键菜单「待确认提醒（N）」兜底；真正的系统 toast 另立依赖方案。

---

## 2. 已确认决策

1. **插件贡献收紧**
   - 插件只提供：面板元数据、指标定义、数据源、样式参数。
   - 卡片 UI 统一由数据大盘渲染。
   - 插件不能提供 Widget；内置面板可保留少量专用卡片（如提醒、正在播放）。

2. **页面与曝光位**
   - 页面不设面板数量上限，全部可用面板固定展示。
   - 默认按 `priority` 排序，首屏优先展示前 12 个；其余可通过滚动/“显示全部”看到。
   - 顶部实时面板最多 4 个，从全部可用面板中独立选择，不是页面列表前 4 个。
   - 顶部不足 4 个时允许留空，不自动补位。

3. **条件提醒**
   - 规则模型：`面板 + 指标 + 比较符 + 阈值`。
   - 达标触发一次；允许手动复位；值回落到阈值以下后自动重新武装。
   - v1 只支持数值指标；状态/文本指标不可配条件。
   - 先不做持续时间、冷却、重复提醒、复杂组合条件。

4. **提醒投递**
   - 前台：`toast` 或必须手动确认的阻塞弹窗。
   - 后台/最小化：托盘通知；点击回到应用并打开提醒中心的「条件提醒」区块。
   - 确认状态、待确认提醒必须落盘，重启后继续提醒到位。

5. **命名**
   - 对外展示名统一为「数据大盘」。
   - 内部模块目录、导航 id、配置键保持 `dashboard`，只改展示文案，避免无谓迁移。
   - 这是整体梳理，不是局部改名。

---

## 3. 现状与差距

| 能力 | 现状 | 差距 |
| --- | --- | --- |
| 面板定义 | `modules/dashboard/domain/dashboard_panel.dart:8` 的 `DashboardPanel` 只有元数据，不含 Widget | 需要扩展指标、展示类型、样式、优先级 |
| 数据源 | `dashboard_data_source.dart:12` 只声明 start/stop/refresh | 刷新结果没有结构化指标，条件规则无法消费 |
| 刷新结果 | `dashboard_refresh_result.dart:6` 只有 `ok/message/duration` | 需要 `metrics` 快照 |
| 面板目录 | `composition/dashboard_catalog.dart:24` 集中写死 9 个面板与卡片绑定 | 需要合并插件贡献，且插件不提供卡片 |
| 插件声明 | `services/plugins/app_plugin.dart:11` 只有工具/配置字段；注释明确“插件不再直接声明面板”（`:9-10`） | 需要新增受控的数据大盘贡献声明，并更新注释与文档 |
| 顶部面板 | `dashboard_service.dart:128` 取已选列表前 4（`maxWidgets`） | 需要独立 `dashboardHomePanelIds` 配置 |
| 页面数量 | `dashboard_service.dart:65` 限制 `maxDashboardWidgets = 12` | 页面不设上限；12 只是默认首屏展示数 |
| 条件提醒 | 现有 `ReminderService` 只做到点提醒，`onNotify` 单一回调（`reminder_service.dart:25`） | 需要规则引擎、状态机、多种投递方式 |
| 投递 | 现有提醒通知回调 + `TrayService` 各自独立 | 需要统一注意力投递队列与托盘兜底 |
| 命名 | `nav_sections.dart:166` 标题为「大盘」 | 改为「数据大盘」，id 保持 `dashboard` |

---

## 4. 目标架构

```text
lib/modules/dashboard/
  domain/
    dashboard_panel.dart          # DashboardPanelSpec：元数据 + 指标引用 + 展示/样式
    dashboard_metric.dart         # 指标值、单位、比例、状态、更新时间
    dashboard_data_source.dart    # 数据源契约（refresh 返回指标）
    dashboard_refresh_result.dart # ok/message/duration + metrics
    dashboard_snapshot.dart       # 面板 + 指标 + 刷新状态快照
    attention_rule.dart           # 规则、比较符、投递方式、运行状态
    attention_event.dart          # 一次触发事件（可持久化的待确认项）
  application/
    dashboard_service.dart        # 目录合并、页面/顶部选择、刷新调度、快照
    attention_rule_service.dart   # 规则评估、状态机、复位
    attention_delivery.dart       # toast/确认弹窗/托盘投递与队列
    reminder_service.dart         # 现有日记提醒，继续保留
    panel_scheduler.dart          # 拉取型刷新 ↔ task
  data/
    attention_rule_store.dart     # 规则与状态持久化
  presentation/
    dashboard_page.dart           # 全部面板页
    dashboard_panel.dart          # 顶部 4 个实时面板
    dashboard_manager_dialog.dart # 顶部选择 + 规则管理入口
    cards/                        # 通用卡片 + 内置专用卡片
    attention/                    # 确认弹窗、规则编辑器、待确认列表

lib/composition/
  dashboard_catalog.dart          # 内置贡献 + 插件贡献的唯一装配点
  plugin_registry.dart            # 插件工具入口；同时提供贡献 id 绑定
```

依赖方向遵守 `doc/architecture.md`：

- `modules/dashboard` 可以依赖 `task`、`data`、`core`。
- `modules/task` 不得依赖 `dashboard`。
- `composition` 是唯一同时认识插件与数据大盘的装配层。
- 插件贡献契约放在 `modules/dashboard/domain`；`services/plugins` 与 `modules` 同层，允许引用纯数据契约，但不得引用 `dashboard/presentation`。
- 若架构门禁认为 `services/plugins -> modules/dashboard/domain` 不可接受，则退化为 `AppPlugin.dashboardContributionId` + `composition` 中的 `contributionId -> DashboardContribution` 映射，插件本身不 import 大盘展示层。

---

## 5. 核心契约

### 5.1 面板与指标

```dart
enum DashboardDisplayKind {
  number,
  progress,
  status,
  text,
  customBuiltin, // 仅内置面板可用，插件贡献校验时拒绝
}

class DashboardPanelSpec {
  final String id;              // 全局唯一、稳定，沿用现有面板 id
  final String ownerId;         // 插件 id 或 'builtin'
  final int priority;           // 越小越靠前；同值按 id 稳定排序
  final String title;
  final String description;
  final String group;
  final IconData icon;
  final DashboardDisplayKind display;
  final DashboardStyle style;
  final List<String> metricIds; // 本面板展示/规则可用的指标
  final String? dataSourceId;
  final Duration? refreshInterval;
  final Future<bool> Function()? isReady;
}

class DashboardMetric {
  final String id;              // 约定为 '<panelId>.<metric>'，全局唯一
  final String label;
  final num? value;             // 条件规则只读这个字段
  final String unit;            // '%' / 'MB' / 'count' ...
  final double? ratio;          // 0..1，进度类展示用
  final String text;            // 非数值指标的展示文本
  final DashboardMetricStatus status;
  final DateTime updatedAt;
}

enum DashboardMetricStatus { normal, warning, error, unavailable }
```

`DashboardStyle` 只允许表现层 token，不允许布局：

- `accent`：主题语义色或种子色，自动适配明暗主题。
- `icon`、`valueFormat`、`precision`、`progressColors`。
- 不允许自定义字号、间距、卡片尺寸、网格布局、外层装饰。

### 5.2 插件贡献

```dart
class DashboardContribution {
  final String pluginId;
  final int schemaVersion;                 // 从 1 开始
  final List<DashboardPanelSpec> panels;
  final List<DashboardDataSource> dataSources;
}
```

约束：

- `DashboardContribution` 不包含 Widget、BuildContext、Build 回调。
- 一个数据源可以服务多个面板（如 OpenCode 三个额度面板共用一个源）。
- `panels[].id` 与 `metricIds` 全局唯一，重复时装配期直接失败并记录日志，不允许静默覆盖。
- `display == customBuiltin` 只允许 `ownerId == 'builtin'`。
- 插件贡献受 `TerminalCompatibility` 过滤：在分身/非主终端上不注册只属于主终端的面板。

`AppPlugin` 只增加一个稳定的贡献关联字段，不直接持有 Widget：

```dart
class AppPlugin {
  // ...
  final String? dashboardContributionId; // null 表示该插件不提供数据大盘能力
}
```

`composition/dashboard_catalog.dart` 负责：

1. 收集内置面板贡献。
2. 读取 `PluginRegistry` 中已注册插件的 `dashboardContributionId`，找到对应贡献。
3. 校验 id 唯一、样式合法、指标存在、数据源存在。
4. 按 `TerminalCompatibility` 过滤。
5. 调 `DashboardService.registerCatalog(...)`。

### 5.3 数据源与刷新结果

```dart
class DashboardRefreshResult {
  final bool ok;
  final String message;
  final Duration duration;
  final Map<String, DashboardMetric> metrics; // 新增；key 为 metric id
}
```

- 旧调用方可继续只返回 `ok/message/duration`，`metrics` 默认空。
- 数据源负责采集、换算单位、给出 `ratio` 与 `status`；卡片只负责展示，不做业务换算。
- 规则引擎在每次刷新结果写入快照后评估；流式数据源在通知监听者时同样更新快照并评估。
- 高频数据源可以限制规则评估频率，但 v1 先保持简单：每次快照变更评估，靠规则状态机防重复。

### 5.4 条件规则

```dart
enum AttentionComparator { gte, gt, lte, lt }
enum AttentionDelivery { toast, confirm }
enum AttentionPhase { armed, fired, acknowledged }

class AttentionRule {
  final String id;
  final String panelId;
  final String metricId;
  final AttentionComparator comparator;
  final num threshold;
  final AttentionDelivery delivery;
  final bool enabled;
}

class AttentionRuleState {
  final AttentionPhase phase;
  final DateTime? lastFiredAt;
  final DateTime? deliveredAt;     // toast 已展示 / 确认弹窗已展示
  final DateTime? acknowledgedAt;  // 用户确认/复位
}
```

状态机：

```text
armed --条件成立--> fired --用户确认/复位--> acknowledged
armed --条件不成立--> armed
fired --条件不成立--> armed
acknowledged --条件不成立--> armed
```

规则：

- 条件成立时只触发一次；`fired` / `acknowledged` 期间不重复触发。
- 手动复位把 `fired` 置为 `acknowledged`；即使指标仍高于阈值，也不立即再次提醒，直到条件不再成立后重新武装。
- 这是 v1 的防抖动策略；持续时间、冷却、重复提醒后续再加。
- 规则只允许选择 `value != null` 的数值指标；单位跟随指标，阈值输入与指标同单位。
- 规则被删除/禁用时清理状态；应用启动时按已保存规则重新评估。

---

## 6. 数据流

### 6.1 启动装配

```text
main.dart
  -> DashboardCatalog.install()
       -> 内置贡献 + PluginRegistry 贡献
       -> 校验/过滤/去重
       -> DashboardService.registerCatalog()
       -> DashboardCardRegistry 只注册内置 custom 卡片
  -> AttentionRuleStore.load()
  -> 未确认的 confirm 事件重新进入投递队列
```

### 6.2 刷新与规则

```text
PanelScheduler / 流式数据源
  -> dataSource.refresh() / notifyListeners()
  -> DashboardService 写入 DashboardSnapshot（面板 + 指标 + 结果）
  -> AttentionRuleService.evaluate(snapshot)
  -> 命中的规则生成 AttentionEvent
  -> AttentionDelivery
       -> 前台: toast 或阻塞确认弹窗
       -> 后台/最小化: TrayService 通知 + 待确认队列
```

### 6.3 页面与顶部

```text
DashboardService
  -> panels: 全部可用面板（按 priority 排序，页面不截断）
  -> pagePanels: 默认首屏渲染前 12 个，其余滚动/展开
  -> homePanels: 面板配置（dashboard_panels.json）对应面板，最多 4 个
```

同一份 `DashboardSnapshot` 同时驱动页面与顶部，避免两套采集逻辑。

---

## 7. 页面与交互

### 7.1 数据大盘页

- 顶部：刷新状态、最近刷新时间、自动刷新开关、刷新间隔、规则管理入口。
- 顶部曝光位选择：展示当前 4 个，点击进入选择器；选择器列出全部面板，支持搜索。
- 面板区：全部可用面板按 `priority` 排序；首屏默认渲染前 12 个，提供“显示全部”。
- 每个卡片统一外壳：标题、状态、指标、最近更新时间、错误/空态、点击行为。
- 已置顶的面板在页面卡片上有明确标记；取消置顶不影响页面展示。
- 不提供页面级隐藏/选择；所有面板固定存在。

### 7.2 顶部实时面板

- 固定最多 4 个槽位；不足 4 个时显示空槽，不自动补位。
- 使用紧凑卡片；插件只能通过样式参数影响颜色/图标/格式，不能改变布局。
- 指标不可用或数据源失败时显示统一错误态，不让单个面板拖垮顶部。
- 点击卡片打开数据大盘页并定位到对应面板。

### 7.3 规则管理

- 规则列表：面板、指标、条件、阈值、投递方式、启用状态、当前状态（armed/fired/acknowledged）。
- 新建/编辑：先选面板，再选数值指标，再设比较符与阈值，最后选投递方式。
- 提供当前值预览，避免用户填错单位。
- 每条规则可“复位”；复位后状态为 acknowledged，条件回落后自动重新武装。
- 规则变更后立即重新评估一次，不等待下一个刷新周期。

### 7.4 提醒 UX（提醒中心）

入口：侧栏「提醒中心」分区，分「日记提醒」和「条件提醒」两个区块；顶部横幅与托盘菜单点击后也跳到这里，不再跳日记页或数据大盘。

提醒方式（`AttentionDeliveryKind`）：

- `toast`：使用 `lib/core/app_feedback.dart`，不阻塞操作；同一规则只提示一次，状态落盘。
- `confirm`：阻塞弹窗，`barrierDismissible = false`，必须点击“知道了”或“复位”；确认后写 `acknowledgedAt`。
- `tray`：托盘提示文字，事件留在提醒中心列表里。
- `sound`：播放用户选择的提示音（独立 `AudioPlayer`，不打断正在听的音乐），事件留在列表里。
- `silent`：不弹窗不提示，只在提醒中心列表留一条记录。

设置：提醒中心顶部「提醒方式」卡片配置全局默认方式、提示音文件、音量、后台托盘开关，落盘到数据目录 `reminder_preferences.json`。规则编辑器中可为单条规则选择具体方式或「跟随全局设置」；旧规则里已保存的方式继续有效。

- 后台/最小化：应用内提示改走托盘兜底；点击托盘菜单聚焦应用并打开提醒中心的条件提醒区块。
- 多个 `confirm` 提醒按 FIFO 排队，一次只弹一个；全部事件在列表里可查看与确认。
- 启动时恢复未确认的 `confirm` 事件；已投递且未复位的规则不重复提醒。

---

## 8. 持久化与迁移

### 8.1 新增配置

顶部面板配置保存在账号级模块目录的 `dashboard_panels.json`（`DashboardPanelStore`，未登录沿用数据目录；随 `dashboard_panels` 模块同步）：

- `homePanelIds`：顶部面板 id 与顺序，最多展示 4 个；展示归一化时过滤本机不存在的面板，存储保留原 id，避免跨设备时删掉别的设备的面板。
- 整份选择是同步模块 `dashboard_panels` 的单条记录 `home_panels`（payload `{homePanelIds: [...]}`），按 LWW 整份覆盖。
- 自动刷新偏好 `dashboardAutoRefresh` / `dashboardRefreshMinutes` 仍在 `config.json`（本机运行偏好，不同步）。

规则、运行状态与未确认的 confirm 事件单独保存为数据目录下 `dashboard_rules.json`，避免动态状态频繁改写 `config.json`（`events` 用于重启后恢复待确认提醒）；全局提醒方式与提示音设置保存在同目录的 `reminder_preferences.json`，两者都走原子替换与损坏回退：

```json
{
  "version": 1,
  "rules": [
    {
      "id": "rule_opencode_rolling_80",
      "panelId": "opencode_quota.rolling",
      "metricId": "opencode_quota.rolling.usedPercent",
      "comparator": "gte",
      "threshold": 80,
      "delivery": "confirm",
      "enabled": true
    }
  ],
  "states": {
    "rule_opencode_rolling_80": {
      "phase": "fired",
      "lastFiredAt": "2026-12-11T10:00:00+08:00",
      "deliveredAt": "2026-12-11T10:00:01+08:00",
      "acknowledgedAt": null
    }
  },
  "events": [
    {
      "id": "rule_opencode_rolling_80@1",
      "rule": { "...": "规则定义快照" },
      "panelTitle": "5 小时额度",
      "metric": { "...": "指标快照" },
      "firedAt": "2026-12-11T10:00:00+08:00"
    }
  ]
}
```

写入使用原子替换（临时文件 + rename），损坏时回退空规则并记录 `ERROR`。

### 8.2 旧配置迁移

- 旧 `config.json` 顶部面板键（`dashboardHomePanelIds` 与更早的 `dashboardPlugins`，`app_config.dart:369`）：
  - 仅用于一次性迁移：首次读到 `dashboard_panels.json` 不存在时，取其 id 写入模块存储并清掉两个旧键。
  - 若旧配置为空，顶部默认取 `priority` 最高的前 4 个；默认展示不落盘，避免把默认值当用户配置同步出去。
  - 旧键里的未知 id 原样迁入存储，展示时过滤（不再写回 config.json）。
- `maxDashboardWidgets`（`dashboard_service.dart:65`）不再参与页面限制；保留读取以兼容旧版本回滚，新版本不写。
- 现有面板 id 保持不变，避免旧配置失效。
- 日记提醒数据与表结构不动。

### 8.3 命名迁移

- `nav_sections.dart:166`：标题改为「数据大盘」。
- 页面标题、空态、按钮、日志 tag 中的「大盘」文案统一为「数据大盘」。
- 内部 id `NavSectionId.dashboard`、`dashboardPlugins`、`dashboard:refresh` 等全部保持，不做重命名。
- 更新 `test/nav_sections_test.dart` 等断言标题的测试。

---

## 9. 文件改造清单

新增：

- `lib/modules/dashboard/domain/dashboard_metric.dart`
- `lib/modules/dashboard/domain/dashboard_contribution.dart`
- `lib/modules/dashboard/domain/attention_rule.dart`
- `lib/modules/dashboard/domain/attention_event.dart`
- `lib/modules/dashboard/application/attention_rule_service.dart`
- `lib/modules/dashboard/application/attention_delivery.dart`
- `lib/modules/dashboard/data/attention_rule_store.dart`
- `lib/modules/dashboard/presentation/cards/dashboard_metric_card.dart`（通用卡片）
- `lib/modules/dashboard/presentation/attention/rule_editor_dialog.dart`
- `lib/modules/dashboard/presentation/attention/attention_confirm_dialog.dart`
- `lib/modules/dashboard/presentation/attention/pending_attention_list.dart`

修改：

- `lib/modules/dashboard/domain/dashboard_panel.dart`：扩展 `DashboardPanelSpec`。
- `lib/modules/dashboard/domain/dashboard_data_source.dart`：刷新契约带指标。
- `lib/modules/dashboard/domain/dashboard_refresh_result.dart`：新增 `metrics`。
- `lib/modules/dashboard/domain/dashboard_snapshot.dart`：新增指标快照。
- `lib/modules/dashboard/application/dashboard_service.dart`：目录合并、页面/顶部选择、快照。
- `lib/modules/dashboard/application/reminder_service.dart`：通知走统一投递抽象（保持现有日记提醒行为）。
- `lib/modules/dashboard/presentation/dashboard_page.dart`：全部面板 + 前 12 + 置顶选择。
- `lib/modules/dashboard/presentation/dashboard_panel.dart`：顶部 4 槽位。
- `lib/modules/dashboard/presentation/dashboard_manager_dialog.dart`：改为顶部选择 + 规则入口。
- `lib/modules/dashboard/presentation/dashboard_card_registry.dart`：只保留内置 custom 卡片注册；插件不可用。
- `lib/composition/dashboard_catalog.dart`：合并内置与插件贡献，校验、过滤、注册。
- `lib/composition/plugin_registry.dart`：为需要贡献面板的插件绑定 `dashboardContributionId`。
- `lib/services/plugins/app_plugin.dart`：新增 `dashboardContributionId`，更新“插件不拥有面板”的注释。
- `lib/data/app_config.dart`：新增顶部面板 id 读写；旧 `dashboardPlugins` 只读迁移。
- `lib/core/nav_sections.dart`：标题改「数据大盘」。
- `lib/screens/home_shell.dart`：页面与顶部面板接线、待确认提醒入口。
- `lib/services/tray_service.dart`：托盘通知、待确认数量、点击打开数据大盘。
- `doc/architecture.md`、`doc/dashboard-module-plan.md`、`doc/data-dashboard-plan.md`：同步状态与边界。

---

## 10. 实施阶段

> 落地状态：P0 领域契约与纯数据测试、P1 贡献装配与通用卡片、P2 页面/顶部重构与命名、
> P3 规则引擎与落盘、P4 投递/确认弹窗/规则中心均已实现；P5 的静态门禁已通过，
> `flutter test` 待本机 Windows SDK 环境修复后复跑。规则编辑器只列已产生数值的指标，
> 新面板需要先刷新一次大盘才能配置阈值。

### P0：契约与测试先行

- 新增指标、贡献、规则领域模型；扩展刷新结果与快照。
- 先写纯 Dart 测试：指标单位、比较符、规则状态机、id 去重、旧配置迁移。
- 验收：`dart test` 覆盖状态机与迁移；不改 UI 行为。

### P1：插件贡献与通用卡片

- `AppPlugin` 增加贡献 id；`DashboardCatalog` 合并内置与插件贡献。
- 插件贡献校验：id 唯一、`customBuiltin` 仅内置、样式合法、指标引用存在。
- 通用卡片按 `display + style + metrics` 渲染；内置提醒/音乐保留专用卡片。
- 验收：现有 9 个面板全部由贡献声明；插件无法注册 Widget。

### P2：页面重构与命名

- 页面展示全部面板，首屏前 12；顶部 4 个独立选择。
- 顶部选择器、置顶标记、错误态、紧凑卡片。
- 「数据大盘」文案替换；内部 id 不变。
- 验收：页面无数量上限；顶部 4 个与页面列表解耦；旧 `dashboardPlugins` 迁移正确。

### P3：条件规则引擎

- `AttentionRuleService`：评估、触发一次、手动复位、回落后重新武装。
- `attention_rule_store.dart`：规则与状态落盘、原子写入、损坏回退。
- 规则编辑器：面板/数值指标选择、阈值、投递方式、当前值预览。
- 验收：80% 阈值用例只在越线时触发一次；复位后仍高于阈值不重复；回落后再越线会再次触发。

### P4：提醒投递与托盘

- `AttentionDelivery`：toast、阻塞确认弹窗、FIFO 队列。
- 前台/后台判定；后台走托盘通知；点击聚焦并打开待确认列表。
- 启动恢复未确认 confirm 提醒；toast 已展示的不重复。
- 验收：确认弹窗不可点击遮罩关闭；重启后未确认提醒仍在；托盘点击能回到应用。

### P5：清理与文档

- 移除页面选择与 `maxDashboardWidgets` 限制的使用；保留旧键只读兼容。
- 收敛 `DashboardCardRegistry`，只允许内置 custom。
- 更新架构文档、`doc/README.md` 索引、测试和门禁基线。
- 验收：`./tool/check.ps1` 全绿；`dart run tool/check_architecture.dart` 无新增反向依赖。

---

## 11. 测试与验收

必须覆盖：

- 领域：比较符边界、阈值相等、非数值指标拒绝、状态机四态迁移、规则禁用/删除。
- 装配：重复面板 id、缺失数据源、非法指标引用、插件 `customBuiltin` 拒绝、终端兼容过滤。
- 配置：旧 `dashboardPlugins` → `dashboardHomePanelIds`、未知 id 清理、最多 4 个。
- 页面：全部面板可见、首屏前 12、顶部恰好最多 4、空槽不自动补位。
- 投递：toast 仅一次、confirm 不可绕过、后台托盘、重启恢复、多个提醒 FIFO。
- 命名：导航标题、页面标题、日志/文案统一为「数据大盘」，内部 id 未变。
- 回归：现有日记提醒、面板刷新、任务执行记录不受影响。

门禁：

```bash
./tool/check.ps1
dart run tool/check_architecture.dart
```

---

## 12. 风险与后续

- **应用完全退出后无法提醒**：v1 明确只在应用/托盘常驻时工作；若需要退出后提醒，另立系统级后台服务方案。
- **高频指标导致规则抖动**：v1 用“触发一次 + 复位后需回落后再武装”防抖；后续按需增加持续时间/冷却。
- **指标单位不统一**：插件贡献必须声明单位，规则编辑器展示当前值与单位；装配期校验数值指标。
- **顶部空间有限**：只允许样式参数，不允许布局；紧凑卡片统一处理溢出与错误态。
- **分层门禁**：若 `services/plugins` 引用 `modules/dashboard/domain` 被判定为反向依赖，改用 `dashboardContributionId` + 组合层映射，不改产品模型。
- **样式碎片化**：样式只接受语义 token，不接受任意颜色/字号；需要新增样式字段时先评审。
- **插件生态表达力不足**：先收紧；确有 3–5 个插件被通用卡片卡住，再评估开放“内容区自定义”（仍由数据大盘提供外壳与指标快照）。
- **规则编辑器依赖已有指标**：v1 不单独声明指标类型，编辑器只能列当前快照中已有数值的指标；新面板需先刷新一次。后续可给 `DashboardPanel` 增加静态指标定义，去掉这一步。
