# 分身运行时引擎：交接说明（2026-12-11）

> 用途：下一次对话的自包含起点。背景、契约与分阶段细节见
> [satellite-runtime-engine-plan.md](./satellite-runtime-engine-plan.md)；本文只记录**当前进度、已验证结果、未完成项**。
>
> 分支：`feat/runtime-p0-no-capability-grants`
> 状态：P0 / P1 已完成；P2 主体已完成；P4 的快照、回滚、重放、保留、脱敏已完成；**Linux 实编验收已完成**（2026-12-11，Debian 13 + GCC 14）；**P3 第一批已完成**（控制面事件/设置/配对 + UI 控制台模式），P3 收尾未做。

## 0. 一句话现状

分身端已经有一台纯 Dart 的 `dobuilder-agent` daemon + `dobuilder-runtime` QuickJS sidecar：主终端可以派发 `runtime.run`，脚本能读文件、写文件、执行白名单命令、读写 Git、按工程 `capabilities.json` 执行声明能力；写操作有服务端审批、写前快照、`runtime.rollback` 与 `runtime.replay`。Linux 侧已用真实工具链编译出 `dobuilder-agent` / `dobuilder-runtime` / `libdobuilder_qjs.so` 并跑通验收。

## 1. 当前架构

```
主终端 LLM
  → Worker（approvalMode 审批、script 独立字段、60min TTL）
  → dobuilder-agent（纯 Dart daemon，role=agent）
       ├─ AgentCapabilities: runtime.run / runtime.check / runtime.rollback / runtime.replay
       ├─ RuntimeClient: spawn sidecar，一行 JSON 请求/结果
       ├─ ProjectRegistry: project add/list/remove
       └─ ControlServer（Unix socket：status / tasks / logs / settings / events / pair.claim）
  → dobuilder-runtime（sidecar，QuickJS FFI）
       ├─ RuntimeEngine: prelude / host API / changes / runs
       ├─ RuntimePolicy: 路径 jail / 命令白名单 / 限额
       └─ GitReader / ProjectManifest

DoBuilder Agent UI（Flutter，可选）
  ├─ 无 daemon：过渡态 B，UI 内嵌执行（旧的 role=agent 路径）
  └─ 有 daemon：控制台（AgentDaemonBridge → 控制面，只读任务/状态/日志）+ role=chat
```

- 主 daemon **不 import QuickJS**，所以 `pair` / `status` 不依赖原生库；脚本崩溃只影响 sidecar。
- 同一台机器只能有一个 `role=agent`：UI 启动时先探测控制面 socket，命中就不再自建执行路径。
- 控制面是 Unix socket，Windows 上不可用（Windows 继续走过渡态 B）。

## 2. 已完成

