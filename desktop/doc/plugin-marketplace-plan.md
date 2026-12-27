# 插件市场改造方案：从「编译内置」到「远程安装」

> 状态：设计稿 + 服务端市场模块已落地（`server/src/market.ts`）｜2026-12-13
> **2026-12-20 更新**：宿主 `cardBindings` / `customBuiltin` 已移除；插件面板卡片来自包内 `ui.json`，没有卡片时落到通用模板；历史描述中的 Dart 专用卡以 [`architecture.md`](./architecture.md) 为准。
> **2026-12-17 追加**：纯声明式 / QuickJS 插件已改为本地打包 + Worker 直传
> （`PUT /versions/:version` 与 `PUT /versions/:version/artifacts/:target`），
> 不再强制绑定 GitHub 仓库；GitHub Release 仅作为原生构建插件的可选通道。
> 本地打包产物使用 `universal` 目标，`resolve` 无精确平台产物时回退它。
> 命令见 [plugin-publish-cli.md](./plugin-publish-cli.md)，仓库/资产约定见
> [plugin-repo-convention.md](./plugin-repo-convention.md)。
> 回答三个问题：① 现在的插件是不是写死在程序里；② 改成远程下载安装要动哪里；③ Dart 能不能做到，还是必须 QuickJS + HTML。
>
> **2026-12-13 追加**：需求已改为「**UI.json + Windows/macOS 原生编译产物**打进 zip」。插件来自 GitHub Release、
> 由 GitHub Actions 构建，服务端从 GitHub 拉取产物后转存 R2。§0/§2/§3/§5 按新前提更新；§4 的权限模型保留，
> 但原生产物额外需要 macOS 签名与 ABI 兼容处理（见 §3.4）。

---

## 0. 直接回答

**① 现在是「编译进产物」，不是「放在某个目录」。**
插件目录是源码里的 `const` 列表（`PluginCatalog`，`lib/services/plugins/plugin_descriptor.dart`），界面绑定是另一份 `const` 列表（`PluginRegistry.all`，`lib/composition/plugin_registry.dart`），每个插件的页面都是 `screens/*.dart` 里的具体 Widget 类。程序里**没有任何插件目录**；最接近「文件驱动」的先例是 `skills/`（内置 assets + `<数据目录>/skills` 覆盖 + 失败回退）。

**② Dart 不能动态加载插件。**
Flutter release 是 AOT 编译，Dart 代码在构建期固化，运行时无法加载新的 Dart 库、也无法注册新的 Widget 类。`dart_eval` 这类解释器只能跑一部分 Dart 逻辑，Flutter 界面绑定方案（`flutter_eval`）已不活跃、组件覆盖有限，不适合作为生产级插件 UI；`dart:ffi` 能加载原生动态库，但那是 C ABI，不是 Dart，安全与跨平台代价更大。

所以结论是：**Dart 只做宿主，插件必须落在「可解释的运行时」或「声明式数据」上。**

**③ 不是「必须 QuickJS + HTML」，而是三选一（或组合）：**

| 方案 | 插件逻辑 | 插件界面 | 适合 |
| --- | --- | --- | --- |
| A 纯声明式 | 无用户代码，宿主预置能力 | 宿主按 manifest 渲染 | 配置表单、数据看板、简单动作 |
| **B 声明式 + QuickJS 动作（推荐 v1）** | JS 跑在 QuickJS 沙箱 | 宿主按固定组件渲染 | 取数、转换、告警、面板、小工具 |
| C QuickJS/JS + HTML | JS（WebView 内或 QuickJS） | HTML/CSS 在 WebView 里渲染 | 需要复杂交互的「插件小应用」 |
| **D 内置 UI + 远程 manifest（官方插件首选）** | JS 跑 QuickJS（可选） | 已编译进程序的 Dart 页面（`builtin:<id>`） | 现有 15 个插件、官方新插件 |

- **QuickJS** 解决「逻辑可执行」：项目已经内置 `flutter_qjs_next`，automation、js_console、bot_script_runtime 三处都在用，分身侧还有一套 vendored QuickJS。
- **HTML/WebView** 解决「界面可定制」：Windows 用 WebView2、macOS 用 WKWebView、Linux 用 WebKitGTK，要逐平台适配。
- **两者不是绑定的**：只做声明式可以完全不要 QuickJS；只做 HTML 插件也可以不要 QuickJS（JS 跑在 WebView 里，通过 bridge 调宿主）。

