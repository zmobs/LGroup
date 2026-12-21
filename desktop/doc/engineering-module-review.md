# 工程模块实现审查（2026-12-09）

**状态**：现行审查。范围是 `lib/` 下工程模块与相关文档；对照目标为「一个工程，从源码版本管理到构建、发布、部署的全流程辅助」。本轮已完成界面 / 文档改名（项目 → 工程），内部标识保持不变；未改动 Git 写操作与部署行为。

**结论**：当前实现是一套质量不错的「只读 Git 工作台 + 声明式脚本编排 + 只读部署验证」，但还不是全流程工具。距离目标主要差三块：**版本管理写操作**、**发布 / 部署动作与记录**、**运行前构建一致性**。另有三处应优先修的正确性问题：运行入口可打开旧产物、源码指纹漏掉未跟踪文件内容、能力状态写回存在并发覆盖。

## 1. 目标链路对照

| 阶段 | 已实现 | 关键代码 | 距目标的缺口 |
| --- | --- | --- | --- |
| 源码版本管理 | 只读查看状态 / 改动 / 差异 / 历史 / 单文件历史；设置 origin；推送；获取远端引用 | `services/git_status_service.dart` | 无暂存、提交、拉取、分支切换 / 合并、标签、回滚、冲突处理；`git pull` 明确不提供 |
| 构建 | 清单 v2 多环境；脚本执行；源码指纹缓存；产物通配符与历史；任务中心记录 | `services/project_capability_service.dart`、`services/quick_tools_service.dart` | 无构建依赖图 / 队列 / 并行控制；无环境晋级；无构建产物清单与可复现性校验 |
| 发布 | `publish` 能力执行工程自带脚本，脚本自行构建 + 上传 | `services/project_capability_service.dart:439-463` | 无版本号 / CHANGELOG / tag / release notes / 审批；发布结果只记时间，不记产物与版本 |
| 部署 | 只读对比线上 commit 与本地 HEAD；手动部署仅打开网页 | `services/remote_version_service.dart`、`models/project_capability.dart` | 无部署触发、回滚、部署历史、环境状态；依赖工程自己配 git hook |
| 全流程串联 | 四维状态各自展示，能力可单独执行 | `models/project_health.dart`、`screens/projects_page.dart` | 没有「一次发布」的状态机：构建 → 验证 → 发布 → 部署 → 回读，失败后停在哪一步没有统一记录 |

## 2. 现有实现的结构

- **列表页** `screens/projects_page.dart`：加载最近工程、分组、Git 状态、能力清单、构建就绪、线上版本对比、目录失效检查；负责推送 / 获取 / 别名 / 分组 / 能力菜单。
- **工作区** `screens/project_workspace.dart`：文件树、编辑器、更改、历史；能力面板是同一页面的切换视图。
- **能力编排** `services/project_capability_service.dart`：读 `.dobuilder/capabilities.json`，算就绪，按 `build / run / serve / open / publish` 执行；构建走 `QuickToolsService`，成功回写源码指纹。
- **状态投影** `models/project_health.dart`：代码 / 构建 / 部署 / 打开四维独立，卡片底色只由代码维度决定，目录失效压过一切。
- **持久化**：工程清单与别名 / 分组 / 能力状态在 `recent_projects.json`，分组顺序在 `project_groups.json`；工程自带的能力清单在工程内 `.dobuilder/capabilities.json`，本机状态不回写清单。

## 3. 做得好的地方

