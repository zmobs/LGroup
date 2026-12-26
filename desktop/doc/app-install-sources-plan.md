# 应用安装来源模型（installSources）与迁移

## 为什么改

安装入口原先有两套并存、键还不一样：

- `AppDefinition.installChannels`：`AppPackageRef{channel, packageId, platforms}` ——
  只有平台，**没有架构**，只表达 winget / brew / npm；
- `AppDefinition.artifacts`：`AppArtifact{platform, arch, sha256, format, url…}` ——
  有平台 + 架构，但 `ArtifactFormat` 只有 `zip` / `tar.gz`，**吃不了 dmg / pkg**。

结果是同一件事在 UI 上出现三个入口（渠道按钮、便携下载、本机归档包），
而且「macOS 官方只发 dmg」这类应用哪条路都表达不了——Deskflow 在 Intel Mac 上
显示「没有在线渠道，需要安装包」就是这个结构缺口（详见
[deskflow-macos-channel-diagnosis.md](./deskflow-macos-channel-diagnosis.md)）。

## 新模型

一条安装来源 = **(平台, 架构) × 类型 × 载荷**，能力由类型声明，平台只做过滤。

| kind | 载荷 | 支持的动作 |
| --- | --- | --- |
| `package-manager` | `manager`(winget/brew/npm) + `packageId`（+ 可选 `platforms` / `archs`） | 安装 / 更新 / 卸载 |
| `archive` | `artifact`（`AppArtifact`，自带 platform / arch / sha256 / format / url） | 安装 / 更新；便携包（zip / tar.gz）额外支持卸载 |
| `script` | 代码契约里的 `channelId` | 仅安装（**定义不能声明**，`tryParse` 直接丢弃） |

```jsonc
"installSources": [
  { "kind": "package-manager", "manager": "winget", "packageId": "Deskflow.Deskflow",
    "platforms": ["windows"] },
  { "kind": "package-manager", "manager": "brew", "packageId": "deskflow",
    "platforms": ["macos"] },
  { "kind": "archive", "artifact": {
      "platform": "macos", "arch": "x64", "format": "dmg",
      "sha256": "…", "size": 0, "unpackRoot": "", "executable": "Deskflow.app",
      "source": "external",
      "url": "https://github.com/deskflow/deskflow/releases/download/v1.27.0/deskflow-1.27.0-macos-x86_64.dmg"
  } },
  { "kind": "archive", "artifact": { "platform": "macos", "arch": "arm64", "format": "dmg", "…": "…" } }
]
```

读取口径只有两个（`core/app_core/lib/src/app_definition.dart`）：

- `AppDefinition.resolvedInstallSources`：显式 `installSources` 优先，否则按声明顺序
  把旧 `installChannels`（包管理器）与 `artifacts`（便携产物）投影过来；
- `AppDefinition.installSourcesFor(platform, arch:)` / `hasInstallSourceFor(...)`：
  当前平台可用的来源，**保持声明顺序，靠前的就是默认入口**。

`AppInstallSource.actions` 是「能装 / 能升 / 能卸」的唯一声明；界面渲染按钮、
远程派发校验都读它，不要再按渠道名写 `if (channel == 'brew')`。

## 迁移规则

1. 旧定义不动：缺少 `installSources` 时按旧字段推导，行为与之前逐字一致
   （`installChannels` → package-manager，`artifacts` → archive）。
2. 新定义只写 `installSources`；`toJson` 仅在显式声明时输出该键，旧定义序列化
   结果不变。
3. `ArtifactFormat` 新增 `dmg` / `pkg`；`AppArtifact.isPortable` 区分
   「解包即用」（zip / tar.gz）与「系统安装包」（dmg / pkg）。
4. `AppDefinition.artifactFor` 现在**只返回便携产物**：dmg / pkg 不再让应用被
   误判为「可便携安装」，便携安装器对它们明确报错
   （`portable_app_installer.dart` 的 `_extract`）。
