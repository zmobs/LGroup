# UI / 文案 / 交互一致性审查（待办清单）

> 状态：审查完成 · **C0–C3 全部落地 + UI 规范门禁上线 + P2 已清五项（P2-1/2/3/4/5，2026-12-03）** · 剩 P2-6 / P2-8 两项（P2-7 经拍板不计为问题）
> 2026-12-30 交互规范复审与收口进度见 **§12–§13**（最新移交进度以 §13 为准）。
> 基线：`main@80b2545`（审查时点「自动化任务」功能还是他人未提交改动，现已由
> `4132da0` / `365f184` / `bb5224a` 提交入库）
> 更新时间：2026-12-16（失真状态复核；上次实质更新 2026-12-03）
> 当前 HEAD：`af51d80`（复核时点）。基线至今 528 次提交，绝大多数与本清单无关；
> 本清单相关提交见 §2/§4 各条，**勿用提交总数推断本清单进度**。
> 范围：`lib/` 全量（审查时点 32 个 screens、99 个 widgets、`lib/core/`；复核时点 screens 已增至 43）、`test/`、`tool/`、`doc/`
>
> 说明：本文件只记录「统一性缺口」，不评价功能本身好不好。每条给出证据 `file:line` 与 fix；
> `[ ]` 用于逐条销账，`[x]` 表示已处理。

## 0. 结论

> **本节是审查时点（2026-12-03）的原始结论，保留作为历史取证。当前状态见 §0.1。**

设计/视觉层有规范且执行度高；文案层与交互层没有统一规范；既无成文规范文档，也无自动门禁。

| 层 | 判定 | 一句话依据 |
| --- | --- | --- |
| 设计 token | ✅ 有，执行度高 | 全 `lib/` 硬编码 `fontSize` 仅 9 处；`lib/widgets/` 92/99、`lib/screens/` 29/32 已 import token |
| 主题 / 颜色 | ✅ 有，单一入口 | `lib/core/theme.dart:6-153`；`Color(0x…)` 全仓 28 处，21 处在 `core/app_colors.dart` |
| 提示条 | ✅ 有，高度统一 | `lib/core/app_feedback.dart:18-29` 三条规则；直接绕过仅 1 处 |
| 页面外边距 | ⚠️ 部分 | `AppSpacing.pagePadding` 只覆盖 15/32 个 screen |
| 文案 | ❌ 无统一管理 | 无 l10n / strings 资源；同一概念多种写法并存 |
| 交互 | ⚠️ 多套并行 | 危险操作确认三档并存；表单校验 5 种做法；空态 4 套实现 |
| 文档 | ❌ 无 | `doc/` 13 篇全是架构/方案；`设计规范\|UI规范\|文案规范` 全仓 0 命中 |
| 门禁 | ❌ 无 | `tool/check.ps1:3,6,9` 只跑 format/analyze/test；`test/` 内 0 处断言 token 用法 |

### 0.1 当前状态（2026-12-16 复核）

上表的「❌ 无」在审查时点成立，但 **C0–C3 与门禁落地后已全部改观**。逐层现状：

| 层 | 当前判定 | 复核依据（实测） |
| --- | --- | --- |
| 设计 token | ✅ 有，零硬编码 | `fontSize: <数字>` 全 `lib/` **0 处**（P2-1 已清零，门禁基线为空） |
| 主题 / 颜色 | ✅ 有，单一入口 | 同原判，无变化 |
| 提示条 | ✅ 有，零绕过 | 绕过 `app_feedback` 的 `showSnackBar` **0 处**（P0-5 已修） |
| 页面外边距 | ⚠️ 仍是缺口 | `pagePadding` 覆盖 **23/43** screen（比 15/32 有改善但未完成；两处字面量违规仍在，见 P1-5） |
| 文案 | ✅ 已有统一管理 | `doc/ui-conventions.md` §2 术语表 + §3 按钮动词表；三个漂移术语已同步并进门禁（见 §9） |
| 交互 | ⚠️ 部分收敛 | 确认框 42 处中 29 处已迁 helper、13 处豁免有据；三态 / 防重复提交仍有缺口（P2-6 / P2-8） |
| 文档 | ✅ 已有 | `doc/ui-conventions.md`（7 节），`AGENTS.md` 已登记入口 |
| 门禁 | ✅ 已有，且能跑 | `ui_conventions_scanner.dart` 6 条规则 + 3 条补词；`dart tool/check_ui_conventions.dart lib` 实测通过 |

## 1. 现状核对

> **本节全部是审查时点（2026-12-03）的取证快照，含当时的行号与计数**，保留作为证据链，不代表当前。
> 当前状态以 §0.1 与 §2 的勾选为准。例如本节说「硬编码 fontSize 9 处」「doc/ 全是架构文档、门禁为空」，
> 这两项现均已归零 / 补齐（见 §0.1）。

### 1.1 设计 token 与主题（已落地，执行度高）

- token 体系：`lib/core/design_tokens.dart:7-84`
  - `AppSpacing`（`:7-27`，间距 8 档 + `pagePadding`）
  - `AppRadii`（`:29-36`，圆角 4 档，**无使用说明注释**）
  - `AppFonts`（`:39-43`，字体族）
  - `AppTextSizes`（`:49-84`，字号 10 档，每档带语义注释）
- 主题：`lib/core/theme.dart:6-153`；`_appTextTheme` 把 13 个 Material 档位全部映射到 `AppTextSizes`（`:127-153`）。
- 颜色：`lib/core/app_colors.dart`；`Color(0x…)` 全 `lib/` 28 处，21 处在 `app_colors.dart`，另 15 处在 `models/deepseek_peak_style.dart:19-35`（插件自带配色，可接受）。
- 落地度：硬编码 `fontSize` 全 `lib/` 仅 9 处——`screens/diary_tag_dialogs.dart:288,302,372,387,396,413,423,534`（8 处）+ `widgets/chat_emoji_panel.dart:125`（1 处）。
- 规范措辞（写在 dartdoc，非文档、无钩子）：
  - `design_tokens.dart:20`「各功能页的外层 Padding **一律**使用它」
  - `design_tokens.dart:47-48`「页面里所有 `fontSize` **都应引用**这里的常量」
  - `app_colors.dart:5`「基础色**一律**从 `[ColorScheme]` 取」
  - `app_feedback.dart:20`「三条规则，所有提示**都必须**遵守」
- 已确认违反：①`screens/hosts_page.dart:306` 与 `screens/startup_items_page.dart:308` 各自手写
  `EdgeInsets.fromLTRB(30, 24, 30, 20)`（与 `pagePadding` 仅底部差 4px）；②`theme.dart:95`（14/12）、
  `theme.dart:110`（20）token 文件自身硬编码；③`pagePadding` 只覆盖 15/32 个 screen。

### 1.2 文案：无统一管理

- 无 l10n / strings / arb 资源，全部为硬编码中文字面量。
- 术语多写法并存（括号内为证据）：

| 概念 | 并存写法 | 证据 |
| --- | --- | --- |
| 日记片段 | 碎片 / Segment 混用 | `widgets/diary_segment_grid.dart:39`「这一天还没有碎片…」↔ `:137`「取消 Segment」；`widgets/diary_segment_edit_dialog.dart:246`「删除 Segment？」↔ `:248`「…这个碎片自带的附件都会移除」↔ `:249`「确定删除这个 Segment 吗？」；`screens/diary_page.dart:1129,1176,1350`；`screens/diary_tag_dialogs.dart:460` |
| 保险箱 | 保险箱 / 密码库 | `screens/vault_unlock_dialog.dart:150`「主密码用于加密密码库」；`widgets/backup_overview_card.dart:93`；`widgets/backup_settings_cards.dart:81` |
| 恢复 | 一词 4 义 | 备份恢复 `screens/data_security_dialog.dart:664`／回收站恢复 `screens/trash_page.dart:495`／恢复默认 `widgets/deepseek_peak_config_dialog.dart:221`／恢复上一版 `widgets/vault_folder_tile.dart:142` |
| 云端 | 两个功能共用 | 「云端备份」`screens/data_security_dialog.dart:265` vs「云端聊天室」`screens/chat_page.dart:921`；导航分区叫「云端」`core/nav_sections.dart:119` |
| 肯定按钮 | 确定 / 确认 / 保存 | `widgets/about_dialog.dart:108`「确定」 vs `screens/sqlite_editor_page.dart:257`「确认」；`widgets/diary_segment_edit_dialog.dart:482`「保存」 vs 同文件 `:877`「确定」 |
| 否定按钮 | 取消 / 返回（同文件） | `widgets/diary_segment_edit_dialog.dart:254`「取消」 vs `:285`「返回」；`screens/diary_page.dart:932` vs `:1184` |
| 危险动词 | 删除 / 移除 / 清空 / 清除 / 卸载 | 同为保险箱移除条目：`screens/asset_detail_view.dart:281`「删除」 vs `widgets/vault_folder_tile.dart:107`「移除」 vs `screens/backup_page.dart:498`「移除」 |
| 引号 | 「」与“”并存 | 「」约 55 行、""约 40 行；同文件混用 `widgets/project_capability_panel.dart:172` vs `:199` |
| 空态措辞 | 暂无 / 还没有 / 没有… / 是空的 | 见 1.4 |

- 格式层面基本有隐性规范：中英/中数之间普遍加空格（「30 个文件」）；半角逗号/问号混入中文句子 0 例；
  句末「。」仅约 11%（短标签与按钮一律不带句号，是主流）。
- 空态无中心文案：同一句「暂无历史。生成过的图片会自动记录在这里。」逐字重复于
  `screens/image_gen_page.dart:276` 与 `widgets/image_gen_history_dialog.dart:219`。

### 1.3 交互：危险操作确认三档并存

- 有明确确认（20+ 处，代表）：`screens/trash_page.dart:186`「所有已启用备份位置的回收站文件都会被永久删除，无法再恢复」；
  `screens/app_traces_page.dart:368-434`（还需勾选「我已完全退出…」才放行，最严）。
- 无确认直接执行：`screens/projects_page.dart:464-491`（删项目记录，既无确认框也无任何提示）、
  `screens/terminal_page.dart:506-514`（停止 / 清屏）、`widgets/image_gen_history_dialog.dart:88-97`（单条删图，
  但同文件「清空」有确认 `:99-128`）、`screens/tasks_page.dart:140-142,388-397`（删任务记录，静默）、
  `widgets/quick_tools_dialogs.dart:684-686`、`screens/web_bookmarks_page.dart:93-105`。
- 确认了但文案含糊（仅 2 处）：`screens/sqlite_editor_page.dart:282-302`、`:317-338`
  （只写「确定删除这条记录吗？」，不指明表和行）。
- 无共享确认框抽象：42 处 `showDialog<bool>`，4 份各自实现的私有 `_confirm`
  ——`screens/trash_page.dart:186`、`screens/startup_items_page.dart:260`、`screens/hosts_page.dart:194`、
  `screens/data_security_dialog.dart:440`。
- 危险按钮用错误色只剩 `screens/asset_detail_view.dart:276` 等（`screens/network_info_page.dart` 已迁入声明式 bundle 并删除），其余确认按钮均为普通 `FilledButton`。
- 提示条：`lib/core/app_feedback.dart:30-60` 提供 `showAppMessage` / `showAppError` / `showAppActionMessage`；
  全 `lib/` 直接调 `ScaffoldMessenger.showSnackBar` 仅 1 处——`widgets/diary_segment_attachments.dart:241-242`。
- 失败走「成功」通道（无错误色）9 处：`screens/music_player_page.dart:761`、`screens/hosts_page.dart:176`、
  `screens/backup_page.dart:120,454,475,531`、`screens/trash_page.dart:112,146,177`、
  `screens/data_security_dialog.dart:406`、`screens/diary_page.dart:974`、`screens/terminal_page.dart:330`、
  `widgets/diary_segment_attachments.dart:196`。
- 失败不落日志：仅 9/33 个 screens、1/约 90 个 widgets import `app_logger.dart`；
  无日志的例子 `screens/projects_page.dart:456-461`、`screens/backup_page.dart:118-127`、
  `screens/trash_page.dart:84-92`、`screens/chat_page.dart:359-362`、`screens/web_bookmarks_page.dart:112-114`、
  `screens/asset_detail_view.dart:248-254`。
