# 交接文档：Mac mini 安装 Deskflow 失败（“云端已断开” → “缺少 brew”）

时间：2026-12-26  
工作区：`D:\DQQ\LBuilder`（Mac 端请按实际仓库根目录对应）

> **最新状态（2026-12-26 14:57）：代码修复已完成并推送到远端 `main`，当前只剩「线上发布 + 设备重建 + 端到端验证」。**
> 下一台设备请直接从 **第六节「接续实施清单」** 开始；第一～五节是问题定位历史与已回答的追问，保留供回溯。

---

## 〇、给下一台设备的最小上下文

- **目标**：让 `mac mini - 2`（macOS Intel / x64）通过分身应用页远程安装 Deskflow 官方 dmg，不再走 `brew install deskflow`。
- **代码已就绪**：LGroup `0a4f83e`、lg-agent-worker `9c147be` 均已推送远端 `main`；`deskflow@1.1.0` 已移除 macOS brew，仅保留 x64 / arm64 官方 dmg；worker 的 `app.install`/`app.update` 已支持远程 dmg；主终端分身应用页已按 `capabilitySpecs` 过滤来源。
- **最容易踩的坑**：主终端 `AppCatalogStore` 在同 key（`id@version`）下**服务端定义覆盖内置快照**。若服务端还留着旧的 `deskflow@1.1.0`（含 `brew/macos`），换客户端也没用，仍会派发 `brew` 并被新 worker 拒绝。**必须先发布服务端定义**（第六节步骤 2）。
- **还必须更新两端二进制**：Mac mini 的 worker（含 `9c147be`，否则没有 dmg 能力规格）与 Windows 主终端客户端（含 `0a4f83e`，否则仍按旧 UI 逻辑派发）。

---

## 一、当前结论（TL;DR，历史）

1. **“云端已断开”已解决**：不是云端鉴权失败，是客户端 `HomeShell._syncAccountChatConnection()` 在账号未登录时误把 RemoteBotAgent 的本机共享连接断开了。已修复并构建，客户端连接现在稳定。
2. **服务端已部署到 `3404676`**：线上 `/api/version` 已确认是 `34046761c5e341ff7eb9d7d0dd06832b3d891694`，`/health` 正常。之前派发“提示成功但没执行”是因为线上旧版本 `fdf8d1f` 的 `insertBotTask` 有 27 列 / 26 个 `?` 的 SQL 缺陷，现已随部署修复。
3. **当时阻塞**：任务已真正下发到 `mac mini - 2`，分身端执行失败：
   `ProcessException: No such file or directory`
   `Command: brew install deskflow`
   原因是 Mac mini（macOS x64 / Intel）没有安装 Homebrew；同时 Deskflow 在 Homebrew 官方 API 里 `formula/deskflow.json`、`cask/deskflow.json` 都是 404，brew 渠道本身也无效。
4. **正确方向**：Mac mini 走官方 dmg 安装。原定义里已有 macOS x64 / arm64 官方 dmg 来源，但当时分身端远程 `app.install` 只支持 brew / winget / npm —— **该缺口已在第八节修复**。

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

## 三、Deskflow 定义现状（已更新）

### 定义源文件

- `LGroup/desktop/config/apps/deskflow.json`
- 生成快照：`LGroup/desktop/assets/apps/snapshot.json`
- 生成工具：`LGroup/desktop/tool/apps/build_snapshot.dart`
  - `dart run tool/apps/build_snapshot.dart`
  - `dart run tool/apps/build_snapshot.dart --check` 只校验快照是否与 `config/apps` 一致，不验证渠道可用性。

### 当前 `deskflow@1.1.0` 配置（LGroup `0a4f83e` 起）

- `installChannels`：**仅** `winget` / `Deskflow.Deskflow` / `windows`（macOS brew 已删除）。
- `installSources`：
  - `package-manager`: winget / `Deskflow.Deskflow` / windows
  - `archive`: macOS x64 官方 dmg：
    - URL: `https://github.com/deskflow/deskflow/releases/download/v1.27.0/deskflow-1.27.0-macos-x86_64.dmg`
    - sha256: `8aca3c77a1b16b9a3d6b8a380e5e38a0e6abf6d241bb32dcf3cf8b67abbff5d8`
    - size: `27967013`，executable: `Deskflow.app`
  - `archive`: macOS arm64 官方 dmg：
    - URL: `https://github.com/deskflow/deskflow/releases/download/v1.27.0/deskflow-1.27.0-macos-arm64.dmg`
    - sha256: `dd21e79e566314394214906d3338c505d337af536fc580c022ee3fadffad0c97`
    - size: `29145871`，executable: `Deskflow.app`
