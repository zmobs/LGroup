# Windows 分身实施计划（无头 worker / 控制面 / 常驻）

> 状态：**已开放为分身平台（2026-12-20）**：P0–P5 已实施（2026-12-16），P6 真机 / CI 回归
> 仍待补。产品形态是**只有无头 worker**（`dobuilder-agent.exe serve`），不提供独立的
> Flutter 分身 UI。落地情况见文末 §10；部署与使用见 `doc/agent-deploy.md` §5。
>
> 背景：改动前 `main` 只有 macOS / Linux 无头 worker；Windows 侧是 Flutter 分身 UI
> 内嵌 runtime，没有 `serve` daemon，也没有控制面。
>
> 相关文档：`doc/agent-deploy.md`（部署）、`doc/agent-host-api.md`（能力与平台命令）、
> `doc/headless-agent-architecture.md`（core 拆分设计稿，尚未落到 `main`）。

## 1. 目标与非目标

### 1.1 目标

1. Windows 上 `dobuilder-agent.exe serve` 可常驻，**手动启动与登录自启都能跑**。
2. Flutter 分身 UI 在 Windows 上能**发现并驱动本机 daemon**（状态、能力、聊天、shutdown），
   行为与 macOS/Linux 一致，仍只有一套控制面协议。
3. 握手向服务端上报 `platform = windows`，设备名额、能力清单、工程上报口径正确。
4. 本机能力与 macOS/Linux 对齐：已有 Windows 实现（`system.power`、`system.open_url`、
   `system.input`、`native.screen.capture`、`app.*`）保持可用；暂缺项**显式裁剪**，
   不上报假能力。
5. 凭据与令牌在 Windows 上有与非 POSIX 等价的保护，不是「默认 ACL 裸奔」。
6. 构建、产物命名、Release 复用、CI 与 macOS/Linux 同构。

### 1.2 非目标

- **不做 Windows Service（Session 0）**。理由见 §3 D2。
- 不做交叉编译，不在 Windows 上产出 Linux/macOS 产物，反之亦然。
- **不做 Windows 独立的 Flutter 分身 UI**：分身只出无头 worker，由主终端「分身模式」
  内置同一份 `worker/windows`（`serve --delegated`）或独立 `serve` 常驻；需要本机
  控制台时走控制面，不再新增一个 GUI 宿主。
- 不引入命名管道 FFI（`CreateNamedPipe`），控制面用回环 TCP，理由见 §3 D1。
- 不顺手做 `headless-agent-architecture.md` 里的 `packages/agent_core` 大拆分；
  Windows 改动以现有 `agent/` 单包为基线，增量落地。

## 2. 现状盘点（差距表）

| # | 缺口 | 位置 | 影响 |
|---|---|---|---|
| 1 | 控制面只有 Unix socket，Windows 直接禁用 | `agent/lib/src/control_server.dart:308`；`agent/lib/src/cli.dart:548`；`lib/services/agent/agent_daemon_bridge.dart:54` | UI 无法发现 daemon；失去「本机已有 worker」单实例保护；`ctl` 全不可用 |
| 2 | 平台上报硬编码 `linux` | `agent/lib/src/cli.dart:603`、`:1245` | Windows daemon 上报错误平台，派发/名额/能力校验错位 |
| 3 | 无 Windows 安装/自启/构建/CI | `agent/deploy/`（仅 `.service` + `install.sh`）、`tool/build_agent_*.sh`、`.github/workflows/build-agents.yml`（仅 macos/ubuntu） | 产物出不来，用户没法常驻 |
| 4 | 文件权限在 Windows 静默跳过 | `agent/lib/src/config.dart:403` | `credentials.json` / `credentials.key` 依赖默认 ACL |
| 5 | 主密钥来源只有 macOS keychain helper | `agent/lib/src/app_credential_bridge.dart:31-88` | Windows 无 `--use-app-credentials` 的等价实现 |
| 6 | 设备事实只有 Linux/macOS | `agent/lib/src/host_api/device_probe.dart:13,21,42`；`agent/lib/src/metrics.dart:57` | Windows 内存/磁盘/指标全空 |
| 7 | daemon 通知无 Windows 分支 | `agent/lib/src/chat_notifier.dart:44` | 无 UI 订阅时聊天通知静默丢失（Flutter 主端有 toast，daemon 没有） |
| 8 | 权限模型只认 macOS | `agent/lib/src/host_api/host_permissions.dart:37` | 语义上正确，但缺少「Windows 无此权限要求」的显式结论与文档 |
| 9 | 默认配置目录是 POSIX 风格点目录 | `agent/lib/src/config.dart:421-425` | `%USERPROFILE%\.dobuilder-agent`，不符合 Windows 习惯，且一旦发布就是兼容契约 |
| 10 | 缺失 QuickJS Windows 产物 | `agent/lib/src/quickjs/ffi.dart:174` 已按平台找 `.dll`，但无构建脚本 | `runtime.*` 在 Windows 上不可用 |
| 11 | `Platform.is*` 散落 | `agent/lib/` 共 67 处 | 新增平台会继续散，缺门禁 |