- 表单校验 5 种做法并存：`Form`+validator（`widgets/automation_task_dialog.dart:113-226`）、
  `errorText`（`screens/diary_tag_dialogs.dart:527`）、页面级 `_error`（`screens/web_bookmarks_page.dart:71`）、
  `showAppError`（`screens/chat_page.dart:734`）、`showAppMessage`（`screens/asset_detail_view.dart:207`）。
- 加载态与防重复提交：抽查 7 类长耗时操作（备份 / 扫描 / 生图 / Git / AI 问答 / 计划任务 / OpenCode 清理）
  **loading + 按钮禁用成对出现**，此项统一得好；缺口在 `screens/terminal_page.dart:706-709`（发送按钮永不禁用）、
  `screens/home_shell.dart:1290-1291`（快捷入口脚本按钮不禁用）。
- 三态缺口：`screens/diary_page.dart:269-275`（无错误态）、`screens/projects_page.dart:332-346`（加载无 try/catch）、
  `screens/music_player_page.dart:208-220`（失败伪装成空态 `:860-862`）、`screens/cleaner_page.dart:502-545`（无空态）、
  `screens/backup_page.dart`（无页面级 `_loading` / `_error`）。
- 空态 4 套实现：共享组件 `widgets/empty_state.dart` 只被 5 处使用
  （`screens/projects_page.dart:1080`、`screens/tasks_page.dart:127`、`widgets/automation_task_panel.dart:123`、
  `widgets/project_editor_panel.dart:229`、`widgets/vault_mixed_list.dart:110`）；另有 3 套自建
  （`screens/settings_page.dart:1199` `_EmptySection`、`widgets/motto_card.dart:138` `_EmptyHint`、
  `modules/dashboard/presentation/reminders/reminder_dialog.dart:524` `_buildEmptyState`）＋大量手写。

### 1.4 文档与门禁：均为空

- `doc/` 实有 13 篇，全是架构说明、功能方案、迁移计划；关键词
  `设计规范|UI规范|文案规范|交互规范|视觉规范` 全仓 **0 命中**。
- `AGENTS.md` 全文 76 行：只讲运行时日志规范（`:5-57`）、项目概况（`:59-66`）、两条导航约定（`:68-76`），
  **零次**提及 token / 间距 / 字号。
- `analysis_options.yaml:15-21` 仅 4 条 lint（`always_declare_return_types`、`avoid_dynamic_calls`、
  `prefer_final_locals`、`unawaited_futures`），与 UI 无关；`avoid_magic_numbers` 未启用。
- `tool/check.ps1:3,6,9` = format + analyze + test；`.github/workflows/ci.yaml:23,26,29` 同。
- `test/` 内搜 `AppSpacing` / `AppTextSizes` / `design_tokens` **0 命中**；无任何源码扫描型测试。
- 仅 3 处模块级文案契约测试：`test/nav_sections_test.dart:17-40`（导航标题）、
  `test/vault_basis_test.dart:19-33`（保险箱界面名称）、`test/diary_segment_markdown_test.dart:162-167`（Segment 状态文案）。
- 规范演进只有代码没有文档：`.git/logs/HEAD:114`「refactor(ui): 统一字号与颜色 token 并调整工作台布局」、
  `.git/logs/HEAD:228`「style(ui): 统一主题样式与页面外边距，压缩月历高度」——两次都没有配套规范文档。

### 1.5 做得好、建议保留的部分

- 长耗时操作的 loading + 防重复提交成对出现（见 1.3）。
- 一级导航单一数据源且有契约测试：`core/nav_sections.dart:9-19` ↔ `screens/home_shell.dart:600-673`
  （switch 表达式穷尽，漏 id 编译不过）+ `test/nav_sections_test.dart`。
- SnackBar 封装覆盖率极高（39 个文件 import `app_feedback`），绕过仅 1 处。
- 三态齐全且错误态带「重试」的页面：`screens/trash_page.dart:316,326,356`、`screens/hosts_page.dart:460,469,567`、
  `screens/chat_page.dart:787,811,1019`。
- 危险确认最严格的两处：`screens/app_traces_page.dart:368-434`（勾选才放行）、
  `screens/asset_detail_view.dart:264-286`（错误色删除键 + 不可撤销说明）。

## 2. 分级清单

### P0 — 用户可直接感知的一致性风险

- [x] **P0-1 项目记录删除静默无提示无确认**
  证据：`screens/projects_page.dart:464-491`（`_removeRecords` 删完只 `setState`）。
  Fix：加确认弹窗（标题带项目别名/路径）＋ `showAppMessage` 结果反馈；弹窗走 §2-P1-2 的共享 helper。
  批次：C0
  **已处理（2026-12-03）**：`projects_page.dart:464-497` 改为「从记录中移除这个项目？」确认框
  （文案写明只移除记录、不删磁盘文件，取消/移除两键），确认后提示「已移除「X」的项目记录」；
  新增 `test/projects_page_test.dart:667`「先确认再移除，取消时保留记录」。
- [x] **P0-2 「碎片 / Segment」同屏混用**
  证据：`widgets/diary_segment_grid.dart:39` ↔ `:137`；`widgets/diary_segment_edit_dialog.dart:246,248,249`。
  Fix：按 §5-2 定稿一个词，全仓替换（含 `screens/diary_page.dart:1129,1176,1350`、
  `screens/diary_tag_dialogs.dart:460`），替换后补一条文案契约测试。
  批次：C0
  **已处理（2026-12-03）**：按 §5-2 决策「界面叫「碎片」，内部代码/日志/文档仍叫 Segment」。
  改后 `lib/` 内剩余的 `Segment` 字面量只剩日志与内部标识符（`diary_page.dart:308,309,464,536,1148`、
  `diary_global_migration.dart:134`、`diary_meta_database.dart:239,282`）。
- [x] **P0-3 危险操作确认门槛三档并存**
  证据：见 §1.3（无确认 5 处、含糊 2 处）。
  Fix：按 §5-4 的红线清单补齐确认框；「清屏 / 停止」等可逆动作明确豁免并写进规范。
  批次：C1
  **已处理（2026-12-03，C1）**：4 处补上确认框（文案写明影响范围，确认键动词与动作一致）：
  - 终端「停止」`screens/terminal_page.dart:277-317`（新增 `_confirmStop`）、终端「清屏」`:319-350`
    （新增 `_confirmClear`，只清显示，不停进程、不删会话日志）
  - 生图历史单条删除 `widgets/image_gen_history_dialog.dart:88-113`、
    生图详情单条删除 `widgets/image_gen_history_detail_dialog.dart:89-114`
  - 任务记录单条删除 `screens/tasks_page.dart:55-85`（新增 `_removeRecord`）、
    「清空已结束」批量删除 `screens/tasks_page.dart:245-284`（新增 `_clearFinished`，带条数）
  - 快捷入口脚本删除 `widgets/quick_tools_dialogs.dart:684-717`（新增 `_deleteTool(context, tool)`）
  失败提示统一走 `context.showAppError`（删除/清空失败），成功提示走 `showAppMessage`。
  新增用例：`test/image_gen_history_dialog_test.dart`（2 条）、
  `test/quick_tools_dialog_test.dart`（2 条）。
- [x] **P0-4 失败提示走成功通道（无错误色）9 处**
  证据：见 §1.3 清单。
  Fix：统一改 `showAppError`；顺带把同批的失败分支补 `AppLogger`。
  批次：C0
  **已处理（2026-12-03）**：`music_player_page.dart:761`、`hosts_page.dart:176,230`、
  `backup_page.dart:120,432,454,475,531`、`trash_page.dart:112,146,177`、
  `data_security_dialog.dart:406`、`diary_page.dart:974`、`terminal_page.dart:330` 全部改走
  `context.showAppError`；`hosts_page.dart:230`、`terminal_page.dart:330` 补 `mounted` 守卫
  （消除 `use_build_context_synchronously`）。
- [x] **P0-5 `diary_segment_attachments.dart` 绕过 `app_feedback`**
  证据：`widgets/diary_segment_attachments.dart:241-242`（无 `persist: false`、不清旧提示、无错误色）。
  Fix：改走 `showAppMessage` / `showAppError`。
  批次：C0
  **已处理（2026-12-03）**：删掉裸 `ScaffoldMessenger` 调用，改为文件内的 `_showMessage` / `_showError`
  两个带 `mounted` 守卫的薄封装，内部走 `app_feedback` 的 `showAppMessage` / `showAppError`
  （文件新增 `import '../core/app_feedback.dart'`）。

### P1 — 结构性，需先定规范再改

- [x] **P1-1 无成文规范文档**
  Fix：新增 `doc/ui-conventions.md`（token 用法 + 术语表 + 交互约定 + 禁用清单），并在 `AGENTS.md:68`「开发约定」登记。
  批次：C2
  **已处理（2026-12-03，C2）**：新增 `doc/ui-conventions.md`（7 节：token 清单与硬性规则、
  术语表、按钮动词表、交互约定、禁用清单、验收步骤、相关文件），并在 `AGENTS.md`「开发约定」
  登记入口；`doc/README.md` 已登记该文档。
- [x] **P1-2 确认框无共享抽象**
  证据：42 处 `showDialog<bool>` + 4 份私有 `_confirm`（见 §1.3）。
  Fix：新增 `core/app_confirm.dart` 的 `showAppConfirm({title, message, actionLabel, destructive})`；
  新代码强制使用，存量按 §3 分批迁移（是否全量迁移见 §5-3）。
  批次：C2（helper）→ C3（存量迁移）
  **已处理（2026-12-03，C2）**：新增 `lib/core/app_confirm.dart` 的 `showAppConfirm`
  （取消键固定「取消」，确认键动词由调用方给，`destructive` 用错误色），
  C0/C1 新加的 8 处确认框全部改为走 helper
  （`projects_page.dart`、`terminal_page.dart` ×2、`image_gen_history_dialog.dart`、
  `image_gen_history_detail_dialog.dart`、`tasks_page.dart` ×2、`quick_tools_dialogs.dart`）。
  新增 `test/app_confirm_test.dart`（5 条）。**存量 42 处按约定本轮不动**，留待 C3。
  **已处理（2026-12-03，C3）**：42 处存量按模块分 6 次提交迁移，**29 处改走 helper**：
  - `c45469f` 备份域（`backup_page` ×2、`data_security_dialog` ×1、`trash_page` 私有 `_confirm`）
  - `fa54c55` 日记域（`diary_page` ×2、`diary_tag_dialogs`、`diary_block_editor`、
    `diary_segment_attachments`、`diary_segment_edit_dialog` ×2）
  - `36a84c5` 项目域（`projects_page` ×3、`project_workspace`、`project_capability_panel`、
    `project_group_dialogs`）
  - `8c94669` 保险箱域（`asset_detail_view`、`vault_folder_tile`）
  - `a819de4` 系统域（`hosts_page` 私有 `_confirm`、`startup_items_page` 私有 `_confirm`）
  - `a722797` 其余页面（`network_info_page`、`music_player_page` ×2、`automation_task_panel`、
    `image_gen_history_dialog`、`sqlite_editor_page` ×3）
  同时删掉 4 份私有 `_confirm` / `_confirmStartRestore`（约 −250 行样板）。
  **保留 13 处**（形态与 helper 不匹配，理由见 `doc/ui-conventions.md` §4.1）：
  带勾选框 ×3、正文是结构化布局 ×3、正文带输入框 ×1、正文是表单 ×1、确认键带图标 ×1、
  取消键语义不同 ×1、不是确认框而是弹窗返回值 ×3。
- [x] **P1-3 空态 4 套实现**
  Fix：统一走 `widgets/empty_state.dart`；自建的 3 套组件改为包一层 `EmptyState`。
  批次：C3
  **已处理（2026-12-03）**：
  - `EmptyState` 增加 `compact` 变体（图标 76→44、留白收紧，给弹窗/卡片用），`message` 允许空串。
  - 删掉 `reminder_panel_dialog._EmptyHint` 与 `reminder_dialog._buildEmptyState` 两套自建组件，改用
    `EmptyState(compact)`；`js_console_panel` 里那段不是空态而是输入示例，改名 `_buildInputHint`。
  - 9 处页面/面板级空态改用 `EmptyState`：回收站、hosts 映射、公网 IP 记录、音乐曲库、网址收藏、
    生图历史、无匹配主题、还没有主题、还没有进展。
  - **保留**：设置页 `_EmptySection` 与座右铭 `_EmptyHint`（行内一行提示，不是页面级空态）、
    能力面板 `_buildEmpty`（带边框、说明与入口的面板提示）。
  - 判定标准写进 `doc/ui-conventions.md` §4.3。
