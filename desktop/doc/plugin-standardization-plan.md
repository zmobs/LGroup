# 插件标准化方案与落地记录

> 状态：第一阶段已落地（DeepSeek 时段作为首个「可安装插件包」跑通）；座右铭已改为纯市场分发（内置包与注册表项已移除，Dart 动作与宿主卡片暂留）；二维码、系统信息、本机 IP 的插件源位于 `../lg-plugin/`；OpenCode 额度 + 清理已合并为声明式插件包 `com.dobuilder.opencode`（清理改走宿主可复用 `app_traces.*` 动作）；系统信息与本机 IP 的 Dart 动作、宿主卡片保留，`network.public_ip` 改为宿主独立动作声明｜2026-12-18
>
> **2026-12-20 更新**：宿主专用卡片已全部移除。OpenCode 四个额度面板与系统信息改用包内 `card*.json`，音乐正在播放改用内置声明式卡片；旧版座右铭市场包由 `composition/builtin_dashboard_cards.dart` 的通用兜底卡承接。`PluginUiRenderer` 同时新增 `column.justify`、`progress.tone/thickness`、`button.icon/tooltip/compact`，卡片宿主统一内边距并注入 `state.metric` / `state.result`；宿主设置动作统一为合法 id `dashboard.open_settings`（旧 camelCase 仅保留运行期兼容）。
>
> **2026-12-21 更新**：插件市场新增「回退」入口——磁盘上保留了旧版本目录的插件
> 在卡片上出现「回退到 vX.Y.Z」，确认后走安装器 `rollback` 切 `installed.json`
> 指针并即时刷新；插件包签名与第三方审核口径定稿（§12）；迁移矩阵文档已与
> 本文状态同步。
>
> **2026-12-19 调整**：官方插件不再随应用分发。`../lg-plugin/` 只作为发布到官方市场的源目录，不再打进安装包；客户端已移除 `PluginBundle`、`installBundle` 与市场弹窗的「随应用分发」分组，所有插件统一走官方市场安装。
>
> **2026-12-19 续**：C 盘清理与 Hosts 编辑已迁为声明式包 `../lg-plugin/com.dobuilder.cleaner` / `com.dobuilder.hosts`，宿主动作分别为 `cleaner.scan/clean` 与 `hosts.load/save/apply`；内置包、`PluginCatalog` / `PluginRegistry` 条目与原生页面已删除，未安装时插件页不出现。
>
> **2026-12-19 SQLite**：SQLite 编辑工具迁为声明式包 `../lg-plugin/com.dobuilder.sqlite_editor`，SQLite 驱动留在宿主，通过 `sqlite.*` Host API + 会话 id 暴露；新增 `dataGrid.columnsBind` 支持动态列。插件 SDK 口径见 [`plugin-sdk.md`](./plugin-sdk.md)。
>
> **2026-12-20 发布**：`../lg-plugin/` 下 11 个官方插件已全部 ship 到官方市场
> （`https://chat.laizutuan.com`），市场公开列表共 12 个包（含座右铭）。
>
> 目标：把插件从「编译进主程序」改成「标准插件包 + 统一目录 + 动态装配 + 市场安装」。
> 判定标准不是「资源换个目录」，而是：**卸载插件后相关页面、面板、配置入口全部消失，
> 并且不需要改一行 Dart 代码。**
>
> 相关文档：`plugin-marketplace-plan.md`（市场与服务端）、`plugin-repo-convention.md`
> （仓库与产物约定）、`plugin-ui-spec.md`（DSL 组件）、`plugin-ui-runtime.md`
> （QuickJS 运行时）、`plugin-remoteization-matrix.md`（逐插件迁移矩阵）。

---

## 0. 一句话结论

插件的标准形态是：

```text
manifest.json + ui.json + 可选 card.json + 可选 main.js + 包内资源
```

宿主只认这份包：目录、安装态、面板、市场列表各只有一个入口，不再为每个插件写
Dart 卡片、Dart 配置弹窗和编译期面板注册表。

---

## 1. 标准分层与依赖方向