**推荐**：v1 走 **B**（QuickJS 动作 + 宿主声明式 UI），能力边界写死为「动作 + 数据源 + 面板 + 配置表单」；C 作为后续「复杂插件」的可选逃生通道，默认关闭、需要审核。理由：项目现有 15 个插件里真正需要复杂界面的 4 个（hosts / startup / sqlite_editor / traces）都依赖本机 OS 能力，**第三方即使有 UI 也做不出来**；而大盘贡献面本来就是「纯元数据 + 指标 + 固定卡片」，是最现成的扩展点。

> **修订（2026-12-13，已确认只做官方插件且接受发版）**：v1 可以**不引入 QuickJS**，直接走 **A′：声明式 UI + 宿主动作（Dart 实现，随版本发布）**。插件包只带 UI 声明 / 配置 schema / 资源；动作按 id 绑定到宿主已注册的 Dart 实现。JS 留到「需要不发版改逻辑」或「开放第三方」时再加。这样少一层沙箱与权限模型，估时可从 45~65 压到约 35~50。

> **追加（只做官方插件时）**：还有第四条路——**界面根本不下载**。插件包只带 manifest / JS / 资源，界面用 `ui.kind = builtin:<id>` 指向已经编译进程序的 Dart 页面。现有 15 个插件的界面**零重写**，市场照样能安装、启用、更新逻辑与配置。详见 §4.4。这条路和 B 不冲突，推荐组合使用。

---

## 1. 现状拆解（改造的起点）

| 层 | 现在是什么 | 证据 |
| --- | --- | --- |
| 目录 | `PluginCatalog` 是 `const` 列表（15 个），id/标题/描述/兼容性/动作声明/大盘贡献 | `lib/services/plugins/plugin_descriptor.dart` |
| 界面 | `PluginRegistry.all`：图标 + `buildPage`（Dart 闭包）+ `activate` + `configure` + `hiddenFromToolsPage` | `lib/composition/plugin_registry.dart` |
| 页面 | 每个插件指向 `screens/` 里的具体 Widget（`CleanerPage`、`HostsEditPage`…） | `tools_page.dart` 的 `_openPlugin` |
| 动作 | `PluginActionDeclaration` 只有 JSON Schema 契约，执行体在 `PluginActionRegistry` 里按 `插件id.动作id` 绑定；默认只注册了两个只读动作 | `lib/services/plugins/plugin_actions.dart` |
| 大盘 | `dashboardContributionId` → 元数据 + 指标 + 数据源；卡片由 `DashboardCatalog.cardBindings` 注册，**插件不能注册 Widget** | `lib/composition/dashboard_contributions.dart`、`dashboard_catalog.dart` |
| 配置 | `config.json` 的 `plugins.<id>.*`，各插件自己读写，无统一 schema | `lib/data/app_config.dart` |
| 分身 | `agent/lib/src/plugin_capability.dart` 另有一份同构注册表，与主端不共享 | `agent/lib/src/plugin_capability.dart` |
| 安装态 | 无：没有版本、作者、启用开关、安装目录、更新、卸载 | 全仓无相关代码 |

**两个必须先解决的结构性问题**：
1. `PluginCatalog` 在 Flutter 侧，分身侧另有一份；市场目录必须下沉到**纯 Dart 包**，否则「主端装了插件、分身看不到」。
2. `DashboardCatalog.install()` 是启动期一次性装配；装/卸插件不重启就不生效。

---

## 2. 目标架构

```
┌──────────────── GitHub（唯一源码真相 + 构建） ────────────────┐
│ 插件仓库 + tag/Release：manifest.json / ui.json / 平台 zip         │
│ Actions：构建 → 平台签名 → 生成 .sha256 旁路 → 发布 Release         │
└────────────────────────┬────────────────────────────────────────┘
                         │ Worker 按 tag 拉取（MARKET_GITHUB_TOKEN）
┌────────────────────────▼────── Cloudflare Worker ─────────────┐
│ server/src/market.ts：D1 目录/版本/产物索引/撤销 + 审计           │
│ R2 dobuilder-plugins：plugins/<id>/<version>/<platform>-<arch>.zip│
│ 状态机：draft → published → archived；撤销列表独立                │
└────────────────────────┬────────────────────────────────────────┘
                         │ HTTPS（目录/解析/下载/撤销检查）
┌────────────────────────▼────────────────────────────────────────┐
│ 客户端宿主（Dart / Flutter）                                     │
│  PluginStore     安装态、启用态、权限授予（本地 JSON，原子写）      │
│  PluginInstaller 下载 → SHA256/签名校验 → 解压 → 切换版本 → 回滚    │
│  PluginHost      内置 + 已安装 合并视图，供插件页/大盘/机器人使用    │
│  PluginRuntime   QuickJS 沙箱（JS 插件）+ 宿主 API + 配额 + 超时    │
│  PluginUi        ui.json 驱动的渲染（面板/详情/配置表单）           │
└─────────────────────────────────────────────────────────────────┘
```

