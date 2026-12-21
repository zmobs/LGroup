# cube 能力统一方案

> 状态：实施中（2026-12-15）。P0 契约、HTML 文档、能力手册页、服务端截断修复已完成；
> 协议 v2 与旧能力表删除待实施。进度见文末「实施进度」。
> 目标：结束「cube 契约」与「旧聊天能力表」并存的局面，把 DoBuilder / 分身 / 终端专属能力全部收进
> `packages/capability_core`（对外叫 **cube**），用一份目录、一套描述符、一条上报通道驱动
> CLI、聊天派发、终端 UI、能力文档。
> 关联：[capability-module-plan.md](./capability-module-plan.md)、
> [agent-host-api.md](./agent-host-api.md)、
> [satellite-cli-first-consolidation.md](./satellite-cli-first-consolidation.md)、
> [architecture.md](./architecture.md)。

---

## 0. 结论

1. **一个注册表**：`CapabilityHost` 成为唯一能力来源，删除 `AgentCapabilities` / `BotCapabilities`
   两套平行的能力表。
2. **一套 canonical id**：不再保留旧 id 运行时别名。旧 id 只出现在迁移映射表与测试断言里，
   迁移完成后删除。
3. **扩展命名空间**：在现有 `os / builtin / app / plugin / native / sandbox` 之外新增
   `data / runtime / device / terminal`，覆盖代理执行、运行时执行、设备自述与终端专属能力。
4. **协议 v2**：设备只上报 `catalogVersion + capability 列表（id/version/write/available/execution）`，
   完整 spec 由双方内置字典解析；版本不一致或未知 id 时按需补发。
5. **服务端不再定义能力、不再按条数截断**：只做格式/大小校验与转发。
6. **HTML 文档是一等交付物**：`cap docs --format html` 生成自包含 HTML，提交到仓库，
   并在 DoBuilder 内提供可搜索的「能力手册」页。
7. **终端专属能力有独立命名空间**：`terminal.<pack>.<action>`，按「能力包」维度注册，
   id 里不出现 terminalId / hostname。

---

## 1. 现状与问题

### 1.1 两套能力表

| | cube | 旧聊天能力 |
|---|---|---|
| 入口 | `packages/capability_core` | `agent/lib/src/capabilities.dart` |
| 构造 | `agent/lib/src/capability/capability_host_builder.dart` | `agent/lib/src/capability_set.dart` |
| 使用方 | `cap` CLI、文档、脚本/远程暴露面、会话 | auth 帧、服务端派发、聊天室、写审批 |
| 命名空间 | `os/builtin/app/plugin/native/sandbox` | 任意 id，含 `vault/diary/music/project/runtime/system` |
| 当前规模 | 32 项 | 31 项（daemon） |

`agent/lib/src/cli.dart` 同时构造 `capabilities`（给 `AgentWsClient` / `HeadlessRuntime`）和
`capabilityHost`（只给 `cap` 命令与控制面），两者没有数据交集。

### 1.2 直接后果

- **能力缺失**：服务端 `server/src/room.ts` 的 `MAX_BOT_CAPABILITIES = 16` 按数组顺序截断，
  而 daemon 把 `app.invoke` 排在最后，导致 mac mini「在线但未开放调用应用」。
- **目录漂移**：同一个能力在两端各写一份 spec/可用性，`app.invoke`、`plugin.invoke`、
  `system.power` 等语义已经出现分叉。
- **无法版本化**：没有目录级版本，终端只能接收完整 spec，且被服务端截断/裁剪。
- **文档缺位**：只有 Markdown / LLM / MCP 输出，没有给人阅读的 HTML，也没有应用内查询入口。
- **扩展无位置**：终端特有能力的 id 没有归属，只能借 `builtin.*` 或 `plugin.*` 硬塞。

### 1.3 非目标

