# 分身运行时引擎（Satellite Runtime Engine）实施计划

> 状态：**计划中**（2026-12-11 修订：确认分身包含 Linux 服务器，改为 core-first；P0/P1/P2 已实施，P4 快照/回滚已实施，Linux 实编验收已通过）
> 产物形态：**一个产品 = `agent/` 纯 Dart 核心/daemon；Flutter 只做可选 UI。**
> 目标：用 QuickJS 在分身运行时内核里执行主终端 LLM 编写的脚本，替代「每台分身勾选能力」；开放 `fs` / `exec` / 工程 API（含推送）；Linux 服务器与 macOS 桌面共用同一套核心。
> 关联：[headless-agent-architecture.md](./headless-agent-architecture.md)、[automation-task-api.md](./automation-task-api.md)、[dual-artifact-design.md](./dual-artifact-design.md)、[engineering-module.md](./engineering-module.md)
> 边界：本文覆盖纯 Dart 核心、`agent/` CLI/daemon、服务端协议与后续 UI 收敛；不改主终端数据层。
> 交接：当前进度、已验证结果与未完成项见 [satellite-runtime-engine-handoff.md](./satellite-runtime-engine-handoff.md)。

## 0. 结论

1. **一个执行核心**：`agent/`（包名 `dobuilder_agent`）是唯一分身内核，纯 Dart、不含 Flutter，产出 `dobuilder-agent` 可执行文件。协议、凭据、连接、任务、QuickJS 运行时、工程 API 全在这里。
2. **UI 可选**：Flutter 分身不再承担执行职责，退化为控制台/聊天 UI；daemon 装不装 UI 都能接任务。`main_agent.dart` 最终只做 UI 宿主。
3. **Linux 一等公民**：首发 Linux（systemd）+ macOS（launchd）；Windows 后续（控制面需换 TCP/命名管道）。
4. **能力勾选删除**：只保留 `runtime.run` / `runtime.check` 两个远程动作；`fs` / `exec` / `project` / `git` 是脚本内的宿主 API，不再拆 capability id。
5. **审批服务端化**：`confirm / auto / trust` 仍在名额上；确认卡由服务端广播、主终端/任意终端点击，**daemon 不实现本地弹窗**，适合无人值守。
6. **QuickJS 纯 Dart 嵌入**：vendor `flutter_qjs_next` 的 MIT 许可 FFI 层（它底层是 `dart:ffi`，不是平台通道），去掉 Flutter 依赖，随 daemon 发布原生库。

> 与 [automation-task-api.md](./automation-task-api.md) 的区别：自动化任务是「保存后到点执行」，信任模型是任务级白名单；runtime 是「主终端 LLM 现场编写、可审批执行」，所以有读/写模式、风险分级与运行记录。两者只共用 QuickJS 宿主桥的写法，不共用权限模型。

> 关于「一个产物」：执行侧只有一个产物 `dobuilder-agent`；Flutter UI 是同一代码库产出的可选宿主，**不是第二个 agent**，不持有执行逻辑、不单独连 `role=agent`。可以理解为「一个产品、一个核心、一个终端身份，UI 装不装都行」。

## 1. 范围

### 1.1 要做

- 删除名额能力勾选与服务端 `granted` 过滤。
- 在 `agent/` 内新增 `RuntimeEngine`：QuickJS FFI、宿主 API、路径 jail、命令白名单、限额、审计、取消。
- 新增纯 Dart 工程运行时：工程清单、`capabilities.json`、Git 只读 + push、声明能力的构建/运行/发布。
- `agent/` CLI 的 `serve` 注册 `runtime.run` / `runtime.check`，Linux/macOS 同一实现。
- 服务端：脚本独立传输、TTL 调整、审批前移、进度/取消。
- 控制面 socket 扩展状态/任务/事件，为 UI 收敛做准备（P3）。
- 构建与安装：Linux `.so` + systemd；macOS launchd 复用同一 daemon。

### 1.2 不做（本期）

- 不做常驻 REPL / 交互式会话；一次任务一份脚本。
- 不做任意 npm 包加载、模块系统、`require`。
- 不做容器级/内核级隔离；子进程只做命令白名单 + 环境清理 + 超时杀进程树。
- 不把主终端数据能力（日记、保险箱、曲库）搬进脚本；`app.data.*` 中继留到 P4。
- 不做主/分身角色互换、数据同步。
- 不在本期完成 Flutter UI 的完全控制面化（P3，可后置）。

### 1.3 已定决策

| # | 决策 | 结论 |
|---|---|---|
| 1 | 产物形态 | 一个 core/daemon + 可选 UI |
| 2 | 首发平台 | Linux 服务器 + macOS；Windows 后续 |
| 3 | QuickJS 嵌入 | 纯 Dart FFI（vendor MIT 包），不依赖 Flutter 插件 |
| 4 | 审批位置 | 服务端/主终端；daemon 无本地确认 |
| 5 | 能力管理 | 删除勾选，保留 `approvalMode` |
| 6 | 脚本传输 | `bot_task` 独立 `script` 字段，上限 64 KB |

## 2. 现状与差距

| 现状 | 位置 | 目标 |
|---|---|---|
| 两套分身实现 | `lib/services/agent/agent_runtime.dart`（Flutter）与 `agent/`（纯 Dart） | 收敛到 `agent/`，Flutter 只做 UI |
| Flutter 优先的 QuickJS | `flutter_qjs_next`（依赖 Flutter SDK） | 纯 Dart FFI 绑定，daemon 可用 |
| 名额能力勾选（9 项） | `lib/services/chat/satellite_capability_catalog.dart`、`lib/widgets/terminal_slots_card.dart` | 删除 |
| 服务端 `granted` 过滤 | `server/src/room.ts` `slotCapabilitiesFor` 及 4 处调用 | 删除 |
| 分身白名单裁剪 | `lib/core/app_artifact.dart`、`AgentRuntime` | 不再按名额裁剪 |
| 远程写任务 TTL 5 分钟 | `server/src/room.ts` `BOT_TASK_WRITE_TTL_MS` | runtime 任务 60 分钟 |
| 任务参数上限 4 KB | `server/src/room.ts` `MAX_BOT_TASK_ARGS_LENGTH` | 脚本走独立字段，64 KB |
| 取消只标记排队 | `RemoteBotAgent._handleRemoteCancel` | daemon 侧 `CancelToken`，杀进程树 |
| 纯 Dart 核心已有协议/连接/任务 | `agent/lib/src/{protocol,ws_client,runtime,capabilities}.dart` | 扩展 runtime + project |
| 工程/Git 纯 Dart 代码在 `lib/` | `project_repository`、`git_status_service` 等 | 迁入 `agent/`，主仓库改为依赖 |
| 工程能力编排依赖 Flutter | `project_capability_service.dart`（`ChangeNotifier`） | core 用瘦 `ProjectRunner`；UI 侧保留 |
| 无运行记录/回放 | — | `runs/<id>/` RunStore |