| 阶段 | 内容 | 关键提交 |
|---|---|---|
| P0 | 删除名额能力勾选、服务端 `granted`、`kSatelliteCapabilityIds`；分身端 `forceAll` 全能力；`BotCapabilities` 注入 agent 的工程仓储 | `5ea2adf` |
| P0.5/P1 | vendor QuickJS FFI 到 `agent/lib/src/quickjs/`；加载 `DOBUILDER_QJS_LIB`；纯 Dart sidecar 读模式：`fs.read/list/stat`、`project.list/get/capabilities`、`git.status/log/diff`；`project add/list/remove` | `dca2357`、`8534888`、`2acbbc7` |
| 打包 | vendor QuickJS C 源码；`tool/build_quickjs_linux.sh`；构建/安装 sidecar 与 `.so`；systemd `DOBUILDER_QJS_LIB` | `778a9f3` |
| P2 通道 | `bot_task` 独立 `script`（64 KB）；`bot_tasks.script_text`；`AgentTask.script` / `RemoteBotTask.script`；`HeadlessRuntime` 并入参；审批卡脚本预览；`bot_task_dispatch` 按 `approvalMode` 出卡；runtime TTL 60 分钟 | `4870149` |
| P2 写操作 | `fs.write/append/mkdir/remove`；`exec.run`（命令白名单、环境清理、超时杀进程）；`exec.script`（解释器白名单）；`git.fetch/push`（禁 force、自动 upstream、关闭 hooks） | `2a6cd88` |
| P2 工程 | `project.capability.run`：v1 `capabilities[]` 与 v2 `lifecycle.build.environments`，支持 `vars/arguments/workingDirectory` | `77b9734` |
| P4 | 写前快照 + `runtime.rollback`；`runtime.replay`；runs 最多 50 个；日志/命令输出脱敏 | `03915c0`、`837716a`、`d2aae54` |
| Linux 实编 | Debian 13 上编出 `.so` + 两个 ELF；123 个测试全绿；编译版 sidecar 走完只读/写/rollback/replay/push | （见 §4） |
| P3 第一批 | 控制面 `events.subscribe` / `settings.get/set` / `pair.claim`；UI 探测到 daemon 就退化为控制台（不再自建 `role=agent`）；`AgentDaemonBridge` 复用 agent 包的控制面客户端 | `80354c1`、`bb7167e` + 本轮 |
| P3 控制台 | 控制台视图补齐 daemon 日志（设置页「daemon 日志」可刷新、只读）；daemon 探测改为可注入，`agent_runtime_test` 断言「有 daemon 时不建 role=agent」、状态/任务/日志来自控制面、配对被拒 | 本轮 |
| P3 单连接 | `serve` 默认开控制面并拒绝第二个实例；UI 内嵌执行期间每 20s 复查一次，**启动顺序反过来也不会有两条 role=agent**（`refreshDaemonPresence()` 发现即停 `RemoteBotAgent` 切控制台） | 本轮 |
| P4 限额 | sidecar 现在真的执行 `hostCalls: 500` / `writes: 200`：超限返回 `limit_exceeded`（QuickJS 的 timeout 只管 JS，管不住宿主回调）；新增安全回归套件 `runtime_security_test.dart`（symlink 逃逸、`..`、`sh -c`、参数注入、递归删除、超长脚本、两个限额） | 本轮 |
| 回滚开关 | `config.json` 的 `runtimeEnabled: false`（或 `runtime.enabled: false`）→ daemon 不注册 `runtime.*`，旧只读能力不受影响；`ctl status` 可直接看到差异 | 本轮 |

> 分支上还有一个**不属于本次工作**的并行提交：`d1540b7 feat(大盘)`。不要把它算进运行时进度，也不要在后续提交里混入大盘改动。

## 3. 对外契约（当前实现）

### 3.1 远程能力

| id | 类型 | 参数 | 行为 |
|---|---|---|---|
| `runtime.run` | 写 | `script`、`mode`（`read`/`write`）、`cwd?`、`timeoutMs?` | 执行脚本；`mode=read` 拒绝所有写 op |
| `runtime.check` | 只读 | `script`、`mode?` | 只编译 + 静态扫描，返回 `{ok, syntaxError?, ops[], risks[], length, mode}` |
| `runtime.rollback` | 写 | `runId` | 按 `changes.json` 还原覆盖文件、删除新建文件 |
| `runtime.replay` | 写 | `runId` | 读历史 `meta.json` + `script.js` 重放 |

脚本传输：`bot_task` / `bot_task_dispatch` / `bot_parse_result` 的独立 `script` 字段，上限 64 KB；不占 `args` 的 4 KB。

### 3.2 脚本内 host API

| API | 状态 |
|---|---|
| `app.fs.read/list/stat` | ✅ 只读 |
| `app.fs.write/append/mkdir/remove` | ✅ 写；目录删除拒绝 |
| `app.exec.run(command,args,{cwd,timeoutMs})` | ✅ 命令白名单；输出按 `limits.outputBytes` 严格截断，超了返回 `truncated: true`；`git push --force` 被拒（见下） |
| `app.exec.script(interpreter,source,{cwd,timeoutMs})` | ✅ 解释器白名单 |
| `app.project.list/get/capabilities` | ✅ |
| `app.project.capability.run(ref,id,{...})` | ✅ v1/v2 声明脚本 |
| `app.project.open` | ❌ `not_implemented` |
| `app.project.run.logs/stop` | ❌ `not_implemented` |
| `app.git.status/log/diff` | ✅ |
| `app.git.fetch/push` | ✅ 禁 force、自动 upstream |
| `app.log` / `console.*` / `app.sleep` | ✅；**`app.sleep` 也计入 500 次宿主调用上限**（一次 sleep = 一次调用，单次最长 10 秒），所以长任务要用「少而长」的分片，100ms × 上千次会被 `limit_exceeded` 打断 |

### 3.3 控制面命令（P3）

Unix socket，JSON Lines；`dobuilder-agent ctl <cmd>` 或 UI 的 `AgentDaemonBridge`。
协议版本 `kControlProtocolVersion = '1'`。