- 不把 `fs.*` / `exec.*` 拆成细粒度能力：它们依赖 runtime 上下文（workspace、路径 jail、
  改动快照、回滚），继续由 `runtime.run` 单入口承载。
- 不为每台设备生成动态能力 id；终端差异用「能力包 + 可用性」表达。
- 不让服务端内置能力定义（服务端是 TypeScript，无法复用 Dart 描述符）。

---

## 2. 目标模型

### 2.1 分层

```text
packages/capability_core/          纯 Dart：Spec / Descriptor / Registry / 可用性 / 会话 / 渲染
        ▲                    ▲
agent/lib/src/capability/   lib/services/capability/
  daemon 宿主执行器             Flutter 宿主执行器
  os/app/plugin/native        本机确认、UI 会话、页面
        ▲
server/src/room.ts            只做转发与存储：canonical id + 原始 spec，不解释能力
```

- 描述符只在 `capability_core` 定义一次；宿主注册「执行器」与「可用性事实」。
- daemon、Flutter 分身、主力端都依赖同一个包，构建时注入同一个 `catalogVersion`。
- 服务端不 import 能力定义，只对 id 做格式校验、对 spec 做大小限制。

### 2.2 命名空间

| 命名空间 | 执行模型 | 例子 | 可用性由什么决定 |
|---|---|---|---|
| `os.*` | local | `os.power.shutdown`、`os.clipboard.read` | 平台、系统权限 |
| `builtin.*` | local | `builtin.reminder.create`、`builtin.tasks.records` | DoBuilder 版本、模块 backends |
| `app.*` | local | `app.workbuddy.run`、`app.open`、`app.status` | 应用目录、安装状态、账号启用清单 |
| `plugin.*` | local | `plugin.logs.tail`、`plugin.network.public_ip` | 插件安装、manifest、角色/平台兼容性 |
| `native.*` | local | `native.screen.capture` | 原生库、系统权限、桌面会话 |
| `sandbox.*` | local | `sandbox.file.read` | 实例目录、沙箱策略 |
| `data.*` | **owner** | `data.diary.read`、`data.music.list` | 主终端在线、终端授权、替身租约 |
| `runtime.*` | **runtime** | `runtime.run`、`runtime.project.list`、`runtime.git.status` | sidecar、桌面会话、工程 jail |
| `device.*` | local | `device.tasks.list`、`device.metrics`、`device.runtime.status` | 当前连接、执行代理版本 |
| `terminal.*` | local | `terminal.macos_media.play`、`terminal.nas_smb.mount` | 终端能力包是否声明/加载 |

命名空间只描述「来源 + 执行/授权模型」，不是 UI 分组。UI 可映射为：
系统（`os`）/ 内置（`builtin` + `app` + `plugin`）/ 数据（`data`）/ 运行时（`runtime` + `device`）/
原生（`native` + `sandbox`）/ 终端专属（`terminal`）。

### 2.3 执行模型

在 `CapabilityDescriptor` 上增加：

```dart
enum CapabilityExecution {
  local,   // 当前设备执行（os/app/plugin/native/builtin/sandbox/device/terminal）
  runtime, // RuntimeEngine + sidecar（runtime/project/git）
  owner,   // 帧转发到主终端执行（data.*）
}

class CapabilityDescriptor {
  // 现有字段...
  final CapabilityExecution execution;
}
```

- `owner` 能力的执行器不在本机：daemon/分身只负责发 `<domain>.query` 帧、关联结果、超时。
- `owner` 能力的可用性必须叠加「主终端是否在线 / 当前是否持有控制权 / 是否已授权」，
  新增错误码 `owner_offline`、`owner_unauthorized`。
- 上报时带 `execution`，终端据此决定派发路径；服务端据此决定「写操作离线队列」是否适用。

### 2.4 动态绑定

静态字典只保存稳定部分（id、说明、参数基线、风险、审批、暴露面）。运行期差异用
**动态绑定** 表达，不写进字典、不参与 `catalogVersion`：