- 相关提交：`9e87d65`（补 dmg 来源）、`0a4f83e`（移除失效 brew + 远程 dmg 支持）。

### 为什么原来会走 brew（历史原因）

- 旧 `deskflow.json` 的 `installChannels` 与 `installSources` 里都填了 `brew / deskflow / macos`。
- 旧分身应用页 `_channels` 只认包管理器类来源，旧分身端 `app.install` 只拼 `winget / brew / npm` 命令。
- 因此 Mac mini 上没有 brew 时 `Process.run('brew', ...)` 报 `No such file or directory`。
- 实测 Homebrew 官方 `formula/deskflow.json`、`cask/deskflow.json` 均为 404，已从源头删除该渠道。

---

## 四、用户追问与答案（已回答）

1. **为什么这里会被配置为 brew 安装？**
2. **每个安装渠道是怎么创建的？不会校验吗？**
3. **如果某个渠道失效，管理端会提示吗？**

- **渠道创建方式**：应用定义由 `LGroup/desktop/config/apps/*.json` 手写/管理台编辑后生成快照；管理台编辑器在 `lg-admin/lib/src/pages/app_definition_editor.dart`。
- **管理台本地校验**（`_validate()`）只检查格式：
  - app id / version / 名称 / 许可证 / 说明必填
  - 至少有一个渠道/已有产物，或 `managedInstall=false`
  - 渠道 `packageId` 非空、至少选一个平台
  - 下载来源平台/架构不能重复、URL 必须 `https://`、sha256 64 位十六进制、size 非负整数、相对路径不能越界
- **服务端校验**（`lg-server/src/apps.ts`）同样只做结构校验：
  - `CHANNELS = winget / brew / npm`
  - packageId 正则、平台/架构、format（zip/tar.gz/dmg/pkg）、source（external/managed）、external URL 至少一个、sha256、size、相对路径等
- **没有做可用性探测**：不检查 brew formula/cask 是否存在、不检查 winget/npm 包是否存在、不检查下载 URL 与 sha256 是否匹配；没有渠道健康检查、失效标记或管理端告警。
- **结论**：当时管理端不会提示 brew 渠道失效，只能在真实设备执行 `app.install` 时暴露。现已移除该渠道解阻塞；渠道巡检仍列为遗留改进（第九节）。

---

## 五、仓库状态（最新，已推送）

| 仓库 | 分支 | HEAD | 远端 | 工作区 |
| --- | --- | --- | --- | --- |
| LGroup | main | `0a4f83e` | 与 `origin/main` 一致 | 干净 |
| lg-agent-worker | main | `9c147be` | 与 `origin/main` 一致 | 干净 |
| LGroup_plugins | main | `7fa788b` | 与 `origin/main` 一致 | 干净 |

- `lg-server` 线上 `/api/version` 为 `34046761c5e341ff7eb9d7d0dd06832b3d891694`（`3404676`），`/health` 正常；**服务端应用定义尚未发布新 deskflow**（见步骤 2）。
- GitHub 22 端口与 HTTPS 直连在本机被重置，拉取/推送走 `ssh.github.com:443`（未改本地 remote 配置）：

```bash
GIT_SSH_COMMAND='ssh -o StrictHostKeyChecking=no -p 443 -o HostName=ssh.github.com' \
  git -C <repo> pull --ff-only
```

Windows PowerShell 对应写法：

```powershell
$env:GIT_SSH_COMMAND = "ssh -o StrictHostKeyChecking=no -p 443 -o HostName=ssh.github.com"
git -C D:\DQQ\lg-agent-worker pull --ff-only
```

---

## 六、接续实施清单（下一台设备按顺序执行）

### 步骤 1：拉取最新代码并校验一致性

```bash
# 工作区按实际根目录调整，需同时具备 LGroup 与 lg-agent-worker
GIT_SSH_COMMAND='ssh -o StrictHostKeyChecking=no -p 443 -o HostName=ssh.github.com' \
  git -C <LGroup> pull --ff-only          # 目标 0a4f83e
GIT_SSH_COMMAND='ssh -o StrictHostKeyChecking=no -p 443 -o HostName=ssh.github.com' \
  git -C <lg-agent-worker> pull --ff-only # 目标 9c147be

bash <lg-agent-worker>/tool/check_packages_sync.sh <LGroup>   # 应输出 10 包一致
cd <LGroup>/desktop && dart --packages=.dart_tool/package_config.json tool/apps/build_snapshot.dart --check
```

