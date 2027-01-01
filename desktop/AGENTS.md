# AGENTS.md

面向 AI 编程助手 / Agent 的项目说明。改动本项目前先读此文件。

## 本仓在 LBuilder 多仓布局中的位置

原单仓已拆成多个仓库，统一放在工作区根目录 `LBuilder/` 下：

```
LBuilder/
├─ LGroup/          # 本仓（公开）：core/ 共享包 + desktop/ 桌面端 + mobile/ 鸿蒙端
├─ lg-agent-worker/   # 无头 worker（私有，独立 git 仓，远端仍叫 lg-agent-worker）
├─ lg-server/         # 云端 worker（TS）+ server_manager（Go）
├─ lg-admin/          # 统一管理台（原 manage_console）
├─ lg-plugin-engine/  # 插件执行引擎（私有，独立 git 仓）：packages/plugin_engine
└─ doc/
```

本文件位于 `LGroup/desktop/`，其中所有 `core/...`、`mobile/...` 路径都相对 **LGroup 仓库根**；
`../lg-server`、`../lg-agent-worker`、`../lg-admin`、`../lg-plugin-engine` 是同一工作区的兄弟仓。
插件执行内核在 `../lg-plugin-engine/packages/plugin_engine`（宿主策略、目录加载、QuickJS 运行时、动作调度、安装与原生 sidecar 监督）；`core/app_kit` 与 `desktop` 通过相对路径依赖它，动作实现/UI 渲染/公开契约仍在本仓。

> **插件宿主边界**：插件只能在桌面主终端（primary 产物 + windows/macos/linux 白名单平台）加载与执行；判定、门禁分层、远程分阶段的唯一口径见 [doc/plugin-host-boundary.md](./doc/plugin-host-boundary.md)。涉及插件装 / 跑 / 调用、市场发布、云端派发的改动都以此为准。

## 开工前先同步远端（必做）

**开始任何任务前，第一件事是同步远端**，不要直接在过时或已分叉的基线上改代码、提交、推送。

```bash
git fetch origin
git status -sb          # 看 ahead / behind
git pull --rebase origin main
```

- `behind` 不为 0 时先拉取再动手；落后远端的分支上不要开工。
- 同时 `ahead` 和 `behind`（分叉）时先停下来看差异：`git log --oneline HEAD..origin/main`，弄清远端改了什么再决定 merge / rebase，不要凭感觉硬合并。
- 提交前、推送前再 `git fetch` 一次；推送被拒说明远端有新提交，先拉取解决，**禁止 `git push --force`**（除非用户当次明确要求）。
- 本地有未提交改动时先提交或 stash，再拉取；不要拿别人的改动做 rebase。
- 较大改动放在独立分支上做，不要在 `main` 上长期堆积未推送的重构提交；推送前确认 `main` 可以 fast-forward。
- 拉取或提交后，Mac 上按下方「macOS 分身构建约定」重新构建分身产物。

## 运行时日志（排查问题的第一抓手）

软件**已内置运行时日志系统**，遇到运行时异常、崩溃或行为异常时，先看日志。

### 日志文件位置

默认数据目录下的 `logs` 子目录：

```
%APPDATA%\DoBuilder\data\logs\dobuilder.log
```

- 文件超过 **2 MB** 自动轮转：当前内容改名 `dobuilder.previous.log`，新建 `dobuilder.log` 继续写（只保留一份历史，旧的 previous 会被覆盖）。
- 如果用户自定义过数据目录（设置里改过），则以自定义目录为准，日志仍在其下的 `logs/`。
- 路径解析代码：`lib/data/app_config.dart`（`defaultDataDirectory` → `%APPDATA%/LGroup/data`）、`lib/data/app_paths.dart`。

### 日志格式

```
YYYY-MM-DD HH:MM:SS.mmm [级别] [模块Tag] 消息
    error: <异常对象>
    <堆栈前 16 行>
```

级别：`DEBUG` / `INFO` / `WARN` / `ERROR`。内存中保留最近 800 行；Debug 构建同时打到控制台（`debugPrint`）。

### 全局异常自动捕获（无需手动埋点）

在 `lib/main.dart` 中已挂接，未处理异常会自动写入日志：

- `FlutterError.onError` → 框架/界面层异常，tag `Flutter`
- `PlatformDispatcher.instance.onError` → 平台层异常，tag `Platform`
- `runZonedGuarded` → 未捕获的异步异常，tag `Zone`

排查崩溃时优先搜索 `ERROR` 与这三个 tag。

### 如何在代码里读/写日志

- 核心实现：`lib/core/app_logger.dart`（单例 `AppLogger.instance`）。
- 应用启动时（`main.dart:47`，`runApp` 之前）调用 `AppLogger.instance.init(paths.dataDirectory)`。
- 业务代码统一用 `AppLogger.instance.info/warn/error/debug(tag, message, error:, stackTrace:)`。
- 切勿用裸 `print(...)` 记录需要排查的信息，统一走 `AppLogger`。

### 在应用内查看

应用内有「运行日志」页（`lib/screens/log_page.dart`）：可查看、复制、刷新，并一键「打开日志目录」。注意：该页面仅显示文件尾部约 40k 字符，**不支持按级别/tag/时间段过滤**（如需精细排查，直接用文本工具打开 `dobuilder.log`）。

### 排查建议

1. 先用文本工具打开 `dobuilder.log`（必要时看 `dobuilder.previous.log`）。
2. 按时间定位问题发生时刻，往前翻上下文。
3. 搜 `[ERROR]` 及 `Flutter` / `Platform` / `Zone` tag 找崩溃点。
4. 若信息不足，可在相关代码处临时加 `AppLogger.instance.debug(...)` 再复现。

## 项目概况

- 类型：Flutter（Windows 桌面，本地优先）应用。
- 定位：日记、工程文件管理、Git 状态查看与备份集中工作台。
- 入口：`lib/main.dart` → `lib/app.dart`。
- 数据：SQLite（`do_builder.db`）+ 日记目录（`diary/`），均位于上述数据目录。
- 质量门禁：`./tool/check.ps1`（format + analyze + test），CI 见 `.github/workflows/ci.yaml`；本地带报告跑测试、实机截图冒烟与 CI 报告产物见 `doc/testing-and-reports.md`。
- 文档：`doc/architecture.md`、`doc/engineering-module.md`。

