# 交接文档：Mac mini 安装 Deskflow 失败（“云端已断开” → “缺少 brew”）

时间：2026-12-26  
工作区：`D:\DQQ\LBuilder`（Mac 端请按实际仓库根目录对应）

## 一、当前结论（TL;DR）

1. **“云端已断开”已解决**：不是云端鉴权失败，是客户端 `HomeShell._syncAccountChatConnection()` 在账号未登录时误把 RemoteBotAgent 的本机共享连接断开了。已修复并构建，客户端连接现在稳定。
2. **服务端已部署到 `3404676`**：线上 `/api/version` 已确认是 `34046761c5e341ff7eb9d7d0dd06832b3d891694`，`/health` 正常。之前派发“提示成功但没执行”是因为线上旧版本 `fdf8d1f` 的 `insertBotTask` 有 27 列 / 26 个 `?` 的 SQL 缺陷，现已随部署修复。
3. **当前阻塞**：任务已真正下发到 `mac mini - 2`，分身端执行失败：
   `ProcessException: No such file or directory`
   `Command: brew install deskflow`
   原因是 Mac mini（macOS x64 / Intel）没有安装 Homebrew；同时 Deskflow 在 Homebrew 官方 API 里 `formula/deskflow.json`、`cask/deskflow.json` 都是 404，brew 渠道本身也可能无效。
4. **正确方向**：Mac mini 应走官方 dmg 安装。Deskflow 定义里已经有 macOS x64 / arm64 的官方 dmg 下载来源，但**分身端远程 `app.install` 目前只支持 brew / winget / npm，还不支持远程安装 dmg**。

---

## 二、问题时间线与证据

客户端日志（Windows）：`D:\DQQ\DoBuilderData\logs\dobuilder.log`

### 1. 最初“云端已断开”

- 日志显示：客户端发 auth → 收到 `control.state` / `primary.state` → 几毫秒后 `连接状态 connecting -> disconnected`；12:44:51 甚至收到 `ready` 进入 `connected` 后 4ms 又被断开。
- 全程没有 `收到服务端错误帧`，也没有 `连接已关闭 code=...`，说明是客户端主动 `disconnect()`。
- 根因：`HomeShell.didChangeDependencies()` 每次都调用 `_syncAccountChatConnection()`；收到 `primary.state` 会触发界面重建，再次进入 `didChangeDependencies()`；账号未登录时旧逻辑无条件调用 `chat.disconnect()`，把 RemoteBotAgent 用本机终端凭据建立的共享连接断掉。之后每 15 秒重连一次又被断，UI 一直未连接，点安装就提示“云端已断开”。
- 已修复：`home_shell.dart` 改为只有 `_autoConnectedKey` 非空（本页曾因账号登录自动连接）时，登出后才断开；未登录时不再误杀 RemoteBotAgent 的本机连接。

### 2. 修复后“提示成功，再次点开还是未安装”

- 13:56:47 客户端日志：
  `派发应用任务：ct_778effa4-8b1f-494b-8247-8fd6b9152ff5（mac mini - 2 / app.install / args={app: deskflow, channel: brew}）`
- 之后没有任何 `bot_task_accepted` / `bot_task_progress` / `error` 回帧。
- 原因：当时线上服务端还是 `fdf8d1f`，其 `insertBotTask` 的 INSERT 语句有 27 列但只有 26 个 `?`，执行即抛 `26 values for 27 columns`，`handleBotTaskDispatch` 在发送 `bot_task_accepted` 前中断。
- 客户端提示“成功”只代表 `dispatchBotTask` 把帧写进 WebSocket 并返回本地生成的 `taskId`，不代表服务端已接受。

### 3. 服务端部署后“提示安装失败，缺少 brew”

- 已部署本地 `lg-server` HEAD `3404676`（包含 `de4be31` 的 27 占位符修复和 `3404676` 的主终端显式确认 `app.install` 免二次审批）。
- 部署后日志：
  - 14:05:23 派发 `app.install`（mac mini - 2 / deskflow / brew）
  - 14:05:24 收到 `bot_task_accepted`
  - 14:05:25 收到 `bot_task_result`，随后服务端错误帧：
    `mac mini - 2：执行失败：ProcessException: No such file or directory`
    `Command: brew install deskflow`
- 说明任务链路已通，失败点转移到了 Mac mini 本地执行环境。

---

## 三、Deskflow 定义与安装渠道现状

### 定义源文件

- `LGroup/desktop/config/apps/deskflow.json`
- 生成快照：`LGroup/desktop/assets/apps/snapshot.json`
- 生成工具：`LGroup/desktop/tool/apps/build_snapshot.dart`
  - `dart run tool/apps/build_snapshot.dart`
  - `dart run tool/apps/build_snapshot.dart --check` 只校验快照是否与 `config/apps` 一致，不验证渠道可用性。