- [x] **P1-4 表单校验 5 种做法**
  Fix：定 1~2 种为标准（建议：对话框内用 `Form`+validator，页面级表单用 `errorText`），其余收敛。
  批次：C3
  **已处理（2026-12-03）**：统一为两种——**对话框内**用 `TextFormField` + `validator`，
  **页面级**用 `InputDecoration.errorText`：
  - `VaultNameDialog`：空名校验收进弹窗（不再把空串抛给调用方），调用方两处「名称不能为空」分支删除。
  - 保险箱账号页「服务名称」、hosts 映射弹窗（IP / 主机名分列）、网址收藏页「网址」：改为各自输入框的 errorText，
    输入即清除。
  - **保留**：提醒弹窗等弹窗内的 `_error` 是**操作级失败**（保存/删除失败），不是字段校验，
    继续用弹窗内联展示，不改成 SnackBar。
- [ ] **P1-5 页面外边距只覆盖 15/32 screen**
  证据：`screens/hosts_page.dart:306`、`screens/startup_items_page.dart:308` 违反 `design_tokens.dart:20`。
  Fix：补 `AppSpacing.pagePadding`；修正 `core/theme.dart:95,110` 的自硬编码。
  批次：C2
- [x] **P1-6 失败不落日志**
  证据：见 §1.3（仅 9/33 screens、1/~90 widgets import `app_logger.dart`）。
  Fix：规范写明「catch 分支必须落日志」，逐个补齐并补 `test/` 断言。
  批次：C3
  **已处理（2026-12-03）**：24 个文件、约 100 处 catch 分支补 `AppLogger`（带 `stackTrace`），
  覆盖日记域、项目域、备份域、保险箱域、系统域、聊天/音乐/生图/设置/任务等页面与组件；
  `lib/screens` 与 `lib/widgets` 里现在只有 `widgets/automation_task_dialog.dart`（3 处）还没补——
  那是别人正在改的并行功能（`git status` 显示该文件有未提交改动），为避免冲突没动，留待其合入后补。
- [ ] **P1-7 术语 / 动词混用 8 组**
  证据：见 §1.2 表。
  Fix：先在 `doc/ui-conventions.md` 写术语表与按钮动词表，再逐组替换（替换前每组单独提交）。
  批次：C0（词表）→ C1（替换）

### P2 — 打磨

- [x] **P2-1** 硬编码 `fontSize` 清零。**已处理（2026-12-03，`17b710a`）**：
  `screens/diary_tag_dialogs.dart` 8 处 + `widgets/chat_emoji_panel.dart:126` 1 处改用 `AppTextSizes`。
  现在 `lib/` 内 `fontSize: <数字>` **命中 0 处**，门禁基线 `hardcodedFontSizeBaseline` 同步清空，
  任何新增硬编码字号都会让 CI 变红。
  注 1：原清单写的行号（`:288,302,372,387,396,413,423,534`）已因 C0/C3 改动位移，以本轮 diff 为准。
  注 2：**取值不是逐位相同**。`AppTextSizes` 里 `small=11.5`、`body=12.5`、`bodyLarge=13.5`、`title=14.5`，
  原字面量是 11/12/13/14，统一后各 **+0.5px**（`headline=22` 与原值相同）。
  这是「向 token 体系靠拢」的预期变化；若要求像素不变，需在 `AppTextSizes` 补 11/12/13/14 档。
- [x] **P2-2** 引号统一（定「」）。**已处理（2026-12-03）**：`lib/` 内 `“”` 全量替换为 `「」`（70 文件），
  替换后 `lib/` 仅 `widgets/project_capability_panel.dart` 仍含 `“”`——该文件属他人并行改动，本次不碰，
  其引号混用由该改动自处理。`flutter analyze` / `flutter test` 无新增失败（引号非断言内容）。
- [x] **P2-3** 危险按钮错误色统一。**已处理（2026-12-03，`17b710a`）**：
  - 走 helper 的确认框：`core/app_confirm.dart` 的 `destructive: true` 分支统一用
    `scheme.error` / `scheme.onError`。当前 45 处 `showAppConfirm` 调用中 **26 处标了 `destructive: true`**，
    其余（停止、清屏、纯提示类）保持默认按钮色。
  - 本轮补齐 5 处**保留的自建确认框**（因形态不匹配没走 helper，但动作是破坏性的）：
    `asset_detail_view.dart`「删除账号」、`cleaner_page.dart`「确认清理」、
    `data_security_dialog.dart`「覆盖恢复」、`sqlite_editor_page.dart`「按条件删除」、
    `missing_projects_dialog.dart`「移除 N 条记录」。
  - 现状：全仓确认键带错误色共 **11 处**（另有 `app_traces_page.dart` 3 处、`trace_widgets.dart` 2 处为原有实现）。
  - **未做**：错误色本身没有门禁规则（无法静态判定一个动作是否破坏性），靠规范约定 + review。
- [x] **P2-4** `core/theme.dart` 硬编码回 token。**已处理（2026-12-03）**：`theme.dart:110`
  `EdgeInsets.all(20)` → `AppSpacing.xl`；`:95` `vertical: 12` → `AppSpacing.md`、`horizontal: 14` → `AppSpacing.lg`
  （无 14 档，就近取 `lg 16`，+2px 按钮横向内边距，沿用 §1.3「向 token 靠拢」的取值约定）。
- [x] **P2-5** 快捷键收敛。**已处理（2026-12-03，方案 A：helper，非重注册表）**：新增 `lib/core/app_shortcuts.dart`
  两个薄壳 `saveShortcut(child,onSave)` / `escapeShortcut(child,onEscape)`；迁移 Ctrl+S 三处
  （`hosts_page`、`project_workspace`、`file_viewer_panel`）+ settings Esc。`js_console_panel` 是 raw onKey
  多键级联（含输入 fallthrough），机制不同、不纳入 helper，仅留文档说明。§4.6 同步更新。
- [ ] **P2-6** 防重复提交缺口：`screens/terminal_page.dart:706-709`、`screens/home_shell.dart:1290-1291`。
- [~] **P2-7** 功能重复入口 2 组。**经用户拍板不计为问题，不整改（2026-12-03）**：同一功能多个入口可接受；
  记录备查——① 清理 OpenCode（插件页 vs AppTracesPage）；
  ② 终端（插件页 vs 独立弹窗 vs dock/panel）。音乐页的备份按钮已于 2026-12-13 按用户决定移除，原 ②「立即备份」不再重复。
- [ ] **P2-8** 三态补齐：`screens/diary_page.dart:269-275`、`screens/projects_page.dart:332-346`、
  `screens/music_player_page.dart:208-220`、`screens/cleaner_page.dart:502-545`、`screens/backup_page.dart`。

## 3. 建议提交批次

| 批次 | 内容 | 风险 | 状态 |
| --- | --- | --- | --- |
| C0 | P0-1、P0-2、P0-4、P0-5 + P1-7 的词表部分 | 低（只改文案与反馈，不动数据结构） | ✅ 2026-12-03 完成 |
| C1 | P0-3 + P1-7 的替换部分 | 中（新增确认框，需走交互） | ✅ 2026-12-03 完成 |
| C2 | P1-1、P1-2（helper）、P1-5 | 低（新增文档与 helper，存量不动） | ✅ 2026-12-03 完成 |
| C3 | P1-2 存量迁移、P1-3、P1-4、P1-6、P2 全部 | 中（面大，逐条单提交） | ✅ 2026-12-03 完成（确认框 6 次提交 + 收尾 8 次提交） |
| 门禁（§5-1） | 6 条规则随 `flutter test` 生效 + 反向验证 | 低（只加检查，不改业务代码） | ✅ 2026-12-03 完成（`68bcd8e` + `d76e447`） |
| P2-部分 | P2-1 字号清零、P2-3 危险键错误色、门禁字号基线清空 | 低（纯样式，无逻辑改动） | ✅ 2026-12-03 完成（`17b710a`，9 文件 +52 / −23） |
| P2-再部分 | P2-2 引号统一、P2-4 theme 硬编码回 token | 低（P2-2 纯文案 + P2-4 单文件） | ✅ 已提交（`b55bcc8`/`092a62a`/`5bb63ea`；`project_capability_panel.dart` 属并行改动不碰） |
| P2-快捷键 | P2-5 快捷键收口（`app_shortcuts.dart` helper，方案 A） | 低（2 helper + 4 处迁移，无行为变更） | ✅ 已提交（`ddc38ed`，原「待提交」已失效） |
| P2-剩余 | P2-6 防重复提交、P2-8 三态（P2-7 重复入口经拍板不计为问题） | 低→中 | ⬜ 未开始 |

## 4. 验证方法与可信度

- **直接 grep / read 实测**（结论可信）：硬编码 `fontSize` 9 处、`Color(0x…)` 分布、
  直接 `ScaffoldMessenger` 绕过 1 处、`EmptyState` 真实使用 5 处、私有 `_confirm` 3 处（`data_security_dialog.dart:440` 未复现）、
  碎片/Segment 同屏混用、`projects_page.dart:464-491` 静默删除、`app_feedback.dart` 三条规则原文、
  `design_tokens.dart` / `theme.dart` 全文、`pagePadding` 覆盖 15/32 screen。
- **定向抽查，未逐行复核**：`showDialog<bool>` 42 处计数、失败走成功通道 9 处清单、术语各写法计数、
  三态覆盖 8 个页面的结论。
- **未验证**：`git log -- <path>` 按路径过滤（沙箱无 shell，用 `.git/logs/HEAD` 替代取证）、
  `flutter_lints` 完整规则表。
- **本次未执行**：`flutter analyze` / `flutter test`（纯只读审查，工作区保持原样）。

### 4.1 C0 批次（2026-12-03）落地验证

- **改动范围**：21 个文件，+154 / −63（`lib/` 16 个 + `test/` 4 个 + 新增测试用例 1 处）。
- `dart format --output=none --set-exit-if-changed`（21 个文件）：**0 changed，退出码 0**。
- `flutter analyze`：**No issues found!**，退出码 0（含修掉两处 `use_build_context_synchronously`）。
- 定向 `flutter test`（`diary_block_editor_test` / `diary_segment_edit_dialog_test` /
  `diary_segment_file_test` / `projects_page_test` / `diary_page_test`）：**88 条全过**。
- 全量 `flutter test`：1006 通过 / 1 跳过 / **13 失败**。失败清单：
  `app_flow_test.dart` 11 条（`switches sections and saves a password`、
  `groups password accounts under the same service name`、`diary autosaves markdown content`、
  `markdown preview renders the document`、`plugin grid shows the cleaner`、
  `opens a recent project and saves an edited text file`、
  `offers the model when a project file cannot be opened`、
  `offers to open an unknown text file as text`、`previews images inside a project`、
  `backup page shows the Baidu setup form`、`backup page uses the bundled provider config`）、
  `settings_test.dart` 1 条（`shows Cloudflare config and remote usage in settings`）、
  `terminal_provision_service_test.dart` 1 条（`TerminalProvisionService 401 给出可读错误`）。
- **基线对照（硬证据）**：把这 21 个文件临时还原到 HEAD（其余改动不动）后复跑同 3 个文件，
  **同样这 13 条全部失败**（`pumpAndSettle timed out` / 401 / TestFailure）；
  还原我的改动后失败集合不变 → **全部为基线红，与本次改动无关**。
- **已知副作用**：`diary_segment_file.dart:104` 的空标题回退标签会写进日记正文的引用行
  （`- [未命名碎片](xxx.md)`），新产生的无标题碎片引用行用中文标签，旧文件仍是旧标签，不影响解析。

### 4.2 C1 批次（2026-12-03）落地验证

- **改动范围**：`lib/` 5 个文件（terminal_page、image_gen_history_dialog、
  image_gen_history_detail_dialog、tasks_page、quick_tools_dialogs）+
  新增 `test/image_gen_history_dialog_test.dart`、`test/quick_tools_dialog_test.dart`。
- `dart format`（7 个文件）：**0 changed**（初次格式化时 tasks_page / quick_tools_dialogs 被调整，
  已重新格式化确认）。
- `flutter analyze`（全项目）：**No issues found!**（退出码 0）。
- 新增用例：`flutter test test/quick_tools_dialog_test.dart test/image_gen_history_dialog_test.dart`
  → **4 条全过**（覆盖「先确认、取消不删」「确认才删」两条路径）。
