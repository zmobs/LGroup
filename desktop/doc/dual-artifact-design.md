# 双构建产物架构：主力端与分身端

> 状态：P0 已落地（Mac 分身端骨架 + 能力打通），其余阶段待推进
> 目标：把「主力终端 / 分身终端」从运行时角色改成两个独立构建产物。
> 基线：主力端为 Windows；分身端首发 macOS，常驻菜单栏。
> 相关文档：[cross-device-bot-design.md](./cross-device-bot-design.md)、[architecture.md](./architecture.md)、[engineering-module.md](./engineering-module.md)
>
> 更新（2026-12-10）：「同一台机器装两个产物 → 两条终端记录 / 两个机器人」与名额管理部分已由 [cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md) 取代；本文的产物边界、平台裁剪与分身端页面约定仍然有效。
> 更新（2026-12-11）：**名额能力勾选退役**。分身不再按名额裁剪能力，改为「运行时装配 + 审批模式」；`fs/exec/工程 API` 由 [satellite-runtime-engine-plan.md](./satellite-runtime-engine-plan.md) 的 RuntimeEngine 统一提供。
> 更新（2026-12-20）：**Windows 分身产物 = 主终端内置的 headless worker**。主终端分身模式通过 `serve --delegated` + 短期委托票据托管它，不再需要独立 Flutter 分身 UI，也不再列为 `planned` 平台；独立分身仍走 macOS / Linux 现有路线。见 [primary-satellite-delegation-plan.md](./primary-satellite-delegation-plan.md)。

## 0. 结论

同一个仓库产出两个独立安装包 / 可执行程序：

- **主力端 DoBuilder**：唯一的带数据终端。持有数据目录、密码库、日记、相册、曲库、备份配置和 Worker 注册身份 `primary`。
- **分身端 DoBuilder Agent**：不持有主力端数据的后台执行节点。不备份、不恢复、不解锁；接受主力端下发的受控任务，使用插件、应用、任务、云端四类能力，Worker 注册身份 `satellite`。另开放**本机工程**能力：在本机磁盘的工程目录上运行工程声明的能力（见 §4.4）。这些能力仍由 daemon 承载，但分身 UI 侧栏只保留「分身对话」；浏览 / 管理入口收回主力端，本机运行状态、派发任务、定时任务与能力清单放在分身设置页。

不做「主力和分身替换」，不做数据源共享，不做多端备份合并。要换主力就安装主力端并走一次既有恢复流程；分身端永远保持无**主力端**数据。「无数据」指不持有主力端的数据目录与用户资料，不指本机工程的工作副本。

本文取代此前讨论中的“共享数据源 / 租约选主 / 角色晋级”方向：那套方案解决的是“多端都有数据”的一致性问题，本方案从源头取消了这个前提。

## 1. 设计原则

1. **构建期定边界**：产物类型由构建入口与编译常量决定，不靠运行时开关；分身端代码路径里不装配数据服务。
   > 运行期的桌面「分身模式」是主终端席位下的受控运行态（见 [multi-primary-terminal-plan.md](./multi-primary-terminal-plan.md)），不改变产物与主力数据边界；它不是分身产物，也不占分身名额。
2. **数据只在主力端**：分身端没有 `do_builder.db`、没有 `diary/`、没有备份目标，也不参与任何数据同步。
3. **能力按运行时装配**：分身端注册它实际能执行的动作；不再由主终端按名额勾选。需要主力数据的能力仍然不注册。写操作由名额审批模式（`confirm / auto / trust`）控制，不再有第二层能力白名单。
4. **复用现有任务通道**：`bot_task` / `bot_response` 与设备自注册机制已经存在，分身端只是把 `role=agent` 的连接固定到无数据产物上。
5. **服务端二次校验**：客户端装配限制是第一道闸，Worker 依据上报的产物类型与能力清单再做一次过滤；两边都不信 LLM 生成内容。
6. **无人值守优先**：分身端默认没有人在本机确认。写操作必须基于主力端预先授权的已保存任务或应用动作，不开放自由写脚本。

