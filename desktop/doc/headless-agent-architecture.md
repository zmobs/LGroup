# 无头 Agent 架构：Linux / macOS 常驻，UI 可选

> 状态：**后续重构设计稿，尚未在 main 实施**。当前实现以 `agent/` 纯 Dart 单包为准：
> 能力通过 `AgentCapability` 注入，含控制面 socket 与 macOS 无界面 worker（见 `AGENTS.md`、`doc/agent-deploy.md`）。
> 本文描述的 `packages/agent_core` / `agent_protocol` 拆分是下一步计划；P0–P6 的「已完成」属于
> 已推送到 `refactor/agent-core` 分支的试做版本，不是当前 `main` 的结构。
> 迁移回 `main` 时以本文为路线图，逐阶段在 `agent/` 上做增量拆分。

## 1. 目标与原则

1. **一套执行核心，两种系统常驻**：Linux（systemd）与 macOS（launchd）跑同一个 `agent_core`，不做两份实现。
2. **UI 可选**：核心不依赖 Flutter；macOS / Windows 的界面只是 core 之上的宿主，`--headless` 时不创建任何界面。
3. **控制面在主终端**：名额、能力、凭据由主终端配置，服务端强制校验；执行端只执行，不自授权。
4. **边界由包和依赖方向保证**：core 里没有 Flutter、没有 `AppConfig.instance` 之类的全局单例、没有主力端数据目录。
5. **平台差异走适配器**：能力、凭据、通知、日志都由宿主注入，core 只认接口。
6. **可演进**：先搬代码不改行为，再改模型；每个阶段可独立合并、可回滚。

## 2. 产物与宿主

| 宿主 | 入口 | 运行方式 | UI |
|---|---|---|---|
| CLI 无头 | `agent/bin/dobuilder_agent.dart`（`pair` / `serve` / `status` / `doctor` / `rekey`） | systemd（Linux）/ launchd（macOS），前台进程 | 无 |
| Flutter 分身 | `lib/main_agent.dart` | 菜单栏 + 窗口；`--headless` 时不 `runApp` | 可选 |
| 主力端 | `lib/main.dart` | 桌面应用；设备助手复用同一个 core | 必须 |

三个宿主共用 `agent_core` 的会话与能力实现，只在外围决定「有没有界面、从哪里拿凭据、通知怎么弹」。

## 3. 包结构

```
packages/
  agent_protocol/          # 纯 Dart：URL 归一、配对串、帧、凭据/任务模型
  agent_core/              # 纯 Dart：会话、能力、凭据、配置、日志、生命周期
    lib/src/
      protocol/            # 由 agent_protocol 转发的稳定入口（不重复实现）
      session/             # AgentSession：连接、心跳、重连、任务分发、终态回报
      capabilities/        # CapabilityRegistry + 内置能力（tasks/runtime/plugin）
      credentials/         # CredentialStore 接口 + 文件/口令/环境实现
      config/              # AgentConfig 读写
      logging/             # AgentLogger 接口 + stderr/file 实现
      lifecycle/           # 单实例锁、退出码、健康快照
agent/                     # 纯 Dart CLI 宿主（现有目录变薄，只留 bin + deploy + host 胶水）
lib/                       # Flutter 宿主（主力端 + 可选分身 UI）
server/                    # Worker：控制面（名额能力）与派发校验
```

依赖方向只允许向下：

```
lib/ (Flutter)  ──►  agent_core  ──►  agent_protocol
agent/ (CLI)    ──►  agent_core  ──►  agent_protocol
```

守卫：

- `agent_core/pubspec.yaml` 不出现 flutter；单测扫描源码，出现 `package:flutter` / `dart:ui` 直接失败。
- core 不读 `AppConfig.instance`、不读 `Directory.current`，所有路径、时钟、环境由构造注入。
- Flutter 侧只允许 `lib/services/agent/` 适配层 import `agent_core`，页面层不直接依赖。

## 4. 核心 API（P1 已落地）

```dart
final class AgentSession {
  AgentSession({
    required AgentConfig config,
    required String token,
    required AgentCapabilities capabilities,
    required AgentLogger logger,
    AgentConfigStore? store,                  // 状态快照落盘，可空
    AgentConnectionFactory? connectionFactory, // 测试注入假连接
    DateTime Function()? clock,
  });

  Future<void> start();   // 建立连接并开始后台循环，立即返回
  Future<void> stop();    // 停止并等待收尾（状态落盘、事件关闭）
  Future<void> get done;  // 循环结束：stop 或认证失败
  Stream<AgentEvent> get events;
  AgentSnapshot snapshot();
  AgentTaskFeed get feed;
}

/// 连接抽象：生产实现是 AgentWsClient（重连、心跳、任务帧都在它里面）。
abstract interface class AgentConnection {
  bool get isConnected;
  Future<void> run();
  Future<void> stop();
  void sendFrame(Map<String, dynamic> frame);
}

/// 能力抽象 + 按平台裁剪的注册表（P2 已落地）。
abstract interface class AgentCapability {
  String get id;
  String get description;
  CapabilityRisk get risk; // read / write
  Map<String, dynamic> get schema;
  Set<AgentPlatform> get platforms;
  Future<String> execute(CapabilityContext ctx, Map<String, dynamic> args);
}

final class CapabilityRegistry {
  CapabilityRegistry({required AgentPlatform platform});
  void register(AgentCapability capability);
  AgentCapability? byId(String id);
  List<String> get actionIds;
  List<String> get writeActionIds;
  List<Map<String, dynamic>> get specs;
}
```

