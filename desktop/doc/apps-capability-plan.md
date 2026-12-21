# 「应用」能力化实施方案（invokeSpec）

状态：**现行（P0–P5 已实施）**。本文记录结论与约束；实现细节以代码为准，行号引用过期时重新核对。

依据：用户定位（2026-12-08）—安装不进机器人；机器人只有被管控的调用应用能力；插件是本软件内实现、一定具备的能力，应用是外部三方能力、允许因未安装而调用失败；程序需提供标准化管理（安装包 / 安装状态 / 调用文档）；目录由代码维护，不开放用户注册。
扩展（2026-12-09）—外部软件能力化：安装渠道支持 npm / 官方脚本在线安装（与本地归档并列），目录新增 Cloudflare Wrangler，OpenCode 调用开放写工具集。

## 0. 定位与边界

| 概念 | 实现位置 | 可用性契约 | 调用方 |
| --- | --- | --- | --- |
| 插件 | `composition/plugin_registry.dart` | 本软件内实现，能力必然具备 | UI + 程序 |
| 应用 | `services/apps/` + 本文的 spec 注册表 | 外部三方，允许 `notInstalled` 失败 | UI 全量；机器人 / 程序仅受控调用 |

已确认约束：

1. **安装 / 卸载 / 导入安装包只由 UI 用户点击触发**，不注册为机器人能力（`app_manager_service.dart:173` 的注释保持有效）。
2. 机器人 / 程序只能调用**已注册 spec 的动作**，且只能传 schema 声明过的参数；不暴露任意命令行。
3. 应用目录 `kManagedAppCatalog`（`packages/app_core`）保持代码内单一真源，不开放用户注册；Flutter 的 `AppManagerService.catalog` 只是转发，无头 agent 直接依赖同一个包。
4. `notInstalled` 是**一等公民结果**，不是异常、不是错误日志；调用方据此提示「请先安装 XX」。

与已有文档的关系：`doc/workbuddy-invoke-design.md` 是单应用设计稿（状态「未实现」），其 CLI 事实、argv 规则、确认与降级策略并入本方案；实施 P4 时将其标记为「由本文取代」，避免两份真源并存。

## 1. 数据模型

新增 `packages/app_core/lib/src/app_invoke_spec.dart`（纯 Dart，不依赖 Flutter）：

```dart
/// 一个受管应用对外暴露的调用动作。description + parameters 就是「调用文档」真源。
class AppInvokeSpec {
  const AppInvokeSpec({
    required this.id,            // 'workbuddy.run'，全局唯一，稳定标识
    required this.label,         // '执行 WorkBuddy 任务'
    required this.description,   // 给模型 / 用户看的说明
    required this.parameters,    // JSON Schema，与 BotTool.parameters 同形
    required this.argvTemplate,  // List<String>，字面量 + '{param}' 占位符
    this.allowedValues = const {}, // param -> enum 白名单，模型只能选
    this.maxArgLength = 512,
    this.timeout = const Duration(seconds: 120),
    this.captureOutput = true,
    this.maxOutputBytes = 8192,
    this.waitForExit = true,     // GUI 应用可为 false（只启动）
    this.write = true,           // 启动外部程序会改动本机状态 → 默认要确认
    this.scriptable = false,     // 一律 false，不进只读脚本沙箱
  });
}

enum AppInvokeOutcome {
  launched,        // 成功启动（含 waitForExit=true 且正常退出后的 completed 语义）
  notInstalled,    // 规范失败：未安装 / 无可执行入口
  unsupported,     // 当前平台不支持该动作
  invalidArguments,// 参数校验失败
  denied,          // 本机确认被拒绝
  failed,          // 进程启动失败 / 非 0 退出码
  timedOut,        // 超时并已终止
}

class AppInvokeResult {
  const AppInvokeResult({
    required this.outcome,
    required this.message,
    this.exitCode,
    this.stdout = '',
    this.stderr = '',
    required this.elapsed,
  });
}
```

约束：

- `argvTemplate` 必须是 `List<String>`，**不接受整串 shell 命令**；每个元素要么字面量，要么 `{param}` 占位符。
- 占位符名字必须出现在 `parameters.properties` 里；`allowedValues` 非空时参数值必须在白名单内。
- **模型永远不能提供可执行文件路径**，也不能传 `--mcp-config` / `--settings` / `-y` / 环境变量覆盖 / shell 元字符这类原始开关；这类能力只能作为模板里的固定字面量由代码写死。
- `id` 用稳定标识（`appId.action`），与 `BotCapabilityInfo.id`、`TaskCapability` 分开：前两者是「能力面」，spec id 是「动作面」，不要混用下标或展示名。

### 1.1 注册表

