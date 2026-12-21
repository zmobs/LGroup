# 框架设计审查（2026-12-12）

> 范围：`lib/`（448 文件 / 135,799 行）、`agent/`（49 文件 / 11,953 行）、`server/`（9 文件 / 7,334 行）、`test/`（226 文件 / 45,399 行）、`doc/`、`tool/`、CI。
> 方法：只读通读关键路径 + 量化扫描 + 定向测试。审查基线 `feat/runtime-p0-no-capability-grants`；`flutter analyze` 无问题、format 干净、架构/导航/UI 门禁 23 个用例通过。
> 定位：框架级评审记录，不是单个功能的实现评审。功能级缺口见 `engineering-module-review.md`，备份性能细化见 `optimization-backlog.md`。

## 0. 结论

1. **分层骨架正确，工程化水平高于多数同类桌面 Flutter 项目**：依赖方向有门禁、导航有单一数据源、文档密度高、关键服务可注入替身、测试覆盖多数领域。
2. **核心短板是“作用域”没有成为一等公民**：进程级、数据目录级、解锁会话级、页面级四种生命周期，混在 29 个 `static instance`、4 个装配点和大量 `late final` 里；切目录/恢复/锁箱只能人工补洞，已出现实际漏绑。
3. **结构仍是“层优先”**：`services/` 37,032 行 / 116 文件，`modules/` 仅 10,243 行（7.5%）。chat、backup、vault、apps、automation 都是“住在 services 里的业务域”。
4. **门禁强在方向，弱在体量与横向边界**：拦得住 `screens → data`，拦不住 3,000 行页面、2,400 行能力类，也拦不住 `services/chat → modules/dashboard` 的横向域耦合。
5. **最大数据风险在备份/恢复一致性，不在 UI**：恢复把“列不出目录”当“没有数据”，备份没有批次提交点，切目录先写配置后切换。本次已修前两条与切目录顺序。

一句话：**骨架正确，缺一层生命周期抽象；先止血数据安全路径，再谈模块迁移。**

## 1. 现状快照

### 1.1 分层与体量

| 层 | 文件数 | 行数 | 观察 |
| --- | ---: | ---: | --- |
| `core` | 40 | 3,514 | 日志、主题、原子写、加密守卫，基本纯 |
| `models` | 46 | 7,619 | 不可变模型为主，3 个 Flutter 例外登记在门禁白名单 |
| `data` | 48 | 10,837 | SQLite/JSON/文件格式；`AppConfig` 是上帝对象 |
| `services` | 116 | 37,032 | 最大层，基础设施与业务域混居 |
| `modules` | 40 | 10,243 | 只有 task / dashboard 两个真模块 |
| `widgets` | 111 | 30,459 | 复用 UI，部分文件 1,000+ 行 |
| `screens` | 40 | 34,404 | 页面编排，最大单文件 3,300+ 行 |
| `composition` | 4 | 726 | 装配清单 + 依赖容器（已知折衷） |

### 1.2 运行时拓扑

```
主力端 Flutter  lib/main.dart → lib/app.dart → HomeShell
分身端 Flutter  lib/main_agent.dart → lib/services/agent/agent_runtime.dart
无头 daemon     agent/（纯 Dart，CLI/控制面/QuickJS）
云端            server/（Cloudflare Worker + Durable Object + D1）
```

主力端与分身端共享 `services/chat`、`BotCapabilities`、任务/应用服务；`agent/` 另有一套纯 Dart 实现，Flutter 侧只通过 `AgentDaemonBridge` 复用控制面客户端。这是“收敛中”的过渡态。

### 1.3 装配与依赖

```
main()  ──创建──> AppPaths / 日志 / 单例 / TaskScheduler / RemoteBotAgent / 自动化
   │
app.dart ──创建──> VaultSession(数据库/密码库/备份/托管文件夹) + UI 仓库
   │
AppScope(InheritedWidget) ──下发──> HomeShell
   │
HomeShell ──创建──> ChatService / ChatUsageService / JS 控制台 / 工作区 / 文件会话
   │
页面 ──显式参数 + AppScope.of + Service.instance 三种方式混用
```

全库 **29 个 `static instance`**，另有可重赋值的 `AppConfig.instance`；`AppScope.of` 仅 10 处，UI 层直接使用 `XxxService.instance` 39 处、`AppConfig.instance` 22 处。真正的隐式耦合来自单例，不是 InheritedWidget。

