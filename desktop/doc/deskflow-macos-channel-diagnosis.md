# Deskflow 在 macOS 显示「没有在线渠道，需要安装包」定位与处置

## 现象

分身弹窗「应用」页里 Deskflow 一行显示：

- 未安装：`没有在线渠道，需要安装包`
- 已安装：`没有在线渠道，无法远程更新或卸载`

设备是 **macOS（Intel / x86_64）**。已确认 Deskflow 官方有 `deskflow-<ver>-macos-x86_64.dmg`，怀疑「是不是不支持 Intel」。

## 结论（先看这条）

**与 CPU 架构无关。** 这句提示只有一种触发条件：当前生效的应用定义里，**该平台可用渠道为空**。

判定链路（唯一真源）：

1. `desktop/lib/screens/terminal_satellite_apps_tab.dart:255` —— `(true, false, true) => '没有在线渠道，需要安装包'`，第三个分量就是 `channels.isEmpty`。
2. `desktop/lib/screens/terminal_satellite_apps_tab.dart:231` `_AppRow._channels`：只保留同时满足 `ref.supports(platform)` 且 `channel ∈ {winget,brew,npm}` 的渠道。
3. `core/app_core/lib/src/app_definition.dart:564` `AppPackageRef.supports(platform)` 只比较平台 id 字符串（`windows` / `macos` / `linux`），**不读 arch**。
4. 检测路径本来就是双架构的：`desktop/config/apps/deskflow.json:27` 同时有 Apple Silicon 的 `/opt/homebrew/bin/deskflow-core` 和 Intel 的 `/usr/local/bin/deskflow-core`。

内置定义本身没问题（HEAD 与工作区一致）：`desktop/config/apps/deskflow.json:34-53` 有 `winget→windows`、`brew→macos`，`desktop/assets/apps/snapshot.json` 同步包含，`git show HEAD:desktop/assets/apps/snapshot.json` 可复核。

所以只剩下面三种情况能让渠道变空：

| # | 原因 | 判据 |
| --- | --- | --- |
| A | 主终端用的是**旧构建**，打包的 `assets/apps/snapshot.json` 早于 brew 渠道 | `.app` 包内 `.../flutter_assets/assets/apps/snapshot.json` 中 deskflow 的 `installChannels` 不含 `brew/macos` |
| B | **服务端签名定义覆盖了内置快照**，服务端 DB 里 `deskflow@<version>` 的 `installChannels` 为空 / 只有 windows | `apps/catalog_cache.json` 里 deskflow 的 `installChannels` 为空 / 只有 winget |
| C | 设备上报的 `platform` 不是 `macos`（例如空串、`darwin`、`macOS` 大小写不一致） | 缓存里渠道正常或压根没有缓存（未拉过远端定义），快照含 brew，但界面仍提示 |

覆盖机制：`core/app_kit/lib/services/apps/app_catalog_store.dart:272-273` 按 `id@version` 用远端定义**直接覆盖**内置快照；因此服务端只要发布过同名同版本的定义，内置渠道就再也用不上。

## 定位步骤（在 macOS 设备上执行）

**注意数据目录**：macOS 默认在 `~/Library/Application Support/DoBuilder/data`（见 `core/app_kit/lib/data/app_config.dart:92-112`），
不是 `~/.do_builder`——后者只是非 macOS 且无 `APPDATA` 时的回退目录。若设置里自定义过数据目录，以 `~/Library/Application Support/DoBuilder/config.json` 的 `dataDirectory` 为准。
所以 `apps/catalog_cache.json` 的完整默认路径是 `~/Library/Application Support/DoBuilder/data/apps/catalog_cache.json`，日志是同目录 `logs/dobuilder.log`。
（用错 `~/.do_builder` 会永远得到「文件不存在」，把 B 误判成 A。）

自动按真实数据目录检查：

```bash
python3 -c "
import json,os
root=os.path.expanduser('~/Library/Application Support/DoBuilder')
cfg=json.load(open(os.path.join(root,'config.json'))) if os.path.exists(os.path.join(root,'config.json')) else {}
data=os.path.expanduser(cfg.get('dataDirectory') or os.path.join(root,'data'))
p=os.path.join(data,'apps','catalog_cache.json')
print('dataDirectory:',data,'cache:',p,'exists:',os.path.exists(p))
if os.path.exists(p):
    d=json.load(open(p))
    [print(a['id'],a['version'],a.get('source'),a.get('installChannels')) for a in d.get('apps',[]) if a.get('id')=='deskflow']
"
```

对照结果：

- 文件/键不存在 → **A 或 B 均未发生**，转 **C**：查这台设备上报的平台，见「处置 C」；同时确认主终端构建快照含 brew 渠道。
- 输出 `installChannels` 为 `[]` 或只有 `winget/windows` → **B**：走下面「处置 B」。
- 输出含 `brew` 且 `platforms` 含 `macos` → **C**：查这台设备上报的平台，见「处置 C」。