| 层 | 落点 | 职责 |
| --- | --- | --- |
| 契约 | `packages/plugin_core`（纯 Dart） | manifest / UI DSL / 面板 / 权限 / 校验，主端与无头端共用 |
| 包读取 | `lib/services/plugins/plugin_package_assets.dart` | 内置包读 asset、已安装包读数据目录；统一路径 jail |
| 统一目录 | `lib/services/plugins/plugin_catalog_service.dart` | 已安装插件、可安装 bundle、安装态、启停/卸载/重载、变更通知 |
| 安装器 | `lib/services/plugins/plugin_install_service.dart` | 校验包、复制目录、写 `installed.json`、版本切换、卸载 |
| 目录合并 | `lib/services/plugins/plugin_host.dart` | 内置包 + 已安装包合并成 `PluginHostEntry`，带 `assets` 与 `dashboardPanels` |
| 动态面板 | `lib/composition/plugin_dashboard_bridge.dart` | 把 manifest 的面板声明装配进数据大盘，注册 DSL 卡片/配置界面 |
| 大盘服务 | `lib/modules/dashboard/application/dashboard_service.dart` | `applyCatalog` 替换目录、`notifyUiChanged` 通知卡片重取状态 |
| 卡片宿主 | `lib/modules/dashboard/presentation/dashboard_card_ui.dart` | tick 定时刷新、倒计时重绘、执行器生命周期、配置弹窗 |
| UI 渲染 | `lib/widgets/plugin_ui/*` | DSL 渲染、绑定求值、表单、动作调度 |
| 市场 | `lib/services/plugins/plugin_market_service.dart`、`lib/widgets/plugin_market_dialog.dart` | 官方市场、随包分发区、安装态、远程安装 |
| 分发资源 | `../lg-plugin/` | 官方市场发布源目录，不打进安装包 |

依赖方向：`dashboard` 模块不 import 插件服务；插件与大盘的粘合只放在
`lib/composition/`，由 `main.dart` 在 `runApp` 前装配。这条边界由
`tool/architecture_guard.dart` 与 `test/architecture_gate_test.dart` 守护。

---

## 2. 插件包标准

### 2.1 目录结构

```text
<package>/
  manifest.json        # 必需：身份、版本、兼容性、动作、权限、面板
  ui.json              # 必需（declarative）：插件页 / 配置界面
  card.json            # 可选：数据大盘卡片（display=dsl 时用）
  main.js              # 可选：包内 QuickJS 动作
  assets/...           # 可选：图片等包内资源
```

官方插件源放在 `../lg-plugin/<插件 id>/`，一个插件一个目录，不再维护索引文件；
发布脚本按目录枚举，`pluginctl pack` 只收集 manifest 引用到的运行时文件。

### 2.2 manifest 关键字段

```json
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "com.dobuilder.deepseek_peak",
  "name": "DeepSeek 时段",
  "version": "1.0.0",
  "description": "……",
  "minAppVersion": "1.0.0",
  "uiKind": "declarative",
  "compatibility": { "roles": ["primary"], "platforms": [] },
  "ui": "ui.json",
  "runtime": { "entry": "main.js" },
  "uses": ["ui.close"],
  "actions": ["status", "load", "save", "holidays.update"],
  "permissions": ["storage", "network"],
  "networkHosts": ["cdn.jsdelivr.net", "raw.githubusercontent.com"],
  "dashboard": {
    "panels": [
      {
        "id": "deepseek_peak",
        "title": "DeepSeek 时段",
        "description": "……",
        "icon": "schedule",
        "group": "DeepSeek",
        "priority": 31,
        "display": "dsl",
        "card": "card.json",
        "settings": "ui.json",
        "tick": { "action": "status", "intervalSeconds": 30 }
      }
    ]
  }
}
```

| 字段 | 规则 |
| --- | --- |
| `id` | 反向域名；`com.dobuilder.*` 是保留命名空间，本地文件夹安装默认拒绝，仅官方市场/随包 bundle 放行 |
| `uiKind` | `declarative`（DSL）、`builtin`（宿主页面，迁移期兼容）、`web`（暂不可用） |
| `uses` | 允许调用的宿主动作；加载时逐个校验是否已注册，缺一个即整包不可用 |
| `actions` | 由包内 `main.js` 实现的动作名；与 `uses` 分开调度 |
| `runtime.entry` | 包内脚本入口，相对路径；缺省表示没有脚本 |
| `permissions` / `networkHosts` | 只做声明与白名单；有 `network` 权限必须给 `networkHosts`，否则脚本网络请求全部拒绝 |
| `dashboard.panels[].id` | `^[a-z][a-z0-9_.]{0,63}$`，全局唯一，装机后写进用户顶部槽位配置 |
| `dashboard.panels[].icon` | 图标 token（`schedule` / `memory` / `music`…），由宿主映射，插件不能传 Dart 图标 |
| `dashboard.panels[].display` | `number` / `progress` / `status` / `text` / `dsl`；`dsl` 必须给 `card` |
| `dashboard.panels[].card/settings` | 包内相对路径，拒绝绝对路径、盘符与 `..` |
| `dashboard.panels[].tick` | `action` 必须同时在 `uses` 与 `actions` 中；间隔 1–3600 秒，默认 30 秒 |
| 数量 | 单包最多 12 块面板，重复 id 直接拒绝 |

### 2.3 三种来源，不混用概念