## 3. 目标架构

```
主终端 LLM（唯一大模型）
  │  runtime.check → runtime.run
  ▼
Worker
  ├─ server_owner 校验
  ├─ bot_tasks.script_text（64 KB）
  ├─ 审批卡：脚本预览 + 风险清单
  └─ TTL / 取消 / 进度
  ▼
dobuilder-agent（纯 Dart daemon，Linux systemd / macOS launchd）
  ├─ AgentWsClient（role=agent，心跳/重连）
  ├─ HeadlessRuntime + AgentCapabilities
  ├─ RuntimeClient（spawn sidecar，JSON 一行请求/结果）
  ├─ ProjectRegistry（project add/list/remove）
  └─ ControlServer（unix socket：status / tasks / logs / shutdown）
        │
        ▼ 子进程
dobuilder-runtime（sidecar，按需启动，崩溃/超时只影响自己）
  ├─ RuntimeEngine（QuickJS FFI）
  ├─ RuntimePolicy（路径 jail / 限额）
  ├─ HostApi（fs 读 / project 查询 / git 只读 / log / sleep）
  └─ RunStore（runtime/runs/<id>/）
        ▲
        │ 控制面（P3）
  DoBuilder Agent UI（Flutter，可选；role=chat + 控制台）
```

> 为什么用 sidecar：主 daemon 一旦 import QuickJS FFI，`pair` / `status` 也会在启动时加载原生库；
> 拆成子进程后，主进程完全不依赖 `.so`，脚本崩溃也不会带走心跳与连接。

### 3.1 组件职责

| 组件 | 职责 |
|---|---|
| `AgentWsClient` | `role=agent` 常驻连接、心跳、重连、任务/取消/结果帧 |
| `HeadlessRuntime` | 任务校验、能力白名单、终态回报 |
| `AgentCapabilities` | 注册 `runtime.run` / `runtime.check` 与只读能力 |
| `RuntimeClient` | 定位 `dobuilder-runtime`、发一行 JSON、超时杀子进程 |
| `RuntimeEngine` | sidecar 内建 QuickJS、注入 prelude、执行、序列化结果 |
| `RuntimePolicy` | 允许根、限额、读模式校验 |
| `RuntimeHost` | op 分发（P1 只读：fs / project / git） |
| `ProjectRegistry` | 本机可管理工程清单；`project add/list/remove` |
| `RunStore` | 脚本、结果落 `runtime/runs/<id>/` |
| `ControlServer` | 本机控制面，UI/CLI 读取状态与任务 |

## 4. 产物、部署与运行

### 4.1 Linux（首发）

```
/usr/local/bin/dobuilder-agent
/usr/local/lib/dobuilder/libdobuilder_qjs.so
/etc/systemd/system/dobuilder-agent.service
```

- `tool/build_agent_linux.sh` 增加：构建 QuickJS 原生库、`dart compile exe`、把 `.so` 放到 `dist/linux/lib/`。
- `agent/deploy/install.sh` 安装二进制 + `.so`，systemd unit 设置 `LD_LIBRARY_PATH=/usr/local/lib/dobuilder` 或二进制 rpath `$ORIGIN/../lib`。
- 数据目录沿用 `agent` 现有配置目录；日志走 stderr → journald。
- **运行用户必须能读写目标工程**：当前 `install.sh` 建的是 `dobuilder-agent` 系统用户（nologin，home 在配置目录）。runtime 要管理 `~/code/foo` 这类工程时，该用户通常没有权限。P2 给 `install.sh` 增加 `--user <login-user>`，把 systemd 单元的 `User=` 指向工程属主；或者用 ACL/用户组授权。**不要用 root 跑 daemon。**
- 工作区默认放在该运行用户的 `~/.local/share/dobuilder-agent/runtime/workspaces`，避免和工程目录混在一起。
- Linux 服务器通常没有桌面会话：`app.notify` 降级为 journal 日志；Git 凭据（SSH key / credential helper）必须为该运行用户预置，否则 push 会失败而不是挂起。
- 服务器没有工程页，需要 CLI 注册工程：`dobuilder-agent project add /srv/app/foo`（P1 新增），`project list/remove` 同步提供；安装完成提示里给出示例。
- 单实例：现有端口 47832 / 锁机制不变。

### 4.2 macOS

- launchd worker 用同一个 `dobuilder-agent` 二进制；凭据复用 Flutter 分身已配对的那份。
- Flutter `DoBuilder Agent.app` 变为可选 UI；两者不要同时开 `role=agent`（沿用 `manage_agent_service.sh` 的切换约定）。
- QuickJS 原生库放 app bundle 或 `/usr/local/lib/dobuilder`；`DynamicLibrary.open` 按顺序查找。

### 4.3 Windows（后续）

- `dart compile exe` 可产出 exe；控制面 socket 目前只支持 Unix domain socket，需要补 TCP 回环或命名管道。
- QuickJS 原生库 `dobuilder_qjs.dll` 随安装包分发。

### 4.4 「UI 可选」的两种终态

| 模式 | 形态 | 说明 |
|---|---|---|
| A（推荐终态） | daemon 常驻 + UI 控制台 | UI 通过控制面读状态/任务/日志，聊天走 `role=chat`；不重复执行 |
| B（过渡） | UI 内嵌 core | 桌面机器不装 daemon 时，UI 进程内跑 core；装了 daemon 则自动切控制台 |

P1/P2 只交付 daemon；P3 再做 UI 收敛。过渡期允许 macOS Flutter 分身继续跑旧执行路径，但**同一台机器只能有一个 `role=agent` 连接**。

## 5. 对外契约

### 5.1 远程能力

| id | 类型 | 参数 | 返回 |
|---|---|---|---|
| `runtime.run` | 写 | `script`（逻辑参数；传输时放独立字段）、`mode`（`read`/`write`）、`cwd?`、`timeoutMs?` | `RuntimeResult`（§5.4） |
| `runtime.check` | 只读 | `script`、`mode?` | `{ok, syntaxError?, ops[], risks[]}` |

- 取消不新增能力：沿用 `ChatService.cancelBotTask` → `bot_task_cancel` → daemon `CancelToken`。
- `mode=read` 时策略引擎拒绝写类 op，错误码 `policy_denied`。
- `runtime.check` 只编译 + 静态扫描，不执行。

### 5.2 宿主 API v1

所有调用异步，返回 `{ok, data}` / `{ok:false, error}`。

