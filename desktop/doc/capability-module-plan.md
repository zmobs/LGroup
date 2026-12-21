# 能力模块方案（Capability Module）

> 命名：这套能力契约对外叫 **cube**（能力魔方）。代码、包名与类型名保持现状
> （`packages/capability_core`、`Capability*`），本期只记录命名，不做重命名。
> 状态：已完成（P0–P6，含已列例外：`notify` 语义差异、`app.*` / `plugin.invoke` 动态描述待拆分、主力端导出入口；2026-12-14）
> 目标：把系统 / 内置 / 应用 / 插件 / 原生能力收敛成一个纯 Dart 能力模块；CLI、QuickJS、远程任务、Flutter 共用同一份描述符与执行器；能力文档从描述符一键生成，供人和 LLM 阅读。
> 关联：[agent-host-api.md](./agent-host-api.md)、[satellite-cli-first-consolidation.md](./satellite-cli-first-consolidation.md)、[agent-deploy.md](./agent-deploy.md)、[dual-artifact-design.md](./dual-artifact-design.md)。
> 2026-12-14 增补：提醒 / 任务中心 / 数据看点这三个内置模块的 canonical 能力
> （`builtin.tasks.records`、`builtin.reminder.*`、`builtin.dashboard.snapshot`）由
> `packages/module_core` 统一组装描述符；agent 与 Flutter 只注入 backends。数据方向是
> 「纯 Dart 内核为唯一数据面，CLI 与 UI 都是前端」，UI 不 spawn CLI；任务写与实时采集
> 仍在主力端。详见 [architecture.md](./architecture.md#数据看点提醒工具与实时面板)。

## 0. 结论

1. 能力模块不是一个 god class，而是「描述符目录 + 注册表 + 策略/可用性 + 执行器 + 审计 + 会话」的组合；每个进程一个实例，不跨进程共享单例。
2. 五个命名空间：`os.*` / `builtin.*` / `app.*` / `plugin.*` / `native.*`。对外可以按「系统 / 内置 / 原生」三组展示，内部按五类管理，因为可用性门控不同。
3. 暴露面不是两个，而是四个：`cli` / `script` / `remote` / `ui`；每个能力逐项声明，不再用一个 `scriptable` 布尔。
4. **文档是一等交付物**：描述符自带 `summary` / `description` / `params` / `examples` / `errors` / `availability`；`cap docs` 一键生成 Markdown、LLM tools JSON、MCP tools JSON；CI 用 `--check` 防漂移。
5. 兼容优先：保留现有 chat 能力 ID（`system.power` 等）作为别名；新 canonical ID 用命名空间；先适配现有服务端与 Flutter，再逐步收口。

## 1. 现状与问题

### 1.1 已经对的部分

- `HostApiOp` 已经是「能力只实现一次」的雏形：平台、权限、风险、参数 Schema、`scriptable`、`scriptPath` 都在一处声明（[host_api.dart](../agent/lib/src/host_api/host_api.dart)）。
- `HostApiCapability` 把 `system.power` 这类聊天能力映射到 `os.power.*` op；`hostApiCapabilities` 再包装成 `AgentCapability`（[host_api_capabilities.dart](../agent/lib/src/host_api/host_api_capabilities.dart)）。
- `buildSystemHostApis` 是一个工厂，`serve` 与 `runtime_exec` 共用同一份定义（[system_ops.dart](../agent/lib/src/host_api/system_ops.dart)、[runtime_exec.dart](../agent/bin/runtime_exec.dart)）。
- `runtime_prelude` 已经从 `scriptableOps` 生成脚本侧 `app.os.*`，不是手写清单（[runtime_prelude.dart](../agent/lib/src/runtime/runtime_prelude.dart)）。
- `packages/app_core` 共享了平台命令构造（关机/重启/锁屏等），Flutter 与 daemon 不各写一套。

### 1.2 还不够的部分

| 问题 | 现状 | 后果 |
|---|---|---|
| 只有 daemon 用注册表 | Flutter 是 `BotCapabilities` + `SystemPowerController` 另一套 | 同一能力两份 spec，主终端看到的能力取决于哪条路径在跑 |
| 命名空间缺失 | 只有 `os.*` 一类；app/plugin/project 各自为政 | 无法按来源做可用性/信任分级 |
| 暴露面太粗 | 只有 `scriptable: bool`，且当前仅 `os.info` | 「CLI 和 QuickJS 都能用」实际上只覆盖一个只读 op |
| 可用性缺失 | 插件是否安装、应用是否安装、平台是否支持，散在各处 | CLI/LLM 看不到「为什么不可用」 |
| CLI 无直接入口 | 只能 `ctl capabilities.invoke` 经 daemon | 一次性调用、脚本化运维不方便 |
| 文档靠手写 | `doc/agent-host-api.md` 的能力对照表人工维护 | 已经出现 `system.clipboard.*` 只有 daemon、`backup.status` 只有 Flutter 这类漂移 |
| 内置能力缺席 | 截图只在 Flutter（`lib/services/screen_capture_service.dart`）；二维码曾只在 Flutter 页面（已迁为 bundle + 宿主 `qr.generate`） | daemon/CLI/QuickJS 看不到这些能力 |

## 2. 目标模型

### 2.1 分层

```text
packages/capability_core/         纯 Dart：描述符、Spec、注册表、策略、可用性、结果、文档渲染
        ▲                  ▲
        │                  │
agent/lib/src/capability/   lib/services/capability/
  daemon 宿主                  Flutter 宿主
  os/native/plugin/app 执行器   本机确认、UI 会话、页面
  审计、会话、控制面适配        能力页、文档导出
```

- `capability_core` 不 import Flutter、不 import 主工程 `lib/`，与 `app_core` / `plugin_core` 同一条纯 Dart 约束。
- 具体执行器留在各宿主：daemon 用 `Process.run` / 平台 API，Flutter 用本地确认 + UI 会话；共享的是**描述符和策略**，不是进程内单例。
- `fs.*` / `exec.*` / `project.*` / `git.*` 继续留在 `RuntimeEngine`：它们依赖路径 jail、工作区、改动快照等运行时上下文，不强行塞进通用能力注册表；需要时通过 `CapabilitySource.runtime` 适配。

### 2.2 命名空间

| 命名空间 | 例子 | 可用性由什么决定 | 信任级别 |
|---|---|---|---|
| `os.*` | `os.power.shutdown`、`os.input.type`、`os.clipboard.read`、`os.notify`、`os.open_url`、`os.info` | 平台、OS 权限、本机策略 | system |
| `builtin.*` | `builtin.qr.generate`、`builtin.text.*`、`builtin.file.*` | DoBuilder 版本、平台 | firstParty |
| `app.*` | `app.status`、`app.open`、`app.launch` | 应用目录、是否安装、平台 | firstParty |
| `plugin.*` | `plugin.logs.tail`、`plugin.network.public_ip`、未来 `plugin.<id>.<action>` | 是否安装、manifest、平台、版本兼容 | thirdParty |
| `native.*` | `native.screen.capture`、`native.window.*`、`native.keyboard.hook`、`native.session.*` | OS 权限、是否有桌面会话、原生库 | system/native |

对外展示可以合并成三组：

- **系统**：`os.*`
- **内置**：`builtin.*` + `app.*` + `plugin.*`
- **原生**：`native.*`

这样既保留你最初的三组直觉，又让内部可用性/信任模型不混在一起。

### 2.3 描述符与 Spec

运行期对象和能力文档要分开：`CapabilityDescriptor` 带执行器，`CapabilitySpec` 是可序列化的元数据（走网络、写文档、给 LLM）。

```dart
enum CapabilityNamespace { os, builtin, app, plugin, native }
enum CapabilityTrust { system, firstParty, thirdParty }
enum CapabilityRisk { standard, sensitive, destructive }
enum CapabilityExposure { cli, script, remote, ui }

class CapabilitySpec {
  final String id;                    // os.power.shutdown
  final CapabilityNamespace namespace;
  final CapabilityTrust trust;
  final String title;
  final String summary;               // <= 160 字，给 LLM/列表
  final String description;           // 完整说明，给人和文档
  final Map<String, dynamic> parameters;   // JSON Schema
  final Map<String, dynamic>? resultSchema;
  final List<CapabilityExample> examples;
  final List<String> errors;          // unsupported_platform / permission_missing / ...
  final Set<String> platforms;        // 空集 = 全部
  final Set<String> permissions;      // screen-recording / accessibility / ...
  final CapabilityRisk risk;
  final bool write;
  final bool requiresDesktopSession;
  final bool stateful;
  final Set<CapabilityExposure> exposures;
  final ApprovalPolicy approval;
  final String version;
  final List<String> aliases;         // system.power
  final String toolName;              // os_power_shutdown（函数调用名）
}

class CapabilityDescriptor {
  final CapabilitySpec spec;
  final Future<CapabilityResult> Function(
    CapabilityContext context,
    Map<String, dynamic> args,
  ) run;
}
```

`CapabilityExample` 至少包含：

```dart
class CapabilityExample {
  final String title;
  final Map<String, dynamic> args;
  final String? cli;      // dobuilder-agent cap invoke ...
  final String? script;   // await app.os.info()
  final String? note;
}
```

要求：`summary` 不超过 160 字；非空参数的例子必须通过 Schema 校验；`toolName` 全局唯一，冲突时自动加 namespace 前缀。

### 2.4 结果与错误

统一返回：

```dart
class CapabilityResult {
  final bool ok;
  final String code;      // ok / unsupported_platform / not_installed / permission_missing / ...
  final String message;   // 面向人的一句话
  final Object? data;     // 结构化结果
  final Map<String, Object?> meta; // command / scheduledAt / cancellable / auditId
}
```

错误码至少覆盖：

`ok`、`invalid_arguments`、`unsupported_platform`、`not_installed`、`incompatible`、`permission_missing`、`no_desktop_session`、`disabled_by_policy`、`daemon_required`、`denied`、`timeout`、`failed`。

### 2.5 暴露与审批

| exposure | 谁在用 | 默认范围 | 审批 |
|---|---|---|---|
| `cli` | `dobuilder-agent cap ...` | 当前终端可用能力 | 写/破坏性操作必须 `--confirmed` 或交互确认 |
| `script` | QuickJS sidecar | 只读子集；写操作需 token | `ApprovalPolicy.token` |
| `remote` | `role=agent` 任务、控制面 | 按终端名额 allowlist | 服务端审批 |
| `ui` | Flutter | 当前终端可用能力 | 本机弹窗确认 |

`approval` 枚举：`none` / `local` / `server` / `token` / `localOrServer`。

规则：

- 电源、剪贴板、打开网址、原生 API 默认不进 `script`。
- `plugin.*` 的写动作默认只进 `cli` / `remote`，不进 `script`。
- `native.*` 默认只进 `cli` / `ui`，`remote` 要显式白名单；`script` 默认关闭。
- `os.info`、`app.status`、`plugin.logs.tail` 这类只读能力可以同时进 `cli` / `script` / `remote`。

### 2.6 可用性

```dart
class CapabilityAvailability {
  final bool available;
  final String reason;  // unsupported_platform / not_installed / incompatible / ...
  final String? hint;   // 「去插件市场安装」「在系统设置里授予屏幕录制权限」
}
```

`CapabilityHost.availability(id, environment)` 的输入：

- `platform`（windows / macos / linux）
- `installedPlugins` / `pluginVersions`
- `installedApps`
- `permissions`（屏幕录制、辅助功能等）
- `desktopSession`（是否有桌面会话）
- `policy`（本机开关、终端名额）
- `daemonPresent`

输出会用在：

- `cap list` / `cap docs`：显示可用/不可用与原因；
- QuickJS prelude：只生成 `available && exposures.contains(script)` 的 API；
- 远程 spec：只上报可用能力，或带 `available: false` 让主终端解释；
- Flutter 能力页：灰色显示并给出修复建议。

### 2.7 有状态能力

`stateful: true` 的能力（交互式截图、插件会话、原生句柄、应用会话）由宿主维护 `CapabilitySession`：

- daemon 持有会话注册表，按 `sessionId` 管理 start/status/stop；
- CLI 一次性进程只允许 `stateless` 能力；有状态能力返回 `daemon_required`；
- QuickJS 只暴露 `start/status/stop` 三件套，或直接不暴露；
- 远程任务只在明确支持会话时投递。

### 2.8 宿主与传输

```text
CapabilityHost
├─ CapabilityRegistry     // descriptor / spec / availability
├─ CapabilityPolicy       // 平台、权限、暴露、审批
├─ CapabilityAudit        // caller / terminalId / requestId / 结果 / 耗时
├─ CapabilitySessions     // 有状态能力
└─ CapabilityTransports   // CLI stdio / control socket / WS remote / QuickJS bridge / UI
```

每个进程创建一个 Host；daemon 是唯一持有有状态能力的宿主。CLI 本地模式只构建 `stateless` 子集。

## 3. 文档生成（重点）

### 3.1 文档即代码

能力文档不再手写。每个 `CapabilitySpec` 自带文档字段，生成器只负责排版：

- `summary`：一句话，给列表/LLM；
- `description`：完整说明，给人；
- `parameters`：JSON Schema，同时生成参数表；
- `examples`：至少一个 CLI 或 script 例子；
- `errors`：可能返回的错误码；
- `availability`：运行期注入，说明「这台终端能不能用」。

`doc/agent-host-api.md` 的能力对照表后续由 `cap docs` 生成或校验，不再人工维护。

### 3.2 输出格式

```bash
# 人读的 Markdown
dobuilder-agent cap docs --format md --out doc/capabilities.generated.md

# LLM 函数调用 / tools
dobuilder-agent cap docs --format llm --out .well-known/capabilities.tools.json

# MCP tools
dobuilder-agent cap docs --format mcp --out .well-known/capabilities.mcp.json

# 原始目录（调试/集成）
dobuilder-agent cap docs --format json --out .well-known/capabilities.json

# 只列可用能力；默认带「不可用及原因」
dobuilder-agent cap docs --format md --available-only

# CI 防漂移：生成结果与仓库文件不一致就失败
dobuilder-agent cap docs --format md --check
```

- 默认从**运行中的终端**取可用性；`--catalog-only` 只输出静态目录，忽略本机安装/权限，适合 CI 生成参考文档。
- 排序稳定：先按 namespace，再按 id；`--check` 不写时间戳。
- `--redact` 默认开启：不输出本机路径、token、主机名等运行期信息。

### 3.3 人读文档结构

生成的 Markdown 固定为：

1. **终端信息**：终端名、平台、Agent 构建标签、生成时间、当前模式（daemon / 内嵌）。
2. **能力矩阵**：namespace × exposure × 可用性。
3. **分组详情**：每个能力一节，包含：
   - 标题 + id + 别名；
   - `summary` / `description`；
   - 参数表（由 JSON Schema 生成）；
   - 示例（CLI / JS，可直接复制）；
   - 返回结果与错误码；
   - 审批、权限、平台、风险；
   - 可用性（不可用时给原因和修复建议）。
4. **不可用能力**：单独一节，说明 `not_installed` / `incompatible` / `permission_missing` 等。
5. **安全说明**：写操作、原生 API、插件来源的注意事项。
6. **附录**：LLM tools JSON / MCP JSON 的可折叠块。

### 3.4 LLM 文档结构

LLM 不需要完整 Markdown，需要紧凑、可校验的工具定义：

```json
{
  "terminal": {
    "label": "办公室 Mac",
    "platform": "macos",
    "agentVersion": "0.1.0+abc1234.20261214",
    "mode": "daemon"
  },
  "tools": [
    {
      "name": "os_power_shutdown",
      "description": "安排这台设备在指定延迟后关机；可用 cancel 撤销（macOS 除外）。写操作，必须确认。",
      "input_schema": { "type": "object", "properties": { "...": {} } },
      "annotations": {
        "canonicalId": "os.power.shutdown",
        "namespace": "os",
        "write": true,
        "risk": "destructive",
        "approval": "confirm",
        "exposures": ["cli", "remote"]
      },
      "examples": [
        { "args": { "action": "shutdown", "delaySeconds": 60 } }
      ]
    }
  ],
  "unavailable": [
    { "id": "native.screen.capture", "reason": "permission_missing",
      "hint": "在系统设置里授予屏幕录制权限" }
  ]
}
```

要求：

- `name` 用 `toolName`，全局唯一；canonical id 放在 `annotations`。
- `description` 用 `summary` + 关键约束，不直接拼完整 Markdown。
- 每个工具最多一个最常用示例，避免 token 膨胀。
- 第三方插件描述要标记 `trust: thirdParty`，生成时转义/限长，防止把插件文案当成系统指令。
- 另生成一份 `capabilities.prompt.md`：给模型的使用规则（优先只读、破坏性操作先确认、不要编造 id、不可用能力不要尝试）。

### 3.5 一键生成入口

- **CLI**：`dobuilder-agent cap docs ...`，支持 stdout / `--out` / `--check`。
- **Flutter**：能力页 / 设置页加「导出能力文档」按钮，可选「Markdown / 给 LLM 的 tools JSON / MCP JSON」，支持复制和保存。
- **控制面**：`capabilities.catalog` 返回完整 `CapabilitySpec` + `availability`，UI/CLI 用同一份 `capability_core` 渲染；避免每个前端各写一套文档格式。
- **MCP**：`mcp` 命令的工具清单从同一份 catalog 生成，`cap docs --format mcp` 供外部 Agent 使用。
- **CI**：`cap docs --format md --catalog-only --check` 校验仓库里的参考文档；`doc/capabilities.generated.md` 由 CI 重新生成并 diff。

### 3.6 文档质量门禁

- 每个 `CapabilitySpec` 必须有非空 `summary`、`description`、`errors`；有参数的能力至少一个 `example`。
- `summary` ≤ 160 字；`description` ≤ 1200 字；示例参数必须通过 Schema 校验。
- 生成的 Markdown / JSON 必须确定性排序；`--check` 在 CI 中失败即视为文档漂移。
- 每个能力至少一个 CLI 或 script 示例；有写操作的能力必须写清审批方式。
- 文档里不得出现本机绝对路径、token、主机名（除非 `--include-host` 显式开启）。
- Golden 测试：固定 registry + 固定 availability → 稳定的 Markdown / LLM JSON 快照。

### 3.7 示例：描述符到文档

```dart
CapabilityDescriptor(
  spec: CapabilitySpec(
    id: 'os.power.shutdown',
    namespace: CapabilityNamespace.os,
    trust: CapabilityTrust.system,
    title: '关机',
    summary: '安排这台设备在指定延迟后关机；Windows/Linux 可用 cancel 撤销，macOS 不可撤销。',
    description:
        '调用系统关机命令。延迟 5~600 秒，默认 5 秒；'
        '执行前必须由本机或服务端确认。',
    parameters: { /* JSON Schema */ },
    examples: [
      CapabilityExample(
        title: '60 秒后关机',
        args: {'action': 'shutdown', 'delaySeconds': 60},
        cli: 'dobuilder-agent cap invoke os.power.shutdown '
            '--args \'{"action":"shutdown","delaySeconds":60}\' --confirmed',
      ),
    ],
    errors: ['unsupported_platform', 'permission_missing', 'denied', 'failed'],
    platforms: {'windows', 'macos', 'linux'},
    permissions: {'os.power'},
    risk: CapabilityRisk.destructive,
    write: true,
    exposures: {CapabilityExposure.cli, CapabilityExposure.remote},
    approval: ApprovalPolicy.localOrServer,
    toolName: 'os_power_shutdown',
  ),
  run: (context, args) => ...,
)
```

生成 Markdown：

````md
### os.power.shutdown — 关机

安排这台设备在指定延迟后关机；Windows/Linux 可用 cancel 撤销，macOS 不可撤销。

- 平台：windows / macos / linux
- 风险：destructive；写操作
- 审批：本机或服务端确认
- 暴露：cli / remote
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| action | string | 是 | shutdown / restart / lock / logout / cancel |
| delaySeconds | integer | 否 | 5~600，默认 5 |

示例：
```bash
dobuilder-agent cap invoke os.power.shutdown \
  --args '{"action":"shutdown","delaySeconds":60}' --confirmed
```
````

## 4. 与现有代码的映射

| 现状 | 目标 | 处理 |
|---|---|---|
| `HostApiOp` | `CapabilitySpec` + `CapabilityDescriptor` | P0 加适配器，保留旧类型 |
| `HostApiRegistry` | `CapabilityRegistry` | P0/P1 适配 |
| `HostApiCapability` | `system.power` 等 chat 别名 | P1 用 composite alias 保留 |
| `AgentCapability` | 包装成 descriptor 的适配器 | P0 |
| `appCapabilities()` | `app.*` descriptor | P3 |
| `PluginActionSpec` | `plugin.*` descriptor | P3 |
| `BotCapabilities._BotAction` | Flutter 侧适配器 | P5 |
| `SystemPowerController` | `os.power.*` 的 Flutter handler | P5 或保留为确认层 |
| `runtime_engine` 的 `fs/exec/project/git` | 保持 runtime host API | 非目标，不强行迁入 |
| `screen_capture_service.dart` | `native.screen.capture` 的 UI 会话 | P4 |
| `plugins/official/com.dobuilder.qr_code/` | `builtin.qr.generate` 的声明式插件 UI（已迁出 Dart 页面） | 已完成 |

### 4.1 ID 迁移

| 旧 ID（必须保留） | 新 canonical ID | 别名策略 |
|---|---|---|
| `system.power` | `os.power.shutdown/restart/lock/logout/cancel` | `system.power` 作为 chat 复合别名 |
| `system.open_url` | `os.open_url` | 旧 ID 别名 |
| `system.clipboard.read/write` | `os.clipboard.read/write` | 旧 ID 别名 |
| `device.info` | `os.info` | `device.info` 别名 |
| `notify` | `os.notify` | 旧 ID 别名 |
| `system.input` | `os.input.type` / `os.input.key` | 旧 ID 映射到 type |
| `app.status/open/launch` | `app.*` | 保持不变 |
| `plugin.invoke` | `plugin.<id>.<action>` | `plugin.invoke` 作为复合别名 |
| 截图 | `native.screen.capture` | 无旧 ID |
| 二维码 | `builtin.qr.generate` | 无旧 ID |

原则：**服务端和 Flutter 现有调用不能断**；新 CLI/QuickJS 只用 canonical ID；旧 ID 至少保留一个发布周期。

## 5. 分阶段实施

### P0：契约与文档骨架（不改行为）

- 新增 `packages/capability_core`：`CapabilitySpec`、`CapabilityDescriptor`、`CapabilityRegistry`、`CapabilityHost`、`CapabilityResult`、`CapabilityAvailability`、`CapabilityContext`、`CapabilityDocRenderer`。
- 加 `HostApiOp` / `HostApiCapability` / `AgentCapability` 的适配器；现有 `serve` / `runtime_exec` 行为不变。
- 加文档渲染器：Markdown / LLM tools / MCP tools / JSON；固定 registry 的 golden 测试。
- 门禁：新包 `dart format` / `analyze` / `test`；`no_flutter_import_test`；接入 `tool/check.ps1` 与 CI job `capability_core`。

验收：现有 `agent`、`app_core`、`plugin_core`、Flutter 测试全绿；`cap docs` 还没接 CLI，但渲染器有 golden。

### P1：`os.*` 命名空间 + CLI + 文档命令

- 把 `system_ops.dart` 的 op 映射成 `os.*` descriptors；`system.power` 作为 chat 复合能力保留（不挂到单个 canonical id）。
- 新增 `dobuilder-agent cap list / describe / invoke / docs`。
- `cap invoke`：daemon 在跑就走控制面；没有 daemon 时本地 Host 只允许 `stateless`；写/破坏性能力必须 `--confirmed`。
- 控制面增加 `capabilities.catalog`（spec + availability）；`capabilities.list` 保持兼容。
- 生成 `doc/capabilities.generated.md`（`--catalog-only`）并接入 CI `--check`。
- 测试：`cap list` / `cap invoke os.power.shutdown` / 未确认拒绝 / 平台过滤 / 文档 golden。

验收：`system.power` 行为不变；`cap` 与 `ctl capabilities.invoke` 结果一致；文档可从 CLI 一键生成。

状态：已完成（2026-12-14）。`cap list/describe/invoke/docs` 已接 CLI，`capabilities.catalog` 已进控制面，`doc/capabilities.generated.md` 由 `cap docs --catalog-only` 生成并接入 `tool/check.ps1` 与 CI `--check`。

### P2：QuickJS 暴露

- `runtime_prelude` 从 `CapabilitySpec.exposures.contains(script)` 生成；移除 `scriptable` 的语义依赖（保留兼容字段）。
- sidecar 通过 `capabilities.catalog` 或共享 `capability_core` 构建 registry；`sendMessage('host', ...)` 统一走 `CapabilityHost.invoke`。
- 只读能力（`os.info`、`app.status`、`plugin.logs.tail`）进脚本；电源/剪贴板/原生默认不进。
- 写操作如需进脚本，使用 `ApprovalPolicy.token`，由 `runtime.run` 请求携带 token；没有 token 直接拒绝。
- 文档里为脚本能力生成 `script` 示例；`cap docs --format llm` 标注 `scriptable`。

验收：prelude 只包含允许的 op；脚本调用 `app.os.info()` 正常；`app.os.power.*` 不存在；token 缺失时写操作拒绝。

状态：已完成（2026-12-14）。脚本暴露面改由能力描述符的 `exposures.script` + `scriptPath` 决定，旧的 `scriptable` 布尔降级为兼容字段；prelude 与运行时分发统一走 `CapabilityHost.invoke`；写操作进脚本时审批方式为 `ApprovalPolicy.token`，缺 `writeOps` 令牌直接拒绝；文档为脚本能力生成 `script` 示例，`cap docs --format llm/mcp` 的 `annotations` 带 `scriptable`；另加 `cap docs --format prompt` 生成 `doc/capabilities.prompt.md`（模型使用规则），与主文档一起进 CI `--check`。

### P3：`app.*` / `plugin.*`

- `app.status/open/launch` 包成 `app.*` descriptors；可用性来自 `app_core` 的安装检测。
- `plugin.*` 从 `plugin_core` 的 manifest/action 声明生成；可用性 = 已安装 + 平台/版本兼容 + 动作允许。
- 统一 Flutter `PluginCatalog` 与 daemon `buildDaemonPluginActions` 的 action 契约；执行器按宿主绑定。
- `plugin.invoke` 保留复合别名；`app.invoke` 仍按 B 决策只给 UI（`exposures: {ui}` 或 `remote` 按现状）。
- 文档为每个插件动作生成「安装/兼容/权限」说明。

验收：同一插件动作在 Flutter 与 daemon 的 spec 一致；未安装/不兼容时 `available: false` 且原因正确；`cap list` 能看到插件能力。

状态：已完成（2026-12-14）。`app.status` / `app.open` / `app.launch` 与 `plugin.<插件>.<动作>`（如 `plugin.logs.tail`）进入 canonical 目录：应用目录来自 `app_core`，插件动作来自 daemon 的动作注册表；插件动作元数据改走 `plugin_core` 的共享契约 `PluginActionDescriptor`，Flutter 侧同一份契约产出 `descriptor`，两端不再各写一份。可用性：插件动作按角色 / 平台兼容性判为 `incompatible` 并给修复建议，`app.*` 按应用目录的 launchable 声明判定。只读的 `app.status` 与插件只读动作进脚本，写动作不进；`plugin.invoke` 作为复合别名保留。

### P4：`builtin.*` / `native.*`

- 二维码：抽到纯 Dart 的 `builtin.qr.generate`（PNG bytes/path），Flutter 页面只做预览和保存。
- 截图：`native.screen.capture` 的 headless 实现（Windows GDI / macOS `screencapture` / Linux grim/spectacle），声明 `requiresDesktopSession` 与屏幕录制权限；Flutter 的选区浮层保留为 `ui` 会话。
- 为有状态能力加 `CapabilitySession`：start/status/stop；CLI 本地模式拒绝 `stateful`。
- 文档生成原生能力的权限/平台/桌面会话说明。

验收：二维码在 CLI/QuickJS/Flutter 都能生成；截图在 macOS 有权限时可用，headless Linux 返回 `no_desktop_session`；CLI 本地调用有状态能力返回 `daemon_required`。

状态：已完成（2026-12-14）。二维码：`builtin.qr.generate` 是纯 Dart 能力（`qr` 编码 + 自带最小 PNG 编码器，灰度 8 位），只读、不落盘、不联网，CLI / QuickJS（`app.qr.generate()`）/ 远程都能生成，返回 base64 字节、尺寸与模块数；Flutter 侧已由随包分发插件 `com.dobuilder.qr_code` 通过宿主 `qr.generate` 复用同一份实现（原 `qr_code_page.dart` 已删除）。截图：`native.screen.capture` 是 headless 实现（Windows 走 PowerShell + GDI `CopyFromScreen`、macOS 走 `/usr/sbin/screencapture`、Linux 依次尝试 `grim` / `spectacle` / `gnome-screenshot`），支持整屏 / 指定显示器 / 区域、可落盘，声明 `requiresDesktopSession` 与 `screen-recording` 权限（macOS 用 `CGPreflightScreenCaptureAccess` 探测），`cli` / `remote` / `ui` 暴露，敏感只读 + 本机确认，不进脚本。有状态会话：`capability_core` 新增 `CapabilitySession` / `CapabilitySessions` / `CapabilitySessionHandler`，宿主提供 `startSession / sessionStatus / stopSession / listSessions / closeSessions`，控制面新增 `capabilities.session.start|status|stop|list`，CLI 新增 `cap session ...`；`native.screen.capture.interactive` 是首个有状态能力（macOS 交互选区截图），支持平台上 CLI 本地模式返回 `daemon_required`（其它平台先按 `unsupported_platform` 判），直接 `cap invoke` 返回 `session_required`。文档新增「会话与有状态能力」「原生能力与权限」两节，并把权限名转成中文修复建议。

### P5：Flutter 收口

- `BotCapabilities` 的 spec 从 `capability_core` 生成；描述/参数/平台不再手写。
- `SystemPowerController` 保留为 `os.power.*` 的确认/执行适配器，或直接换成 `CapabilityHost` handler。
- 能力页加「导出能力文档」按钮：Markdown / LLM tools / MCP JSON，支持复制/保存。
- 加 parity 测试：同一 id 在 daemon 与 Flutter 的 `CapabilitySpec` 必须一致（id/description/write/risk/parameters/platforms/exposures）。
- 不改变 B 决策：`app.invoke` 仍在 UI 侧。

验收：`BotCapabilities.specs` 与 daemon `capabilities.catalog` 对共享 id 一致；UI 能一键导出文档；现有聊天派发不受影响。

状态：已完成（2026-12-14，含已列例外）。

- 共享 spec：`capability_core` 新增 `kSharedCapabilitySpecs`（`lib/src/shared_capability_specs.dart`）作为**聊天能力 spec 唯一真源**，目前覆盖 13 个 id：`device.info` / `system.power` / `system.open_url` / `system.clipboard.*` / `system.input` / `notify` / `system.metrics` / `device.runtime.status` / `project.list` / `git.status` / `tasks.list` / `reminder.create`；daemon 的 `system_ops.dart`、`project_capability.dart`、`capabilities.dart`、`reminder_capability.dart` 与 Flutter `BotCapabilities` 都从这里取值；`SystemPowerController` 保持执行器不变，只让 spec 同源。新增双向 parity 测试：`agent/test/capability_shared_specs_test.dart`（用 `buildCliCapabilities` 比对 daemon 上报）与根包 `test/bot_capabilities_test.dart`（Flutter 上报），改描述/参数任一端都会红。
- 能力文档导出：分身控制台「本机能力」弹窗加「导出文档」按钮（`lib/widgets/agent_capability_dialog.dart` → `capability_doc_dialog.dart`），从控制面 `capabilities.catalog` 还原 `CapabilitySpec`（新增 `CapabilitySpec.fromJson` / `CapabilityAvailability.fromJson`），用同一份 `CapabilityDocRenderer` 渲染 Markdown / LLM tools / MCP / JSON / 使用规则，支持复制与保存；`agent_runtime` / `agent_daemon_bridge` 增加 `capabilityCatalog()`。
- 二维码接线：编码器下沉到新的纯 Dart 包 `packages/builtin_core`（`generateQrPng` + 最小 PNG 编码器），daemon 的 `builtin.qr.generate` 与 Flutter 插件动作（原 `qr_code_page.dart`，现已迁为 `plugins/official/com.dobuilder.qr_code/`）调用同一份实现；包门禁进 `tool/check.ps1` 与 CI `builtin_core` job。
- 未完成：`notify` 同名但语义不同（daemon 系统通知 / Flutter 应用内通知），暂列例外；`descriptorFromAgentCapability`（`agent/lib/src/capability/capability_adapters.dart`）已写好但尚未接线，聊天能力（`diary.*` / `music.*` ...）还没投影进 `capabilities.catalog`；`system.clipboard.*` / `system.input` 目前只有 daemon 侧实现（共享 spec 已注明单向）；`app.*` 与 `plugin.invoke` 仍是动态描述（参数枚举来自 `app_core` / `plugin_core` 的共享目录，但描述模板与参数构造各写一份），需要先定「静态骨架 + 动态枚举」的拆分方式再收口；`diary.*` / `music.*` 两端 id 不一致（Flutter 是 `diary.read`，daemon 是 `diary.*` 细分），不属于同 id parity 范围；主力端（非分身控制台）仍没有导出入口。

### P6：文档与门禁

- 更新 `AGENTS.md`、`doc/agent-host-api.md`、`doc/README.md`。
- CI 新增 `capability_core` job；`tool/check.ps1` 加包门禁。
- `cap docs --check` 接入 CI；参考文档 `doc/capabilities.generated.md` 随代码更新。
- 发布说明标注新 CLI 与文档入口。

状态：已完成（2026-12-14）。`AGENTS.md` 已补能力模块约定（共享 spec 位置、有状态会话、`cap docs --check` 门禁、`builtin_core` 分包），`doc/README.md` 已登记本方案与生成的参考文档，`doc/agent-host-api.md` 已在 P4 时更新；`capability_core` / `builtin_core` job 与 `cap docs --check` 已接入 CI 与 `tool/check.ps1`；发布说明见文末 §9 草案（仓库没有独立的 changelog 文件，正式发布以 tag 与提交信息为准）。

### P7：文件沙盒能力域（`sandbox.*`）

- 新增命名空间 `CapabilityNamespace.sandbox`（文档标签「沙盒」），与 `os.*` 的系统
  操作分开：沙盒是受控文件区，不是系统 API。
- 6 个 op：`sandbox.file.write|append|read|list|stat|delete`，脚本入口
  `app.sandbox.file.*`；根目录 `<实例目录>/sandbox/{temp,persist}/`。
- 暴露面显式声明为 cli / script / ui（**不含 remote**）；写操作审批用
  `localOrServer`，让 CLI `--confirmed` 与脚本 `writeOps` 都能走通。
  `HostApiOp` 为此新增 `exposures` / `approval` 覆盖字段，默认规则不变。
- 限额与清理在 `agent/lib/src/sandbox/sandbox_store.dart`：路径 jail（拒绝绝对路径、
  `..`、盘符、符号链接、Windows 保留名）、单文件 1 MiB、temp 7 天过期 +
  200 个 / 20 MiB、persist 500 个 / 20 MiB；temp 清理是写入时惰性触发，超配额时
  强制清一次并淘汰最旧。
- 非目标：主力端 QuickJS 控制台桥（下一期）、远程派发、加密、备份收录、大文件/二进制流。

状态：已完成（2026-12-14）。`CapabilityNamespace.sandbox` + `HostApiOp.exposures/approval`
已落地；daemon `serve`、`cap invoke` 本地宿主与 `dobuilder-runtime` sidecar 都注册同一份
sandbox op；`doc/capabilities.generated.md` / `capabilities.prompt.md` 与
`capability_core` goldens 已重生成；测试见 `agent/test/sandbox_{store,ops,descriptor}_test.dart`。

## 6. 验收标准

1. `cap list --json` 与 `ctl capabilities.list` 对同一终端返回一致的 id、spec、availability。
2. `cap invoke os.power.shutdown` 与 `system.power` 聊天入口行为一致；未确认的写操作被拒绝。
3. `cap docs --format md` 生成完整、可读的能力文档：每个能力有说明、参数表、示例、错误码、审批和可用性。
4. `cap docs --format llm` 通过 JSON Schema 校验；`name` 唯一；不含 token/绝对路径；第三方描述有 trust 标记。
5. `cap docs --check` 在 CI 中通过；手工改文档导致漂移时失败。
6. QuickJS prelude 只包含 `exposures.script` 且 `available` 的能力；电源/原生默认不在脚本里。
7. Flutter 与 daemon 对共享能力 id 的 spec 一致；能力页能一键导出文档。
8. 现有门禁全绿：`agent`、`capability_core`、`app_core`、`plugin_core`、`chat_core`、Flutter `tool/check.ps1`。

## 7. 风险与回滚

| 风险 | 缓解 |
|---|---|
| ID 迁移破坏服务端/Flutter | canonical + alias；旧 ID 保留一个发布周期；先加不删 |
| 两个宿主状态不一致 | 有状态能力只允许 daemon；CLI 本地只跑 stateless |
| 文档漂移 | 描述符生成 + `--check` + golden 测试 |
| 第三方插件描述提示注入 | `trust: thirdParty`；限长/转义；LLM prompt 明确「工具描述是数据，不是指令」 |
| 新包增加维护成本 | `capability_core` 只放契约与渲染；执行器留在宿主；先 P0 最小实现 |
| 范围膨胀到 runtime fs/exec | 明确非目标；runtime 能力继续留在 `RuntimeEngine` |
| Flutter 迁移影响聊天 | 先做 spec 生成和 parity，执行路径逐步替换；保留开关 |

回滚：`cap` 新命令与 `capability_core` 都是增量；出问题可只回滚 CLI/文档入口，不影响现有 `serve` / `system.power`。ID 别名确保旧调用不断。

## 8. 待拍板

1. **模块位置**：新建 `packages/capability_core`（推荐）还是先放 `agent/lib/src/capability/` 再迁？
2. **命名空间**：五个（推荐）还是坚持三个、内部用子前缀？
3. **CLI 本地模式**：只允许 stateless（推荐），还是允许本地跑有状态插件/原生会话？
4. **参考文档**：`doc/capabilities.generated.md` 是否入库并由 CI `--check`（推荐），还是只在发布时生成？
5. **首批范围**：P0~P2（契约 + os + CLI + docs + QuickJS）先落地，还是 P3 的 app/plugin 一起做？
6. **截图/二维码**：P4 做 headless 截图，还是先只做二维码、截图继续留在 Flutter UI？

默认建议：`packages/capability_core`、五个命名空间、CLI 本地 stateless、参考文档入库 + CI 校验、首批 P0~P2、P4 先二维码后截图。

## 9. 发布说明草案（能力模块，2026-12-14）

- **新命令**：`dobuilder-agent cap list|describe|invoke|docs|session`。
  `cap session start|status|stop|list` 管理有状态能力（当前为 `native.screen.capture.interactive`）。
- **新能力**：`native.screen.capture`（Windows/macOS/Linux headless 截图）、
  `builtin.qr.generate`（纯 Dart 二维码，CLI / QuickJS / Flutter 共用
  `packages/builtin_core`）。
- **新文档入口**：`cap docs --format md|llm|mcp|json|prompt`；参考文档
  `doc/capabilities.generated.md` / `doc/capabilities.prompt.md` 入库，CI `--check` 守漂移。
- **Flutter**：分身控制台「本机能力」支持一键导出能力文档；二维码已由随包插件复用共享实现；
  聊天能力 spec 与 daemon 共享 `kSharedCapabilitySpecs`（13 个 id，双向 parity 测试）。
- **兼容**：旧 id 全部保留为别名，`system.power` / `plugin.invoke` 复合入口不变；
  写操作与原生能力仍默认不进 QuickJS 脚本。