### Deskflow 当前配置

`deskflow.json` 同时有：

- `installChannels`（旧字段，仍在）：
  - `winget` / `Deskflow.Deskflow` / `windows`
  - `brew` / `deskflow` / `macos`（**这就是 Mac mini 走的渠道**）
- `installSources`（新统一字段）：
  - `package-manager`: winget、brew（同上）
  - `archive`: macOS x64 官方 dmg：
    - URL: `https://github.com/deskflow/deskflow/releases/download/v1.27.0/deskflow-1.27.0-macos-x86_64.dmg`
    - sha256: `8aca3c77a1b16b9a3d6b8a380e5e38a0e6abf6d241bb32dcf3cf8b67abbff5d8`
    - executable: `Deskflow.app`
  - `archive`: macOS arm64 官方 dmg：
    - URL: `https://github.com/deskflow/deskflow/releases/download/v1.27.0/deskflow-1.27.0-macos-arm64.dmg`
    - sha256: `dd21e79e566314394214906d3338c505d337af536fc580c022ee3fadffad0c97`
    - executable: `Deskflow.app`

相关提交：`9e87d65 feat(应用): Deskflow 定义补 macos x64/arm64 官方 dmg 下载来源`（但旧的 brew 渠道仍保留）。

### 为什么 Mac mini 会走 brew

- 分身应用页 `LGroup/desktop/lib/screens/terminal_satellite_apps_tab.dart` 的 `_channels` 只认包管理器类来源（winget / brew / npm），注释明确写了 dmg/pkg 当前还不能由分身远程安装。
- 分身端 `lg-agent-worker/agent/lib/src/app_manage_capability.dart` 的 `app.install` 也只从 `definition.installChannels` 里筛选 `winget / brew / npm` 并拼命令执行，不会走 `installSources` 里的 `archive`。
- 因此只要 Mac mini 上没有 brew，就会在 `Process.run('brew', ...)` 报 `No such file or directory`。

---

## 四、用户当前追问（Mac 端新对话重点）

用户问：

1. **为什么这里会被配置为 brew 安装？**
2. **每个安装渠道是怎么创建的？不会校验吗？**
3. **如果某个渠道失效，管理端会提示吗？**

目前已经查到的答案：

- **渠道创建方式**：应用定义由 `LGroup/desktop/config/apps/*.json` 手写/管理台编辑后生成快照；管理台编辑器在 `lg-admin/lib/src/pages/app_definition_editor.dart`。
- **管理台本地校验**（`_validate()`）只检查格式：
  - app id / version / 名称 / 许可证 / 说明必填
  - 至少有一个渠道/已有产物，或 `managedInstall=false`
  - 渠道 `packageId` 非空、至少选一个平台
  - 下载来源平台/架构不能重复、URL 必须 `https://`、sha256 64 位十六进制、size 非负整数、相对路径不能越界
- **服务端校验**（`lg-server/src/apps.ts`）同样只做结构校验：
  - `CHANNELS = winget / brew / npm`
  - packageId 正则、平台/架构、format（zip/tar.gz/dmg/pkg）、source（external/managed）、external URL 至少一个、sha256、size、相对路径等
- **没有做可用性探测**：
  - 不检查 brew formula/cask 是否真的存在
  - 不检查 winget / npm 包是否存在
  - 不检查下载 URL 是否可访问、文件大小/sha256 是否匹配
  - 没有渠道健康检查、失效标记或管理端告警
- **结论**：当前管理端不会提示 brew 渠道失效；只有在真实设备执行 `app.install` 时才会报错（本次就是这样暴露的）。
- 另外文档 `LGroup/desktop/doc/app-install-sources-plan.md` 的“待做”也写明：
  1. 远程派发 `app.install` 还不支持 `kind=archive`，需要新增 dmg 路径（强制 sha256 复核 + 域名白名单 + `InstallerRegistry` 固定 handler，模型不能传 URL/命令）。
  2. worker 快照 `lg-agent-worker/agent/lib/src/builtin_app_snapshot.g.dart` 仍是旧快照，需要跑 `tool/sync_apps.ps1` / `.sh` 同步，否则分身侧应用目录看不到 Deskflow 1.1.0。

---

## 五、各仓库当前状态（交接时）

### LGroup

- 当前分支：`main`，HEAD `e5c1cb8 feat(账号数据): 收口账号与云端数据源，未登录锁定分身分区`，`ahead origin/main 7`
- 已包含本次修复/日志：
  - `desktop/lib/screens/home_shell.dart`：修复未登录误断共享连接（已在 `e5c1cb8` 中）
  - `desktop/lib/screens/terminal_platforms_page.dart`：补齐应用任务派发、Deskflow 被控派发的成功/失败日志（已在 `e5c1cb8` 中）
