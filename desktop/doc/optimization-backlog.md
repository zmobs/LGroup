# 优化待办（Backlog）

> 基线：`main@9c77c58`（备份服务第一轮拆分）
> 更新时间：2026-11-27
> 范围：`lib/`、`test/`、`tool/`、`doc/`
>
> 说明：本文件只记录“可选优化”，不评价正在开发的新功能本身。当前工作区还有未提交的终端聊天室功能（`lib/screens/chat_page.dart`、`lib/services/chat/`、`server/` 等），其中导航项变化暴露了一个侧栏自适应问题，见 1.1。

## 优先级

| 级别 | 含义 |
| --- | --- |
| P0 | 阻塞质量门禁或发布，优先处理 |
| P1 | 明显影响正确性、性能或可维护性，建议近期处理 |
| P2 | 体验、稳定性或长期收益，排期处理 |
| P3 | 锦上添花，或需要较大重构，先记录 |

## 1. 近期已暴露的问题

### 1.1 侧栏在 10 个导航项时溢出（P0，已完成）

- 现象：`flutter test test/app_flow_test.dart` 曾出现 9 个用例全部失败，报
  `A RenderFlex overflowed by 14 pixels on the bottom`，位置在
  `lib/widgets/app_sidebar.dart:73`，约束为 `71 x 866`。
- 原因：未提交的终端聊天室功能把 `kNavSections` 从 9 项增加到 10 项；
  `AppSidebar` 用固定的 `_brandHeight = 55` 估算内容高度，
  `needsScroll` 被判为 `false`，没有进入滚动分支。
- 已完成：品牌区固定在顶部、设置按钮固定在底部，导航项区域改为
  `Expanded + ListView`；导航项高度按剩余空间自适应，大字号下按文字实际高度
  取最小高度，超出可用空间时列表自身滚动。已删除 `_layoutSafety` 临时余量。
- 测试：新增 `test/app_sidebar_test.dart`，覆盖 9/10/12 项、400/720/800/900px
  高度以及 `textScaleFactor` 1.3/2.0，均无 RenderFlex 溢出。
- 涉及：`lib/widgets/app_sidebar.dart`、`test/app_sidebar_test.dart`。

### 1.2 侧栏视觉重做（2026-12-09，已完成）

- 现象：分组改成手风琴卡片后侧栏观感很差——分组卡片里又套一层导航项卡片，
  双层圆角 + 双层描边；组名被徽标挤到只剩 8.4px（「数据」需要 20.5px）完全读不出来；
  角标是实心红药丸且压在卡片描边上；导航项高度随展开项数在 44~72px 之间跳变。
  去掉卡片嵌套后仍然难看：手风琴把入口藏起来，默认态只剩 3 行、满屏留白，
  交互上还要多点一次才知道「备份」在哪。
- 原因：`_GroupCard` 与 `_NavTile` 各自带描边与底色，92px 窄栏里两层边框叠加；
  组头行里图标 + 文字 + 徽标超出可用宽度；`_buildNavList` 按「当前展开项数」
  动态计算 tile 高度，收起／展开两种状态的条目尺寸完全不同；折叠模型本身让
  一级导航需要两步才能到达。
- 已完成：彻底去掉手风琴，改为平铺的「图标 + 文字」单行条目——所有入口始终
  可见，一行高度 36px，11 个入口在 620px 高的窗口里一屏放得下；「数据」「能力」
  退化成纯文字分隔线；侧栏宽度 112px，并按大字号自动加宽，避免标题被截断；
  角标改成行尾的浅底小数字，「待恢复」圆点贴在图标右下角。
- 验证：`test/app_sidebar_test.dart` 全部通过；组名实测从 8.4px 恢复到 23.5px；
  新增「11 个入口在 620px 一屏放得下」和「大字号下侧栏加宽不截断」的用例。


## 2. 备份域

第一轮拆分已经把配置、传输、回收站、快照和纯函数 helper 拆出，但
`BackupService` 仍然承担较多编排职责。

### 2.1 继续拆分 `BackupService`（P1）

- 现状：`lib/services/backup/backup_service.dart` 约 1.5k 行，同时负责：
  备份位置管理、百度容量查询、待同步扫描、同步编排、回收站 UI 状态、
  任务中心进度、恢复回收站条目、本地目录校验。