已有的可复用资产（不要重写）：

- 能力契约与平台过滤：`agent/lib/src/host_api/host_api.dart:45-125,255-286`。
- Windows 能力实现：`host_api/windows_keyboard.dart`、`host_api/system_ops.dart`、
  `capability/native_descriptors.dart`（PowerShell 截屏）、`runtime/runtime_client.dart:46`。
- 实例目录与令牌文件：`agent/lib/src/instance.dart`、`control_server.dart:14-20`。
- 凭据加密与口令路径：`agent/lib/src/credential_crypto.dart`、`config.dart` 的
  `credentials.key` / `passphrase`。
- 可注入 runner 与 80+ 单测，足以离线覆盖三平台分支。

## 3. 关键设计决策

### D1 控制面端点抽象：Unix socket + 回环 TCP

**决策**：把「控制面地址」从 `socketPath: String` 升级为 `ControlEndpoint` 抽象；
Unix 平台保持现有实现与默认路径不变，Windows 用 `127.0.0.1:0`（系统分配端口）
+ 端口文件。

**为什么不用命名管道**：`dart:io` 没有命名管道 API，只能走 FFI 包装
`CreateNamedPipeW`/`CreateFileW`，同步/异步重叠 IO 语义复杂，还要自己实现
「按行读写 + 订阅推送」的桥接层。回环 TCP 复用现有 `ServerSocket` / `Socket`、
现有换行 JSON 协议、现有首帧令牌鉴权，代价只是多一个端口文件。

**契约**：

```text
agent/lib/src/platform/control_endpoint.dart
  abstract class ControlEndpoint {
    String get kind;                 // 'unix' | 'tcp'
    String get label;                // 日志/status 展示
    String get markerPath;           // socket 文件或端口文件路径
    Future<ServerSocket> bind();     // 已有活跃监听者时抛 StateError
    Future<Socket> connect({Duration timeout});
    Future<bool> hasActiveListener();
    Future<void> release();          // 删除标记文件（stop 时）
  }
```

- 端口文件 `<实例根>/worker.port`，内容：
  `{"port":51234,"pid":1234,"protocol":"2","startedAt":<ms>}`。
- 令牌仍是 `<实例根>/worker.port.token` / `worker.sock.token`，首帧 `{"cmd":"ping","token":...}`
  鉴权不变；`kControlProtocolVersion` 不变。
- 绑定只用 `InternetAddress.loopbackIPv4`，**禁止** `anyIPv4`。
- 客户端连接顺序：显式参数 → `DOBUILDER_AGENT_CONTROL_ENDPOINT` →
  `DOBUILDER_AGENT_CONTROL_SOCKET`（兼容旧值，Unix 语义）→ 实例目录探测
  （`worker.sock` 在则 unix，否则 `worker.port`）。
- 端口文件残留判定：`hasActiveListener()` 能连上才算活跃；连不上直接覆盖，
  不做「按 pid 猜」的启发式。

**收益**：Windows CI 可以原生跑控制面测试（现在整块测试因 unix socket 在 Windows 上跳过）。