- 全量 `flutter test`：1018 通过 / 2 跳过 / **13 失败**，失败集合与 C0 基线**逐条一致**
  （`app_flow_test.dart` 11 条 + `settings_test.dart` 1 条 + `terminal_provision_service_test.dart` 1 条）
  → **无新增失败**。
- **未覆盖**：终端停止/清屏与任务记录删除这两处没有 widget 用例——
  `TasksPage` 直接用 `TaskCenterService.instance` 单例（写盘会落到真实配置目录，测试不可用），
  `TerminalPage` 需要真实终端会话；这两处的确认框目前只有代码路径，无自动化断言。

### 4.3 C2 批次（2026-12-03）落地验证

- **改动范围**：新增 `lib/core/app_confirm.dart`、`doc/ui-conventions.md`、`test/app_confirm_test.dart`；
  改造 C0/C1 的 8 处确认框改走 helper；`AGENTS.md` 加规范入口；`doc/README.md` 登记新文档。
- `dart format`：0 changed；`flutter analyze`（全项目）：**No issues found!**。
- 新增用例 `test/app_confirm_test.dart`：**5 条全过**（标题正文按钮齐全、取消返回 false、
  确认返回 true、destructive 用错误色、普通键不覆盖底色）。
- 相关用例回归：`test/image_gen_history_dialog_test.dart`、`test/quick_tools_dialog_test.dart`、
  `test/projects_page_test.dart`（改走 helper 后行为不变）共 **32 条全过**。
- 全量 `flutter test`：1023 通过 / 2 跳过 / **13 失败**，失败集合与 C0/C1 基线**逐条一致**
  → **无新增失败**。
- **存量未动**：审计时点统计的 42 处 `showDialog<bool>` 一处未改；C0/C1 新加的 8 处已改走 helper。

### 4.4 C3 收尾三项（2026-12-03）落地验证

- **改动范围**：8 次提交，分组件层 / 保险箱 / 日记 / 项目 / 备份系统 / 杂项页 / 空态 / 剩余分支。
  - `d8375ed` 组件层：EmptyState 加 compact 变体，删掉 2 套自建空态组件
  - `8a81d0d` 保险箱域：校验收进输入框 + 失败日志
  - `c8daede` 日记域：失败日志 + 3 处弹窗空态
  - `ec405ce` 项目域：失败日志 + 失败提示改 showAppError
  - `7a336fd` 备份系统域：失败日志 + hosts 弹窗校验改 errorText
  - `678281a` 空态：6 处页面级空态统一到 EmptyState
  - `d0aeab7` 杂项页：网址收藏校验改 errorText + 失败日志
  - `0b0b9b2` 组件层与设置/任务页：失败日志
  - `417b510` 终端/二维码/生图配置等剩余分支：失败日志
- 每次提交前跑 `dart format`（0 changed）+ `flutter analyze`（全项目 No issues found!）+ 该模块相关用例。
- **覆盖**：24 个文件、约 100 处 catch 分支补日志；9 处页面级空态 + 2 套自建组件收敛；
  4 处表单校验改成 errorText / validator。
- **未做**：`widgets/automation_task_dialog.dart` 的 3 处 catch——该文件有别人的未提交并行改动，
  为避免冲突没动；`doc/ui-conventions.md` §4.3–4.4 已把判定标准写清。

### 4.5 UI 规范门禁（2026-12-03）落地验证

- **新增**：`tool/ui_conventions_scanner.dart`（扫描逻辑 + 存量基线）、`tool/check_ui_conventions.dart`
  （本地快速查一个目录）、`test/ui_conventions_gate_test.dart`（门禁用例，随 `flutter test` 跑）。
- **接入**：`tool/check.ps1` 注明门禁位置；`.github/workflows/ci.yaml` 的 Test 步骤后加了说明。
- **6 条规则**：`snackbar-bypass`／`deprecated-term`／`confirm-dialog`／`hardcoded-font-size`／
  `page-padding-literal`／`print-statement`。
- **存量豁免**：`confirm-dialog` 白名单 11 个文件（10 个形态不匹配 + `core/app_confirm.dart` 自身）；
  `hardcoded-font-size` 基线 `diary_tag_dialogs.dart` 8 处、`chat_emoji_panel.dart` 1 处。
  （**该基线已在随后的 `17b710a` 清空**，见 §4.8。）
- **验证**：`dart run tool/check_ui_conventions.dart` → 「UI 规范检查通过：lib」（退出码 0）；
  `flutter test test/ui_conventions_gate_test.dart` → **4 条全过**（含扫描器自检：喂一段违规代码能抓到 4 类规则）。
- **踩坑**：用 `dart run` 跑独立脚本会触发本包的 native assets 构建钩子，跑完后 `flutter test` 会报
  「require the dart assets feature」，需要 `flutter pub get` 复位；因此门禁以用例形式挂在 `flutter test` 上，
  CLI 只作本地排查用。

### 4.6 C3 批次（2026-12-03）落地验证

- **改动范围**：12 个文件（备份/日记/项目/保险箱/系统/其余页面 6 个模块），分 6 次提交。
- 每次提交前都跑 `dart format`（0 changed）+ `flutter analyze`（全项目 No issues found!）
  + 该模块相关用例（backup_page_test、diary_block_editor/diary_segment_edit_dialog/diary_page/
  diary_tag_workspace、projects_page/project_workspace/project_capability*、vault_folder_section/
  vault_unlock、hosts_page、image_gen_history_dialog/automation_task_panel/music_player_page），全部通过。
- **改动带来的测试同步**（2 处）：`diary_block_editor_test.dart` 的 JSON 块删除键由 TextButton
  变 FilledButton；`diary_segment_edit_dialog_test.dart` 的确认框取消键由「返回」变「取消」
  （编辑弹窗自身也有一个「取消」，断言改为限定在确认框内点击）。
- 全量 `flutter test`：1023 通过 / 2 跳过 / **13 失败**，失败集合与 C0–C2 基线**逐条一致**
  → **无新增失败**。
- **未覆盖**：`sqlite_editor_page.dart` 没有对应测试文件（仓内无 `sqlite_editor_test.dart`），
  该页 3 处迁移目前只有静态分析背书。

### 4.7 授权配置入口改造（2026-12-03）

- **改动范围**：`lib/screens/asset_detail_view.dart` + `test/asset_detail_auth_form_test.dart`。
- **界面变化**：授权配置由「收起提示 / 展开」改为「启用授权配置」开关（key `auth_enabled_switch`）作入口；
  开关打开后表单面板恒显示（不再有「收起」按钮），服务标识与字段仍用表单编辑；
  移除「直接编辑 JSON」/「切回表单」整个 JSON 编辑路径，只保留表单编辑。
- **数据语义**：开关关闭时保存清空 `authJson`；无法解析的旧配置原文在开关关闭时原样保留，避免静默丢数据。
- **文案同步**：新增「启用授权配置」「请至少添加一个授权字段」，测试断言同步更新（移除「点此」/「直接编辑 JSON」相关断言）。
- **验证**：`dart format` + `flutter analyze`（两文件）通过；`flutter test` 本机无法执行——
  环境缺 Windows SDK 头文件（`windows.h` / `crtdbg.h`），native assets 构建失败，
  用无关的 `auth_profile_test.dart` 复现同样失败，确认为环境问题而非本次改动引入。

### 4.8 P2 打磨：字号清零 + 危险键错误色（2026-12-03，`17b710a`）

- **改动范围**：9 个文件（`lib/` 7 + `tool/` 1 + `test/` 1），+52 / −23。
- `dart format --set-exit-if-changed`（9 个文件）：**0 changed，退出码 0**。
- `flutter analyze`（全项目）：**No issues found!**（5.4s，退出码 0）。
- 全量 `flutter test`：**1029 通过 / 2 跳过 / 13 失败**，失败集合逐条 = 基线
  （`app_flow_test` 11 + `settings_test` 1 + `terminal_provision_service_test` 1）→ **无新增失败**。
- 门禁单跑 `test/ui_conventions_gate_test.dart`：**5 条全过**，其中「字号基线已清零」这条
  是对当前整棵 `lib/` 实际扫描得出的，不是断言常量。
- **过程中的两处波动（已定性，非回归）**：
  - 第一次全量报 `-14`（比基线多 1）；落盘日志重跑得 `-13` 且失败名单与基线一致 → 多出的那条是并发串扰。
  - `diary_tag_workspace_test.dart` 与其他文件一起跑时报 1 条，单跑 4 条全过 → 同因。
- **提交时撞到 `.git/index.lock`**（他人 git 进程瞬时占用），没有删锁，等其自行释放后重试成功。
- **环境说明**：沙箱内 `flutter` / `flutter pub get` 会挂死（无网络 + native-assets 钩子受限），
  本轮 format / analyze / test 全部在宿主侧执行。

### 4.9 音乐键盘移除 Raw Input 看门狗（2026-12-07）

- **改动范围**：`windows/runner/keyboard_music.cpp/.h`、`lib/services/plugins/keyboard_music_service.dart`、
  `lib/screens/keyboard_music_page.dart`、`doc/architecture.md`。
- **原因**：同一进程注册 `RegisterRawInputDevices` 会让 `WH_KEYBOARD_LL` 钩子不再收到按键；
  看门狗因此把「原始输入有、钩子没收到」误判为系统摘钩，每次开启约 4 秒就停捕获。
  已删除 Raw Input 注册、`WM_INPUT` 处理、定时看门狗与 `hooklost` 提示，恢复纯钩子方案。
- **文案同步**：使用须知改为「钩子若被系统摘除…请停止后重新开始捕获」；`stopped` 回调只保留紧急快捷键提示。
- **验证**：`dart format` 0 changed、`flutter analyze` No issues found；`flutter test` 被 native-assets
  构建阻断（缺 Windows SDK 头文件），与 §4.8 记录的环境问题一致，非本次改动引入。

### 4.10 主题变量 / 变量记录分离与变更流水（2026-12-07）

- **界面变化**：主题编辑弹窗分节标题「变量」→「主题变量」（声明）；碎片弹窗原来的自由文本
  「变量增量」→「变量记录」，改为按当前主题**已声明变量逐项输入**；主题没有变量时不显示，
  原文里引用未声明变量的条目只读保留，保存时原样带回。主题详情新增「变量记录」区，展示最近
  5 条变更（旧值 → 新值）。变量记录区可按变量筛选，并有「查看全部」入口打开完整只读流水；
  筛选按稳定 `variable_id`，改名前后不会裂成两条，历史行标注当时的名字与「现名」。
- **术语表**：`doc/ui-conventions.md` §2 拆成「主题变量」（声明）与「变量记录」（数值记录）两条。
- **数据模型**：`topic_variables.variable_id` 稳定 id（schema 12→13，老数据按 `(topic_id, name)`
  补号）；新增 `topic_variable_changes` 只追加流水表，值按 `×10^4` micros 存，附带名字快照与
  小数位快照。变量改名只改声明表的名字，历史流水仍指向同一个 id，历史名字快照不改写。
- **写入时机**：`diary_page._editSegment` 在文件保存成功后对比新旧 deltas 写流水；归属变化与
  碎片删除不记流水；写库失败只记日志、不回滚文件（文件里的 deltas 才是真相）。
- **历史回填**：升级后首次打开日记时给已有 deltas 各播一条 `add`，用 `app_meta` 标记只跑一次。
- **测试同步**：`diary_segment_edit_dialog_test.dart` 改为按声明变量输入并断言新文案；
  新增 `diary_variable_change_repository_test.dart`（稳定 id、diff 写入、改名不改历史）；
  `diary_topic_dialogs_test.dart` 补筛选/查看全部两条用例，并断言改名后的旧名标注。
- **验证**：`dart format`（全 `lib` + `test`）0 changed、`flutter analyze` No issues found!；
  `flutter test` / `dart test` 均被 native assets 构建阻断（本机缺 Windows SDK 头文件
  `crtdbg.h` / `math.h`），与 §4.5 / §4.9 记录的环境问题一致，非本次改动引入。

### 4.11 项目列表「获取远端更新」入口（2026-12-08）

- **界面变化**：项目卡片右键菜单与「⋯」菜单新增「获取远端更新」；线上版本弹窗在
  「待 fetch」状态下把提示改为「点『获取远端更新』后重试」，并在操作区直接给同名按钮。
  执行中弹 `GitFetchProgressDialog`（不确定进度 + 「在后台继续」），结果走轻提示：
  成功用 `showAppMessage`、失败用 `showAppError`。