### 1.4 持久化清单

- SQLite：`do_builder.db`（SQLCipher，v7）、`diary_annotations.db`（v13，明文元数据库）、`library.db`（v3）、`music.db`（v3）、`tasks.db`（v3）、遗留 `album.db`（v1）。
- JSON：`config.json`、`backup_config.json` / `backup_state.json`、`auto_backup_state.json`、`project_groups.json`、`web_bookmarks.json`、`dashboard_rules.json`、`automation_tasks.json`、`bot_capabilities.json`、`bot_write_policy.json` 等 10+ 份。
- 文件树：`diary/`、`library/objects/`、`music_data/`、`vault_folders/`、`apps/installers/`。

## 2. 做得好的地方

1. **导航/页面“单一数据源 + 编译期穷尽”**：`core/nav_sections.dart` 一处定义 id/标题/图标/解锁/角标；`_buildSectionPage` 按 id 配对，新增 id 漏配编译失败；`test/nav_sections_test.dart` 守护。
2. **架构门禁真实生效**：`architecture_guard.dart` 检查分层方向、纯导出垫片、`modules/task` 纯度、`models`/`data` 的 Flutter 纯度；`architecture_gate_test.dart` 挂进 `check.ps1` / CI，基线只减不增。
3. **`modules/dashboard` 是 feature-first 样板**：domain/application/data/presentation 四层，卡片/数据源/规则与 Widget 分离，`composition/dashboard_catalog.dart` 做 id 唯一性、指标前缀、数据源存在性校验。
4. **安全分层有真实内容**：SQLCipher 主库、DPAPI/钥匙串、`VaultKeyGuard`、写操作确认策略、QuickJS 宿主 API 白名单、应用调用 argv 列表化。能力授权集中在 `BotCapabilities` 的单一动作表与 `_isEnabled` 闸门。
5. **可测试性设计自觉**：时钟、Git runner、HTTP client、进程启动、文件系统均有注入点；聊天用真实假 Worker 的 WebSocket 测试；备份拆分配置/传输/回收站/快照并各有单测；`agent/` 有独立 CI job。

## 3. 问题清单

状态：`待修` / `修复中` / `已修` / `部分修复` / `延后`。

| ID | 级别 | 问题 | 状态 |
| --- | --- | --- | --- |
| P0-1 | P0 | 恢复把“列目录失败”当“没有数据”，随后整体替换数据目录 | 已修 |
| P0-2 | P0 | 备份无批次提交点，覆盖旧版是“先删后传” | 已修 |
| P1-1 | P1 | 切数据目录只重绑一半，后台服务仍指向旧目录 | 已修 |
| P1-2 | P1 | 启动期串行阻塞（含无超时 WS）+ 错误边界挂得太晚 | 已修 |
| P1-3 | P1 | 日记 DB→文件迁移无完成标记，已删除日记会复活 | 已修 |
| P1-4 | P1 | `IndexedStack` 全量挂载 + 隐藏页真实副作用（Git/HTTP/申领终端） | 已修 |
| P1-5 | P1 | `alwaysConfirm` 被服务端 approval 绕过；分身 `forceAll` 连 sensitive 一起开 | 已修 |
| P1-6 | P1 | 三套调度器并存；`TaskScheduler` 串行 await 无超时，慢刷新拖住提醒 | 已修 |
| P1-7 | P1 | 数据迁移策略不统一，主库 `onUpgrade` 实际是“重跑建表” | 已修 |
| P1-8 | P1 | 切目录先写配置后切换，失败不回滚；复制时库还开着 | 已修 |
| P2-1 | P2 | 备份大文件全量读入内存，哈希/加密/密钥派生都在 UI isolate | 待修 |
| P2-2 | P2 | 日志每条同步 `flush` 写盘，且无脱敏 | 待修 |
| P2-3 | P2 | 协议三处定义、插件扩展点四处维护 | 待修 |
| P2-4 | P2 | `architecture.md` 的 SQLCipher 描述与实现不一致 | 已修 |
| P2-5 | P2 | `AppDependencies` 有从未接线的字段；build 内 `new` 服务 | 待修 |
| P2-6 | P2 | 无 `integration_test`；`DoBuilderApp` 零覆盖；`app_flow` 卡死根因未定位 | 待修 |
| P2-7 | P2 | 无取消令牌，备份/恢复/扫描不可中断 | 待修 |
| P2-8 | P2 | 备份缺少批次 manifest，无法判断一次备份是否完整 | 待修 |

