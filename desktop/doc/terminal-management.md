# 终端管理：一个入口、一台设备一个实例

> **2027-01 收敛说明**：桌面/共享层已固定 Hub 模式并移除旧云端 Room 回退、旧云端 `terminal_slots` 席位卡、6 位码配对码面板与 `PairingService` 发码/席位接口；当前终端页只维护 Hub 本地分身（`hub.satellites.*`），实现以 [primary-hub-satellite-unification.md](./primary-hub-satellite-unification.md) 为准。本文以下内容仅作 2026-12 历史设计记录。
>
> 状态：历史（Hub 收敛前） ｜ 最后更新：2026-12-21 ｜ 适用范围：主力端「终端平台」页（`lib/screens/terminal_platforms_page.dart`）
> 相关：[cloud-presence.md](./cloud-presence.md)（在线判定）｜[cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md)（配对与派发协议）｜[satellite-cli-first-consolidation.md](./satellite-cli-first-consolidation.md)（产物分发与引导安装）
> **插件边界**：桌面主终端 / 移动主终端的定义沿用服务端 `primaryKindForPlatform`（windows/macos/linux → desktop，harmonyos/android/ios → mobile）；插件只允许桌面主终端承载，判定口径见 [plugin-host-boundary.md](./plugin-host-boundary.md)。

## 0. 四个名词：平台是目录，实例是席位

| 名字 | 定义 | 不是什么 | 当前范围 |
| --- | --- | --- | --- |
| **主终端平台** | 存在主终端产物、可运行主力端的系统平台；构建与能力维度的静态目录项 | 不是一台具体设备，不占账号实例数 | `kPrimaryTerminalPlatforms`：Windows、鸿蒙 |
| **主终端实例** | 账号下一个主终端席位（`terminal_slots` 中 `is_primary=1` 的一行）及其绑定终端，也就是用户看到的一台具体主终端 | 不是平台，不是分身 | 每账号最多 2 个；可同时在线，但同一时刻只有 1 个激活 |
| **分身平台** | 存在分身产物、可运行无头 Agent / 分身端的系统平台 | 不是实例，不是主终端 | `kSatelliteTerminalPlatforms`：macOS、Linux、Windows 均已支持 |
| **分身实例** | 账号下一个分身席位（`terminal_slots` 中 `is_primary=0` 的一行）及其绑定终端，是具体的执行节点 | 不是账号，不是第二台主终端 | 每账号最多 4 个；主终端生成内嵌配对码的一键安装命令，目标设备接入后绑定 |

- **平台**是静态目录（`core/platform_core/lib/terminal_platforms.dart`；服务端校验同构目录在 `../lg-server/src/platforms.ts`），只说明「这个系统上有没有这种角色的产物」。
- **实例**是账号下的运行时对象：一个实例 = 一个终端席位（`terminal_slots` 唯一账本的一行）。未接入、待配对、离线、已停用都仍是实例并占分身实例数；绑定设备后才由 `terminals` 凭据接入。同一台物理机跑多个实例时（例如多个 `--instance`），每个实例各占一个席位。
- 同一平台可以同时出现在两个角色的目录里，状态分别判定：**Windows 是已支持的主终端平台，也是已支持的分身平台**。判断实例的角色看它占的是主终端席位还是分身席位，不看平台名。
- 当前平台矩阵：

| 平台 | 主终端平台 | 分身平台 |
| --- | --- | --- |
| Windows | 已支持 | 已支持（仅无头 worker，无独立 Flutter 分身 UI） |
| 鸿蒙 | 已支持（`harmony_primary/`，仅云端模块） | — |
| macOS | — | 已支持 |
| Linux | — | 已支持 |

> Windows 分身只出无头 worker（`dobuilder-agent.exe serve`），不出独立的 Flutter 分身 UI：
> 安装走 `lg-agent-worker` 的 `agent/deploy/windows/install.ps1`（登录自启计划任务，
> 不装 Session 0 服务），配对用 `dobuilder-agent.exe pair`（也可以直接执行主终端生成的一键安装命令自动完成）。
> 主终端「分身模式」内置同一份 `worker/windows`，通过 `serve --delegated` 委托执行，与独立分身实例是两条路径。
> 实现范围（P0–P5，2026-12-16）与待回归项（P6）见 `doc/windows-agent-plan.md`。