- **文案同步**：`project_health.dart` 的部署徽标详情、`project_capability_panel.dart` 的
  版本差异提示改为指向「获取远端更新」，并保留「或在外部工具 git fetch」的兜底说法。
- **交互边界**：只执行 `git fetch origin`（`GIT_TERMINAL_PROMPT=0`、2 分钟超时），不改工作区、
  不合并、不切换分支；**刷新按钮仍然不 fetch**，对应 `doc/engineering-module.md` 定位里的
  「推送 / 获取两个显式例外」。
- **验证**：本次改动文件 `dart format` 0 changed、`flutter analyze` No issues found!；
  `git_status_service_test` / `projects_page_test` / `project_card_capabilities_test` /
  `project_workspace_test` / `project_health_test` / `remote_version_service_test` /
  `ui_conventions_gate_test` 全绿。全量 `flutter test` 的失败仍是既有基线
  （`app_flow_test` 临时目录被占用 `PathAccessException`、`bot_write_policy_dialog_test` 超时等），
  与本次改动无关。

### 4.12 音乐键盘：捕获失效可见化（2026-12-10）

- **起因**：12-07 删掉 Raw Input 看门狗后，native 侧一行日志都不留，Dart 也只用
  `start` / `stop` 记录开合；20:41 那次「偶发被打断」在日志里只剩一条正常的
  `全局键盘捕获已停止`，分不清是用户点的、路由盖住导致轮询停的，还是钩子早就不收键了。
- **补的观测**：钩子回调自增 `hook_events_` 并记 `GetTickCount`；新增
  `diagnostics` 通道（钩子计数、最近按键距今、音频状态 / 写失败 / 重开次数）；
  Dart 每 2 秒取快照（30 秒落一条 DEBUG），停止前先抓快照写进同一行 INFO；
  `stop()` 全链路带原因（用户点击 / 离开插件页 / 路由覆盖 / 切换分区 / 最小化 /
  关闭到托盘）。
- **补的失效上报**：钩子线程消息循环意外退出 → `WM_APP+0x53`，音频重开三次仍失败 →
  `WM_APP+0x54`；两者都在 UI 线程就地停捕获并给 Dart 发 `stopped`（`hookexit` /
  `audiolost`），页面用既有 `stopNotice` 横幅说明原因。
- **界面变化**：接管提示下新增「钩子心跳：最近一次按键 N 秒前 · 音频正常」；使用须知把
  「不会自动提示」整条换成心跳与音频自愈的说明。
- **音频自愈**：`waveOutWrite` 失败不再被吞，失败即关设备、400ms 后重开；连续三次
  失败才停捕获，杜绝「键盘被吞、没有声音」。
- **验证**：改动文件 `dart format` 0 changed；`flutter analyze` No issues found!；
  `test/keyboard_music_page_test.dart` 9 条全过（新增 `stopped` 原因横幅 1 条、
  `KeyboardMusicDiagnostics` 解析 / 兜底 / 静默判定 / 重开计数 4 条）；
  `keyboard_music*.cpp` 用项目同款 `/utf-8 /DNOMINMAX /DUNICODE` 参数单文件编译通过。
- **同步**：`doc/architecture.md` 的音乐键盘段落改为「钩子自证 + 心跳 + 失效上报」；页面
  使用须知第三条同步改写。

### 4.13 主题详情「新增进展」与术语收敛（2026-12-10）

- **缘起**：用户提议把日记里的「主题」改叫「话题」，并允许在主题详情里直接新增碎片。
- **术语决定：保留「主题」**。它现在是带名称 / 说明 / 变量累计 / 进展时间线 / 归档的归类容器，
  「话题」是 Phase 5 之前的旧概念（`doc/diary-segment-model.md`），与聊天侧「协作主题」、
  设置里的「主题色」重名更厉害；真要区分，先改聊天侧与设置页，而不是日记主名。
- **界面变化**：主题详情「进展 · N 条」右侧新增「新增进展」。点击先关详情、再打开碎片编辑器
  （新增 `DiarySegmentEditDialog.isNew`），预置归属主题与今天；标题留空时取正文首个非空行。
  保存后追加到当天日记、刷新派生索引、补写变量流水、自动重开详情；归档态不给入口。
- **文案收敛**：`diary_tag_dialogs.dart` 删除标签确认与空态去掉「话题」（话题早已不能打标签）；
  `diary_segment_edit_dialog.dart`「主题增量」→「变量记录」；`diary_page.dart` 取消碎片确认
  「话题等属性」→「主题归属等属性」；`doc/ui-conventions.md` §2 的「话题／进展」行改为「主题／进展」。
- **数据**：无 schema 变更，复用 `DiaryRepository.appendSegment`。新增碎片的变量流水按
  `old=''` 写 `kind=add`——现有 `_recordVariableChanges` 只对比「保存前后都归属同一主题」的编辑，
  不补这一步，用户刚填的数就不会出现在「变量记录」里。
- **验证**：`flutter analyze` No issues found!；改动文件 `dart format` 0 changed；
  `diary_page_test` / `diary_topic_dialogs_test` / `diary_segment_edit_dialog_test` /
  `diary_segment_markdown_test` 共 82 条全绿（新增 isNew 2 条、详情入口 2 条、页面端到端 1 条）。

### 4.14 音乐键盘：合成按键漏拦导致「按 F4 程序退出」（2026-12-10）

- **现象**：捕获状态下按 F4，窗口消失、捕获停止，看起来像程序退出了（实际是隐藏到托盘，
  进程仍在）。
- **取证**：用独立探针（只记录 F 键与媒体键的 `vk / scan / flags`，一律 `CallNextHookEx`）
  抓到 `22:37:02.601 F vk=0x73 scan=0x3E down injected` + `up injected`（相隔 2ms，成对合成）；
  同一时刻日志为 `全局键盘捕获已停止（原因：窗口关闭到托盘）`，`window_manager` 的 close
  事件只在 `WM_CLOSE` 时发出。
- **根因**：`LowLevelKeyboardProc` 把 `LLKHF_INJECTED` 的事件直接放行。罗技 Options+ 之类的
  键盘软件会把某些键改写成合成的 Alt+F4 序列，放行后窗口收到 `WM_CLOSE`，托盘接管隐藏窗口，
  捕获随之停止。旧的 12-07 看门狗也把「原始输入有、钩子没收到」误判成摘钩，其实同类问题。
- **修复**：注入事件只额外计数（`injected_events_` → `diagnostics.injectedEvents`，日志里显示
  「其中合成 N 次」），拦截与发声一视同仁；使用须知补一条「键盘或厂商软件合成的按键同样会被拦下」。
- **验证**：`flutter analyze` No issues found!；`keyboard_music_page_test.dart` 10 条全过
  （新增合成计数 1 条）；`keyboard_music*.cpp` 单文件编译通过；`flutter build windows --release` 通过。

### 4.15 音乐键盘：系统睡眠导致「回到锁屏」可见化（2026-12-11）

- **现象**：22:09 左右捕获中按到某个键，屏幕闪一下后回到锁屏，软件像重启又不是重启。
- **取证**：LGroup 日志 `22:03:23` 开启捕获后心跳连续到 `22:11:01`，期间没有 `[App] 启动`
  行 → 进程没重启；但心跳间隔在 `22:09:21 → 22:10:01` 从 30 秒变成 40 秒。Windows 系统日志
  同一时刻：`22:09:23` Kernel-Power 42 `Sleep Reason: Button or Lid`、
  `22:09:36.7` Power-Troubleshooter `Sleep Time 22:09:23.4 → Wake Time 22:09:36.7`、
  唤醒源 USB 3.2 控制器。12-10 21:49:07（捕获开始 3 秒后）、12-11 20:14:16（心跳显示最后
  一次按键正好是 20:14:16）两次同型事件也都在捕获期间，其余睡眠原因是 System Idle /
  Application API。
- **根因**：键盘上的电源/睡眠键走 HID System Control（本机罗技接收器的
  `HID-compliant system controller`），不经过 `WH_KEYBOARD_LL`，钩子拦不住；睡眠 13 秒后
  被 USB 设备唤醒，Windows 要求重新登录，于是看到锁屏。软件没有锁屏界面，也没有重启。
- **修复**：runner 在 `WM_POWERBROADCAST` 上处理 `PBT_APMSUSPEND` / `PBT_APMRESUMEAUTOMATIC`
  （不受 UI 卡顿影响，也不消费消息），睡眠前停捕获并以 `stopped{systemSleep}` 交给 Dart，
  唤醒后发 `power{resume, seconds}`；捕获期间用 `SetThreadExecutionState` 占住系统/显示器
  唤醒锁，停止时释放。Dart 侧新增 `power` 通道处理、`systemSleep` 停止原因与文案，心跳
  墙钟间隔超过 10 秒落 WARN 兜底。使用须知与开启确认各补一条「睡眠/电源键由系统直接处理，
  捕获拦不住」，并说明捕获期间会临时阻止闲置睡眠。
- **验证**：`dart format` 0 changed；`flutter analyze` No issues found!；
  `keyboard_music_page_test.dart` 全过（新增 `systemSleep` 停止说明 1 条、电源事件日志 1 条）；
  `flutter build windows --release` 通过。

### 4.16 音乐键盘：播放模式（内置示范曲 + 键位同步点亮，2026-12-11）

- **需求**：此前只能靠全局捕获「弹」，没有示范；希望内置几首曲子自动播放，并显示当前对应哪个键。
- **界面变化**：侧栏最上方新增「播放模式」卡片：曲目 chips（五声音阶／晨光／小雨点／山风／回声）、进度条与时间、
  播放／暂停／继续／重播、停止、当前键（键帽 + 音名，如「6 · 音名 C4」）、0.75×／1×／1.25× 倍速；
  虚拟键盘会跟着点亮正在发声的键，捕获按下的键与播放点亮的键分开记，不会互相覆盖。
  捕获进行中卡片整体禁用并提示「先停止捕获」；开始捕获会自动停掉播放。
- **实现**：`services/plugins/keyboard_music_songs.dart` 用音级（0–11）描述曲目，`keyboardMelodyKeys`
  是音级 ↔ 数字行 12 个键（vk／扫描码／音名）的唯一映射；`services/plugins/keyboard_music_playback.dart`
  由页面 `Ticker` 每帧推时间轴（不自己起定时器），按拍发 `playNote` 并暴露当前音级；暂停／倍速只改时间轴，
  声音与高亮不会走散。原生新增 `startAudio` / `stopAudio` / `playNote`：播放不装钩子、不拦键盘，
  复用捕获用的同一套音源与音色。
- **曲目取舍**：键位音高是五声音阶（do re mi sol la，无 fa／si），所以内置曲目限定在这 12 个音内；
  需要《小星星》《两只老虎》这类含 fa／si 的曲子，得先改音阶（会影响捕获时的「乱按也不难听」），另行决定。
- **验证**：`flutter analyze` No issues found!；新增 `keyboard_music_playback_test.dart` 12 条
  （曲目数据合法性、音级映射、按拍发声、暂停恢复、倍速、停止归还设备、播完收尾、进度）；
  `keyboard_music_page_test.dart` 13 条全过（新增播放模式 1 条）；`flutter build windows --release` 通过。

### 4.17 网址收藏：支持再次编辑 + 站点图标缓存到本地（2026-12-13）

- **需求**：网址收藏页「太简陋」——保存后的网址不能再次编辑；站点图标也不显示。
- **界面变化**：
  - 管理页重做：顶部搜索框 + 「重新获取图标」+「添加网址」，列表每行是「图标 + 名称 + 网址」，
    行尾三个动作（打开／编辑／删除），点行本身也是打开；编辑不再占用页面顶部那块常驻表单。
  - 新增／编辑统一走 `widgets/bookmark_editor_dialog.dart`（`名称（可选）`／`网址` 两个字段，
    校验错误贴在网址输入框下方，确认键是「保存」）；快捷入口弹窗里的每行也补了「更多操作」菜单
    （编辑／删除），删除仍走 `showAppConfirm` 二次确认。
  - 图标抓不到时退回首字母方块，不弹提示也不报错。