## 命名约定（LGroup 改名后）

- 品牌与界面文案统一叫 **LGroup**；应用主类 `LGroupApp`，Dart 包前缀 `lgroup_`（如 `lgroup_app_kit`），主程序包 `lgroup`。
- Windows 产物：`lgroup.exe`（主程序）、`lgroup_manage.exe`（管理台）。改了 `BINARY_NAME` / `project()` 后必须删掉 `build/windows` 再构建，否则旧 CMakeCache 里的 `$<TARGET_FILE_DIR:旧名>` 会让生成步骤直接失败。
- **有意未改**：数据目录（`%APPDATA%\DoBuilder`、`~/.do_builder`、`do_builder.db`）、加密派生串（`DoBuilder/secret/v1` 等）、`MethodChannel` 名（`dobuilder/*`）、开机自启/文件关联注册名（`DoBuilder.TextEditor`、AUMID `DoBuilder.Reminder`）、插件 id（`com.dobuilder.*`）、鸿蒙 bundleName（`com.dobuilder.primary`）、macOS bundle id（`com.dobuilder.app`）、worker 侧二进制与服务名（`dobuilder-agent`）、`DOBUILDER_*` 环境变量、云端 Worker/D1/R2 物理名与域名。改这些要连带做数据/身份迁移，单独评估。

## 开发约定

- **导航分区单一数据源**：新增/调整一级导航只改 `lib/core/nav_sections.dart`。
  页面、角标、解锁规则都按 `NavSectionId` 关联，禁止在 `home_shell.dart` 里按
  下标写页面映射；新增 id 会强制补 `_buildSectionPage` 的 switch 分支，漏了
  编译不过。`test/nav_sections_test.dart` 守护 id / 标题 / 角标的对应关系。
- **关联用稳定标识，不用列表下标**：跨模块跳转、徽标、页面映射一律用 enum /
  id / name；下标只在同一个渲染循环内部使用。历史上「回收站角标显示待备份数量」
  和「快捷入口跳错分区」都是下标硬编码漂移导致的。
- **共享 Flutter 层在 `core/app_kit`**：`core` / `models` / `data` / `services` /
  `widgets` / `modules` 与依赖容器 `composition/app_scope.dart` 都在这里，包名
  `lgroup_app_kit`。`lib/` 只放主终端入口（`main.dart` / `app.dart` /
  `main_agent.dart`）、`screens/` 和需要引用页面的装配清单
  （`composition/{plugin_registry,dashboard_catalog,dashboard_contributions,plugin_dashboard_bridge}.dart`）。
  新增基础能力先判断它属于「主终端独有界面」还是「两端共用」：共用的放 app_kit。
  app_kit **不得** import `package:lgroup/`（`package-boundary` 规则 +
  `core/app_kit/test/no_app_import_test.dart`），否则会形成包级环。
- **架构边界有门禁**：分层方向、转发垫片、`modules/task` 纯度、`models`/`data` 的
  Flutter 纯度由 `tool/architecture_guard.dart` 检查，`test/architecture_gate_test.dart`
  让它随 `tool/check.ps1` / CI 生效；单独跑用
  `dart run tool/check_architecture.dart`。`lib/` 与 `core/app_kit/lib` 会各扫一次
  （扫 app_kit 时报告前缀是 `../core/app_kit/lib/`）。新增反向依赖会直接失败；修掉存量后要顺手
  调小 `layerDirectionBaseline`（扫描会提示「可以下调」），不要留着虚高的基线。
  层号与例外（`composition` 既装配又当容器、`modules/**/presentation/**` 与 `widgets`
  同层）见 `doc/architecture.md#分层`。
- **UI / 文案 / 交互规范**：新增或修改界面、弹窗、提示前先读
  `doc/ui-conventions.md`（设计 token 用法、术语表、按钮动词表、交互约定、
  禁用清单）。二次确认统一用 `lib/core/app_confirm.dart` 的 `showAppConfirm`，
  轻提示统一用 `lib/core/app_feedback.dart`，日志统一用
  `lib/core/app_logger.dart`，不要各写各的。
- **数据看点卡片尺寸契约**：给 `dashboard.panels` 写 `ui.json` 卡片（`card.json`）前先读
  `doc/dashboard-card-size-contract.md`：顶部实时面板与千里眼共用最小槽位 **240 × 140**
  （内边距 12/10，内容区约 216 × 120，高度随字号缩放 1.0–1.5 倍），卡片默认按
  `env.sizeClass == xs` 排版；`env` 额外提供 `minWidth/minHeight/sizeClass`，尺寸变化同帧生效。
  顶部按 240 列宽单行排布，放不下的按已选顺序尾部收起为 `+N`，不得压缩槽位；
  内容溢出时宿主显示滚动条（Debug 另有角标与日志），不要依赖滚动展示核心信息。
  契约真源 `core/app_kit/lib/modules/dashboard/domain/dashboard_card_size.dart`，
  回归测试见 `test/plugin_card_layout_test.dart` / `dashboard_card_ui_test.dart` /
  `dashboard_service_test.dart`。
- **插件主界面规范**：新增/修改插件主页面（`PluginPageHost` / `PluginScriptPageHost`）先读
  `doc/plugin-page-shell-spec.md`：宿主保证最小视窗 **360 × 480**（高度随字号缩放 1.0–1.5 倍），
  低于下限时横向/纵向滚动兜底；`env` 提供 `viewportClass`（`xs/sm/md/lg`，主依据）、`pane`
  （`main/side/single`）、`textScale`、`minWidth/minHeight`；`layoutClass` 仅兼容保留。
  副屏是固定 360–460px 窄栏（默认 420），始终 `viewportClass == xs`；固定分区页不叠右栏标题栏，
  右栏操作经 `PaneShellScope` 注入页头。页头固定由宿主 `PluginPageShell` 提供：
  主页面左侧返回箭头（脚本页先退页面栈再退出）、右侧重新加载、`Esc` 等价返回；
  对话框/弹层宿主传 `useBackArrow: false` 保留关闭 `×`。插件不得自绘页头按钮。
  契约真源 `core/app_kit/lib/widgets/plugin_ui/plugin_page_size.dart` /
  `plugin_page_shell.dart`，测试见 `core/app_kit/test/plugin_page_responsive_test.dart`、
  `desktop/test/plugin_script_page_test.dart`、`desktop/test/plugin_pages_golden_test.dart`。