在 `app_manager_service.dart` 给 `ManagedApp` 增加 `invokes: const <AppInvokeSpec>[...]`， catalog 里按应用声明。首批两条：

- `workbuddy.run`：复用 `doc/workbuddy-invoke-design.md` 已核对的 CLI 事实。`argvTemplate` 形如
  `['-p', '{instruction}', '--output-format', 'json', '--allowedTools', '{allowedTools}', '--permission-mode', 'acceptEdits']`；
  `allowedTools` 默认只读工具集，`-y` 与 `--resume` 只在 owner 显式设置时由代码追加，不接受模型传参。
- `rustdesk.connect`：仅启动 GUI（`waitForExit: false`），参数为 `peerId`（校验格式），模板把 peerId 作为独立参数传给可执行文件。

两条都 `scriptable: false`、`write: true`。

## 2. 服务层改造

### 2.1 新增 `AppInvocationService`

`lib/services/apps/app_invocation_service.dart`，依赖注入而非自行 `new`：

```dart
typedef ProcessInvoker = Future<ProcessResult> Function(
  String executable, List<String> arguments, {Duration timeout});
typedef InstallProbe = Future<AppInstallStatus> Function(ManagedApp app);

class AppInvocationService {
  AppInvocationService(this._apps, {ProcessInvoker? invoker, InstallProbe? probe});
  Future<AppInvokeResult> invoke(ManagedApp app, AppInvokeSpec spec,
      Map<String, dynamic> args, {String? configuredPath});
  List<AppInvokeSpec> specsFor(ManagedApp app);
  AppInvokeSpec? findSpec(String specId);
  Future<bool> isInstalled(ManagedApp app) => _probe(app).then((s) => s.installed);
}
```

`invoke` 顺序固定，便于测试与审计：

1. `findSpec` 校验 specId 属于该 app（防止跨应用调用）；
2. `parameters` 校验：必填、类型、长度、`allowedValues`；
3. `AppManagerService.resolveExecutable(app, configuredPath: ...)`（`app_manager_service.dart:441`，全项目唯一入口，不要另写路径查找）；
4. 解析失败 → 返回 `AppInvokeOutcome.notInstalled`（**不抛异常**）；
5. `Process.run(executable, argv)`，不经 shell；超时 `kill` 后返回 `timedOut`；
6. 输出按 `maxOutputBytes` 截断并标记；stderr 去掉疑似 token 的行；
7. 全程 `AppLogger.instance.info('Apps', ...)`，只记 specId / 退出码 / 耗时 / 输出长度，不记完整 prompt 与结果。

`invoker` / `probe` 注入是为了单测不真的起进程、不真的扫磁盘。

### 2.2 装配为单例

现状：`AppsPage`（`apps_page.dart:32`）与 `RemoteBotAgent`（`remote_bot_agent.dart`，经 `RustdeskIdService`）各自创建 `AppManagerService(dataDirectory)`。改为：

- `main.dart` 在 `AppPaths.resolve()` 之后创建 `final appManager = AppManagerService(paths.dataDirectory)` 与 `final appInvocation = AppInvocationService(appManager)`；
- 传给 `DoBuilderApp`（`main.dart:218`）→ `AppDependencies` 增加 `appManager` / `appInvocation`（`app_scope.dart:16`），`app.dart:350` 装配；
- 页面与 `RemoteBotAgent` 均从依赖取同一实例，消除三份配置视图与并发互踩。

### 2.3 进程状态精度

`isRunning`（`app_manager_service.dart:471`）当前 Windows 用 `tasklist /FI IMAGENAME eq` 精确、macOS 用 `pgrep -i -f` 子串，语义不一致。改造：

- `status` 返回 `installed / running / pids`；
- `stop` 只允许终止**本会话由 DoBuilder 启动并记录了 PID** 的进程，禁止按进程名批量 kill；PID 记录在内存 `Map<specId, Set<int>>`，应用退出即失效。
- 若不做 PID 跟踪，则 P1 不开放 `stop`，只开放 `start` / `status`。

### 2.4 顺手修

`_installWindows`（`app_manager_service.dart:601`）把整个 args 字符串塞进单个 `-ArgumentList`，多参数会被当成一个参数。改为逐项转义后组成 PowerShell 数组，或直接 `Process.run(installer, args.split(...))`（需保留含空格参数的语义）。

## 3. 机器人受控调用

**一个能力 id，不做每个应用一条能力**：`app.invoke`（写），`app.status`（标准，可选 P2）。理由：能力开关 / 上报 / 确认策略是按 id 管理的，应用目录可代码增删，能力 id 必须稳定；动作白名单交给 spec 注册表，避免「加一个应用要改三处能力声明」。

### 3.1 能力目录

