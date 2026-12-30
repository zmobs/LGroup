# 信息模块 UI 收口清单（提醒 → 信息的可选能力）

目标：界面统一以「信息」为外壳（`ReminderCenterPage`），「提醒」只作为单条信息的可选能力出现在详情/编辑里；不再保留独立的提醒管理界面。

## 一、界面移除 / 收敛清单

| 界面 / 入口 | 位置 | 处置 |
| --- | --- | --- |
| 按日期管理提醒的弹窗 | `core/app_kit/lib/modules/dashboard/presentation/reminders/reminder_dialog.dart` | **删除**，拆成单条信息的「信息编辑器」（新建/编辑一条，提醒为可选开关） |
| 全部提醒面板弹窗（待提醒/历史） | `.../reminders/reminder_panel_dialog.dart` | **删除**，由信息页的「待确认 / 未来 / 已完成」三页签取代 |
| 横幅点击打开日期提醒弹窗 | `desktop/lib/screens/home_shell.dart` `_openReminderFromBanner` | **改为**：普通信息打开「信息详情」并落到「待确认」页签；提前提醒落到「未来」页签；汇总横幅直接切到「待确认」页签 |
| 托盘/横幅入口的 tab 语义 | `home_shell.dart` `_reminderCenterTab` | 与 `ReminderCenterPage` 对齐：`0 = 未来`，`1 = 待确认` |
| 日记页工具栏「提醒」 | `desktop/lib/screens/diary_page.dart` | **改为**「信息」入口，走统一信息编辑器（默认带定时提醒能力），不再打开按日期列表 |
| 信息页「新建信息」 | `reminder_center_page.dart` `_newReminder` | **改为**统一信息编辑器：标题/正文 + 可选「定时提醒」开关 |
| 信息详情「编辑」 | `reminder_detail_dialog.dart` `_edit` | **改为**统一信息编辑器（编辑单条信息及其提醒能力） |

## 二、保留不动的底层能力

- `core/reminder_core`：模型、文件存储（`reminders.json`）、CLI `remind`、用例层。
- `ReminderService` / `DiaryReminderService`：调度、到点判定、每日提前提醒、待确认状态、账号模块同步（module `reminders`）。
- 投递链路：`AttentionDelivery.deliverReminder`、托盘、系统通知、提示音、应用内横幅 `ReminderBanner`。
- 条件提醒：`AttentionRuleService`、`AttentionDelivery`、规则编辑器与待确认事件。
- 账号模块同步协议与存储字段（`kind=timer/notice/condition`、`scheduledAt`、`remindDaily`、`delivery`、`runOn` 等）不变。

## 三、保留 / 改名对照

| 可见文案（改） | 现状 | 目标 |
| --- | --- | --- |
| 新建入口 | 新建信息 / 新增提醒、添加提醒 | 新建信息 / 添加信息 |
| 编辑入口 | 编辑提醒 | 编辑信息 |
| 提醒能力 | 隐式存在（kind=timer） | 信息详情/编辑里显式「定时提醒」开关 |
| 横幅标题 | 通知 / 日记提醒 / 提前提醒 / 提醒汇总 | 信息 / 定时信息 / 提前提醒 / 信息汇总（后续统一） |
| 托盘 | 待确认提醒 | 待确认信息（后续统一） |

| 内部标识（不改） | 说明 |
| --- | --- |
| `reminders` 模块名、`reminders.json` | 账号同步协议与存储兼容 |
| `remind` CLI、`builtin.reminder.*` 能力 id | 外部应用与机器人兼容 |
| `ReminderService`、`ReminderDialog` 之外的类名/包名 | 避免大迁移；仅移除界面文件 |

## 四、执行分期

1. **P0 止血**：修横幅点击路由与 tab 语义（本清单第一项后的三项）。
2. **P1 详情收口**：新建 `info_editor_dialog.dart`（单条信息 + 可选定时提醒），替换信息页新建、详情编辑、日记页入口。
3. **P2 删重复界面**：删除 `reminder_dialog.dart`、`reminder_panel_dialog.dart` 及对应测试，调整相关回归测试。
4. **P3 文案收口（已完成）**：统一横幅/托盘/通知标题为「信息」口径（定时信息/信息/信息汇总/待确认信息），内部 id 保持不动。