- 建议按职责继续拆：
  - `BackupDestinationController`：位置列表、启停、路径增删改、`BackupDestinationRef` 生成；
  - `BackupQuotaController`：容量缓存、并发去重、失效代际；
  - `BackupPendingScanner`：扫描、待同步数量、脏标记防抖；
  - `BackupSyncRunner`：单次同步编排、每个位置的进度与错误；
  - `BackupTrashController`：回收站列表、恢复、删除、清空；
  - `BackupTaskReporter`：`TaskCenterService` 的 begin/progress/finish；
  - `BackupService` 只保留门面与状态聚合。
- 验收：`BackupService` 降到 400 行以内；现有 `backup_*_test.dart` 不改断言即可通过；
  新组件各有直接单测。

### 2.2 大文件备份的内存峰值（P1）

- 现状：同步时对每个文件执行
  `File.readAsBytes` → `sha256Hex` → `BackupCipher.encryptForDate` → `uploadBytes`
  （`backup_service.dart:1061`、`:1065`、`:1078`、`:1102`），整个文件同时驻留内存。
  `music_data/` 中的音频可能达到数百 MB。
- 建议：
  1. 先做流式 SHA-256（`crypto` 的 `DigestSink`）和流式读取；
  2. 加密改为分块格式（带版本号、每块 nonce/长度），或先写临时加密文件再上传；
  3. 为 `BackupProvider` 增加流式上传/下载接口；
  4. 在扫描结果里带上文件大小，超过阈值时限制并发或提示。
- 验收：备份 1 GB 单文件时峰值内存可控；旧 `.dbb` 仍可解密；新格式有版本兼容测试。

### 2.3 同步进度通知节流（P2）

- 现状：`_tickProgress` 每完成一个文件就调用 `_reportSyncProgress()` 和 `_notify()`
  （`backup_service.dart:1460`），大曲库会产生大量重建。
- 建议：按 100ms 或每 N 个文件节流，结束/失败时强制刷新；任务中心进度也同步节流。
- 验收：备份 5000 个文件时 UI 不卡顿，最终进度准确。

### 2.4 同步取消与生命周期（P2）

- 现状：`syncNow()` 没有取消令牌；`dispose()` 只置 `_disposed`，不会等待或中断在途 IO
  （`backup_service.dart:766`、`:1483`）。切换数据目录、恢复备份、退出应用时可能继续写。
- 建议：引入 `CancellationToken`，在扫描、上传、删除之间检查；UI 提供“取消同步”；
  `dispose` 时标记取消并等待关键落盘完成。
- 验收：同步中取消后不再上传新文件；退出应用不会留下半写状态文件。

### 2.5 网络重试与退避（P2）

- 现状：百度接口有超时和 token 刷新，但没有对 429/5xx/连接中断做重试
  （`baidu_drive_client.dart:376`、`:479`、`:560`）。
- 建议：只对幂等操作（列目录、下载、查询容量）做有限次指数退避 + jitter；
  上传失败先确认远端是否已存在同 hash 文件；错误分类后写入日志。
- 验收：模拟 429/500 时能自动恢复；不可重试错误立即失败并给出明确文案。

### 2.6 `refreshTrash` 去重与串行（P2）

- 现状：多个入口直接 `unawaited(refreshTrash())`（`backup_service.dart:351`、`:430`、
  `:484`、`:521`、`:887` 等），可能并发重复列远端目录。
- 建议：像 `refreshPending` 一样共享同一个 `Future`，或加短防抖；同步结束后只触发一次。
- 验收：连续操作配置时远端只收到一轮列表请求。

### 2.7 新拆分组件的直接单测（P1，已完成）

- 现状：`backup_config_store.dart`、`backup_transport.dart`、`backup_trash.dart`、
  `backup_snapshot.dart`、`backup_support.dart` 主要由 `backup_service_test.dart` 间接覆盖。
- 已完成新增：
  - `test/backup_config_store_test.dart`：默认值、配置/状态往返、损坏文件兜底、清空状态；
  - `test/backup_transport_test.dart`：provider 工厂、本地目录校验、目录缓存失效、client 所有权；
  - `test/backup_trash_test.dart`：收集排序、保留策略、批次清理、移动/删除容错、远端存在性；
  - `test/backup_snapshot_test.dart`：缺失密码库、无连接时直读、SQLite 快照、损坏文件回退、SQL 转义；
  - `test/backup_support_test.dart`：时间戳、路径工具、`relocatedKeys`、`contentHashes` 的边界与性质测试。
- 备注：`BackupService` 本身的二次拆分仍待后续处理，见 2.1。

### 2.8 备份与恢复共用编码/路径策略（P2）

