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
3. `core/app_core/lib/src/app_definition.dart:553` `supports(platform)` 只比较平台 id 字符串（`windows` / `macos` / `linux`），**不读 arch**。
4. 检测路径本来就是双架构的：`desktop/config/apps/deskflow.json:27` 同时有 Apple Silicon 的 `/opt/homebrew/bin/deskflow-core` 和 Intel 的 `/usr/local/bin/deskflow-core`。

内置定义本身没问题（HEAD 与工作区一致）：`desktop/config/apps/deskflow.json:34-53` 有 `winget→windows`、`brew→macos`，`desktop/assets/apps/snapshot.json` 同步包含，`git show HEAD:desktop/assets/apps/snapshot.json` 可复核。

所以只剩两种运行时数据能让它变空：

| # | 原因 | 判据 |
| --- | --- | --- |
| A | 主终端用的是**旧构建**，打包的 `assets/apps/snapshot.json` 早于 brew 渠道 | 数据目录下没有 `apps/catalog_cache.json`，或主机不在线拉不到远端定义 |
| B | **服务端签名定义覆盖了内置快照**，服务端 DB 里 `deskflow@<version>` 的 `installChannels` 为空 / 只有 windows | `apps/catalog_cache.json` 里 deskflow 的 `installChannels` 为空 |
| C | 设备上报的 `platform` 不是 `macos`（例如空串、`darwin`、`macOS` 大小写不一致） | 缓存里渠道正常，但界面仍提示 |

覆盖机制：`core/app_kit/lib/services/apps/app_catalog_store.dart:272-273` 按 `id@version` 用远端定义**直接覆盖**内置快照；因此服务端只要发布过同名同版本的定义，内置渠道就再也用不上。

## 定位步骤（在 macOS 设备上执行）

数据目录默认 `~/.do_builder`（自定义过则以设置为准）。

```bash
python3 -c "import json,os;p=os.path.expanduser('~/.do_builder/apps/catalog_cache.json');d=json.load(open(p));[print(a['id'],a['version'],a.get('source'),a.get('installChannels')) for a in d['apps'] if a['id']=='deskflow']"
```

对照结果：

- 文件/键不存在 → **A**：升级主终端到含 brew 渠道的构建。
- 输出 `installChannels` 为 `[]` 或只有 `winget/windows` → **B**：走下面「处置 B」。
- 输出含 `brew` 且 `platforms` 含 `macos` → **C**：查这台设备上报的平台，见「处置 C」。

补充证据（可选）：`~/.do_builder/logs/dobuilder.log` 搜 `[AppCatalog]`，看目录加载是否报错被回退。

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

发布后主终端重新拉取目录（重登或重启），缓存 `apps/catalog_cache.json` 会被重写。

服务端校验规则：`lg-server/src/apps.ts:364-406` 只接受 `winget/brew/npm`，`platforms` 只接受 `windows/macos/linux`；`artifacts + installChannels + managedInstall=false` 至少有一个（`apps.ts:443-447`）。

## 处置 C：平台上报异常

确认分身详情里的平台标签是否 `macOS`，并核对 `ChatDeviceStatus.platform` 的原始值。

- 分身侧唯一真源：worker 的 `agent/lib/src/platform/agent_platform.dart`（上报 `linux` / `macos` / `windows`，小写）。
- 主终端侧：`core/chat_core/lib/src/chat_models.dart:1472` 解析 `platform` 时**未做小写归一**（对比同文件 `targetPlatform` 在 1236 行有 `toLowerCase()`）。若服务端/旧分身给出 `macOS`、`darwin` 之类，`supports('macOS')` 就直接落空 → 显示「没有在线渠道」。修复方向是对齐 `ChatCapabilitySpec.platforms` 的写法（`chat_models.dart:753-755` 已统一 `trim().toLowerCase()`）。

## 临时绕过（不依赖上面任何结论）

- `brew install --cask deskflow`，装完落在 `/usr/local/bin/deskflow-core`（Intel）或 `/opt/homebrew/bin/deskflow-core`（ARM），命中检测路径即可在「分身网格」勾「被控」。
- 或用官方 dmg 装好后，在「应用 → 高级设置」把 dmg 归档为本机安装包（`artifacts` 只支持 zip/tar.gz，dmg 只能走本机归档）。
- 注意：`deskflow` 的 Homebrew 包目前是 cask，定义里的 `brew install deskflow` 若失败，可考虑把定义改成 cask 形式或改由归档 dmg 落地。

## 给对方（新对话）的最小上下文

- 现象：macOS Intel 主终端/分身「应用」页，Deskflow 提示「没有在线渠道，需要安装包」。
- 已排除：架构、内置定义（含 brew/macos）、检测路径。
- 待办：跑上面那条 `python3` 命令，按 A/B/C 分支处理；若为 C，修 `chat_models.dart:1472` 的平台归一化并补测试。
