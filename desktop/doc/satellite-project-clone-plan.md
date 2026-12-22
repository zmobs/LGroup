# 分身「账号工程克隆」方案（`project.clone`）

- **状态**：P0 / P1 已实施（2026-12-22）。daemon：`project.clone` 13 项单测 + 相关能力/策略测试通过；server：typecheck + 64 项单测通过；`bot_parser` 与 `chat_core` 测试通过；desktop 的 Flutter 测试受本机 Windows SDK 缺失阻断未跑（`chat_models_test.dart` 新增用例待 CI 复跑）。
- **日期**：2026-12-22
- **范围**：`lg-agent-worker`（daemon、能力契约）、`lg-server`（房间 DO）、`LGroup`（主终端解析与提示词）
- **关联**：[satellite-runtime-architecture.md](./satellite-runtime-architecture.md)、[capability-module-plan.md](./capability-module-plan.md)、[agent-deploy.md](./agent-deploy.md)、[cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md)

## 0. 一句话

主终端在聊天室（未绑定工程的会话）里对分身说一句「把账号里的 LGroup 克隆到你这台机器」，主终端 LLM 调 `device_action(project.clone)`；分身 daemon 用本机账号清单解析出 remoteUrl，把仓库 clone 到 `~/DoBuilder/projects/<工程名>`，写入工程注册表并主动上报 presence。之后该工程可以被主题绑定、被远程应用会话使用。

---

## 1. 分身工程下载到哪个目录（明确约定）

### 1.1 结论

**分身克隆的工程放在 `~/DoBuilder/projects/<工程名>`。**

- macOS / Linux：`$HOME/DoBuilder/projects/<工程名>`，例：`/Users/luba/DoBuilder/projects/LGroup`
- Windows：`%USERPROFILE%\DoBuilder\projects\<工程名>`
- 可用 `~/.dobuilder-agent/runtime_policy.json` 的 `projectClone.root` 覆盖（见 §1.3）。

这与主终端默认工作目录规则完全一致（`AppConfig.appFolderName = 'DoBuilder'`，`AppConfig.defaultWorkspaceDirectory = $HOME/DoBuilder/projects`），用户在主力机和分身上看到的是同一个路径习惯。

### 1.2 相关目录全景（别混淆）

| 内容 | macOS / Linux | Windows | 说明 |
| --- | --- | --- | --- |
| **克隆的 Git 仓库（新增，核心）** | `~/DoBuilder/projects/<安全目录名>` | `%USERPROFILE%\DoBuilder\projects\<安全目录名>` | 用户工程代码，**不在** daemon 配置目录内 |
| daemon 配置 / 数据目录 | `~/.dobuilder-agent`（`DOBUILDER_AGENT_CONFIG_DIR` 可改；命名实例在 `instances/<name>`） | `%LOCALAPPDATA%\DoBuilderAgent` | 凭据、状态、日志、本机策略 |
| daemon 本机策略 | `~/.dobuilder-agent/runtime_policy.json` | `<数据目录>\runtime_policy.json` | `projectClone` 段在此配置 |
| daemon 工程注册表 | `~/.dobuilder-agent/runtime/projects.json` | `<数据目录>\runtime\projects.json` | `ProjectRegistry`；`project.list` / `git.status` / shell 的 `cwd` 只认这里登记过的工程 |
| daemon 账号清单缓存 | `~/.dobuilder-agent/account/inventory.json` | `<数据目录>\account\inventory.json` | 来自 `/api/me/inventory`，含工程 `id / name / remoteUrl` |
| Flutter 分身 UI 自己的数据 | `~/Library/Application Support/DoBuilder/agent/` | `%APPDATA%\DoBuilder\agent\` | `ui.json`、`projects/` 是任务/快捷工具记录，**不放 Git 仓库** |
| 主终端默认工程根 | `~/DoBuilder/projects`（设置里可改 `workspaceDirectory`） | 同 | 主终端自己的下载位置，与分身各自独立、不共享 |

> macOS 上 daemon 以登录用户的 LaunchAgent 运行（`launchctl bootstrap gui/$(id -u)`），`$HOME` 是登录用户主目录，因此 `~/DoBuilder/projects` 会落到 `/Users/<用户名>/DoBuilder/projects`。

### 1.3 规则细节

- **目录名**：取工程显示名的安全化结果——非法字符 `<>:"/\|?*` 替换为 `_`，去掉尾部点和空格，空则 `project`。与主终端 `projects_page.dart::_safeFolderName` 保持同一规则，两端落点同名。
- **不覆盖**：目标目录已存在且不是同一 remote 的 Git 仓库时返回 `target_exists`，不删除、不覆盖。
- **策略覆盖**（可选）：