分层原则：**云端只分发「包 + 元数据」，客户端持有「安装态 + 权限」**；插件代码永远不碰保险箱、终端凭据、日记正文（除非显式授权只读）。

---

## 3. 包格式与 manifest

### 3.1 目录布局

```
GitHub Release（构建产物，服务端按 tag 拉取）：
├── manifest.json                            元数据（id/version/兼容性/权限）
├── ui.json                                  UI 描述（宿主按它渲染）
├── manifest.json.sig                        可选：manifest 的 base64 签名
├── <id>-<version>-windows-x64.zip           Windows 原生产物
├── <id>-<version>-macos-arm64.zip           macOS Apple Silicon 产物
├── <id>-<version>-macos-x64.zip             macOS Intel 产物（可选）
└── <上者>.sha256                             每个 zip 的 SHA256（必需）

R2（服务端拉取后转存）：
plugins/<pluginId>/<version>/<platform>-<arch>.zip

zip 内部仍可放 main.js / ui/ / assets/；原生产物按平台装进对应 zip。
```

本地安装目录：

```
<数据目录>/plugins/
├── installed.json               # {id: {version, enabled, installedAt}}；version 就是 current 指针
├── <pluginId>/
│   ├── 1.2.0/                   # 完整解压目录（不可变）
│   └── 1.1.0/
```

- **不可变版本目录 + `installed.json.version` 指针**：升级只新增版本目录并改指针；回退 = 把指针切回旧版本（`PluginInstallService.rollback`）；卸载删整个 `<pluginId>/`。
- 写入用「临时目录 → 校验 → rename」，与项目现有 `writeStringAtomically` 同一思路。

### 3.2 manifest 示例

```json
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "com.example.site-status",
  "name": "站点状态",
  "version": "1.2.0",
  "author": { "name": "example", "url": "https://example.com" },
  "description": "定时检查站点可用性，在大盘显示状态。",
  "icon": "assets/icon.png",
  "minAppVersion": "1.2.0",
  "maxAppVersion": "",
  "compatibility": { "roles": ["primary"], "platforms": ["windows", "macos", "linux"] },
  "permissions": ["network", "storage", "notifications"],
  "networkHosts": ["api.example.com", "*.example.org"],
  "actions": [
    {
      "id": "check",
      "label": "立即检查",
      "description": "请求配置的地址并返回状态码与耗时。",
      "parameters": {
        "type": "object",
        "properties": { "url": { "type": "string", "format": "uri" } },
        "required": ["url"]
      },
      "entry": "main.js#check",
      "timeoutMs": 10000
    }
  ],
  "dashboard": [
    {
      "id": "status",
      "title": "站点状态",
      "display": "status",
      "refreshSeconds": 300,
      "entry": "main.js#poll",
      "metrics": ["status", "latencyMs"]
    }
  ],
  "ui": {
    "detail": [{ "type": "text", "text": "检查目标站点，失败会发提醒。" }],
    "config": [
      { "type": "field", "key": "url", "label": "地址", "kind": "string", "required": true },
      { "type": "field", "key": "timeoutMs", "label": "超时(ms)", "kind": "number", "default": 5000 }
    ]
  }
}
```

约定：
- `id` 用反向域名/作者命名空间，避免与内置 id 冲突；内置 id 保留。
- `apiVersion` 是宿主 API 版本（不是插件版本），宿主按它做兼容；`minAppVersion` 不够直接拒绝安装。
- 动作参数就是 JSON Schema，直接复用现有 `PluginActionDeclaration` 的契约与校验。
- `dashboard.display` 只能取现有 `DashboardDisplayKind`（`number/progress/status/text`），v1 不支持 `customBuiltin`（那要求宿主内置卡片）。

### 3.3 签名