```dart
class CapabilityDynamicBinding {
  final String id;
  final Set<String> availableActions;           // 保留字段：复合动作白名单
  final Map<String, dynamic>? parametersDelta;  // 只传与基线不同的部分（如 enum）
  final bool? available;                        // 覆盖静态可用性
  final String reason;                          // 不可用原因码
}
```

规则：

- `app.*` 的每个子动作直接成为独立 canonical id（`app.workbuddy.run`、`app.git.status`），
  不再有复合 `app.invoke`。`app_core` 的应用目录是这些 id 的声明源，新增动作必须同步登记。
- `plugin.*` 每个动作一个 id；删除复合 `plugin.invoke`。
- 动态绑定只允许「收窄」静态定义（减少 enum、禁用动作），不允许扩大参数范围或提升权限。
- 单个能力的动态绑定大小受限（建议 8 KiB），超出按「不可用 + `dynamic_too_large`」处理。

### 2.5 目录版本

```text
catalogVersion = sha256(
  sorted(spec.id + '@' + spec.version + '@' + sha256(canonicalJson(spec.parameters)))
).substring(0, 16)
```

- `CapabilitySpec.version` 已存在；**任何**参数 Schema、审批、暴露面、可用性规则变化都必须
  递增该能力版本。
- `catalogVersion` 由 `capability_core` 的构建标签注入，daemon / Flutter / 主力端使用同一份。
- 终端与设备版本一致时，只传紧凑列表；不一致时按需补发 spec（见 2.6）。

### 2.6 上报协议 v2

auth 帧（`agent/lib/src/ws_client.dart`、`lib/services/chat/remote_bot_agent.dart`）：

```jsonc
{
  "type": "auth",
  "capabilityProtocol": 2,
  "device": {
    "catalogVersion": "9f2c1d7a4b3e5c60",
    "capabilityPacks": [
      { "id": "macos_media", "version": "1.0.0" }
    ],
    "capabilities": [
      { "id": "os.info",            "version": "1.0.0", "write": false, "available": true,  "execution": "local" },
      { "id": "app.workbuddy.run",  "version": "1.2.0", "write": true,  "available": false, "reason": "not_installed", "execution": "local" },
      { "id": "data.diary.read",    "version": "1.0.0", "write": false, "available": true,  "execution": "owner" }
    ],
    "dynamic": {
      "app.workbuddy.run": { "parametersDelta": { "properties": { "instruction": { "maxLength": 4000 } } } }
    },
    "capabilitySpecs": [
      // 仅当 catalogVersion 与终端不一致，或终端显式请求缺失 id 时携带
    ]
  }
}
```

- **服务端**：
  - 保存完整 id 列表（不再按产品语义截断条数，保留 128 条防御上限），
    按**字节预算**限制（当前 `MAX_CAPABILITY_SPECS_BYTES = 192 KiB`）；
  - 不解析参数 Schema，不按能力名做业务判断；
  - `writeCapabilities` 由每项的 `write` 派生，不再单独维护数组；
  - `bot_tasks.action_id`、审批记录、离线策略全部使用 canonical id。
- **终端**：
  - `catalogVersion` 相同 → 用本地字典渲染/派发；
  - 不同 → 发送 `capability_specs_request { ids: [...] }`，设备回 `capability_specs`；
  - 仍不认识的 id → 标记 `unknown_capability` 并禁止派发，但**不能丢弃**该条目。
- **旧 agent**：`capabilityProtocol < 2` 直接标记 `incompatible`，提示升级；不做 id 别名。

### 2.7 统一注册

```dart
final host = buildSystemCapabilityHost(
  hostApis: ...,
  runtimeEngine: ...,
  dataProxy: ...,
  terminalPacks: [...],
  environment: CapabilityEnvironment(...),
);
```

- `buildCliCapabilities`、`BotCapabilities` 不再各自拼能力表；它们只负责把宿主的
  `CapabilityHost` 投影成执行入口。