### D2 常驻形态：按用户登录自启，不装 Windows 服务

**决策**：任务计划「用户登录时启动」（`schtasks /SC ONLOGON` 或
`Register-ScheduledTask -Trigger (New-ScheduledTaskTrigger -AtLogOn)`），
与 macOS LaunchAgent 同级。

**理由**：Windows 服务运行在 Session 0，不共享交互式桌面，`SendInput`、
`native.screen.capture`、桌面会话探测会集体失效，`host_api` 里已经写了一堆
Windows 桌面命令，装成服务等于把一半能力阉割。分身的产品定位是「用户自己机器上的执行端」，
不是系统级守护进程。

**取舍**：未登录时不执行。这与 macOS LaunchAgent 一致，文档里明确写清楚。

### D3 平台单一真源

新增 `agent/lib/src/platform/agent_platform.dart`：

```dart
enum AgentPlatform { linux, macos, windows }

AgentPlatform resolveAgentPlatform({String? override, Map<String,String>? env});
String agentPlatformName(AgentPlatform p);   // 'linux' | 'macos' | 'windows'
```

- 握手 `platform`、`HostApiRegistry.platform`、`build_info`、设备探测全部走它。
- 删除 `cli.dart:603/1245` 的三元表达式；`--use-app-credentials` 只影响凭据来源，
  不再影响平台上报。
- 门禁：新增 `agent/test/platform_boundary_test.dart`，扫描 `agent/lib/src`
  禁止 `platform/`、`host_api/` 之外的 `Platform.isWindows|isMacOS|isLinux`，
  白名单写进测试（存量 6 处一次清完）。

### D4 密钥与文件保护

- 新增 `agent/lib/src/platform/secret_guard.dart`：
  `restrictDirectory(path)` / `restrictFile(path)` / `ensurePrivateDirectory(path)`。
  - Unix：`chmod 700` / `600`（把 `config.dart:402-411` 搬过来）。
  - Windows：`icacls "<path>" /inheritance:r /grant:r "<user>":(F)`，用户名取
    `%USERNAME%` 经 `whoami` 或 `System.Security.Principal` 解析，避免中文/域账号转义问题；
    失败只告警，不中断配对。
- `credentials.key` 在 Windows 上用 **DPAPI（CurrentUser scope）** 包裹：
  落盘格式 `dpapi:v1:<base64 ciphertext>`，通过 `crypt32.dll` 的
  `CryptProtectData` / `CryptUnprotectData`（FFI，`agent/lib/src/platform/dpapi.dart`）。
  读取时按前缀识别；无前缀视为旧明文 key（兼容/回退路径）。
  - DPAPI 失败（受限环境、非 Windows 账户）→ 保留明文 key + `WARN` 日志 +
    `status --json` 里给 `credentialProtection: "plain"`。
  - 不在本次做「用主端保险箱口令派生 key」，那是另一条产品线。
- `app_credential_bridge.dart`：Windows 增加 `DpapiMasterKeyProvider`，与 macOS
  keychain helper 并列；找不到时明确报错，不静默降级。

### D5 平台事实与能力裁剪

| 项 | Windows 方案 |
|---|---|
| 内存总量 | FFI `GlobalMemoryStatusEx`（`kernel32`），不用 `wmic`（已弃用） |
| 磁盘容量 | FFI `GetDiskFreeSpaceExW`（`kernel32`），取 `%SystemDrive%` |
| 指标（CPU/负载） | 本轮**不注册** `system.metrics`，避免假数据；描述符按平台裁剪 |
| 聊天/系统通知 | PowerShell toast（与本机主端 `desktop_notification_service.dart` 脚本同源，脚本常量放 `platform/notification_windows.dart`，agent 不 import Flutter 代码） |
| 系统权限 | `host_permissions.dart` 对非 macOS 返回「无额外权限要求」，并在能力文档里写明 |
| `runtime.*` | `libdobuilder_qjs.dll` 就位则注册；缺失时返回 `not_installed`，与 Linux 缺 `.so` 的口径一致 |