主终端实例的**登录**与**激活**是两件事：每账号最多 2 个主终端实例可以同时登录、同时在线；
同一时刻只有一个处于**激活**状态（服务端 `control_lease.holder_terminal_id`，内部字段仍沿用
`holder`），由其负责自然语言解析、任务派发、审批与配置，其余在线主终端实例为**待机**（保留
聊天与读取）。激活者可以在控制权横幅中指定在线继任主终端定向移交（`control.handoff`）；
激活者掉线超过宽限后，服务端按主终端席位顺序（`created_at ASC, id ASC`）自动把租约交给
在线待机主终端；激活者在线时待机端不能强抢，原激活者回线也不自动抢回。详见
[multi-primary-terminal-plan.md](./multi-primary-terminal-plan.md) §5。

## 1. 为什么收在一处

历史上「终端管理」是聊天页右上角的一个弹窗（「终端与机器人」，`widgets/terminal_slots_card.dart`，已删除），
带来四个具体问题：

| 现象 | 原因 |
| --- | --- |
| 装好分身却找不到配对入口 | 终端平台页只列「已认领且未停用」的名额，未接入的那台在这一页不存在，只能进聊天室弹窗找 |
| 配对码看一眼就没了 | 码只存在弹窗的内存里，还渲染在整张卡片最底部；关掉弹窗或重启只能重新生成（旧码作废） |
| 「分身说没配对、主终端说离线」 | 服务端已绑定 `terminal_id`、设备却没存下凭据时，状态停在 `offline`，既拿不到「生成配对码」，也和真掉线共用一句话 |
| 「我坐在这台机器前，它却说离线」 | 主终端只进过「云端」页才连 WS 发心跳，没连上时服务端 90 秒后判 `offline` |

因此：**准入属于终端，会话属于聊天室。**

- **终端平台（主力端侧栏「终端」组）**：实例、一键安装命令与配对码、凭据、能力与审批、解绑/删除/恢复、本机云端连接、任务派发。
- **云端聊天室**：消息、群组、成员、@ 提及。顶栏只留「在线终端」成员抽屉；终端实例与配对码统一在「终端」页管理，
  聊天页不再重复跳转入口；连接状态由页面自动维护，断开/错误时头部给「重连」按钮。
- **分身端**：只读。没有凭据时停在「绑定主终端」，文案指向主力端的「终端平台」。

## 2. 页面结构

```
终端                              [预置常用分身] [+ 新增分身]
账号下的桌面终端 / 移动终端 / 分身

当前账号  foo@example.com                                  [账号页]
  主终端实例  2 / 2    在线 2 · 激活：主力端 PC
  分身实例    2 / 4    在线 1 台
  账号拥有全部终端实例：主终端负责解析、派发与审批，分身负责执行任务。

本机云端已连接 / 未连接（未连接时给「连接云端」）

主终端席位
  两个主终端槽位固定占一行：桌面主终端在左（占 2/3）、移动主终端在右（占 1/3）。
  未登录只显示空槽位，不展示在线状态；登录后显示实例与真实平台
  （移动槽位可能是 Android 也可能是鸿蒙，由登录设备决定）。

  ┌ 桌面主终端  [Windows] ────────────┐  ┌ 移动主终端 ───────────┐
  │ ● 主力端 PC  本机  激活  在线      │  │ 这个槽位还没有终端接入：  │
  └──────────────────────────────────┘  └ 登录账号后自动显示。 ────┘

分身
  分身实例：账号下最多 4 个，去掉平台分组后网格展示，一行 4 个，卡片等宽等高（固定高度 156）。
  ┌ ● Mac mini  macOS 待配对 › ┐ ┌ ● 云服务器  Linux 离线 › ┐ ┌ 空席位 [+添加分身] ┐ ┌ 空席位 [+添加分身] ┐
  （卡片只放摘要；点击卡片打开弹窗看安装命令、复杂任务与全部操作）
```