- 现状：`BackupService.restoreTrashEntry` 与 `BackupRestoreService`
  （`restore_service.dart:272`）各自处理 `.dbb` 解密、安全路径和 SHA-256。
- 建议：抽取 `BackupCodec`（加密/解密/是否加密）与 `BackupPathPolicy`
  （远端路径、相对路径、本地安全落盘），两边共用。
- 验收：恢复和回收站恢复对非法路径、旧格式、损坏文件的行为一致。

### 2.9 状态落盘与一致性（P2）

- 现状：每个位置同步后分别 `saveState`/`saveConfig`；回收站整理失败只记 warn
  （`backup_service.dart:1290`）。崩溃后依赖下一次 hash 对比恢复。
- 建议：
  - 合并连续落盘，减少同步中的磁盘写；
  - 增加 `lastAttemptAt`、`lastSuccessAt`、`lastError` 的明确语义；
  - 启动时校验 `BackupState` 与远端是否存在，必要时提示“状态与云端不一致”；
  - 回收站整理失败在 UI 上可见，而不是只写日志。
- 验收：模拟同步中途退出后，下次同步能自动修复状态且不重复上传。

### 2.10 HTTP 超时与共享 client 策略（P2）

- 现状：OAuth 20 秒、上传 3 分钟、下载 5 分钟；容量查询与上传、回收站共用 client，
  没有统一的总超时/取消策略。
- 建议：统一 `BackupHttpPolicy`，按操作类型设置超时、重试和 User-Agent；
  容量查询不阻塞同步；请求失败时记录目标、耗时和状态码（不记录 token）。
- 验收：慢网/断网时界面能在可预期时间内给出失败原因。

## 3. 架构与页面

### 3.1 `HomeShell` 的 `IndexedStack` 懒加载（P1，已完成）

- 现状：`lib/screens/home_shell.dart:540` 用 `IndexedStack` 构建所有页面；
  `MusicPlayerPage` 没有 `isActive`，挂载即初始化 media_kit 并加载曲库。
- 已完成：
  - `MusicPlayerPage` 新增 `isActive`，首次激活才 `_bootstrap()`；未激活时
    保持静态占位，不渲染会持续驱动的进度圈；
  - `BackupPage`、`TrashPage` 新增 `isActive`，首次激活后才拉取容量/回收站/
    待同步数据，避免隐藏页面在挂载阶段发起网络请求；
  - `HomeShell` 由 `kNavSections` 派生页面，激活状态按分区顺序派生
    （统一走 `_buildSectionPage`，不再写死 `_selectedIndex == 4/7/8`）。
- 效果：启动不再加载音乐库；`app_flow_test` 不再出现 media_kit/libmpv 错误；
  首次进入音乐页只初始化一次。
- 涉及：`lib/screens/music_player_page.dart`、`lib/screens/backup_page.dart`、
  `lib/screens/trash_page.dart`、`lib/screens/home_shell.dart`。

### 3.2 超大页面拆分（P2）

| 文件 | 当前规模（约） | 建议拆分 |
| --- | --- | --- |
| `lib/screens/music_player_page.dart` | 1960 行 | 播放控制、曲库加载、筛选、拖放导入、歌词面板 |
| `lib/screens/diary_page.dart` | 1666 行 | 加载/保存编排、附件、提醒、迁移、快捷键 |
| `lib/screens/home_shell.dart` | 1286 行 | 导航、快捷键、快捷入口、工作区标签、全局对话框 |
| `lib/screens/app_traces_page.dart` | 1083 行 | 扫描、清理、卸载、重装、自定义目录 |
| `lib/screens/image_gen_page.dart` | 1043 行 | 表单、历史、预览、服务调用 |
| `lib/widgets/trace_widgets.dart` | 1039 行 | 按卡片/列表/对话框拆分 |
| `lib/screens/project_workspace.dart` | 994 行 | 文件树、编辑器、变更、历史、diff |

- 建议优先拆 `MusicPlayerPage` 和 `HomeShell`：两者同时影响启动性能与测试稳定性。
- 验收：单文件降到 600 行左右；现有测试不改行为断言即可通过。

### 3.3 导航项与快捷键从单一数据源派生（P2）

- 现状：`kNavSections` 是导航数据源。页面映射、角标、侧栏选中项与
  `Ctrl+1~9` 快捷键都已按 `NavSectionId` / 列表顺序派生，不再手写下标；
  新增 id 漏配页面会直接编译报错。
- 建议：超过 9 项时提供“更多”或滚动（目前第 10 项起没有数字快捷键）；
  补导航数量与快捷键一致性的测试。