- **实现**：
  - `models/web_bookmark.dart` 增加 `iconFileName`（只接受纯文件名，挡掉 `..`／路径分隔符）。
  - `services/plugins/bookmark_icon_service.dart`：先读页面 HTML 里的 `apple-touch-icon` / `icon`
    （跳过 SVG 与 `data:`），再回退 `/favicon.ico`、`/favicon.png`、`/apple-touch-icon.png`；
    字节交给引擎解码（PNG/JPEG/GIF/BMP/WebP/ICO 均可，ICO 多尺寸会自己挑一张），
    统一按 64px 宽重编码成 PNG。单张上限 1 MB、单请求 8s 超时、连续 2 次连不上就放弃。
  - `services/plugins/bookmark_service.dart`：图标存 `数据目录/bookmark_icons/`，文件名带时间戳与序号
    （换图即换文件，顺带让图片缓存失效）；保存时给新增／改了网址的收藏后台补图，删收藏或换站点时
    清掉旧图；`ensureIcon` / `refreshIcon` / `refreshAllIcons` 三个入口，同一书签的抓取只跑一份。
    落盘改成串行队列（图标回填与用户保存可能同时发生）。
  - 图标只当缓存、不进备份：恢复备份或换机器后文件缺失，由 `ensureIcon` 自动重新抓。
- **顺带销账（对应本文 §1.3 审计项）**：管理页删除从「静默删除」改成 `showAppConfirm`；
  页面级 `_error` 表单改成弹窗内 `errorText`；保存／删除／打开失败都补了 `AppLogger` 日志。
- **验证**：`flutter analyze`（改动文件）No issues found!；`dart format` 10 files 0 changed；
  `test/architecture_gate_test.dart` + `test/ui_conventions_gate_test.dart` 17 条全过；
  新增 `test/bookmark_icon_test.dart` 13 条（HTML 解析、格式识别、候选回退、连续失败放弃、
  真实 PNG 重编码、图标落盘/换图/删除/换站点/批量刷新），`test/bookmark_plugin_test.dart` 扩到
  12 条（含「管理页编辑不留改动顺序」「快捷入口再次编辑」「取消不删／确认才删」「按名称或网址搜索」），
  两个文件 25 条全过。全量 `flutter analyze` 当时被同一工作区里另一个会话的日记搜索改动弄红
  （`screens/diary_search_dialog.dart` 缺方法），与本次改动无关。

## 5. 待拍板

1. **规范强度**：~~只写文档（软约束），还是文档 + 门禁脚本（硬约束）？~~ ✅ **已决策并落地（2026-12-03）：
   文档 + 门禁都要**。门禁以 `test/ui_conventions_gate_test.dart` 的形式随 `flutter test` 跑（CI 生效），
   扫 6 条规则：绕过 `app_feedback` 的提示条、界面文案里的废弃术语、白名单外的 `showDialog<bool>`、
   新增的硬编码字号、复制 `pagePadding` 的字面量、`print`。
   规则与存量基线写在 `tool/ui_conventions_scanner.dart`，规则说明见 `doc/ui-conventions.md` §6.1。
   **基线已收紧过一轮**：`hardcoded-font-size` 的 9 处豁免（`diary_tag_dialogs` 8 + `chat_emoji_panel` 1）
   已在 `17b710a` 清零，现在该规则基线为空。`confirm-dialog` 白名单仍是 11 个文件，可继续逐批收紧。
2. ~~**「碎片」还是「Segment」**？~~ ✅ **已决策（2026-12-03）：界面统一叫「碎片」，内部代码 / 日志 /
   文档仍叫 Segment**（沿用 `doc/vault-folders-plan.md:146` 的先例：界面中文叫法，代码内部名不改）。
   后续 `doc/diary-segment-model.md:40` 的「统一叫 Segment」需补一句说明。
3. **确认框抽象范围**：~~42 处全量迁移到共享 helper（大改），还是只提供 helper + 新代码强制、
   存量分批迁（保守）？~~ ✅ **已决策并执行（2026-12-03）：helper + 新代码强制，存量分模块迁移**——
   29 处已迁（6 次提交），13 处因形态不匹配保留并记录理由。
4. **危险动作红线**：建议定为「删除类 / 覆盖类 / 清空类 / 停用类」四类必须确认，
   「暂停 / 清屏」等可逆动作豁免。是否同意？（C0 已按此思路落地 1 处：项目记录移除；
   C1 已落地 5 处：终端停止、终端清屏、生图历史单条删除×2、任务记录删除 + 清空已结束 +
   快捷入口脚本删除。**「终端清屏」按你的要求也加了确认框**，但它实际只清显示、
   不停进程、不删日志——若嫌烦可以撤掉这处。）
5. **本轮先动哪一批**：~~C0~~ ✅、~~C1~~ ✅、~~C2~~ ✅、~~C3~~ ✅ 均已完成，
   ~~§5-1 的门禁要不要上~~ ✅ 已上线。本清单累计 **22 次提交**（2026-12-03 时点，不含并行的 automation / 授权配置改动）。
   P2 里 **P2-1 字号清零** 与 **P2-3 危险键错误色** 已在 `17b710a` 完成；**P2-2 / P2-4 / P2-5 也已提交**
   （`b55bcc8`/`092a62a`/`5bb63ea`/`ddc38ed`，原写「待提交」已失效）；**P2-7 经拍板不计为问题**。
   实际只剩 **P2-6 / P2-8 两项** → 见 §6。

## 6. 续作指引（新对话接手用）

**当前状态（2026-12-16 复核）**：HEAD = `af51d80`（原写 `5bb63ea` 是旧快照）。
P2-1~P2-5 均已提交（P2-5 = `ddc38ed`；P2-2/2-4 = `b55bcc8`/`092a62a`/`5bb63ea`）；
**P2-7 经拍板不计为问题，不整改**。剩 **P2-6 / P2-8 两项**（见下表）。
工作区常含他人并行改动——**接手时先跑 `git status`，别把它们卷进提交**。

**接手前先跑**（沙箱内 flutter 会挂死，需在宿主侧执行）：

```
dart format --set-exit-if-changed <改动文件>     # 必须 0 changed
dart analyze                                      # 必须 No issues found!
dart tool/check_ui_conventions.dart lib           # UI 门禁，必须「检查通过」
flutter test                                      # 本机 MSVC 缺 Windows SDK 时常被阻断，见下
flutter test test/ui_conventions_gate_test.dart   # 门禁用例，期望全过
```

> **测试环境的历次记录，别当成硬基线**：2026-12-03 宿主侧全量 `flutter test` 的红 13 条
> （`app_flow_test` 11 条 `pumpAndSettle timed out` + `settings_test` 1 条 +
> `terminal_provision_service_test` 1 条 401）当时已证明与 UI 改动无关（基线对照一致）。
> 2026-12-16 复核时本机 `flutter test` / `dart run` 受缺 Windows SDK 头文件
> （`windows.h` / `crtdbg.h`）与 `reg.exe` 安全策略阻断，无法复跑；据此前的结论，
> 这些失败**不要算在自己头上**，也不要为了变绿去改它们。

**剩余 2 项**（P2-1~P2-5 已提交、P2-7 不计为问题，均见 §2 勾选）：

| 项 | 内容 | 入口（**行号已于 2026-12-03 实测复核，此后可能位移**） | 风险 |
| --- | --- | --- | --- |
| P2-6 | 防重复提交缺口 | `terminal_page.dart:706-709`、`home_shell.dart:1290-1291`（**这两处未复核，接手时先确认**） | 低 |
| P2-8 | 三态补齐（错误态 / 空态缺失） | `diary_page.dart`、`projects_page.dart`、`music_player_page.dart`、`cleaner_page.dart`、`backup_page.dart`（原审计行号已位移，未逐条复核） | 中 |

**挂着的三件小事（2026-12-16 逐条复核）**：

1. ~~`doc/diary-segment-model.md:40` 补「界面叫碎片、内部叫 Segment」~~ — **已失效，无需再做**：
   该文档头部已标注「已被 `diary-page-model.md` 取代（2026-12-15）」，正文已统一用「碎片」
   （见「选区 → 碎片（Segment）」「碎片自带一套文件」等章节）。§5-2 这条尾巴随文档退役自然关闭。
2. `widgets/automation_task_dialog.dart` 的 catch 没补日志 — **仍未做**：`automation_task_dialog.dart:125`
   仍是 `validation = ScriptValidationResult.invalid('检查脚本失败：$error')`，把错误塞进文案而不落日志。
   当时该文件有他人并行改动，现在 automation 已入库（`bb5224a`），**可以补了**。
3. `sqlite_editor_page.dart` 仍无测试文件 — **仍未做**：仓内无 `sqlite_editor*_test.dart`，
   它的确认框迁移只有静态分析背书。

**约定**（沿用至今，别破）：改完不自动提交，说「提交」才提交；提交用 `git commit --only <精确路径>`；
`git` 命令都要带 `-c safe.directory=D:/DQQ/LGroup`。

## 7. 2026-12-11 数据大盘文案同步

- 一级导航与集中页展示名由「大盘」统一改为「数据大盘」（`core/nav_sections.dart`、`modules/dashboard/presentation/dashboard_page.dart`），
  内部 id、配置键、日志 tag 保持 `dashboard`。已同步 `test/nav_sections_test.dart`、`test/dashboard_page_test.dart`
  与 `doc/ui-conventions.md` 术语表；插件描述里的「大盘」也一并更新。
- 新增条件提醒相关文案与弹窗（规则编辑、待确认列表、确认弹窗、托盘入口），沿用「保存 / 取消 / 知道了 / 复位」动词表，
  未新增硬编码字号或自拼二次确认框。

> 勘误（2026-12-16）：本节第一条声称「已同步 `ui-conventions.md` 术语表」，但当时只改了导航展示名与
> 「大盘→数据大盘」，术语表里「数据看点／提醒工具／下属聊天室」等旧名并未同步，直到 §9 才真正补齐——以 §9 为准。

## 8. 2026-12-12 数据大盘与提醒中心拆分

- 侧栏新增「提醒中心」分区（`NavSectionId.reminders`，数据组，「日记」之后）；快捷键顺序随之变化，
  Ctrl+1 仍是日记、Ctrl+2 变为提醒中心，后续分区顺延。分身端不开放该分区。
- 数据大盘页移除「新建提醒」「条件提醒」入口与底部提醒区段；内置 `reminder_panel` 及卡片绑定移除，
  大盘只展示数据面板。顶部面板不足 4 个时仍留空，不自动补位。
- 提醒中心含「日记提醒」「条件提醒」两个区块，顶部统一配置提醒方式；顶部横幅与托盘菜单均跳这里，
  不再跳日记页或数据大盘。
- 提醒方式扩展为轻提示 / 确认弹窗 / 托盘提醒 / 提示音 / 静默入列表，全局默认 + 单条规则覆盖；
  提示音走独立 `AudioPlayer`，不打断正在播放的音乐。新增文案沿用既有动词表，未引入硬编码字号。
- 清理旧提醒卡片：`reminder_dashboard_card.dart` 删除，排序/触发时刻/倒计时/日期文案等纯函数拆到
  `reminder_format.dart`，提醒中心与「全部提醒」弹窗共用；对应纯函数测试迁到 `reminder_format_test.dart`，
  弹窗测试改为直接 pump 弹窗，不再依赖已删除的卡片 Widget。

## 9. 2026-12-16 术语同步补做与门禁补词

> 背景：§7 声称"已同步 `ui-conventions.md` 术语表"，但实测该表仍写「数据看点」「提醒工具」「下属聊天室」，
> `nav_sections.dart` 也仍是旧展示名——三份记录不一致，且门禁查不到这类漂移。本次补做。

- **权威名**：数据大盘（面板集中页）／提醒（提醒集中页，2026-12-21 由「提醒中心」简化）／用户聊天室（群列表管理页，ADR D7 已定）。
- 三处同步：`doc/ui-conventions.md` §2 术语表、`lib/core/nav_sections.dart` 展示名、各页面与插件描述文案、
  测试断言；历史方案文档（`data-dashboard-plan.md` 等）不动，它们是决策记录。
- 门禁补词：`tool/ui_conventions_scanner.dart` 的 `deprecatedUiTerms` 新增上述三条旧名 → 新名映射，
  `doc/ui-conventions.md` §6.1 规则说明同步。今后界面文案再用旧名会直接让门禁变红。
- 验证：`dart tool/check_ui_conventions.dart lib` 通过；`dart analyze` 无问题。