### D6 默认目录与迁移

- Windows 默认基础目录改为 `%LOCALAPPDATA%\DoBuilderAgent`
  （`LOCALAPPDATA` 缺失时回退 `%USERPROFILE%\.dobuilder-agent`）。
- 首次启动若新目录不存在且旧目录 `%USERPROFILE%\.dobuilder-agent` 存在：
  复制 `config.json` / `credentials*` / `state.json` / `runtime/` 到新目录，
  成功后写 `<新目录>/.migrated-from-legacy`，**不删除旧目录**。
- 这是发布即生效的兼容契约，必须在 P2 前定稿。

## 4. 目标结构

```text
agent/lib/src/platform/
  agent_platform.dart        # 平台单一真源
  control_endpoint.dart      # 抽象
  control_unix.dart          # 现有 unix socket 逻辑（清理死 socket / 活跃探测）
  control_loopback.dart      # 127.0.0.1 + worker.port
  service_runner.dart        # install/uninstall/status 抽象
  service_systemd.dart       # 包一层 systemctl（可选，先只读 status）
  service_launchd.dart
  service_schtasks.dart
  secret_guard.dart
  dpapi.dart
  device_facts_windows.dart
  notification_windows.dart

agent/deploy/windows/
  install.ps1
  uninstall.ps1
  README.md

tool/
  build_agent_windows.ps1
  build_quickjs_windows.ps1
```

依赖方向不变：`platform/` 只依赖 `dart:io` / `dart:ffi` / 内部 `logger`；
业务层（`cli.dart`、`control_server.dart`、能力）依赖抽象，不出现新的 `Platform.is*`。

## 5. 分阶段实施

### P0 平台单一真源 + 上报修复（0.5 天）

改动：

- 新增 `agent/lib/src/platform/agent_platform.dart`。
- `cli.dart:603`、`cli.dart:1245` 改用 `resolveAgentPlatform()`。
- `build_info.dart:73`、`protocol.dart:255` 注释与实现对齐。
- 新增 `agent/test/agent_platform_test.dart`（含 `override`/env 覆盖用例）。

验收：

- `dart test` 通过；单测断言 Windows 账户下上报 `windows`（用 `override` 注入，不依赖宿主）。
- `grep` 不再出现 `: 'linux'` 的平台三元表达式。

### P1 控制面端点抽象（3~4 天，核心）

改动：

1. `control_endpoint.dart` 抽象 + `control_unix.dart`（从 `control_server.dart`
   搬 `start` 里的 socket 清理、`_hasActiveListener`、`chmod600`）。
2. `control_loopback.dart`：bind/connect/端口文件读写/`release`。
3. `control_server.dart`：构造参数 `socketPath` → `ControlEndpoint endpoint`；
   `AgentControlServer.start/stop` 与 `AgentControlClient` 全部走抽象。
4. `cli.dart`：`serve` 默认 endpoint 按平台；`--control-socket` 保留（unix 路径语义），
   新增 `--control-endpoint <unix:path|tcp:portfile>`；`ctl` 与 `status` 复用同一解析。
5. `lib/services/agent/agent_daemon_bridge.dart`：删除 Windows 早退（`:54`），
   候选列表按平台生成（Windows 读 `worker.port`）；返回类型从 `socketPath` 改为 endpoint。
6. `lib/services/agent/agent_runtime.dart:166`、`SocketChatControlTransport`：
   接收 endpoint 而非路径。

验收：

- Windows 本机：`serve` → `ctl ping/status` → UI 自动发现 → `ctl shutdown` 全链路。
- Unix：默认仍用 `worker.sock`，`AgentControlServer` 现有测试**不改断言**通过。
- 新增 `agent/test/control_endpoint_test.dart`（fake endpoint，任意平台跑）。
- 新增 Windows 原生可跑的 loopback 集成测试（`@TestOn('windows')` 或不加限制）。

风险与对策：端口文件与旧 `worker.sock` 并存 → 客户端探测顺序固定为
「显式 > 环境变量 > sock 存在 > port 文件存在」；两套文件不会同实例共存。