- 验收：新增导航项只需改 `kNavSections`，快捷键与标题自动同步。

### 3.4 配置类型化（P2）

- 现状：`AppConfig` 大量使用 `Map<String, dynamic>` 读写插件/快捷入口配置
  （`lib/data/app_config.dart`）。
- 建议：为高频配置定义不可变模型 + `fromJson/toJson` + 默认值/迁移；
  保留底层 Map 作为兼容层。
- 验收：配置读写有编译期字段检查；旧配置可无损加载。

### 3.5 页面依赖接口化（P3）

- 现状：页面通过显式参数接收依赖，整体已经比较清晰；`HomeShell` 仍持有较多编排逻辑。
- 建议：按页面拆出小型依赖接口/控制器，减少 `HomeShell` 对具体服务的直接调用。
- 验收：`HomeShell` 只负责导航和生命周期；页面可独立测试。

## 4. 性能与资源

### 4.1 备份扫描增量化（P2）

- 现状：`scanBackupItems` 每次遍历 `diary/`、`music_data/` 并对每个实体 `stat`
  （`backup_scanner.dart:40`）；`markDirty` 600ms 后触发全量扫描。
- 建议：缓存目录 stat、按目录变更时间跳过未变目录、或使用文件系统监听；
  至少记录扫描耗时和文件数，便于定位大曲库场景。
- 验收：万级文件时待同步刷新不阻塞 UI；扫描耗时可见。

### 4.2 图片/媒体缓存上限（P2）

- 现状：图片预览、生成历史、音乐封面等直接解码原图。
- 建议：按显示尺寸解码（`cacheWidth/cacheHeight`）、限制缓存条目、释放不可见页面资源。
- 验收：大图列表滚动内存稳定；切页后缓存可回收。

### 4.3 日志查看与保留（P3）

- 现状：内存保留最近 800 行，日志页只显示文件尾部约 40k 字符，不能按级别/tag 过滤
  （见 `AGENTS.md`）。
- 建议：日志页增加级别/tag/关键字过滤与导出；文件轮转保留多份；敏感字段脱敏。
- 验收：排查问题时无需手工打开文件即可定位最近错误。

## 5. 测试与质量门禁

### 5.1 全量门禁稳定（P0）

- 1.1 的侧栏溢出已彻底修复，并新增独立布局测试；终端聊天室 WIP 合入前仍需重跑全量 `tool/check.ps1`。
- 建议在 CI 中保留失败用例的完整日志和截图/渲染树，便于快速定位布局问题。

#### 5.1.1 `app_flow_test.dart` 从第 2 个用例起卡死（P0，已止血 / 根因未定位）

- **2026-12-11 已止血**：原来的 `test/app_flow_test.dart` 拆成 `test/app_flow/` 下
  11 个文件、一个文件一个用例，公共的 `pumpApp` / `pumpFrames` / `MemoryDiaryRepository`
  等抽到 `test/support/app_flow_harness.dart`。`flutter test` 给每个文件起独立
  isolate，用例之间不再共享进程级状态：11 个文件 **8 秒全绿**，本机不再卡死，
  全量 `tool/check.ps1` 恢复可用。新增同类用例请照 harness 顶部注释的写法建新文件，
  **不要**把多个用例塞回同一个文件。
- 现象（拆之前）：`test/app_flow_test.dart` 共 11 个用例，**只有第 1 个通过**，其余 10 个都在
  `_pumpApp` 的 `pumpWidget(HomeShell)` 处挂满 10 分钟超时。CI 是绿的，本机必现。
- 已确认：与 2026-12-11 的架构重构**无关**——`git stash` 撤掉全部改动、在干净 HEAD 上
  重跑，失败完全相同（同样 10 条、同一条超时）。
- 已排除的假设（每条都单独改过、单独跑过）：
  1. 单个用例本身有问题：每个用例单独跑都通过（2 秒）；
  2. teardown 里的文件 IO（关闭曲库/资料库、删除临时目录）：去掉后仍卡死；
  3. `BackupService` 的创建/初始化/dispose：去掉后仍卡死；
  4. `tester.runAsync`：给 `vault_unlock_test`（6 个用例、同样 pump HomeShell）加
     runAsync，仍全绿；本文件去掉 20 次 runAsync 轮询也无改善；
  5. 临时目录：改用 `Directory.systemTemp` 仍卡死；
  6. 弹窗交互：把第 1 个用例的建密码弹窗整段删掉仍卡死；
  7. 依赖组合（锁箱/解锁、有无 BackupService）：把第 2 个用例换成
     `vault_unlock_test` 同款最小依赖，仍卡死。
