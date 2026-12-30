# UI / 文案 / 交互规范

> 状态：现行 ｜ 最后更新：2026-12-27 ｜ 适用范围：LGroup 客户端（`lib/`）
> 配套：[ui-consistency-todo.md](./ui-consistency-todo.md)（审查结论与逐条销账）

这份规范约束「界面长什么样、文字怎么写、操作怎么反馈」。改 UI 前先读 §1–§4；
代码与本文冲突时以本文为准并顺手改代码；认为本文不合适就先改本文。

---

## 1. 设计 token

### 1.1 token 清单

| token | 位置 | 取值 |
| --- | --- | --- |
| `AppSpacing` | `lib/core/design_tokens.dart:7` | `xxs 2`／`xs 4`／`sm 8`／`md 12`／`lg 16`／`xl 20`／`xxl 24`／`page 30`；页面外边距用 `AppSpacing.pagePadding`（左右 30、上下 24） |
| `AppRadii` | `lib/core/design_tokens.dart:29` | `xs 4`／`sm 6`／`md 8`／`lg 10` |
| `AppTextSizes` | `lib/core/design_tokens.dart:49` | `caption 10`／`small 11.5`／`body 12.5`／`bodyLarge 13.5`／`title 14.5`／`titleLarge 16`／`heading 18`／`headline 22`／`display 24`／`displayLarge 30`／`displayXl 36` |
| `AppFonts.family` | `lib/core/design_tokens.dart:39` | `Microsoft YaHei UI` |
| `AppColors` | `lib/core/app_colors.dart` | 基础色取 `ColorScheme`；语义色（成功／警告／危险／Git 同步状态／标签色板）集中在这里 |
| `AppTextStyles` | `lib/core/app_text_styles.dart` | 语义文本样式：`pageTitle`／`sectionTitle`／`cardTitle`／`body`／`bodyStrong`／`bodyMuted`／`small`／`caption`／`label`／`code`／`numeric`，字号＋字重＋行高＋颜色一次给全；颜色取 `onSurface`／`onSurfaceVariant`，不再叠 `withValues(alpha:)` |
| `AppGap` | `lib/core/design_tokens.dart:44` | 间隙组件（`.xxs`–`.xxl`），替代 `SizedBox(width\|height: 数字)` |
| `AppMotion` | `lib/core/design_tokens.dart` | 动效与 Loading 时序：`loadingDelay` 150ms／`minVisible` 400ms／`skeletonPulse` 900ms／`fast` 120ms／`normal` 200ms／`slow` 300ms 及标准曲线 |
| `buildAppTheme` | `lib/core/theme.dart:6` | 主题唯一入口，`TextTheme` 13 个档位全部映射到 `AppTextSizes` |

### 1.2 硬性规则

1. 页面外层 `Padding` 一律用 `AppSpacing.pagePadding`，不手写 `fromLTRB(30, 24, 30, 24)`。
2. 所有 `fontSize` 引用 `AppTextSizes`；先看现有档位能不能复用，再考虑新增。
3. 圆角用 `AppRadii`，不写数字。
4. 颜色从 `ColorScheme` / `AppColors` 取；`Color(0x…)` 只允许出现在 `app_colors.dart` 这类常量文件里。
5. 不在页面里自建第二套 spacing／字号／颜色常量。
6. 文字样式用 `AppTextStyles`，不要手写 `TextStyle(...)`；需要微调用 `copyWith`，
   不要再补一遍字号／颜色。
7. 间隙用 `AppGap`（或 `AppSpacing`），不要写 `SizedBox(width|height: 数字)`。
8. 背景层级用 `surfaceContainerLow`／`surfaceContainerHighest` 这类语义色，
   不要用 `withValues(alpha:)` 反复叠透明度——深色主题下对比度不可控。

### 1.3 现状（2026-12-03 实测）与例外

| 项 | 现状 | 计划 |
| --- | --- | --- |
| 硬编码 `fontSize` | **已清零**（`17b710a`，2026-12-03）。`lib/` 内 `fontSize: <数字>` 命中 0 处 | ✅ 完成，门禁基线同步清空 |
| 硬编码 `EdgeInsets` 字面量 | `lib/screens/` 48 处、`lib/widgets/` 96 处（2026-12-03 复测） | **新代码不许加**；存量分批收敛（todo P1-5） |
| `AppSpacing.pagePadding` 覆盖率 | 32 个 screen 里 15 个在用 | 补齐（todo P1-5） |
| token 文件自身硬编码 | **已清零**（2026-12-03，P2-4）。`theme.dart:110` → `AppSpacing.xl`、`:95` `vertical`→`md`、`horizontal:14`→`lg 16`（+2px） | ✅ 完成 |
| 内联 `TextStyle(` | **996 处**（2026-12-22 实测，不含 `app_text_styles.dart`／`theme.dart`） | 只许下降：门禁按全仓预算锁死 |
| `SizedBox(width\|height: 数字)` | **877 处**（2026-12-22 实测） | 只许下降：同上 |

> **字号清零的取值说明**：原字面量 11/12/13/14 映射到 `small`/`body`/`bodyLarge`/`title`
> 后分别是 11.5/12.5/13.5/14.5，各 **+0.5px**（`headline=22` 不变）。
> 以 token 档位为准，不要为了像素一致再加回字面量。

### 1.4 分栏响应式布局（强制）

双屏 / 窄栏下每个分栏的可用宽度不同，**布局档位按分栏自身宽度算，不看整窗宽度**。
唯一抽象在 `core/app_kit/lib/widgets/pane_viewport.dart`（`PaneViewport` / `PaneMetrics` / `PaneRole`）：

| 分栏档位 | 宽度 | 典型场景 |
| --- | --- | --- |
| `compact` | `< 480` | 副屏右栏（固定 360–460）、窄窗口 |
| `medium` | `480–759` | 主屏常规 |
| `expanded` | `>= 760` | 最大化 / 宽屏 |