## 2. 两个产物

### 2.1 构建入口

```
lib/main.dart          → DoBuilder（主力端）
lib/main_agent.dart    → DoBuilder Agent（分身端）
```

用编译常量标识产物：

```dart
const String kArtifact = String.fromEnvironment(
  'DOBUILDER_ARTIFACT',
  defaultValue: 'primary',
);
```

构建示例：

```bash
# 主力端（Windows 日常使用）
flutter build windows -t lib/main.dart
# 分身端（当前只验收 macOS）
flutter build macos -t lib/main_agent.dart \
  --dart-define=DOBUILDER_ARTIFACT=satellite
```

两个产物可以装在同一台机器上做联调；因此分身端使用独立的单实例锁（状态目录 `agent/`、端口 47831），不能复用主力端 `rootDirectory` 下的锁文件与 47811 端口，否则主力端和 Agent 会互相挤掉。

### 2.2 装配边界

| 组成 | 主力端 | 分身端 |
|---|---|---|
| 完整导航 UI | 是 | 否，只有菜单栏 + 一个设置窗口 |
| `AppPaths` 数据目录 | 是 | 否，改为独立的 Agent 目录 |
| `VaultSession` / 主密码解锁 | 是 | 否 |
| `DiaryRepository` | 是 | 否 |
| `ProjectRepository` | 是，指向主力端数据目录 | 是，指向 `agent/projects/`（本机工程清单） |
| `BackupService` / `AutoBackupScheduler` | 是 | 否，不配置任何备份目标 |
| `AlbumLibraryService` / 曲库 | 是 | 否 |
| `RemoteBotAgent` | 可选注册为 `primary` 助手 | 必装，注册为 `satellite` 助手 |
| `ChatService` | `role=chat` + 可选 agent | `role=agent` 常驻 |
| `AppManagerService` / `AppInvocationService` | 是 | 是，但指向 Agent 自己的应用注册表 |
| `AutomationTaskScheduler` / `TaskCenterService` | 是 | 是，指向 Agent 自己的任务存储 |
| `DiaryReminderService` | 是（用户日记提醒） | 是，但目录是 `reminders/`，只用存储与调度，没有日记内容 |
| `BotCapabilities` | 全量，按本机开关 | 仅 `kSatelliteCapabilityIds` 白名单 |
| LLM 配置 | 由本机用户提供 | 不需要；只执行主力端下发的结构化任务，不装配模型客户端 |

共享代码范围：`core/`、`services/chat/`、`services/apps/`、`services/plugins/`、`models/`、`BotCapabilities`、`DeviceTaskRegistry`。不共享主力端的数据层与备份层。

## 3. 分身端目录结构

分身端不使用主力端的数据目录，只用一个小型配置目录：

```
~/Library/Application Support/DoBuilder/agent/   # macOS
  config.json               # Worker 地址、显示名、大模型（Key 为设备密钥密文）
  chat/credentials.json     # 终端凭据，落盘前经 SecretProtector 保护
  bot_capabilities.json     # 能力开关（白名单里的项启动时强制打开）
  write_policy.json         # 写操作确认策略
  automation_tasks.json     # 本机已保存任务
  reminders/                # 提醒的元数据库（复用日记提醒的存储与调度）
  apps/                     # 应用注册信息，安装包按需
  logs/                     # AppLogger
  projects/                 # 本机工程：清单、分组、能力指纹、任务记录、脚本日志
    config.json             # AppConfig：quickTools 等（AgentSettings 的 config.json 在上级目录）
    recent_projects.json
    project_groups.json
    task_records.json
    logs/quick-tools/
```