| API | 风险 | 说明 |
|---|---|---|
| `app.fs.read(path, {maxBytes})` | 读 | UTF-8 文本，默认上限 1 MB |
| `app.fs.list(path, {depth})` | 读 | 目录项，`depth` 1–3 |
| `app.fs.stat(path)` | 读 | 类型、大小、mtime |
| `app.fs.glob(pattern)` | 读 | 相对允许根，最多 500 条 |
| `app.fs.write(path, text)` | 写 | 自动建父目录；记录改动（P3 加快照） |
| `app.fs.append(path, text)` | 写 | 同上 |
| `app.fs.mkdir(path)` | 写 | — |
| `app.fs.move(from, to)` | 写 | 同根内 |
| `app.fs.copy(from, to)` | 写 | 同根内 |
| `app.fs.remove(path, {recursive})` | 危险 | 默认非递归；递归需确认 |
| `app.exec.run(command, args, {cwd, timeoutMs, env})` | 危险 | 不走 shell；命令必须在白名单 |
| `app.exec.script(interpreter, source, {cwd, timeoutMs})` | 危险 | 源码落 run 目录再执行；解释器白名单 |
| `app.project.list()` | 读 | 已注册工程 |
| `app.project.get(ref)` | 读 | 按 id / 名称 / 别名 / 路径查 |
| `app.project.open(path)` | 写 | 注册到本机工程清单；路径必须在允许根 |
| `app.project.capabilities(ref)` | 读 | 读 `.dobuilder/capabilities.json` |
| `app.project.capability.run(ref, id, {force})` | 写 | 按 manifest 执行构建/运行/发布 |
| `app.project.git.status(ref)` | 读 | 分支、ahead/behind、改动 |
| `app.project.git.log(ref, {limit})` | 读 | 提交历史 |
| `app.project.git.diff(ref, {commit})` | 读 | 工作区或指定提交 diff |
| `app.project.git.fetch(ref)` | 写 | 只更新远端跟踪 |
| `app.project.git.push(ref)` | 危险 | 禁止 force；不自动提交 |
| `app.project.run.logs(runId)` | 读 | 构建/运行日志 |
| `app.project.run.stop(runId)` | 写 | 停止常驻能力 |
| `app.notify(title, body)` | 写 | 系统通知（Linux `notify-send` / macOS `osascript`） |
| `app.log(level, message)` | 无 | 转进度帧 |
| `app.sleep(ms)` | 无 | 上限 10 秒，计入超时 |

`app.data.*`（日记/保险箱/曲库中继）不在 v1，P4 再评估。

### 5.3 脚本示例

```js
const p = await app.project.get('dobuilder');
const caps = await app.project.capabilities(p.id);
if (!caps.items.some((c) => c.id === 'build.release')) {
  throw new Error('工程没有声明 build.release，请先在 .dobuilder/capabilities.json 里加');
}
const st = await app.project.git.status(p.id);
if (!st.clean) return { skipped: true, dirty: st.files };

const build = await app.project.capability.run(p.id, 'build.release', { force: true });
if (!build.ok) throw new Error(build.stderr || '构建失败');

const push = await app.project.git.push(p.id);
return { runId: build.runId, pushed: push.ok, message: push.message };
```

### 5.4 结果格式

```json
{
  "ok": true,
  "runId": "run_01J...",
  "result": { "pushed": true },
  "stdout": "…",
  "stderr": "",
  "changedFiles": ["scripts/release.sh"],
  "artifacts": ["build/linux/DoBuilder"],
  "hostCalls": 23,
  "durationMs": 18432
}
```

错误统一为 `{ok:false, code, message, detail?}`，`code`：`syntax` / `policy_denied` / `not_found` / `exec_failed` / `timeout` / `canceled` / `internal`。

### 5.5 RunStore 布局

```
<agent 数据目录>/runtime/runs/<runId>/
  script.js
  meta.json        任务、触发者、mode、cwd、policy 摘要、限额、scriptSha256
  stdout.log
  stderr.log
  result.json
  changes.json     {written:[], removed:[], moved:[]}
  backup/          写前快照（P3）
```

保留策略：最多 50 个 run 或 200 MB，按时间淘汰。

### 5.6 策略文件

`<agent 数据目录>/runtime_policy.json`（本机文件，主终端只读展示，不远程改）：

```json
{
  "version": 1,
  "mode": "operator",
  "roots": {
    "projects": "registered",
    "workspaces": "runtime/workspaces",
    "readAnywhere": false
  },
  "exec": {
    "commands": ["git", "node", "npm", "pnpm", "flutter", "dart", "python3"],
    "interpreters": ["bash", "node", "python3"],
    "allowShell": false,
    "allowDangerWithoutConfirm": false
  },
  "limits": {
    "scriptBytes": 65536,
    "wallMs": 1800000,
    "memoryMb": 64,
    "outputBytes": 65536,
    "hostCalls": 500,
    "writes": 200
  },
  "network": "inherit"
}
```

### 5.7 审批位置

- 名额 `approvalMode` 决定是否出确认卡；卡片由服务端广播，任意终端可点。
- `runtime.run` 标记为写操作：`confirm` 每次出卡；`auto` 由主终端 LLM 预检，`danger` 仍出卡；`trust` 直接派发但写审计。
- **daemon 不弹本地窗、不等待本地确认**；服务端只在审批通过后才把任务投给 daemon。
- 结构化直派（`bot_task_dispatch`）也要过同一审批；当前该路径固定 `approval: 'user'`，P2 改为按 `approvalMode` 处理。

### 5.8 协议改动

| 项 | 改动 |
|---|---|
| `bot_task` / `AgentTask` | 新增 `script`（string，上限 64 KB）与 `approval` 字段；`HeadlessRuntime` 在执行 `runtime.run` 时把 `task.script` 并入能力入参（capability 签名保持 `Map`） |
| `bot_tasks` 表 | 新增 `script_text`、`script_sha256`（`room.ts` 的 `ensureColumn`） |
| TTL | `runtime.run` 60 分钟；其他写 5 分钟；读 24 小时 |
| 进度 | 复用 `bot_task_progress`，`exec` 输出按 1 秒 / 8 KB 节流 |
| 取消 | 复用 `bot_task_cancel`；daemon `CancelToken` 杀进程树 |
| `ready` | 不再下发 `granted` |

### 5.9 控制面 socket（P3）

现有命令：`status` / `tasks` / `logs.tail` / `shutdown` / `ping`。P3 增加：

- `events.subscribe`：任务/运行状态推送，UI 免轮询；
- `settings.get` / `settings.set`（显示名、日志级别等本机设置）；
- `pair.claim`（可选）：UI 贴配对串，转交 daemon 执行。

Windows 需把 Unix socket 换成 TCP 回环或命名管道。

## 6. Core 模块与搬迁

### 6.1 新增目录