- **插件开发能力与 agent 手册**：开发/修改插件前先读 `doc/plugin-capabilities.md`
  （能力地图：能力域 → 入口/权限/第三方可用性/限制 + 不能做的事）与
  `doc/plugin-agent-playbook.md`（形态选择、任务配方、开发闭环、发布前自检与排障）。
  细节按需跳 `plugin-host-api.generated.md` / `plugin-sdk.md` / `plugin-ui-spec.md` /
  `plugin-script-ui.md` / 卡片与插件主界面契约，不要在这些索引文档里重复抄参数表。
- **插件 SDK 资产同源生成**：`plugin-template/schema/*`、`plugin-template/plugin.d.ts`、
  `plugin-template/docs/host-actions.md` 与 `doc/plugin-host-api.generated.md` 由
  `core/plugin_core` 的 manifest 规则 / UI 组件表 / Host API 目录生成，禁止手改。
  改完 `manifest.dart` / `ui_schema.dart` / `host_api.dart` 后运行
  `dart run tool/generate_plugin_sdk.dart`；漂移由 `test/plugin_sdk_assets_test.dart`
  与 `test/plugin_host_api_catalog_test.dart` 守住。`pluginctl docs [分组]` 看动作目录，
  `pluginctl sdk` 重新生成模板资产。
- **脚本 UI（Weex-lite）**：`uiKind=script` 的插件由 QuickJS 返回组件树，协议在
  `core/plugin_ui_runtime`（纯 Dart），渲染/会话在 `core/app_kit/lib/widgets/plugin_ui`。
  仍然只允许白名单组件、`uses` 动作与宿主持有的 `form`；不要为脚本 UI 开任意
  Flutter Widget/DOM/CSS。改协议同步 `doc/plugin-script-ui.md` 与 SQLite 试点。

## macOS 分身构建约定（拉取 / 提交后必做）

Mac 端日常只需要分身端；主力端在 Windows 构建。在本项目里**每次拉取新代码后**
（`git pull` / `git fetch` 合并远端后）以及**每次提交完代码后**（包括代用户提交），
都必须立即运行下面的脚本来更新 release 分身产物：

```bash
bash scripts/build_macos.sh
```

脚本默认**先按当前 HEAD 的完整 commit SHA 尝试从 GitHub Release 拉取已构建的产物**；
命中且校验通过就直接替换 `dist` 产物、跳过 flutter build，**只有拉不到（未命中 / 无 token /
校验失败 / 工作区脏）才回退到本地构建**，本地构建成功后会按 SHA 上传供后续复用。
即：优先复用远端构建物，拉不到才本地编译，不是每次都重新编译。

- 默认即 release，产物固定为 `dist/macos/release/LGroup Agent.app`。
- 脚本自动定位 Flutter 与 CocoaPods，并处理 Ruby 2.6 的 `pod` 启动问题，
  不需要额外配 PATH；不要改用 `flutter build` 手敲命令。
- 构建完成后向用户报告**产物路径**与成功/失败；失败要定位并修好，不能只说失败。
- **不要**执行 `--install`，除非用户当次明确要求安装到 `/Applications`。
- **不要**构建主力端；Mac 上只产出分身端。
- 构建若被环境中断（非代码错误），重试到完成为止。
- 脚本会检测正在运行的分身：构建前先优雅退出，构建完从新产物自动重启（不需要手动杀进程，也不要在构建期间继续用旧产物）。

### 产物复用（GitHub Releases，按 commit SHA 匹配）

`build_macos.sh` 默认先按当前 HEAD 的完整 SHA 从 GitHub Release（tag `satellite-artifacts`）
查找 `LGroup-Agent-macos-<sha>.zip`，命中且校验通过就直接使用、跳过 flutter build；
未命中 / 无 token / 校验失败一律回退本地构建。本地构建成功后会按 SHA 上传，供其他机器复用。
CI 打 `v*` tag 或手动 dispatch `.github/workflows/build-agents.yml` 时也会上传一份作为兜底，
产物按「平台 + 种类」分开（`agent` 是分身本体，`app` 只是可选界面）：
`macos` job 出 `LGroup-Agent-macos-<sha>.zip`（Flutter 分身界面）和
`LGroup-Agent-macos-headless-<sha>.zip`（无头 worker + 钥匙串助手，解压是 `dobuilder-agent/`
目录），`linux` job 出 `LGroup-Agent-linux-<sha>.tar.gz`（+ `.sha256`，解压后是
`dobuilder-agent/` 目录，含 `dobuilder-agent` / `dobuilder-runtime` / `libdobuilder_qjs.so`），
`windows` job 出 `LGroup-Agent-windows-<sha>.zip`（+ `.sha256`，含两个 `.exe`、
`libdobuilder_qjs.dll`、安装/卸载脚本与 `SHA256SUMS`）。
四者都进同一个 Release tag `satellite-artifacts`；push 到 `main` 只跑 `ci.yaml` 的检查，不出包。
macOS 无头 agent 由 job 里**改 pubspec 之前**的步骤产出，保证版本标签不带 `-dirty`；
macOS 侧暂无 QuickJS sidecar，`runtime.*` 在 macOS worker 上不可用（已知缺口）。
Linux runner 固定 `ubuntu-22.04`（glibc 2.35）：产物绑 runner 的 glibc，换镜像等于换最低支持发行版。

- token 配置（私有仓库，需要 repo 读写权限）：环境变量 `DOBUILDER_GITHUB_TOKEN`，
  或写入 `~/.config/dobuilder/github_token`（单行纯 token）。未配置时整套复用自动跳过，
  行为与改造前完全一致；可用 `bash scripts/macos_release.sh info` 查看解析结果。
- `worktree` 有未提交改动时产物与 SHA 不一一对应，复用与上传都会自动跳过，避免污染同 SHA 的产物。
  CI 的 `sed` 只改下载镜像配置、产物仍对应 `GITHUB_SHA`，故 workflow 上传时带 `--allow-dirty` 显式豁免。