| 命令 | 说明 |
|---|---|
| `ping` / `status` / `tasks` / `logs.tail` / `shutdown` | 原有查询与停止 |
| `events.subscribe` | 订阅后服务端推 `{"event":"task","data":{"task":{...}}}` 变化帧；连接状态推 `connection`；只推变化，初始快照由客户端自己 `status`/`tasks` 拉 |
| `settings.get` | 显示名、Worker 地址、房间、配置目录、日志级别（当前固定 `info`） |
| `settings.set` | 目前只接受 `displayName`（写 `config.json`，重连后生效，返回 `appliesOnReconnect`） |
| `pair.claim` | 转交配对串/6 位码：认领 → 落配置与 Token → 返回 `restartRequired: true`；运行中的连接不换身份 |

Windows 没有 Unix socket，控制面与 UI 控制台模式都只在 macOS/Linux 生效；Windows 上
`AgentDaemonBridge.detect()` 直接返回 null，分身继续走内嵌执行（过渡态 B）。

`serve` **默认就开控制面**（路径 = 配置目录下 `worker.sock`，`--config-dir` 也跟随，
环境变量 `DOBUILDER_AGENT_CONTROL_SOCKET` 优先），这样 UI 无需额外参数就能发现 daemon：

- socket 已被**活跃** worker 占用 → `serve` 直接报错退出（防止两条 `role=agent` 抢任务）；
- 默认路径的其它启动失败（权限/目录不可写）→ 只告警，daemon 继续跑，只是 UI 发现不了；
- 显式传 `--control-socket` 时任何启动失败都算硬错误。

### 3.3 审批

- 名额 `approvalMode`：`confirm` 出卡、`auto` 记 `llm`、`trust` 记 `trusted`。
- daemon **不弹本地窗**；写操作必须在服务端/主终端批准后才投递。
- `runtime.run` 本身标记为写：即使脚本 `mode=read`，`confirm` 模式下也会出一张卡（已知 UX 噪音，后续可拆 `runtime.read`）。

## 4. 验证结果（2026-12-11）

| 检查 | 结果 |
|---|---|
| `cd agent && dart analyze` | 通过 |
| `cd agent && dart test`（配置 `DOBUILDER_QJS_LIB`） | **166 通过**（Linux 真机；Windows 上控制面、symlink、bash 大输出用例按平台跳过） |
| `cd agent && dart test`（不配置原生库） | **118 通过、11 跳过**（跳过需要 QuickJS 的用例） |
| `flutter analyze` | 在本轮改动完成后通过（之后并行大盘改动可能改变结果，重跑前先看工作区） |
| `flutter test test/chat_models_test.dart test/chat_service_test.dart test/chat_page_test.dart` | 通过 |
| `cd server && npm run typecheck` | 通过 |
| Windows 手动冒烟 | `1+1`、宿主回调、超时、`fs.write/read`、`exec.run('git')`、`git.push` 到 bare remote、`project.capability.run`、`rollback`、`replay`、脱敏 |
| **Linux 实编（Debian 13 / GCC 14.2 / Dart 3.13.4）** | 见下方 §4.1，全部通过 |
| Flutter 侧（P3） | `flutter analyze` 通过；`agent_daemon_bridge_test`（6）、`agent_runtime_test`（4，含控制台模式）、`agent_app` / `agent_pairing_view`、UI 规范门禁均通过 |

Windows 冒烟需要：

```powershell
$dir='D:\DQQ\DoBuilder\build\windows\x64\runner\Release'
$env:DOBUILDER_QJS_LIB=Join-Path $dir 'flutter_qjs_next_plugin.dll'
$env:PATH="$dir;$env:PATH"
```

> `dart test` 也必须把 `$dir` 加进 `PATH`：`flutter_qjs_next_plugin.dll` 依赖同目录的
> 其它 DLL，只设 `DOBUILDER_QJS_LIB` 会报 `error code 126`（找不到模块），所有走 sidecar
> 的用例会超时失败。这一点踩过坑，先设 `PATH` 再跑测试。

### 4.1 Linux 实编验收（2026-12-11，真机 Debian 13 x86_64）

真实 Linux 主机（2 核 / 3.6 GB 内存，无 root 口令），用用户态工具链完成：