- **副屏为固定基准窄栏**：右栏默认 420px，可在 360–460px 之间拖动，窗口变宽/变窄时宽度不变；因此右栏始终落在 `compact` 档（`viewportClass == xs`），插件只需针对一个确定的副屏形态做适配。宽内容请用页头的「移到左屏」切回主屏。
- **默认落右屏 = 必须支持 compact**：`NavSection.placement == PanePlacement.right` 的分区必须在 `NavSection` 声明 `supportsCompactPane: true`（构造断言 + `test/nav_sections_test.dart` 守护）。compact 是正式形态，不是降级分支：核心操作必须可见、可点，无横向溢出；窄栏下把选择器收成摘要行/弹层、列表换行、减少页边距（参考实现：`screens/topics_page.dart` 分身任务执行目标条窄栏折叠、`screens/chat_page.dart` 分身任务窄栏指挥台）。
- 分栏角色由 `PaneViewport.paneRole` 下发：`main`（双屏左栏）/ `side`（双屏右栏）/ `single`（单屏、独立弹窗、测试），插件页与卡片都写入 `env.pane`。**默认按档位适配，`env.pane` 只用于确实需要主/副屏不同形态的场景**（如副屏只读摘要）；`paneRole` 不决定布局分支。
- **左右切换统一口径**：左右落屏状态统一收在 `core/app_kit/lib/core/pane_placement.dart` 的 `PanePlacementController`（双屏开关 / 右栏单槽 / 已移到左屏集合），侧栏切换、拖拽固定、页头菜单、快捷入口都只改这一份状态。右栏为单槽（后开覆盖），所有右栏固定分区页头都通过 `PaneShellScope` 提供「移到左屏 / 取消固定 / 退出双屏」；移到左屏时左右内容交换，左栏原分区若未声明 `supportsCompactPane` 则不塞进右屏窄栏（右栏回到空态）。侧栏拖拽固定、右栏空态「固定当前分区」、快捷入口「双屏」开关共用同一份状态。
- **未适配分区的兜底**：未声明 `supportsCompactPane` 的分区仍可被拖入/固定到右栏，但宿主不直接渲染页面，而是显示「暂未适配右屏窄栏」提示与「移到左屏」入口（`dual-pane-compact-unsupported`），避免宽屏页面在 360–460 窄栏里不可用；页面补上 compact 形态后声明 `supportsCompactPane: true` 即可直接渲染。
- 断点与迟滞（30px）只在 `pane_viewport.dart` 维护，页面不得自写断点常量。
- 页面读档位用 `PaneViewport.metricsOf(context)`（在分栏内取局部分栏宽度，独立入口/测试降级按窗口尺寸）；**禁止用 `MediaQuery.sizeOf(...).width` / `MediaQuery.of(...).size.width` 切布局**（门禁规则 `pane-layout-mediaquery`，存量按文件只许下降）。
- 页面集中声明一个 `XxxLayoutSpec`（或等价映射），按档位决定区域组合：`compact` 下二级列表改为弹层/抽屉、工具栏折叠、减少页边距；业务状态（控制器、滚动位置、草稿）不随档位重建。
- 新增 / 改动页面必须能通过宽度矩阵测试：`kPaneTestWidths = [320, 380, 460, 560, 720, 960]`，各宽度下无 overflow；默认落右屏或要在副屏使用的页面还必须通过副屏窄栏矩阵 `kPaneSideTestWidths = [360, 420, 460]`（`PaneRole.side`，`expectSidePaneMatrix`）；桌面端可复用 `test/support/pane_layout_matrix.dart`。参考实现：`screens/chat_page.dart`（窄栏会话弹层）、`modules/dashboard/presentation/dashboard_page.dart`（窄栏单列 + 头部图标化）、`screens/diary_page.dart`（窄栏日历/引用面板改底部弹层）、`screens/brain_page.dart`（窄栏收紧边距、槽位单列）、`screens/library_page.dart`（窄栏隐藏左侧文件夹树改弹层、工具栏收进更多菜单）。
- 插件侧口径（唯一推荐入口）：
  - **插件主页面**按 `env.viewportClass`（`xs/sm/md/lg`）适配，`env` 另含 `pane`、`width/height`、`textScale`、`minWidth/minHeight`；见 `doc/plugin-page-shell-spec.md`。
  - **仪表盘卡片**按槽位档位 `env.sizeClass`（`xs/sm/md/lg`）适配，`env.compact` 只表示槽位类型（顶部紧凑槽 / 页面大卡），另含 `env.pane`、`env.textScale`、`width/height`、`minWidth/minHeight`；见 `doc/dashboard-card-size-contract.md`。
  - `env.layoutClass` / 插件页的 `env.compact` 仅为兼容旧插件保留输出，**新代码不得再作为适配主依据**，也不再出现在模板与示例里。

---

## 2. 术语表

**规则：同一个概念，界面上只能有一个叫法。内部代码／日志／文档可以保留内部名**（沿用
`doc/vault-folders-plan.md:146` 的先例：界面中文叫法，代码内部名不改）。