```json
{
  "projectClone": {
    "enabled": true,
    "root": "~/DoBuilder/projects",
    "timeoutMs": 600000
  }
}
```

- `root` 支持 `~/` 前缀，展开后必须是绝对路径；非法值按 `RuntimePolicyFile` 一贯原则回退默认根并告警（结果里返回实际落点，便于确认）。
- **不需要**手工把 root 加进 `shell.roots`：克隆完成后会 `ProjectRegistry.add`，shell 的 `cwd` 允许「已注册工程目录」。只有希望 shell 直接以 root 本身为 `cwd` 时才需追加 `shell.roots`。
- 多实例（`--instance`）仍共用同一台机器的 `~/DoBuilder/projects`；重复克隆由幂等规则挡住（§5）。
- 为什么不放 `~/.dobuilder-agent`：配置目录放凭据、状态与临时文件，不应存放用户的大体积 Git 仓库；且 daemon 对工程的访问控制来自注册表而非目录位置。

---

## 2. 现状核对：为什么现在做不到

链路基础已经具备：

- `startBotParse` → 主终端 LLM 多步循环（`RemoteBotAgent._DeviceAgentRun`，最多 8 步 / 65 分钟）→ `bot_agent_step` → 审批 → 分身 daemon 执行；`device_action` 可调目标设备已上报的任意能力。
- daemon 已有 `ProjectRegistry`、`GitReader`、`exec_environment.dart::sanitizedEnvironment`、`AgentCapability.runWithContext`（`onPhase` / `context.isCanceled()`）、`AccountInventoryClient`（`cached` + `load(refresh: true)`）、`runtime.shell`（macOS 默认开启）。

缺口：

1. **没有克隆能力**：只有 `project.list` / `git.status`（只读），全仓没有 `clone` 能力；只能退回 `runtime.shell` 拼。
2. **解析阶段不知道账号工程**：`bot_parse` 帧只带 `instruction / context / capabilities / runtimePolicy`，模型不知道「账号里的 LGroup」的 id、名称、是否可克隆。
3. **presence 只在握手时上报**：工程清单在 WS auth 帧由 `projectsProvider` 上报（`ws_client._buildAuth`）。clone 后不重连，服务端 `terminalHasProject` 仍为假 → `projectMissingFor` 继续拦截绑定该工程的主题、远程应用会话也看不到。
4. **macOS 工具选择不一致**：macOS 没有 `runtime.run`（`runtime_capability.dart` 平台仅 linux），`RemoteBotAgent._hasRuntime` 为 false → 不下发 `device_command`，但 system prompt 仍在教模型用 `device_command`。
5. **绑定未下载工程的主题会被提前拒绝**：`projectMissingFor()` 在解析前返回“执行分身还没有下载「X」”，所以克隆必须在未绑定工程的大厅 / 空主题里发起。

---

## 3. 目标与非目标

**目标**

1. 主终端一句话（或一次 `device_action`）完成：解析账号工程 → clone → 注册 → 上报 presence。
2. 落点可预期、可配置；幂等；不覆盖已有目录；失败不留脏注册。
3. 复用现有写操作审批（confirm / auto 复核 / trust）与任务进度。

**非目标**

- 不把 Git 凭据 / 账号 token 传进提示词或服务端；不支持 pull / push / 子模块管理；不做工程管理 UI；不替代主终端工程页的「下载账号工程」。

---

## 4. 总体流程

```text
主终端用户                主终端 App (LLM)                lg-server Room DO               分身 daemon (Mac mini)
   │ 大厅 @分身：“克隆账号里的 LGroup”
   ├────────────────────▶ startBotParse
   │                      (查账号工程目录) ──▶ user_projects
   │                      ◀── accountProjects[{id,name,cloneable}]
   │                      prompt = 能力清单 + 账号工程 + 规则
   │                      解析：device_action(project.clone, {projectId})
   │                      handleBotAgentStep ── 校验 capability/spec ── 审批（confirm 卡）
   │                                               ──▶ bot_task(actionId=project.clone)
   │                                                          resolve 账号清单 → remoteUrl
   │                                                          git clone → ~/DoBuilder/projects/LGroup
   │                                                          registry.add
   │                                               ◀── projects_report(projects)（复用现有帧）
   │                      reportProjects → D1 presence 置 1 ──▶ projects_updated
   │                      ◀── 任务结果 {ok, path}
   │ ◀── 总结：“已克隆到 /Users/luba/DoBuilder/projects/LGroup”
```