### P2 构建、安装、自启（2~3 天）

改动：

1. `tool/build_quickjs_windows.ps1`：`cmake -G "Visual Studio 17 2022" -A x64`
   产出 `dist/windows/libdobuilder_qjs.dll`（参照 `native/quickjs/quickjs.cmake`）。
2. `tool/build_agent_windows.ps1`：镜像 `build_agent_linux.sh`
   （`pub get` → QuickJS → `-DDOBUILDER_BUILD_SHA/TIME/DIRTY` →
   `dobuilder_agent.exe` + `dobuilder-runtime.exe` → 拷贝 dll）。
3. `agent/deploy/windows/install.ps1`：

   ```powershell
   install.ps1 -Binary <exe目录> [-Instance <name>] [-ConfigDir <dir>]
               [-NoAutostart] [-Start]
   ```

   - 安装到 `%LOCALAPPDATA%\Programs\DoBuilderAgent`（覆盖前先 `ctl shutdown`）。
   - 注册计划任务 `DoBuilderAgent\<instance>`：`-AtLogOn`、
     `-RunLevel Limited`、`-RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)`。
   - 不自动配对；`-Start` 才立即拉起。
4. `uninstall.ps1`：注销任务 → 停进程 → 保留配置目录（`-Purge` 才删）。
5. `config.dart:414-426`：Windows 默认目录 + 旧目录迁移（§D6）。
6. `.github/workflows/build-agents.yml` 新增 `windows` job（`windows-latest`）：
   产物 `DoBuilder-Agent-windows-<sha>.zip`（exe ×2 + dll + `install.ps1` + `SHA256SUMS`），
   上传 artifact + `satellite-artifacts` Release + artifact server（`platform=windows`）。
7. `tool/watch_build.ps1` 的产物齐全性核对加 Windows 条目。

验收：

- Windows 干净账户：安装 → 手动 `serve` → 登录注销再登录自动起 → `ctl status` 正常。
- `dist/windows` 产物三件套齐全；zip 内 SHA256 校验通过。
- macOS/Linux 构建脚本与 CI 不变。

### P3 密钥与文件保护（1.5 天）

改动：`secret_guard.dart`、`dpapi.dart`、`config.dart` 替换 `_chmod`、
`app_credential_bridge.dart` 增加 Windows provider。

验收：

- Windows 上 `icacls <实例目录>` 只剩当前用户与 SYSTEM/Administrators（验收命令写进 README）。
- `credentials.key` 首行/首段带 `dpapi:v1:`；拷到另一账户下解密失败（预期）。
- 现有 Unix 凭据文件与测试不受影响。

### P4 平台事实与能力面（1~2 天）

改动：`device_probe.dart` 增加 Windows 分支（FFI，可注入）。
`metrics.dart` 若仍只支持 Linux，则在能力构建处按平台裁剪。
`chat_notifier.dart` 增加 Windows toast 命令。
`host_permissions.dart` 显式返回「无权限要求」并补文档。
`runtime` 能力按 dll 是否存在决定注册/`not_installed`。

验收：`device.info` 在 Windows 返回真实内存/磁盘；无 UI 订阅时聊天通知可弹；
`cap docs --check` 无漂移（描述若变更需重新生成 `doc/capabilities.*`）。

### P5 运维与文档（1 天）

- `status --json` 增加 `endpoint`（kind/port）、`autostart`（计划任务是否存在）、
  `credentialProtection`。
- `doc/agent-deploy.md` 增 Windows 章节（安装、自启、日志位置、升级、卸载、限制）。
- `AGENTS.md`「无头 Agent / 分身包结构」补 Windows 条目与门禁命令。
- `README`/目录表同步。

### P6 端到端验收（0.5 天）

清单：