- daemon、Flutter 主力端、Flutter 分身端使用同一组 builder；差异只在注入的执行器
  （Process / UI 确认 / owner 帧转发）。
- 删除 `agent/lib/src/app_capability.dart` 中的独立 spec 拼装，只保留 `app_core` → descriptor 适配。
- `runtime.*` 描述符仍在 `agent/lib/src/runtime/runtime_capability.dart`，但注册进同一个 host，
  `execution: runtime`。
- `data.*` 描述符从 `agent/lib/src/data_query.dart` 的 operations 生成，`execution: owner`。

---

## 3. HTML 文档与 DoBuilder 内查询

### 3.1 生成

在 `packages/capability_core/lib/src/capability_docs.dart` 增加：

```dart
String renderCapabilityHtml(
  CapabilityHost host, {
  List<CapabilityHtmlTerminal> terminals = const [],
  bool includeUnavailable = true,
});
```

要求：

- **自包含**：内联 CSS/JS，不引用 CDN、不依赖网络，双击即可打开；
- **可搜索/筛选**：按 id、标题、摘要搜索；按命名空间、风险、读写、暴露面、可用性筛选；
- **终端可用性矩阵**：传入多台终端时，每个能力显示「哪些终端可用 / 原因」；
- **详情**：参数 Schema（格式化）、示例、错误码、CLI / 脚本调用方式、审批方式、
  `version` 与 `catalogVersion`；
- **确定性**：id 排序、字段顺序稳定、无时间戳，`--check` 才能守漂移。

CLI：

```bash
dobuilder-agent cap docs --format html --out doc/capabilities.html
dobuilder-agent cap docs --format html --check   # CI 防漂移
```

提交 `doc/capabilities.html`；CI 与 `tool/check.ps1` 增加 `--check` 步骤。

### 3.2 在 DoBuilder 中查询

新增一级分区 **能力手册**（`NavSectionId.capabilities`，`NavSectionGroup.capability`，
主力端与分身端都显示；分身端只显示本机能力与已连接终端的可用性）。

页面实现建议：

- **原生 Flutter 页面** `lib/screens/capability_docs_page.dart`，直接读 `CapabilityHost.catalog()`
  与 `device_status` 的可用性叠加，不引入 WebView 依赖；
- 左侧列表 + 顶部搜索框 + 筛选器（命名空间 / 可用性 / 读写 / 风险）；
- 详情面板展示参数、示例、错误码、版本、审批、在各终端的可用与原因；
- 顶部显示当前 `catalogVersion`；设备重连后自动刷新；
- 按钮「在浏览器打开 HTML」：优先打开随包分发的 `doc/capabilities.html`（或复制到临时目录后打开），
  方便打印、分享、给外部阅读。

数据源：

- 目录：`capabilityHost.catalog()`；
- 本机可用性：`capabilityHost.describe(...)` / `availableCatalog()`；
- 其它终端：`ChatDeviceStatus.capabilitySpecs` + `capabilities` 的叠加，按 canonical id 对齐；
- 未知 id：显示设备上报的原始 spec，并标记「本终端字典未收录」。

---

## 4. 终端专属能力命名空间

### 4.1 命名规则

```text
terminal.<pack_id>.<action>
```

- `pack_id`：稳定标识，`[a-z][a-z0-9_]*`，由能力包声明；**禁止**使用 terminalId、hostname、
  设备序列号等运行期值。
- `action`：动作名，规则与 cube 其它命名空间一致。
- 同一 `pack_id` 下的能力必须一起声明版本与兼容性。

示例：

```text
terminal.macos_media.play
terminal.macos_media.pause
terminal.nas_smb.mount
terminal.android_notify.send
```

### 4.2 能力包模型