5. `kPackageManagers` 是渠道白名单的唯一常量，`AppPackageRef.tryParse` 与
   `AppPackageCommands.channels` 都引用它。

## 已实现（本次）

- `core/app_core/lib/src/app_definition.dart`：`AppInstallSourceKind` /
  `AppInstallAction` / `AppInstallSource` / `kPackageManagers`、`ArtifactFormat`
  增加 dmg / pkg、`installSources` 字段与三个读取 getter、`artifactFor` 只认便携产物；
- `core/app_core/lib/src/app_catalog_view.dart`：`managedAppView` 改为遍历
  `resolvedInstallSources` 的包管理器来源，契约脚本渠道的合并判重同源；
- `core/app_core/lib/src/portable_app_installer.dart`：dmg / pkg 明确拒绝；
- `lg-server/src/apps.ts`：`FORMATS` 放行 `dmg` / `pkg`，产物归一化抽成
  `normalizeArtifact` 供 `artifacts` 与 `installSources[].artifact` 共用；
  新增 `installSources` 校验（`kind` 只收 package-manager / archive，
  `script` 一律拒绝；`manager` 走 winget/brew/npm 白名单；`platforms` 不收
  `universal`，`archs` 不收 `any`；托管产物只允许 zip / tar.gz）；
  「至少一个来源」的校验把 `installSources` 也算进来；
- `lg-admin/lib/src/pages/app_definition_editor.dart`：新增「下载来源」编辑器
  （平台 / 架构 / 格式 zip·tar.gz·dmg·pkg / https URL / sha256 / size /
  unpackRoot / executable / 按钮文案）。保存规则：
  - 渠道仍写 `installChannels`（旧读法），同时在有产物时写
    `installSources`（包管理器 + 产物，两者同源，避免客户端偏读新字段后渠道丢失）；
  - 旧的 `artifacts` 原样透传，不会被改写成 external URL（托管产物没有外部 URL）；
  - 校验 https、64 位 sha256、非负 size、相对路径、target 不重复（含已有产物占用的
    target）；
  - 没有产物时删掉 `installSources`，纯渠道定义仍走旧字段；
- `desktop/lib/screens/terminal_satellite_apps_tab.dart`：分身「应用」页不再直接读
  `installChannels`，改用 `definition.installSourcesFor(platform)` 里的包管理器来源；
  只有下载产物、没有包管理器来源时提示改为「需在本机安装（暂无远程在线渠道）」
  「本机安装的应用，无法远程更新或卸载」，不再误报「没有在线渠道，需要安装包」。
- 应用详情页 / 高级设置读取的是 `ManagedApp.installChannels`，而
  `managedAppView` 已改为从 `resolvedInstallSources` 投影，因此这两处无需改动即
  自动兼容新旧两种定义（`desktop/.../app_detail_dialog.dart`、
  `core/app_kit/.../app_advanced_settings_panel.dart`）。
- **本机下载安装**：新增 `core/app_core/lib/src/system_app_installer.dart`
  （`SystemAppInstaller`）——按定义里的 `archive` 来源下载（镜像依次回退、30s 超时）
  → 复核 sha256 → 写入临时文件（扩展名取自 `format`）→ `InstallerRegistry`
  里对应平台的 handler 执行；只接受非便携产物（dmg / pkg），URL 与参数都来自定义，
  没有「跳过校验」开关。应用详情页在包管理器渠道之后追加「下载安装」按钮，确认弹窗
  展示完整 URL 与 sha256，成功后重新检测状态。
- 测试：`core/app_core/test/system_app_installer_test.dart`（下载→校验→交给 handler、
  sha256 不符拒绝且不调用安装器、便携产物与缺失 handler 拒绝、来源按平台/架构过滤）。