| 来源 | 位置 | 默认可用 | 说明 |
| --- | --- | --- | --- |
| 内置页面（历史） | `PluginCatalog` 合成条目 | 是 | 仅剩兼容通道；`PluginCatalog.all` 已为空，`assets/plugins` 内置包与索引已删除 |
| 官方插件源 | `../lg-plugin/<id>` 或 `lg-plugin/<id>` | 否 | 仅作为市场发布源，不打进安装包；客户端统一走官方市场安装 |
| 市场插件 | 远程下载到 `<数据目录>/plugins/<id>/<version>` | 否 | 官方市场安装；与本地安装共用安装器 |

合并规则：同 id 时已安装版本 ≥ 内置页面合成版本则覆盖；官方插件源不参与自动合并，
只有安装后才进入目录。

---

## 3. 安装态与生命周期

```text
随包分发（bundled）
      │ 插件市场点「安装」
      ▼
已安装（installed, enabled）
      │ 停用 / 启用              │ 升级 / 回退
      ▼                         ▼
已安装（disabled）          plugins/<id>/<新版本>，installed.json 切版本
      │ 卸载
      ▼
删除目录与安装记录，面板/插件页/配置入口同时消失
```

落盘位置：

```text
<数据目录>/plugins/installed.json          # id -> version / enabled / installedAt
<数据目录>/plugins/<id>/<version>/...      # 包文件（manifest、ui、脚本、资源）
<数据目录>/plugin_storage/<id>.json        # 插件自己的 storage，和安装目录分开
```

`PluginCatalogService` 是唯一入口，提供：

- `load(dataDirectory)` / `reload()`：读取安装态、bundle 与合并目录；
- `entries` / `installed` / `bundles` / `entryFor` / `bundleFor` / `isInstalled`；
- `installBundle(id)`：从 asset 复制到临时目录 → `installFromDirectory(allowReservedIds: true)`；
- `installFromDirectory(path)`：本地文件夹安装，默认拒绝 `com.dobuilder.*`；
- `setEnabled(id, enabled)` / `uninstall(id)`；
- `ChangeNotifier`：安装、卸载、启停后通知插件页、市场与大盘桥接层。

插件页（`tools_page.dart`）、插件管理（`plugin_manager_dialog.dart`）与插件市场
（`plugin_market_dialog.dart`）都只读这一层，不再各自 `PluginHost.load()`。

---

## 4. 动态面板：从 manifest 到数据大盘

### 4.1 启动装配

```text
main.dart
  DashboardCatalog.install()          # 内置面板、数据源、Dart 卡片
  PluginDashboardBridge.install()     # 读已安装插件
    PluginCatalogService.load()
    bridge._apply()
      读 manifest.dashboard.panels
      读包内 card.json / ui.json
      DashboardCardRegistry.registerDsl(panelId, binding)
      DashboardService.applyCatalog(panels, dataSources)
```

### 4.2 安装 / 卸载后的热装配

```text
安装/卸载/启停
  → PluginCatalogService.reload()
  → notifyListeners()
  → PluginDashboardBridge._rebuild()
  → 重新收集 DashboardCatalog.panels + 已安装插件面板
  → 移除卸载插件的 DSL 绑定（DashboardCardRegistry.unregisterDsl）
  → DashboardService.applyCatalog()
```

装配规则：

- 面板 id 与内置面板冲突时跳过并记日志，不覆盖内置面板；
- `display=dsl` 且 `card.json` 校验失败时，面板仍会以通用形态出现，但不会有
  DSL 卡片；`settings` 缺失时管理弹窗不显示齿轮；
- 每个面板单独注册 `DashboardCardUiBinding`，`dispatcherFactory` 每次创建独立
  QuickJS 引擎，卡片销毁时释放，不跨卡片共享；
- 卸载后面板从顶部槽位消失，并回写用户选择，避免下次启动重复清理。

### 4.3 卡片运行时

`dashboard_card_ui.dart` 负责：

- 首次 `onLoad`；
- 按 `tick.intervalSeconds` 调插件动作，返回的 `state` 浅合并进控制器；
- 含 `{ "format": "countdown" }` 的卡片每秒本地重绘，不每秒进 QuickJS；
- 连续 3 次 tick 失败后停止定时器并记日志，避免坏插件持续刷错误；
- 前后台切换时暂停 / 恢复；
- 宿主补 `dashboard.refresh` / `dashboard.open_settings`，其余动作委托插件执行器；
- 设置弹窗保存关闭后 `DashboardService.notifyUiChanged()`，卡片立即补跑一次 tick。

---

## 5. 实时刷新契约（不用 `setInterval`）

插件脚本没有定时器、没有 DOM、没有文件系统直通，实时刷新统一由宿主 tick 驱动：