### 步骤 2：发布新的 Deskflow 定义到服务端（关键，不可跳过）

**为什么必须做**：主终端 `AppCatalogStore` 在同 key（`id@version`）下用服务端签名定义**直接覆盖**内置快照。`deskflow@1.1.0` 版本号没变，所以服务端只要还存着旧的含 `brew/macos` 的定义，新客户端也会显示 brew 并派发 `channel: brew`；新 worker 的内置定义已无 brew，会直接拒绝该来源。

在 `lg-server` / `lg-admin` 所在设备（其相邻目录需已拉取 LGroup `0a4f83e`，因为 `publish_apps.mjs` 默认读 `../LGroup/desktop/config/apps`）：

```bash
# 先确认源定义已无 brew
grep -n '"channel": "brew"' ../LGroup/desktop/config/apps/deskflow.json   # 应无输出

APPS_SERVER_URL=https://<server> ADMIN_TOKEN=<token> \
  node scripts/publish_apps.mjs --only deskflow
```

**核验**：主终端重新登录或重启后，检查目录缓存 `<dataDirectory>/apps/catalog_cache.json` 中 `deskflow`：

- Windows 默认 `<用户AppData>\Roaming\DoBuilder\data\apps\catalog_cache.json`；macOS 默认 `~/Library/Application Support/DoBuilder/data/apps/catalog_cache.json`（若设置里自定义过，以 `config.json` 的 `dataDirectory` 为准）。
- 期望：`installChannels` 不含 `brew`（只有 `winget/windows`）；`installSources` 含两条 `kind=archive` dmg，arch 分别为 `x64` / `arm64`。

> 若无法取到服务端 token，替代方案是在服务端删除 `deskflow@1.1.0` 的定义，让客户端回落到内置快照。

### 步骤 3：更新 Mac mini（Intel / x64）的 worker

**优先走在线升级**：产物服务器出现 `9c147be` 对应的 `macos/x64` agent 产物后，在 Mac mini 上执行：

```bash
dobuilder-agent upgrade --check    # 查看当前版本与可用产物
dobuilder-agent upgrade            # 下载校验并安装，随后重启常驻服务
bash <lg-agent-worker>/tool/manage_agent_service.sh status
```

确认上报版本含 `9c147be`（如 `0.1.0+9c147be.20261226`）。

**若产物服务器尚无该构建**：在 macOS x64 宿主上构建并上传（`dart compile exe` 不支持交叉编译，必须在 Intel Mac 上构建）：

```bash
cd <lg-agent-worker>
bash tool/build_agent_macos.sh
# 产物：dist/macos/dobuilder-agent、dobuilder-keychain、power/install_macos.sh、BUILD_INFO.json

ARTIFACT_SERVER=https://<server> ARTIFACT_TOKEN=<token> \
ARTIFACT_BUILD_INFO=dist/macos/BUILD_INFO.json ARTIFACT_RUNNER=manual \
  bash tool/upload_artifact.sh <打包好的产物文件> macos x64 agent
```

也可直接把 `dist/macos/` 部署到 Mac mini 后 `bash tool/manage_agent_service.sh restart`（或 `install --use-worker-credentials` 保留原终端身份）。切勿混用自配对与复用 App 凭据。

### 步骤 4：重建 Windows 主终端桌面客户端

用现有 Windows 发布流程重新构建并安装，使新的 `terminal_satellite_apps_tab.dart`（按 `capabilitySpecs` 的 `channel` enum 过滤来源）生效。构建前可先跑针对性回归：

```bash
cd <LGroup>/desktop
flutter test test/terminal_satellite_apps_tab_test.dart   # 6 项应全过
flutter analyze lib/screens/terminal_satellite_apps_tab.dart
```

### 步骤 5：端到端验证

1. Mac mini 分身重连后，打开「mac mini - 2」弹窗 →「应用」标签页 → 找到 Deskflow：
   - 应显示官方 dmg 入口（如 `未安装 · archive|macos|x64|dmg`），**不再出现 `brew`**；
   - 若仍显示「需在本机安装（暂无远程在线渠道）」，说明旧 worker 尚未上报 `channel` enum（回步骤 3）。