```
agent/lib/src/runtime/
  runtime_engine.dart
  runtime_policy.dart
  runtime_host.dart
  runtime_fs.dart
  runtime_exec.dart
  runtime_project.dart
  runtime_store.dart
  runtime_prelude.dart
  runtime_cancel.dart
  quickjs/
    quickjs_ffi.dart        // vendor / 适配 flutter_qjs_next 的 FFI 层
    quickjs_runtime.dart    // eval、promise、宿主回调
agent/lib/src/project/
  project_repository.dart   // 从 lib/data 迁入
  project_capabilities_manifest.dart
  git_status_service.dart   // 从 lib/services 迁入
  source_fingerprint_service.dart
  project_runner.dart       // manifest → 执行声明能力（新）
agent/lib/src/exec/
  process_runner.dart       // 进程、输出、超时、杀进程树（新）
agent/native/quickjs/       // C 源码 + CMake（从 flutter_qjs_next 的 cxx/ 取）
```

### 6.2 迁移清单（纯 Dart，可直接搬）

| 文件 | 现位置 | 说明 |
|---|---|---|
| `project_repository.dart` | `lib/data/` | 8 处 import 需改成 `package:dobuilder_agent/...` |
| `project_capabilities_manifest.dart` | `lib/data/` | 2 处 |
| `git_status_service.dart` | `lib/services/` | 11 处；依赖 `core/process_tree`、git models |
| `git_commit.dart` / `git_status.dart` | `lib/models/` | 随 Git 服务一起迁 |
| `source_fingerprint_service.dart` | `lib/services/` | 2 处 |
| `process_tree.dart` | `lib/core/` | Git/脚本执行共用，随 Git 服务一起迁 |
| `atomic_file.dart` | `lib/core/` | `ProjectRepository` 依赖，纯 Dart |
| `app_logger.dart` | 不迁 | `project_capabilities_manifest` / `source_fingerprint_service` 里的 `AppLogger` 调用改成 `AgentLogger` 或注入的日志回调 |
| `artifact_resolver.dart` / `build_paths.dart` | `lib/core/` | 纯路径工具，随工程能力迁 |
| `project_record.dart` / `project_capability.dart` | `lib/models/` | 11 / 9 处 |

> 迁移方式：先复制到 `agent/`，把 `lib/` 的 import 指向包，再删旧文件；一次性提交，避免双向维护。`test/` 同步改 import。根 `pubspec.yaml` 加 `dobuilder_agent: {path: agent}` 的 path 依赖。

### 6.3 留在 `lib/` 的部分

- `ProjectCapabilityService`（`ChangeNotifier`）、`QuickToolsService`、`TaskCenterService`、`ScriptRunner`/`TaskRun`：与 UI 强耦合，暂不搬。
- core 的 `ProjectRunner` 只实现「读 manifest → 解析脚本/参数/工作目录 → 执行 → 记录」，不实现 UI 的就绪度/缓存面板。
- 后续若要把构建缓存也统一，再抽 `ProjectCapabilityEngine` 纯内核，UI 包一层 `ChangeNotifier`。

### 6.4 依赖方向

- `agent/` 不 import `lib/`、不 import Flutter。
- `lib/` 可以依赖 `package:dobuilder_agent`（path 依赖），用于共享模型与后续 UI 收敛。
- `agent/` 的单测在包内跑；根包 `./tool/check.ps1` 仍覆盖 Flutter。

### 6.5 QuickJS 打包

- 依赖：`ffi: ^2.2.0`。
- 原生库：`libdobuilder_qjs.so`（Linux）/ `libdobuilder_qjs.dylib`（macOS）/ `dobuilder_qjs.dll`（Windows）。
- 查找顺序：`DOBUILDER_QJS_LIB` → 可执行文件同级 → `/usr/local/lib/dobuilder` → `/opt/dobuilder/lib` → 系统路径。
- 源码：`agent/native/quickjs/`（QuickJS + `ffi.cpp`，MIT）。
- 构建：`tool/build_quickjs_linux.sh` 产出 `dist/linux/libdobuilder_qjs.so`；`tool/build_agent_linux.sh` 负责串起来。
- 安装：`agent/deploy/install.sh` 安装到 `/usr/local/lib/dobuilder/`，systemd 单元用 `DOBUILDER_QJS_LIB` 指过去。
- macOS 的 `.dylib` 构建脚本待补（P2 与 macOS 打包一起做）。

## 7. 工作分解

每阶段独立可合并、可回滚；daemon 改动跑 `cd agent && dart analyze && dart test`，根包跑 `./tool/check.ps1`。

### P0 拆掉能力勾选（已完成，0.5–1 人日）

1. 删 `lib/services/chat/satellite_capability_catalog.dart`。
2. `lib/widgets/terminal_slots_card.dart`：删 `_CapabilityDialog`、能力徽标与入口。
3. `lib/models/terminal_slot.dart`：删 `capabilities` 字段（`tryParse` 兼容旧字段）。
4. `server/src/room.ts`：删 4 处 `granted` 过滤与 `slotCapabilitiesFor`；`ready` 不再下发 `granted`。
5. `server/src/slots.ts`：接口接受但忽略 `capabilities`，响应不返回。
6. `lib/core/app_artifact.dart`：删 `kSatelliteCapabilityIds`。
7. `lib/services/agent/agent_runtime.dart`：删强制 enable 循环；不再传 `allowedActionIds`；`BotCapabilitySettings(forceAll: true)`，忽略本机开关与目录默认关闭项（否则 `app.invoke` 等会掉）。
8. `BotCapabilities` 注入 agent 自己的 `projectRepository` / `gitStatusService`，保证全能力开放后 `project.*` 指向 `agent/projects/`。
9. 文档更新：`dual-artifact-design.md` §4.1、`headless-agent-architecture.md` §5。

**验收**：旧名额不再显示能力；派发不再被 `granted` 拒；现有链路不回退。

> 实施记录（2026-12-11）：能力目录与 `granted` 已删除；`BotCapabilitySettings(forceAll: true)` 保证分身全能力；`BotCapabilities` 注入 agent 自己的 `projectRepository` / `gitStatusService`。`flutter analyze`、全量 `flutter test`（1611 通过、2 跳过）、`server` 的 `tsc --noEmit` 均通过。

### P0.5 Core 骨架 + QuickJS 可行性（进行中，4–6 人日）

1. 建 `agent/lib/src/runtime/`、`project/`、`exec/` 目录与最小接口。
2. Vendor `flutter_qjs_next` 的 Dart FFI 层（已完成）；`cxx/` 原生源码与 Linux 构建脚本待补。

**验收**：`cd agent && dart run bin/dobuilder_agent.dart --help` 可用；一个 Dart 单测能执行 JS 并回调宿主；Linux `.so` 能加载。