```js
globalThis.pluginActions = {
  async status() {
    return {
      state: {
        switchAt: Date.now() + 30 * 60 * 1000, // 毫秒时间戳，交给宿主格式化
        tone: 'success',
        accent: '#059669'
      }
    };
  }
};
```

DSL 侧：

```json
{
  "type": "text",
  "text": { "bind": "state.switchAt", "format": "countdown" },
  "color": { "bind": "state.accent" }
}
```

- `countdown`：按「还剩 12 分 34 秒」格式化未来时间戳；
- `duration`：按毫秒时长格式化（不带“还剩”语义）；
- `color`：接受 `#RRGGBB` / `RRGGBB`，也接受 `state.*` / `form.*` 绑定；
- `tone` / `icon` 同样支持 `state` / `form` 绑定。

---

## 6. 市场与分发

- **官方市场区（唯一入口）**：远程目录合并安装态，已安装显示版本与卸载入口；原「随包分发区」已移除，`../lg-plugin/` 只作为发布源。
- **安装态唯一**：两个区都读 `PluginCatalogService.installed`，安装/卸载后自动刷新。
- **manifest 不再丢字段**：市场安装落盘时保留 `dashboard`、`networkHosts`、`icon`、
  `permissions`，避免远程安装的插件丢面板或网络白名单。
- **保留命名空间**：市场安装与 bundle 安装走 `allowReservedIds: true`；本地文件夹
  安装仍拒绝 `com.dobuilder.*`，防止顶替内置页面。

---

## 7. DeepSeek 时段：首个跑通的样板

### 7.1 包位置

```text
../lg-plugin/com.dobuilder.deepseek_peak/
  manifest.json
  ui.json       # 配置界面：配色、预览、节假日更新
  card.json     # 大盘卡片：状态、说明、倒计时、切换时间
  main.js       # 时段判断、节假日、配色、在线更新
```

### 7.2 从主程序删掉的代码

- `lib/modules/dashboard/presentation/cards/deepseek_peak_card.dart`
- `lib/widgets/deepseek_peak_config_dialog.dart`
- `lib/services/plugins/deepseek_holiday_service.dart`
- `lib/models/deepseek_peak_style.dart`
- `lib/models/deepseek_peak_hours.dart`
- `lib/models/china_holidays.dart`
- `assets/plugins/com.dobuilder.deepseek_peak/`
- `PluginRegistry` 的 DeepSeek 条目、`PluginDescriptor` 的 `deepseek_peak`
- `PluginDashboardContributions` 的 DeepSeek 面板、`DashboardCatalog` 的卡片绑定
- `plugin_ui_action_registry.dart` 的 `deepseek_peak.load/save`
- 相关单测（逻辑已迁到 `main.js`，由包校验测试覆盖）

### 7.3 行为约定

- 高峰：北京时间周一至周五，**非法定节假日**，09:00–12:00、14:00–18:00；
- 其余时间（含周末与节假日全天）为空闲；调休补班日落在周末，不影响判定；
- 内置 2024–2027 年放假区间；设置页可在线补齐当年/次年数据，失败继续用内置；
- 配色存 `PluginStorage` 的 `colors`，节假日增量存 `holidays`；
- 卡片 30 秒 tick 一次，倒计时在 Dart 侧每秒重绘；
- 配置界面保存后不关闭弹窗，保存成功给 toast，关闭后卡片立即刷新。

### 7.4 验证

```bash
flutter test test/plugin_bundles_test.dart     # manifest / ui / card / tick 契约
flutter test test/plugin_panels_test.dart      # 内置插件包的面板声明
flutter test test/dashboard_catalog_test.dart
flutter test test/plugin_host_test.dart test/plugin_install_service_test.dart
cd packages/plugin_core && dart test           # manifest 与 dashboard.panels 解析
```

`main.js` 的时段逻辑另用 Node 做过边界验证：工作日高峰/午休、节假日前一天、
周末、跨年切换、非法配色与离线更新。

---

## 8. 存量插件迁移清单