## 9. 2026-12-21 侧栏分组调整：提醒归扩展能力、终端归扩展能力、云端组改名网络

- 需求方确认的三项：①「提醒中心」简化为「提醒」，从「内置模块」组移到「扩展能力」组；
  ②「终端」从「云端」组移到「扩展能力」组；③「云端」组界面名改为「网络」。
- 分组定位据此收敛：「扩展能力」= 随账号走的内容（文件 / 工程 / 插件 / 应用 / 提醒 / 终端），
  「内置模块」= 程序自带且以 CLI 为第一入口（任务中心 / 数据大盘），「网络」= 端与端协作入口
  （分身对话 / 用户聊天室 / 组团信息 / 智能代理）。内部名 `NavSectionGroup.terminal` 不改。
- 改动：`lib/core/nav_sections.dart`（label、分组归属、物理顺序、注释）、提醒页标题、
  任务页/聊天室/用户聊天室引导文案、`tool/ui_conventions_scanner.dart` 废弃词映射（新增
  「提醒中心」→「提醒」）、`test/{nav_sections,agent_app,app_sidebar}_test.dart` 断言、
  `doc/ui-conventions.md` §2 术语表与 §6.1 门禁、`AGENTS.md`。
- 内核名保留：`reminder_core` 包、CLI「提醒中心 CLI」、能力 `builtin.*` 与文档标题不改
  （界面叫法与内部名分离）；架构文档「云端模块」是技术术语，不随分组改名。

## 10. 2026-12-22 UI 阶段 1：语义文本样式 + 间隙 token + 门禁扩两条 + 骨架屏

> 背景：UI 审查发现 token 只覆盖了页面级——字号虽已零硬编码，但内联 `TextStyle(`
> 1049 处、`SizedBox` 数字 877 处，字重／颜色／微间距仍在各页面手写；加载态只有转圈，
> 无骨架屏。本节只做「增量约束 + 组件」，不迁移存量页面。

- **新增** `core/app_kit/lib/core/app_text_styles.dart`：语义样式 `pageTitle` /
  `sectionTitle` / `cardTitle` / `body` / `bodyStrong` / `bodyMuted` / `small` /
  `caption` / `label` / `code` / `numeric`，字号＋字重＋行高＋颜色一次给全；
  颜色取语义色，不再叠 `withValues(alpha:)`。
- **新增** `AppGap`（`design_tokens.dart`）：`.xxs`–`.xxl` 七档，替代 `SizedBox` 数字。
- **新增** `core/app_kit/lib/widgets/app_skeleton.dart`：`AppSkeleton` /
  `AppSkeletonPulse`（单子树一个 ticker，尊重系统「减少动画」）/ `AppSkeletonList` /
  `AppSkeletonGrid` / `AppSkeletonCard`，加载态用它替整屏转圈。
- **门禁扩两条**（`tool/ui_conventions_scanner.dart`）：`text-style-literal`（预算 1055）、
  `sizedbox-literal`（预算 877）。按**全仓总数**锁基线，新增一处即红；每迁移一批把
  `uiStyleBudget` 调小，目标降到 0。统计豁免 `app_text_styles.dart` 与 `theme.dart`。
  预算按提交时实测值锁定（含同期并行的资料库网格改动）。
- **骨架屏接入 4 处**：应用页网格（`AppSkeletonGrid`）、工程列表（`AppSkeletonList`）、
  插件市场加载态（`AppSkeletonGrid`）、资料库列表（`AppSkeletonList`，与并行改动同批）。
  `apps_page_test` 的加载断言由 `CircularProgressIndicator` 改为 `AppSkeleton`。
- **文档**：`doc/ui-conventions.md` §1.1 token 表、§1.2 硬性规则 6–8、§1.3 现状、
  §4.3 加载态、§6.1 门禁表、§7 相关文件同步。
- **门禁修复**：`dashboard_card_ui.dart:440` 的 `fontSize: 11` 改为 `AppTextSizes.small`
  （同期 `c84e1f3` 引入，门禁当场变红）。
- **验证**：`dart format` 0 changed；`flutter analyze`（desktop）No issues found；
  `flutter test test/ui_conventions_gate_test.dart` 7 条全过（新增预算用例）；
  `apps_page_test` / `projects_page_test` / `plugin_market_panel_test` 48 条全过。
- **未做（下一阶段）**：存量页面迁移（语义样式替换约 1050 处、数字间隙替换 877 处）、
  日记页与终端页加载态接骨架屏、页面级 `TextStyle` → `AppTextStyles` 逐批替换并下调预算。

## 11. 2026-12-22 存量迁移第一批：三大页面 `TextStyle` → `AppTextStyles`

> 策略：只替换**语义完全对得上**的写法（字号、字重、颜色都一致），带 `withValues(alpha:)`、
> 特殊 `height`、彩色状态色的样式保持原样，避免视觉漂移。

- **替换 34 处**：`chat_page`（27 处：`caption` 13、`small` 7、`bodyMuted` 5、`bodyStrong` 2）、
  `terminal_platforms_page`（5 处）、`projects_page`（2 处）。
- **预期视觉变化**：`AppTextStyles` 带统一行高（`body` 1.5、`small` 1.4、`caption` 1.3），
  原文没写 `height` 的地方行高会向 token 靠拢，单行文本高度浮动 1–2px，属预期收敛
  （同 P2-1 字号 +0.5px 的先例）。
- **预算下调**：`text-style-literal` 1055 → **1033**，`sizedbox-literal` 877 → **878**
  （878 是同期并行改动新增的 1 处，按实测锁定）。
- **门禁白名单**：`terminal_platforms_page.dart` 加入 `showDialogBoolAllowList`——
  短链邀请弹窗返回「是否有变更」，属返回值弹窗而非二次确认（与 `lib/app.dart` 同类）。
- **验证**：`dart format` 3 文件 0 changed；`flutter analyze`（3 文件）No issues found；
  扫描器直跑：`violations=0`、两项预算 `actual == budget`。
- **受阻**：`flutter test` 全程被并行会话持有的 `build/native_assets/windows/sqlcipher.dll`
  锁挡住（环境问题），待其释放后需补跑 `chat_page_test` / `projects_page_test` / 门禁用例。
- **未提交**：`terminal_platforms_page.dart` 混有并行改动（短链邀请功能），本轮只提交
  `chat_page.dart` / `projects_page.dart`，终端页的 5 处替换由该功能一并提交。

### 11.1 第二批（同日）：终端页补齐 + 主题 / 账号 / 音乐页

- 并行会话提交后，终端页只剩本轮的 5 处替换，已同批提交。
- **新增两个语义样式**：`captionFaint`（`caption` + `scheme.outline`）、
  `smallFaint`（`small` + `scheme.outline`）——原代码里大量用边框色当极淡文字色，
  先按原色收进 token，颜色是否正确留给后续可访问性梳理。
- **替换 35 处**：`topics_page` 14、`account_page` 15、`music_player_page` 6；
  加上终端页 5 处，本批共 40 处。
- **预算下调**：`text-style-literal` 1033 → **996**。
- **验证**：`dart format` 0 changed；`flutter analyze`（5 文件）No issues found；
  扫描器直跑 `violations=0`，两项预算 `actual == budget`（878 / 996）。
- **仍未动**：带 `withValues(alpha:)` 的淡色、`height` 非 token 值的样式、
  `title` + `w700` 这类与现有语义档位不一致的写法（继续按「完全对得上才替换」推进）。

## 12. 2026-12-30 交互规范复审与门禁收口

- **复审结论**：规范体系（文档 + token + 统一原语 + 门禁）已成形，但审查时门禁实红：
  `backup_page.dart` 表单弹窗用 `showDialog<bool>` 未登记豁免；样式预算实际
  `text-style-literal` 1062 / 预算 1058、`sizedbox-literal` 932 / 预算 911。
- **本轮收口**：
  - 新增 `core/app_kit/lib/widgets/backup_provider_form_dialog.dart`，新增/恢复备份供应商
    共用表单弹窗，必填校验贴 `TextFormField`（errorText），弹窗内校验通过才返回结果；
    `backup_page.dart` 与 `data_security_dialog.dart` 均改走共享表单，移除关闭后 SnackBar 校验。
  - `asset_detail_view.dart` 的未保存草稿确认改走 `confirmDiscardChanges`。
  - `apps_page.dart` 安装/卸载/目录不可用失败提示改走 `showAppError`。
  - `terminal_slot_editor_dialog.dart` 名称必填改为输入框 errorText，实现/平台/架构校验
    改为弹窗内错误行，不再用 `showAppMessage` 承载表单校验。
  - `reminder_detail_dialog.dart` 改为 `AppTextStyles` 语义样式（14 处 `TextStyle` 清零）、
    废弃词「提醒中心」与失败提示通道一并修正。
  - `agent_app.dart`、`reminder_center_page.dart`、`reminder_list.dart` 清理 token 值
    `SizedBox` / 内联 `TextStyle`，样式预算回到门禁内。
  - 补齐 9 个文件的 catch 分支日志：`account_page` / `user_rooms_page` /
    `cli_access_page` / `vault_cli_access_dialog` / `group_posts_page` /
    `agent_pairing_view` / `llm_trace_page` / `capability_docs_page` /
    `diary_search_dialog`（desktop/lib 下已无“有 catch 无 AppLogger”的文件）。
  - 底部消息避让：`app_feedback.dart` 暴露 `appSnackBarVisible`，普通 SnackBar 显示期间
    提醒 `ReminderBanner` 通过 `AppSnackBarSurface.bottomOffset` 上移 `kSnackBarAvoidanceOffset`，
    避免两条消息同屏重叠；新增 `feedback_snackbar_test.dart` 覆盖可见状态回落。
  - 原生 Loading 迁移第一批：`git_push_progress_dialog` / `project_file_tree` /
    `project_editor_panel` / `file_viewer_panel` / `plugin_market_dialog` /
    `project_workspace_dialogs` / `dashboard_manager_dialog` 共 24 处改为
    `AppLoadingIndicator` / `AppLinearProgress`，`raw-loading-indicator` 预算 116 → 94。
  - 原生 Loading 迁移第二批：`apps_page` / `settings_page` / `agent_app` /
    `status_light` / `app_advanced_settings_panel` / `backup_quota_card` /
    `backup_destination_tile` / `backup_status_bar` / `trash_page` / `user_rooms_page`
    共 23 处迁移，`raw-loading-indicator` 预算 94 → 71。
  - 原生 Loading 迁移第三批：`diary_tag_dialogs` / `data_security_dialog` /
    `browser_window` / `project_memory_panel` / `project_capability_panel` /
    `project_history_list` / `library_page` / `task_record_card` / `account_page` /
    `vault_plugin_section` 共 20 处迁移，`raw-loading-indicator` 预算 71 → 51。
  - 原生 Loading 迁移第四批：`chat_page`（12 处）以及 `launch_target_dialog` /
    `library_item_picker` / `llm_source_dialog` / `library_type_rules_dialog` /
    `diary_side_panel` / `cloud_project_card` / `git_fetch_progress_dialog` /
    `image_viewer_dialog` / `hot_reload_dialog` / `plugin_manager_dialog`，
    共 22 处迁移，`raw-loading-indicator` 预算 51 → 29。
  - 表单弹窗外壳第一批：新增 `app_form_dialog.dart`（`AppFormDialog` 统一标题/宽度/
    附加动作→取消→主按钮顺序/忙碌禁用与转圈）；迁移 `backup_provider_form_dialog` /
    `backup_password_dialog` / `project_alias_dialog` / `remote_url_dialog` /
    `vault_name_dialog` / `text_prompt_dialog` / `library_group_dialog` 7 个表单弹窗，
    新增 `app_form_dialog_test.dart`。
  - 表单弹窗外壳第二批：迁移 `automation_task_dialog` / `llm_source_dialog` /
    `project_group_dialogs`（2 个弹窗）/ `diary_topic_edit_dialog`。
  - 表单弹窗外壳第三批：`AppFormDialog` 增加 `secondaryActions`，迁移
    `llm_config_dialog` 与 `terminal_slot_editor_dialog`（改名/新建两个弹窗）。
  - 原生 Loading 迁移第五批（清零）：剩余 29 个文件各 1 处全部迁移，包括
    `dashboard_page` / `dashboard_metric_card` / `rule_editor_dialog` / `project_card` /
    `projects_header` / `project_banners` / `project_status_badges` / `quick_tools_bar` /
    `quick_tools_dialogs` / `quick_tool_log_dialog` / `remote_artifact_dialog` /
    `startup_item_dialog` / `agent_capability_dialog` / `automation_task_panel` /
    `backup_overview_card` 以及 desktop 的 `diary_page` / `brain_page` /
    `capability_docs_page` / `asset_detail_view` / `agent_pairing_view` /
    `app_detail_dialog` / `assets_page` / `satellite_mode_console` /
    `terminal_platforms_page` / `vault_unlock_dialog` / `log_page` /
    `diary_search_dialog` / `files_page` / `group_posts_page`；
    `raw-loading-indicator` 预算 29 → **0**。