> 实施记录（2026-12-11）：已 vendor `agent/lib/src/quickjs/`（约 126 KB Dart，MIT 声明见 `NOTICE.md`），去掉 Flutter 依赖并修正上游超时不退出的问题；`agent/tool/quickjs_spike.dart` 在 Windows 上借用已构建的 `flutter_qjs_next_plugin.dll` 跑通「`1+1` / 宿主回调 / 200ms 超时」，`agent` 全量测试 96 通过、1 跳过。剩余：Linux `.so` 构建（源码与脚本已就绪，待 Linux/CI 验证）、纯 Dart 工程文件搬迁。

### P1 只读 runtime 进 daemon（已完成，5–8 人日）

1. `dobuilder-runtime` sidecar：stdin 一行 JSON 请求、stdout 一行 JSON 结果；主 daemon 不 import QuickJS。
2. `RuntimeEngine.run`：建 run 目录 → 注入 prelude → 执行 → 结果落 `runtime/runs/<id>/`；`check` 只编译。
3. 只读 op：`fs.read/list/stat`、`project.list/get/capabilities`、`git.status/log/diff`、`log`、`sleep`。
4. 路径 jail：`resolveSymbolicLinks` + 允许根；允许根 = 已注册工程 + `runtime/workspaces`。
5. `runtime_capability.dart`：`runtime.run`（写标记）/ `runtime.check`，在 `serve` 注册；执行时 spawn sidecar。
6. `project` 子命令（`add/list/remove`），Linux 服务器用它注册工程。
7. `runtime.check`：编译脚本并返回语法错误，不执行。
8. 测试：策略、工程清单、Git 读取、sidecar 客户端、能力端到端。

**验收**：daemon 收到 `runtime.run`（read），列出工程、读 manifest、返回 JSON；`runs/<id>/` 有脚本与结果；路径越界被拒。

> 实施记录（2026-12-11）：`agent/lib/src/runtime/` 已落地 `RuntimePolicy` / `ProjectRegistry` / `GitReader` / `RuntimeEngine` / `RuntimeClient` / `runtime_capability`，`bin/runtime_exec.dart` 为 sidecar；`cli.dart` 增加 `project` 子命令。Windows 上用已构建的 `flutter_qjs_next_plugin.dll` 跑通「project.get → capabilities → fs.read」「git status/log」「路径越界拒绝」「写操作 not_implemented」「check 语法错误」。`agent` 全量测试 109 通过（无原生库时 105 通过、5 跳过）；`dart analyze` 无问题。剩余：Linux `.so` 已在 Linux/CI 待验证（源码与构建脚本已就绪）、写模式/exec/工程能力（P2）。

### P2 写 + exec + 工程 API + 服务端（进行中，8–10 人日）

1. 写 op：`fs.write/append/mkdir/move/copy/remove`，记录 `changes.json`。
2. `exec.run` / `exec.script`：`Process.start`、`args` 数组、`runInShell: false`、命令/解释器白名单、超时杀进程组、输出限流。
3. 工程 op：`project.open`、`project.capability.run`、`git.fetch/push`、`run.logs/stop`；`ProjectRunner` 解析 manifest 并执行。
4. 服务端：
   - `AgentTask`/`bot_task` 增加 `script`、`approval`；
   - `bot_tasks` 增加 `script_text`、`script_sha256`；
   - `taskTtlFor(actionId)`：runtime 60 分钟；
   - `botTaskPayload` 带 `script`；
   - `bot_task_dispatch` 与 `bot_parse_result` 都按 `approvalMode` 出卡；
   - 审批卡显示脚本预览（前 1200 字）+ 风险摘要。
5. 取消：`AgentWsClient` 收到 `bot_task_cancel` 设置 `CancelToken`；host 调用前检查，进程运行时杀进程组。
6. `HeadlessRuntime` 支持按任务扩展预算（`runtime.run` 用 `timeoutMs`，不再受 30 秒默认值限制）。
7. 审计：主终端任务记录保留脚本与结果摘要；分身侧 `runs/<id>` 保留完整脚本/日志/改动。
8. 测试：临时 git 仓库 + 本地 bare remote，端到端「改文件 → build → push」；脏工作区、无 upstream、非 0 退出、超时、取消。
9. `install.sh` 增加 `--user`；`dobuilder-agent.service` 的 `User=` 可配置，并在安装后检查目标工程目录可读写。

**验收**：Linux daemon 完成「加脚本 → 构建 → push」；审批卡在主终端可见；daemon 无任何本地弹窗；取消后进程消失。

> 实施记录（2026-12-11，审批前置、脚本传输与写操作）：`bot_task_dispatch` 按名额 `approvalMode` 走审批——`confirm` 出卡、`auto` 记 `llm`、`trust` 记 `trusted`；`runtime.run` TTL 60 分钟。脚本走独立 `script` 字段（上限 64 KB），`bot_tasks.script_text` / `script_sha256`、`AgentTask.script`、`RemoteBotTask.script`、`HeadlessRuntime` 并入参、审批卡脚本预览均已接上。sidecar 已开放 `fs.write/append/mkdir/remove`、`exec.run`（命令白名单、环境清理、超时杀进程）、`exec.script`（解释器白名单）、`git.fetch/push`（禁 force、自动 upstream、关闭 hooks）、`project.capability.run`（v1 `capabilities[]` 与 v2 `lifecycle.build.environments`，按 id 执行声明脚本）；`read` 模式拒绝写操作。`project.open` 与 `project.run.stop` 仍为 `not_implemented`。`flutter analyze`、`chat_models/chat_service` 测试、`server tsc --noEmit`、agent 全量测试均通过。

### P3 UI 收敛（8–10 人日，可后置）

1. 控制面增加 `events.subscribe`、`settings.get/set`、`pair.claim`。
2. `main_agent.dart` 不再创建 `RemoteBotAgent`；改为：
   - 检测本机 daemon socket → 有则做控制台；
   - 无则提示安装/启动 daemon（或过渡期内嵌 core）。
3. `AgentRuntime` 拆成 UI 侧只读视图：任务/状态/日志从控制面读；工程页可直接读本机文件，或走控制面。
4. 聊天页保留 `role=chat`，不参与任务执行。
5. 删除 `RemoteBotAgent` 的 `role=agent` 路径（或保留编译开关，默认关闭）。
6. 验收：macOS 同时装 daemon + UI，只有一个 `role=agent`；关掉 UI 任务继续跑；打开 UI 能看到运行中的任务。