| 概念 | 界面叫法 | 内部名与说明 |
| --- | --- | --- |
| 日记片段 | **碎片** | 代码／日志／文档叫 `Segment`（`DiarySegmentBlock` 等）；`doc/diary-segment-model.md:40` 补一句说明 |
| 片段状态 | 未完成／进行中／已完成／无状态 | `DiarySegmentStatus`，取值 `todo/doing/done` |
| 凭据总容器 | **保险箱** | 内部 `vault`；内容的上位概念叫「依据」`basis` |
| 保险箱里的两类内容 | **文件夹凭据**／**密码凭据** | `VaultBasisKind`，界面名以 `lib/models/vault_basis.dart:77` 为唯一来源 |
| 加密存储文件 | **密码库** | 指 SQLCipher 加密文件本身，与「保险箱」不是一回事，文案里不要混用 |
| 已删文件的暂存 | **回收站** | 每个备份位置各有一个，保留最近 30 个文件 |
| 备份 | **备份** | 镜像同步；备份位置叫「备份位置」`destination` |
| 资料库的类型轴 | **混合**／**相册**／**视频库**／**文档库**／**其他附件** | 顶部页签：四个互斥分类桶由全局后缀规则决定；「混合」不是第五个桶，而是不按类型筛、跨四桶一起看的中性状态。「云盘」「日记云盘」退役，不再作为分类名或页面名 |
| 随程序内置的能力 | **插件** | 不是第三方扩展：与「应用」（外部应用）对应；每个终端都可能拥有，可含界面 / 动作 / 大盘贡献三种面。目录见 `services/plugins/plugin_descriptor.dart` |
| 外部应用 | **应用** | 由「应用」分区管理的外部程序；与插件是两个概念。应用页是唯一入口（桌面式图标网格 + 详情弹窗），「应用中心」页面已合并进应用页，界面不再出现「应用中心」 |
| 资料库左栏的三个视图 | **全部**／**日记引用**／**默认文件夹** | 左栏分隔线上方的三个派生视图，都不落库、只切范围。**全部**是当前类型下跨文件夹的范围视图；**日记引用**实时扫描 `library://item/<id>`，带「只读」角标，与类型轴做叉积（选相册时只看被引用的图片），成员增删在日记正文里做，旧叫「日记附件」；**默认文件夹**是 `folder_id` 为空（或指向已删除文件夹）的虚拟根，不能改名删除 |
| 资料库里的实体文件夹 | **文件夹** | 左栏分隔线下方，跨四个分类共享、单归属的**手动分组**，成员关系存在库里；根级顶格，内部 `LibraryGroup`，不叫「分组」 |
| 片段退回正文 | **还原**（还原为正文） | 只有一个含义：片段降级回正文 |
| 把数据取回来 | **恢复**（从备份恢复／从回收站恢复） | 与「还原」区分开，别混用 |
| 重置配置 | **恢复默认** | 不是「恢复」数据 |
| 文件版本回退 | **恢复上一版** | |
| 云端备份 vs 聊天 | **云端备份**／**智能对话**／**分身对话** | 分组名叫「网络」（原「云端」，2026-12-21 更名）；聊天拆成两个一级入口：**智能对话**（大厅 + 任务群，`NavSectionId.cloud`）与**分身对话**（本机 / 分身 → 智能应用 → 会话，`NavSectionId.satelliteDialog`，2026-12-23 拆分）；聊天内部叫 `room`，界面不出现「房间」 |
| 分身对话 | 界面叫 **分身对话**（原「终端聊天室」） | **同一个人名下多台终端之间的通讯通道 + 与实例的远程应用对话**（单人自用、跨设备），不是多人社交群聊；入口内部 id 为 `NavSectionId.satelliteDialog`，代码标识符沿用 `chat` / `Chat*`，不改名；大厅与任务群已归「智能对话」，不在本模块 |
| 分身对话里的概念 | **本机**／**在线分身**／**离线分身**／**智能应用**／**会话** | **本机** = 主终端自己的实例（`kind=primary` 且身份等于 `selfSlot.id` / `self.id`），单独一组、带「本机」徽标，可与自己的智能应用对话——它本身就是 executor，不要把它叫成分身；其它 primary 实例（移动主终端）不进本模块。**在线分身**置顶展开、**离线分身**折叠置灰（历史会话只读）；**智能应用**（`kind=smart`）按该实例上报的安装清单分已装（彩色可点）/ 未装（灰色不可点）；**会话** 是 `ChatTopic`（`dialogMode=remote_agent`），按稳定 `instanceId` → `appId` → `topic.id` 三级聚合，不读 `participants[0]`；**分身控制器**（`worker_proxies`，主终端侧 LLM 编排配置，不是通讯通道）不在界面出现；不叫代理任务 / 复杂任务 |
| 终端／终端平台 | 角色叫 **主终端**／**分身**，入口叫 **终端**；名词分 **主终端平台／主终端实例／分身平台／分身实例**（定义见 `doc/terminal-management.md` §0） | **平台是静态产物目录，实例是账号下的终端席位**：一个实例 = 一个「终端名额」= 一个具体设备/执行节点；跑着 LGroup 的一个实例按平台分两种角色——主终端持有全部数据，分身只接云端任务；角色由构建产物决定（`AppArtifact.primary` / `.satellite`，文档里也叫「主力端／分身端」）；桌面主终端还可在移动主终端在线时进入「分身模式」——这是运行期的受控状态（保留主终端名额，对外按分身接收派发），不改变产物角色，移动离线后自动恢复。名额、配对码、凭据、解绑/删除与派发都只在「终端」页做，聊天室只管会话。主终端按平台定类别：**桌面终端、移动终端各 1 个席位**（服务端按平台判类，鸿蒙／Android／iOS 是移动主终端，其余是桌面主终端），同一时刻仅 1 个激活（服务端 `control_lease` 仍称 holder）、其余在线待机；分身每账号最多 4 个。状态词固定为 **在线／待配对／未接入／已绑定 · 从未上线／离线／已停用**，不要另造「就绪」「掉线」等说法。单一数据源 `lib/core/terminal_platforms.dart`：主终端平台当前 Windows / 鸿蒙（鸿蒙是只做云端模块的第二台主终端，产物在 `harmony_primary/`），分身平台当前 macOS / Linux / Windows 均已支持（Windows 只出无头 worker）；终端页顶部是账号资源卡（当前账号、主终端实例 x/2、分身实例 y/4、在线与激活摘要），主终端按槽位展示——**桌面主终端**与**移动主终端**各 1 个槽位固定占一行（桌面 2/3、移动 1/3），未登录只显示空槽位、不展示在线状态，登录后显示实例与真实平台；**分身**去掉平台分组，直接按席位网格展示、一行 4 个，名额未满时用空席位占位卡（「添加分身」即新建名额），主终端实例在线时标「激活 / 待机」；名额状态见 `doc/terminal-management.md` |
| 终端聊天室里的机器人 | **助手** | 内部沿用 `bot` / `ChatBotDef`；一台设备一个，界面叫「本机助手」／「设备助手」，类别标题仍是「机器人」 |
| 工程 | **工程** | 一条工程记录；Git 意义上的工作区叫「工作区」。内部代码标识沿用 `project` / `Project*`，存储键（`recent_projects.json`）、清单路径（`.dobuilder/capabilities.json`）与 `NavSectionId.projects` 不改 |
| 信息面板集合 | 主界面顶部叫 **实时信息面板**，集中页叫 **千里眼**（2026-12-26 由「数据大盘」更名） | 内部统一 `Dashboard*`、内部 id 与能力名仍用 `dashboard`；页面固定展示全部面板（首屏前 `maxDashboardWidgets` = 12 块），顶部 `maxWidgets` = 4 块由账号级面板配置（`dashboard_panels.json`）独立选择。千里眼归「扩展能力」组（面板配置随账号同步，具体观测指标仍由各端本机插件采集）；页面只展示数据，不出现提醒入口；插件用 `ui.json` 提供的卡片组件叫 **widget**，千里眼是宿主，顶部 4 槽是桌面 widget 行 |
| 提醒功能 | 集中页叫 **提醒**（原「提醒中心」，2026-12-21 更名） | 入口常驻顶部栏右侧「内置功能」组（与任务中心同组，2026-12-26 起不再占侧栏分区）：带待确认数量与告警色；左侧 **来源栏** 按「我／内置模块／本机工具／外部应用」分组，主列表按状态与时间组织，条件规则作为「条件触发」条目出现（通知是外部应用投递、待确认，没有到点概念）；顶部横幅与托盘菜单点击后都跳这里。提醒方式叫 **轻提示／确认弹窗／托盘提醒／提示音／静默入列表**，不叫「推送」「通知方式」。到点只算 **待确认**（已提醒未完成），用户点 **完成**／**稍后**／**顺延** 后才进历史；侧栏角标统计的是「待确认」条数，不是「已弹过」。主动打扰只允许两个来源：**提醒**与**聊天消息到达**，都受各自的开关约束，后台兜底见 `doc/architecture.md#提醒到达链路唯一允许主动打扰的功能`。内核与 CLI 仍沿用内部名「提醒中心」（`reminder_core`），界面名不改内部名 |
| 聊天消息提醒 | **消息提醒**／**提示音**／**托盘闪烁** | 只提醒别人发来的消息（自己发送的回显、系统消息不提醒）；提示音默认播内置音，可换成自定义文件；**托盘闪烁**只在窗口不在前台时做，窗口回到前台立即停止。设置存 `chat_notify_preferences.json`，与提醒的投递偏好分开；入口在智能对话页头「更多 → 消息提醒」 |
| 话题／进展 | **主题**／**进展** | 内部 `topic` / `progress`。主题是数据库记录（名称、说明、变量、归档），不再叫「话题」——「话题」是 Phase 5 之前的历史概念 |
| 聊天侧的群 | **群组**／**任务群**／**大厅**／**会话**（分**分身agent**／**分身控制器**两种对话模式） | 分身对话里的会话单位。默认群叫 **大厅**（纯文本／文件，所有终端可见、不可删除，服务端不解析指令）；**任务群**指定参与终端、`@` 才派发；**会话**即 `ChatTopic`（`dialogMode` 非空）：`remote_agent` 形态是「一台执行分身 + 一个远程应用动作 + 一个已登记工程 + 一组按应用定制的运行参数」的持续对话，消息直达应用、按任务续接应用会话，主终端 LLM 不参与；`controller` 形态由主终端经分身控制器解释、确认后派发结构化任务。文档里的「协作主题」是它的技术名，与日记主题是两个数据域；群组本身不占一级导航，群列表另有「用户聊天室」管理页 |
| 群列表管理页 | **用户聊天室** | 网络组独立入口：列出大厅、任务群与会话，点选后回到分身对话；不新建房间、不切换连接 |
| 主终端大模型配置 | **智能代理** | 网络组独立入口，分上下两块：上部**槽位**（内置 agent：聊天理解 / 命令审核，各带请求记录入口），下部**代理源**（可复用的接入配置：名称 / 供应商 / API 地址 / 模型 / Key）。把源卡拖到槽位卡即完成绑定，槽位上的 ✕ 解除绑定，源卡右上角删除（先确认并列出受影响槽位）。槽位未绑定时回退到旧的 per-agent 配置；Key 由保险箱加密 |
| 双屏 | **双屏**／**固定**／**取消固定** | 顶部快捷入口内置开关，开启后主内容区左右分栏：**左栏**继续跟随侧栏切换分区，**右栏**是固定屏。把侧栏分区拖到右栏（或点右栏空态的「固定当前分区」）即固定；固定后侧栏对应入口置灰、带 📌、不可点，快捷键或程序内跳转落到该分区时给提示。右栏头部「取消固定」只清空右栏、保持双屏，「退出双屏」整体关闭。双屏状态与固定分区不持久化，重启回到单屏；同一分区在左右只挂载一份 |
| 侧栏分组 | **个人数据**／**扩展能力**／**网络** | 一级导航的三个分组，按 `NavSectionGroup` 单一数据源渲染；「个人数据」组置顶（内部名 `NavSectionGroup.data` 不改），整组受保险箱门禁保护。**未解锁时该组在侧栏折叠成可点击的「🔒 个人数据 已锁定」组头，入口不渲染；点组头弹主密码，首次使用引导设置主密码，解锁后整组展开并落到日记。冷启动主区停在该组的解锁落地页（说明本地存储与加密、百度网盘直连用户账号），不显示日记内容。其余分组与分身端仍平铺、不折叠**；「个人数据」组含「日记」「保险箱」「音乐」「资料库」「备份」（原「文件阅读」更名「文件浏览」并移出侧栏，改由顶部快捷入口的固定入口进入，仍随整组统一解锁，不再单独屏蔽数据目录）；「扩展能力」组（定位：随账号走的内容）含「工程」「插件」「应用」「分身」「千里眼」；「网络」组在最后（原「云端」，2026-12-21 更名；内部名 `NavSectionGroup.terminal` 不改），含「分身对话」「用户聊天室」「组团信息」「智能代理」；网络组在分身端只显示「分身对话」；分身端侧栏只保留「分身对话」一个入口，任务与能力状态收在设置页。分组描述入口性质，不描述能力在哪里执行。能力手册不是一级导航分区：主力端入口是「终端」页头按钮，分身端在设置页「本机能力」区块。侧栏是「图标 + 文字」单行条目；选中态只加一层 primary 浅色底、不叠描边；计数角标是行尾的浅底小数字 |
| 顶部栏右侧入口 | 两组：**内置功能**（提醒、任务中心）／**状态灯**（LLM、保险箱、云端） | 提醒与任务中心常驻顶部栏右侧（`kTopBarSections`），不占侧栏分区也不占快捷键；提醒显示待确认数量并告警，任务中心在运行中任务大于 0 时显示加载圈与数量。两组之间用竖线分隔；内置功能用图标 + 标签的模块按钮，状态灯仍用小圆点 + 短标签。数据归属不同：提醒定义与状态随账号同步，任务记录只在本机 `tasks.db`。原「内置模块」侧栏分组（2026-12-26 撤销）已不再存在 |
| 能力手册的分类与兼容性 | **系统 API**／**环境能力**／**开放调用** | 能力手册顶部按这三类筛选，卡片标题带分类标签；三分类由 `CapabilityTier` 从命名空间派生，不落库、不改目录版本。每个能力展示两个兼容性维度：**适用端**（主终端／分身，来自 `hostRoles`，空集表示两端通用）与**平台**（Windows／macOS／Linux 等，来自 `platforms`，空集表示全部）。这两维在主终端侧由上报设备的角色与平台聚合而来 |
| 主题下变量的声明 | **主题变量** | 内部 `TopicVariable` / `topic_variables`，只在主题编辑里增删改 |
| 碎片对变量的数值记录 | **变量记录** | 内部 `deltas` / `topic_variable_changes`；碎片里只填数，变更流水只读展示 |
| 工程生命周期 | **生命周期** | 能力面板／卡片菜单的分区标题；内部 `lifecycle`，含构建、远端产物与部署验证，每个工程标配 |
| 工程额外动作 | **运行** / **其他能力** | 分区标题；运行含打开产物／开发服务器／静态托管（`capabilities[]` 的 `run` + `mode`），其他能力为打开／手动发布 |
| 构建环境 | 直接用环境名 **debug**／**release** | 内部 `BuildEnvironment`；合成的构建能力 id 与本机状态 key 统一为 `build.<env>` |
| 远程构建 | **远程构建**／**GitHub Actions 构建** | 构建环境 `runner: github`：触发仓库 workflow、轮询、下载产物回本地；凭据只走本机，不在清单或日志出现 |
| GitHub 产物 | 卡片叫 **GitHub 产物**，文档统称 **远端产物** | 清单 `lifecycle.artifacts`：按本地 HEAD 只读查询 GitHub Actions 最新运行与多平台 artifact 齐全度，不触发构建、不下载；与本地构建图标分开判定。不要和构建环境里的 `artifacts` 通配符混用 |
| 远端部署校验 | **部署验证** | 内部 `remoteVersion`（v3 在 `deploy.verify`）；未配置即默认视为已部署成功（绿），不标「待部署」 |
| 部署容器 | **部署** | 内部 `lifecycle.deploy` 容器，含部署验证与手动部署入口；卡片状态维度仍叫「部署」，两者不要混称 |

