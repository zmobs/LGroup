# 「数据看点」Widget 宿主化方案（复用 ui.json DSL）

> 状态：**P1–P2 已实施（2026-12-14）**；P3–P4 待做。P2 首个试点：OpenCode「5 小时额度」面板改用 `ui.json` 卡片，其余面板保持 Dart 专用卡（混合模式）。
> **2026-12-20 更新**：P3/P4 已一并完成，且不再保留“混合模式”：`customBuiltin` 与 `DashboardCardRegistry` 的 Dart 构建器都已删除；OpenCode 四个面板、系统信息与音乐正在播放全部改用声明式卡片，旧版座右铭市场包由宿主通用兜底卡（`composition/builtin_dashboard_cards.dart`）承接。当前实现以本文 §4.7 与 [`architecture.md`](./architecture.md) 为准。
> 修订说明：本版把前一版「插件提供 Dart `WidgetBuilder`」的路线改为**复用仓库既有的 `ui.json` 声明式 DSL**（见 [`plugin-ui-spec.md`](./plugin-ui-spec.md) S1–S5 已实施、[`plugin-ui-runtime.md`](./plugin-ui-runtime.md) §0「DSL 只用于配置表单和大盘面板这类简单界面」）。不自建第二套 UI 协议。
> 关系：本文有意反转 [`data-dashboard-plan.md`](./data-dashboard-plan.md) 中「插件不能提供 Widget」「不含自定义卡片」两条已确认决策；确认落地后回写该文状态，并更新 [`architecture.md`](./architecture.md) §数据看点、提醒工具与实时面板 与 [`ui-conventions.md`](./ui-conventions.md) 术语表。
> 定位：数据看点 = **高曝光的 widget 宿主**；插件 = 用 `ui.json` 描述卡片与配置界面的 widget provider；宿主用 `PluginUiRenderer` 渲染，组合层编译期装配。

---

## 1. 现状：数据看点目前给插件的 UI 能力是什么

**现状不是 DSL。** 数据看点当前没有接 `ui.json`，它给插件的"UI 能力"只有一个很窄的模板集合：

- `DashboardDisplayKind { number, progress, status, text, customBuiltin }` —— 四选一模板；
- `DashboardStyle { accent, icon, valueFormat, precision, progressColor }` —— 只影响颜色、图标、数字格式、精度，不能改布局/字号/间距；
- `customBuiltin` 不是说插件能画，而是"用**宿主**在 `DashboardCatalog.cardBindings` 里注册的 Dart 专用卡片"。

也就是说，插件现在只能声明"按哪种模板渲染"，卡片 UI 全由宿主写死。这比仓库已有的 DSL 窄得多。

而 DSL 侧已经具备的东西（`lib/widgets/plugin_ui/`）：

- `PluginUiRenderer`：按 `ui.json` 节点树构建 Flutter Widget；
- `PluginUiController`：`state` / `form` / `ui` / `env` 四个绑定根 + 动作调度 + 条件显示；
- `PluginPageHost`：完整的页面宿主（onLoad、表单、动作、关闭），座右铭配置页已经在用；
- `parsePluginUiDocument` 校验 + 白名单组件 + schemaVersion 1。

**结论：应当让数据看点复用这套 DSL，把"四选一模板"升级成"插件用 JSON 组件树描述卡片"。**

---

## 2. 概念映射

| Android widget | 本项目（目标） | 现状 |
| --- | --- | --- |
| Launcher 桌面栅格 | `DashboardPage` 的 `Wrap`（1–4 列） | 已有 |
| 桌面 widget 行 / 固定槽位 | 顶部 `DashboardHomePanel`，`maxWidgets = 4`，空位不回填 | 已有 |
| `AppWidgetProvider` 提供 `RemoteViews` | 插件提供 **card `ui.json` 文档**（JSON 组件树），`PluginUiRenderer` 渲染 | **新增** |
| configure activity | 插件提供 **settings `ui.json` 文档**，`PluginPageHost` 放进宿主弹窗 | **新增** |
| `AppWidgetManager` 更新 | `DashboardService` + `PanelScheduler` + `DashboardSnapshot` | 已有 |
| RemoteViews 的受约束视图 | `plugin-ui-spec.md` 的组件白名单 + token（不允许原始宽高/颜色） | 已有 |
| widget 数据更新 | 把指标注入 `PluginUiController.state`，`onLoad`/动作驱动 | **新增** |