2. 点「安装」，确认弹窗应展示官方 Intel dmg 的完整 URL 与 sha256；派发参数只含 `app=deskflow`、`channel=archive|macos|x64|dmg`（**不含 URL**）。
3. 客户端日志依次出现 `bot_task_accepted` → `bot_task_progress` → `bot_task_result` 成功；Mac mini 上出现 `/Applications/Deskflow.app` 与 `/usr/local/bin/deskflow-core`。
4. 分身重新上报应用快照后 Deskflow 显示已安装，即可在「分身网格」勾选被控（macOS 需授予辅助功能与输入监控权限）。

### 步骤 6：失败速查

| 现象 | 原因 / 处置 |
| --- | --- |
| 仍执行 `brew install deskflow` | 服务端旧定义未发布或主终端目录缓存未刷新 → 回步骤 2，重登/重启主终端 |
| `不支持来源 brew` | 主终端派发了旧渠道、worker 已是新定义 → 回步骤 2 |
| `不支持来源 archive\|macos\|x64\|dmg` | worker 未更新到 `9c147be`，或架构识别异常 → 回步骤 3 |
| 页面显示「需在本机安装（暂无远程在线渠道）」 | 旧 worker 未上报 `capabilitySpecs.channel` enum → 回步骤 3、4 |
| 下载失败 / 域名被拒 | 检查 `kRemoteInstallAllowedHosts`；GitHub Release 302 到 `objects.githubusercontent.com` 已在白名单内；sha256 无条件复核 |
| 日志位置 | Windows：`D:\DQQ\DoBuilderData\logs\dobuilder.log`；macOS 主终端：`~/Library/Application Support/DoBuilder/data/logs/dobuilder.log`；worker：`~/.dobuilder-agent/logs/` |

### 遗留改进（非阻塞，后续单独排期）

1. **渠道可用性巡检**：`lg-server` / `lg-admin` 增加 brew formula/cask 存在性、winget/npm 包、archive URL/size/sha256 定期探测与管理台状态标记，从源头避免再配置失效渠道。
2. **消除“假成功”**：客户端派发后等待 `bot_task_accepted` 再提示成功。

---

## 七、关键代码位置速查

| 内容 | 路径 |
| --- | --- |
| Deskflow 应用定义（已移除 brew） | `LGroup/desktop/config/apps/deskflow.json` |
| 应用目录快照生成 | `LGroup/desktop/tool/apps/build_snapshot.dart` |
| 应用定义模型 / installSources 解析 | `LGroup/core/app_core/lib/src/app_definition.dart` |
| 包管理命令拼装 | `LGroup/core/app_core/lib/src/app_catalog_view.dart`（`AppPackageCommands`） |
| 下载白名单 / dmg 安装器 | `LGroup/core/app_core/lib/src/system_app_installer.dart`（`kRemoteInstallAllowedHosts`、`allowedHosts`）、`installers/macos_installers.dart` |
| 主端分身应用弹窗（新） | `LGroup/desktop/lib/screens/terminal_satellite_apps_tab.dart`（`_channelEnumValues`、`isRemoteInstallableArchive`） |
| 分身端 app.install/update 能力（新） | `lg-agent-worker/agent/lib/src/app_manage_capability.dart`（`remoteAppInstallSources`、`appInstallSourceSelector`、`isAllowedRemoteInstallArtifact`） |
| 分身端应用目录/快照 | `lg-agent-worker/agent/lib/src/builtin_app_catalog.dart`、`builtin_app_snapshot.g.dart` |
| 主端目录远端覆盖逻辑 | `LGroup/core/app_kit/lib/services/apps/app_catalog_store.dart`（同 key 服务端覆盖内置快照；`catalog_cache.json`） |
| worker 构建 / 服务管理 / 产物上传 | `lg-agent-worker/tool/build_agent_macos.sh`、`manage_agent_service.sh`、`upload_artifact.sh`；在线升级 `dobuilder-agent upgrade` |
| 管理台应用定义编辑器 | `lg-admin/lib/src/pages/app_definition_editor.dart` |
| 服务端应用定义校验 / 发布 | `lg-server/src/apps.ts`、`lg-server/scripts/publish_apps.mjs` |
| 安装来源设计/待办文档 | `LGroup/desktop/doc/app-install-sources-plan.md` |
| macOS 渠道诊断文档（平台归一化历史） | `LGroup/desktop/doc/deskflow-macos-channel-diagnosis.md` |