`bot_capability_catalog.dart` 的 `kBotCapabilityCatalog`（:49）新增：

```dart
BotCapabilityInfo(
  id: 'app.invoke',
  label: '调用已注册应用',
  description: '在本机调用一个已注册的外部应用动作；每次执行前都会在本机弹窗确认。应用未安装时会明确返回「未安装」，不会自动安装。',
  risk: BotCapabilityRisk.write,
  defaultEnabled: false,
),
```

加入 `BotWritePolicy` 的 `alwaysConfirmActionIds`（不允许信任成员免确认，沿用 `workbuddy-invoke-design.md` 的决策）。

### 3.2 工具与执行

`BotCapabilities._actions`（`bot_capabilities.dart:102`）新增一条：

- `toolName: 'app_invoke'`，`write: true`，`scriptable: false`；
- 参数：`app`（应用 id，enum，来自 catalog）、`action`（spec id，enum）、以及一个 `args` 对象；执行端用 `findSpec` 二次校验归属，模型不能跨应用指定 action；
- 本机确认通道 `BotWriteConfirmer`（`bot_capabilities.dart:62`）：确认框显示「谁触发 + 调用哪个应用的哪个动作 + 参数摘要」；无确认通道 / 被拒绝 → `denied`，不执行；
- 结果 `jsonEncode`：
  - `notInstalled` → `{'ok': false, 'reason': 'notInstalled', 'message': '本机未安装 XX，请在「应用」页安装后重试'}`；
  - 其他 outcome 按 `failed / timedOut / invalidArguments` 分类返回，成功带截断后的 `stdout`；
- 确认通过后仍走 `AppInvocationService.invoke`，与程序调用共用同一条链路，避免两处规则漂移。

`toolsFor`（:416）按 bot 声明的 `capabilities` 过滤——bot 的 `BOT_DEFS.capabilities` 必须显式包含 `app.invoke` 才看得到该工具。

### 3.3 测试守护

`test/bot_capabilities_test.dart:231` 守护「目录覆盖所有已注册动作」，`writeActionIds` 断言在 :348 / :369。同步更新：

- `app.invoke` 在目录与 `_actions` 中一一对应、默认关闭、`writeActionIds` 包含它；
- 关闭时不进 `toolsFor` / `actionIds`；
- 参数校验与 `notInstalled` 返回文案；
- 无确认通道 / 拒绝时不调用 `invoker`（用假 invoker 计数）；
- 跨应用 action、白名单外工具参数一律拒绝。

## 4. 自动化任务 API 接线

`TaskApiHost.dispatch`（`task_api.dart:111`）是「程序调用」的另一条路，权限由任务级 `TaskPermissions`（`task_api_context.dart:9`）授予，与机器人「每次确认」不同，需在文档中写明：

- `models/automation_task.dart:7` 的 `TaskCapability` 增加 `apps`；
- `TaskApiHost` 注入 `appInvocationProvider`（形如 `diaryContentReader` 的函数式注入），`dispatch` 增加 `case 'app.invoke'` / `case 'app.status'`，先 `_context.requireCapability(TaskCapability.apps)`；
- 复用 `AppInvocationService.invoke` 与同一套 outcome；未安装返回 `{ok:false, reason:'notInstalled'}` 而不是抛异常；
- `test/task_api_test.dart` 补权限拒绝、未知 app/action 拒绝、`notInstalled` 三类用例。

## 5. 调用文档维护

**spec 即文档**，不维护第二份手写 markdown：

- `AppInvokeSpec.description` + `parameters`（JSON Schema）给模型与程序读；
- `AppsPage` 在应用卡片下增加「调用说明」展开区，展示该应用每条 spec 的 id / 说明 / 参数表，用户能在 UI 里看到机器人能怎么调；
- 不生成 `doc/generated/app-invoke-specs.md`：spec 已是唯一真源，UI 直接渲染它；若将来需要静态文档，可从 catalog 生成并对齐单测，但与 UI 展示并存会产生双真源；
- `architecture.md` 增加「应用管理」专章并链接本文。