---

## 3. 目标与非目标

包含：

- 插件通过 `ui.json` 提供卡片组件与配置界面，宿主只用 `PluginUiRenderer` / `PluginPageHost` 渲染。
- 宿主仍控制外壳尺寸（页面 168px / 顶部 116px）、三态、栅格与槽位。
- 卡片通过既有绑定根（`state` / `env`）拿指标与 `compact` 标记，通过动作（`dashboard.refresh` / `dashboard.open_settings`）与宿主交互。
- 无 `cardUi` 的插件继续走 `DashboardMetricCard` 通用卡；复杂卡片保留 `customBuiltin` Dart 专用卡作为补充。

不包含：

- 新增第二套 UI 协议、自定义 Widget builder API（前一版路线作废）。
- 插件热加载 / 第三方动态插件：仍是编译期装配，ui.json 来自插件包。
- 插件改外层尺寸、颜色、字号：仍受 token + 卡片槽位约束。
- 系统级桌面 widget；条件提醒/提醒中心仍归 `attention/` 与 `reminders/`。

---

## 4. 总体设计

### 4.1 贡献声明

`DashboardContribution` 增加两个可选字段（tier 3，纯字符串/文档引用，不含 Widget）：

```dart
class DashboardContribution {
  // 现有：panels / dataSources
  final String? cardUi;       // 卡片 ui.json 路径（按 panel id 或直接一份文档）
  final String? settingsUi;   // 配置界面 ui.json 路径，对应 configure activity
}
```

组合层用既有 `parsePluginUiDocument` 载入并校验，注册进 `DashboardCardRegistry`（按 panel id 绑定）。不需要改 `manifest.json` schema 时，也可把这两个入口作为 `ui.json` 里的 `dashboard` 段解析——**实现时二选一，优先不破坏现有插件包格式**。

### 4.2 指标绑定（宿主 → DSL）

宿主为每张卡片建一个 `PluginUiController`，注入：

- `state.metrics`：按 `panel.metricIds` 过滤后的指标 map。由于指标 id 自带点号，宿主把它**按 `.` 拆成嵌套 map**（否则 DSL 路径解析器逐段读取会落空）：
  `state.metrics.opencode_quota.rolling.usedPercent.value`。
  每个叶子含 `id / label / value / text / unit / ratio / status / updatedAt`。
- `state.panel`：`{id, title, description}`。
- `env.compact`：`true` = 顶部槽位，`false` = 数据看点页大卡片。
- dispatcher：复用插件自己的动作注册表，再由宿主补两个内置动作：
  - `dashboard.refresh` —— 调 `DashboardService.refreshNow()`；
  - `dashboard.open_settings` —— 打开该面板的 settings ui.json。

`onLoad` 可用来在卡片首次出现时加载一次数据；后续刷新由 `DashboardSnapshot` 变化时宿主重建/更新 controller 注入的 `state.metrics`。

### 4.3 卡片渲染 profile

在 `plugin-ui-spec.md` 增补一节「dashboard card profile」：

- 根节点只允许 `column` / `row` / `section`；
- 可用组件：`text` / `status` / `progress` / `keyValue` / `divider` / `spacer`；
- 紧凑槽位（`env.compact == true`）下禁用 `repeater` / `list` / `image`，避免撑破 116px；
- 不允许原始 `width` / `height` / `color` / `fontSize`（沿用 token 规则）；
- 三态：无指标显示空态文本，刷新失败显示 `tone: error` 的 `status`。

宿主把渲染结果塞进现有固定尺寸外壳；DSL 不参与布局。

### 4.4 配置界面（Android configure activity）

settings ui.json 用现有 `PluginPageHost` 渲染，宿主在 `DashboardManagerDialog` 行尾齿轮与卡片入口处弹 `AlertDialog` 承载：