补充证据（可选）：`<dataDirectory>/logs/dobuilder.log` 搜 `[AppCatalog]`，看目录加载是否报错被回退。

## 处置 A：旧构建

用当前 `main` 重新构建 / 升级主终端即可；渠道来自打包快照，不需要服务端配合。

## 处置 B：服务端定义覆盖

两条路，二选一。

1. 重新发布（推荐）：在 lg-admin「应用编辑 → 安装渠道」给 deskflow 加一条 `brew` / 包 id `deskflow` / 勾选 `macos`，保存发布；或
   ```bash
   APPS_SERVER_URL=https://<server> ADMIN_TOKEN=<token> node scripts/publish_apps.mjs --only deskflow
   ```
   （`scripts/publish_apps.mjs` 默认读 `../LGroup/desktop/config/apps`，改完定义再发布。）
2. 服务端删掉 deskflow 的该版本，让它回落到内置快照。

发布后主终端重新拉取目录（重登或重启），缓存 `<dataDirectory>/apps/catalog_cache.json` 会被重写。

服务端校验规则：`lg-server/src/apps.ts:364-406` 只接受 `winget/brew/npm`，`platforms` 只接受 `windows/macos/linux`；`artifacts + installChannels + managedInstall=false` 至少有一个（`apps.ts:443-447`）。

## 处置 C：平台上报异常

确认分身详情里的平台标签是否 `macOS`，并核对 `ChatDeviceStatus.platform` 的原始值。

- 分身侧唯一真源：worker 的 `agent/lib/src/platform/agent_platform.dart`（上报 `linux` / `macos` / `windows`，小写）。
- 主终端侧：`core/chat_core/lib/src/chat_models.dart` 解析 `platform` 时原先**未做小写归一**（对比同文件 `targetPlatform` 有 `toLowerCase()`）。若服务端/旧分身给出 `macOS`、`darwin` 之类，`supports('macOS')` 就直接落空 → 显示「没有在线渠道」。
- **已修复（本次）**：`chat_models.dart:544` 新增 `normalizeChatPlatform`（`trim().toLowerCase()` + `darwin/mac → macos`、`win/win32 → windows`），在 `ChatDeviceStatus.tryParse`（1481 行）、`ChatSlotInfo.tryParse`、`ChatCapabilitySpec`、`RemoteBotParseRequest` 统一调用；`core/app_core/lib/src/app_definition.dart:534` 同步新增 `normalizeAppPlatform`，用于 `AppPackageRef.supports` / `tryParse` 与 `AppPackageCommands`。两端共享包已同步到 `lg-agent-worker/packages`，并补了 chat_core / app_core / desktop 回归测试。

## 临时绕过（不依赖上面任何结论）

- 官方 Homebrew tap 提供的是 cask，需先 `brew tap deskflow/tap && brew trust deskflow/tap`，再 `brew install --cask deskflow`；装完落在 `/usr/local/bin/deskflow-core`（Intel）或 `/opt/homebrew/bin/deskflow-core`（ARM），命中检测路径即可在「分身网格」勾「被控」。
- 或用官方 dmg 装好后，在「应用 → 高级设置」把 dmg 归档为本机安装包（`artifacts` 只支持 zip/tar.gz，dmg 只能走本机归档）。
- 注意：定义里的 `brew install deskflow` 依赖 tap 已添加；若未 tap，自动安装会报 No available formula or cask，可先手动执行上面的 tap 命令，或改由归档 dmg 落地。

## 本机复核结果（2026-12-25，macOS Intel / x86_64）

- 默认数据目录 `~/Library/Application Support/DoBuilder/data` 下**没有** `apps/catalog_cache.json` ⇒ 排除 B（服务端定义覆盖）。
- `/Applications/LGroup Agent.app`（1.2.0）打包的 `assets/apps/snapshot.json` 中 deskflow 含 `brew → macos` ⇒ 排除 A（旧构建）。
- 因此落在 C：平台上报/传递链上大小写或别名未归一，会让 `AppPackageRef.supports` 直接落空。已按上文「处置 C」落地修复并补测试（见上文「已修复」），共享包同步通过。

## 给对方（新对话）的最小上下文

- 现象：macOS Intel 主终端/分身「应用」页，Deskflow 提示「没有在线渠道，需要安装包」。
- 已排除：架构、内置定义（含 brew/macos）、检测路径、服务端覆盖（无 `catalog_cache.json`）、旧构建（已装应用快照含 brew）。
- 已完成：修正 macOS 默认数据目录与诊断命令；修复 `chat_models.dart` / `app_definition.dart` 的平台归一化并补 chat_core、app_core、desktop 回归测试；同步共享包到 worker。
