# 提醒中心：收件箱式列表重排方案

> 状态：P0–P3、P4 来源左栏与千里眼 V0（指标新鲜度）已实施（2026-12-20）；设备级 `createdBy`、指标类型 V1 待产品确认
> 范围：`packages/app_kit/lib/modules/dashboard/presentation/reminders/reminder_center_page.dart`
> 关联：[ui-conventions.md](./ui-conventions.md)、[architecture.md](./architecture.md#数据大盘提醒中心与实时面板)、[builtin-module-sync-plan.md](./builtin-module-sync-plan.md)

## 0. 结论

提醒中心从「三张卡片纵向堆叠」改为「一张按时间组织的主列表」：顶部是筛选与搜索，
主区是列表（状态 / 内容 / 来源 / 范围 / 触发条件 / 方式 / 发起或触发时间），全局提醒方式
从页面首屏大卡收进「默认方式」入口。**分组、命名不变**。

关键判断：**条件规则不是独立板块，它是提醒的一种触发条件**——定时提醒是「时间到了」，
条件提醒是「指标满足规则」。目标态用统一的提醒条目承载触发器（§3.1），条件规则不再
单独陈列；P0 先在列表里用「触发条件」列表达，P1 起收敛存储与编辑器。

明确不做：

- 不把提醒中心并入任务中心（职责与同步边界不同，见 `builtin-module-sync-plan.md` §0.6）；
- 不改分组、不改名（仍叫「提醒中心」，仍在「内置模块」组）；
- P0 不改 `reminder_core` 模型，不新增 `createdBy` / 每条 `delivery`。

## 1. 数据事实（决定界面能表达什么）

页面能拿到的条目有三类，时间语义不同：

| 条目 | 来源字段 | 状态 | 时间 |
| --- | --- | --- | --- |
| 定时提醒 | `Reminder.source`（`diary` / `cli` / 业务键） | `pending` / `done`；到点后未确认为 `isAwaitingAck` | `createdAt` + `scheduledAt` |
| 事件通知 `kind=notice` | 同上 | `pending` / `done`（投递即待确认） | 只有 `createdAt`（`scheduledAt` 是创建回退），**没有到期** |
| 条件提醒事件 | 规则 `AttentionRule`（无 `source`） | `armed` / `fired` / `acknowledged` | 只有 `firedAt` |

关键缺口（P0 用现有数据绕开，P2/P3 再补）：

- `Reminder` 没有 `createdBy` / `deviceId`：**「发起人」只能叫「来源」**；`runOn` 表达的是
  「在哪台设备触发」，不是「谁创建」。
- `Reminder` / `DiaryReminder` 没有 `delivery`：每条提醒的方式目前只有全局
  `ReminderPreferences`，单条覆盖只存在于 `AttentionRule.delivery`。
- `source` 是自由字符串（≤ 64），页面直接展示会出现裸 id（`notice_section.dart:124`）。

## 2. 信息架构

```
提醒中心                                        [新建提醒] [默认方式]
[全部] [待确认 3] [未来 12] [已完成]   来源 ▾   搜索…
─────────────────────────────────────────────────────────────────────
状态  内容                        来源          范围   触发条件      方式     发起/触发
●     交周报                      我            本机   今天 18:00    轻提示   12-19
●     构建失败 #57                build-watch   所有   投递即触发    系统通知 12-20
○     钱包余额 < 100              我            本机   余额 < 100    静默     12-20
──── 明天 ────
●     体检                        日记          本机   12-21 09:00   提示音   12-18
```

- 状态点三态：**待处理**（pending 未到点/未提醒）、**待确认**（`isAwaitingAck` 与
  未确认通知/条件事件）、**已完成**。颜色沿用 `scheme.tertiary` / `primary` / `onSurfaceVariant`。
- 「触发条件」列表达提醒为什么会被触发：定时=到点时间、通知=投递即触发、
  条件=指标规则摘要。**不伪造时间**。
- 点击行打开右侧抽屉或弹窗：详情 + 「完成 / 稍后 / 顺延 / 编辑」。定时提醒复用
  `ReminderDialog`，条件提醒复用 `showAttentionCenter` 的规则编辑器。
- 条件规则**不再有独立区块**：它以「条件触发」的提醒行出现在同一列表里；
  已触发未确认的实例与规则定义在同一行上体现（状态 + 最近触发时间）。

## 3. 触发器模型（目标态）

提醒 = 一个条目 + 一个触发器。触发器决定「什么时候该打扰你」：

| 触发器 | 字段 | 生命周期 | 现状 |
| --- | --- | --- | --- |
| 时间 | `scheduledAt`（+ `remindDaily`） | 一次性；到点后进入待确认，确认即完成 | `ReminderKind.timer`，已实现 |
| 投递 | 无 | 外部应用投递即待确认，确认即完成 | `ReminderKind.notice`，已实现 |
| 条件 | `panelId` / `metricId` / `comparator` / `threshold` | 边沿触发：条件成立→触发；确认后等条件回落再重新武装 | 定义存 `reminders.json`（`kind=condition`）；运行态 `AttentionRuleState` 留在本机 `dashboard_rules.json`；指标由千里眼采集 |

目标改动（P2）：

1. 在 `reminder_core` 引入 `ReminderTrigger`（`time` / `notice` / `condition`），
   `Reminder` 持有 `trigger`，替代 `kind` + `scheduledAt` 的隐式组合；
2. 条件规则的**定义**迁入提醒（`dashboard_rules.json` 一次性迁移，按 id 保留）；
3. 条件规则的**运行态**（`phase` / 最近触发 / 指标快照）继续单独存，键为提醒 id——
   定义可以跨设备同步，运行态按设备各自维护（沿用 `runOn` 语义）；
4. `attention_event` 变成条件提醒的一次触发实例，JSON 里带上提醒 id；
5. `builtin.reminder.list` 的 `kind` 枚举扩展为 `time / notice / condition / all`，
   CLI `remind list --kind` 同步；
6. 任务快照只收录 `time` 触发器（有 `triggerAt`），条件触发无确定时刻，不进
   `scope=planned`（已定）；
7. 条件触发确认后**等条件回落后再重新武装**（沿用现状，已定）；
8. 条件规则多次触发的历史（`AttentionEvent`）只在详情里单列，不铺进主列表
   （已定）；
9. 迁移旧规则时缺少 `runOn` 的默认**沿用「不限制」**（与现有 `fromJson` 一致，
   升级零行为变化，已定）。

P0 不动存储：在展示层把 `AttentionRule` 映射成「条件触发」的行，和定时提醒拼成
同一份列表视图，编辑仍走原编辑器。这样界面先统一，迁移风险留到 P2。

P2 已实施的存储形态：

- `ReminderKind.condition` + `Reminder.condition`（`panelId/metricId/comparator/threshold/enabled`）；
- 规则定义经 `ReminderRuleRepository` 读写 `reminders.json`，旧 `dashboard_rules.json`
  里的 `rules` 在首次 `AttentionRuleService.load()` 时按 id 并入提醒，随后清空旧副本；
- `AttentionRuleStore` 只保留 `states` / `pendingEvents`，运行态按设备本地维护；
- 账号同步只走 `reminders` 适配器，`attention_rules` 适配器已从
  `ModuleSyncService` 移除；同步落盘后 `reloadFromReminders()` 重建内存规则。

### 3.1 与千里眼（观测层）的契约

「数据大盘」是展示面；真正负责持续观察的是**千里眼**：数据源 → 指标 → 快照 →
规则评估 → 事件。内部 id 继续用 `dashboard`，界面叫法与内部名分离。
完整模型（观测点 / 指标 / 日历周期 / 执行端 / 账号缓存）见
[`vision-observation-plan.md`](./vision-observation-plan.md)。

- **条件提醒永远只引用指标**：规则持有 `metricId`（+ 比较器/阈值），不直接访问
  数据源、不自己发请求。采集、缓存、重试、健康度都归千里眼，规则只做判定。
- **指标新鲜度（V0 已实施）**：`AttentionRuleService` 读取 `DashboardMetric.updatedAt`，
  超过上限的指标不参与判定、也不当作条件回落重新武装；界面显示「观察中断」。
  上限由组合根按大盘刷新间隔计算（3 个周期，最少 5 分钟），跟随刷新设置变化。
- **指标类型（V1 待做）**：`DashboardMetric` 目前只有 `num?`；目标态补
  `kind`（number / bool / enum / text）与 `sourceStatus`，规则按类型提供比较器。
- **拉取 vs 推送**：opencode 额度是拉取型（`isPull == true`，按间隔刷新）；
  音乐播放进度是推送型（卡片直接监听 `MusicPlayerService`）。高频推送数据
  **不进定时调度**，规则按事件边沿判定，不轮询。
- **查询 API**：本机 CLI/脚本已有 `builtin.dashboard.snapshot`（只读）；后续
  增补 `builtin.vision.query`（按 source/metric 过滤，返回值和新鲜度），
  远程暴露面单独评审，默认不开放给外部 HTTP。
  - **依赖方向**：千里眼产出指标与事件；提醒中心消费事件并负责待确认、投递、
    确认。两者通过 `AttentionEvent`/指标契约连接，不互相持有 UI。

  V0 实现细节：

  - `AttentionRuleService.maxMetricAge` 是可注入的 `Duration Function()`，为空时
    保持旧行为；`main.dart` 传「大盘刷新间隔 × 3，最少 5 分钟」。
  - `evaluate()` 记录每条规则最近一次指标时间；指标过旧直接跳过，不改变
    `AttentionPhase`（避免断线恢复后重复触发）。
  - `isRuleStale(ruleId)` / `metricUpdatedAtFor(ruleId)` 供界面按需读取，不额外
    起定时器；提醒中心条件行的触发条件列追加「观察中断」，状态图标变为
    `visibility_off`。
  - 守护测试：`test/attention_rules_test.dart` 的「指标超过新鲜度上限时观察中断」。

## 4. 排序与筛选

默认排序（不是邮箱式倒序）：

1. 待确认置顶，按最近触发/到点时间倒序（越晚越靠前，漏看的更显眼）；
2. 未来条目按触发时间正序，分组「今天 / 明天 / 本周 / 更远」；条件触发无确定时刻，
   排在「持续生效」分组，按最近触发时间倒序；
3. 已完成收进**列表底部折叠区**（已定），默认收起。

筛选维度：

- 状态：全部 / 待确认 / 未来 / 已完成；
- 来源：全部 + 已知来源（P0 先按原始 `source` 去重，P1 换成来源目录）；
- 搜索：标题与正文（仅定时提醒与通知有正文）。

`initialTab` 兼容：托盘/横幅跳转传 `0`（日记提醒）/`1`（条件提醒），映射为
「来源=日记」/「触发器=条件」的筛选预设，避免破坏 `home_shell.dart` 的现有调用。

## 5. 来源目录（P1，已完成）

实现：`packages/app_kit/lib/core/reminder_sources.dart`，稳定 id → 中文名 + 图标 + 分组。

- 分组顺序固定为「我 → 内置模块 → 本机工具 → 外部应用」，筛选下拉按组给出
  不可选的组标题；
- 已登记：`diary` / `manual` / `cli` / `build-watch` / `automation` / `backup` /
  `quickTool`，以及条件规则的伪来源 `__condition__`；
- 未登记的 id 原样展示并追加「外部」，空来源显示「未知来源」，都不静默吞掉；
- 只做展示映射，不改 `source` 的落盘格式与 `--source` 语义；
- 守护测试：`test/reminder_sources_test.dart`。

## 6. 每条提醒的方式（P3，已完成）

实现：

1. `reminder_core.Reminder` 增加可空 `ReminderDelivery delivery`（`null` = 跟随全局），
   `toJson` / `fromJson` / `copyWith(clearDelivery:)` 与 CLI
   `remind add --delivery toast|confirm|tray|sound|silent` 已接通；
2. `DiaryReminder` 映射该字段；`AttentionDelivery.deliverReminder` 优先读条目、
   回退 `ReminderPreferences.defaultDelivery`；silent / tray / sound 分别按语义生效，
   设备缺少托盘或系统通知能力时降级到应用内列表；
3. 方式随提醒 JSON 进账号同步；声音文件、托盘/系统通知开关仍留在
   `ReminderPreferences`（设备偏好，不逐条同步）；
4. 编辑器新增「提醒方式」下拉（跟随默认 / 五种方式），列表「方式」列显示
   条目实际生效值或「默认·X」。

已补齐：`builtin.reminder.create`（与旧别名 `reminder.create`）spec 已带
`delivery`、`runOn` 参数，`parseReminderRequest` 统一解析并校验；Flutter 旧
`_createReminder` 重复解析已收口到同一解析器。字数上限统一为
`ReminderLimits.titleMaxLength = 64`（能力描述同步修正）。改能力描述后重新生成
`doc/capabilities.generated.md` / `capabilities.prompt.md` / `capabilities.html`。

## 6.1 对外发信与契约口径

外部应用通过服务端 `POST /api/inbox/send` 投递消息，写入目标用户账号级
`reminders` 模块记录，各端按周期同步。模型（2026-12-29 起）：

- 用户有公开标识 `L-12345678`（`users.user_code`，随机 8 位数字，仅本人可见，
  用户自行发给调用者）；
- 管理台（lg-admin「信息」页）由 owner 创建外部应用凭据（`app id` + 一次性
  `app key`），可配置每小时发送上限（默认 60）并查看本小时/累计用量（累计不限额）；
- 旧的用户自建凭据 `/api/me/inbox/keys` 已下线（返回 410）；
- 信封与校验口径与 Dart `reminder_core` 保持一致：标题 64、正文 2048、来源 64、
  id 120；`kind` 白名单只有 `notice`；`severity` `info/warn/error`；`delivery` 可选
  `toast/confirm/tray/sound/silent`；
- 幂等：同用户下 `id` 已存在时返回 `duplicate: true`；
- 限流：每个应用自然小时窗口最多 `rate_limit_per_hour` 条（默认 60），超限 429；
- 审计：`inbox.app.create` / `inbox.app.revoke` / `inbox.send` / `inbox.rate_limited`
  写入账号 `audit_log`；
- 完整使用说明见 lg-server 仓 `doc/inbox-api-manual.md`。

入口分工：外部应用只走服务端接口；客户端 UI / CLI / 机器人走本地内核
（`reminder_core` + `module_core` 描述符）并离线可用，再经账号同步汇聚。

## 7. 「发起人」与左侧栏（P4）

已完成：**左侧来源栏**（`_SourceRail`）取代顶部来源下拉，按
「我 → 内置模块 → 本机工具 → 外部应用」分组，每项带条数；「全部来源」
显示总数，未知来源按目录兜底。

已补齐（2026-12-29）：**结构化发信人**（`reminder_core` 的 `ReminderSender`
/ `ReminderSenderKind`，`Reminder.sender` 随 JSON 同步）。外部应用发信由服务端
`/api/inbox/send` 按已认证凭据写入 `sender: { kind: externalApp, id: appId,
name: 应用名, verified: true }` 并拦截系统保留来源名；客户端列表/横幅/通知区/
编辑详情展示发信人名称与认证徽标，新增「发信人」筛选与搜索，旧数据没有
`sender` 时按来源目录回退推导（我 / 内置模块 / 本机工具 / 外部应用）。CLI
新增 `remind add --from <名称>`。点击列表发信人行可打开发信人详情（身份、标识、
来源、信息条数、首次/最近时间），并提供「静音此发信人」开关：静音列表持久化在
`reminder_preferences.json` 的 `mutedSenderIds`，投递链路（托盘/系统通知/提示音）
对该发信人跳过，列表与应用内横幅照常保留。发信人筛选带条数，详情可一键
「只看该发信人」；新建/编辑提醒时内核按 `source` 自动补齐结构化 `sender`
（后台、内置、本机、命令行或未知来源），`remind list --sender <id>` 可按发信人筛选。

仍未做：设备级「发起人」（`createdBy`）。原因：

- 现有数据只有 `source`（自由字符串），没有 creator / deviceId；
- 要按「哪台设备创建」筛选，需要给 `Reminder` 增加 `createdBy` 并进入同步契约
  （`builtin-module-sync-plan.md` §1 表），且产品确认确实需要按设备筛选；
- 在那之前左栏按「来源」标注，不冒充「发起人」。

## 8. 组件拆分

| 文件 | 职责 |
| --- | --- |
| `reminder_center_page.dart` | 组装：页头、筛选、列表、默认方式入口 |
| `reminders/reminder_list.dart`（新） | 列表与分组、行渲染、空态 |
| `reminders/reminder_row.dart`（新） | 单行：状态点、列、操作 |
| `reminders/reminder_filters.dart`（新） | 状态/来源/搜索的筛选模型与控件 |
| `reminder_delivery_settings.dart` | 改为弹窗/抽屉内容，不再常驻首屏 |
| `notice_section.dart` | P0 并入列表后退役；保留到列表覆盖通知为止 |
| `reminder_panel_dialog.dart` | 详情/全部列表，编辑入口继续复用 |

## 9. 分期与验收

- **P0（只读重排，不改模型）**：已完成。
  - 页面：`reminder_center_page.dart`；列表与行：`reminder_list.dart`。
  - 统一列表、状态/触发条件/时间列、状态与来源筛选、搜索、点击详情；
    条件规则以「条件触发」行进入同一列表（展示映射，编辑仍走原编辑器）；
    `initialTab=1` 映射为条件筛选；全局方式收进「默认方式」弹窗；
    已完成历史底部折叠。
  - P0 简化：来源只用内置中文映射（P1 换目录）；没有待确认事件的条件规则
    在触发条件列显示 `metricId + 比较器 + 阈值`；条件触发的多次历史只在
    原「条件提醒」弹窗里看（P2 统一触发器时再补详情单列）。
  - 验收：`flutter analyze`、`flutter test test/reminder_*`、`test/nav_sections_test.dart`、
    `test/agent_app_test.dart` 均通过；`tool/check_architecture.dart` 通过。
- **P1（来源目录）**：已完成。中文名与图标、分组筛选、裸 id 兜底，
  见 `reminder_sources.dart` 与 `test/reminder_sources_test.dart`。
- **P2（统一触发器）**：已完成。`ReminderKind.condition` + `Reminder.condition`、
  `ReminderRuleRepository` 读写 `reminders.json`、旧规则一次性迁移、运行态留在
  `dashboard_rules.json`、同步改走 reminders 适配器；CLI `--kind condition` 可用，
  `builtin.reminder.list` 的 kind 枚举已加 `condition`。
  尚未做：`attention_event` 显式携带提醒 id（当前仍通过 `rule.id` 关联）；
  `doc/capabilities.generated.md` 需在 worker 仓库同步 `capability_core` 后重新生成。
- **P3（每条方式）**：已完成。`Reminder.delivery`、CLI `--delivery`、投递链路与
  编辑弹窗已接通；方式随账号同步，设备缺通道时降级到应用内列表。
  能力参数（`builtin.reminder.create.delivery`）与生成文档已补齐（见 §6.1）。
- **P4（来源左栏）**：已完成。左栏按来源目录分组并带条数；设备级
  `createdBy` 仍待产品确认。

## 10. 待拍板

已全部拍板，无待定项：

| 决策点 | 结论 |
| --- | --- |
| 条件规则展示 | 作为提醒的触发器进入主列表，不设独立板块 |
| 条件触发重新武装 | 等条件回落后再触发（沿用现状） |
| 条件触发进 `planned` | 不进；条件触发无确定时刻 |
| 条件触发历史 | 详情里单列，不铺进主列表 |
| 旧规则缺 `runOn` | 沿用「不限制」，升级零行为变化 |
| 已完成历史 | 主列表底部折叠，默认收起 |
| 每条提醒方式 | 随账号同步；设备缺通道时降级到应用内列表 |

下一步：按 §9 的 P0 落地 `reminder_center_page.dart` 重排。