明确禁止出现：`do_builder.db`、`diary/`、`album/`、`vault_folders/`、`backup_config.json`、`backup_state.json`。这条约束由组合根守卫：`AgentRuntime` 里不出现主力端数据服务，也不引用 `VaultSession` / `BackupService`。`projects/` 只存本机工程的**引用与执行记录**，不复制工程源码、不是主力端数据的镜像。

## 4. 能力边界

### 4.1 分身端能力（不再按名额勾选）

| 用户可见分组 | 现有 / 新增能力 | 说明 |
|---|---|---|
| 云端 | `ChatService(role=agent)` | 接收 `bot_task`，回传 `bot_task_status` / `bot_response`；不是 `BotCapabilities` 动作 |
| 任务 | `tasks.list`、`device.runtime.status`、`automation.run` | 读取 Agent 自己的任务台账，执行 Agent 本机已保存任务 |
| 应用 | `app.status`、`app.invoke` | 只覆盖应用目录里声明了 macOS 支持的应用 |
| 插件 | `plugin.invoke` | 受控插件入口，首批只有 `logs / tail`、`network / public_ip` 两个只读动作 |
| 提醒 | `reminder.create` | 写操作，走聊天室确认卡片；到点用 macOS 系统通知弹出 |
| 本机通知 | `notify` | 落到系统通知，用来验证任务确实在分身执行 |

能力由分身端运行时装配：`BotCapabilities` 构造时不再传 `allowedActionIds`，注册什么就上报什么。主终端只按设备上报的动作派发；名额只保留 `approvalMode`（`confirm / auto / trust`）与聊天通道开关。

### 4.2 明确禁止

分身端不注册、不接受、不执行：

- `diary.read`、`backup.status` 等依赖主力数据的只读能力；
- `project.list` / `git.status` 作为**远程派发能力**——本机工程页（§4.4）可用，但主力端不能远程命令分身查询其本机工程；
- 任何读写主力数据目录、密码库、相册、曲库的能力；
- 任意 `fs` / `exec` / 自由脚本不再由「能力白名单」禁止，而是收进 RuntimeEngine 的宿主 API：路径 jail、命令白名单、读/写模式与服务端审批（见 [satellite-runtime-engine-plan.md](./satellite-runtime-engine-plan.md)）；
- 回收站、备份恢复、数据目录切换；
- 未经白名单的聊天文件下载与上传——避免把文件通道当成绕过能力边界的后门。

### 4.3 `plugin.invoke`

插件页里的插件大多依赖界面（打开页面、拖拽、预览），分身端没有窗口，因此只把
「有明确输入输出、能在后台跑完的只读动作」登记进白名单，入口与 `app.invoke` 同构：

```jsonc
{
  "capability": "plugin.invoke",
  "params": {
    "plugin": "logs",
    "action": "tail",
    "args": { "lines": 120 }
  }
}
```

约束与实现：

- 白名单在 `lib/services/plugins/plugin_actions.dart` 的 `PluginActionRegistry` 里，新增动作必须显式登记；
- 每个动作声明参数 schema；`plugin.invoke` 的工具说明由注册表生成，不会出现说明与实现漂移；
- 单次输出上限 12000 字符，超长截断并标注总长度，避免把整份日志倒回聊天室；
- 首批只开只读动作：`logs / tail`（读运行日志）、`network / public_ip`（公网 IP 与局域网地址）；
- 写类插件动作留到 P3，与预授权、审计一起做。

### 4.4 本机工程能力

分身端保留同一套本机工程服务供 daemon 执行，但 UI 不再挂载 `ProjectsPage`，只对本机磁盘上的工程执行声明的能力：