---

## 3. 按钮与提示文案

### 3.1 动词表

| 场景 | 用词 | 不要用 | 现有例子 |
| --- | --- | --- | --- |
| 编辑表单提交 | **保存** | 确定 | `widgets/diary_segment_edit_dialog.dart:482` |
| 只读说明框 | **确定**／**知道了** | 好的 | `widgets/about_dialog.dart:108`、`widgets/help_tip.dart:106` |
| 流程下一步 | **继续** | 下一步 | `widgets/backup_password_dialog.dart:69` |
| 有决策的弹窗取消 | **取消** | 返回、关闭 | 统一「取消」 |
| 只读弹窗关闭 | **关闭** | 取消 | `widgets/artifact_history_dialog.dart:105` |
| 删除记录／文件 | **删除** | 移除 | `screens/asset_detail_view.dart:281` |
| 只解除关系、不删数据 | **移除** | 删除 | `widgets/vault_folder_tile.dart:107`、`screens/backup_page.dart:498` |
| 批量清空同类 | **清空** | 清除 | `widgets/js_console_panel.dart:279`、`screens/llm_trace_page.dart:129` |
| 擦除痕迹／卸载软件 | **清除**／**卸载** | 清空 | `screens/app_traces_page.dart:438` |
| 停用／启用 | **停用**／**启用** | 删除 | `widgets/automation_task_panel.dart:298` |

