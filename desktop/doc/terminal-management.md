# 终端管理：一个入口、一台设备一个名额

> 状态：现行 ｜ 最后更新：2026-12-20 ｜ 适用范围：主力端「终端平台」页（`lib/screens/terminal_platforms_page.dart`）
> 相关：[cloud-presence.md](./cloud-presence.md)（在线判定）｜[cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md)（配对与派发协议）
> **插件边界**：桌面主终端 / 移动主终端的定义沿用服务端 `primaryKindForPlatform`（windows/macos/linux → desktop，harmonyos/android/ios → mobile）；插件只允许桌面主终端承载，判定口径见 [plugin-host-boundary.md](./plugin-host-boundary.md)。

## 0. 四个名词：平台是目录，实例是席位

| 名字 | 定义 | 不是什么 | 当前范围 |
| --- | --- | --- | --- |
| **主终端平台** | 存在主终端产物、可运行主力端的系统平台；构建与能力维度的静态目录项 | 不是一台具体设备，不占账号名额 | `kPrimaryTerminalPlatforms`：Windows、鸿蒙 |
| **主终端实例** | 账号下一个主终端席位（`terminal_slots` 中 `is_primary=1` 的一行）及其绑定终端，也就是用户看到的一台具体主终端 | 不是平台，不是分身 | 每账号最多 2 个；可同时在线，但同一时刻只有 1 个激活 |
| **分身平台** | 存在分身产物、可运行无头 Agent / 分身端的系统平台 | 不是名额，不是主终端 | `kSatelliteTerminalPlatforms`：macOS、Linux、Windows 均已支持 |
| **分身实例** | 账号下一个分身席位（`terminal_slots` 中 `is_primary=0` 的一行）及其绑定终端，是具体的执行节点 | 不是账号，不是第二台主终端 | 每账号最多 4 个；主终端生成配对码，目标设备配对后绑定 |

- **平台**是静态目录（`lib/core/terminal_platforms.dart`；服务端校验同构目录在 `server/src/platforms.ts`），只说明「这个系统上有没有这种角色的产物」。
- **实例**是账号下的运行时对象：一个实例 = 一个终端席位（`terminal_slots` 唯一账本的一行）。未接入、待配对、离线、已停用都仍是实例并占名额；绑定设备后才由 `terminals` 凭据接入。同一台物理机跑多个实例时（例如多个 `--instance`），每个实例各占一个名额。
- 同一平台可以同时出现在两个角色的目录里，状态分别判定：**Windows 是已支持的主终端平台，也是已支持的分身平台**。判断实例的角色看它占的是主终端席位还是分身席位，不看平台名。
- 当前平台矩阵：

| 平台 | 主终端平台 | 分身平台 |
| --- | --- | --- |
| Windows | 已支持 | 已支持（仅无头 worker，无独立 Flutter 分身 UI） |
| 鸿蒙 | 已支持（`harmony_primary/`，仅云端模块） | — |
| macOS | — | 已支持 |
| Linux | — | 已支持 |

> Windows 分身只出无头 worker（`dobuilder-agent.exe serve`），不出独立的 Flutter 分身 UI：
> 安装走 `dobuilder-agent-worker` 的 `agent/deploy/windows/install.ps1`（登录自启计划任务，
> 不装 Session 0 服务），配对用 `dobuilder-agent.exe pair`。主终端「分身模式」内置同一份
> `worker/windows`，通过 `serve --delegated` 委托执行，与独立分身名额是两条路径。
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

- **终端平台（主力端侧栏「终端」组）**：名额、配对码、凭据、能力与审批、解绑/删除/恢复、本机云端连接、任务派发。
- **云端聊天室**：消息、群组、成员、@ 提及。顶栏只留「在线终端」成员抽屉；「更多」菜单里给一条
  「终端平台（名额与配对码）」跳转，不再复制管理界面。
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
  分身席位：账号下最多 4 个，去掉平台分组后网格展示，一行 4 个。
  ┌ ● Mac mini 待配对 ┐ ┌ ● 云服务器 离线 ┐ ┌ 空席位 [+添加分身] ┐ ┌ 空席位 [+添加分身] ┐
  （展开后：下一步提示、配对码面板与操作按钮）