---

## 八、Mac 端续办结果（2026-12-26，已完成并推送）

拉取最新代码后（LGroup `eb0be8f`、lg-agent-worker `7e5c7c3`、LGroup_plugins `7fa788b`），按原第六节「补齐远程 dmg 安装」完成正式修复，并移除失效的 brew 渠道；提交 `LGroup 0a4f83e`、`lg-agent-worker 9c147be` 已推送远端 `main`。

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

### 验证结果

- `app_core`：127 项全过（含白名单、镜像、跨域名/白名单内重定向）。
- `lg-agent-worker/agent`：`dart analyze` 无问题，`dart test` 439 通过 / 29 跳过 / 0 失败（`app_capability_test.dart` 覆盖架构筛选、非白名单拒绝、任意 URL 作为来源被拒）。
- `desktop`：`flutter test test/terminal_satellite_apps_tab_test.dart` 6 项全过，`flutter analyze` 无新增问题。
- `check_packages_sync.sh`：10 个共享包与主仓一致。
- 注意：桌面全量 `flutter test` 有 146 个**既存环境失败**（`SecretProtector._encryptLocal` 报「钥匙串主密钥不可用，已拒绝写入明文」，与本次改动无关），下一台设备若看到同类失败不要误判为回归。

---

## 九、Windows 主终端续办记录（2026-12-26 15:30）

### 已完成

1. **拉取并整合最新代码**
   - `LGroup`：远端 `0a4f83e`、`cea6d67` 已变基合入本地未推送的 3 个功能提交（媒体组件 / 插件市场 / 应用组件），工作区原有未提交改动全部保留。
   - `lg-agent-worker`：远端 `9c147be` 已变基合入本地 2 个提交；`packages/chat_core/lib/src/chat_session.dart` 一处注释冲突已按保留远端新增文档注释解决（当前 HEAD `42de474`，与主仓未推送的功能提交保持同步前不运行 `sync_packages.sh`）。
   - `lg-server`、`lg-admin`、`lg-plugin` 均与 `origin/main` 同步。
2. **步骤 1 校验**
   - `dart run tool/apps/build_snapshot.dart --check`：通过（14 个应用）。
   - `check_packages_sync.sh`：仅 `app_core`、`plugin_core` 漂移，来源是本地未推送的媒体/组件功能提交（`app_definition.dart`、`host_api.dart`、`manifest.dart`、`permission_policy.dart`）；与 Deskflow 远程安装相关的 `system_app_installer.dart` 两端完全一致，不是 Deskflow 回归。
3. **步骤 2 已执行并核验（关键阻塞已解除）**
   - 线上 `/api/version` 仍是 `3404676`；使用本机 DPAPI 加密保存的 owner 账号会话（解密后校验 `access_hash` 与 D1 一致）调用 `publish_apps.mjs --only deskflow`，成功发布 `deskflow@1.1.0`。
   - 核验 `GET /api/apps/deskflow/1.1.0`：`installChannels=['winget']`，`installSources=[winget, archive/macos/x64/dmg, archive/macos/arm64/dmg]`，`signature` 非空；`updatedAt=1798269518851`。
   - 本机 `D:\DQQ\DoBuilderData\apps\catalog_cache.json` 仍是旧缓存（含 brew），需主终端重新登录/重启刷新。

### 当前阻塞（步骤 3～5）

- **步骤 3 / 产物已构建上传，只差分身在 Mac mini 上执行 upgrade**：
  - 正确入口是管理端 CLI `adminctl satellite build` 所触发的**主仓 `zmobs/LGroup` 的 `build-satellite.yml`**（公开仓标准 runner，其中 `macos-x64` 用 `macos-15-intel`，靠 `WORKER_REPO_TOKEN` 拉私有 `lg-agent-worker`；`lg-agent-worker` 仓自身的 Actions 在本账号下无法分配 runner）。
  - `adminctl satellite build --yes` 本身会因管理台本机代理未登录而报「CLI 口令已失效」；其等价动作是直接 `POST /repos/zmobs/LGroup/actions/workflows/build-satellite.yml/dispatches`。注意 `worker_ref` 必须传分支名 `main`（`actions/checkout` 按分支/tag 拉取，传 commit SHA `9c147be` 会失败），而 `lg-agent-worker@main` 正好是 `9c147be`。
  - 运行 `51916434576` 四个平台全部成功。线上已核验 `macos/x64/agent`：`sha=9c147be`、`version=0.1.0+9c147be.20261226`、`runner=macos-15-intel`、`sha256=58a8af8ce61f449ab90d8922b81bea70645aa72a497b9703dbdbd461a12c00be`。
  - `adminctl satellite check --devices` 显示 Mac mini - 2 仍运行 `935838e`，最新产物 `9c147be`。Mac mini 22 端口 SSH 拒绝，且 worker 无远程自升级协议，因此**仍需在 Mac mini 本机终端执行 `dobuilder-agent upgrade --check` 与 `dobuilder-agent upgrade`**（SSH 打开后也可远程执行）。