- **账号资源卡**（顶部）：显示当前账号（邮箱 / 账号页入口）、`主终端实例 x/2`、
  `分身实例 y/4`、在线数量和当前激活主终端摘要；把「账号拥有实例、平台只是产物目录」
  的模型直接摆出来。
- **主终端**按槽位展示：桌面主终端与移动主终端各 1 个槽位固定占一行（桌面 2/3、移动 1/3）。
  槽位归属优先读服务端下发的 `primaryKind`（desktop / mobile），缺失时按平台兜底
  （鸿蒙 / Android / iOS 视为移动）。未登录时只显示空槽位，**不展示在线 / 离线**；
  登录后槽位里显示实际终端实例与平台标签。主终端行保留原地展开摘要与操作。
- **分身**去掉平台分组，直接按实例网格展示，一行 4 个（窗口变窄时按可用宽度收列），
  每个槽位（含空席位）强制同宽同高，避免刚建完实例时卡片大小参差。
- 分身实例未满时用**空席位占位卡**补足，点「添加分身」打开新建表单；新建完成后自动生成
  配对码、把一键安装命令复制到剪贴板，并直接打开该实例弹窗展示安装命令。
- 实例排序：在线 → 待配对 → 未接入 → 已绑定从未上线 → 离线 → 已停用（`slotOrderRank`）。
- 「当前账号」通过主壳注入的 `AccountController` 读取邮箱；没有账号信息时退回显示
  凭据里的账号标识。`onOpenAccount` 提供时给出「账号页」按钮。
- 主终端槽位里显示实例与**实际平台标签**（Windows / Android / 鸿蒙等）；分身卡片展示
  平台标签与状态词；能力差异由 cube（`core/capability_core`）表达，不进入列表。
- 分身不再按 `kTerminalPlatforms` 分组；目录外的平台 id 与「未指定平台」的旧席位照常
  作为一个槽位显示，**不能丢**。
- 分身卡片**只展示摘要**：状态点、名称、平台与状态标签（本机额外标「本机」）、
  在线但不可执行复杂任务的原因标签、预期产物不一致时的「产物不一致」标签，以及两行
  下一步提示；编辑入口、详情与操作按钮都不直接铺在卡片上，**点击卡片后在弹窗里出现**。
- 在线只代表有连接，不等于能执行复杂任务：在线分身若缺少 `app.invoke`（典型是
  无头 Agent）或动作清单，卡片与弹窗会补一个原因标签（如「未开放「调用应用」」）
  并给下一步说明。判定与聊天室新建复杂任务共用
  `lib/services/chat/complex_task_readiness.dart`。
- 点击分身卡片打开的弹窗里列出**以它作为唯一执行终端的复杂任务**（最近活动在前），
  点一项切到聊天室并选中该群，复用原会话；操作按钮、安装命令面板与预期产物提示也在弹窗里。
- 主终端行的原地展开状态按实例 id 记在页面里（`_expandedPrimary`），20 秒轮询与切分区
  不会把用户的选择改回去；分身弹窗内的状态（配对码、忙碌态）跟随页面状态刷新。
- 「本机」按 `terminalId == 本机凭据.terminalId` 认，**不按平台猜**：同一平台可以有多台实例。
- 在线状态只读服务端下发的 `status`；房间推送 `device_status` 到达时立刻补拉一次实例列表
  （留 1 秒余量等 D1 写完），另有每 20 秒一次兜底轮询。推送里的在线位只是「该补拉了」
  的触发信号，不是第二套判定。
- 产物索引（`/api/artifacts/latest`）最多每 5 分钟拉一次，只用于新建/编辑实例时选预期产物
  以及提示「预期与当前最新不一致」；读不到索引不影响实例列表与安装。

## 2.1 席位账本与配额（2026-12-14 收口）