| 插件 | 当前形态 | 目标 | 状态 |
| --- | --- | --- | --- |
| DeepSeek 时段 | **已删 Dart 实现**，bundle + DSL + QuickJS | 保持 | ✅ 已完成（样板） |
| 座右铭 | 声明式页面 + Dart 动作 + 宿主卡片（市场分发） | 纯市场分发 | ✅ 已完成（内置包与注册表项已删；旧版市场包面板由宿主兜底） |
| 系统信息 | bundle（声明式）+ Dart 动作 + manifest 面板 + 宿主卡片 | 保持 | ✅ 已完成（已删 `PluginCatalog` / `PluginRegistry` 条目；面板与配置 UI 随包分发，`SystemInfoCard` 与 `system_info.load/save` 暂留宿主） |
| OpenCode 工具（额度 + 清理） | 声明式页面 + 宿主动作（`opencode_quota.*` / `app_traces.*`）+ `cleanup.json` 规则 + manifest 面板 | 包进 bundle，默认不安装 | ✅ 已完成 |
| 二维码 | **已删 Dart 页面**，bundle（声明式 + QuickJS）+ 宿主 `qr.generate` / `qr.save` | 保持 | ✅ 已完成 |
| 本机 IP | bundle（声明式）+ Dart 动作（`network.load/clear_history`） | 保持 | ✅ 已完成（已删 `PluginCatalog` / `PluginRegistry` 条目与 `network_info_page.dart`；`network.public_ip` 改为宿主独立动作声明） |
| 网址收藏 | 声明式 + Dart 动作 | 迁到 bundle | ✅ 已完成 |
| 音乐播放器 | 内置整页 | 页面暂留；`正在播放` 面板改插件声明 | 🚧 依赖页面迁移 |
| 启动项 / C 盘清理 / Hosts | 声明式页面 + OS 能力 | 已迁官方包；启动项保留原生回落，清理与 Hosts 已删除内置回落 | ✅ 清理/Hosts 完成，启动项待收尾 |
| SQLite | 声明式页面 + 宿主 SQLite 会话 | 已迁官方包，驱动由宿主持有 | ✅ 已完成 |
| 键盘音乐 | 原生页面 + OS 能力 | `uiKind=script` + 官方 sidecar（`native/win-x64/keyboard-music-host.exe`）；页面可市场更新，钩子/音频在进程外 | 🚧 2.1 试点（Windows） |
| 运行日志 | 原生页面 + `logs.tail` | 同原生页面组 | 🚧 长期 |

迁移原则：

1. 先搬「元数据 + 面板 + 配置 UI」，动作仍可留在宿主（L1）；
2. 逻辑能进脚本的再进 QuickJS（L2），避免为迁移而迁移；
3. 依赖 OS 能力、复杂交互的页面保留 `uiKind=builtin`，但必须进入统一目录、
   有安装态与启停能力；
4. 每迁一个插件，同步删掉对应 Dart 卡片 / 弹窗 / 注册表项，并让
   `test/plugin_bundles_test.dart` 覆盖它的包；
5. 只搬面板元数据（L1，`display` 不是 `dsl`）时保留宿主 Dart 卡片，把面板声明
   从 `dashboard_contributions.dart` 挪到 manifest，由 `test/plugin_panels_test.dart` 守住。
6. 文件删除、进程结束、执行重装命令这类系统能力不进入 QuickJS：宿主只提供通用动作
   `app_traces.load / save_settings / scan / clean / kill_processes / reinstall`，
   具体清理规则由插件包内的 `manifest.cleanup`（例如 `cleanup.json`）声明。`plugin_core`
   的 `parsePluginCleanupSpec` 校验路径模板、可用变量、`childrenPrefix` 与进程名，Dart
   里不再写死具体应用的目录。动作只读取调用方插件自己的
   `PluginInvocationContext.cleanup`，不接受动作参数传入目标路径，并在 Host API
   spec 里限制为官方发布者 + 市场/内置安装来源。宿主展开
   `$HOME` / `$APPDATA` / `$LOCALAPPDATA` 等固定变量后仍经过 `isSafeCustomPath` 过滤；
   清理/重装用 `PluginActionTimeoutAware` 放宽页面动作超时（10 秒默认不够），耗时操作
   放 `Isolate.run` 避免卡 UI。QuickJS 仍只暴露 `storage / network / notify / log` 与
   `plugin.call`；不要给它开无限制的 `fs` / `process`。规则格式见
   [`plugin-cleanup-spec.md`](./plugin-cleanup-spec.md)。

### 8.1 启动项管理：存量插件端到端迁移验证（2026-12-19）

按 [`plugin-ui-spec.md`](./plugin-ui-spec.md) §15.6「每个阶段完成后，用对应存量插件
做一次端到端迁移验证」，Phase A~C 落地后用**启动项管理**做第一个存量插件的迁移验证。

**包位置**

```text
../lg-plugin/com.dobuilder.startup/
  manifest.json   # uiKind=declarative，uses: startup.load/set_enabled/delete/add + ui.set_form
  ui.json         # keyValue 统计 + dataGrid 行内操作 + dialog 新增表单
```

**宿主动作**（`packages/app_kit/lib/services/plugins/startup_actions.dart`）

| 动作 | 作用 |
| --- | --- |
| `startup.load` | 读注册表 Run 与启动文件夹，返回条目列表与统计 |
| `startup.set_enabled` | 启用 / 停用某一项（所有用户范围会触发 UAC） |
| `startup.delete` | 删除某一项 |
| `startup.add` | 新增一项（重名拒绝） |