- 可选分发通道：仓库 Variables 配 `DOBUILDER_SERVER_URL`、Secrets 配 `ARTIFACT_TOKEN` 后，
  出包 workflow 会额外把产物 `PUT /api/artifacts/upload`（`scripts/upload_artifact.sh`），
  服务端存 R2 并按 `(platform, arch, kind)` 维护 `latest.json`；未配对的新设备用一次性
  配对码换 10 分钟票据下载（`POST /api/artifacts/ticket` → `GET /api/artifacts/download`）。
  未配置这两个值时整步跳过，行为与改造前一致。契约见 `doc/satellite-cli-first-consolidation.md` §10.1。
- 需要强制本地构建时用 `bash scripts/build_macos.sh --no-release`。
- 产物校验四重：SHA256 校验文件、`codesign -v`、bundle id `com.dobuilder.agent`、
  `com.apple.security.files.user-selected.read-write` entitlement，任一不满足即拒绝复用。

### 构建结果守望（Windows，可选）

不用每次自己开 Actions 页面看结果：

```powershell
# 等当前 HEAD 这次推送的构建结果（失败作业、失败步骤、关键日志、产物是否齐）
powershell -NoProfile -File tool/watch_build.ps1

# 看某个 run / 某个 SHA / 某个 tag（build-agents 由 v* tag 触发）
powershell -NoProfile -File tool/watch_build.ps1 -Run <runId>
powershell -NoProfile -File tool/watch_build.ps1 -Sha <sha> -Tag <tag>

# 装成常驻守望：有管理员权限装计划任务，否则自动退到登录启动项；结果写进提醒中心
powershell -NoProfile -File tool/install_build_watch.ps1 -RunNow
powershell -NoProfile -File tool/install_build_watch.ps1 -Uninstall
```

- 仓库默认按 `DOBUILDER_GITHUB_REPO` → 名为 `github` 的 remote → `~/.config/dobuilder/github_repo`
  解析；token 按 `DOBUILDER_GITHUB_TOKEN` → `~/.config/dobuilder/github_token` → `git credential`
  里已存的 GitHub 凭据解析（不落盘）。
- 常驻守望只报「上次之后新结束」的 run（状态在 `%LOCALAPPDATA%\DoBuilder\ci-watch\`）。
- 构建结果默认写进 **LGroup 提醒中心**：优先调 `remind` CLI（`dist/remind/`，带 JSON
  回执），没有 CLI 时落盘 `<数据目录>/reminder_inbox/<runId>.json` 由应用每 15s 导入
  （`lib/services/reminder_inbox.dart`）。应用当时没开也不会丢，下次启动补进来。
  默认只投失败，成功加 `-NotifySuccess`；要另弹桌面通知加 `-DesktopNotify`，
  推群用 `-Webhook`（飞书 / 企业微信 / Slack / Discord）。
- 出包 workflow 结束后会额外核对 `satellite-artifacts` Release 里该 SHA 的
  macOS / Linux 产物是否齐全 —— 构建绿了但产物没上传时，按 SHA 复用会落空。

### 提醒中心内核（CLI 优先）

提醒的模型、存储与用例在纯 Dart 包 `core/reminder_core`（`lgroup_reminder_core`），
Flutter 的「提醒」（内核仍叫提醒中心）只是它的一个客户端；外部应用用 `remind` CLI，不需要知道数据目录与 JSON 编码。

- 存储：`<数据目录>/reminders/reminders.json`（跨进程锁 + 原子替换），不依赖 SQLite，
  CLI 可 `dart compile exe` 成单文件分发；文件损坏时报错而不是静默清空。
- 模型：`kind=timer|notice`（到点提醒 / 事件通知）；`title`（≤80）、`body`、`url`、
  `severity`、`source`；`id` 就是幂等键（`--dedupe`），重复投递只留第一条。
- CLI：`add / list / show / ack / cancel / import / dirs`，`--json` 输出
  `{"ok":…,"data":…}`，退出码 0/2/3/4；相对时间 `--in 10m`。编译用
  `scripts/build_remind_cli.ps1`（或 `.sh`），产物在 `dist/remind/`。
- 门禁：`cd core/reminder_core && dart pub get && dart format --output=none
  --set-exit-if-changed . && dart analyze && dart test`（CI job `reminder_core`，
  本地随 `tool/check.ps1` 一起跑）。`no_flutter_import_test` 守住反向依赖。
- 主力端已接这一层：`main.dart` 建 `ReminderCenter`，`DiaryReminderService` 通过
  `CoreReminderRepository` 读写同一份 JSON；旧 SQLite 提醒首次启动一次性迁移
  （标记 `reminders/.migrated-from-sqlite`，迁移失败自动退回 SQLite）。
  `notice` 只待确认、不进调度，提醒中心里单独一个「通知」区块（`notice_section.dart`），
  到达时弹一次顶部横幅（同一 id 只弹一次）。
- **到点是「待确认」不是「完成」**：`_fireDue` / 启动补偿只写 `notifiedAt`，用户点
  「完成 / 稍后 / 顺延」后才 `done`；侧栏「提醒」角标、托盘角标与
  `DeviceRuntimeStatus.reminders.unconfirmedCount` 统计 `isAwaitingAck`
  （到点未确认 + 待确认通知），别改回只数 `notice`。侧栏入口 2026-12-21 起叫「提醒」。启动补跑用
  `checkDue(aggregate: true)`，多条命中只出一条汇总横幅。
- **后台投递只剩一条链路**：`DiaryReminderService.onNotify` → `AttentionDelivery.deliverReminder`
  （前台只补提示音；后台按偏好写托盘 + 发系统通知）。系统通知在
  `lib/services/desktop_notification_service.dart`（Windows PowerShell toast + HKCU AUMID、
  macOS `osascript`、Linux `notify-send`），全局默认方式选「静默」即提醒总静默。
  新增主动弹窗/系统通知前先看 `doc/architecture.md#提醒到达链路唯一允许主动打扰的功能`。
- 外部应用直接调 `remind` 写 store 时，应用每 15s 按文件修改时间自动 refresh。
- 构建守望优先调 `remind` CLI（`-RemindCli`，有 JSON 回执）；CLI 不存在时退回收件箱
  JSON，两者最终都进内核，`remind import` 也能吃历史文件。

## server-manager（Debian Go + SQLite 部署管理）