1. **边界清楚**：Git 写操作只开 `push` / `fetch` 两个显式例外，且有二次确认与失败提示；其余写操作交给外部工具。这个边界在 `doc/engineering-module.md` 写得很清楚，代码也没有偷偷越界。
2. **声明式真源**：能力清单属于工程、可提交、团队共享；本机指纹与执行时间单独存，避免团队成员互相覆盖。
3. **健康模型不归约**：代码、构建、部署各自判定、各自取色，不把「待构建」硬塞进 Git 状态；目录失效单独压过一切，排障时不会误读。
4. **可测试性**：Git 进程、HTTP、Shell、指纹都可注入；`commitMatches`、`lookupJsonField`、分组归并等纯函数有单测；`projects_page_test` 覆盖别名、分组、失效目录、推送、远端状态等主路径。
5. **脚本执行有基本防护**：脚本路径与参数拒绝引号 / 换行，Windows 下 `%` 转义，Git 远程地址拒绝以 `-` 开头；发布 / 构建都走 argv 列表而不是拼接 shell（`services/script_runner.dart:251-287`）。
6. **文档与门禁**：模块文档、UI 术语表、`tool/check.ps1`、UI 规范扫描器都在，改动有落点。

## 4. 分级问题清单

### P0 · 先修正确性

**P0-1 运行 / 打开可在源码变化后启动旧产物。**
卡片上的运行按钮按 `OpenHealth.ready` 置灰（`models/project_health.dart:448-476`、`widgets/project_card.dart:610-689`），但工作区能力面板的「运行」按钮始终可点（`widgets/project_capability_panel.dart:591-663`）；`execute` 对 `run` 直接走 `_openTarget`，解析到最新产物就打开，不会先构建（`services/project_capability_service.dart:246-264、339-355`）。影响：用户在面板里改完代码再点运行，可能运行的是上一次构建的 exe。建议先在面板复用同一套就绪门禁；若要「一键运行」，则显式先构建依赖环境，构建失败就不启动。

**已处理（2026-12-11，P0 第一步）**：运行许可改为只看产物是否存在；源码过期只作为提示，由运行能力的 `stale` 策略决定是否拦截（缺省 `warn` 允许运行上次构建，`block` 才置灰）。卡片与面板共用 `OpenEntry.fromCapability` 判定，不再出现「卡片灰、面板可点」。剩下的「先构建再运行 / 产物清单 / 指纹可信化」见 `doc/engineering-module.md` 的后续阶段。

**P0-2 源码指纹漏掉未跟踪文件的内容。**
指纹由 `HEAD + git status --porcelain + git diff HEAD` 组成（`services/source_fingerprint_service.dart:44-49、61-107`）。`git status` 只给未跟踪文件的路径，`git diff HEAD` 不包含未跟踪文件；因此「新增一个未跟踪文件后反复修改其内容」不会改变指纹，构建缓存会误判为「源码未变化」。建议把未跟踪文件的内容（或至少大小 + mtime + 内容哈希，设上限）纳入指纹；同时把 `diffLimit` 截断风险写进文档。

**已处理（2026-12-11，P1）**：指纹改为 `HEAD^{tree}` + `git status` + `git diff HEAD` + 未跟踪文件摘要（单文件 256 KB / 总预算 2 MB / 最多 500 个，超出退化为大小 + mtime；产物通配符对应的目录由服务层排除）；`diffLimit` 截断会写 warn 日志。另外补了「构建配置签名」与 `fingerprintVersion` 两个失效条件，旧基线升级后自动失效一次。

**P0-3 能力状态 / 工程记录存在读改写并发覆盖。**
`ProjectCapabilityService._recordState` 每次都是 `load → 修改 → replaceAll`（`services/project_capability_service.dart:540-575`），`ProjectRepository` 自身也没有串行化（`data/project_repository.dart:47-71、143-154`）。两个构建 / 发布几乎同时结束时，后写入的记录会覆盖前一个的指纹；用户同时「打开另一个工程」触发 `touch` 时也可能覆盖能力状态。影响：构建被误判为未完成、重复构建，极端情况下丢别名 / 分组更新。建议给仓储加进程内串行队列（或单一写入口 + 合并函数），不要在各调用点各自 load/modify/save。

**已处理（2026-12-11，P2）**：`ProjectRepository` 的 `touch` / 分组 / 别名 / 移除改为串行队列，新增 `updateCapabilityState` 做原子读改写；`ProjectCapabilityService._recordState` 不再自己 `load + replaceAll`。`replaceAll` 仍保留给导入与测试等批量写入口。