---

## 5. 能力契约：`project.clone`

| 项 | 值 |
| --- | --- |
| id | `project.clone` |
| 归属 | daemon（在共享 spec 表登记，标注「仅 daemon 接」，与 `system.clipboard.write` 同类） |
| write / risk | `write: true`，`risk: standard` |
| platforms | `windows` / `macos` / `linux` |
| 脚本面 | **不暴露**（不加进 `runtime_prelude.dart` / `runtime_scan.dart`） |

### 5.1 参数

```json
{
  "type": "object",
  "properties": {
    "projectId": { "type": "string", "description": "账号工程 id（来自账号工程清单）" },
    "project": { "type": "string", "description": "账号工程名称或别名；与 projectId 二选一" },
    "remoteUrl": { "type": "string", "description": "可选：直接指定 Git 远程地址（https / ssh / git@）" },
    "alias": { "type": "string", "description": "可选：注册到分身的显示别名" },
    "depth": { "type": "integer", "minimum": 1, "description": "可选：浅克隆深度" }
  }
}
```

### 5.2 账号工程解析（daemon 内）

1. 显式给了 `remoteUrl` → 直接使用（校验 scheme，输出脱敏）。
2. `projectId` → `AccountInventoryClient` 按 id 精确匹配。
3. `project` → 按 `name` / `alias` 精确匹配（大小写不敏感）；命中多个返回 `ambiguous_project` 并列出候选。
4. 缓存未命中 / 清单过期 → `load(refresh: true)` 再查一次。
5. 工程存在但 `remoteUrl` 为空（`cloneable=0`）→ `not_cloneable`。
6. 仍查不到 → `project_not_found`，提示“可直接在参数里给出仓库地址”。

### 5.3 落点、幂等与冲突

- root：`projectClone.root` → 默认 `$HOME/DoBuilder/projects`（Windows `%USERPROFILE%\DoBuilder\projects`）。
- 目录名：`safeFolderName(工程名)`；`alias` 只作注册别名，不改变目录名。
- 幂等：
  - 注册表已有同 `remoteUrl` 的工程 → 直接成功返回原 `path`（`alreadyRegistered: true`）。
  - 目标目录已存在且是同 remote 的 Git 仓库 → 补登注册表（`alreadyCloned: true`）。
  - 目标目录已存在但异源 / 非 Git → `target_exists`。
- 路径校验：canonicalize 后必须在 root 内（拒绝软链越界与 `..`）。

### 5.4 执行

- `git clone -- <remoteUrl> <target>`：参数数组、不经 shell；`depth` 存在时追加 `--depth N`；**不**初始化子模块。
- 环境用 `sanitizedEnvironment()`（剔除 `TOKEN / SECRET / PASSWORD / ...`、固定 `GIT_TERMINAL_PROMPT=0`）；私有仓库依赖本机凭证（macOS keychain helper 或 SSH key）。
- 先探测 `git --version`，缺失返回 `no_git`（提示 `xcode-select --install` 或 `brew install git`）。
- 超时 `projectClone.timeoutMs`（默认 600000ms，不超过 `limits.wallMs`）；`runWithContext` 中轮询 `context.isCanceled()`，取消 / 超时则结束进程并清理半成品 target。
- 注册表数量上限 `ProjectRegistry.maxProjects = 50`，超限先返回 `too_many_projects`（不开始 clone）。
- 成功后 `ProjectRegistry.add(target, alias: ...)` 并触发 `onProjectsChanged`（发 `projects_report` 帧，不重连，见 §7）。
- 进度通过 `onPhase` 上报：`resolving` → `cloning` → `registering` → `reporting`。

### 5.5 返回

成功（文本 JSON）：

```json
{
  "ok": true,
  "projectId": "prj_xxx",
  "name": "LGroup",
  "path": "/Users/luba/DoBuilder/projects/LGroup",
  "cloned": true,
  "registered": true,
  "alreadyPresent": false,
  "durationMs": 18432
}
```