- **仍未提交**（工作区）：
  - `core/chat_core/lib/src/chat_connection.dart`
  - `core/chat_core/lib/src/chat_session.dart`
  （新增握手/auth 摘要、错误帧、帧类型、关闭码、状态切换日志）
- 工作区还有**其他会话/任务的未提交改动**（dashboard、plugin、apps_page、app_definition 等）以及未跟踪文件 `.deveco/`、`core/app_kit/lib/services/components/`、`core/app_kit/test/host_component_service_test.dart`；不要盲目回退。
- 当前运行中的客户端：`desktop/dist/LGroup-release/lgroup.exe`（13:56:18 启动），`data/app.so` 时间为 13:27:33，已包含修复与日志。

### lg-server

- 分支 `main`，HEAD `3404676 fix(派发): 主终端显式确认的应用安装/更新/卸载免二次审批`
- 工作区干净，`ahead origin/main 7`
- 已部署线上：
  - `/api/version` → `3404676`
  - `/health` → `ok: true`
- 部署命令：`cd lg-server && npm run deploy`（`node scripts/deploy.mjs`）
- 无新增 D1 migration。

### lg-agent-worker

- 分支 `main`，HEAD `7fab629 chore(内核同步): 同步 plugin_core 的 kind/render manifest 模型`，`ahead origin/main 2`，工作区干净
- 尚未修改 dmg 远程安装；`builtin_app_snapshot.g.dart` 需要同步。

---

## 六、建议的下一步

### 先解阻塞（二选一）

1. **临时手动安装**：在 Mac mini 上用官方 Intel dmg 安装：
   `https://github.com/deskflow/deskflow/releases/download/v1.27.0/deskflow-1.27.0-macos-x86_64.dmg`
   校验 sha256 `8aca3c77a1b16b9a3d6b8a380e5e38a0e6abf6d241bb32dcf3cf8b67abbff5d8`，安装到 `/Applications/Deskflow.app`。
2. **补齐远程 dmg 安装**（推荐作为正式修复）：
   - `lg-agent-worker/agent/lib/src/app_manage_capability.dart`：支持 `installSources` 里的 `kind=archive`（macOS dmg）
   - 复用 `app_core` 的 `SystemAppInstaller` / `MacDmgInstaller`（`LGroup/core/app_core/lib/src/system_app_installer.dart`、`installers/macos_installers.dart`）
   - 强制 sha256 复核、固定下载域名白名单、固定 `InstallerRegistry` handler，不允许模型传 URL/任意命令
   - `LGroup/desktop/lib/screens/terminal_satellite_apps_tab.dart`：让分身应用页展示可远程安装的 dmg/archive 来源
   - 同步 `lg-agent-worker/agent/lib/src/builtin_app_snapshot.g.dart`（跑 `tool/sync_apps.ps1`/`.sh`）
   - 重新构建并更新 Mac mini 上的 agent（macos x64）

### 再回答/改进渠道校验问题

- 评估是否移除 Deskflow 的 `brew` 渠道（Homebrew 官方 API 查询为 404），或保留但加前置检测/提示。
- 给管理端/服务端加渠道可用性校验或巡检：
  - brew：检查 formula/cask 是否存在
  - winget / npm：检查包是否存在
  - archive：HEAD/GET URL、校验 size/sha256
  - 管理台显示渠道状态（可用/失效/未验证），失效时给运营提示
- 客户端“派发成功”提示可考虑改为等待 `bot_task_accepted` 后再提示成功，避免“假成功”。

---

## 七、关键代码位置速查

| 内容 | 路径 |
| --- | --- |
| Deskflow 应用定义 | `LGroup/desktop/config/apps/deskflow.json` |
| 应用目录快照生成 | `LGroup/desktop/tool/apps/build_snapshot.dart` |
| 应用定义模型 / installSources 解析 | `LGroup/core/app_core/lib/src/app_definition.dart` |
| 包管理命令拼装 | `LGroup/core/app_core/lib/src/app_catalog_view.dart`（`AppPackageCommands`） |
| dmg 安装器 | `LGroup/core/app_core/lib/src/system_app_installer.dart`、`installers/macos_installers.dart` |
| 主端分身应用弹窗 | `LGroup/desktop/lib/screens/terminal_satellite_apps_tab.dart` |
| 分身端 app.install 能力 | `lg-agent-worker/agent/lib/src/app_manage_capability.dart` |
| 分身端应用目录/快照 | `lg-agent-worker/agent/lib/src/builtin_app_catalog.dart`、`builtin_app_snapshot.g.dart` |
| 管理台应用定义编辑器 | `lg-admin/lib/src/pages/app_definition_editor.dart` |
| 服务端应用定义校验 | `lg-server/src/apps.ts` |
| 安装来源设计/待办文档 | `LGroup/desktop/doc/app-install-sources-plan.md` |
| 客户端日志 | Windows：`D:\DQQ\DoBuilderData\logs\dobuilder.log` |