- **数据边界**：最近工程清单（`recent_projects.json`）、分组、能力执行指纹、任务记录与脚本日志全部写在 `agent/projects/`，与 `AgentSettings` 的 `agent/config.json` 和主力端数据目录三处隔离；`app_artifact.dart` 的 `isSatelliteArtifact` 决定装配分支，运行期不可切换。
- **能力边界**：Git 保持只读查看（除工程模块既有的 `push` / `fetch` 两个显式例外），`capabilities.json` 声明的构建 / 运行 / 发布按 `engineering-module.md` 的脚本契约执行；macOS 上 `.sh` / `.dart` 可用，`.ps1` 明确拒绝（见 `script_runner.dart`）。
- **注入接缝**：`ProjectsPage` 的 `capabilityService` / `quickTools` 与 `QuickToolsService` 的 `taskCenter` 都是可选注入；主力端不传时沿用全局单例，行为不变。分身端由 `AgentRuntime` 注入指向 agent 目录的实例，供 daemon 侧执行使用；页面本身不再在分身端挂载。
- **不下发**：本机工程能力不进 `kSatelliteCapabilityIds`，主力端不能通过 `task.dispatch` 远程触发；工程产物与执行结果只留在分身本机，不回传主力端。

## 5. 任务下发与结果回传

沿用现有 Worker 路由，不改协议骨架：

```
主力端 --@分身助手 / 结构化任务--> Worker Room DO --bot_task--> 分身端 Agent
分身端 --bot_task_status / bot_response--> Worker --broadcast--> 主力端
```

- 设备自注册时，`auth` 帧的 `device` 档案增加 `artifact: primary | satellite` 与 `capabilities` 白名单。
- Worker 只允许**服务器主终端（`server_owner`）**向 `satellite` 派发白名单内的能力；`artifact` 只用于设备展示与兼容兜底，不作为派发授权依据（客户端自报可伪造）。客户端执行前再校验一次。
- 排队任务在投递前按 `server_owner` 复核，非主终端派下的直接作废，避免升级前遗留的排队任务在主终端离开后被执行。
- `bot_response` 只回结构化结果摘要，不回本地数据文件。
- 主力端收到结果后，自行决定是否写入日记或工程记录；归档动作发生在主力端。

### 5.1 结构化任务入口

自然语言 @ 入口保留兼容，但无人值守场景建议主力端直接下发结构化任务：

```jsonc
{
  "type": "task.dispatch",
  "taskId": "tsk_...",
  "capability": "app.invoke",
  "params": { "app": "rustdesk", "action": "rustdesk.connect", "args": { "peerId": "123456789" } },
  "confirm": "preauthorized"
}
```

结构化任务不经过分身端 LLM，能避免模型误选能力或编造参数；LLM 仅作为可选的兼容入口。

## 6. 写操作与预授权

现有写操作依赖本机弹窗确认，分身端无人值守时会卡住。规则如下：

- 分身端只接受**主力端预先勾选并保存**的自动化任务与应用 / 插件动作；
- 授权记录同时存在 Agent 的 `config.json` 与 Worker 的设备记录里，执行时两边都校验；
- 已授权动作执行时不再逐次弹窗，但必须写 `AppLogger` 与 `task_records.json`，结果回传主力端；
- 自由写脚本、任意路径文件写入、未登记的应用调用一律不允许；
- 主力端可以远程撤销整个分身的凭据，撤销后 Agent 停止接收新任务；在途任务按本地预算超时退出。

## 7. 启动与生命周期

- 分身端是「菜单栏常驻 + 一个主窗口」，主窗口与主力端同一套壳：左侧 `AppSidebar`
  加页面区，侧栏是平铺的「图标 + 文字」单行条目，按「终端／数据／能力」三组顺序
  排列；分组只做视觉分隔、**不折叠入口**，所有分区一屏可见（分身端小窗口下由列表
  自身滚动）。`终端` 组含 `云端`（终端聊天室）与 `终端平台`：主力端两者都显示，
  分身端只显示 `云端`，因此它仍在侧栏最上方。选中态只加一层 primary
  浅色底。`大盘` 虽属能力组，但依赖主力端全局 AppConfig /
  TaskCenterService，暂不开放。设置不再是唯一界面，而是侧栏底部的齿轮 + 「设置」文字
  （`AgentSettingsPage`）。