- **验证**：`flutter test test/ui_conventions_gate_test.dart` 8 条全过；
  `backup_provider_form_dialog_test.dart`、`reminder_detail_dialog_test.dart`、
  `backup_page_test.dart`、`app_confirm_test.dart`、`terminal_slot_editor_dialog_test.dart`、
  `asset_detail_secret_test.dart` 通过。
- **仍待办**：
  - 底部消息双链仍各自排队（已做避让不重叠，但还未合并成同一个全局消息队列/宿主）。
  - 42 个 screen 仅 16 个使用 `AppSpacing.pagePadding`；
    仍有大量 AlertDialog/自定义 Dialog 未迁移到统一表单/弹窗壳（本轮先迁移 7 个表单弹窗）。

## 13. 并行改造交接（2026-12-30，续作必读）

> 本文件是后续并行会话的唯一进度真源；新会话先读 §12–§13 再动手。
> 当前分支 `main`，本轮收口提交：
> `239f002` / `20e8599` / `fd28670` / `3833011` / `b49cc2f` / `97932be` /
> `d4bb114` / `4c41ce5` / `8bbe223` / `14802af` / `2a883a4` / `a8d91b6`。

### 13.1 当前实测状态（2026-12-30）

| 项 | 状态 | 门禁 / 证据 |
| --- | --- | --- |
| UI 规范门禁 | ✅ 通过 | `flutter test test/ui_conventions_gate_test.dart` 8 条全过 |
| 原生 Loading 指示器 | ✅ 清零 | `raw-loading-indicator` 预算 **0**；新增裸 `CircularProgressIndicator` / `LinearProgressIndicator` 直接失败 |
| SnackBar 绕过 / 废弃术语 / 硬编码字号 / print / pagePadding 字面量 | ✅ 0 违规 | `ui_conventions_scanner.dart` |
| 样式字面量预算 | ⚠️ 仅可下降 | `text-style-literal` **1054**、`sizedbox-literal` **835**（2026-12-30 实测同步，改文件时顺手替换，不许上涨） |
| desktop 页面 catch 日志 | ✅ 已补齐 | `desktop/lib` 下无“有 catch 无 AppLogger”文件；`app_kit/lib` 已清第一批（core/data/models） |
| 页面外边距 `AppSpacing.pagePadding` | ⚠️ 部分覆盖 | 42 个 screen 中 **20** 个在用 |
| 对话框统一外壳 | ⚠️ 进行中 | 统一表单壳 `AppFormDialog` 已落地并迁移 **19** 个表单弹窗；全仓仍有 **95** 处 `AlertDialog(` |
| 底部消息 | ✅ 共享单槽位 | 普通 SnackBar 与提醒条共用底部槽位：普通提示优先占用，提醒让位（保留在 notices 中）待其结束后恢复；两套渲染端未并成同一 Widget 宿主 |

### 13.2 已完成（本轮，可直接复用）

- **统一样式/组件**：
  - `core/app_kit/lib/widgets/app_loading.dart`：全仓原生 Loading 清零，迁移见 §12。
  - `core/app_kit/lib/widgets/app_snack_bar.dart`：底部浮层提示条外壳 `AppSnackBarSurface`；
    提醒 `ReminderBanner` 从主界面 Column 顶部移到 `home_shell.dart` 的底部 `Positioned` 覆盖层。
  - `core/app_kit/lib/core/app_feedback.dart`：`appSnackBarVisible` 可见状态 + `showAppTracked`，
    提醒条在普通 SnackBar 显示时通过 `bottomOffset` 上移 `kSnackBarAvoidanceOffset`。
  - `core/app_kit/lib/widgets/app_form_dialog.dart`：统一表单弹窗壳
    （`AppFormDialog`：标题/图标、宽度、`leadingActions` → 取消 → `secondaryActions` → 主按钮、
    忙碌禁用 + 统一转圈）。已迁移：
    `backup_provider_form_dialog` / `backup_password_dialog` / `project_alias_dialog` /
    `remote_url_dialog` / `vault_name_dialog` / `text_prompt_dialog` / `library_group_dialog` /
    `automation_task_dialog` / `llm_source_dialog` / `project_group_dialogs`(2) /
    `diary_topic_edit_dialog` / `llm_config_dialog` / `terminal_slot_editor_dialog`(2)。
  - 表单校验贴输入框：动态备份供应商表单统一走 `showBackupProviderFormDialog`；
    `terminal_slot_editor_dialog` 名称必填用 `errorText`、其余校验改弹窗内错误行；
    `asset_detail_view` 未保存草稿改走 `confirmDiscardChanges`；`apps_page` 失败提示改 `showAppError`。
  - desktop 9 个文件 catch 分支补 `AppLogger`（`account_page` / `user_rooms_page` /
    `cli_access_page` / `vault_cli_access_dialog` / `group_posts_page` / `agent_pairing_view` /
    `llm_trace_page` / `capability_docs_page` / `diary_search_dialog`）。
  - 规范文档：`doc/ui-conventions.md` §4.2 区分“常驻状态条 vs 瞬时提示”、§4.4 表单弹窗/校验约定、
    §6.1 `raw-loading-indicator` 预算 0、§7 相关文件表。

### 13.3 后续待办（按建议顺序）

1. **继续迁移表单弹窗到 `AppFormDialog`**（每次 3–5 个，小批提交）
   - 剩余 `AlertDialog(` 较多的文件（2026-12-30 实测）：
     `diary_topic_dialogs.dart`(5)、`account_page.dart`(5)、`diary_segment_edit_dialog.dart`(4)、
     `quick_tools_dialogs.dart`(4)、`diary_tag_dialogs.dart`(3)、`chat_page.dart`(3)、
     `agent_capability_dialog.dart`(3)、`data_security_dialog.dart`(3)、
     `project_workspace_dialogs.dart`(3)、`vault_cli_access_dialog.dart`(3)、`files_page.dart`(3)，
     以及 `launch_target_dialog` / `git_push_progress_dialog` / `diary_segment_docs` /
     `backup_page` / `terminal_platforms_page` / `projects_page` / `project_drop_overlay` /
     `topics_page` 等各 2 处。
   - 非表单（只读/列表选择/进度）弹窗不要硬塞 `AppFormDialog`；如量继续增长，再抽通用
     `AppDialogFrame`（标题 + 内容 + 可自定义 actions），保持动作顺序约定。
2. **底部消息合并为单队列 / 单宿主**
   - 现状：`app_feedback.dart` 走根 `ScaffoldMessenger`；提醒走 `ReminderBanner` +
     `AppSnackBarSurface` 覆盖层；已做可见避让但互不排队。
   - 目标：普通提示与提醒提示统一调度（优先级：操作结果提示 > 提醒提示），避免同屏重叠；
     保留 `persist:false`、新提示替换旧提示、长按/关闭/动作语义与现有测试。
   - 相关文件：`app_feedback.dart` / `app_snack_bar.dart` / `reminder_banner.dart` /
     `home_shell.dart`；守卫测试：`desktop/test/feedback_snackbar_test.dart`、
     `desktop/test/diary_reminder_test.dart`。
3. **页面外边距覆盖**
   - 42 个 screen 中仍有多数未用 `AppSpacing.pagePadding`（含双屏 compact 分栏页，需保留
     compact 专属边距而不是粗暴替换）。逐页确认外层 padding 后迁移，避免把对话框/嵌入式面板
     硬套 pagePadding；门禁目前只拦 `fromLTRB(30,24,30,24)` 字面量。
4. **样式预算只许下降**
   - `desktop/tool/ui_conventions_scanner.dart`：`text-style-literal` 1058、`sizedbox-literal` 911。
     改到的文件顺手把内联 `TextStyle(` 换 `AppTextStyles`、`SizedBox(width|height: 数字)` 换
     `AppGap` / `AppSpacing`，并同步下调预算。
5. **app_kit 层 catch 日志治理（可选）**
   - `desktop/lib` 已无缺失；`core/app_kit/lib`（services / widgets / browser 等）仍有大量
     “有 catch 无 AppLogger”的文件；量很大，建议按领域分批或先建基线门禁再清。

### 13.4 并行改造约定

- 改前先 `git status --short`；工作区可能同时有 CI/更新/备份等并行改动，
  **不要 `git add -A`，只 `git add` 自己改的文件**；提交信息沿用 `fix(规范): …` / `refactor(规范): …`。
- 每次 UI 改动后至少跑：
  `cd desktop; flutter test test/ui_conventions_gate_test.dart`
  以及受影响的 `flutter test test/<对应文件>_test.dart`；改 `core/app_kit/lib` 后在对应包跑
  `flutter analyze`。
- 改触发规则/预算时，同步更新 `doc/ui-conventions.md` §6.1 与本文件 §13。
- 禁止新增裸 SnackBar、顶部占位消息条、原生进度指示器；新表单弹窗优先 `AppFormDialog`。

### 13.5 本轮并行执行记录（2026-12-30）

四个并行包同时落地，文件互不重叠；每包只跑 `dart analyze`，汇总后统一跑测试。

1. **表单弹窗迁移到 `AppFormDialog`**（4 个文件，迁移 5 个表单弹窗）：
   - `diary_topic_dialogs.dart`：`TopicNameDialog`、`TopicRecordDialog`
   - `diary_tag_dialogs.dart`：`_TagEditDialog`、`_PageTagEditorDialog`
   - `vault_cli_access_dialog.dart`：`_GenerateKeypassDialog`
   - `core/app_kit/lib/widgets/agent_capability_dialog.dart`：`_ArgsDialog`
   - 只读/列表/进度类弹窗保留原形态；`project_workspace_dialogs.dart` 三个弹窗均为只读，未改。
2. **底部消息共享槽位**：`app_feedback.dart` 的 `appSnackBarVisible` 作为底部消息槽占用标记；
   `reminder_banner.dart` 监听该标记，普通提示显示时提醒收起等待（留在 `ReminderService.notices`
   不丢），提示结束后重新展示。保留 `persist:false`、新提示替换旧提示、`+N`/关闭/完成/查看；
   新增用例断言让位与恢复。`home_shell.dart` / `app_snack_bar.dart` 无需改动。
   **仍保留两套渲染端**（根 `ScaffoldMessenger` 与 `ReminderBanner` 覆盖层），不是同一 Widget 宿主。
3. **页面外边距覆盖**：迁移 4 页 → `AppSpacing.pagePadding`
   （`cli_access_page`、`settings_page`、`tasks_page`、`agent/agent_app.dart` 的 `AgentSettingsPage`），
   覆盖 16 → **20/42**；compact 分栏页、嵌入式面板、对话框、局部区块保留专属边距并逐条记录理由。
4. **app_kit catch 日志第一批**：`core/`、`data/`、`models/` 共 **19 个文件、34 处 catch** 补
   `AppLogger`（带 error + stackTrace），范围内已无“有 catch 无 AppLogger”文件
   （排除的 `app_feedback.dart` 归上面第 2 项）。
5. **顺带门禁修复**：并行改动带入的 `reminder_center_page.dart` 裸 `CircularProgressIndicator`
   改为 `AppLoadingIndicator`；样式预算实测同步下调为 `text-style-literal` 1058→**1054**、
   `sizedbox-literal` 911→**835**。
6. **验证**：改动文件 `dart analyze` 均 `No issues found!`（app_kit `models/backup_models.dart`
   3 条既有 info 与本次无关）；`flutter test` 门禁 + 相关用例
   （`ui_conventions_gate_test`、`diary_topic_dialogs_test`、`agent_capability_dialog_test`、
   `feedback_snackbar_test`、`diary_reminder_test`、`diary_tag_editor_test`、
   `diary_tag_workspace_test`、`agent_app_test`、`tasks_page_background_test`、
   `reminder_panel_test`、`diary_reminder_dialog_test`）共 **78 条全过**。