失败：`{"ok":false,"error":"clone_failed","message":"..."}`。错误码：`project_not_found`、`ambiguous_project`、`not_cloneable`、`invalid_remote_url`、`no_git`、`target_exists`、`path_outside_root`、`too_many_projects`、`timeout`、`canceled`、`clone_failed`。

---

## 6. 主终端解析：让模型知道「账号里的工程」

- **服务端 `startBotParse`**（`lg-server/src/room.ts`）：
  - 由 requester（主终端）终端 id 查 `terminals.user_id`（`SELECT user_id FROM terminals WHERE id = ? AND revoked_at IS NULL`）。
  - 调 `listUserProjects(env, userId)`（`lg-server/src/inventory.ts`），最多 50 条，映射为 `accountProjects: [{ id, name, alias, group, cloneable }]`。
  - **不带 `remoteUrl`**（URL 里可能含凭据，且应由 daemon 自行解析）。
  - 查询失败或无账号归属时省略该字段，不阻断解析；老客户端 `tryParse` 忽略未知字段，向后兼容。
- **主终端模型**：`RemoteBotParseRequest`（`core/chat_core/lib/src/chat_models.dart`）增加 `accountProjects` 字段与解析。
- **提示词**：`RemoteBotAgent._systemPrompt`（`core/app_kit/lib/services/chat/remote_bot_agent.dart`）追加：

```text
账号里的工程（克隆账号工程时用 device_action 调 project.clone，传 projectId 或名称）：
- LGroup（id: prj_xxx，可克隆）
- notes（id: prj_yyy，无远程地址，不可克隆）
```

  并补规则：克隆账号工程优先用 `project.clone`，不要自己拼 `git clone`；主题绑定了分身未下载的工程时，解析会被拒，需先在大厅/空主题克隆。
- 现有提示词已逐条渲染 `request.capabilities`（含 description 与 parameters），`project.clone` 上报后模型能直接看到参数结构。

---

## 7. 协议：复用现有 `projects_report` 帧（agent → 房间 DO）

实施时发现协议里已经有现成的 `projects_report` 帧（`room.ts` 在 `role=agent` 执行连接上处理，内部就是 `reportProjects(member.id, payload.projects)`，同时更新 DO 注册表、D1 账号目录 presence 并广播 `projects_updated`），所以**不需要新增帧**，也不需要改服务端协议。

- 帧形状（与 `ChatProtocol.projectsReport` 一致）：

```json
{ "type": "projects_report", "projects": [ { "name": "LGroup", "remoteUrl": "https://..." } ] }
```

- daemon：`cli.dart` 注入 `onProjectsChanged`，克隆登记后主动补报一次：

```dart
onProjectsChanged: () async {
  final records = await projectRegistry.load();
  client.sendFrame({
    'type': 'projects_report',
    'projects': projectRegistry.report(records),
  });
}
```

- 这样避免了 clone 后调用 `refreshRegistration()` 整体重连打断当前任务；老服务端也已有该帧处理。

---

## 8. 审批与安全

- 复用 `handleBotAgentStep`：`write: true` 使 auth 帧的 `writeCapabilities` 含 `project.clone`；`confirm` 模式弹确认卡；`auto` 仅在 `allowWriteAuto` 且复核器 approve 时放行；`trust` 直接执行。
- 允许的远程地址：`https://`、`ssh://`、`git@host:path`；拒绝 `file://`、`ext::` 与 `-` 开头的值；始终以 `--` 分隔。
- 目标限制在 `projectClone.root` 内（真实路径 + 软链解析后校验）。
- 不覆盖已有目录；不拉子模块（避免顺带执行额外代码）。
- 输出 / 日志 / 注册表外露前对 URL 中的 `user:pass@` 脱敏；不向服务端回传仓库 URL。
- 环境变量清洗用 `sanitizedEnvironment()`。
- 子进程可被任务取消或超时终止；半成品目录清理。

---

## 9. 改动清单（文件级）

### 9.1 共享契约 `lg-agent-worker/packages/capability_core`

- `lib/src/shared_capability_specs.dart`：新增 `project.clone` spec（write、standard、全平台）；文件头注释把「只有 daemon 接」的列表补上它。
- `agent/test/capability_shared_specs_test.dart`：同步分类断言。

### 9.2 分身 daemon `lg-agent-worker/agent`