### P1 · 可靠性与性能

**P1-1 工程页在启动时就全量刷新并可能发网络请求。**
`ProjectsPage` 在 `initState` 立即 `_loadRecords`（`screens/projects_page.dart:165-171、525-547`），而主壳用 `IndexedStack` 一次性构建所有分区（`screens/home_shell.dart:547-557`）。结果是应用一启动、用户还没进工程页，就会对所有最近工程串行跑 Git 状态、读能力清单与指纹，并对配置了部署验证的工程发 HTTP 请求（`screens/projects_page.dart:269-303、310-355`）。影响：启动变慢、后台产生用户未预期的网络请求、N 个仓库时尤其明显。建议首次进入分区才初始化；把 `initState` 的数据加载挂到 `isActive` 首次为 true；远端对比延迟到列表可见后再跑。

**P1-2 构建退出码 0 但产物没更新时仍写成功基线。**
`_handleScriptSuccess` 会检查产物是否存在，但对「产物存在、时间戳早于本次运行」只写 warn，仍继续写指纹（`services/project_capability_service.dart:494-538`）。影响：脚本空跑但旧产物还在时，下一次会命中原指纹，永远不再真正构建。建议把「产物未在本次运行中更新」升级为失败（至少不写基线），或要求脚本显式声明可复用产物。

**P1-3 远端版本对比无并发上限，HTTP client 不关闭。**
列表加载后对每个启用部署验证的工程并发 `check`，用 `Future.wait` 一起等（`screens/projects_page.dart:310-355`）；`RemoteVersionService` 持有一个 `http.Client` 但没有 `dispose/close`（`services/remote_version_service.dart:88-100`）。影响：30 个工程就是 30 个并发请求，弱网时一起超时；长期运行会积累 client。建议加并发闸门（如 3～4 个）、复用 client 并在服务销毁时关闭、失败按退避重试。

**P1-4 每次能力状态变化都全量重算清单 + 就绪。**
构建完成会 `notifyListeners`，列表页收到后重新加载记录并 `_refreshCapabilities`（`screens/projects_page.dart:173-218、269-303`）；该函数对每个工程串行读清单、读指纹、扫产物。工程多时，一次构建完成会拖慢整个列表。建议按工程缓存清单（mtime / 内容 hash 失效），只重算变化的那一个；产物扫描也做短 TTL 缓存。

**P1-5 「运行 / 发布指向构建环境」的配置语义只兑现了一半。**
`run.environment` / `buildId` 用于解析产物与就绪（`models/project_capability.dart:100-107`、`services/project_capability_service.dart:229-239`），但 `run` 不会先构建（见 P0-1），`publish` 完全忽略 `buildId`，只跑自带脚本（`services/project_capability_service.dart:439-463`）。文档里「执行前会先按缓存门禁构建」与代码不一致。建议要么实现「依赖构建 + 缓存门禁」，要么把字段语义改成「仅用于选择产物 / 环境变量」并修文档。

**P1-6 同一能力没有运行去重。**
`QuickToolsService.runScript` 只负责启动进程，不检查同 `toolId` 是否已在运行（`services/quick_tools_service.dart:195-247`）；UI 的忙碌态依赖下一次监听刷新，双击有窗口期。影响：同一构建可能并发跑两份，写同一产物目录。建议在 `ProjectCapabilityService` 层按 `toolId` 加锁 / 拒绝并提示「正在执行」。

**P1-7 别名在反馈与任务标签里不一致。**
卡片和工作区用 `displayName`，但任务中心标签用目录名 `project.name`（`services/project_capability_service.dart:328`），推送 / 停止 / 执行提示也多用 `record.name`（`screens/projects_page.dart` 的 `_push`、`_stopCapability`、`_invokeCapability`）。影响：同一工程在列表叫别名、在任务里叫目录名，排查时对不上。建议统一走 `displayName`，任务标签保留目录名作为 detail。