## 4. 关键问题说明

### P0-1 恢复静默丢类别（已修）

- 原来：`restore_service.dart:614-636` 对 `music_data/`、`album/`、`library/`、`vault_folders/`、`apps/`、根目录的列举全部 `catchError((_) => [])`；`447-475` 恢复时把旧目录改名、新目录顶上、再递归删除旧目录。
- 影响：一次网络抖动/权限错误导致 `vault_folders/` 列举失败，确认框显示“0 个托管文件夹文件”，用户确认后旧目录被删，密文/对象/安装包可能永久丢失。
- 修复：去掉 `catchError`。两个 provider 对“目录不存在”本来就返回空列表（`local_directory_provider.dart:119-123`、`baidu_drive_client.dart:207-226` 的 `allowedErrors {-9}`），真正的列举失败必须中止恢复。

### P0-2 备份覆盖无原子性（已修）

- 原来：`backup_service.dart:1090-1124` 逐文件 `readAsBytes` → hash → 加密；`1127-1159` 覆盖旧版时普通文件先 `trash.deleteRemote(previous.remotePath)`，上传失败会留下“旧版已删、新版未到”的窗口；没有 manifest/批次提交标记。
- 修复：旧版统一 `moveToTrash`（不再硬删）；有旧版时新版本先传 `*.uploading-<batch>`，再 `movePath` 原子替换；失败把旧版从回收站移回并清理临时文件。批次 manifest 仍待做（P2-8）。

### P1-1 切数据目录漏绑（已修）

- 原来：`main.dart:180-217` 用启动路径构造 `DiaryRepository` / `MusicDatabase` / `DataQueryRegistry`；`221-245` 构造 `RemoteBotAgent`；`268` 设置 `automation.diaryContentReader`。`app.dart:361-390` 只更新提醒、注意力规则、书签、资料库和 UI 仓库。
- 影响：切换后 UI 用新目录，机器人仍用旧目录的凭据、工程清单、技能包、应用安装包和只读查询；`LlmTraceStore` / `BotCapabilitySettings` / `BotWritePolicy` 也继续读写旧目录。
- 修复：抽出 `buildDataQueryRegistry` / `buildRemoteBotAgent`，新增 `rebindRuntime(paths)`；切换成功后停止旧 `RemoteBotAgent`、重建数据查询/能力/机器人，并重新 `init` 三个目录绑定单例。

### P1-2 启动阻塞与错误边界（已修）

- 原来：`main.dart:57-377` 在 `runApp`（355）前串行 await 15+ 步；`await remoteBotAgent.start()`（247）→ `_tick()` → `ChatService.connect()` → `WebSocket.connect`（`chat_service.dart:441`，无超时）；`FlutterError.onError` 在 284，`runZonedGuarded` 只包 `runApp`。
- 修复：整个 `main()` 包 `runZonedGuarded`；`FlutterError.onError` / `PlatformDispatcher.onError` 提前到日志初始化后；`RemoteBotAgent.start` 的首次 `_tick` 8 秒超时后转后台重试。`ChatService.connect` 的通用超时仍待聊天域单独补（该文件正被其它会话修改，本次不碰）。

### P1-3 日记迁移复活（已修）

- 原来：`app.dart:258` 每次解锁调用 `migrateFromDatabase`；`data/diary_repository.dart:1233-1259` 只判断“文件不存在就导入”，从不删除 `diary_entries`、不写 marker。
- 修复：迁移循环结束后 `DROP TABLE IF EXISTS diary_entries`（失败只记 warn）；中断后下次继续，完成后不再扫描。

### P1-4 隐藏页副作用（已修）

- 原来：`screens/home_shell.dart:568-579` 每次 build 构造 12 个分区；`screens/projects_page.dart:164-171` `initState` 无条件 `_loadRecords()`；`screens/chat_page.dart:198-205` `initState` 无条件 `_bootstrap()`，`autoProvision` 默认 true（52），无凭据且配置了 Worker 时会自动申领终端（285-294）；`terminal_platforms_page.dart` 的 20 秒轮询也没有随分区停掉。
- 修复：`HomeShell` 维护 `_visitedSections`，未访问分区在 `IndexedStack` 里只放占位，首次点击才挂载；`TerminalPlatformsPage` 增加 `isActive`，切走时停 20 秒轮询、切回时补一次静默刷新。这样启动不再触发工程 Git 扫描、应用安装检测、聊天终端申领；已访问页面的 State 仍保活。
- 验证：新增 `test/app_flow/lazy_sections_test.dart`（未访问不挂载、首次点击才创建、已访问保持）；`test/terminal_platforms_page_test.dart` 增加“不可见不加载”。