```dart
class TerminalCapabilityPack {
  final String id;                  // macos_media
  final String title;
  final String version;
  final CapabilityTrust trust;      // firstParty / thirdParty
  final Set<String> platforms;      // macos / windows / linux / android ...
  final Set<String> terminalKinds;  // 可选：desktop / nas / mobile ...
  final List<CapabilityDescriptor> capabilities;
}
```

- 注册入口：`registerTerminalPack(pack)`，由 daemon / 分身宿主在启动时调用。
- 设备档案上报 `capabilityPacks: [{id, version}]`；终端据此判断「这台机器有没有这个包」。
- 可用性解析：包未声明/未加载/版本不兼容 → `unavailable`，原因码
  `pack_missing` / `pack_incompatible`；不删除能力条目，保证文档与 UI 能看到「为什么没有」。
- **冲突规则**：`terminal.*` 不得覆盖已存在的 canonical id；重复注册直接失败。
- **安全规则**：
  - 包的能力默认 `exposures: [cli, ui]`；进 `script` / `remote` 必须逐项显式声明；
  - 不允许直接暴露 `fs` / `exec` / 任意命令行；需要文件或进程操作时通过 `runtime.*` 或
    `sandbox.*` 的既有能力组合；
  - 第三方包 `trust: thirdParty`，默认不参与远程派发，审批必须是 `local` / `localOrServer`。

### 4.3 文档与 UI

- HTML 文档单独分组「终端专属」，显示包 id、版本、平台、终端类型；
- DoBuilder 能力手册中，终端专属能力按包折叠；未连接任何该类终端时整体置灰并给出提示；
- 每台终端的可用性矩阵里，终端专属能力只在该终端声明了对应包时显示为可用。

---

## 5. 旧 id → canonical id 映射

| 旧 id | 新 canonical id | 备注 |
|---|---|---|
| `tasks.list` | `device.tasks.list` | 设备侧任务流，不是任务中心记录 |
| `device.runtime.status` | `device.runtime.status` | 保持不变 |
| `system.metrics` | `device.metrics` | |
| `reminder.create` | `builtin.reminder.create` | 已有 canonical |
| `plugin.invoke` | 删除 | 改用 `plugin.logs.tail` / `plugin.network.public_ip` 等独立 id |
| `notify` | `os.notify` | |
| `device.info` | `os.info` | |
| `system.power` | `os.power.shutdown` / `restart` / `lock` / `logout` / `cancel` | 复合能力拆成 5 个 |
| `system.open_url` | `os.open_url` | |
| `system.clipboard.read` | `os.clipboard.read` | |
| `system.clipboard.write` | `os.clipboard.write` | |
| `system.input` | `os.input.type` | |
| `app.launch` | `app.launch` | 保持不变 |
| `diary.list` / `get` / `search` | `data.diary.list` / `get` / `search` | `execution: owner` |
| `music.list` / `get` | `data.music.list` / `get` | `execution: owner` |
| `project.list` | `runtime.project.list` | `execution: runtime` |
| `git.status`（daemon 工程状态） | `runtime.git.status` | 与 `app.git.status` 区分 |
| `runtime.run` / `check` / `dryrun` / `rollback` / `replay` | 不变 | `execution: runtime` |
| `app.status` | `app.status` | 保持不变 |
| `app.invoke` | `app.<appId>.<action>` | 例：`app.workbuddy.run`、`app.rustdesk.connect`、`app.git.status` |
| `app.open` | `app.open` | 保持不变 |

`app.*` 子动作清单（来自 `packages/app_core/lib/src/catalog.dart`）：
`app.rustdesk.connect`、`app.opencode.run`、`app.workbuddy.run`、`app.wrangler.whoami`、
`app.wrangler.deploy`、`app.git.version`、`app.git.status`、`app.traecli.run`。

**冲突处理**：旧 `git.status` 同时可能指 daemon 工程状态与 `git` 应用动作，迁移时必须
按来源分别落到 `runtime.git.status` 与 `app.git.status`，不能靠 id 猜测。

---

## 6. 实施步骤