- 表单、onLoad、保存动作、错误提示全部复用 DSL 既有语义（座右铭配置页已是范例）；
- 保存后宿主重新执行 `panel.isReady()`，更新勾选可用态；
- 无 settingsUi 的面板不显示齿轮，不用全局提示打扰。

### 4.5 装配与校验时机

`DashboardCatalog.install()`：

1. `DashboardService.registerCatalog(panels:, dataSources:)`（不变）；
2. 过渡期保留 `DashboardCardRegistry.registerAll(cardBindings)`（现有 5 张 Dart 卡）；
3. 遍历 contributions，对有 `cardUi` / `settingsUi` 的面板注册 DSL 文档；
4. 把 `customBuiltin` 必须有卡片的校验从 `_buildPanels()` 静态初始化移到此处，判据改为 `DashboardCardRegistry.has(panel.id)`（含 DSL 卡）。

---

## 5. 分层与架构门禁

| 文件 | 层号 | 允许依赖 |
| --- | --- | --- |
| `modules/dashboard/domain/*` | 3 | 纯数据契约，不放 Widget / ui.json 渲染类型 |
| `modules/dashboard/presentation/*` | 4 | `widgets/plugin_ui/*`（4）、domain、`DashboardService` |
| `widgets/plugin_ui/*` | 4 | 既有 DSL 渲染器，不改层 |
| `composition/dashboard_catalog.dart` | 6 | 任意层，负责载入/校验/装配 |

要点：

- provider 声明只放**字符串路径或已解析文档**（tier 3），不 import `widgets/`（tier 4）；渲染只在 presentation/composition。这样**不新增反向依赖基线**。
- 顺带下调存量基线：迁移「正在播放」卡后，删掉 `lib/modules/dashboard/presentation/cards/music_now_playing_card.dart` 的 `AppScope` import，并删除 `tool/architecture_guard.dart` 中 `music_now_playing_card.dart: 1` 那条（扫描会提示可下调）。`reminder_panel_dialog.dart: 1` 无关，保留。
- 不制造纯转发文件（`reexport-shim` allowlist 为空）。
- 门禁：`dart run tool/check_architecture.dart`，最终随 `./tool/check.ps1` 通过。

---

## 6. 分阶段实施

### P0 文档与决策回写 ✅ 已实施

- `data-dashboard-plan.md` 顶部状态行标注两条决策由本文反转。
- `plugin-ui-spec.md` 增补「dashboard card profile」一节（§4.6）。
- `architecture.md` §324–345 增加 widget 宿主化说明；`ui-conventions.md` 补术语：插件卡片 = widget，数据看点 = 宿主，顶部 4 槽 = 桌面 widget 行。

### P1 宿主侧 DSL 接入（零行为变化）✅ 已实施

- 新增 `modules/dashboard/presentation/dashboard_card_ui.dart`：`DashboardCardUiBinding` / `DashboardCardUiHost` / `DashboardCardDispatcher` / `showDashboardCardSettingsDialog`。
- `DashboardCardRegistry` 增加 `registerDsl` / `dslFor` / `has`（含 DSL），`buildPanel` 优先级改为 DSL → 旧 Dart 卡 → 通用卡。
- 新增 `test/dashboard_card_ui_test.dart`（指标绑定、compact 切节点、刷新动作、配置弹窗），全部通过。
- **P2 待做**：`DashboardContribution` 的 `cardUi` / `settingsUi` 随首个试点卡一起落地。

### P2 试点迁移 ✅ 已实施（首个试点换成 OpenCode 5 小时额度）