- Go 服务/CLI 在 `server_manager/`：管理多个 Go + SQLite 部署（manifest、systemd、制品拉取、SHA256、回滚、自更新）。安装脚本 `server_manager/deploy/install.sh`；门禁：`cd server_manager && go test ./... && go vet ./...`。
- 人机入口是「扩展能力 → 服务」一级分区：`NavSectionId.services` + `desktop/lib/screens/services_page.dart`，状态与 SSH 操作在 `core/app_kit/lib/services/server_manager/services_controller.dart`（多服务器，配置存 `<数据目录>/services/config.json`）。旧的 `com.dqq.server_manager` 插件与 `server_manager` 应用页条目已移除。
- 控制通道仍是 SSH，不是公网 API：`core/app_kit/lib/services/server_manager/` 拼装固定 CLI（`ServerManagerClient`），`server_manager.*` action 注册在 `core/app_kit/lib/services/plugins/server_manager_actions.dart`。
- 运行时契约保留：`core/app_core/lib/src/app_runtime_contract.dart` 仍暴露 `server_manager.*` 给 `app.invoke`（机器人/自动化）；只是不再出现在应用页（`assets/apps/snapshot.json` 已移除条目，应用页按 id 兜底过滤）。
- 发布：`.github/workflows/release-server-manager.yml` 出 linux amd64/arm64 + sha256 + `latest.json`；服务器只拿只读 token，LGroup 不持有制品库凭据。
- 详细设计、manifest、部署与安全边界见 `doc/server-manager.md`。

## 无头 Agent / 分身包结构

- **运行时已迁出主仓**：无头 worker（协议、连接、能力、runtime、CLI、三平台构建脚本）
  在独立仓库 `lg-agent-worker`（本地并列检出在 `../lg-agent-worker`，不纳入本仓）。
  主仓只保留 `core/agent_protocol`：实例目录约定、控制面传输与客户端、Windows toast
  脚本。**改控制面协议要两个仓库同时改**，这里和那边各有一份 `core/agent_protocol`。
  主仓不再有 `agent/` 目录、`tool/build_agent_*.sh`、能力文档生成门禁（`cap docs --check`
  已移到 worker 仓库的 CI）。
- **worker 产物由本仓 CI 构建**：`.github/workflows/build-satellite.yml` 用只读凭据
  （`WORKER_REPO_TOKEN`）拉私有源码，借用公开仓的不计分钟额度出 linux/windows/macos
  三平台产物；配置与产物去向见 `doc/satellite-ci.md`。本地打包按
  `scripts/worker_release.json` 锁定的 commit 校验，换版本要同步该字段。
- 无头运行时是纯 Dart 单包（worker 仓库的 `agent/`，不 import Flutter、不读主力端数据层）：
  - 公共入口 `agent/lib/lgroup_agent.dart`；宿主只引用这个入口，不直接 import `src/`。
  - `agent/lib/src/` 按协议、连接、能力、控制面、凭据、日志分文件。
  - 能力通过 `AgentCapability` 注入：core 负责协议、连接、白名单与回报，具体动作
    （应用、提醒、插件、工程）由宿主在构造 `AgentCapabilities` 时注册。
  - 系统能力统一走 `agent/lib/src/host_api/`：`HostApiOp` 声明平台 / 权限 / 风险 / 参数与
    实现，`HostApiCapability` 声明聊天入口，`hostApiCapabilities` 负责包装；运行时只放行
    `scriptable` 的 op（写操作默认不进脚本）。新增关机、输入、剪贴板这类能力先加这里，
    不要再在 `capabilities.dart` 与 Flutter 侧各写一份。方案见 `doc/agent-host-api.md`。
- CLI 命令：`pair` / `serve` / `status` / `rekey` / `ctl`；`serve` 支持
  `--use-app-credentials`、`--control-socket`、`--log-buffer`。Flutter 侧只是可选 UI 宿主。
- 平台判定只看 `agent/lib/src/platform/agent_platform.dart`（`AgentPlatform` /
  `resolveAgentPlatform`）：握手 `platform`、能力注册、设备探测与构建信息都从这里取，
  不要再写 `x ? Platform.operatingSystem : 'linux'` 这类三元。
- 控制面传输走 `agent/lib/src/platform/control_endpoint.dart`：Unix 是 `worker.sock`，
  Windows 是回环 TCP + `worker.port`（协议、令牌文件后缀与首帧鉴权不变）。CLI、Flutter
  `AgentDaemonBridge` 与 `AgentControlClient` 都只认 `ControlEndpoint`/地址串，不要
  在别处直接 `Socket.connect(InternetAddressType.unix)`。
- Windows 宿主（在 `lg-agent-worker` 仓库）：`tool/build_agent_windows.ps1`（+ `build_quickjs_windows.ps1`）出
  `dist/windows/{dobuilder-agent.exe,dobuilder-runtime.exe,libdobuilder_qjs.dll}`；
  `agent/deploy/windows/install.ps1` 装到 `%LOCALAPPDATA%\Programs\DoBuilderAgent`，
  注册**登录时启动**的计划任务（不装 Windows 服务：Session 0 没有交互桌面，输入/截屏失效）。
  默认数据目录 `%LOCALAPPDATA%\DoBuilderAgent`，首次启动从 `%USERPROFILE%\.dobuilder-agent`
  一次性复制迁移。凭据 ACL 用 `icacls`，`credentials.key` 用 DPAPI 包裹
  （`agent/lib/src/platform/dpapi.dart`）；DPAPI 失败退回 base64 + ACL，但历史密钥仍可读。
  **Windows 分身只出无头 worker，不出独立 Flutter 分身 UI**；平台目录
  （`server/src/platforms.ts` / `app_kit/lib/core/agent_platforms.dart` /
  `terminal_platforms.dart`）已置为 `ready`（2026-12-20）。主终端「分身模式」内置同一份
  `worker/windows` 走 `serve --delegated`，与独立分身名额是两条路径。
- 目录与实例：`--config-dir` 是基础目录，`--instance <名称>` 在其下再分一层
  （`<基础目录>/instances/<名称>`，凭据、工程注册表、运行记录与控制面地址全独立），
  同一台机器可并存多套分身；每条命令（含 `ctl` / `cap`）都认这两个参数，环境变量
  `DOBUILDER_AGENT_CONFIG_DIR` / `DOBUILDER_AGENT_INSTANCE` 同义。解析规则在
  `agent/lib/src/instance.dart`，不要各处自己拼目录。