### 3.2 通用规则

1. **确认键的动词 = 动作本身**：「删除」就写「删除」，不用「确定」「好」。
2. 危险动作的确认键不用「确定」。
3. 同一模块内同一含义用同一个词；不要一个页面写「删除」、另一个写「移除」。
4. 短标签、按钮、状态词**不带句末句号**；成句的说明、错误提示**带句号**。
5. 中文与英文／数字之间留一个空格：「保留最近删除的 30 个文件」，不写「30个文件」。
6. 引号用「」；不要在同一文件里混用 “”。
7. 中文句子里的标点用全角（，。？！），不用半角逗号／问号。
8. 错误提示写清**哪个动作失败**：「删除失败：…」，不要只甩一个异常对象。

---

## 4. 交互约定

### 4.1 危险操作二次确认

- **必须确认**：删除类／覆盖类／清空类／停用类。
- **可豁免**：可逆动作——停止进程、清屏、复制、刷新、展开收起。
- 确认框要写清三件事：**做什么、影响什么、能不能恢复**。
- 新代码一律用 `lib/core/app_confirm.dart` 的 `showAppConfirm`，不要自己拼 `AlertDialog`：

  ```dart
  final confirmed = await showAppConfirm(
    context,
    title: '删除这条任务记录？',
    message: '会删除「${record.label}」这条执行记录，删除后无法恢复。',
    actionLabel: '删除',
    destructive: true, // 会丢数据就用错误色；可逆动作不传
  );
  if (!confirmed) {
    return;
  }
  ```