> 实施记录（2026-12-11，P3 第一批）：
> - 控制面补齐 `events.subscribe`（只推变化帧）、`settings.get/set`（显示名，写 `config.json`，重连后生效）、`pair.claim`（转交配对串，落配置与 Token，返回 `restartRequired`；运行中的连接不换身份）；`AgentTaskFeed` 增加 `updates` 流作为推送源；`ctl` 支持 `--display-name`。
> - Flutter 侧新增 `AgentDaemonBridge`（探测 `DOBUILDER_AGENT_CONTROL_SOCKET` → `~/.dobuilder-agent/worker.sock` → `/var/lib/dobuilder-agent/worker.sock`，`ping` 通才算可用）；`AgentRuntime.start()` 在创建 `RemoteBotAgent` **之前**探测，命中即跳过 `role=agent`，任务列表改由控制面刷新；控制台模式下隐藏本机取消/重试、配对页提示到 daemon 侧配对、外壳顶部显示说明条。
> - `AgentTaskStatus` / `AgentTaskRecord` 迁到 `lib/models/agent_task_record.dart`（可脱离执行路径复用）；根 `pubspec.yaml` 增加 `dobuilder_agent` path 依赖，控制面客户端直接复用 agent 包的 `AgentControlClient`，不再维护第二套 socket 实现。
> - 验证：agent 全量测试 129 通过（Linux，含 events/settings/pair.claim 端到端）；Flutter 侧 `agent_daemon_bridge_test` 6 个用例通过（Unix socket 用例在 Windows 跳过）；`flutter analyze`、`agent_app/agent_runtime/agent_pairing_view` 既有测试与 UI 规范门禁均通过。
> - 补充（同日第二批）：控制台视图补齐 daemon 日志（设置页「daemon 日志」只读可刷新）；daemon 探测改成可注入（`AgentRuntime(probeDaemon:)`），`agent_runtime_test` 新增用例断言「探测到 daemon 时不创建 RemoteBotAgent」、状态/任务/日志来自控制面、`pair()` 明确拒绝。
> - 补充（同日第三批）：`serve` 默认开控制面（跟随 `--config-dir`，环境变量优先），UI 不需要额外参数就能发现 daemon；活跃 socket 被占用时第二个 `serve` 直接拒绝（守住「一台机器一个 worker / 一条 role=agent」）。Linux 实测：默认 socket 0600、`ctl ping/status/settings.get/events.subscribe/settings.set` 全通、第二实例退出码 1、退出后 socket 自动清理。
> - 剩余：把 `main_agent.dart` 的「无 daemon」分支收敛成安装提示（过渡期仍内嵌 core）、删除 `RemoteBotAgent` 的 role=agent 路径、真机 macOS 验收（daemon + UI 同时开、关掉 UI 任务继续跑）。

### P4 安全硬化（进行中，5 人日）

1. 写前快照 + `runtime.rollback(runId)`（已完成：单文件快照、覆盖还原、新建文件删除；目录删除暂不开放）。
2. `runtime.replay(runId)`（已完成：读 meta + script，重放生成新 runId）。
3. 保留策略、磁盘上限、日志轮转（已完成基础版：最多 50 个 run，按目录名淘汰）。
4. 输出脱敏（token/key/secret/URL 密码）（已完成基础版：日志与命令输出匹配常见 token 形态与 URL 内嵌密码）。
5. 压测：30 分钟任务、500 次宿主调用、64 KB 输出、200 次写。
6. 安全回归：`..`、symlink、`;`/`$()`、`sh -c`、超长脚本、递归删除、越权 push。

> 实施记录（2026-12-11，回滚开关）：`config.json` 支持 `runtimeEnabled: false` 或 `runtime.enabled: false`（默认开），daemon 据此跳过 `runtime.*` 注册——设备档案里自然没有这些动作，主终端不会派发；日志会留一条 `runtimeEnabled=false：不注册 runtime.* 能力`。Linux 真机用假凭据起 `serve` 验证：`ctl status` 在开关关掉后 `capabilities` 只剩 11 项只读能力、没有 `runtime.*`，打开时 4 项 runtime 能力齐全；`config_test` 覆盖两种写法、看不懂的值按「开」、以及写出去再读回来。
>
> 实施记录（2026-12-11，保留策略与输出截断）：`runtime/runs/` 从「只按数量 50」升级成数量 + 总字节双上限（`limits.runsBytes`，默认 200 MB，可设 0 = 只按数量），淘汰逻辑抽成 `RunStorePruner`（纯 Dart，7 个单测覆盖数量/字节/保护当前 run/空目录）；命令输出原来按「没超就整块写」截断，实测 64 KB 上限能跑出 73728 字节，现在按剩余预算严格截断并在结果里带 `truncated: true`，Linux 上用 bash 造 200 KB 输出验证。新增 2 个集成用例（输出截断、runs 超字节淘汰）。Linux 真机全量 **162 通过**。
>
> 实施记录（2026-12-11，长任务压测）：Linux 真机跑单次 25 分钟的 `runtime.run`（150 次 `app.sleep(10000)` + 每 5 分钟一次 `fs.stat`），`ok: true`、耗时 1502 秒（1502126 ms）、`runs/` 24 KB、stderr 为空、进程全程存活。踩到的坑：`app.sleep` 同样计入 500 次宿主调用上限，100ms 分片的 25 分钟脚本会在 57 秒处被 `limit_exceeded` 正常打断——长任务要用「少而长」的分片（单次 sleep 上限 10 秒）。
>
> 实施记录（2026-12-11，force push 守卫）：`exec.run('git', [...])` 原本可以绕过 `app.git.push` 的 force 限制（Linux 实测通过）。现在按「push 子命令 + force 参数」拒绝：`--force` / `-f` / `--force-with-lease` / `--force-if-includes` / `+refspec`，只认 `push` 之后的参数（`git checkout -f` 不误伤）；运维确需强推时在 `runtime_policy.json` 打开 `exec.allowForcePush`。`exec.script` 仍是完整逃生口，属 `exec` 级能力固有。新增 `runtime_git_guard_test.dart`（3 个用例）+ 1 个集成用例（默认拒绝 / 打开后放行）。
>
> 实施记录（2026-12-11，构建脚本误判修复）：`tool/build_quickjs_linux.sh` 里的 `nm -D "$output" | grep -q ' jsNewRuntime$'` 在 `set -o pipefail` 下会翻车——grep 命中即退出，nm 吃 SIGPIPE（141），pipefail 把它当失败，于是「符号其实导出了」被判成没导出（本机复现：`.so` 里 `nm -D` 明明有 `T jsNewRuntime`）。改成先落到变量再 grep；同类的 `launchctl list | grep -q`（`build_macos.sh` 两处、`manage_agent_service.sh`）与 `codesign ... | grep -q`（`macos_release.sh`）一并改掉。用 shellcheck 0.10.0（与 CI 同版本）`--shell=bash -S style` 校验通过。