- `云端` 直接复用主力端的 `ChatPage`，分身额外握一条 `role=chat` 连接代表「这台终端
  的人」：看得到房间历史、能人工发消息。任务投递仍走 `RemoteBotAgent` 的
  `role=agent` 连接，服务端按 role 定向，成员名册里只显示 chat 这条，不会一个人
  两个身份。`ChatPage` 在分身端以 `autoProvision: false` 启动，没有凭据时提示
  「等主终端配对」，不再引导填 Worker 地址。
- `工程` 复用主力端 `ProjectsPage`：打开 Mac 本机目录、看 Git 状态 / 改动 / 历史、
  编辑文件，并运行工程 `capabilities.json` 声明的能力；数据落在 `agent/projects/`。
- `任务` / `应用` / `插件` 只读：展示分身本机的任务台账、当前平台可用的应用与已
  开放动作，不提供新建、安装、编辑入口——配置在主力端，分身只执行白名单动作。
- 关闭窗口只是隐藏到菜单栏（复用 `TrayService`，托盘文案由 `appLabel` / `exitLabel` 区分），
  进程继续接任务；只有菜单栏里的「退出」才真正结束。
- `--autostart` 启动时窗口直接隐藏，只留菜单栏图标。
- macOS 上目前仍会显示 Dock 图标；要做成纯菜单栏应用，需要给分身端一个独立的
  `Info.plist`（`LSUIElement=YES`）与 bundle id，属于打包阶段的事。
- 启动不要求主密码，不弹解锁对话框；设备密钥从钥匙串读取，失败时拒绝写明文。
- 网络断开时按现有指数退避重连；`ready.pendingTasks` 只补未过期且仍在白名单内的任务。

### 7.1 接入方式（已实现）

- **分身不填 Worker 地址，也不自己申领终端**：主力端在「设置 → 云端服务 → 分身旁设备」
  生成一条带域名的配对串 `dobuilder://pair?u=<https地址>&c=<6位码>`（同时显示二维码），
  分身粘贴一次即继承房间与新终端身份。码 TTL 5 分钟、一次性。
  - 服务端：`POST /api/pair/offer`（需主终端凭据，返回 6 位码）→
    `POST /api/pair/claim`（只凭码鉴权，服务端替分身创建 `terminals` 行并返回
    `id`/`token`/`room`）；`GET /api/pair/state?room=` 返回主终端与已绑定分身状态。
  - 码存 D1 的 `pairing_codes`（`server/migrations/0004_pairing.sql`）；同一主终端在同一
    房间只保留最新一条有效码，重新生成即作废旧码。
- **配对前先校验主终端存在**：服务端以**已认领的 `server_owner`** 判定房间有没有主终端，
  未认领则拒绝接入（避免一台没有主终端的分身自说自话）。只有旧部署没有 `owner` 表时
  才回退产物类型判定。判定按「owner 已认领」而不是「此刻在线」，否则主终端关机就把
  分身锁死；在线与否只做状态展示。旧客户端不上报 `artifact` 也不影响配对。
- **分身不需要大模型**：LLM 只在主力端，主力端把自然语言翻成
  `{capability, params}` 走 `task.dispatch` 下发，分身按白名单直接执行并回结构化
  结果摘要。这要求先落地结构化任务通道，否则摘掉 LLM 会退化成「只会报错」。
  分身回复的文案由分身模板生成（服务端只认 owner 的回答），主力端要解读就另发消息。


## 8. 部署与升级

- 两个产物独立发版，版本号里带产物标识：`DoBuilder 1.x` / `DoBuilder Agent 1.x`；
- Agent 体积小、升级可以静默；主力端保持现有发布节奏；
- 配置格式必须带 `version` 字段，新增字段只允许追加，不允许改语义；
- 同一台机器同时安装两个产物时，配置目录互不可见，Worker 上表现为两条终端记录。

