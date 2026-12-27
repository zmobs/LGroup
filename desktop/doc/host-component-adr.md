# ADR：可选系统组件（host component）

> 状态：已接受（2026-12-26）｜P0、P1 已实施
> 关联：[app-center-plan.md](./app-center-plan.md) §10、[native-plugin-platform-adr.md](./native-plugin-platform-adr.md)

## 1. 背景

ffmpeg 这类能力有三个特征同时成立：

1. **不属于任何单个插件**：多个插件都要转码，动作名不能被某个插件占用；
2. **体积大、更新频繁**：不能编进主程序，主程序也不该为它背 GPL；
3. **必须共享一份**：每个插件各带一份会把磁盘和下载量放大 N 倍。

而插件体系明确**不支持插件之间互调**（`manifest` 没有 `dependencies`，调度器只认本插件的
`uses`/`actions`，sidecar 会话按 pluginId 隔离）。所以「把 ffmpeg 做成插件，让别的插件调用它」
在当前模型里走不通，除非先补跨插件调用契约。

## 2. 决策

引入**宿主组件**这一层，与内置能力、插件并列：

| 层 | 归属 | 更新 | 用户入口 | 例子 |
| --- | --- | --- | --- | --- |
| 内置能力 | 编进宿主（纯 Dart） | 随 App 发版 | 无 | `qr.generate` |
| **宿主组件** | 宿主域，多插件共享 | 独立版本，可单独装/卸 | 无（可选组件列表） | ffmpeg |
| 插件 | 插件域 | 随插件包 | 插件页 | hosts / sqlite_editor |

判定口径沿用三条：**谁持有进程、谁命名动作、谁负责更新**——ffmpeg 三条都指向宿主。

### 2.1 组件就是「不可启动的便携应用」

不新造数据模型，直接复用应用中心：

- `AppSurface` 增加 `component`；组件定义必须写 `surfaces: ["component"]` + `launchable: false`，
  由 `AppDefinition.isComponent` 判定。
- 定义字段沿用 `AppDefinition` / `AppArtifact`：`platform`、`arch`、`sha256`（必填）、`size`、
  `format`、`unpackRoot`、`executable`、`url`、`mirrors`、`license`、`licenseUrl`。
- 安装/校验/去重/原子落盘全部交给 `PortableAppInstaller`（下载 → 无条件 sha256 复核 → 解包 →
  临时目录改名）。按 sha256 去重意味着多个组件/应用引用同一份包只占一份磁盘。
- 组件语义封装在 `core/app_kit/lib/services/components/host_component_service.dart`：
  `status` / `install` / `uninstall`，卸载默认按 `dependencies` 做反向依赖检查。

### 2.2 不做 sidecar

ffmpeg 是批处理 CLI，不需要常驻进程：

- 一次任务 = 一个子进程（`-progress pipe:1 -nostats`，argv 由宿主拼装）；
- 进度从 stdout 的 `key=value` 读（`out_time_us` / `speed` / `progress=end`）；
- 取消 = kill 进程；超时 = 既有 `PluginActionTimeoutAware`。

因此**不引入** native sidecar 的握手、心跳、孤儿守望，也不存在「多个插件抢同一个 sidecar」的
会话归属问题。

### 2.3 能力以宿主动作暴露，插件只声明 uses

| 动作 | 说明 |
| --- | --- |
| `media.ffmpeg.status` | 组件是否可用、版本、体积、入口文件名 |
| `media.ffmpeg.install` | 下载安装（600s），进度经 `context.report` |
| `media.probe` | ffprobe 读容器/流/时长（60s） |
| `media.transcode.start` | 起页面级 job，立即返回 `transcodeJobId`（30s） |
| `media.transcode.status` | 进度 / 已处理时长 / 倍速 / 是否结束 |
| `media.transcode.cancel` | 结束子进程 |

授权：`permissions: {component.media, files}`；`access` 限定 `publishers = com.dobuilder`、
`minTrust = market`、`exposures = {ui, script}`（**不开放 remote**：远程任务不能悄悄转码本机文件）。

### 2.4 安全边界

- **只收结构化白名单**：`input/output/copy/startSec/durationSec/videoCodec/audioCodec/crf/preset/scale`；
  调用方自带的 `args` 被忽略，argv 完全由 `MediaTranscodeRequest.buildArguments()` 生成。
- 路径校验：输入输出必须是绝对路径、输入必须存在、输出父目录必须存在、两者不能相同。
- 编码器别名只映射到 **LGPL 构建里存在的软件编码器**与 `copy`；未知编码直接拒绝，不让插件
  用编码器名字当参数通道。
- 未安装组件时所有动作返回 `component_missing` + 安装引导，不静默失败。

### 2.5 许可证

主分发用 **LGPL 构建，不打包 `libx264` / `libx265`**（GPL）：

- 软件编码：H.264 → `libopenh264`（BSD），HEVC → `libkvazaar`（LGPL），VP9 → `libvpx-vp9`，
  AV1 → `libsvtav1`；
- 其余走硬件编码器（NVENC / QSV / AMF / VideoToolbox）；
- 要 x264/x265 就单独发一个 GPL 变体，`license` 字段写清、与 LGPL 版不混发。

### 2.6 分发