- 发布时对 zip 算 SHA256，用平台私钥 Ed25519 签名；客户端内置公钥（按 keyId 支持轮换）。
- 客户端校验顺序：manifest 解析 → `id/version` 合法 → SHA256 → 签名 → `minAppVersion` → `apiVersion` → 兼容性 → 权限展示 → 用户确认 → 落盘。
- 支持**撤销列表**（`revocations`）：已安装的插件版本被撤销时，客户端标记「已停用，原因…」，不静默删除。

### 3.4 原生产物的额外约束（新前提）

- **macOS**：Hardened Runtime 默认开启 library validation，宿主只能加载 Apple 签名或同 Team ID 签名的 dylib。插件必须用与宿主同一个 Developer ID 签名；不要为了省事给宿主加 `com.apple.security.cs.disable-library-validation`（等于允许任意库注入）。独立可执行产物还要公证；下载后的 `com.apple.quarantine` 要在验签后清掉。
- **Windows**：原生 DLL 建议 Authenticode 签名，否则 SmartScreen 警告、企业策略可能拦截。
- **ABI**：manifest 必须带 `hostApiVersion` 与 `uiSchemaVersion`；native 产物与宿主 Flutter/Dart ABI 绑定，semver 不能替代兼容性判断。
- **摘要来源**：CI 为每个 zip 出 `.sha256` 旁路。Worker 只校验格式并透传，客户端下载后复核；不在 Worker 里对整包做 WebCrypto 摘要（会撞 128MB isolate 内存上限）。

---

## 4. 运行时与权限

### 4.1 宿主 API（QuickJS）

v1 只开放这些（脚本桥统一走 `PluginScriptConfig`，权限判定集中在 `PluginPermissionPolicy`）：

| 能力 | 说明 | 默认 |
| --- | --- | --- |
| `plugin.network.get(url, headers?)` | 需要 `permissions: ["network"]`，且主机必须命中 `networkHosts`（精确或 `*.example.com`）；仍拦截回环/内网/CGNAT；只做 GET，响应 2MB、15s 超时 | 需声明 |
| `plugin.storage.get/set/remove` | 需要 `permissions: ["storage"]`；200 键 / 512KB，按插件隔离 | 需声明 |
| `plugin.notify(title, body)` | 需要 `permissions: ["notifications"]`；走宿主通知出口（当前为系统通知 + 日志），标题 ≤80、正文 ≤2000 | 需声明 |
| `plugin.log(level, message)` | 写 AppLogger，带插件 id | 总是 |
| `diary.read` / `tasks.read` | 只读、按天/按 id；尚未开放脚本 API | 预留 |
| `files` / `process` / `clipboard` / `vault` | 只接受声明，v1 没有脚本直连 API；`vault` 仅通过宿主 `vault.*` 动作读写本插件名下条目 | 仅声明 |
| `native` | 官方 sidecar 的执行门槛：manifest 声明 `native` 后可用 `native.start/call/stop/status`；只对 `com.dobuilder.*` + 市场签名开放，不等同沙盒 | 官方 sidecar |

**不开放**：`fetch`、`setTimeout`（宿主提供 `sleep` 需另议）、文件系统、进程/命令、任意宿主对话框、终端凭据、保险箱直连、设置写入。
**配额**：单次动作 10s / 32MB、单次宿主调用 100 次、网络响应 2MB；每插件每天调用次数、崩溃 3 次自动停用仍待补。

### 4.2 声明式 UI（v1 组件集）

只做 8~10 个组件：`text`、`number`、`progress`、`status`、`row`、`column`、`section`、`list`、`button`、`link`。全部映射到现有设计 token，不引入第二套视觉。

- 详情页：`ui.detail`
- 配置页：`ui.config`（field: string/number/bool/enum/secret）
- 面板：`dashboard[].display` + `metrics`
- 事件：`button` 只能触发本插件声明的 action；宿主执行后刷新 `detail`

**不做**：任意绘制、自定义动画、嵌套滚动容器、插件内路由、插件内 WebView（那是方案 C）。

### 4.3 安全边界

- 插件是**不可信代码**：即使签名通过，也只按 manifest 授权运行；安装/更新必须弹确认框展示权限清单与说明，升级新增权限/域名/原生能力要重新确认。个人数据权限按域拆分（`library` 仅本插件条目，读取用户共享资料库需额外声明 `library.shared`）。
- 签名只证明「来源」，不证明「安全」；第三方上架必须有审核（人工 + 自动检查：manifest 合法性、域名白名单、可疑字符串、包大小）。
- 高危能力（`fs`/`exec`）**永远不开放给第三方**；官方内置插件可以继续用 Dart 实现，不入沙箱。
- WebView 方案（C）如果以后开：独立 storage partition、禁 `file://`、CSP、请求拦截（否则绕过 `http` 白名单）、bridge 只暴露授权 RPC、默认关闭。