## 9. 非目标

- 不做主力 / 分身角色替换；
- 不做多端共享数据源、快照同步、冲突合并；
- 不做分身端备份、恢复、回收站；
- 不做分身端数据下载和缓存；
- 不做自动选主或租约协议。

## 10. 分阶段落地

| 阶段 | 内容 | 验收标准 | 状态 |
|---|---|---|---|
| P0 骨架 | `main_agent.dart`、独立 Agent 目录、产物编译常量、单实例隔离、只注册白名单能力 | 两个产物可同机安装；Agent 启动无解锁弹窗；Agent 目录没有 `do_builder.db` | 已完成 |
| P1 通道 | `artifact` 上报、结构化 `task.dispatch` | 主力下发 `app.invoke` / `automation.run`，Agent 执行并回结果 | 已完成 |
| P2 插件 | `plugin.invoke` 白名单、schema、输出上限 | 未登记的动作被拒；超长输出被截断并标注 | 已完成（首批两个只读动作） |
| P3 预授权 | 写动作授权记录、审计、远程撤销 | 已授权动作无人值守可执行；未授权动作被拒；撤销后不再接新任务 | 待做 |

## 11. 测试策略

- **组合根测试**：断言 Agent 装配里不出现 `BackupService`、`DiaryRepository`、`VaultSession`、`AlbumLibraryService`、`AutoBackupScheduler`；断言 Agent 目录不创建数据文件。
- **能力边界测试**：`BotCapabilities` 对 Agent 只返回四类白名单动作；`diary.read` 等被明确拒绝。
- **服务端测试**：`artifact=satellite` 的设备记录收到非白名单能力派发时拒绝；`artifact=primary` 不受影响。
- **集成联调**：同机跑两个产物，主力发任务 → Agent 执行 → 结果回主力；主力数据目录内容与任务前后一致。
- **升级测试**：Agent 配置追加字段后旧版本可忽略；远程撤销凭据后 Agent 停止接任务。
- **质量门禁**：沿用 `./tool/check.ps1`。

## 12. 风险与约束

| 风险 | 处理 |
|---|---|
| 共享代码导致误装配数据服务 | 组合根按产物分层，测试守卫；Agent 入口不引用数据层 |
| 两个产物同机互相挤掉 | 独立单实例锁名与开机自启项 |
| 插件成为数据外泄后门 | `remoteCallable` 白名单 + schema + 输出上限 + 审计 |
| 无人值守写操作失控 | 仅预授权动作，禁止自由写脚本，远程可撤销 |
| 任务结果误写入分身 | 归档统一在主力端；分身只回结构化摘要 |
| LLM 误选能力 | 结构化任务优先，LLM 仅兼容入口，执行端仍校验 |
| 首次启动卡在 macOS 钥匙串授权框 | 换签名或首次运行会弹系统授权，未点「允许」前启动流程阻塞、窗口空白。启动已加 8 秒超时并降级提示；正式分发应固定签名，或把钥匙串初始化放到界面首帧之后 |

## 13. 已定与待定

已定（本次实施确认）：

1. 分身端首发 macOS，日常主力端仍是 Windows；两个产物不在同一台机器上运行也能联调。
2. `plugin.invoke` 首批只开 `logs / tail`、`network / public_ip` 两个只读动作。
3. `reminder.create` 纳入分身能力组，提醒只存在分身本机，到点用 macOS 系统通知。
4. 写动作按动作粒度确认：分身无人值守时由主力端在聊天室里点确认卡片。

待定：

1. 分身端接入开机自启（macOS LaunchAgent）与纯菜单栏形态（`LSUIElement`）。
2. 结构化 `task.dispatch`：不改 Worker 也能跑通，但省掉对分身的 LLM 依赖。
3. 分身端是否需要读主力端任务的只读镜像（当前只读自己的任务台账）。