1. `bash tool/build_quickjs_linux.sh` → `libdobuilder_qjs.so`（1.1 MB，导出 `jsNewRuntime`）。
2. `cd agent && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test`（`DOBUILDER_QJS_LIB` 指向上面那个 `.so`）→ **123 通过**。
3. `bash tool/build_agent_linux.sh` → `dobuilder-agent`（7.8 MB）、`dobuilder-runtime`（7.0 MB）、`.so`，三者都是 ELF x86-64。
4. 按 `install.sh` 的布局（`bin/` + `lib/dobuilder/`）放好产物后逐项验收：

| 验收项 | 结果 |
|---|---|
| `dobuilder-agent --help` / `status` / `serve`（未配对） | 正常输出，未配对时干净报错退出，不崩溃 |
| `dobuilder-agent`、`dobuilder-runtime` 是否链接 QuickJS | **都没有**（sidecar 运行时 dlopen），`ldd` 无 quickjs |
| `project add / list --alias` | 通过（Linux 服务器没有工程页，走 CLI 注册） |
| sidecar 只读：`project.get` + `fs.read` + `git.status` + `project.capabilities` | 通过 |
| 路径 jail：读允许根之外的文件 | 拒绝，`路径不在允许范围内` |
| `fs.write` + `exec.run('python3')` + `exec.script('bash')` | 通过 |
| `read` 模式写操作 | 拒绝，`写操作需要 mode=write` |
| `changes.json` / `backup/` / 运行记录落盘 | 落在 `<dataDir>/runtime/runs/<id>/` |
| `runtime.rollback` | `restored: [x.txt]`，新建文件被删除 |
| `runtime.replay` | 用历史脚本生成新 run，结果一致 |
| `git.push` 到本地 bare remote | 通过，自动建立 upstream（`branch 'master' set up to track`） |
| `serve` 默认控制面 | 不传 `--control-socket` 也会在配置目录建 `worker.sock`（0600），`ctl ping/status/settings.get/events.subscribe/settings.set` 全部可用 |
| 单实例 | 第二个 `serve` 被拒绝：`控制面 socket … 已被活跃 worker 占用`，退出码 1；第一个仍可查询；退出后 socket 自动清理 |
| 回滚开关 | `runtimeEnabled: false` 时 `ctl status` 的 `capabilities` 里没有 `runtime.*`（只剩 11 项只读能力），日志出现 `runtimeEnabled=false：不注册 runtime.* 能力`；默认配置仍有 4 项 runtime 能力 |
| 长任务压测 | 单次运行 **1502 秒（25 分钟）**：`app.sleep(10000)` × 150 + 周期性 `fs.stat`，`ok: true`、耗时 1502126 ms、`runs/` 24 KB、stderr 为空；进程全程存活，无泄漏 |
| `systemd-analyze verify`（改写成本机路径的单元） | 无告警；原样单元只报 `ExecStart` 路径不存在（本机未安装） |

> 未做：`install.sh` 本身没有以 root 实跑（该主机 sudo 需要口令），所以
> `useradd` / `systemctl enable` / `journalctl` 这一段仍属"脚本审查 + 单元校验"，
> 不是真机安装；也没有连上真实 Worker 跑 `role=agent` 的端到端。
>
> 验收脚本留在那台主机上（`~/dv/verify8.sh` + `~/dv/env.sh`，后者导出用户态
> git / Dart SDK / C++ 工具链），可直接重跑；**没有进仓库**，因为它绑定了该主机的
> 非 root 工具链路径，普通有 root 的机器直接 `build_agent_linux.sh` + `install.sh` 即可。
>
> 该主机跑不了 `flutter test`：`cnativeapi` 的 native assets 钩子要
> `pkg-config` + GTK3/X11/Xi 开发包，非 root 装不齐。所以 UI 控制台模式的
> Unix socket 用例只能在 macOS 或装了这些依赖的 Linux CI 上跑；当前是用
> Windows 跑映射/跳过用例、Linux 跑 agent 包同一份控制面客户端来覆盖协议。

本轮顺带修的两个跨平台测试缺陷（此前只在 Windows 上跑过，Linux 一跑就暴露）：

- `test/git_reader_test.dart`：`git` 存在性判断写在测试体内，但 `setUp` 里先 `git init`，
  没有 git 的机器是 `setUp` 抛错而不是跳过 → 改成 `group(skip: ...)` 在注册阶段判定。
- `test/runtime_client_test.dart`：越界用例写死 `C:/Windows/win.ini`（Linux 上会被当成
  工程内相对路径，测的就不是越界）；`exec.run('git')` 也假设本机有 git → 改为在临时目录
  外造真实文件、白名单命令按 `git/python3/node/dart` 探测。