- 运行时工作区：每次 `runtime.run` 建 `runtime/workspaces/<runId>/` 并作为默认 cwd
  （`app.fs` / `app.exec` 的相对路径落这里，动工程要显式传 `cwd`）；工作区里的写不进
  `changes.json`、不做写前快照、不参与回滚。`runtime_policy.json` 里
  `defaultCwd: "project"` 可退回旧行为。目录 jail 只是路径约束，不是 OS 沙盒。
- 文件沙盒：`<实例目录>/sandbox/{temp,persist}/`，只通过 `sandbox.file.*`（CLI /
  脚本 `app.sandbox.file.*`）访问，路径固定相对 jail、单文件 1 MiB、`temp` 7 天过期；
  写操作审批是 `localOrServer`（CLI `--confirmed` 走通；脚本写入口仍要求
  父进程下发 `writeOps`，当前没有 op 对脚本开放），**不进 remote**；不加密、
  不进备份，不能存密钥。实现在
  `agent/lib/src/sandbox/` + `agent/lib/src/host_api/sandbox_ops.dart`。
- 门禁（CI 的 `agent` job）：
  ```
  cd agent && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test
  ```
- macOS：`tool/build_agent_macos.sh` 产出 worker 与钥匙串助手；`tool/manage_agent_service.sh`
  管理 launchd 常驻。凭据两条来源：干净 Mac 用 `install --pair '<配对串|6位码>'`
  （worker 自配对，写 `~/.dobuilder-agent`，不碰钥匙串）；之前用 App 配过的机器默认
  走 `--use-app-credentials` 复用分身凭据。同一名额不能同时挂两条 `role=agent`。
  控制面鉴权：daemon 启动时把本次令牌写到 `worker.sock.token`（0600），
  `AgentControlClient` / `ctl` / Flutter UI 自动读取，也可用
  `DOBUILDER_AGENT_CONTROL_TOKEN` 覆盖；令牌文件属于实例，不要跨实例复用。
  凭据默认用实例目录的 `credentials.key` 做 AES-GCM；提供口令时改用 PBKDF2，
  `credentials.key` 丢失后旧密文不可解，需要重新配对。
  Linux：`tool/build_agent_linux.sh` + `agent/deploy/install.sh`。
- 版本上报：`agent/lib/src/build_info.dart` 的 `AgentBuildInfo` 是唯一真源，握手帧
  `device.version` 上报 `0.1.0+<sha7>.<yyyyMMdd>` 这样的构建标签。提交号与构建日期由
  构建脚本用 `-DDOBUILDER_BUILD_*` 注入，**不要绕过 `tool/build_agent_*.sh` 手敲
  `dart compile exe`**，否则设备永远上报裸语义版本，主终端分不清新旧构建。
- 部署与自检见 `doc/agent-deploy.md`。`doc/headless-agent-architecture.md` 是后续把
  `agent/` 再拆成独立包的**设计稿**，不是当前结构；改动以 `agent/` 代码为准。
- 聊天内核在纯 Dart 包 `core/chat_core`（`lgroup_chat_core`）：聊天室模型、协议帧、
  连接与传输，主力端、分身 UI 与 daemon 共用同一份。门禁（CI 的 `chat_core` job）：
  ```
  cd core/chat_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test
  ```
  `test/no_flutter_import_test.dart` 守护反向依赖：出现 Flutter / 主力端 import 即失败。
  主仓 `lib/models/chat_models.dart` 只是 re-export 转发。实施方案见 `doc/chat-core-ipc-plan.md`。

- 应用目录在纯 Dart 包 `core/app_core`（`lgroup_app_core`）：`ManagedApp` /
  `AppInvokeSpec` / `kManagedAppCatalog` / 安装检测 / 受控启动，Flutter 的
  `AppManagerService` 与无头 `agent/` 共用同一份，避免「UI 加了应用、CLI 看不到」。
  `app.open` 只接受目录里 `launchable=true` 的应用 id，不接受路径/命令；新增可启动应用
  改 `core/app_core/lib/src/catalog.dart`。门禁（CI 的 `app_core` job）：
  ```
  cd core/app_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test
  ```
  `test/no_flutter_import_test.dart` 守护反向依赖。
  - 本机 CLI 工具发现是**只读**的（`core/app_core/lib/src/tool_discovery.dart` +
    worker `device.tools.discover`），只按候选清单扫 PATH 并上报名称/版本，不含路径；
    发现结果不会自动生成 `app.invoke` 动作。新增可调用工具 = `config/apps/*.json` 定义 +
    `AppRuntimeContract` 受控动作（参考 `rsync`），契约见 `doc/satellite-tool-discovery.md`。

- 任务契约在纯 Dart 包 `core/task_core`（`lgroup_task_core`）：`TaskState` /
  `TaskKind` / `TaskScope` / `TaskEntry` / `TaskSnapshot`，是 `tasks.list`、控制面
  `tasks`、机器人能力与分身控制台共用的**唯一** JSON 形状。主终端 `lib/models/
  device_task_snapshot.dart` 只是转发（保留本机运行态 `DeviceRuntimeStatus`），
  无头 `agent/lib/src/task_feed.dart` 直接产 `TaskEntry`，别再手抄字段对齐。
  - `state` 输出稳定 id（`succeeded` / `failed` / `timeout`…），中文只在 `stateLabel`；
    CLI / 脚本判断一律读 `state` 或 `isFinished` / `isFailure`，不要匹配中文。
  - 判断「计划定义还是执行记录」用 `kind`，不要再用旧 `owner != 'taskCenter'`。
  - 计数与裁剪只在 `TaskSnapshot.fromEntries` 里做一次；`running` 含 `pending`（未结束即算）。
  - 改字段/状态要同时改 `core/task_core/test/task_contract_test.dart`、
    根包 `test/task_contract_parity_test.dart`（两端字段集合一致）与
    `doc/architecture.md#任务中心`。门禁（CI 的 `task_core` job）：
  ```
  cd core/task_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test
  ```