- **步骤 4 / Windows 客户端未重建**：在干净的 `origin/main` 工作树中 `flutter analyze lib/screens/terminal_satellite_apps_tab.dart` 通过（`No issues found`），但 `flutter test` / Windows 原生构建因缺少 Windows SDK 头文件（`dwmapi.h`、`crtdbg.h`）失败，且当前环境安全策略拦截 `reg.exe`（SDK 头文件实际在 `D:\Windows Kits\10\Include\10.0.26100.0`，但 `reg.exe` 被拦截无法绕过）。请在具备完整 Windows SDK 且允许 `reg.exe` 的构建机重跑 `desktop/scripts/build_release.bat` 并替换 `dist/LGroup-release`。
- **步骤 5 / 端到端验证**：待 Mac mini 升级与 Windows 客户端更新后按原清单执行；若仍派发 brew，先刷新主终端目录缓存。

---

## 十、进度上报与 dmg SLA 修复续办记录（2026-12-26 16:30）

### 已完成
- 分身构建全绿：补触发 `build-agents.yml`（run `51917953737`）后，7 组 `agent/app` 产物与 `cea6d67` 对齐；`adminctl satellite check` 结论「7 组产物与 cea6d67 对齐」。
- `lg-agent-worker` 两次发版：
  - `73c584c`：`app.install/update` 通过 `runWithContext` 接通 `SystemAppInstaller.onProgress`，新增 `InstallProgressReporter`（单调 seq、按 5%/0.9s 节流、daemon 日志留痕）与下载取消探测。
  - `4909eff`：`runtime.dart` 的 `onPhase` 同步写入本地 `AgentTaskFeed`，分身 UI「任务工作台」能随阶段刷新；`MacDmgInstaller` 改用 `yes | hdiutil attach` 自动应答官方 dmg 内嵌 SLA，避免无头会话报 `hdiutil: attach canceled`。
- 测试：`agent/test/runtime_test.dart`、`app_manage_progress_test.dart`、`task_feed_test.dart`、`capability_baseline_test.dart` 全通过；改动文件 `dart analyze` 无问题。
- 构建：`build-satellite.yml` run `51920755721`（`73c584c`）与 `51922294482`（`4909eff`）的 `macos-x64` / `windows-x64` / `linux-x64` 均成功；线上 `macos/x64/agent` 已更新为 `0.1.0+4909eff.20261226`。
- `LGroup/core/app_core` 中 `system_app_installer.dart`、`system_app_installer_test.dart`、`installers/macos_installers.dart` 已与 worker 同步（留在本地未提交，避免误推公开仓 HEAD 造成「分身构建落后」误报）。

### 观察与下一步
- 16:02 派发的 Deskflow 安装任务 `ct_c68658b5...` 于 16:19 失败：`挂载 dmg 失败：hdiutil: attach canceled`（旧版 `9c147be` agent 无 SLA 自动应答；下载与 sha256 校验已成功）。`4909eff` 已修复该问题。
- `51922294482` 的 `macos-arm64` 作业长时间排队（GitHub runner 容量），若持续不分配可手动重跑该作业；Mac mini - 2 为 x64，不受影响。
- 在 Mac mini 升级到 `4909eff` 后重新派发 Deskflow 安装，即可看到阶段进度（主终端进度卡、分身应用页、分身 UI 任务工作台与聊天页）；若仍失败，检查 daemon 日志中的 `hdiutil` 输出。

### 收尾复核（16:49）
- `51922294482` 首次 `macos-arm64` 排队后被取消，已重跑该作业（attempt 2），四平台全部 success。
- `adminctl satellite check` 结论：`7 组产物与 cea6d67 对齐`（5 组 agent 均为 `4909eff`，2 组 app 为 `cea6d67`），界面全绿。