### 4.4 界面策略：builtin / declarative / web 三态混合

只做官方插件时，「插件带界面」不等于「界面必须远程下载」。三种 `ui.kind` 可以并存，同一个市场里混用：

| `ui.kind` | 界面从哪来 | 适合 | 不发版能新增/改界面 | 成本 |
| --- | --- | --- | --- | --- |
| `builtin:<id>` | 已编译进程序的 Dart 页面 | 现有 15 个、强 OS 集成 | 否，要发版 | 0（零重写） |
| `declarative` | manifest 里的组件树 | 表单、列表、看板、简单工具 | 是 | 已含在 v1 |
| `web` | 包内 `ui/index.html` + JS | 复杂交互、富文本、图表 | 是 | +30~45 |

- `builtin:<id>` 的市场包只带 manifest + JS + 资源；`minAppVersion` 必须 ≥ 该界面首次随包发布的版本。客户端找不到对应内置页面时拒绝启用并提示升级，而不是显示空白。
- 三种可以组合：同一个插件可以用 `builtin` 主页面 + `declarative` 配置页 + `dashboard` 面板。
- 官方插件仍然建议签名（防篡改/防损坏），但不需要第三方审核、发布者实名、投诉处理这些运营设施。

**逐插件建议**（存量保持 builtin，新增才考虑远程 UI）：

| 插件 | 建议 | 理由 |
| --- | --- | --- |
| cleaner | builtin | 扫盘、删文件、管理员权限 |
| network | **已迁 declarative** | 公网/局域网信息 + 历史列表；动作由宿主实现 |
| hosts | builtin | 改系统 hosts、提权、行级校验 |
| startup | **已迁 declarative** | 注册表/启动文件夹、管理员；复制命令与导出已由宿主动作提供 |
| traces_opencode | builtin | 扫描、删除、执行重装命令、多级确认 |
| sqlite_editor | builtin | 表格、查询编辑器、大结果集 |
| qr_code | declarative | 一个表单 + 一张二维码图 |
| music_player | **已彻底插件化（官方包）** | `../lg-plugin/com.dobuilder.music/`：曲目走资料库 `library.*`，播放走 `audio.playback.*`，歌单只存条目引用；自带大盘卡片、`fileOpeners` 音频打开方式与快捷入口，旧 `music_data` / `music.db` 由插件自行迁移；宿主不再有内置音乐分区或回退页 |
| web_bookmarks | **已迁 declarative** | 列表 + 新增/编辑表单；抓图标仍走宿主 |
| keyboard_music | **已迁 script UI** | 包内 `main.js` + `keyGrid`；全局钩子与音频仍是宿主通用能力 `input.keyboard.*` / `audio.synth.*` |
| opencode_quota / motto / deepseek_peak / system_info | declarative | 配置表单 + 大盘面板，天然适合 |
| logs | **已移出插件体系** | 宿主只读能力 `logs.tail`；主终端与 worker 各读自己的日志 |

**为什么不能把 15 个一律改成远程 UI**：其中 6 个依赖本机 OS/原生；DSL 要覆盖表格、树、编辑器、播放器，等于自建一套 UI 框架（60~90 人日 + 永久维护）；WebView 要把 10 多个页面重写成网页（60~120 人日），还要接受风格分裂、内存上涨、三平台差异。**把远程 UI 定位成「新增插件的能力」，而不是「存量插件的迁移目标」**，是投入产出比最高的划法。

**如果以后开 WebView，需要落实的工程点**：

- 平台：Windows 用 WebView2 封装（如 `flutter_inappwebview` / `webview_windows`，按当前版本核对平台支持），macOS 用 WKWebView，Linux 用 WebKitGTK；Win10/11 一般自带 WebView2 Runtime，精简系统/旧系统要检测并提示。
- 加载：自定义 scheme（如 `app://plugin/<id>/...`）而不是 `file://`，禁远程导航、禁新窗口、禁下载。
- 安全：CSP、请求拦截（只放行 manifest 白名单）、独立 storage partition、bridge 只暴露授权 RPC 且逐次校验权限。
- 资源：同一时间只保留 1 个插件 WebView 实例，切页销毁；WebView 崩溃不影响主进程。
- 离线：所有资源打进包，断网也能显示。