一个账号 = 最多 2 个主终端席位 + 最多 4 个分身席位。**`terminal_slots` 是唯一配额账本**，
`terminals` 只是凭据记录；所有入口都走 `server/src/seats.ts`，不允许再直接
`INSERT/UPDATE terminal_slots`。

- 新建席位用一条带 `COUNT` 条件的 `INSERT ... SELECT` 原子完成，并发不会超限；
- 恢复已停用席位也走 `restoreSatelliteSeat`，先检查配额再清 `revoked_at`；
- 删除席位会同时吊销绑定终端，不再留下“有设备、没席位”的幽灵；
- 吊销后 `terminals` 行仅作审计锚点保留，`GET /api/me/terminals` 与账号页
  「我的设备」只返回 / 展示当前有效设备，不再回显已吊销凭据；
- `GET /api/terminals/slots` 与 `GET /api/me/terminals` 都返回
  `limits: { primaries, primaryUsed, primaryRemaining, satellites, used, remaining }`，
  账号页和终端读同一份投影；
- 迁移 `0022_terminal_seat_unification.sql` 回填 `user_id`、去重、清理孤儿终端，
  并加唯一索引：一个终端最多一个有效席位、一个账号最多一个有效主席位；
- 账号体系启用后 `/admin/api/terminals` 的写操作返回 409，只保留只读，
  引导期仍可用；`POST /api/terminals` 仍只在未认领主终端时开放。

界面：账号资源卡显示 `主终端实例 x/2`、`分身实例 y/4` 与在线/激活摘要；满额时点
「新增分身」直接提示，不打开表单；「预置常用分身」只补剩余席位，不会建一半再报错。
分身槽位网格一行 4 个，不再按平台卡片展示 `实例 n` 与平台产物状态。

## 3. 状态到动作

分身卡片点击后打开弹窗，以下动作都在弹窗内：

| 界面状态 | 判定 | 主操作 |
| --- | --- | --- |
| 本机（主终端行） | `boundToTerminal(凭据.terminalId)` | 改名称、详情；永不显示「离线」，只显示「在线 / 云端未连接」 |
| 未接入 | `unclaimed` | 生成一键安装命令（把配对码内嵌进安装命令并复制；也可展开手动配对） |
| 待配对 | `pairing` 未过期 | 弹窗展示一键安装命令、倒计时与手动配对折叠区；可「换一条」 |
| 待配对已过期 | `pairing` 且 `codeRemaining == 0` | 重新生成 |
| 已绑定 · 从未上线 | `offline` 且 `lastSeenAt == null` | **重新配对**（解绑 + 生成新码与安装命令） |
| 离线 | `offline` 且有 `lastSeenAt` | 重新配对 / 详情 / ⋯（编辑实例、解绑、重新签发、删除） |
| 在线 | `online` | 派发（设备就绪时）/ 详情 / ⋯ |
| 已停用 | `revoked` | 恢复（重新占一个配额，满额 409）、删除 |

## 4. 一键安装与配对码面板

- 新建实例时可在「分身构建产物」里选当前平台的最新产物；只把 `ExpectedArtifact`
  写入实例 `extra` 的 `artifact.platform / artifact.arch / artifact.kind / artifact.sha`，
  **不做严格锁定**：安装始终取服务器最新产物，若与预期短 SHA 不一致，卡片标
  「产物不一致」，弹窗顶部给出「预期产物 xxxxxxx，服务器当前最新是 yyyyyyy」提示。
- 生成配对码后，主终端把一次性的 6 位码**内嵌进一键安装命令**并复制到剪贴板：
  - Linux / macOS：`curl -fsSL '<server>/api/artifacts/install.sh' | bash -s -- --server '<server>' --code '<code>' --platform '<platform>' [--arch '<arch>']`
  - Windows：`powershell -NoProfile -ExecutionPolicy Bypass -Command "& ([scriptblock]::Create((irm '<server>/api/artifacts/install.ps1'))) -Server ... -Code ... -Platform 'windows' ..."`
  - 目标机器执行后：排队换取 10 分钟下载票据 → 下载最新产物 → 校验 SHA256 → 解压 →
    调用包内安装脚本（Linux systemd / macOS LaunchAgent / Windows 计划任务）→ 写入配对凭据 → 启动常驻服务。
  - 配对码本身有效期 **30 分钟**，是一次性引导凭据；服务端只在有效期内回读 `pairingCode`，
    领取后作废并在弹窗里切换为已绑定状态。