四个动作都在 Host API spec 里限制为官方发布者 + 市场/内置安装来源，并且
**不信任插件传来的位置**：条目必须落在 `StartupItemService.isTrustedItem` 的白名单里
（三个 Run 键、三个 StartupApproved 键、两个启动文件夹），否则返回 `bad_params`，
避免插件把任意注册表路径塞进来当删除目标。

**DSL 表达与原生页面的差异**

| 原生页面 | 声明式包 |
| --- | --- |
| 逐条卡片 + 开关 | `dataGrid` 行内「启用 / 停用」按钮（按 `item.enabled` 互斥禁用） |
| `showStartupItemDialog` 弹窗 | `dialog` + `ui.set_form` 打开（补齐了 DSL 缺的「按钮写 form」） |
| 删除前 `showAppConfirm` | 行操作的 `confirm` 字段 |
| 按项 busy 锁 | 动作级 busy（同一 `action+params` 去重） |

**接管与回落**：包 id 与内置包同为 `com.dobuilder.startup`，版本 1.1.0 > 内置 1.0.0，
安装后声明式页面接管原生页面，卸载后自动回落到原生页面（原生 Dart 页面暂不删除，
等 DSL 体验确认后再按 §11 口径清理）。

**验证**

```bash
flutter test test/plugin_bundle_startup_test.dart   # 安装接管、动作参数校验、页面端到端
flutter test test/plugin_event_bus_test.dart        # 事件订阅（Phase C）
cd packages/plugin_core && dart test                # subscriptions 解析
```

页面端到端用假启动项服务跑通：`onLoad` → `startup.load` → 表格出现条目 →
点「停用」→ 宿主动作收到条目与目标状态；「新增启动项」按钮能拉起弹窗。


---

## 9. 交付清单

### 已完成

- [x] `plugin_core` 支持 `dashboard.panels[]`、`tick`、`display=dsl`、路径 jail；
- [x] DSL 支持 `color` 属性、`state`/`form` 绑定的 `tone`/`icon`、`countdown`/`duration`；
- [x] `PluginPackageAssets` 统一 asset / 数据目录读取；
- [x] `PluginCatalogService` 统一目录、bundle 索引、安装/卸载/启停/重载；
- [x] `PluginHostEntry` 携带 `assets` 与 `dashboardPanels`；
- [x] `PluginDashboardBridge` 动态装配面板、注册/清理 DSL 绑定；
- [x] `DashboardService.applyCatalog` / `notifyUiChanged`；
- [x] 卡片宿主 tick、倒计时、执行器释放、失败退避、前后台暂停；
- [x] 市场弹窗随包分发区、安装态、安装/卸载；
- [x] 插件管理 / 插件页改读统一目录；
- [x] 市场安装 manifest 保留 `dashboard` / `networkHosts` / `icon`；
- [x] DeepSeek 全链路迁移并删除主程序代码；
- [x] `test/plugin_bundles_test.dart` 守住包自洽；
- [x] 座右铭 / 系统信息 / OpenCode 额度的面板元数据改由 manifest 的 `dashboard.panels`
      声明，`dashboard_contributions.dart` 只保留数据源；`test/plugin_panels_test.dart`
      守住面板 id / 指标 / 数据源引用；
- [x] OpenCode 额度的就绪探针移到 `DashboardCatalog.pluginReadiness`，不再挂在编译期面板上；
- [x] 二维码迁入 `../lg-plugin/com.dobuilder.qr_code/`（声明式 + QuickJS，复用宿主
      `qr.generate` / `qr.save`），删除 `qr_code_page.dart`、`PluginRegistry` 与
      `PluginCatalog` 旧条目；快捷入口按安装态显隐，卸载后页面与入口一起消失。
- [x] 座右铭改为纯市场分发：删除 `assets/plugins/com.dobuilder.motto/`（索引与资产声明同步
      移除）以及 `PluginCatalog` 描述符 / `PluginRegistry` 条目；宿主保留 `MottoService`、
      `motto.load` / `motto.save` 与 `MottoCard`，`PluginDashboardBridge` 为只写
      `dashboard.contributionId` 的旧版市场包兜底面板声明。
- [x] OpenCode 额度与清理整合为声明式随包插件 `com.dobuilder.opencode`
      （`../lg-plugin/com.dobuilder.opencode/`），默认不安装；
      面板/配置从旧内置包迁到 bundle，卸载后插件页、大盘面板与配置入口一起消失；
      旧 `assets/plugins/com.dobuilder.opencode_quota` / `com.dobuilder.traces_opencode`
      与 `AppTracesPage` 页面/弹窗已删除；