- 制品托管在自有 R2 + COS，客户端拿 `external` URL + 镜像列表，同一 `sha256` 校验通过即接受；
- 定义走应用中心同一条签名链路（`/api/apps/admin/definitions` + `/api/apps/catalog`），
  服务端 `normalizeSurfaces` 已允许 `component`；
- `PortableAppInstaller` 目前**拒绝** `ArtifactSource.managed`（需要服务端票据），
  组件不要用 managed，等票据通道落地再切换。

## 3. 后果

正面：

- ffmpeg 与插件解耦，任何插件通过 `uses` 就能用，不需要跨插件调用、不需要依赖声明；
- 体积从主程序里移出，按平台/架构按需下载，且全机共享一份；
- 装、卸、更新、回滚、sha256 校验全部复用既有链路，没有第二套安装器。

代价与限制：

- 组件不是插件：没有插件页、不进应用网格，也没有 `PluginTrust` 的 local 渠道（只有目录里的
  签名定义）；
- 转码任务是**页面级 job**（页面关闭/`ui.cancel` 即取消），后台常驻转码需要后续阶段另做；
- 组件按 id 硬编码在动作里（当前只有 `ffmpeg`），多组件并存需要把它们做成参数或新增动作组；
  `media.*` 已接入能力提供者机制：内置 ffmpeg 组件是默认提供者，插件可在 `manifest.provides`
  声明提供 `media.*` 脚本动作；有插件提供者时与内置组件一起由用户选择，转码 job 后续
  `status`/`cancel` 按启动提供者路由。组件安装/卸载仍复用 `HostComponentService`；
- 平台覆盖取决于制品：首个里程碑只出 Windows x64。

## 4. 实施状态

已实施（P0）：

- `core/app_core/lib/src/app_definition.dart`：`AppSurface.component` + `isComponent`
- `core/app_kit/lib/services/components/host_component_service.dart`
- `desktop/lib/screens/apps_page.dart`：组件段（版本、体积、安装/卸载）
- `lg-server/src/apps.ts`：`normalizeSurfaces` 接受 `component`

已实施（P1）：

- `core/plugin_core/lib/src/host_api.dart`：`media.*` 六个动作与权限
- `core/app_kit/lib/services/components/media_process.dart`（参数白名单、argv、进度解析）
- `core/app_kit/lib/services/components/media_action_handlers.dart`（handler、任务表、job 推进度）

待办：

1. 产出 LGPL 构建制品并上传 R2/COS，写 `config/apps/ffmpeg.json` 后跑
   `dart run tool/apps/build_snapshot.dart` 并发布；
2. 编码器可用性探测（`ffmpeg -encoders`）与硬件编码优先的自动降级；
3. macOS（arm64）与 Linux 制品；
4. 后台常驻转码（跨页面任务与配额）；
5. 若将来要做「插件调用另一个插件的能力」，再单独起草跨插件调用 ADR——本 ADR 不解决它。

## 5. 被否决的方案

| 方案 | 否决原因 |
| --- | --- |
| 把 ffmpeg 做成插件，加一个特殊 `uiKind` | 只解决分类，不解决跨插件调用与「页面关闭即停」的生命周期，还多一个孤儿插件 |
| 每个插件自带 ffmpeg 二进制 | 体积重复、版本漂移、sha256 无法统一校验 |
| 编进主程序 | 主程序体积与 GPL 义务、发版节奏都不允许 |
| 通用插件宿主 + 插件 DLL | 第三方原生代码的威胁模型不同，且 ADR 已明确本期不做 |
| 用「应用中心」里的普通可启动应用 | 应用语义是「用户启动的程序」，没有 uses 授权链与共享会话 |

## 6. 后续：内置浏览器（系统 WebView）

浏览器首版不做成可下载组件，而是作为**宿主能力**复用系统 WebView：

- 实现选型 `flutter_inappwebview` 6.1.5：Windows 走 `flutter_inappwebview_windows`（WebView2），
  macOS 走 `flutter_inappwebview_macos`（WKWebView）；Linux 暂不支持。
- 宿主动作 `browser.status` / `browser.open` / `browser.close`，权限 `component.browser`，
  仅 `com.dobuilder` 发布者、market 及以上、`ui` + `script` 入口可用。
- `browser.open` 支持能力提供者插件：`kind=capability` 的插件可用 `runtime` + `actions`
  实现同名 `browser.open`，并在 `provides` 里声明；调用方调用时宿主检测可用提供者，
  多于一个（含宿主内置浏览器）时由用户选择，取消则不开任何浏览器；没有插件提供者时
  回落内置浏览器。提供者插件暂只提供 `browser.open`，不开放插件内嵌 WebView。
- 地址策略只允许 `http/https`，导航拦截只放行 `http/https` 与 `about:blank`，禁止弹窗与设备权限；
  Windows 用 `WebViewEnvironment(userDataFolder)` 按插件隔离资料目录，macOS 用非持久化
  `WKWebsiteDataStore`（不落盘、单窗口隔离）。
- 构建注意：Windows 需要 PATH 里有 `nuget.exe`（插件 CMake 下载 WebView2 包），
  `windows/CMakeLists.txt` 给插件注入了 `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS`
  以兼容新版 MSVC；macOS 首次构建需要 `pod install` 更新 `Podfile.lock`。