- `destructive: true` 表示动作会丢数据（删记录、清空列表）；可逆动作不传该参数。
- **存量迁移进度（2026-12-03）**：审计时点的 42 处 `showDialog<bool>`，**29 处已改走 helper**
  （按备份、日记、工程、保险箱、系统、其余页面 6 个模块分别提交）；**13 处按形态保留**，
  因为它们的正文不是纯文本、或不是二次确认：
  带勾选框（`app_traces_page.dart` 的清除并卸载／一键重装、`project_drop_overlay.dart` 的
  「记住此选项」）、正文是结构化布局（`app_traces_page.dart` 结束进程、`cleaner_page.dart`
  确认清理、`data_security_dialog.dart` 覆盖恢复）、正文带输入框
  （`sqlite_editor_page.dart` 条件删除）、正文是表单（`sqlite_editor_page.dart` 新增/编辑记录）、
  确认键带图标（`project_workspace.dart` 问大模型）、取消键语义不是「取消」
  正文是待处理条目列表而非单句描述
  （`missing_projects_dialog.dart`）、以及根本不是确认框而是弹窗返回值
  （`app.dart` 解锁）。`asset_detail_view.dart` 的未保存草稿确认已改走
  `confirmDiscardChanges`。
  今后新代码一律用 helper，不要再自己拼 `showDialog<bool>`。
- **保留的自建确认框也要有错误色（2026-12-03，`17b710a`）**：上面 13 处里动作确属破坏性的 5 处，
  确认键已统一加 `FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError)`
  ——`asset_detail_view.dart`「删除账号」、`cleaner_page.dart`「确认清理」、
  `data_security_dialog.dart`「覆盖恢复」、`sqlite_editor_page.dart`「按条件删除」、
  `missing_projects_dialog.dart`「移除 N 条记录」。
  判定标准与 `destructive` 一致：**会丢数据 = 错误色**；仅关窗/仅显示层变化 = 默认色。
  错误色本身没有门禁规则（静态分析判断不了动作是否破坏性），靠本节约定 + review。

### 4.2 轻提示（SnackBar）

- 统一入口 `lib/core/app_feedback.dart`：
  - `context.showAppMessage(...)` 成功／信息
  - `context.showAppError(...)` **失败**（带错误色）
  - `context.showAppActionMessage(...)` 带「查看／撤销」这类操作
  - `showGlobalAppMessage(...)` 没有 BuildContext 的后台场景
- **禁止**直接 `ScaffoldMessenger.of(context).showSnackBar(...)`。
- 轻提示与到点提醒条一律在**底部浮层**展示，不占用页面 Column 高度：提醒/通知横幅走 `AppSnackBarSurface`（`lib/widgets/app_snack_bar.dart`），由宿主放在页面 `Stack` 底部；**禁止**再把提示消息插到页面顶部把内容挤下去。
- **常驻状态条与瞬时提示区分**：待机主终端提示条（`PrimaryStandbyBanner`）与保险箱分享状态条（`VaultShareBanner`）表达持续状态而非瞬时消息，允许在页面顶部占位；新增的任何“操作结果消息”不得做成顶部占位条。
- 失败同时要落日志：`AppLogger.instance.error(tag, ...)`。

### 4.3 三态

每个列表页、每个数据面板都要有三种状态：

| 状态 | 要求 |
| --- | --- |
| 加载中 | 有明确指示（转圈或进度条）；整屏／整列数据加载优先用 `lib/widgets/app_skeleton.dart` 的 `AppSkeletonList`／`AppSkeletonCard` 占位，避免内容到达时跳动。长操作要禁用触发按钮防重复提交 |
| 空 | 有空状态组件（`lib/widgets/empty_state.dart`）或明确的空态文案 |
| 错误 | 有错误提示 + 能重试；**不能用空状态冒充失败** |

#### 4.3.1 Loading 反馈分级（强制）

先判断「该不该出现 Loading」，再选形态。统一原语在 `lib/widgets/app_loading.dart`，时序 token 在 `AppMotion`：

| 场景 | 判定 | 呈现 | 使用 |
| --- | --- | --- | --- |
| 快操作 | 预期 < 150ms | 不显示进度指示 | `AppDelayedLoading` 自动兜住 |
| 动作级 | 保存／删除／安装／刷新单条等用户触发动作 | 按钮内联转圈 + 禁用防重；文案可换「保存中…」 | `AppBusyButton`；插件 `button` 由宿主自动处理 |
| 局部刷新 | 列表／面板重新取数，已有旧内容 | 保留旧内容 + 顶部细进度条或骨架屏，禁止整页清空闪白 | `AppLinearProgress`／`AppSkeletonList` |
| 首次整屏加载 | 页面／列表首帧无数据 | 骨架屏占位 | `AppSkeleton*` |
| 长任务／可取消 | 超过数秒或已知进度 | 进度 + 取消，落到任务中心，不用阻塞遮罩 | `AppLinearProgress` + job/cancel |
| 全局阻塞 | 仅解锁／登录等不可中断流程 | 居中转圈遮罩，保留底色 | `AppLoadingOverlay` |
| 后台静默 | 用户未等待的后台同步 | 不阻塞，只在状态灯／任务中心体现 | — |

硬性规则：

1. 任何触发异步动作的按钮都必须有忙碌态（禁用防重 + 标准转圈）；禁止只把按钮变灰而没有任何加载反馈。
2. 新代码禁止直接写 `CircularProgressIndicator` / `LinearProgressIndicator`，统一用 `AppLoadingIndicator` / `AppLinearProgress`（门禁 `raw-loading-indicator` 按预算只许下降）。
3. 延迟出现与最短展示统一用 `AppMotion.loadingDelay`（150ms）／`AppMotion.minVisible`（400ms），不手写毫秒数。
4. Loading 指示必须带「加载中」语义（统一组件已内置），不把裸图形留给读屏。
5. 失败必须结束 Loading 并给出错误提示 + 可重试，不能停在加载态。
6. 插件侧同样按本分级：声明式 `button` 动作自动转圈并支持 `busyLabel`，`list.loadingBind` 显示骨架屏，`progress` 缺 `value` 时为不确定进度（见 `plugin-ui-spec.md`）。