---

## 八、Mac 端续办结果（2026-12-26）

拉取最新代码后（LGroup `eb0be8f`、lg-agent-worker `7e5c7c3`、LGroup_plugins `7fa788b`），按第六节「补齐远程 dmg 安装」完成正式修复，并移除失效的 brew 渠道。

### 已落地

1. **移除 Deskflow 失效 brew 渠道**
   - 实测 `https://formulae.brew.sh/api/formula/deskflow.json` 与 `cask/deskflow.json` 均为 404。
   - `desktop/config/apps/deskflow.json` 删除 macOS `brew`（`installChannels` 与 `installSources` 同步），`instructions` 改为「Windows winget / macOS 官方 dmg」；版本保持 `1.1.0`。
   - 重生成 `desktop/assets/apps/snapshot.json`，并同步 `lg-agent-worker/agent/lib/src/builtin_app_snapshot.g.dart`。
   - 因此 Mac mini 不再默认尝试 `brew install deskflow`。

2. **下载安全边界（主仓共享包 `app_core`）**
   - `core/app_core/lib/src/system_app_installer.dart` 新增 `allowedHosts` 与固定常量 `kRemoteInstallAllowedHosts`（github.com、objects.githubusercontent.com、release-assets.githubusercontent.com、mirrors.tuna.tsinghua.edu.cn）：主源、镜像与重定向（最多 5 跳，手动跟随）都必须是 https 且在白名单内；sha256 仍无条件复核。
   - 已同步到 `lg-agent-worker/packages/app_core`，`check_packages_sync.sh` 10 包一致。

3. **分身远程支持 dmg/archive（`lg-agent-worker/agent/lib/src/app_manage_capability.dart`）**
   - 来源统一从 `AppDefinition.resolvedInstallSources` 读取；`app.install` / `app.update` 支持包管理器与系统安装包（dmg / pkg），`app.uninstall` 仍只走包管理器且没有可卸载来源时不注册该能力。
   - archive 路径复用 `SystemAppInstaller(allowedHosts: kRemoteInstallAllowedHosts)`：下载 → sha256 → `InstallerRegistry` 固定 handler，架构按 `uname -m` / `PROCESSOR_ARCHITECTURE` 精确匹配（识别不出则拒绝指定架构的产物）。
   - 任务参数只传来源标识 `channel`（包管理器名，或 `archive|平台|架构|格式`，不含 URL），且必须与内置定义中的来源严格相等；模型/任务无法传任意 URL 或命令。

4. **分身应用页（`LGroup/desktop/lib/screens/terminal_satellite_apps_tab.dart`）**
   - 从设备上报的 `capabilitySpecs` 读取 `app.install` / `app.update` / `app.uninstall` 的 `channel` enum，只展示分身确实支持的来源；旧分身无 enum 时退回包管理器渠道，避免误派发。
   - 安装/更新确认弹窗展示官方 dmg 的完整 URL 与 sha256，派发只带来源标识；无 dmg 能力的旧分身显示「需在本机安装（暂无远程在线渠道）」。

### 验证

- `app_core`：安装器/安装来源测试全过（含白名单、镜像、跨域名重定向、白名单内重定向）。
- `lg-agent-worker/agent`：`dart analyze` 无问题，`app_capability_test.dart` 全过（架构筛选、非白名单拒绝、任意 URL 作为来源被拒）。
- `desktop`：`flutter test test/terminal_satellite_apps_tab_test.dart` 6 项全过，`flutter analyze` 无问题。
- `check_packages_sync.sh`：10 个共享包与主仓一致。

### 仍需在 Windows 侧 / 线上处理

1. 发布新的 Deskflow 定义到服务端：`APPS_SERVER_URL=… ADMIN_TOKEN=… node scripts/publish_apps.mjs --only deskflow`（否则分身内置快照仍是旧的 brew 定义）。
2. 重新构建并安装 Mac mini（macOS x64）的 worker 与桌面客户端，使新能力规格生效；之后在分身应用页点「安装」即可远程下载官方 Intel dmg 安装。
3. 渠道可用性巡检与客户端「等待 `bot_task_accepted` 再提示成功」尚未实现（`lg-server` / `lg-admin` 不在此工作区）：建议增加 brew formula/cask 存在性、winget/npm 包、archive URL/size/sha256 的定期探测与管理台状态标记，从源头避免再次配置失效渠道。