### P1-5 安全不变量（已修）

- 原来：`remote_bot_agent.dart:1118-1122` 在 `task.approval` 非空时传入恒真确认器，绕过 `bot_write_policy.dart:55-63` 声明的 `alwaysConfirmActionIds`（`automation.run` / `project.push` / `app.invoke`）；`agent_runtime.dart:235` `forceAll: true` 使 `sensitive` 默认关闭的能力在分身端全部开启。
- 修复：`BotWritePolicy.canSkipLocalConfirm` 对 `alwaysConfirmActionIds` 恒为 false；`forceAll` 只放行非 sensitive，sensitive 仍按默认/显式覆盖。补了对应单测。

### P1-6 调度器（已修）

- 原来：`task_scheduler.dart` 1s tick、串行 await；`automation/task_scheduler.dart` 另起 30s；`auto_backup_scheduler.dart` 第三个 Timer；`reminder_service.dart` 未注入时自建 20s `TaskScheduler`；面板刷新慢会拖住提醒。
- 修复：`ScheduledJob` 增加 `record` / `concurrent`：定时扫描类任务不写任务中心，长任务与同轮其它任务并行；`AutoBackupScheduler` 与 `AutomationTaskScheduler` 在生产环境把轮询注册到 `TaskScheduler.instance`（未注入调度器时才保留独立 Timer，供单测直接调用 `checkDue`）；面板周期刷新改为 `concurrent`；分身端使用自己的单实例 `TaskScheduler`，提醒与自动化都注册到它，不再各起 Timer。

### P1-7 迁移框架（已修）

- 原来：`data/app_database.dart:196-202` `_onUpgrade` 无视 `oldVersion`，直接重跑 `createSchema`；连接还缓存在静态 `_instance` 里。
- 修复：主库引入 `AppDatabase.schemaVersion`，`onUpgrade` 按 `oldVersion+1..newVersion` 逐版本跑幂等迁移步骤，最后用 `createSchema` 兜底对账；新增 `onDowngrade`，数据版本高于应用版本时抛 `DatabaseVersionException`，解锁界面直接显示“请升级应用”；去掉静态连接缓存，连接生命周期完全归 `VaultSession`。

### P1-8 切目录顺序（已修）

- 原来：`screens/data_security_dialog.dart:222-242` 先 `writeDataDirectory`，再 `onDataDirectoryChanged`；`app.dart:361-367` 可能因未保存修改直接 return。`192-220` 复制目录发生在释放会话之前，SQLCipher / 资料库 / 提醒库 / 曲库的句柄还开着。
- 修复：回调改 `Future<bool>`，切换成功后才写配置；新增 `onPrepareDirectorySwitch`，在复制前 flush、锁箱、关闭资料库与曲库、暂停提醒库；复制失败时恢复提醒调度并提示重启。切换成功后 `rebindRuntime` 还会把日志、LLM 记录、能力开关、写策略重新绑到新目录。

### P2 摘要

- 备份大文件全量内存 + 无 isolate（`backup_service.dart:1090-1124`）。
- 日志每条 `writeAsStringSync(flush: true)`（`core/app_logger.dart:155-161`），无脱敏。
- 协议三处定义（`models/chat_models.dart`、`agent/lib/src/protocol.dart`、`server/src/room.ts`）；插件扩展点四处维护。
- `AppDependencies` 的 `gitStatusService` / `startupService` 从未接线；`HomeShell` build 内 `?? AppManagerService(...)`。
- 无 `integration_test`；`DoBuilderApp` 零覆盖；`app_flow` 卡死只做了“一文件一用例”止血。
- 无取消令牌；`CancelToken` 全库 0 命中。

## 5. 根因分析

### 5.1 作用域缺位