### P0：契约扩展（capability_core）

- 新增命名空间 `data / runtime / device / terminal`；
- `CapabilityDescriptor` 增加 `execution`；
- 新增 `CapabilityDynamicBinding`；
- 新增 `catalogVersion` 计算与校验；
- 新增 `TerminalCapabilityPack` 与注册入口；
- 新增 HTML 渲染器与 `--format html`；
- 测试：id 唯一、命名空间合法、版本变更、HTML 确定性、无 Flutter import。

### P1：描述符迁移与单注册表

- 把 `data.*` / `runtime.*` / `device.*` 描述符搬进 cube；
- daemon、Flutter 主力端、Flutter 分身端都从 `CapabilityHost` 取能力；
- 删除 `AgentCapabilities` 的重复注册与 `app_capability.dart` 的手写 spec；
- 更新 `bot_write_policy`、`complex_task_readiness`、`apps_page`、`agent_catalog_views`
  使用 canonical id；写审批改读 spec 的 `approval` / `write`。

### P2：协议 v2 与服务端

- auth 帧切到 v2：`catalogVersion` + 紧凑能力列表 + 动态绑定；
- 新增 `capability_specs_request` / `capability_specs` 帧；
- `server/src/room.ts` 删除 `MAX_BOT_CAPABILITIES` 条数截断，改为字节预算；
- `device_status` / `bot_tasks` / 离线策略全部使用 canonical id；
- 服务端保留 v1 解析一个发布窗口（只做部署兼容，不做 id 别名），窗口结束后拒绝 v1。

### P3：文档与 UI

- 生成并提交 `doc/capabilities.html`，CI 增加 `--check`；
- 新增「能力手册」分区与页面；
- 终端设备详情、应用页、插件页统一从 cube 目录取文案与可用性
  （`lib/core/terminal_platforms.dart` 已约定能力唯一来源是 capability_core）。

### P4：收尾

- 删除旧 id 常量、别名表、`plugin.invoke` / `app.invoke` 复合入口；
- 收紧门禁：wire 里出现非 canonical id 直接失败；
- 更新 `doc/capabilities.generated.md`、`doc/capabilities.prompt.md`、
  `doc/architecture.md#任务中心` 等相关章节；
- 调小 `tool/architecture_guard.dart` 的例外基线（如涉及）。

---

## 7. 测试与门禁

- `capability_core`：
  - 所有 spec id 合法且唯一，命名空间与 id 前缀一致；
  - `catalogVersion` 对同一目录稳定、对任何 spec/参数变更敏感；
  - HTML 输出确定性（同一输入字节一致）；
  - `test/no_flutter_import_test.dart` 继续守护反向依赖。
- `agent`：
  - 能力清单包含全部 canonical id，不含旧 id；
  - auth 帧紧凑列表与本地目录一致；
  - 动态绑定只能收窄，不能扩大；
  - 旧 agent 版本按 `incompatible` 拒绝。
- 根包 / Flutter：
  - 能力手册页面 widget 测试（搜索、筛选、未知 id、离线原因）；
  - 写审批、复杂任务 readiness 使用 canonical id 的回归测试；
  - 与 agent 的 spec parity 测试保留并更新。
- `server`：
  - v2 auth 帧解析、字节上限、超限拒绝；
  - 不再截断 16 条；
  - `device_status` 能力列表与设备上报一致。
- CI / `tool/check.ps1`：
  - 各包原有门禁；
  - `cap docs --check`（md/llm/mcp/html）；
  - 新增 id 映射完整性测试（旧 id 出现即失败）。

---

## 8. 风险与决策记录