- 关键线索：
  - 卡住时 `flutter_tester` CPU 占用为 0，是在等一个**永远不会完成的 Future**，不是死循环；
  - **同一个用例内**连续两次 `_pumpApp` 完全正常，泄漏只发生在**用例边界**；
  - 卡住前 pump 一个平凡的树（`SizedBox`）是正常的，只有 `HomeShell` 挂不上。
- 第二轮（自定义探针 binding `_ProbeBinding`，override `handleBeginFrame` /
  `handleDrawFrame` / `pump` / `runAsync` 打点）推翻了最初的判断：
  - 卡住的那次 `pumpWidget` **帧其实画完了**：11 个分区的 `_buildSectionPage` 全部执行，
    `handleBeginFrame` → `handleDrawFrame` 都返回；卡点不是 build；
  - 之后测试体再没发起下一次 `runAsync` / `pump`，isolate 空闲——测试体停在
    **某次 `pump()` 之后不再被恢复**，落在 `_pumpApp` 的 `runAsync` + `pump` 交替轮询里；
  - 反证：把循环改成「一次 `runAsync` 真实窗口 + 之后只用假时钟 `pump`」，结果**第 1 个
    用例**反而卡住 → 触发点是 `runAsync` 紧跟 `pump` 这种交替本身，不是某个用例或依赖组合。
- VM service 路线评估：卡住时 isolate 空闲，`getStack` 只能拿到事件循环帧，取不到
  「在等哪个 Future」；要走这条路得配合堆快照或断点（`pump` 入口设断点观察
  `_pendingAsyncTasks` 与 fake-async 的微任务队列）。
- 下一步：
  1. 止血（已完成）：11 个用例拆成各自独立的文件，每个文件一个 isolate；见本节开头。
  2. 继续追根因（仍在待办）：`ChatPage._bootstrap` 是唯一在 build 期发起真实异步
     （文件 IO + HTTP）的地方（`unawaited(_bootstrap())`），给测试注入一个
     「不读凭据、不发请求」的 `config`，再观察同一文件内多用例是否还卡；或在
     binding 层记录未完成的 `runAsync` 调用点。定位后若要合并回单个文件，先复验
     「同文件 11 个用例」是否还挂。
- 另一个已修复的独立问题：本测试原先通过 `AppConfig.instance` 读**开发机真实配置**，
  本机配好云端地址后会真的去申领终端（日志里的 `[Chat] 申领终端凭据失败 HTTP 400`）。
  现在 `_pumpApp` 把 `AppConfig.instance` 指到临时目录、teardown 还原，测试不再碰网络。

### 5.2 media_kit/libmpv 测试噪声（P2）

- 现状：`test/music_player_page_test.dart` 能通过，但每个用例都会打印
  `MediaKit.ensureInitialized` 错误；CI 环境可能没有 `libmpv-2.dll`。
- 建议：
  1. 测试注入 fake `MusicPlayerService`，或在测试环境跳过 native 初始化；
  2. CI 安装/打包 libmpv，或明确将播放相关测试标记为可选；
  3. 至少把预期内的错误日志降级/静音，避免掩盖真实错误。

### 5.3 Windows 临时目录与文件锁（P2）

- 现状：`network_ip_repository_test.dart` 曾出现偶发失败，单独运行通过；
  Windows 上数据库/文件句柄未关闭时删除临时目录会失败。
- 建议：统一 temp dir helper，`addTearDown` 先关闭连接再删除，删除失败重试；
  测试日志保留失败路径。

### 5.4 覆盖率与报告（P2）

- 现状：CI 只跑 `flutter test`，没有覆盖率。
- 建议：`flutter test --coverage` + 生成摘要；先记录趋势，不急于设硬阈值。

### 5.5 端到端集成测试（P1）

- 架构文档已提出：解锁、备份恢复、数据目录切换缺少 E2E。
- 建议用 `integration_test` 覆盖：
  - 解锁 → 创建日记 → 备份 → 修改 → 恢复；
  - 切换数据目录时的资源释放；
  - 备份中退出/取消后的状态恢复。
- 验收：关键路径有可重复的自动化验证。

### 5.6 测试数据构建器（P2）

- 现状：`backup_service_test.dart` 642 行，日记相关测试也较大，fixture 重复。
- 建议：抽取 `TestData`/builder（临时目录、数据库、日记文件、假 provider、假时钟），
  减少每个用例的样板代码。