- **定义落地**：`desktop/config/apps/deskflow.json` 升到 `1.1.0`，同时声明两条 mac
  dmg 来源（Intel / Apple 芯片），Windows 保持 winget、mac 保留 brew。
  - `macos/x64`：`deskflow-1.27.0-macos-x86_64.dmg`，27,967,013 字节，
    sha256 `8aca3c77a1b16b9a3d6b8a380e5e38a0e6abf6d241bb32dcf3cf8b67abbff5d8`；
  - `macos/arm64`：`deskflow-1.27.0-macos-arm64.dmg`，29,145,871 字节，
    sha256 `dd21e79e566314394214906d3338c505d337af536fc580c022ee3fadffad0c97`；
  - 两个值都来自该 Release 的官方 `sums.txt`，并在本地下载后复算 `SHA256` 一致
    （数学上只能代表「文件与官方登记一致」，不含公证校验）。
  - 快照已按 `config/apps` 重新生成（`dart run tool/apps/build_snapshot.dart`），
    `core/app_core/test/app_install_sources_test.dart` 增加了「快照里 Deskflow 在 mac
    上同时有 brew + 两条 dmg，且 dmg 不进便携路径、能被下载安装列出」的回归断言。
  - 云端生效还需要发布：`APPS_SERVER_URL=… ADMIN_TOKEN=… node scripts/publish_apps.mjs --only deskflow`。
- 测试：`core/app_core/test/app_install_sources_test.dart` 与
  `lg-server/test/apps.test.ts`（dmg 产物、script 拒绝、托管 dmg 拒绝、
  来源单独存在即可满足校验）。

验收：

```bash
cd core/app_core && dart format --output=none --set-exit-if-changed . \
  && dart analyze && dart test test/app_install_sources_test.dart
cd lg-server && npm run typecheck && node --import ./test/ts_register.mjs --test test/apps.test.ts
```

（全量 `dart test` 里 `app_runtime_contract_test.dart` 的 `server_manager` 缺定义
是本次改动之前就存在的存量失败，与 installSources 无关。）

## 远程派发（已完成，2026-12-26）

- `lg-agent-worker/agent/lib/src/app_manage_capability.dart` 改读
  `resolvedInstallSources`：`app.install` / `app.update` 支持包管理器与
  `kind=archive` 系统安装包（dmg / pkg）；`app.uninstall` 仍只走包管理器。
- archive 路径复用 `SystemAppInstaller(allowedHosts: kRemoteInstallAllowedHosts)`：
  主源 / 镜像 / 重定向都是 https + 固定域名白名单，强制 sha256 复核，
  由 `InstallerRegistry` 固定 handler 执行；架构按 `uname -m` /
  `PROCESSOR_ARCHITECTURE` 精确匹配。
- 任务参数 `channel` 只传来源标识（包管理器名或 `archive|平台|架构|格式`），
  不含 URL，且必须与内置定义严格相等，保持「模型不能传 URL / 命令」红线。
- `desktop/lib/screens/terminal_satellite_apps_tab.dart` 按设备上报的
  `capabilitySpecs` 过滤来源，展示可远程安装的 dmg 并派发来源标识。
- worker 快照 `builtin_app_snapshot.g.dart` 已同步；Deskflow 移除失效的 brew
  渠道（Homebrew 官方 formula/cask 均 404），macOS 仅保留 Intel / Apple 芯片 dmg。
- 详见 [HANDOFF-2026-12-26-deskflow.md](./HANDOFF-2026-12-26-deskflow.md) 第八节。

## 待做（按优先级）

1. **渠道可用性巡检**：管理台与服务端目前只做结构校验，不探测 brew formula/cask、
   winget / npm 包或 archive URL / size / sha256 是否真实可用；建议增加定期探测、
   渠道状态（可用 / 失效 / 未验证）与运营提示。
2. **派发反馈**：客户端在 `dispatchBotTask` 写入 WebSocket 后就提示成功，
   建议改为等待 `bot_task_accepted` 后再提示，避免「假成功」。