| 作用域 | 应拥有 | 现状 |
| --- | --- | --- |
| 进程级 | 日志、托盘、单实例、任务中心、`config.json` 根 | 单例，基本正确 |
| 数据目录级 | 日记/密码/资料库/曲库/元数据库、书签、提醒、工程、应用、只读查询 | 一半在 `main()` 局部变量，一半在单例，一半在 `AppScope` |
| 解锁会话级 | SQLCipher 连接、`PasswordRepository`、`BackupService`、托管文件夹、broker、查询执行器 | `VaultSession` 聚合得不错，但仍有静态旁路 |
| 页面级 | 工作区标签、文件会话、聊天连接、JS 控制台 | 集中在 `HomeShell`，靠 `late final` / `??=` 维持 |

### 5.2 组合根分裂

`main.dart`（约 450 行）、`app.dart`（约 480 行）、`HomeShell`（约 1.3k 行）、`AgentRuntime`（521 行）各自创建服务；启动顺序、错误边界、目录重绑没有统一契约。本次抽出 `rebindRuntime` 是朝统一走的一小步，还不是完整的 `AppContext`。

### 5.3 层优先

`modules/` 只占 7.5%，92.5% 的业务没有“模块公开接口/内部实现”边界，只有“同一个 services 目录”的物理边界。`bot_capabilities.dart` 2,425 行、import 覆盖 7 个域是最典型的症状。

### 5.4 门禁只挡方向

`architecture_guard` 按层号检查，横向域依赖、`services` 里的 `material.dart`、单文件体量都不在规则内。

## 6. 修复计划

### Phase 0（本次）

- [x] P0-1 恢复：去掉 `catchError`，列举失败即中止。
- [x] P0-2 备份：临时文件 + 旧版进回收站 + `movePath` 替换 + 失败回滚。
- [x] P1-1 数据目录：`rebindRuntime` + 三个目录绑定单例重新 `init`。
- [x] P1-2 启动：whole-main zone + 错误处理前置 + 远程代理首次 tick 超时。
- [x] P1-3 日记迁移：完成后 `DROP TABLE diary_entries`。
- [x] P1-5 安全：`alwaysConfirm` 不可跳过；`forceAll` 保留 sensitive 例外。
- [x] P1-8：成功后再写配置；复制前释放 SQLCipher/资料库/提醒/曲库句柄。
- [x] P1-6（部分）：per-job 超时；调度器收敛仍待 Phase 1。
- [x] P1-7：主库按版本迁移、降级显式报错，连接归 VaultSession。
- [x] P1-4：未访问分区懒挂载 + 终端页轮询随激活状态启停。
- [x] P2-4 文档：修正 SQLCipher 描述。

### Phase 1（1–2 月，立骨架）

1. 引入 `AppContext` / `ProcessScope` / `DataRootScope` / `VaultScope`，统一组合根，删除可变 `AppConfig.instance`。
2. `HomeShell` 拆 `NavigationController` / `WorkspaceTabsController` / `GlobalEntryPoints` / `ShellLayout`；页面计时器统一按激活状态门控（懒挂载已完成）。
3. 拆 5 个 2,000+ 行文件（chat_page / diary_page / bot_capabilities / chat_service / music_player_page），单文件上限 1,500 行并登记例外。
4. 门禁加规则：`services/**` 禁 `material.dart` / `app_feedback.dart`；域间 import 白名单；单文件行数上限。

### Phase 2（季度，迁模块）

1. chat / backup / diary / library 按 `modules/dashboard` 样板迁入 `modules/<domain>/`（先 application，再 data，presentation 暂留 screens）。
2. agent / satellite 收敛；协议共享 schema 或契约测试。
3. 补 `integration_test`：解锁 → 新建日记 → 备份 → 修改 → 恢复；切目录；备份中退出/取消。
4. 备份 manifest + 流式加密/上传 + 取消令牌。

## 7. 修复记录（2026-12-12 Phase 0）