### 5.7 布局与可访问性测试（P2）

- 建议：覆盖 800/900/1200 宽度、720/900 高度、`textScaleFactor` 1.0/1.3/2.0；
  侧栏、备份卡片、日记侧栏、任务卡片优先。
- 验收：新增导航项或大字号时不再出现 RenderFlex 溢出。

### 5.8 CI 缓存与任务拆分（P3）

- 建议：`pub` 缓存、format/analyze/test 分 job、失败上传日志；Windows 专属能力
  （DPAPI、注册表、ConPTY、单实例）单独标记或加集成测试。

## 6. 安全与可靠性

### 6.1 令牌生命周期（P2）

- 现状：百度 access/refresh token 由 `AppConfig` 做 DPAPI 保护，token 刷新在
  `BaiduDriveClient` 内完成。
- 建议：刷新并发去重、刷新失败时清理并提示重新授权、过期前主动刷新；
  日志中永不输出 token/授权码。
- 验收：并发同步/容量查询只触发一次刷新；刷新失败后 UI 明确要求重新连接。

### 6.2 备份完整性校验（P1）

- 现状：上传后主要依赖本地记录的 size/mtime/hash；下载恢复时校验有限。
- 建议：上传后若 provider 支持，校验远端大小；恢复前校验解密后的 hash；
  失败时保留原文件并给出可重试路径。
- 验收：人为截断/篡改远端文件时恢复会失败并提示，不会写入半文件。

### 6.3 数据目录切换/恢复的并发保护（P1）

- 现状：切换数据目录、恢复备份、同步可能同时进行；`BackupService.dispose` 不等待在途任务。
- 建议：全局互斥/状态机，切换前取消并等待备份/恢复；恢复期间禁用同步入口。
- 验收：切换/恢复过程中不会出现数据库被占用或状态写回旧目录。

### 6.4 错误信息脱敏（P2）

- 现状：`BackupService._describe` 对非 `BackupException` 直接 `'$error'`
  （`backup_service.dart:1475`），可能把路径、URL 或底层异常细节带到 UI。
- 建议：统一走 `describeBackupError`（`backup_support.dart`）并脱敏；完整错误只进日志。
- 验收：UI 文案可读且不含 token；日志保留足够上下文。

### 6.5 磁盘空间与权限预检（P2）

- 现状：本地目录只做可写探测（`backup_service.dart:1352`）。
- 建议：同步前检查剩余空间（至少大于待上传总量）、目录权限、路径长度；
  失败时在对应位置显示原因。
- 验收：磁盘不足时提前失败，不产生半写文件。

## 7. UX 与交互

- 同步中提供“取消”和失败后的“重试”按钮（P2）。
- 回收站支持批量恢复/批量删除，并在恢复前确认覆盖（P2）。
- 备份失败原因支持复制、查看日志、跳转到对应位置（P2）。
- 大曲库/大目录首次扫描显示进度或骨架屏，避免“无响应”观感（P2）。
- 侧栏、备份卡片、日记侧栏在大字号下保持可用（P2）。

## 8. 文档

- 更新 `doc/architecture.md` 的备份章节，标记第一轮拆分已完成，并链接本文件。
- `AGENTS.md` 的日志页说明可补充“暂不支持过滤”的后续计划（见 4.3）。
- 新增组件（`backup_config_store`、`backup_transport`、`backup_trash`、`backup_snapshot`）
  在架构文档中各补一句职责说明。

## 9. 建议顺序

| 顺序 | 事项 | 理由 |
| --- | --- | --- |
| 1 | 彻底修 1.1 侧栏自适应（已完成） | 临时余量已过测试，但新增导航项/大字号仍可能溢出 |
| 2 | 3.1 `MusicPlayerPage` 懒加载（已完成） | 降低启动成本，消除测试噪声 |
| 3 | 2.1 二次拆分 `BackupService`（待办）+ 2.7 新组件单测（已完成） | 刚完成第一轮拆分，趁上下文热 |
| 4 | 2.2 大文件流式备份 + 2.3 进度节流 | 直接影响大曲库用户体验 |
| 5 | 2.4 取消 + 2.5 重试 + 6.2 完整性 + 6.3 并发保护 | 提升备份可靠性 |
| 6 | 3.2 大页面拆分、4.1 扫描增量化、5.5 E2E | 中期可维护性与稳定性 |
| 7 | 其余 P2/P3 | 按体验反馈排期 |