**P1-8 常驻资源缺少统一释放。**
`ProjectCapabilityService._staticServers` 只增不减（`services/project_capability_service.dart:54`），类没有覆写 `dispose` 去停静态服务器 / 取消运行；能力面板自己 new 的 `RemoteVersionService` 也不关闭（`widgets/project_capability_panel.dart:56、167`）。主端页面常驻，影响有限；分身端组合根销毁时可能留下监听端口。建议服务实现 `dispose`，按 toolId 停止服务器并关闭 HTTP client。

### P2 · 体验与边界

**P2-1 分叉分支被显示成「待推送」。**
`CodeHealth.fromGitStatus` 的优先级是「冲突 > ahead > 无上游 > 脏 > 干净」（`models/project_health.dart:63-89`）。当本地既有 ahead 又有 behind（已分叉）时，状态仍是「待推送」，用户点推送会收到 non-fast-forward 失败。建议新增 `diverged` 态（红色 / 需要处理），或在摘要里明确「已分叉」。另外 `noUpstream` 态不显示改动数，没有远程的本地仓库看不到「有几处改动」。

**P2-2 推送后的部署回读只有一次 20 秒延迟。**
`_scheduleRemoteRecheck` 固定 20 秒后重查一次（`screens/projects_page.dart:1017-1031`）。git hook / CI 慢于 20 秒时，卡片会继续显示「本地超前」，用户以为部署失败。建议改为可配置的轮询（如 20s / 60s / 180s 三次）或在弹窗里提供「重新检查」。

**P2-3 部署验证只验证 commit，不验证产物与环境。**
只比 commit（`services/remote_version_service.dart:103-192`），不校验产物 hash、部署 URL 健康、环境变量版本；`dirty` 只作展示。对「发布」链路来说，这不足以证明线上跑的是这次构建的产物，只能证明源码版本一致。

**P2-4 工程内脚本的信任边界没有提示。**
工程清单来自仓库，构建 / 发布会在用户点击时执行仓库里的任意脚本（`services/script_runner.dart:125-219`）。参数注入防护做得不错，但首次打开一个陌生仓库并点构建时，没有任何「将执行该仓库脚本」的信任提示。建议首次执行某工程脚本前展示脚本路径并要求确认，或在能力面板固定显示「脚本来自工程仓库」。

**P2-5 历史与差异是固定上限。**
提交历史 100 条、单文件历史 50 条、diff 30 万字符（`services/git_status_service.dart:202、294、419`），没有分页 / 加载更多。大仓库排查久远提交时会受限，建议至少加「加载更多」。

## 5. 建议路线

**第 0 步（本轮已完成）**：界面与文档统一叫「工程」；内部标识、存储键、远程能力 id 全部不动，避免数据迁移与外部调用方破坏。

**第 1 步（一致性，低风险）**：
1. 面板运行 / 打开复用卡片就绪门禁；或实现「先构建再运行」。
2. 修 P0-2 指纹（未跟踪文件内容）、P0-3 写回串行化。
3. 启动懒加载、远端对比并发闸门、同能力运行去重。
4. 修 P1-2 产物时间戳判定，补服务 dispose。

**第 2 步（发布链路）**：
1. 发布版本模型：版本号 / tag / CHANGELOG / 产物清单，落到本机记录（建议单独表或 `release_history.json`，不塞进 `recent_projects.json`）。
2. 发布前检查：工作区干净、构建环境就绪、部署验证可达。
3. `publish` 支持「先构建指定环境 → 再跑发布脚本」，并在任务中心串成一条记录。
4. 部署动作：先支持「打开手动部署页 + 回读状态」的闭环，再评估 webhook / GitHub Actions / CLI 触发；必须保留二次确认与失败恢复。