顺带收紧的一处行为：`RuntimeRequest.fromJson` 缺 `dataDir` 时原本默认 `.`，而 sidecar 的
CWD 往往就是被管理的工程，运行记录会写进工程目录、把 `git status` 弄脏。现在缺 `dataDir`
直接 `invalid_argument`（`RuntimeEngine._missingDataDirectory`），新增
`test/runtime_engine_test.dart` 守住。`RuntimeClient` 一直显式传 `dataDir`，线上路径不受影响。

## 5. 未完成 / 已知问题

1. **P3 只做了第一批**：控制面三条新命令、UI 控制台模式（探测到 daemon 就不再自建 `role=agent`）、`pair.claim` 都已落地并有测试；但还没有把 `RemoteBotAgent` 的 `role=agent` 路径删掉，`main_agent.dart` 在「没有 daemon」时仍走旧的过渡态 B（内嵌执行），也没有 macOS 真机双开验收。
2. **控制台模式下聊天要有凭据**：聊天页仍是 `role=chat` 且未改动，但它用的是 Flutter 自己数据目录里的凭据。daemon-only 的机器上 UI 没有凭据，配对页会提示「到 daemon 侧配对」——此时 UI 只能控制台，不能聊天。要让「daemon 配对 + UI 聊天」同时成立，需要共享凭据（控制面 scoped 命令或 daemon 写一份 chat-only 凭据），属于 P3 收尾项。
3. **`install.sh` 未以 root 实跑**：Linux 侧的二进制、`.so`、sidecar、`project` 子命令、systemd 单元语法都已验证，但 `useradd` / `systemctl enable` / journald 这一段还需要一台有 sudo 权限的机器跑一次 `install.sh --binary dist/linux/dobuilder-agent`。
4. **没有连真实 Worker 的端到端**：Linux 验收止于「编译版 sidecar + 能力层」，`role=agent` 连接、审批卡、任务投递仍只在 Windows + 现有 worker 上验过。
5. **`project.open` / `project.run.logs` / `project.run.stop`** 仍是 `not_implemented`；`project.open` 需要父进程控制面 RPC。
6. **force push 只剩 `exec.script` 这条口子**：`exec.run('git', [...])` 里的 `--force` / `-f` / `--force-with-lease` / `+refspec` 现在会被拒（`policy_denied`），运维确需强推时在 `runtime_policy.json` 里打开 `exec.allowForcePush`。但 `exec.script('bash', 'git push --force')` 仍是完整逃生口——解释器里做什么都能做，这是 `exec` 级能力固有的，靠确认卡 + 审计兜。
7. **`runtime.check` 的风险扫描是粗粒度的**：现在会返回 `ops[]` / `risks[]`（正则扫 `app.<op>(`，按读/写/危险分级，语法错误时也带扫描结果）。它扫不出字符串拼接、`app['fs']['write']`、`eval` 造出来的调用，只能当审批卡的提示；真正的边界仍是 RuntimePolicy + 宿主校验。
8. **`runtime_policy.json` 只落地了一部分**：`exec.commands` / `exec.interpreters` / `limits.*`（scriptBytes、wallMs、hostCalls、writes、outputBytes）已经从硬编码迁到 `<agent 数据目录>/runtime_policy.json`（样例见 `agent/deploy/runtime_policy.example.json`，每次 run 重新读，改完不用重启）；`roots.readAnywhere`、`network`、`mode` 等字段还没接。
9. **回滚边界**：只覆盖 `fs.write/append/remove`；`exec`、`git push/fetch` 不可回滚；目录删除直接拒绝；单文件快照上限 16 MB。
10. **保留策略：数量 + 字节**：`runs/` 最多 50 个，且总大小不超过 `limits.runsBytes`（默认 200 MB，可在 `runtime_policy.json` 调小甚至设 0 = 只按数量）；淘汰按目录名从旧到新，正在写的 run 不删（`RunStorePruner`，有纯 Dart 单测）。
11. **脱敏不覆盖脚本返回值**：`result` 是任意 JSON，未递归脱敏。
12. **无进度流**：sidecar 一行请求/一行结果，长任务只有 `running` 状态，没有 stdout 流。
13. **`read` 模式脚本也触发写审批**（见 3.3）。
14. **并发改动**：这个工作区经常同时有多条线在改（大盘、工程产物、文库重构等）。提交时只 stage 运行时/分身相关路径；文库重构那条线曾经处于 `flutter analyze` 不通过的状态，不要顺手把它提交成坏快照。