- [x] 清理能力沉淀为宿主可复用 `app_traces.*` 动作（官方插件限定、隔离线程执行、长任务
      超时声明），`opencode_tool.load` 合并加载额度与清理表单；
- [x] 清理规则迁入插件包：`manifest.cleanup` 指向 `cleanup.json`（[规则契约](./plugin-cleanup-spec.md)），
      `plugin_core` 提供解析/校验，`PluginHost` / 安装器 / 市场下载都保留并校验该字段；
      Dart 只保留通用扫描/删除/进程/重装引擎，动作不再接受 `appId` 或任意目标路径参数；
- [x] 快捷入口「OpenCode 工具」改为打开已安装的插件（未安装时提示去插件市场安装）；
- [x] `test/app_trace_actions_test.dart` 覆盖设置保存/回读、拒绝不安全路径与非官方调用。
- [x] 系统信息迁入 `../lg-plugin/com.dobuilder.system_info/`：删除
      `PluginCatalog` / `PluginRegistry` 旧条目与 `system_info` 注册表常量；面板与配置 UI
      随包分发，`SystemInfoService` 数据源在 `DashboardCatalog` 显式登记，`SystemInfoCard`
      与 `system_info.load` / `system_info.save` 暂留宿主。
- [x] 本机 IP 迁入 `../lg-plugin/com.dobuilder.network/`：删除 `PluginCatalog` /
      `PluginRegistry` 旧条目、`network_info_page.dart` 与 `network_info_widgets.dart`；
      `network.public_ip` 改为 `PluginCatalog.hostActions` 宿主独立声明，`PluginActionRegistry`
      合并目录与宿主声明，本机 IP 面板、配置与历史记录随包安装/卸载。
- [x] 宿主事件总线 `PluginEventBus`（`packages/app_kit/lib/services/plugins/plugin_event_bus.dart`）：
      插件页在 `ui.json` 声明 `subscriptions`，宿主在页面打开时订阅并**主动推送**事件，
      事件落到 `state.events.<id>`，可按 `onEvent` 调处理动作；首个真实事件源是
      `reminder.due`（日记提醒到点）。契约见 [`plugin-ui-spec.md`](./plugin-ui-spec.md) §3.3。
- [x] 启动项管理端到端迁移验证：声明式包 `../lg-plugin/com.dobuilder.startup/`
      + 宿主动作 `startup.load/set_enabled/delete/add`（只允许官方插件调用，位置走白名单），
      安装后接管原生页面、卸载后回落；记录见 §8.1。
- [x] C 盘清理迁入 `../lg-plugin/com.dobuilder.cleaner/`：声明式页面 + 宿主
      `cleaner.scan` / `cleaner.clean`（逐项上报进度、只接受已知清理项 id、删除走 isolate），
      内置包与原生页面已删除，卸载后入口消失；`test/cleaner_actions_test.dart` 覆盖动作与页面端到端。
- [x] Hosts 编辑迁入 `../lg-plugin/com.dobuilder.hosts/`：声明式页面 + 宿主
      `hosts.load` / `hosts.save` / `hosts.apply`（行内操作只改文本、保存才写盘并走 UAC），
      内置包与原生页面已删除，卸载后入口消失；`test/hosts_actions_test.dart` 覆盖动作与页面端到端。
- [x] SQLite 编辑工具迁入 `../lg-plugin/com.dobuilder.sqlite_editor/`：驱动留在宿主，
      `sqlite.open/close/tables/table/page/row.*/exec` 按会话 id 暴露，只允许官方插件调用；
      `dataGrid.columnsBind` 支持动态列；内置包与原生页面已删除；
      `test/sqlite_actions_test.dart` 覆盖打开、分页、增删改、SQL 与会话关闭。
- [x] 插件 SDK 口径沉淀到 [`plugin-sdk.md`](./plugin-sdk.md)：包契约 / Host API / 工具链三层，
      并说明与 cube capability 的区别。
- [x] 修正 `disabledIf` 的判定方向：原来条件成立反而可用（与字段名相反），
      现在是「条件成立即禁用」，并由 `test/plugin_ui_renderer_test.dart` 守住。

### 下一步

- [x] 官方插件包已用 `scripts/publish_official_plugins.ps1` 全部发布到官方市场
      （2026-12-20：清理 / Hosts / SQLite / 启动项 / 音乐键盘 / DeepSeek 时段 / OpenCode /
      二维码 / 本机 IP / 系统信息 / 网址收藏，共 11 个；需要 `DOBUILDER_MARKET_ADMIN_TOKEN`）；