- **重连策略留在连接实现**：指数退避、认证失败停止、心跳节流仍在 `AgentWsClient`；session 只管状态机、事件、任务分发与收尾。
- **写操作确认放 core（P2/P3）**：确认帧走服务端（`bot_confirm_result`），不依赖 UI 弹窗；这样 Linux/macOS 无头都能执行白名单内的写动作。
- **事件模型**：`AgentConnected` / `AgentDisconnected(reason)` / `AgentAuthRejected(message)` / `AgentTaskReceived(task)` / `AgentTaskUpdated(record)`。

## 5. 能力模型

两层求交集，缺一不可：

1. **本机支持**：core 按平台注册的能力集（`platforms` 包含当前系统）。
2. **任务声明**：本次派发在设备名册里注明的能力。

规则：

- 能力声明包含 `id` / `风险级别` / JSON Schema / `platforms`；主终端界面按 `schema` 渲染参数说明，模型按 Schema 填参。
- 已接平台能力：`system.metrics`（Linux `/proc`，macOS `sysctl` + `vm_stat`），非 Linux/macOS 不注册。
- 待接（P3/P4）：`notify`（Linux `notify-send`，macOS `osascript`）、`app.invoke`（macOS `open`，Linux `xdg-open`）、`plugin.invoke`。
- 依赖桌面会话的能力（托盘、窗口、页面）不属于 `AgentCapability`，只存在于 UI 宿主，永远不进远程白名单。
- **（2026-12-11）名额能力勾选已退役**：不再有 `granted` 控制面，也不再有 `kSatelliteCapabilityIds`。执行端注册什么就上报什么，服务端只校验设备上报能力与 owner；写操作由名额 `approvalMode` 控制。

## 6. 凭据与接入

### 6.1 现状

- 主终端在「设置 → 云端服务 → 终端名额」建名额（label / platform / 连接方式），**名额里没有能力字段**。
- 主终端为名额生成 6 位一次性配对码（TTL 5 分钟），分身粘贴配对串，`POST /api/pair/claim` 原子绑定名额并创建终端，返回 `id/token/room/slotId`。
- 能力在分身本机配置（`bot_capability_settings`），白名单项启动时强制打开；主终端看不到也改不了。
- 轮换（已删除，P5）：服务端不再给在线 agent 推送新 Token；主终端「重新签发」只把新 Token 显示一次，用户在分身上手动更新或重新配对。

### 6.2 目标

- 主终端是控制面：名额 + 允许能力 + 凭据生命周期。
- 分身是执行面：拿到 `worker 地址 + 一次性码（或 token）` 后落盘、加密、常驻。
- 接入方式：**一次性配对码**（已确认）。主终端生成 6 位码 / 配对串，5 分钟有效、一次性；token 由服务端在 claim 时签发，屏幕上不出现长期 token。手动 token 模式本期不做。
- 无头端「密码」= 加密本地凭据的口令：`DOBUILDER_AGENT_PASSPHRASE` / `--passphrase-file` / systemd `LoadCredential`；PBKDF2-HMAC-SHA256 + AES-256-GCM（现有实现）。macOS 无头不依赖钥匙串，避免无人值守弹窗；钥匙串只给 GUI 宿主用。
- 凭据轮换：**删除推送通道**（已确认），只保留两种显式操作：
  - 吊销（revoke）：立即生效，分身停止接新任务；
  - 重新签发（reissue）：主终端显示一次新 token（或重新生成一次性码），分身手输 / 重新配对。
  - 服务端 `token_rotated` 推送、房间 DO 的 `/token/rotate` 与 `AgentWsClient.onTokenRotated` 已移除。

### 6.3 控制面接口（2026-12-11 退役）

- 名额能力勾选已删除：`terminal_slots.capabilities_json` 列保留但不再读写；`POST /api/terminals/slots` 忽略 `capabilities`，`GET .../slots` 不返回该字段。
- 派发校验只剩 `server_owner` → 设备 `supported` → `actionId`；`ready` 帧不再下发 `granted`。
- 原 `lib/services/chat/satellite_capability_catalog.dart` 已删除；能力改由执行端按运行时注册。

## 7. 长期运行