**决策问题**：新官方插件是否必须「不发版就能上线」？

- 不必须 → `builtin` + `declarative` 足够，WebView 先不做（45~65 人日）。
- 必须 → 新增插件用 `declarative`；交互复杂的用 `web`（+30~45）；存量仍保持 `builtin`。

---

## 5. 改造步骤（按依赖顺序）

### Step 1：把目录下沉到纯 Dart 包（2~3 人日）

新建 `packages/plugin_core`（`lgroup_plugin_core`）：
- `PluginManifest` / `PluginAction` / `PluginPermission` / `PluginCompatibility` 模型；
- 版本与 semver 比较、`apiVersion` / `minAppVersion` 校验；
- 包校验（SHA256、签名接口）、安装态模型；
- **主端与 `agent/` 共用**，删掉 `agent/lib/src/plugin_capability.dart` 里的重复目录。

门禁照 `packages/app_core`：`dart format` + `dart analyze` + `dart test` + `no_flutter_import_test`。

### Step 2：本地安装态与加载器（5~7 人日）

- `lib/services/plugins/plugin_store.dart`：`installed.json` 读写（原子 + 串行队列）、启用/停用、卸载、回滚；
- `lib/services/plugins/plugin_installer.dart`：下载 → 校验 → 解压 → 切换；失败回滚；
- `lib/services/plugins/plugin_host.dart`：合并「内置 + 已安装」，提供 `entries` / `byId` / `actions`；
- 改造 `PluginRegistry.all` 的使用方：`tools_page.dart` 从静态列表改为 `PluginHost.entries`，加「已安装/可更新/已停用」徽标。

### Step 3：QuickJS 运行时（8~12 人日）

- `lib/services/plugins/plugin_runtime.dart`：为每个插件建独立 QuickJS runtime（或复用池），注入受控 prelude；
- 宿主 API 实现复用 `TaskApiHost` 的校验与限额逻辑，按插件权限装配；
- 动作调用：`plugin.invoke`（机器人/自动化）只允许 manifest 声明 + 用户已授权的动作；
- 数据源：把 `dashboard[].entry` 注册成 `DashboardDataSource`（拉取型，带间隔）。

### Step 4：声明式 UI（5~8 人日）

- `lib/widgets/plugin_ui_renderer.dart`：组件白名单 → Flutter Widget；
- 配置表单读写 `plugins.<id>`（沿用现有配置存储），并做 schema 校验；
- 插件详情页：权限清单、版本、作者、更新记录、卸载/停用。

### Step 5：市场（服务端已实现，客户端待做）

服务端已落在 `server/src/market.ts` + `server/migrations/0016_plugin_market.sql`，与聊天服务共用同一 Worker、同一 D1，新增独立 R2 桶 `PLUGINS`。设计要点：

- 官方插件专用：写接口默认只认 owner 账号会话（管理台登录 / `pluginctl login`）；部署级 `ADMIN_TOKEN` 只在服务端设置 `MARKET_ALLOW_ADMIN_TOKEN=1` 时作为应急通道，不做作者注册与审核后台。
- GitHub 是唯一来源：`POST .../sync` 按 tag 拉 Release，校验 manifest 的 `id/version` 与登记项一致，再流式写 R2；摘要由 CI 生成的 `.sha256` 旁路提供。
- 一个插件同时只有一个 `published` 版本；发布新版本会把旧版本转 `archived`。撤销写独立表，已安装客户端靠 `/revocations` 获知。
- 客户端按 `platform + arch + hostApiVersion + uiSchemaVersion` 解析；宁可报「无兼容版本」，也不给一个装不上的包。

接口（公开读 / 管理写）：

| 方法 | 路径 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| GET | `/api/market/plugins?q=&limit=&offset=` | 公开 | 已发布插件列表（含版本/ABI） |
| GET | `/api/market/plugins/:id` | 公开 | 详情 + manifest + ui + 产物清单 |
| GET | `/api/market/plugins/:id/resolve?platform=&arch=&appApi=&uiSchema=` | 公开 | 按平台与 ABI 挑唯一可用版本 |
| GET | `/api/market/download?plugin=&version=&platform=&arch=` | 公开 | 流式下载，带 `x-plugin-sha256` |
| GET | `/api/market/revocations?since=` | 公开 | 增量撤销列表 |
| POST | `/api/market/plugins` | owner 会话¹ | 登记 `{id,name,description,repo}` |
| POST | `/api/market/plugins/:id/sync` | owner 会话¹ | `{tag,runId?}`：拉 Release → R2 → 草稿版本 |
| POST | `/api/market/plugins/:id/versions/:version/publish` | owner 会话¹ | 上架（旧版本自动归档） |
| POST | `/api/market/plugins/:id/versions/:version/unpublish` | owner 会话¹ | 退回草稿 |
| POST | `/api/market/plugins/:id/versions/:version/revoke` | owner 会话¹ | 撤销，可带 `{reason}` |
| GET | `/api/market/admin/state` | owner 会话¹ | 管理视图：全部表 |