#### 4.3.2 异步三态闭环（强制）

三态不是三个静态画面，而是同一个异步流程的闭环：`loading → 成功内容 / 空态 / 失败可重试`。

- 数据区块统一用 `lib/widgets/app_async_view.dart` 的 `AppAsyncView`（`loading` / `error` / `isEmpty` / `child`），或至少保持同等行为：
  - 首次加载：`AppSkeleton*` 或 `AppLoadingIndicator`；
  - 空：`EmptyState`（模块内措辞统一，见 §4.5）；
  - 失败：`AppErrorBanner`／`AppAsyncView` 错误态 + 「重试」，**不能用空态冒充失败**；
  - 重试：重新进入 loading 并再次调用同一取数动作，成功后清掉错误。
- 错误分层：字段校验错误贴输入框；局部操作失败用 `showAppError` 或区块内错误条；整块取数失败才用整页/整块错误态。所有失败分支都必须结束 loading 并按 §4.7 落日志。
- 已有内容刷新失败：保留旧内容 + 顶部/行内错误条，不要清空成错误页。
- 不得吞掉异常后停在加载态；也没有「既不成功、也不失败」的中间态。

#### 4.3.3 防重复提交与未保存修改（强制）

- 按钮类提交入口统一用 `AppBusyButton`（或在既有 `*_busy` 状态上叠加同样的禁用 + `AppDelayedLoading`/`AppLoadingIndicator`）；按钮忙碌期间禁用，不靠文案提示。
- 非按钮入口（快捷键、托盘/菜单、页面级 handler）需要防重时用 `lib/core/pending_guard.dart` 的 `PendingGuard`：并发触发返回 `null`，`finally` 释放，异常不能把入口永久锁死。
- 丢弃未保存草稿统一调用 `lib/core/app_confirm.dart` 的 `confirmDiscardChanges`（标题「放弃未保存的修改？」、确认键「放弃修改」、错误色）；页面/弹窗/编辑器不要自拼同类文案。
- 退出/重建/切换数据目录前需要先保存的编辑者，仍通过 `UnsavedChangesGuard.flushAll()` 统一 flush；返回 `false` 必须中止后续破坏性操作。
- 表单提交成功后若有未保存标记，要立即清除，避免下一次离开误弹确认。

### 4.4 表单校验

- 对话框内表单：`TextFormField` + `validator`，错误提示贴着输入框（`errorText`），不把空串抛给调用方；校验通过才 `Navigator.pop` 返回结果，**不要先关弹窗再在外面弹 SnackBar 报必填错误**。表单弹窗外壳统一用 `lib/widgets/app_form_dialog.dart` 的 `AppFormDialog`（标题、宽度约束、附加动作 → 取消 → 主按钮顺序、忙碌禁用与统一转圈）；动态供应商配置表单统一用 `lib/widgets/backup_provider_form_dialog.dart` 的 `showBackupProviderFormDialog`。
- 页面级表单：`InputDecoration.errorText`；用户重新输入时清掉错误。
- **操作级失败**（保存、删除、打开失败等）不要塞进表单：用 `showAppError`，或在弹窗内用独立的错误行。
- 校验失败**不要**用 SnackBar 承载；SnackBar 只放动作级结果。
- 必填字段统一用 `*` 标记；失焦时做单字段校验、提交时做全量校验；首次打开不预先标红。
- 弹窗底部动作顺序固定为「取消（次要，左）→ 主动作（右，动词=动作本身）」；`Enter` 提交、`Esc` 取消（有未保存修改时走 `confirmDiscardChanges`）。

### 4.5 空状态

- 用 `lib/widgets/empty_state.dart` 的 `EmptyState`（`icon` + `title` + `message` + `action`）。
- 同一模块内措辞统一（都用「还没有…」或都用「暂无…」），不要一个页面一种说法。

### 4.6 快捷键与焦点

- 全局快捷键语义集中在 `lib/core/app_shortcuts.dart`，页面调用 helper，不再各自手写
  `CallbackShortcuts` + `SingleActivator` 样板。新增快捷键先在 helper 里登记一个函数，
  再在本节补一行，避免键位散配 / 相互覆盖。
- `Ctrl+S` 保存 → helper `saveShortcut(child:, onSave:)`：已统一
  `screens/hosts_page.dart`、`screens/project_workspace.dart`、`widgets/file_viewer_panel.dart` 三处（P2-5）。
- `Esc` 关闭 / 返回 → helper `escapeShortcut(child:, onEscape:)`：`screens/settings_page.dart`
  （`onEscape` 走 `Navigator.maybePop`）已统一（P2-5）。
- `Ctrl+O` 打开文件 → helper `openFileShortcut(child:, onOpenFile:)`：主壳统一注册；打开成功后
  切到日记工作区并轻提示，不把标签留在后台。
- `Ctrl+PageUp` / `Ctrl+PageDown` 翻页 → helper `pageSwitchShortcut(child:, onPrevious:, onNext:)`：
  日记编辑区按页切换，不占用输入框常规按键。
  特例：`widgets/js_console_panel.dart` 是 `Focus.onKey` 里的多键级联（Ctrl+L 清屏 / Esc 关闭 /
  其余 fallthrough 给 IME），机制不同且与输入 fallthrough 耦合，**不纳入 helper**，保持原样。
- 发送类输入框：`Enter` 发送／`Shift+Enter` 换行（见 `screens/chat_page.dart`），不在本 helper 范围。

### 4.7 日志

- 需要排查的信息统一走 `lib/core/app_logger.dart` 的 `AppLogger.instance.info/warn/error/debug`，
  **不要用 `print`**。
- **每个 catch 分支都要落日志**：能拿到 `stackTrace` 就写进 `stackTrace:` 参数；
  预期内的失败（如「文件不存在」）用 `warn`，真正的异常用 `error`。