## 6. 分阶段落地

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| P0 | `app_core` 的 `AppInvokeSpec` 数据模型 + catalog 两条 spec + 注册表约束单测 | `flutter test test/app_invoke_specs_test.dart` 通过；不碰进程 |
| P1 | `AppInvocationService` + 进程注入 + `resolveExecutable` 复用 + `notInstalled` 结果 + AppScope 单例化 + `_installWindows` 参数修复 | 服务层单测全绿；UI 与本机 ID 探测共用同一实例 |
| P2 | `app.invoke` 能力目录 + `BotCapabilities` 动作 + `BotWritePolicy` 强制确认 + 守护测试 | `tool/check.ps1` 通过；`writeActionIds` 含 `app.invoke` |
| P3 | `TaskCapability.apps` + `TaskApiHost.app.*` + 权限与结果单测 | 自动化脚本可在授权后调用，未安装返回规范失败 |
| P4 | UI「调用说明」面板 + `architecture.md` 专章 + 旧 `workbuddy-invoke-design.md` 状态更新 + `doc/README.md` 索引 | 文档与代码一致，无双真源（已实施） |
| P5 | owner 运行选项：`-y` / `--resume` 开关、session_id 记录与清空、聊天室连续任务续接 | 默认关闭；模型不能传开关或会话 id；开启后同一会话可跨多轮任务续接（已实施） |
| P6 | 外部软件能力化：`AppInstallChannel` 在线渠道 + Wrangler 目录条目（whoami / deploy）+ `workingDirectory` 运行选项 + OpenCode 写工具集 | 渠道命令只来自代码定义；deploy 未设目录规范失败；`tool/check.ps1` 通过（已实施） |

## 7. 已确认决策

1. **`stop` 范围**：首期不做按进程名批量 kill；只做 `start` / `status`，`stop` 严格限定「本会话 DoBuilder 启动并记录 PID 的进程」。
2. **`app.status`**：已开放给机器人——只读、仅覆盖 catalog 内应用，不泄漏 `system.software` 那种全量软件清单；daemon 侧也已注册（`agent/lib/src/app_capability.dart`）。
   - **`app.open`**：2026-12-12 新增，只接受 `ManagedApp.launchable=true` 的应用 id（当前为微信、WorkBuddy），由 `AppCatalog.open` 按平台启动；Flutter 与 daemon 同名注册，Flutter 侧强制每次本机确认。它不是 `app.invoke` 的替代品：CLI 动作仍走 `app.invoke`，启动 GUI 应用走 `app.open`。
   - **元动作的子动作清单（`capabilitySpecs[].actions`）**：`app.invoke` / `plugin.invoke` 一个能力包了多个子动作，子动作的必填项没法用嵌套 Schema 表达。设备随能力上报 `actions: [{id, description, parameters}]`，服务端逐条透传（每条的 Schema 单独受 2000 字符上限约束，不占 16 个能力槽位），解析提示词按条打印子动作的 Schema。**不要再把参数定义写进 description**：服务端会把描述截到 240 字再投给解析模型，散文里的契约会被切掉（2026-12-13 的「缺少必填参数：instruction」就是这一条引起的）。
   - **解析后校验**：主终端拿到解析结果、下发前先用 `BotCapabilities.validateParsedTask` 按目标动作的 Schema 校验必填项（`app.invoke` / `plugin.invoke` 用本机同一份应用目录与插件注册表校验内层参数），不合格直接回一句可读提示，不再派发一个注定失败的任务。
3. **WorkBuddy 的 `-y` 全自动执行 / 会话复用**：已在「应用 → 运行选项」实现为 owner 本机开关，默认都关闭；开启后由执行端追加 `-y` / `--resume <session_id>`，模型不能传这两个开关或会话 id。CLI 成功返回的 `session_id` 自动记在本机配置里，可在界面清空；每日次数上限暂不设置。
4. **在线安装渠道（P6）**：`AppPlatformSpec.installChannels` 声明 npm / 官方脚本渠道，命令是代码写死的字面量（与 `defaultSilentArgs` 同级信任），由 UI 确认弹窗展示完整命令后经 `installViaChannel` 执行，不进机器人能力、不后台自动安装。OpenCode 走 npm + 官方脚本，Wrangler 走 npm（依赖 Node.js）。
5. **Wrangler 的工作目录**：`wrangler deploy` 必须在含 wrangler.toml 的目录执行，但模型不能传路径；解法是 `AppRuntimeOptions.workingDirectory`（owner 在「应用 → 运行选项」设置，与 `-y` / `--resume` 同级信任）+ `AppInvokeSpec.supportsWorkingDirectory` 声明，执行时校验目录存在后传给进程，未设置或不存在直接规范失败。
6. **OpenCode 写工具集**：`opencode.run` 的 `allowedTools` 枚举扩到 `Read/Grep/Glob/WebSearch/Edit/Write`（不含 `Bash`，任意 shell 过宽，后续需要再议）；默认仍是只读子集，写调用被 `app.invoke` 的本机确认卡住。

## 8. 不在范围内

- 安装 / 卸载 / 导入安装包进机器人能力（在线渠道同样只由 UI 用户点击触发）；
- 用户自定义注册应用、模型现场生成命令或任意路径；
- 后台自动安装、无确认的静默安装；在线渠道命令只能来自代码内置定义，不接受配置覆盖；
- 把外部应用能力伪装成插件（插件仍是「必然具备」的语义）。