- [x] 插件市场补「更新」「回退」入口（2026-12-21）：更新入口随安装流程已有；
      回退入口接安装器 `installedVersions` / `rollback`——磁盘上保留旧版本的插件
      在卡片显示「回退到 vX.Y.Z」，确认后只切指针并即时刷新
      （`plugin_market_dialog.dart`，由 `test/plugin_market_panel_test.dart`
      新增「升级后可回退到旧版本」用例守住）；
- [x] 插件包签名与第三方审核口径（2026-12-21 定稿于 §12；当前仍只做官方包，
      签名链路在开放第三方前落地）；
- [x] 迁移矩阵文档 `plugin-remoteization-matrix.md` 与本文状态同步（2026-12-21）。

---

## 10. 边界与已知风险

- **动作仍在宿主**：L1 插件的执行体是 Dart，无法随包分发；这是发布节奏问题，
  不是安装链路问题。
- **权限是声明不是沙箱**：`permissions` / `networkHosts` 是执行边界的一部分，
  但路径 jail 不等于 OS 沙盒；第三方插件开放前需要单独的审核与签名方案。
- **插件存储不加密、不进备份**：`plugin_storage` 与安装目录分开，插件不能存密钥。
- **节假日数据按年维护**：内置到 2027；新年份靠在线更新或发版补数据。
- **无头分身**：macOS 无头 worker 暂无 QuickJS sidecar，依赖脚本的插件能力只在
  主端可用；主端 macOS 自带 `flutter_qjs_next`，不受影响。
- **迁移期双轨**：`uiKind=builtin` 页面仍编译在程序里，但已进入统一目录，可停用、
  可卸载（卸载只影响目录条目，不删 Dart 页面代码）。

---

## 11. 「真正标准化」的验收口径

一个插件只有同时满足以下条件，才算完成迁移：

1. 插件页、配置入口、大盘面板全部由包内文件声明；
2. 从市场安装后无需重启即可出现，卸载后全部消失；
3. 数据大盘卡片没有对应 Dart 类，配置弹窗没有对应 Dart 对话框；
4. 需要实时数据时走宿主 tick，不在脚本里造定时器；
5. `test/plugin_bundles_test.dart` 能校验它的 manifest / ui / card / tick；
6. 相关 Dart 代码、注册表项、旧资源目录已经删除，而不是留在仓库里当“备份”。

---

## 12. 插件包签名与第三方审核口径（2026-12-21 定稿）

> 现状基线：市场当前只收官方包。`com.dobuilder.*` 保留命名空间仅官方市场通道
> 可装（`allowReservedIds`），且安装时强制携带 SHA256 来源凭据与来源标记
> （`requireProvenance`）；本地文件夹安装默认拒绝占用保留命名空间。
> 服务端版本表已有 `sig` 列、resolve 已返回 `signature` 字段，但发布内核
> 尚不产出签名、客户端也未参与校验——签名链路端到端未启用。本节是开放
> 第三方前必须补齐的口径，不是现状描述。

### 12.1 目标签名方案

1. **发布侧签名**：`plugin_publish_core` 打包后对制品 zip 的 SHA256 摘要做
   Ed25519 签名，`pluginctl` 上传时一并提交 `sig`；签名私钥只存在于发布机
   环境变量（如 `DOBUILDER_PLUGIN_SIGNING_KEY`），官方包一律在 CI 内签名，
   禁止手工传包。
2. **服务端存证**：版本登记接收并校验 `sig`（复用现有列），resolve 响应把
   `signature` 透传给客户端（字段已就位）。
3. **客户端验签**：安装器在落盘前用随程序分发的官方公钥验签，验签失败或
   缺失一律拒绝安装；公钥轮换随 App 发版进行。
4. **回退不重验**：`rollback` / `switchVersion` 只切 `installed.json` 指针，
   磁盘上的版本目录在首次安装时已验过，不重复下载也不重复验签。

### 12.2 第三方审核口径

- **先审后签、签后上架**：第三方提交先走人工审核（`permissions` 与
  `networkHosts` 逐条确认、host API 使用面、`cleanup.json` 规则审计、原生
  二进制仅限官方 sidecar（manifest 签名 + SHA256 + 架构校验）、
  `plugin_storage` 不存密钥），通过后由官方密钥签名上架，审核
  记录进市场审计日志；
- **签名不是沙盒**：签名只证明「包来自审核通过的那次构建」，运行时安全仍靠
  窄接口 + 二次确认 + 审计（见迁移矩阵 §4 与 §7.5）；
- **撤销优先于修复**：发现问题版本先 `revoke`（撤销版本在市场卡片标红并停用
  安装入口，已安装终端按撤销列表停用并可回退旧版），修复版重走审核；
- **多发布者扩展**：后续引入 per-publisher 密钥与发布者身份列，市场按发布者
  分区展示。