| 项 | 改动 | 验证 |
| --- | --- | --- |
| P0-1 恢复 | [restore_service.dart](../lib/services/backup/restore_service.dart)：去掉 6 处 `catchError`，任何目录列举失败都中止恢复；两个 provider 对“目录不存在”本就返回空列表 | `restore_service_test.dart` 全绿（含缺目录、缺类别） |
| P0-2 备份 | [backup_service.dart](../lib/services/backup/backup_service.dart)、[backup_trash.dart](../lib/services/backup/backup_trash.dart)：旧版统一进回收站；新版本先传 `*.uploading-<batch>`，再 `movePath` 原子替换；失败把旧版从回收站移回并清理临时文件 | `backup_service_test.dart` 新增“上传失败回滚”；原有移动失败/同名孤儿用例通过 |
| P1-1 数据目录 | [main.dart](../lib/main.dart)：抽出 `buildDataQueryRegistry` / `buildRemoteBotAgent`，新增 `rebindRuntime`；[app.dart](../lib/app.dart) 在切换成功后调用；三个目录绑定单例重新 `init` | 编译 + 全量测试；切换路径无直接 widget 测试（见 P2-6） |
| P1-2 启动 | [main.dart](../lib/main.dart)：`main()` 整体包 `runZonedGuarded`，错误处理在日志初始化后立即挂载；[remote_bot_agent.dart](../lib/services/chat/remote_bot_agent.dart)：首次 tick 8 秒超时后转后台重试 | `flutter analyze` 0 issue；启动路径由现有 app_flow 覆盖 |
| P1-3 日记迁移 | [diary_repository.dart](../lib/data/diary_repository.dart)：迁移完成后 `DROP TABLE IF EXISTS diary_entries`，失败只记 warn | `diary_repository_test.dart` 新增“删除后不复活 / 旧表已删”断言 |
| P1-4 懒挂载 | [home_shell.dart](../lib/screens/home_shell.dart)：`_visitedSections` 控制未访问分区只放占位；[terminal_platforms_page.dart](../lib/screens/terminal_platforms_page.dart)：`isActive` 控制 20 秒轮询 | 新增 `test/app_flow/lazy_sections_test.dart`；终端页新增可见性用例 |
| P1-5 安全 | [bot_write_policy.dart](../lib/services/chat/bot_write_policy.dart) 新增 `canSkipLocalConfirm`；[remote_bot_agent.dart](../lib/services/chat/remote_bot_agent.dart) 对 `alwaysConfirmActionIds` 永不走恒真确认器；[bot_capability_settings.dart](../lib/services/chat/bot_capability_settings.dart) 的 `forceAll` 只放行非 sensitive | `bot_write_policy_test.dart`、`bot_capability_settings_test.dart`、`agent_runtime_test.dart` 新增/更新用例 |
| P1-6 调度器 | [task_scheduler.dart](../lib/modules/task/scheduler/task_scheduler.dart)、[scheduled_job.dart](../lib/modules/task/scheduler/scheduled_job.dart)：`record` / `concurrent`；[auto_backup_scheduler.dart](../lib/services/backup/auto_backup_scheduler.dart)、[automation/task_scheduler.dart](../lib/services/automation/task_scheduler.dart) 注册到通用调度器；面板刷新并发 | `task_scheduler_test` 新增“长任务不阻塞 + record=false”；调度相关 30 个用例通过 |
| P1-7 主库迁移 | [app_database.dart](../lib/data/app_database.dart)：`schemaVersion` 常量、逐版本幂等迁移、`onDowngrade` 抛 `DatabaseVersionException`；去掉静态连接缓存 | 新增 `app_database_test.dart` 降级用例；原有升级/迁移用例通过 |
| P1-8 切目录顺序 | [data_security_dialog.dart](../lib/screens/data_security_dialog.dart)、[app_scope.dart](../lib/composition/app_scope.dart)：回调改 `Future<bool>`，新增 `onPrepareDirectorySwitch`；[app.dart](../lib/app.dart) 复制前锁箱并关闭资料库/曲库/提醒库；失败恢复提醒 | 编译 + 全量测试；新增 `test/music_library_shared_test.dart` |
| P2-4 文档 | [architecture.md](architecture.md)：把 `diary_annotations.db` 从 SQLCipher 描述改为“明文元数据库，随备份加密” | 文档审查 |

**验证**：

```
dart format lib test          # 0 changed
flutter analyze               # No issues found
flutter test                  # 1690 passed / 3 skipped（默认并发）
dart run tool/check_architecture.dart
```

> 默认并发下的「remote_bot 用例偶发超时」已定位并修掉（`0796046`）：真实 socket 收尾
> 与 Windows 临时目录删除有毫秒级竞争，清理改为 `test/support/temp_dir.dart` 里的
> `deleteTempDirectory()` 重试。同类「先关库再删目录」的用例已统一改用该 helper，
> 不再需要 `--concurrency=2` 兜底。

**仍余（P2）**：

- P2-1 备份大文件流式/isolate、P2-2 日志异步与脱敏、P2-3 协议/扩展点收敛、P2-5 死字段、P2-6 E2E、P2-7 取消令牌、P2-8 备份 manifest。