- 同一文件的日志 tag 固定（`Diary` / `Projects` / `Backup` / `Vault` / `Chat` / `Music` …），
  排查时按 tag 过滤。

---

## 5. 禁用清单

- ❌ 硬编码 `fontSize` / 页面外层 `Padding` / 品牌色
- ❌ `print(...)`
- ❌ 裸 `ScaffoldMessenger.showSnackBar`
- ❌ 用「确定」当危险操作的确认键
- ❌ 静默删除（不确认、不提示）
- ❌ 自己拼 `showDialog<bool>` 做二次确认（新代码）
- ❌ 失败提示走 `showAppMessage`（应走 `showAppError`）
- ❌ 用空态冒充失败 / 失败后停在 Loading 态
- ❌ 异步提交入口没有忙碌禁用（按钮或 `PendingGuard`）
- ❌ 自拼「放弃未保存修改」类确认文案

---

## 6. 验收

改动 UI 后按顺序跑：

```powershell
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test test/<受影响文件>.dart
```

- 改了用户可见文案 → 同步更新测试里的断言，并在 [ui-consistency-todo.md](./ui-consistency-todo.md) 标注。
- 新增二次确认 → 补一条「取消不删 / 确认才删」的用例。
- 全量 `flutter test` 目前有 13 条基线红（`app_flow_test.dart` 11 条 + `settings_test.dart` 1 条 +
  `terminal_provision_service_test.dart` 1 条），是既有问题，不要算在本次改动头上。

### 6.1 UI 规范门禁

`test/ui_conventions_gate_test.dart` 会扫描 `lib/`，命中下面任何一条就让测试变红
（扫描逻辑在 `tool/ui_conventions_scanner.dart`）：

| 规则 | 拦什么 | 存量豁免 |
| --- | --- | --- |
| `snackbar-bypass` | 直接调用 `ScaffoldMessenger.showSnackBar` | 无（必须走 `app_feedback`） |
| `deprecated-term` | 界面文案出现废弃叫法（「保险库」「废纸篓」「垃圾桶」、旧展示名「数据看点」「提醒工具」「提醒中心」「下属聊天室」）或英文 `Segment` | 无 |
| `confirm-dialog` | 白名单外自己拼 `showDialog<bool>` 做二次确认 | 10 个文件（形态不匹配，理由见 §4.1） |
| `hardcoded-font-size` | 某文件的硬编码 `fontSize` 超过基线条数 | **无**（2026-12-03 `17b710a` 已清零） |
| `page-padding-literal` | 手写 `EdgeInsets.fromLTRB(30, 24, 30, 24)` | 无 |
| `print-statement` | `print(...)` | 无 |
| `text-style-literal` | 全仓 `TextStyle(` 总数超过预算（`uiStyleBudget`） | 预算 996 处，只许下降 |
| `sizedbox-literal` | 全仓 `SizedBox(width\|height: 数字)` 总数超过预算 | 预算 877 处，只许下降 |
| `raw-loading-indicator` | 直接使用 `CircularProgressIndicator` / `LinearProgressIndicator`（`lib/widgets/app_loading.dart` 除外） | 预算 0 处（已清零），新增即失败 |

- 只想快速查一个目录：`dart run tool/check_ui_conventions.dart lib`
  （独立跑 dart 脚本会触发 native assets 的构建钩子，跑完可能需要 `flutter pub get` 复位依赖状态）。
- 基线数字写在 `tool/ui_conventions_scanner.dart` 的 `hardcodedFontSizeBaseline`、
  `showDialogBoolAllowList` 与 `uiStyleBudget` 里；清掉存量后把数字调小，门禁就会更紧。

---

## 7. 相关文件

| 文件 | 作用 |
| --- | --- |
| `lib/core/design_tokens.dart` | 间距／圆角／字号／字体 token + `AppGap` |
| `lib/core/app_text_styles.dart` | 语义文本样式唯一入口 |
| `lib/widgets/app_skeleton.dart` | 骨架屏（`AppSkeleton`／`AppSkeletonPulse`／`AppSkeletonList`／`AppSkeletonCard`） |
| `lib/widgets/app_loading.dart` | 统一 Loading 原语：`AppLoadingIndicator`／`AppLinearProgress`／`AppDelayedLoading`／`AppBusyButton`／`AppLoadingOverlay` |
| `lib/widgets/app_async_view.dart` | 异步四态容器 `AppAsyncView` 与行内错误条 `AppErrorBanner` |
| `lib/core/pending_guard.dart` | 非按钮/页面级入口的防重复提交守卫 `PendingGuard` |
| `lib/core/app_confirm.dart` | 含 `showAppConfirm` 与未保存草稿确认 `confirmDiscardChanges` |
| `lib/core/theme.dart` | 主题唯一入口 |
| `lib/core/app_colors.dart` | 颜色唯一入口 |
| `lib/core/app_feedback.dart` | SnackBar 统一入口 |
| `lib/widgets/app_snack_bar.dart` | 底部浮层提示条外壳（提醒/通知横幅） |
| `lib/widgets/app_form_dialog.dart` | 表单弹窗统一外壳（动作顺序 / 忙碌态 / 统一转圈） |
| `lib/widgets/backup_provider_form_dialog.dart` | 动态备份供应商表单弹窗（弹窗内校验） |
| `lib/core/app_confirm.dart` | 二次确认统一入口 |
| `lib/core/app_logger.dart` | 日志统一入口 |
| `lib/core/nav_sections.dart` | 一级导航单一数据源 |
| `lib/widgets/empty_state.dart` | 空状态组件（页面级 / 紧凑两种） |
| `tool/ui_conventions_scanner.dart` | 规范门禁的扫描逻辑与存量基线 |
| `test/ui_conventions_gate_test.dart` | 规范门禁用例（随 `flutter test` 跑，CI 生效） |
| `lib/widgets/empty_state.dart` | 空状态组件 |
| [ui-consistency-todo.md](./ui-consistency-todo.md) | 审查结论与分级待办 |