- 新增 `lib/src/runtime/project_clone.dart`：`ProjectClonePolicy` 读取、`ProjectCloneOptions`、`projectCloneCapabilities()`、`expandProjectRoot` / `safeCloneFolderName`、`_ProjectCloner`（解析 → clone → 注册 → 通知；URL 校验、幂等、取消清理、超时、默认 git 执行器）。
- `lib/src/runtime/runtime_policy_file.dart`：新增 `ProjectClonePolicy`（enabled / root / timeoutMs 默认 10 分钟），解析 `projectClone` 段（相对路径/非法类型回退默认）。
- `lib/src/runtime/runtime_policy_snapshot.dart`：策略快照增加 `projectClone`，随握手带给主终端。
- `lib/src/capability/legacy_capability_bridge.dart`：`kLegacyCapabilityIdMap` 增加 `project.clone → runtime.project.clone`（不投影会命中 `runtime.dart` 的 fail-closed「未进入 canonical 目录」拒绝）。
- `lib/src/runtime.dart`：`longRunning` 白名单加入 `project.clone`，避免被 30 秒默认兜底误杀。
- `lib/src/capability_set.dart`：`buildCliCapabilities` 增加可选 `ProjectCloneOptions? projectClone`；未传（MCP / 旧测试）时**不注册**该能力，保持 MCP 只读中继。
- `lib/src/cli.dart`：serve 装配时传入 `ProjectCloneOptions`（账号清单取自 `AccountInventoryClient.load`，`onProjectsChanged` 发 `projects_report` 帧）。
- **不**加入 `runtime_scan.dart` / `runtime_prelude.dart`（不进脚本面）。
- 新增 `agent/test/project_clone_test.dart`（13 项，临时目录 + 注入 fake executor / loader / readRemoteUrl）：id 与名称解析、缓存未命中刷新、审批拒绝、不可克隆、找不到工程、已登记幂等、同源补登、异源拒绝、失败不脏写、取消清理、非法 URL、`root` 覆盖 / 非法值回退 / `enabled=false`、目录名安全化。
- 同步更新 `test/capability_shared_specs_test.dart`（构造时传 `ProjectCloneOptions`）与 `test/capability_bridge_test.dart`（legacy id 清单加 `project.clone`）。
- 不涉及 `doc/capabilities.generated.md`：该文档只渲染系统目录（`os.*` 等），engineering legacy 能力不进生成物。

### 9.3 服务端 `lg-server`

- `src/shared.ts`：新增 `AccountProjectCatalogItem` / `AccountProjectCatalogSource` 与 `buildAccountProjectCatalog()`（最多 50 条、过滤已删除与空 id/name、截断字段、**不下发 remoteUrl**）。
- `src/room.ts`：`startBotParse` 调 `accountProjectCatalog(requester.id)`（查 `terminals.user_id` → `listUserProjects` → 裁剪），非空时随 `bot_parse` 下发 `accountProjects`；查询失败返回空数组不阻断解析。presence 刷新复用已有 `projects_report` 帧处理，服务端无需新增分支。
- 无需为 `project.clone` 增加能力白名单：`bot.capabilities` / `capabilitySpecs` 来自设备 auth 上报（`sanitizeCapabilitySpecs`）。
- `test/primary.test.ts` 新增 2 项纯函数单测：字段裁剪与不下发 `remoteUrl`；50 条上限与字段截断。

### 9.4 主终端 `LGroup`

- `core/chat_core/lib/src/chat_models.dart`：新增 `RemoteAccountProject`；`RemoteBotParseRequest` 增加 `accountProjects` 字段与 `tryParse` 解析（最多 50 条，缺字段为空）。
- `core/app_kit/lib/services/chat/remote_bot_agent.dart`：
  - `_systemPrompt` 渲染账号工程段（id / 别名 / 分组 / 是否可克隆）与克隆规则；
  - macOS 工具选择修复：只有存在 `runtime.run` 时才写 `device_command` 规则；只有 `runtime.shell` 时改写为「用 `device_action` 调 `runtime.shell`」。
- `core/bot_parser/lib/src/prompts.dart`：`BotParsePrompts.build` 同步渲染账号工程段（保持两套解析 prompt 一致）。
- 测试：`desktop/test/chat_models_test.dart` 新增 `accountProjects` 解析用例；`core/bot_parser/test/bot_parser_test.dart` 新增账号工程渲染用例（均已通过 / 待 CI 跑 desktop）。