## 6. 下一步建议（按顺序）

1. **P3 收尾**：
   - 把「没有 daemon」的过渡分支收敛成安装提示（或保留一个显式开关，默认仍内嵌 core）；
   - 删掉 / 默认关闭 `RemoteBotAgent` 的 `role=agent` 路径，让 UI 只剩控制台 + `role=chat`；
   - 控制台模式下聊天的凭据共享（daemon-only 机器上 UI 目前只能当控制台）；
   - macOS 真机验收：daemon + UI 同时装，确认只有一条 `role=agent`、关掉 UI 任务继续跑、重新打开能看到运行中的任务。
2. **补齐 `install.sh` 真机安装**：找一台有 sudo 的 Debian/Ubuntu，跑 `install.sh --user` + `systemctl start` + `journalctl`，确认 systemd 下 `DOBUILDER_QJS_LIB` 生效、`runtime.run` 可用。
3. **补齐 `project.open` / run logs**：控制面 RPC 或父进程把 `project.open` 作为 pre-op 处理（需要 sidecar 与父进程之间的双向通道，目前是一问一答）。
4. **P4 剩余**：30 分钟长任务压测（本机已跑 25 分钟版，脚本放在 Linux 主机的 `~/dv/stress_long.sh`）、`runtime_policy.json` 里 `roots`/`network` 等字段、`exec.script` 的 force push 逃生口（属能力固有，靠审计）。
5. **清理**：`~/dv` 里的验收环境（Dart SDK / 用户态 g++ / git / shellcheck）约 900 MB，不需要就删。

## 7. 重开对话的第一条指令（可直接复制）

> 先读 `doc/satellite-runtime-engine-handoff.md` 和 `doc/satellite-runtime-engine-plan.md`，检查 `git status` 与分支 `feat/runtime-p0-no-capability-grants`。Linux 实编验收已完成（见交接说明 §4.1），P3 第一批（控制面 + UI 控制台模式）已完成，从「P3 收尾」继续；不要动工作区里并行的其它改动（大盘、工程健康面板等）。

## 8. 重要文件

| 文件 | 作用 |
|---|---|
| `agent/lib/src/runtime/runtime_engine.dart` | sidecar 内执行、host 分发、快照/回滚/重放、脱敏 |
| `agent/lib/src/runtime/runtime_models.dart` | sidecar 请求/结果的 JSON 契约（`dataDir` 必填） |
| `agent/test/runtime_engine_test.dart` | 缺 `dataDir` 时的拒绝行为（运行记录不许落进工程） |
| `agent/lib/src/runtime/runtime_client.dart` | 主 daemon 的 sidecar 客户端 |
| `agent/lib/src/runtime/runtime_capability.dart` | `runtime.run/check/rollback/replay` 注册 |
| `agent/lib/src/runtime/runtime_policy.dart` | 路径 jail、限额、命令/解释器白名单 |
| `agent/lib/src/runtime/project_manifest.dart` | v1/v2 `capabilities.json` 解析 |
| `agent/lib/src/runtime/git_reader.dart` | Git 只读 + fetch/push |
| `agent/lib/src/runtime/project_registry.dart` | 工程清单与 CLI |
| `agent/bin/runtime_exec.dart` | sidecar 入口 |
| `agent/lib/src/quickjs/` | vendored QuickJS FFI + 引擎封装 |
| `agent/native/quickjs/` | QuickJS C 源码与构建说明 |
| `agent/deploy/`、`tool/build_*` | Linux/macOS 打包、安装、systemd |
| `agent/lib/src/control_server.dart` | 控制面服务端/客户端：status/tasks/logs/events/settings/pair.claim |
| `agent/lib/src/task_feed.dart` | 任务快照 + `updates` 推送流（控制面事件源） |
| `lib/services/agent/agent_daemon_bridge.dart` | UI 侧控制面客户端（探测 + 只读视图），复用 agent 包的 `AgentControlClient` |
| `lib/models/agent_task_record.dart` | 工作台任务模型（可从控制面快照构造，脱离执行路径） |
| `server/src/room.ts` | 审批、script 字段、TTL |
| `lib/services/chat/chat_service.dart` / `chat_bot_runner.dart` / `remote_bot_agent.dart` | 主终端派发与旧 Flutter 执行路径（P3 收尾要退役 `role=agent`） |