```

- **账号资源卡**（顶部）：显示当前账号（邮箱 / 账号页入口）、`主终端实例 x/2`、
  `分身实例 y/4`、在线数量和当前激活主终端摘要；把「账号拥有实例、平台只是产物目录」
  的模型直接摆出来。
- **主终端**按槽位展示：桌面主终端与移动主终端各 1 个槽位固定占一行（桌面 2/3、移动 1/3）。
  槽位归属优先读服务端下发的 `primaryKind`（desktop / mobile），缺失时按平台兜底
  （鸿蒙 / Android / iOS 视为移动）。未登录时只显示空槽位，**不展示在线 / 离线**；
  登录后槽位里显示实际终端实例与平台标签。
- **分身**去掉平台分组，直接按席位网格展示，一行 4 个（窗口变窄时按可用宽度收列）。
  名额未满时用**空席位占位卡**补足，点「添加分身」即新建名额并生成配对码。
- 实例行排序：在线 → 待配对 → 未接入 → 已绑定从未上线 → 离线 → 已停用（`slotOrderRank`）。
- 「当前账号」通过主壳注入的 `AccountController` 读取邮箱；没有账号信息时退回显示
  凭据里的账号标识。`onOpenAccount` 提供时给出「账号页」按钮。
- 主终端槽位里显示实例与**实际平台标签**（Windows / Android / 鸿蒙等）；分身槽位不再展示平台名。
  平台能力不在页面上单独写文案，能力的唯一来源是 cube（`packages/capability_core`），
  平台差异由能力 spec 的 `platforms` 字段表达，不进入列表。
- 分身不再按 `kTerminalPlatforms` 分组；目录外的平台 id 与「未指定平台」的旧席位照常
  作为一个槽位显示，**不能丢**。
- 实例行**默认闭合**：只留状态点、名称、状态词（本机额外标「本机」）；主终端实例
  在线时额外标 **激活**（当前 `control_lease` 持有者）或 **待机**（其余在线主终端）。
  展开后只放下一步提示、配对码面板与操作按钮；主机名 / IP / 版本 / 审批模式 / 本机应用等
  身份信息统一在「详情」弹窗里看。
- 在线只代表有连接，不等于能执行复杂任务：在线分身若缺少 `app.invoke`（典型是
  无头 Agent）或动作清单，实例行会补一个原因标签（如「未开放「调用应用」」），
  展开后给下一步说明。判定与聊天室新建复杂任务共用
  `lib/services/chat/complex_task_readiness.dart`。
- 展开的实例下方列出**以它作为唯一执行终端的复杂任务**（最近活动在前），
  点一项切到聊天室并选中该群，复用原会话。
- 展开状态按名额 id 记在页面里（`_expanded`），20 秒轮询与切分区都不会把用户的选择改回去。
- 卡片内排序：在线 → 待配对 → 未接入 → 已绑定从未上线 → 离线 → 已停用（`slotOrderRank`）。
- 「本机」按 `terminalId == 本机凭据.terminalId` 认，**不按平台猜**：同一平台可以有多台实例。
- 在线状态只读服务端下发的 `status`；房间推送 `device_status` 到达时立刻补拉一次名额
  （留 1 秒余量等 D1 写完），另有每 20 秒一次兜底轮询。推送里的在线位只是「该补拉了」
  的触发信号，不是第二套判定。
- 设备行不再提示「跑的不是最新产物」；产物是否就绪不在本页展示，避免把构建信息
  混进终端列表。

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
「新增分身」直接提示，不打开表单；「预置常用分身」只补剩余名额，不会建一半再报错。
分身槽位网格一行 4 个，不再按平台卡片展示 `实例 n` 与平台产物状态。

## 3. 状态到动作

| 界面状态 | 判定 | 主操作 |
| --- | --- | --- |
| 本机 | `boundToTerminal(凭据.terminalId)` | 改名称、详情；永不显示「离线」，只显示「在线 / 云端未连接」 |
| 未接入 | `unclaimed` | 配对（生成码并就地展开面板） |
| 待配对 | `pairing` 未过期 | 换一条码；面板自动展开 |
| 待配对已过期 | `pairing` 且 `codeRemaining == 0` | 重新生成 |
| 已绑定 · 从未上线 | `offline` 且 `lastSeenAt == null` | **重新配对**（解绑 + 生成新码） |
| 离线 | `offline` 且有 `lastSeenAt` | 重新配对 / 详情 / ⋯（解绑、重新签发、编辑、删除） |
| 在线 | `online` | 派发（设备就绪时）/ 详情 / ⋯ |
| 已停用 | `revoked` | 恢复（重新占一个配额，满额 409）、删除 |

## 4. 配对码面板

- 生成后**就地展开在该实例行下面**，不弹窗、不挪到列表末尾：换分区、滚动、20 秒轮询都不消失。
- 6 位码三位一组大字显示（`428 137`）、二维码、复制 `dobuilder://pair?u=&c=` 配对串、秒级倒计时、放大显示。
- 剩余不足 60 秒转警告色；过期**原地**变「已过期 · 重新生成」，不跳位置。
- 生成时顺手把配对串复制到剪贴板（macOS 上直接粘贴，免手抄）。
- 码的来源有两处：本次会话生成的（`_codes`），以及服务端在有效期内回读的 `pairingCode`（见 cloud-presence.md）。
  两者以服务端为准，本地只是补上「刚生成、列表还没刷回来」的那几秒。

## 5. 代码落点

| 文件 | 职责 |
| --- | --- |
| `lib/screens/terminal_platforms_page.dart` | 页面、排序/状态文案纯函数（`groupInstancesByPlatform` / `slotOrderRank` / `slotStateLabel` / `slotNextStepHint`）、派发入口 |
| `lib/widgets/pairing_code_panel.dart` | 配对码面板（倒计时、二维码、复制、放大） |
| `lib/widgets/terminal_slot_editor_dialog.dart` | 新增 / 编辑名额（主终端只允许改名） |
| `lib/models/terminal_slot.dart` | 名额模型：`pairingCode`、`isBoundButNeverSeen`、`boundToTerminal`、展示归组口径 `groupingPlatform` / `groupingPlatformLabel` |
| `lib/core/terminal_platforms.dart` | 平台 / 角色目录 `kTerminalPlatforms`、展示兜底 `primaryPlatformId` / `groupingPlatformFor` |
| `server/src/seats.ts` | 席位唯一账本：原子新建 / 恢复、配额、绑定 / 解绑 / 删除、统一读投影 |
| `server/src/slots.ts` | 名额接口：状态机、有效期内回读 `pairingCode`、增删改/解绑/恢复/重签 |
| `server/migrations/0022_terminal_seat_unification.sql` | 回填归属、去重、孤儿清理、唯一索引 |

产物索引模型 / 服务（`lib/models/satellite_artifact.dart`、
`lib/services/cloudflare/artifact_index_service.dart`）仍保留，但**终端页不再接入**，
留给后续独立的更新入口，不把构建信息混进终端列表。

测试：`test/terminal_platforms_page_test.dart`（页面）、`test/terminal_slots_test.dart`（模型与归组）、
`test/chat_page_test.dart`（聊天室只剩会话入口）。