1. 全新 Windows 账户安装 → 贴配对串 → 服务端显示 `platform=windows`。
2. Flutter 分身 UI 打开 → 自动进入「控制台模式」→ 状态/任务/能力/聊天正常。
3. 执行一个读能力与一个写能力（`system.open_url`），写操作仍需确认。
4. `ctl shutdown` → daemon 正常退出、端口文件清除；再次启动能重新占用。
5. 重启机器 → 登录后自动起；日志落 `<实例目录>/logs/agent.log`，超 2 MB 轮转。
6. `runtime`：dll 存在时可跑脚本，缺失时错误码为 `not_installed`。
7. 回归 macOS：`AgentControlServer` 默认 unix socket 行为不变，UI 仍能发现 daemon。

## 6. 契约清单（实施时必须守住）

| 契约 | 值 | 兼容策略 |
|---|---|---|
| 控制面协议 | 换行 JSON + 首帧令牌，`kControlProtocolVersion = '2'` | 不改协议，只换传输 |
| 令牌文件 | `worker.sock.token` / `worker.port.token` | 后缀 `kControlTokenSuffix` 不变 |
| 端口文件 | `<实例根>/worker.port`，含 `port/pid/protocol/startedAt` | 新增，Unix 不产生 |
| 环境变量 | `DOBUILDER_AGENT_CONTROL_ENDPOINT` 新增；`..._CONTROL_SOCKET` 继续有效 | 旧值按 unix 路径解释 |
| 配置目录 | Windows `%LOCALAPPDATA%\DoBuilderAgent` | 旧 `~/.dobuilder-agent` 一次性复制迁移 |
| 实例维度 | `instances/<name>` 不变 | worker.sock / worker.port / 日志 / 凭据全部随实例 |

## 7. 风险清单

| 风险 | 说明 | 对策 |
|---|---|---|
| Session 0 | 装成服务后输入/截屏失效 | D2：登录自启，不装服务；文档写明 |
| 防火墙弹窗 | 回环监听一般不触发，但企业策略可能拦 | 只绑 `127.0.0.1`；失败时 `serve` 降级为「无控制面」并 `WARN`（与现有默认路径失败策略一致） |
| 端口文件竞争 | 多实例/多用户同目录 | 端口文件按实例根隔离；bind 前用 `hasActiveListener` 判活跃 |
| `icacls` 中文/域账户转义 | 用户名含空格或 `DOMAIN\user` | 用 `whoami /user` 的 SID 授权（`*S-1-5-...`），避免名字转义 |
| `ProcessSignal.sigterm` | Windows 不支持 | 现有代码已 guard；主退出路径用 `ctl shutdown` + 计划任务 `Stop-ScheduledTask` |
| DPAPI 不可用 | 受限账户/漫游配置 | 回退明文 key + ACL + 显式告警，不阻断配对 |
| QuickJS 构建 | MSVC 工具链/CMake 生成器差异 | 先单独脚本跑通再进 CI；失败时能力裁剪，不阻塞主链路 |
| 计划任务权限 | 无密码账户/组策略限制 | 安装脚本检测失败并给出 `-NoAutostart` 手动指引 |

## 8. 工作量

| 阶段 | 内容 | 预估 |
|---|---|---|
| P0 | 平台真源 + 上报 | 0.5 天 |
| P1 | 控制面端点抽象（Unix 回归 + Windows TCP + Flutter 桥接） | 3~4 天 |
| P2 | 构建 / 安装 / 自启 / CI | 2~3 天 |
| P3 | 密钥与文件保护 | 1.5 天 |
| P4 | 平台事实与能力面 | 1~2 天 |
| P5 | 运维与文档 | 1 天 |
| P6 | 端到端验收 | 0.5 天 |
| 合计 | | **9.5~12.5 天** |

P0 + P1 完成即「Windows 上可跑、可被 UI 发现」，建议作为第一个可合并里程碑；
P2 完成后才具备交付给用户的条件。

## 9. 待确认

1. **Windows 默认数据目录**：`%LOCALAPPDATA%\DoBuilderAgent`（推荐）还是
   `%APPDATA%\DoBuilderAgent`（随用户漫游，但凭据跨机器解密失败）。
2. **是否接受「只支持登录后运行」**：装 Windows 服务可常驻但失去输入/截屏能力，
   本文按「登录自启」设计；若产品要求无人值守开机自启，需要单独一版能力降级策略。