> 实施记录（2026-12-11）：`fs.write/append/remove` 写前把原文件复制到 `runs/<id>/backup/`，`changes.json` 记录 `{op,path,existed,backup}`；`runtime.rollback` 逆序还原覆盖文件、删除本次新建文件；`runtime.replay` 用历史 `meta.json` + `script.js` 重放并生成新 run；`runs/` 最多保留 50 个；日志与命令输出会脱敏常见 token。`exec` 与 `git` 操作不可回滚，目录删除直接拒绝。agent 全量测试 121 通过（配置原生库时）。
>
> 实施记录（2026-12-11，Linux 实编验收）：在 Debian 13 / GCC 14.2 / Dart 3.13.4 真机上跑通——`tool/build_quickjs_linux.sh` 产出 `libdobuilder_qjs.so`（导出 `jsNewRuntime`）；`tool/build_agent_linux.sh` 产出 `dobuilder-agent`、`dobuilder-runtime` 两个 ELF（均不链接 QuickJS）；`agent` 全量测试 **123 通过**；按 `install.sh` 布局放好产物后，编译版 sidecar 走完只读（`fs.read` / `git.status` / `project.capabilities`）、路径越界拒绝、`fs.write` + `exec.run` + `exec.script`、`read` 模式拦截写、`changes.json`/`backup` 落盘、`rollback`、`replay`、`git.push` 到本地 bare remote（自动 upstream）；`systemd-analyze verify` 对单元无告警。顺带修掉两个只在 Linux 暴露的测试缺陷（`git_reader_test` 的 skip 时机、`runtime_client_test` 写死 `C:/Windows/win.ini`），并收紧 `dataDir` 缺省值（不再默认 `.`，避免运行记录写进被管理工程）。`install.sh` 本身未以 root 实跑，`role=agent` 到真实 Worker 的端到端仍待补。
>
> 实施记录（2026-12-11，P4 限额与安全回归）：sidecar 现在真的执行 `hostCalls: 500` 与 `writes: 200`（超限 `limit_exceeded`；QuickJS 的 timeout 只约束 JS，管不住宿主回调），脚本 64 KB 上限与命令输出 64 KB 截断确认生效。新增 `agent/test/runtime_security_test.dart`（8 个用例）：symlink 逃逸、`..` 穿越、`exec.run` 参数不经过 shell、`sh` 只能作为 `exec.script` 解释器、递归删目录被拒、超长脚本、宿主调用上限、写操作上限。Linux 真机全量 **137 通过**。
>
> 实施记录（2026-12-11，策略文件）：`runtime_policy.json` 落地第一版——`exec.commands` / `exec.interpreters` / `limits.{scriptBytes,wallMs,hostCalls,writes,outputBytes}` 都可以用 `<agent 数据目录>/runtime_policy.json` 覆盖（样例 `agent/deploy/runtime_policy.example.json`），每次 run 重新读，改完不用重启；文件缺失/JSON 损坏/字段类型不对一律退回默认值并在 `logs` 里留一条 `[policy]` 提示，限额夹在安全区间（例如 hostCalls 最少 1、writes=0 是合法的只读策略）。`run()` 现在也执行脚本大小上限（以前只有 `check()` 检查）。新增 `runtime_policy_file_test.dart`（7 个用例）+ 2 个集成用例（策略压到 3 次宿主调用、策略损坏仍能跑）。Linux 真机全量 **146 通过**。
>
> 实施记录（2026-12-11，`runtime.check` 静态扫描）：`runtime.check` 现在除了编译，还会返回 `ops[]` 与 `risks[]`（`read` / `write` / `danger` 分级，对齐 §9.1），供审批卡展示「这段脚本会做什么」；语法错误时也带扫描结果。实现是正则扫 `app.<op>(`（`runtime_scan.dart`），明确不覆盖动态调用，只作提示。新增 `runtime_scan_test.dart`（7 个用例）+ 1 个集成用例。Linux 真机全量 **154 通过**。

## 8. 服务端改动明细

### 8.1 去授权过滤

| 位置 | 改动 |
|---|---|
| `room.ts` `slotCapabilitiesFor` | 删除 |
| `startBotParse` / `handleBotParseResult` / dispatch / `claimPendingTasks` | 删 `granted`，保留 `bot.capabilities.includes(actionId)` 与 owner 校验 |
| `ready` 帧 | 不再下发 `granted` |
| `slots.ts` | `capabilities` 接收但忽略，响应不返回 |

### 8.2 脚本传输

当前 `MAX_BOT_TASK_ARGS_LENGTH = 4000`，真实脚本很容易超。方案：

1. `bot_task` 帧新增 `script` 字段（与 `args` 平级）。
2. 主终端两条派发路径都带：
   - `ChatService.dispatchBotTask` 增加 `script` 参数 → `bot_task_dispatch`；
   - `sendBotParseResult` 增加 `script` → `bot_parse_result`；
   - `DispatchTaskTool` 参数 schema 增加可选 `script`，由 `chat_bot_runner` 透传。
3. `bot_tasks` 加 `script_text`、`script_sha256`（`ensureColumn`），上限 64 KB。
4. `botTaskPayload` 原样带 `script`，离线补发也带。
5. 审批卡只显示前 1200 字；完整脚本在任务详情。

### 8.3 TTL 与预算

| 项 | 现状 | 目标 |
|---|---|---|
| 写任务 TTL | 5 分钟 | `runtime.run` 60 分钟；其他写 5 分钟 |
| 审批卡 TTL | 10 分钟 | 不变 |
| daemon 任务预算 | `HeadlessRuntime.totalBudget` 30 秒 | runtime 按 `timeoutMs`，默认 3 分钟、最大 30 分钟 |
| 脚本单次超时 | — | 默认 3 分钟，最大 30 分钟 |

### 8.4 进度与取消

- 进度复用 `bot_task_progress`，`exec` 输出按 1 秒 / 8 KB 节流。
- 取消复用 `bot_task_cancel`；daemon 置 `CancelToken`，宿主调用前检查，子进程杀进程组。

## 9. 安全模型

### 9.1 风险分级

| 级别 | 例子 | 默认 |
|---|---|---|
| `read` | fs 读、project 查询、git status/log/diff | 自动 |
| `write` | fs 写、mkdir、move、copy、build/run、fetch | 按 `approvalMode` |
| `danger` | `exec`、递归删除、push、publish、工程外路径 | 确认卡（`trust` 也默认要卡） |

### 9.2 强制项