- 选 **OpenCode「5 小时额度」** 而非座右铭：它有现成 `ratio` 指标、无卡片专属配置，正好端到端验证指标绑定；座右铭无 `DashboardDataSource`，需要额外的状态注入通道，留到后续。
- `DashboardPanel` 增加可选 `cardUiAsset`；`assets/plugins/com.dobuilder.opencode_quota/card_rolling.json` 用 `text` + `progress` 绑定 `state.metrics.opencode_quota.rolling.usedPercent.ratio`。
- `DashboardCatalog.install()` 改为 `Future<void>`，从资源加载并解析 ui.json、注册 DSL 卡；失败只影响该面板并回退 Dart 卡/通用卡；`main.dart` 改为 `await`。
- `customBuiltin` 校验移到 `install()`（provider 与 Dart 卡都注册完之后）。
- `cardBindings` 移除 rolling 面板的 Dart 卡，其余 7 块保留 —— 形成「简单卡 DSL / 复杂卡 Dart」混合模式。

### P3 配置宿主

- `DashboardManagerDialog` 加齿轮入口，`PluginPageHost` 渲染 settings ui.json，保存后 `isReady` 复检。
- 卡片紧凑态设置入口调用 `dashboard.open_settings`。
- 轻提示统一走 `lib/core/app_feedback.dart`。

### P4 收尾

- 迁移「正在播放」卡，删 `AppScope` import 与对应基线条目；其余 Dart 卡按需保留或迁移。
- 更新测试（第 7 节），跑 `./tool/check.ps1` 全绿。

---

## 7. 测试清单

- 新增 `test/dashboard_card_ui_test.dart`：
  - card ui.json 渲染后能看到绑定指标值；
  - `env.compact` 切换时渲染不同节点（`visibleIf`）；
  - `dashboard.refresh` 动作触发 `DashboardService.refreshNow()`；
  - settings ui.json 在弹窗中打开、保存后卡片更新、`isReady` 复检；
  - 坏 ui.json / 未知组件不崩，回退通用卡并记日志。
- 更新 `test/dashboard_catalog_test.dart`：补反向断言「每个 `customBuiltin` 面板都有卡片」（含 DSL 卡注册后）。
- 现有 `dashboard_service_test.dart` / `dashboard_page_test.dart` 的旧 `DashboardCardRegistry.register` 用例保持通过。
- `deepseek_peak_hours_test.dart` / `motto_plugin_test.dart` / `system_info_plugin_test.dart` 对 `cardBindings` 的断言随迁移改为 `DashboardCardRegistry.has(panel.id)`。

---

## 8. 验收标准

1. 新增一个插件只需在贡献声明里给 card ui.json，就能在页面与顶部槽位渲染自绘卡片，**不改 `composition/`**、不写 Dart Widget。
2. 同一份 ui.json 在页面与顶部槽位靠 `env.compact` 呈现不同布局。
3. 插件给 settings ui.json 后，管理弹窗出现齿轮入口，点击打开配置表单，保存后卡片立即更新。
4. 无 cardUi 的面板仍走通用卡，正常/空/错误三态齐全。
5. `./tool/check.ps1` 全绿；`layerDirectionBaseline` 无新增，music 卡片那条已删除。
6. `data-dashboard-plan.md` / `plugin-ui-spec.md` / `architecture.md` / `ui-conventions.md` 已回写，不与本文冲突。

---

## 9. 风险与取舍

- **DSL 表现力上限**：图表、倒计时动画、虚拟键盘这类复杂卡片仍要 `customBuiltin` Dart 专用卡——这正是 `plugin-ui-runtime.md` 划的边界，不强行让 DSL 覆盖。
- **组件库要发版**：DSL 是「动态布局、静态组件库」，插件要新交互仍需宿主发版。这是复用既有 DSL 的既定代价，比自建第二套协议划算。
- **尺寸约束**：卡片槽位固定 168/116px，card profile 必须校验根节点与组件白名单，防止撑破。
- **异常隔离**：坏 ui.json / 未知组件 / 动作失败要回退通用卡 + `AppLogger` 记录，不能崩整页。
- **工作量**：P1 ≈ 0.5 天，P2 ≈ 1 天，P3 ≈ 0.5 天，P4 ≈ 0.5 天；复用 `PluginUiRenderer` 比自建 Widget builder API 省掉一整套渲染层。
- **需团队确认**：本文反转 `data-dashboard-plan.md` 两条"已确认决策"，并选用 DSL 而非 Dart 组件 API，落地前先确认产品与架构意图。