- 分身版本巡检在纯 Dart 包 `core/satellite_core`（`lgroup_satellite_core`）：
  产物索引客户端、`runningCommitOf` / `resolveDeviceDrift` 判定、主终端凭据解析
  （Windows DPAPI）与 `dobuilder-version` CLI。终端设备详情与 CLI 共用同一份口径；
  根包不再保留转发垫片（架构门禁禁止），调用方直接 import 该包。只比 commit SHA，
  不判断「落后/超前」。用法与退出码见
  `doc/satellite-version-check.md`；macOS `mek:v1:` 凭据在纯 Dart CLI 里解不开，
  需显式传 `--server-url / --terminal-id / --token`。门禁（CI 的 `satellite_core` job）：
  ```
  cd core/satellite_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test
  ```
  构建 CLI 用 `scripts/build_version_cli.ps1` / `.sh`（产物 `dist/version/`），不要手敲 `dart compile exe`。

- 能力模块在纯 Dart 包 `core/capability_core`（`lgroup_capability_core`）：
  `CapabilitySpec` / `CapabilityDescriptor` / `CapabilityRegistry` / `CapabilityHost`
  与文档渲染器，daemon（`agent/lib/src/capability/`）与 Flutter（`BotCapabilities`、
  能力文档导出）共用同一份描述与可用性口径。这套能力契约对外叫 **cube**（能力魔方）；
  代码与包名不改，命名只记录在 `doc/capability-module-plan.md` 与本节。
  - 两端都上报的聊天能力 spec 放 `lib/src/shared_capability_specs.dart`；新增/修改
    描述、参数、读写或平台必须改这里，并同时跑
    `agent/test/capability_shared_specs_test.dart` 与根包 `test/bot_capabilities_test.dart`
    的 parity 断言，不要再在两边各写一份。两端覆盖范围不同（`system.clipboard.*` /
    `system.input` 目前只有 daemon），改之前先看文件顶部的分组说明。
  - 暴露面按入口各自校验：控制面（本机 owner）按 `cli`、运行时脚本按 `script`、
    远程任务派发按 `remote`（`HeadlessRuntime` 在执行前用
    `CapabilityHost.exposureBlockReason` 判定）。新增远程入口必须复用它，不要只看
    机器人白名单。
  - `capability_core` 只放契约、可用性、会话与渲染；执行器留在宿主（daemon 用
    `Process`/平台 API，Flutter 用本机服务）。新增 `native.*` / `builtin.*` 能力走
    `agent/lib/src/capability/`，`native` 默认只进 cli/ui，不进脚本。
  - 有状态能力（`stateful: true`）必须实现 `CapabilitySessionHandler`，走
    `cap session start/status/stop`；CLI 本地模式返回 `daemon_required`，直接
    `cap invoke` 返回 `session_required`。daemon 退出前调 `closeSessions()`。
  - 能力文档由描述符生成：`dobuilder-agent cap docs --format md|llm|mcp|json|prompt|html`。
    `doc/capabilities.generated.md` / `doc/capabilities.prompt.md` / `doc/capabilities.html`
    由 `tool/check.ps1` 与 CI 的 `cap docs --check` 守漂移；改能力后先重新生成再提交。
  - 能力命名空间除 `os/builtin/app/plugin/native/sandbox` 外，统一方案还预留
    `data`（主终端代理查询）、`runtime`（RuntimeEngine）、`device`（设备自述）与
    `terminal.<pack>.<action>`（终端专属能力包）。新增能力先看
    `doc/capability-unification-plan.md`，不要再往旧 `AgentCapabilities` 里加。
  - LGroup 的「能力手册」页（`lib/screens/capability_docs_page.dart`）只读
    `capabilities.catalog`，导出文档复用同一个渲染器；不要在页面里手写能力说明。
    它不是一级导航：主力端入口在「终端」页头按钮，分身端在设置页「本机能力」区块。
  - `builtin.*` 的实现放纯 Dart 包 `core/builtin_core`（目前是二维码编码 + 最小
    PNG 输出），daemon 的 `builtin.qr.generate` 与 Flutter 二维码插件动作共用同一份；
    门禁（CI 的 `builtin_core` job）：
  ```
  cd core/builtin_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test
  ```
  - 门禁（CI 的 `capability_core` job）：
  ```
  cd core/capability_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test
  ```

- 分身执行内核在纯 Dart 包 `core/runtime_core`（`lgroup_runtime_core`）：
  `AgentCapability` / `AgentCapabilities`（声明 + 执行器 + 双重白名单）、`protocol`
  帧与 `RuntimeEndpointInfo`、`AgentWsClient`（`RuntimeConnectionConfig` + `ChatLogger`）、
  `PairingClient` / `CredentialCipher`、`AgentTaskFeed` / `AgentBotRegistry`。
  worker 与桌面主终端共用这一份：worker 用本机 host_api 执行器，主终端非分身
  模式用 `BotCapabilities.toRuntimeCapabilities()` 投影；执行器、写确认与敏感能力
  规则仍留在各宿主，内核不 import Flutter、不读数据层。主仓维护，worker 通过
  `tool/sync_packages.*` 同步副本。
  **分身模式执行已归 worker**：主终端 `DelegatedExecutorSupervisor` 申请委托票据、
  拉起内置 `serve --delegated`，先降为纯 chat 释放 executor；任务源读控制面
  `tasks` / `task` 事件，数据能力走 `host.invoke` 中继。进程内 `RemoteBotAgent`
  执行只作为 worker 缺失/版本不匹配时的回退与主终端正常模式本机助手保留。
  见 `doc/satellite-runtime-architecture.md` 与
  `doc/primary-satellite-delegation-plan.md`。
  门禁（CI 的 `runtime_core` job）：
  ```
  cd core/runtime_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test
  ```

- 替身（stand-in）已下线：`stand_in/` Web 包、`server/src/standin.ts`、`proxy_sessions`
  与 `role=proxy` 全部删除。账号改为「每账号 2 台主终端 + 房间 `control_lease` 控制权」，
  见 `doc/multi-primary-terminal-plan.md`；旧设计文档 `doc/stand-in-design.md` 仅作历史。

- 鸿蒙主终端是独立 ArkTS 工程 `mobile/`（bundle `com.dobuilder.primary`），
  只做云端模块：邮箱 + TOTP 登录、`POST /api/me/terminals`（`artifact=primary`）、
  `role=chat` 聊天连接（收发消息、心跳续租、接管 / 让出控制权）与 `role=agent` 执行连接
  （接收 `bot_parse`，调用 OpenAI 兼容 `/chat/completions` 解析后回 `bot_parse_result`）。
  不注册本机能力、不执行任务、不读写本机数据；构建用 `devecocli build`，不要手敲 hvigor。
  代码分层：`net/DbLink`（连接）、`net/DbHttp`（登录与终端）、`net/DbLlm`（大模型）、
  `services/DbAgent`（解析与派发）、`pages/Index`（界面）；改协议先对齐 `core/chat_core` 与 `../lg-server/src/room.ts`。