3. **DPAPI 是否必须**：若首版接受「明文 key + ACL」，P3 可压缩到 0.5 天，
   但密钥文件被同机其他账户读取的风险会保留。

## 10. 实施记录（2026-12-16）

| 阶段 | 落地内容 | 主要文件 |
|---|---|---|
| P0 | 平台单一真源；握手 `platform` 不再硬编码 `linux` | `agent/lib/src/platform/agent_platform.dart`、`agent/lib/src/cli.dart` |
| P1 | `ControlEndpoint` 抽象（Unix socket / 回环 TCP）+ 端口文件；服务端/客户端/CLI/Flutter 桥接全部改走抽象 | `agent/lib/src/platform/control_endpoint.dart`、`agent/lib/src/control_server.dart`、`agent/lib/src/instance.dart`、`lib/services/agent/agent_daemon_bridge.dart` |
| P2 | Windows 构建脚本、安装/卸载脚本、CI `windows` job、默认目录 + 迁移 | `tool/build_agent_windows.ps1`、`tool/build_quickjs_windows.ps1`、`agent/deploy/windows/*.ps1`、`.github/workflows/build-agents.yml`、`agent/lib/src/config.dart` |
| P3 | `SecretGuard`（chmod / icacls）+ DPAPI 包裹 `credentials.key` | `agent/lib/src/platform/secret_guard.dart`、`agent/lib/src/platform/dpapi.dart` |
| P4 | Windows 内存/磁盘（kernel32 FFI）、Windows toast（与 Flutter 共用脚本） | `agent/lib/src/platform/windows_system_facts.dart`、`agent/lib/src/platform/notification_windows.dart`、`agent/lib/src/host_api/device_probe.dart`、`agent/lib/src/chat_notifier.dart` |
| P5 | CLI 帮助与控制面选项（`--config-dir` / `--instance`）、产物守望、部署文档 | `agent/lib/src/cli.dart`、`tool/watch_build.ps1`、`doc/agent-deploy.md` |

### 10.1 平台目录放开（2026-12-20）

- `server/src/platforms.ts`、`packages/app_kit/lib/core/agent_platforms.dart` 的 `windows`
  由 `pending` 改为 `ready`，并给出安装提示；`lib/core/terminal_platforms.dart` 的
  `satelliteStatus` 同步为 `ready`。现在终端页可以为 Windows 建分身名额、生成配对码。
- 新增 `server/test/platforms.test.ts`，守住「ready 平台可配对、未实现平台不可配对」；
  根包 `test/terminal_platforms_test.dart`、`test/chat_models_test.dart` 与
  `test/platform_catalog_parity_test.dart` 同步更新。
- 安装与配对路径不变：`agent/deploy/windows/install.ps1`（登录自启）+ `dobuilder-agent.exe pair`；
  CI 出包 `DoBuilder-Agent-windows-<sha>.zip`。

验证结果：

- `agent`：`dart format` / `dart analyze` / `dart test` 全绿；控制面端到端测试不再
  跳过 Windows，实际跑回环 TCP。
- 手动冒烟（Windows 10/11，伪造配对配置）：`serve` 写出 `worker.port` 与令牌 →
  `ctl ping` / `ctl status` / `ctl capabilities.list`（36 项）→ `ctl shutdown`
  正常退出并删除端口文件。
- QuickJS：`tool/build_quickjs_windows.ps1` 尚未在无 VS 的机器上验证；缺 dll 时
  `runtime.*` 应报 `not_installed`。

遗留（P6）：

1. 真实 Windows 账户 + 真实配对：安装 → 开机登录自启 → 服务端显示 `platform=windows`。
2. Flutter 分身 UI 在 Windows 上自动发现 daemon 并切控制台模式（用真实 daemon 回归一次）。
3. CI `windows` job 首次跑通并产出 `DoBuilder-Agent-windows-<sha>.zip`。
4. `Platform.is*` 边界门禁：目前仍散落在 `quickjs/`、`runtime_client.dart`、
   `cli.dart`（信号处理）等白名单文件；新增调用前先看 §3 D3。