> ¹ 写接口默认只认 owner 账号会话。`ADMIN_TOKEN` 仅在服务端设置
> `MARKET_ALLOW_ADMIN_TOKEN=1` 时作为应急通道放行。

上线步骤：
1. `npx wrangler r2 bucket create dobuilder-plugins`（`wrangler.toml` 已加 `PLUGINS` 绑定）。
2. `npm run db:migrate:remote`（新增 0016）。
3. `wrangler secret put MARKET_GITHUB_TOKEN`（私有仓库必需，公开仓库可跳过）。
4. 依次调 `/plugins` 登记 → `/sync` 拉版本 → `/publish` 上架。`MARKET_MAX_ZIP_BYTES` 默认 100MB。

客户端：
- `screens/plugin_market_page.dart`：搜索、分类、已安装、可更新；
- 权限确认弹窗（复用 `showAppConfirm`）；
- 更新检查：启动后延迟检查 + 插件页手动检查；默认手动更新，可开自动。

### Step 6：内置插件迁移（3~5 人日）

- 15 个内置插件加 `source=builtin`、`version`、`permissions` 字段；
- 「无页面」插件（opencode_quota / motto / deepseek_peak / system_info）优先用 manifest 描述动作与面板，实现仍是 Dart（官方内置，不入沙箱）；运行日志已改为宿主能力 `logs.tail`，不再走插件目录；
- 页面型插件保持内置，市场里只作为「官方内置」展示，不可卸载；
- 目标：插件页只有**一份**合并流，市场首页先有内容（官方精选），再开放第三方。

**2026-12-15 进度**：

- 已落地：manifest 支持 `uiKind` / `builtinId` / `permissions`；`PluginHost` 把 `PluginCatalog` 的 15 个内置插件合成 `uiKind=builtin` 条目，与声明式包、已安装包共用一份目录，同 `builtinId` 的包会接管内置页面；市场版本更高时按钮变为「更新」，升级保留旧版本目录并可在插件管理里回退；市场页会标出已撤销的已安装版本。
- 已落地（脚本运行时）：manifest 支持 `runtime.entry` + `actions`，声明式插件可用包内 `main.js` 实现动作；QuickJS 沙箱只暴露 `plugin.call`（限 `uses`）/ `plugin.storage` / `plugin.network.get` / `plugin.notify` / `plugin.log` / `plugin.report`（动作增量进度）/ `plugin.cancelled()`，带超时、内存与宿主调用次数上限；`PluginUiActionRegistry` 与包内脚本动作由 `pluginDispatcherForEntry` 合并分派，工具页按页面生命周期释放引擎；`motto` / `opencode_quota` / `deepseek_peak` / `system_info` 已转声明式，`qr_code` 是首个带 `main.js` 的内置示例。
- 已落地（权限网关）：manifest 新增 `networkHosts`，`PluginPermissionPolicy` 统一判定 `storage` / `network` / `notifications`；网络只放行白名单主机并拦截回环/内网/CGNAT，只做 GET、限 2MB/15s；`files` / `process` / `native` / `clipboard` 只接受声明、没有执行 API，调用直接拒绝并记警告。
- 已落地（存量迁移）：`network` / `web_bookmarks` 转声明式；`list` 支持 `{bind}` 取数组，列表项内按钮按 `{{item.xxx}}` 解析参数并把动作结果写回整页；新增 `network.load` / `network.clear_history` 与 `web_bookmarks.load/save/delete/open/select/reset` 宿主动作。剩余 8 个仍保持 builtin。
- 已落地（撤销闭环）：撤销记录落盘 `<数据目录>/plugins/revocations.json`，`PluginHost` 启动/重载时把已安装的撤销版本标成停用并在市场弹窗单列「已安装但被撤销」；服务端下载接口拒绝撤销版本；已发布版本禁止被 `/sync` 覆盖。
- 未落地：`diary.read` / `tasks.read` 尚未开放脚本 API；`web` / 原生加载未实现，声明 `web` 的插件一律禁用；Ed25519 验签仍缺客户端公钥；每插件每日调用配额与崩溃自动停用、撤销后强制回退仍待补。