- 管理员重置认证器是独立 Flutter Windows 桌面应用 `admin_console/`（包名
  `dobuilder_admin`），不接入主力端账号页。`ADMIN_TOKEN` 只存在内存里，关闭窗口
  即清除，禁止加持久化 / 写设置 / 落日志；它只调用 `POST /api/auth/admin-reset`。
  根包 `analysis_options.yaml` 已排除 `admin_console/**`，门禁在自身目录跑：
  ```
  cd admin_console && flutter pub get && flutter analyze && flutter test
  ```
  构建：`flutter build windows --release`（产物在 `admin_console/build/windows/x64/runner/Release/`）。

- **统一管理台 `manage_console/`（包名 `lgroup_manage`）**取代上面的认证器
  重置工具：owner 账号（邮箱 + TOTP）登录后管理「本机应用设置」「插件市场」
  「账号与审计」，其中插件页只读浏览市场目录与发布。设计见 `doc/manage-console-plan.md`。
  - 主界面插件页保留「插件市场」「插件管理」入口：前者从市场下载安装/更新插件，
    后者安装本地插件包并启停/回退/卸载；应用页只做订阅/安装/打开与只读调用说明，
    安装包归档、静默参数与运行选项在管理台。管理台插件页只读浏览市场目录与发布，
    不再承担插件安装/启停/回退/卸载。
  - 登录态只存内存（关闭窗口即失效），禁止落盘 session；`ADMIN_TOKEN` 只作为
    「账号」分区的应急重置通道，同样只留内存。
  - 服务端管理接口接受 `ADMIN_TOKEN` 或 `users.role='owner'` 的账号会话
    （`server/src/accounts.ts` 的 `resolveAdminActor`），审计主体记
    `owner:<userId>` 或 `admin:<hash>`；`owner.ts` 的认领/转移仍只认 `ADMIN_TOKEN`。
  - 管理台与主程序是两个进程，共享 `<数据目录>/plugins`、`<数据目录>/apps`：
    写 `installed.json` 必须走 `PluginInstallService` 的跨进程锁文件
    （`.installed.lock`）；主程序用 `LocalManageWatch` 按文件签名轮询热加载，
    不要在管理台里另写一套 JSON。
  - 共享 UI 在 `core/app_kit/lib/widgets/`：`apps/app_advanced_settings_panel.dart`、
    `plugin_manager_dialog.dart`（`PluginManagerPanel`）、`plugin_market_dialog.dart`
    （`PluginMarketPanel`）；面板必须能脱离 `AppScope` 独立构造。
  - 门禁（CI job `manage_console`，`tool/check.ps1` 同步）：
  ```
  cd manage_console && flutter pub get && dart format --output=none --set-exit-if-changed lib test && flutter analyze && flutter test
  ```
  - 构建：`flutter build windows --release`。根包 `analysis_options.yaml` 已排除
    `manage_console/**`。
  - 旧 `admin_console/` 暂留，确认管理台账号分区可用后删除（P7，见方案文档）。

## CLI 优先（主终端 lgctl）

- 主终端定位 CLI 优先：统一入口 `lgctl`（纯 Dart 包 `core/ctl_core`，构建脚本 `scripts/build_ctl_cli.ps1`→`dist/lgctl/lgctl.exe`），通过主程序内本机回环控制端点（`<数据目录>/ctl/endpoint.json`，`127.0.0.1` + 每会话 Bearer 令牌）访问运行中的 primary 进程；`main_agent.dart` 不启动控制端点。
- 控制端点与命令注册表在 `core/app_kit/lib/services/ctl/`：`PrimaryCtlService`（生命周期 / rebind）、`PrimaryCtlServer`（`/v1/health` `/v1/catalog` `/v1/invoke`）、`CtlCommandRegistry`（参数 schema 校验、`read/write/destructive` 确认、`--yes/--force`、解锁/登录前置、审计写入 `<数据目录>/ctl/audit.log` 且 secret 参数脱敏）、`debug_ctl_commands.dart`、`data_ctl_commands.dart`（P1 数据域）。装配在 `lib/main.dart`（长生命周期服务）与 `lib/app.dart`（日记/解锁前置提供者）。
- 命令通过提供者闭包取当前服务实例，禁止直接读写 SQLite/JSON 绕过运行中主程序；切换数据目录时 `PrimaryCtlService.instance.rebind(paths)`。新增 UI 功能要同步补 CLI 命令，并按 `doc/cli-first.md` §7 流程更新 `core/app_kit/test/ctl_coverage_test.dart` 的分区→域映射与文档表。
- 调试能力：`lgctl status` / `lgctl doctor` / `lgctl logs`（离线读 `dobuilder.log` 与轮转历史，支持级别/tag/时间/关键字/follow/JSON）/ `lgctl audit` / `lgctl catalog`；退出码 0/1/2/3/4/5/64；错误码与协议真源在 `core/ctl_core`。完整约定见 `doc/cli-first.md`。
- 门禁：`cd core/ctl_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test`（CI 包矩阵已含 `ctl_core`，`tool/check.ps1` 同步）；app_kit 的 `test/ctl_server_test.dart` / `ctl_coverage_test.dart` / `ctl_data_commands_test.dart` 与 `vault_ctl_test.dart`。
- 敏感 CLI（`vault.*`）：命令声明 `requiresUnlock + requiresAccount + requiresVaultGrant`；授权只能在「个人数据 → 授权管理」页（`lib/screens/cli_access_page.dart` / `NavSectionId.cliAccess`）在已登录 + 已解锁状态下由用户手动签发，存储 `VaultCtlGrantStore`（`<数据目录>/vault/ctl_grants.json` + 0600 的 `ctl_grants/<id>.token`），CLI 用 `--grant-file` 或自动取最新 token。CLI 不能自签发、不能解锁保险箱；退出登录/锁箱后命令直接失败。文件夹凭据 API（`VaultFolderService.createFolder/putFile/listFiles/readFileBytes/exportFile`）与 `vault_ctl_commands.dart` 配套，写入后必须强制同步密文。