| 关注点 | Linux | macOS |
|---|---|---|
| 守护 | systemd unit（已有 `agent/deploy/dobuilder-agent.service`），`Restart=on-failure` | `agent/deploy/com.dobuilder.agent.plist` + `install-macos.sh`（LaunchAgent）；无登录服务器用 LaunchDaemon |
| 日志 | stderr → journald | `StandardOutPath` / `StandardErrorPath` 写文件 + 轮转 |
| 单实例 | core `AgentInstanceLock`（回环端口 47832） | 同一实现 |
| 退出 | SIGTERM → 停心跳、关连接、落状态；`TimeoutStopSec` | SIGTERM 同样 |
| 凭据 | `LoadCredential` / 口令文件 | 口令文件；可选钥匙串（仅 GUI） |
| 通知 | `notify-send`（适配器） | `osascript`（适配器） |
| 升级 | 替换二进制 + `systemctl restart` | 替换二进制 + `launchctl kickstart -k` |

- 心跳、退避、认证失败策略沿用现有实现，抽进 core 后由测试固定。
- 单实例：`AgentInstanceLock` 绑定回环端口 47832；已有实例时 `serve` 直接退出，systemd / launchd 不会因此反复拉起。
- macOS 的 CLI 默认配置目录是 `~/Library/Application Support/DoBuilderAgent`，与 Flutter 分身（`DoBuilder/agent`）分开：两者可能同机安装，凭据格式不同（钥匙串 vs 口令加密），不能共用 `config.json` / `credentials.json`。
- 健康快照：`status --json` 输出 `paired / connected / lastError / capabilities`，launchd/systemd 可据此做探活（后续可加本地 unix socket）。

## 8. UI 宿主（可选）

- `main_agent.dart` 解析 `--headless`：不调用 `runApp`，直接 `AgentSession.start()` 并等待退出信号；GUI 模式才挂 `AgentApp`。
- `AgentApp` 只消费 `AgentSession.events` 与 `snapshot()`，不再自己持有连接与执行逻辑；`AgentRuntime` 退化为「core + 页面服务」的适配层。
- 页面（工程 / 任务 / 应用 / 插件 / 云端）保留，其中「任务」「应用」「插件」改为读 core 快照；「云端」保留 `role=chat` 的 `ChatService`（聊天与历史是 UI 侧职责，不属于 agent 会话）。
- 托盘、窗口、系统通知在宿主层，core 不感知。
- 主力端的设备助手也改用同一个 core（现在 `RemoteBotAgent` 与 CLI 是两套执行实现，迁完后只剩一套）。

## 9. 迁移阶段

| 阶段 | 内容 | 验收 |
|---|---|---|
| P0 | 建 `packages/agent_protocol` + `packages/agent_core` 骨架；把协议、配置、凭据加密、日志从 `agent/` 搬过去；CLI 行为不变 | 32 个测试（协议 10 + 核心 22）全绿；CI 新增 `agent` job | 已完成 |
| P1 | 迁 session（WS 客户端、重连、任务分发、任务快照）；`agent/` 变薄 | 会话单测（连接/停止/认证失败/任务/断线）+ CLI 编译通过 | 已完成（27 核心测试 + 10 协议测试） |
| P2 | `CapabilityRegistry` + 能力接口 + 平台适配器；`system.metrics` 接 macOS | 平台裁剪正确；macOS 指标可采样；未知能力被拒 | 已完成（notify / app.invoke 留到 P3/P4） |
| P3 | Flutter 分身接入 core（删 `RemoteBotAgent` 的 `role=agent` 路径）；`--headless` | 分身 UI 功能不回退；macOS `--headless` 无窗口常驻 |
| P4 | 控制面：名额能力配置 + `ready.granted` + 派发校验 | 主终端改能力后，分身侧立即生效；越权派发被拒 | 已完成（服务端强制校验 + 主终端配置；客户端裁剪留 P3） |
| P5 | 删掉轮换推送，保留吊销 + 重新签发（新 Token 只显示一次） | 服务端无 `token_rotated`；主机房不再有推送通道；重签后旧 Token 立即失效 | 已完成 |
| P6 | macOS launchd 与 Linux systemd 验收 | 脚本、plist、`doctor`/`status --json` 已备；常驻 72h、重启拉起、断网恢复、吊销演练在 Mac 上实机验收 | 脚本/文档已完成，实机验收待 Mac |

每个阶段单独提交，根包 `./tool/check.ps1` 与新增的 core/agent 门禁都必须绿。

## 10. 测试与门禁

- core 全部纯 Dart 单测；`test/support/fake_chat_server.dart` 迁到 `packages/agent_protocol/test/support/` 或 core 测试内复用。
- 反向依赖测试：core 源码出现 `package:flutter`、`dart:ui`、`AppConfig.instance` 即失败。
- 端到端：同机起 fake worker，CLI `serve` 收任务、回结果。
- CI：新增 `agent` job（`dart format --set-exit-if-changed`、`dart analyze`、`dart test`，ubuntu-latest）；Linux 二进制构建单独 job；macOS 构建在 Mac 上手动验收。
- 根包 `flutter test` 继续覆盖 Flutter 宿主。

## 11. 已确认决策（2026-12-10）

1. 接入与凭据形态：**一次性配对码**（A）。
2. 轮换凭据：**删推送，保留吊销 + 重签**（B）。
3. macOS 无头形态：**纯 Dart CLI + launchd**（A）。

下一步从 §9 的 P0 开始：先搬包、CLI 行为不变，再逐阶段替换实现。