**2026-12-20 追加**：宿主动作授权从 `OfficialOnlyPluginAction` 标记改为
`plugin_core` 的 `PluginActionAccess`（发布者 / 插件 id / 信任级别 / 入口 / 能力），
注册表与加载期共用同一判定；`startup` 包升到 1.2.0，补齐复制命令与导出动作，
上架后即可移除内置 Dart 页面回退。音乐键盘也已迁为 `../lg-plugin/com.dobuilder.keyboard_music/` 脚本 UI 包，内置页面与曲目/播放 Dart 实现已删除。

**总估时：客户端约 33~49 人日**；Step 5 服务端市场模块已实现（2026-12-13），不再计入新增工作量。整体仍按 45~65 人日排期，与 v2 分析一致。

---

## 6. 如果要求「存量 15 个也全部远程化」

**结论：不建议。** 代价不是「加一个渲染器」，而是「重写 10 多个页面 + 永久双份维护」：

- 6 个依赖 OS/原生（cleaner、hosts、startup、traces、sqlite_editor、keyboard_music）：WebView/DSL 都碰不到系统能力，只能靠宿主暴露高危 API，等于把「插件」变成「受信任扩展」；
- music_player 涉及后台播放、媒体会话、曲库扫描，网页版要重做一套播放器；
- 表格/树/编辑器（sqlite_editor、traces、startup）用 DSL 复现，需要自建组件库与交互语义；
- 用 WebView 重写 10+ 页面，风格、快捷键、拖拽、右键菜单、无障碍都要逐页对齐；
- 之后每次改这些页面要同时维护 Dart 版与网页版，或者彻底删掉 Dart 版（风险集中在一次大迁移）。

| 路线 | 能覆盖存量 UI | 增量 | 结论 |
| --- | --- | --- | --- |
| 全量 DSL | 部分（表格/树/编辑器吃力） | +60~90 | 等于自建 UI 框架，不建议 |
| 全量 WebView | 大部分（原生 1 个不行） | +60~120 | 可行但不划算，风格/性能受损 |
| 远程 UI（服务端下发） | 理论可行 | +100 以上 | 与本地优先冲突、离线不可用 |
| builtin + declarative + 新插件 web | 存量零重写 | 0 / +30~45 | **推荐** |

**建议**：把「界面能否远程下发」当成**新插件的能力选项**，而不是存量插件的迁移目标。

---

## 7. 验收标准

1. 断网时：已安装插件可正常启停、执行本地动作；市场页显示缓存内容或明确「需要网络」。
2. 装一个插件：下载 → 校验 → 落盘 → 插件页出现 → 面板出现，全程不重启应用。
3. 升级失败/签名错误：保持旧版本可运行，给出可读错误，不破坏 `installed.json`。
4. 权限：未声明的域名请求被拒绝；插件读不到保险箱、终端 token、日记附件。
5. 隔离：插件死循环 10s 被终止；连续崩溃 3 次自动停用；不影响主进程。
6. 分身：主端安装的插件动作可在分身侧按权限出现（或明确说明不支持）。
7. 安全：撤销一个版本后，客户端在插件市场标记「已撤销」并自动停用该版本；强制回退到更早版本仍待补。

---

## 8. 已确认与剩余决策

**已确认**：只做官方插件（不需要第三方审核/发布者实名/投诉处理，省 10~15 人日）；插件不碰本地数据（只给 `diary.read` / `tasks.read` 只读，`fs`/`exec` 永不开放）。

**剩余决策**：

1. **新官方插件是否必须「不发版就能上线」？**
   - 不必须 → 存量与新增都用 `builtin` + `declarative`，45~65 人日，WebView 先不做。
   - 必须 → 新增插件用 `declarative`，交互复杂的用 `web`（+30~45）；存量仍保持 `builtin`。
2. **存量 15 个界面是否接受继续随包发布？** 建议接受：它们依赖 OS/原生，远程化收益低、代价高（见 §6）。
3. **官方插件是否仍要签名？** 建议要：不解决「第三方不可信」，但能防篡改、防下载损坏、支持撤销；成本约 2~3 人日。
4. **插件包是否允许热更新配置与静态资源（图标/文案/面板定义）？** 建议允许：这些是数据不是代码，manifest + assets 就能做到，不需要发版。