**第 3 步（版本管理写操作，需单独拍板）**：
1. 最小集：暂存 / 取消暂存、提交（路径范围可选）、`pull --ff-only`、分支切换。
2. 每个动作都要有操作预览、失败恢复、冲突提示、操作后刷新；`git pull` 会改工作区，必须单独设计。
3. 如果决定继续只读，就把定位文案改成「源码版本管理辅助（查看 + 推送 / 获取）」，不要承诺完整版本管理。

**第 4 步（可观测性）**：
1. 部署历史（时间 / commit / 触发方式 / 结果 / 操作者）。
2. 每个构建环境的日志入口、产物大小 / hash / 生成时间。
3. 状态新鲜度：最后检查时间、失败原因、重试入口。

## 6. 待拍板

1. **Git 写操作是否进入本模块？** 若不进入，当前「只读 + 两个例外」应作为长期边界写死在文档里；若进入，先做提交与 `pull --ff-only`，还是直接上分支管理？
2. **发布 / 部署是否允许应用内触发？** 只打开 CI 页面，还是调用 webhook / CLI？凭据放哪里、如何审计？
3. **发布记录存哪里？** 继续挂在 `recent_projects.json`，还是单独 SQLite 表 / JSON 文件并设保留策略？
4. **工程脚本是否要首次信任确认？** 这会增加一次点击，但能挡住陌生仓库的脚本执行。
5. **「全流程」的完成定义**：是「应用内能完成」，还是「应用能编排外部工具完成」？两种定义对应的工作量差一个量级。

## 7. 本轮改名记录

- 界面：侧栏、列表页 / 工作区标题、卡片菜单、弹窗、空态、提示、机器人能力名称与描述、任务来源标签、备份 / 数据安全 / 分身页相关文案统一为「工程」。
- 文档：`doc/project-module.md` → `doc/engineering-module.md`；`AGENTS.md`、`README.md`、`doc/README.md`、`doc/architecture.md`、`doc/dual-artifact-design.md`、`doc/version-diff-plan.md`、`doc/pack-dart-migration-plan.md`、`doc/ui-consistency-todo.md` 的链接与模块称呼同步更新；术语表登记「工程」并注明内部名 `project` 不改。
- 保留不动：`ProjectRecord` / `ProjectsPage` / `ProjectCapabilityService` 等类名，`NavSectionId.projects`，`recent_projects.json`、`project_groups.json`、`.dobuilder/capabilities.json`，`DOBUILDER_PROJECT_ROOT`，`project.list` / `git.status` / `project.push` 能力 id，`TaskRecordSource.appBuild` 的 id。
- 保留「项目」的泛称：清理器的「清理项目」、应用运行选项的「项目目录」、应用痕迹的「项目快照 / 项目源码」、文档里「本项目」等，均不是本模块实体，未强改。

## 8. 本轮验证

- `dart format --output=none --set-exit-if-changed lib test`：568 个文件，0 changed。
- `flutter analyze`：No issues found。
- 工程相关用例：`nav_sections` / `app_sidebar` / `agent_app` / `projects_page` / `project_workspace` / `project_card_capabilities` / `project_health` / `ui_conventions_gate` 共 89 个，加清单 / 能力服务 / 仓储 / 分组 / 记录等 46 个单元用例，共 135 个全部通过；同批早前的 `bot_capabilities` 30 个也通过。
- 全量 `flutter test` 在当前工作区仍不绿，阻塞点都在本模块之外，本轮未改：
  - `bot_write_policy_dialog_test`：默认 `alwaysConfirm` 时动作区被隐藏，高风险动作用例找不到 tile；「恢复默认清掉策略」的 `pumpAndSettle` 超时。
  - `app_flow_test`：`_pumpApp` 在 ChatPage 自动申领终端（测试环境 HTTP 400）后 `pumpAndSettle` 超时，工程用例还没进入。
  - `terminal_slots_test`：期望 `term_primary`，实际为 null。
  - `diary_page_test`：标签工作区 `pumpAndSettle` 超时。
  这些失败与「工程」改名无直接关系；修完后应重跑全量门禁。