| 风险 | 处理 |
|---|---|
| 服务端是 TS，无法复用 Dart 描述符 | 服务端只做 id/大小校验与转发，不解释能力 |
| 终端与设备版本错配 | `catalogVersion` + 按需补发 spec；未知 id 不丢弃 |
| 能力数量增长导致报文膨胀 | 紧凑列表 + 按需 spec + 字节预算；HTML 不参与运行时 |
| 终端专属能力滥用 | 稳定 pack id、禁止覆盖、默认不进 script/remote、冲突即失败 |
| 代理执行权限外溢 | `execution: owner` + `owner_offline` / `owner_unauthorized`，远程暴露默认关闭 |
| 一次性删除旧 id 影响存量终端 | 协议 v1 只保留一个部署窗口，不做 id 别名；窗口由 `minAgentVersion` 控制 |

---

## 9. 验收标准

1. `capabilities` 上报中只有 canonical id，旧 id 零出现。
2. mac mini、Windows 主力端、其它分身看到同一套能力目录与 `catalogVersion`。
3. 新增一个 cube 能力只需改 `capability_core` 描述符 + 宿主执行器，不改服务端、不改协议。
4. `doc/capabilities.html` 可通过 `--check` 守漂移，并能在 DoBuilder「能力手册」中搜索到。
5. 一台声明了 `terminal.*` 能力包的终端，其专属能力在文档、终端列表、派发表单中
   都能正确显示可用性；未声明该包的终端显示为不可用且原因明确。
6. 服务端不再出现「在线但能力清单被截断」类问题。

---

## 10. 实施进度（2026-12-15）

### 已完成

- `capability_core`：
  - 新增命名空间 `data / runtime / device / terminal` 与 `CapabilityExecution`；
  - 新增 `catalogVersion`（`capability_catalog.dart`）与 canonical JSON；
  - 新增 `CapabilityDynamicBinding`（收窄校验、大小上限）；
  - 新增 `TerminalCapabilityPack`、`registerTerminalPack` 与包可用性判定；
  - 新增 `CapabilityDocFormat.html` 与自包含 HTML 渲染器（搜索、筛选、多终端可用性、转义）；
  - 测试：`test/capability_unification_test.dart`。
- CLI：
  - `cap docs --format html`，默认落盘 `doc/capabilities.html`；
  - 已提交 `doc/capabilities.html`。
- 服务端：
  - 删除 16 条能力截断，改为 128 条防御上限 + `MAX_CAPABILITY_SPECS_BYTES = 192 KiB` 字节预算；
  - `npm run typecheck` 通过。
- 过渡桥：
  - `agent/lib/src/capability/legacy_capability_bridge.dart` 把旧表的 data/runtime/device 投影进 cube 目录；
  - daemon 的 `capabilities.catalog` 已包含 `data.*` / `runtime.*` / `device.*`；
  - 测试：`agent/test/capability_bridge_test.dart`。
- DoBuilder 界面：
  - 新增「能力手册」一级分区（`NavSectionId.capabilities`）；
  - `lib/screens/capability_docs_page.dart`：搜索、命名空间/可用性筛选、参数/示例/版本/审批、文档导出（含 HTML）；
  - 主力端从 `device_status` 合并目录（`lib/services/capability/device_capability_catalog.dart`），分身端读本机 daemon 目录；
  - 测试：`test/capability_docs_page_test.dart`。

### 待实施

- 协议 v2：auth 帧 `capabilityProtocol: 2` + 紧凑列表 + 动态绑定 + `capability_specs_request`；
- `AgentCapabilities` / `BotCapabilities` 删除，服务端与 Flutter 全量切 canonical id；
- `app.invoke` 复合动作拆成 `app.<appId>.<action>`（含 `app.git.status` 与 `runtime.git.status` 的冲突拆分）；
- 服务端 v1 窗口关闭与 `minAgentVersion` 校验；
- 旧 id 常量、别名表、`plugin.invoke` 复合入口清理；
- 终端能力包的实际注册示例与第三方包白名单策略。

> 过渡桥存在期间，auth 帧仍是旧契约；服务端截断已放宽，因此 mac mini 的
> `app.invoke` 不会再被 16 条上限挤掉。