- 弹窗里的 `InstallCommandPanel` 展示安装命令、秒级倒计时（不足 60 秒转警告色，过期标「已过期」）
  与「复制安装命令 / 换一条」按钮；不支持一键安装命令的平台退回提示 + 手动配对面板。
- **手动配对**折叠收在「手动配对（没有一键安装时）」里：6 位码三位一组（`428 137`）、
  二维码、复制 `dobuilder://pair?u=&c=` 配对串、放大显示，作为老设备/特殊环境的兜底。
- 码的来源有两处：本次会话生成的（`_codes`），以及服务端在有效期内回读的 `pairingCode`。
  两者以服务端为准，本地只是补上「刚生成、列表还没刷回来」的那几秒。

## 5. 代码落点

| 文件 | 职责 |
| --- | --- |
| `lib/screens/terminal_platforms_page.dart` | 页面、排序/状态文案纯函数、等宽等高卡片、分身弹窗、派发入口 |
| `core/app_kit/lib/widgets/install_command_panel.dart` | 一键安装命令面板（内嵌配对码、倒计时、复制、手动配对折叠） |
| `core/app_kit/lib/widgets/pairing_code_panel.dart` | 手动配对面板（倒计时、二维码、复制、放大） |
| `core/app_kit/lib/widgets/terminal_slot_editor_dialog.dart` | 新增 / 编辑分身实例（平台、分身构建产物、审批模式；主终端只允许改名） |
| `core/app_kit/lib/models/terminal_slot.dart` | 实例模型：`pairingCode`、`isBoundButNeverSeen`、`boundToTerminal`、展示归组口径 `groupingPlatform` / `groupingPlatformLabel` |
| `core/satellite_core/lib/src/expected_artifact.dart` | 预期产物模型、`extra` 合并与不一致核对纯函数 |
| `core/satellite_core/lib/src/install_command.dart` | 按平台生成一键安装命令纯函数 |
| `core/platform_core/lib/terminal_platforms.dart` | 平台 / 角色目录 `kTerminalPlatforms`、展示兜底 `primaryPlatformId` / `groupingPlatformFor` |
| `../lg-server/src/seats.ts` | 席位唯一账本：原子新建 / 恢复、配额、绑定 / 解绑 / 删除、统一读投影 |
| `../lg-server/src/slots.ts` | 实例接口：状态机、有效期内回读 `pairingCode`、增删改/解绑/恢复/重签、写入 `extra` |
| `../lg-server/src/artifacts.ts` + `artifact_install.ts` | 产物索引 / 票据 / 下载接口与公开引导安装脚本（`install.sh` / `install.ps1`） |
| `../lg-server/migrations/0022_terminal_seat_unification.sql` | 回填归属、去重、孤儿清理、唯一索引 |

产物索引模型与客户端在 `core/satellite_core/lib/src/artifact.dart` / `artifact_index_client.dart`，
分身的产物坐标属于「分身实现」（见 [satellite-implementation.md](./satellite-implementation.md)）：
实例只引用实现与平台/架构，不存 SHA；页面不再提供预期产物选择，也不再展示顶部限额。
分发与引导安装契约见 [satellite-cli-first-consolidation.md](./satellite-cli-first-consolidation.md) §10.1。

测试：`test/terminal_platforms_page_test.dart`（页面）、`test/terminal_slots_test.dart`（模型与归组）、
`test/install_command_panel_test.dart`（安装命令与过期态）、
`test/terminal_slot_editor_dialog_test.dart`（产物选择）、
`core/satellite_core/test/expected_artifact_test.dart` / `install_command_test.dart`（纯函数）、
`test/chat_page_test.dart`（聊天室只剩会话入口）。