- 路径：`realpath` 后必须落在允许根；拒绝 `..`、symlink 逃逸、`/etc`、`~/.ssh`。
- 命令：`args` 数组、`runInShell: false`；`allowShell: false`；`bash`/`sh` 只作为 `exec.script` 解释器；拒绝 `sudo`。
- Git：runtime 发起的 push 关闭 hooks（`-c core.hooksPath=/dev/null`），设 `GIT_TERMINAL_PROMPT=0`。
- 环境：清除 `*_TOKEN` / `*_KEY` / `*_SECRET` / `AWS_*`；只透传 `PATH`、`HOME`、`LANG` 与显式 env。
- 输出：返回前脱敏；日志原文仅本机可读。
- 限额：脚本 64 KB、wall 30 分钟、内存 64 MB、输出 64 KB、宿主调用 500、写 200。
- 审计：每次宿主调用记 op + 参数摘要（路径/命令/退出码），不记完整文件内容。

### 9.3 残余风险

- `exec` 子进程不受 QuickJS 限制，可访问网络与任意路径；命令白名单只是第一道闸。
- 主终端账号/模型被提示词注入时，攻击者能指挥已配对分身；确认卡与审计是主要缓解。
- Linux 上 daemon 以登录用户运行；若需要更强隔离，后续用 systemd `DynamicUser` / 容器 / seccomp（P4）。
- QuickJS `timeout`/`memoryLimit` 只约束 JS，不约束宿主回调；宿主函数必须自己限时、限量。

## 10. 测试计划

| 层级 | 内容 |
|---|---|
| 单元 | `RuntimePolicy` 路径/命令/限额；`RunStore` 布局与淘汰；结果序列化 |
| 单元 | `ProjectRunner` 用临时 manifest + 假脚本，断言不触碰真实仓库 |
| 集成 | Linux daemon + 假 Worker：`runtime.run` 读模式、写模式、进度、取消 |
| 集成 | 临时 git 仓库 + 本地 bare remote：build → push |
| 安全 | `..`、symlink、`sh -c`、`rm -rf`、read 模式写、超长脚本、越权 push |
| 回归 | 现有数据中继（vault/diary/music）、`app`/`plugin` 动作不退化 |
| 跨平台 | Linux systemd 启停、macOS launchd、`dart compile exe` |
| 压测 | 30 分钟任务、500 次调用、64 KB 输出、200 次写 |

CI：`agent` job 跑 `dart format --set-exit-if-changed . && dart analyze && dart test`；Linux 二进制 job 单独构建；根包 `./tool/check.ps1`。

## 11. 迁移与回滚

- **服务端先上**：接受 `script` 字段、忽略 `granted`；老客户端不受影响。
- **daemon 先上 Linux**：`runtime.enabled` 写入 agent 配置，默认 `true`；关闭后不注册 `runtime.run`，设备档案自然不带。- **旧 Flutter 分身**：继续跑旧执行路径；同一台机器不要同时开 `role=agent`。P3 收敛后再统一切到 daemon。
- **回滚**：关闭开关 + 回滚服务端 `granted` 过滤即可恢复旧行为；`runs/` 保留。
- **兼容**：老主终端看到 `runtime.run` 只当作未知动作，不影响其他动作。

## 12. 里程碑

| 阶段 | 内容 | 估计 | 依赖 |
|---|---|---|---|
| P0 | 去能力勾选 | 0.5–1 人日 | 无 |
| P0.5 | core 骨架 + QuickJS FFI 可行性 + 纯 Dart 搬迁 | 4–6 人日 | P0 |
| P1 | 只读 runtime 进 daemon | 5–8 人日 | P0.5 |
| P2 | 写 + exec + 工程 API + 服务端 | 8–10 人日 | P1 |
| P3 | UI 收敛（可后置） | 8–10 人日 | P2 |
| P4 | 安全硬化 | 5 人日 | P2 |

MVP（P0–P2）约 4–5 周；含 UI 收敛与硬化约 7–8 周。单人估计，不含真机验收与发版。

## 13. 完成定义（DoD）

- [ ] 全仓库不再出现名额能力勾选入口与 `granted` 过滤。
- [ ] `agent/` 纯 Dart 包能 `dart compile exe` 产出 Linux 二进制，并加载 QuickJS 原生库。
- [ ] `runtime.run` / `runtime.check` 在 daemon 可用；读模式自动、写模式经服务端审批。
- [ ] `app.fs` / `app.exec` / `app.project` / `app.project.git` 按契约实现。
- [ ] Linux 端到端：主终端写脚本 → daemon 改文件 → 构建 → push → 结果回聊天室。
- [ ] 审批卡显示脚本预览与风险；任务详情可看脚本、日志、改动文件。
- [ ] 路径越界、未授权命令、read 模式写、超时、取消均有测试覆盖。
- [ ] `agent` job 与根包 `./tool/check.ps1` 全绿。
- [ ] 回滚开关验证：关闭 `runtime.enabled` 后旧行为恢复。

## 14. 风险与缓解

| 风险 | 影响 | 缓解 |
|---|---|---|
| 纯 Dart QuickJS FFI 不稳定 | daemon 崩溃/泄漏 | P0.5 先 spike；失败则切 native sidecar（C/Rust 嵌 QuickJS，stdio JSON-RPC） |
| 原生库打包/路径问题 | Linux 起不来 | 明确查找顺序 + rpath/`LD_LIBRARY_PATH` + `install.sh` 校验 |
| 搬迁纯 Dart 文件引发 import 大面积改动 | 编译失败/漏改 | 一次性迁移 + `dart analyze` + 根包测试 |
| LLM 生成破坏性脚本 | 误删/误推 | 风险分级 + 确认卡 + 快照/回滚 |
| 提示词注入指挥分身 | 远程代码执行 | owner-only + 确认卡 + 审计 + 可吊销凭据 |
| 审批绕过 | 未授权写 | 服务端统一出卡；daemon 不提供本地免确认入口 |
| 构建超时被判失败 | 任务过期 | runtime TTL 60 分钟 + 进度帧 |
| 推送卡在凭据输入 | 无人值守挂起 | `GIT_TERMINAL_PROMPT=0` + 预置凭据检查 |
| systemd 服务用户读不到工程 | runtime 全部被拒 | `install.sh --user` / ACL；安装时做一次可读写检查 |
| UI 与 daemon 同时连 `role=agent` | 任务被抢/重复 | P3 单连接约束；过渡期用现有切换脚本 |

## 15. 待拍板

| # | 问题 | 建议默认 |
|---|---|---|
| 1 | 写模式默认要不要审批卡？ | 要；`confirm` 默认，`auto` 只对 workspace 内 build/run 自动 |
| 2 | `exec` 是白名单还是任意命令？ | 白名单 + 任意命令进确认卡 |
| 3 | 路径范围？ | 工程根 + `runtime/workspaces/`；整盘默认关闭 |
| 4 | UI 终态选 A 还是 B？ | A（daemon + UI 控制台），P3 实施 |
| 5 | QuickJS 失败时的备选？ | native sidecar + JSON-RPC |
| 6 | Windows 时间点？ | P2 后评估，控制面需先补 TCP/命名管道 |