---

## 10. 分阶段

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| **P0 链路通** | 共享 spec + daemon `project.clone` + `projectClone` 策略 + 注册 + 复用 `projects_report` 刷新 presence | 未绑工程的大厅里经 `device_action` 调 `project.clone`：仓库出现在 `~/DoBuilder/projects/<名>`、`runtime/projects.json` 有登记、服务端 presence 变为已下载 |
| **P1 一句话** | `bot_parse` 注入 `accountProjects` + 主终端 prompt / 规则 / 错误文案 + 顺手修 macOS `device_command` 提示 | 大厅对 Mac mini 说“克隆账号里的 LGroup”，确认卡确认后完成，总结带落点路径；随后可建绑定该工程的主题派任务 |
| **P2 打磨** | 进度阶段展示、satellite UI「已下载工程」列表、`project.remove` 清理、主终端 Flutter 本地 `project.clone`、`directory` / `depth` 开放 | — |

---

## 11. 验收用例

1. **正常**：账号有 LGroup（有 remoteUrl）；大厅 @Mac mini 一句话 → 完成；落点 `/Users/<u>/DoBuilder/projects/LGroup`；`project.list` 可见；`git.status` 正常。
2. **幂等**：再说一次 → `alreadyRegistered` / `alreadyCloned`，不重复 clone。
3. **不可克隆**：工程无 remoteUrl → 明确说明，不发起 clone。
4. **冲突**：目标目录已有其它内容 → `target_exists`，目录不被改动。
5. **失败**：错误地址 / 无权限 → 明确报错；registry 不脏写，presence 不变。
6. **审批**：`confirm` 弹确认卡，拒绝不下发；`auto` 无 `allowWriteAuto` 不自动放行。
7. **取消**：任务取消 → git 子进程终止，半成品清理。
8. **主题绑定**：克隆并上报后，新建绑定该工程的主题派发任务，不再被 `projectMissingFor` 拦截。
9. **兼容**：旧服务端没有 `accountProjects` 时，手动指定 `projectId` / 名称 / `remoteUrl` 仍可派发 `project.clone`；`projects_report` 是老协议帧，presence 刷新在旧服务端同样生效。

---

## 12. 待确认

1. 默认根目录用 `~/DoBuilder/projects`（与主终端默认一致）还是改成 `~/LGroup/projects`？只改默认常量即可。
2. `depth` 是否保留为对外参数？方案默认完整克隆，`depth` 只在显式传入时生效；如担心模型乱用浅克隆，可改为不对外暴露。
3. 是否一并做 `project.remove`（清理已克隆工程）？
4. `accountProjects` 是否带 `alias` / `group`？建议带（便于“克隆 <别名>”），只多几字节。

---

## 13. 实施记录（2026-12-22）

- **已落地 P0 + P1**（含顺手修 macOS `device_command` 提示）；P2 未做。
- **与方案的偏差**：presence 刷新复用已有 `projects_report` 帧（见 §7），未新增帧；服务端因此没有协议改动，只加了 `bot_parse` 的 `accountProjects` 注入与纯函数裁剪。
- 实际落点：`defaultProjectRoot` / `expandProjectRoot` → `~/DoBuilder/projects`；目录名 `safeCloneFolderName` 与主终端 `_safeFolderName` 同规则。
- 验证：
  - `cd lg-agent-worker/agent && dart test test/project_clone_test.dart` → 13 passed。
  - `dart test test/capability_*_test.dart test/runtime_policy_file_test.dart test/runtime_policy_snapshot_test.dart test/shell_capability_test.dart` → 93 passed（1 skip）。
  - `cd lg-server && npm run typecheck && npm test` → 64 passed。
  - `cd LGroup/core/bot_parser && dart test` → 15 passed；`cd LGroup/core/chat_core && dart test` → 105 passed。
  - `dart analyze`（`chat_models.dart`）与 `flutter analyze`（`remote_bot_agent.dart`）0 issue。
  - `cd LGroup/desktop && flutter test test/chat_models_test.dart` 受本机缺 Windows SDK / native assets 构建失败阻断，未跑，待 CI 复跑。
- 真机待验证（Mac mini）：审批卡与 `confirm`/`auto` 行为、私有仓库凭证（osxkeychain / SSH）、克隆后主题绑定派发任务、`projects_report` 后 presence 是否即时翻成已下载。
