# doc/ 文档索引

本目录的文档清单。新增文档请在此登记一行（名称 → 一句话内容 → 状态）。

## 索引

| 文档 | 内容 | 状态 |
| --- | --- | --- |
| [architecture.md](./architecture.md) | 架构与分层：数据模型、页面职责、质量门禁；分身定位（分布式远端执行器） | 现行 |
| [dashboard-module-plan.md](./dashboard-module-plan.md) | 大盘模块重构方案：提醒 + 实时面板、任务基础层、采集/整理/汇总与分阶段实施 | 已实施（后续演进见 data-dashboard-plan.md） |
| [data-dashboard-plan.md](./data-dashboard-plan.md) | 数据大盘改造方案：插件贡献、通用指标卡片、顶部独立选择、条件规则与统一投递 | 已实施（P0–P4 主体落地） |
| [ui-conventions.md](./ui-conventions.md) | UI / 文案 / 交互规范：token 用法、术语表、按钮动词表、交互约定 | 现行 |
| [reminder-center-inbox-redesign.md](./reminder-center-inbox-redesign.md) | 提醒中心收件箱式列表重排：统一触发器（时间/投递/条件）、与千里眼观测层契约（含 V0 指标新鲜度）、状态与排序、来源目录、每条方式与分期验收 | P0–P3、P4 来源左栏与千里眼 V0 已实施（2026-12-20）；`createdBy`、指标类型 V1 待做 |
| [vision-observation-plan.md](./vision-observation-plan.md) | 千里眼观测层方案：观测点/指标/规则模型、日历周期与法定工作日、常驻调度、账号结果缓存、桌面主终端唯一执行、日历内核与共享月网格 | P0–P2 已实施（2026-12-21）；P3/P4 未实施 |
| [engineering-module.md](./engineering-module.md) | 工程模块：工程记录、能力清单、Git 状态与全流程边界 | 现行 |
| [engineering-module-review.md](./engineering-module-review.md) | 工程模块审查：对照全流程定位的现状、缺口与路线 | 现行 |
| [project-group-workspace-plan.md](./project-group-workspace-plan.md) | 工程分组工作区：稳定分组 ID、会话绑定分组、分身整组查询/下载与任务范围快照 | 第一、二阶段已实施；第三、四阶段待排期 |
| [project-memory-plan.md](./project-memory-plan.md) | 工程记忆：本地分工程存储、账号级 R2 同步（D1 索引）、条目级 LWW、无 LLM 规则提炼与分阶段 | P0–P2 已实施（2026-12-24）；聊天注入与 P3 未做 |
| [ui-consistency-todo.md](./ui-consistency-todo.md) | UI / 文案 / 交互一致性审查与分级待办清单 | 现行（C0–C3 与门禁已落地，剩 P2 六项，见其 §6 续作指引） |
| [optimization-backlog.md](./optimization-backlog.md) | 优化待办（Backlog）：按 P0–P3 记录可选优化 | 现行 |
| [automation-task-api.md](./automation-task-api.md) | 自动化任务：能力层与权限模型（宿主 API、SSRF 策略、错误码） | 现行 |
| [vault-basis.md](./vault-basis.md) | 保险箱「依据」模型：界面名称的唯一来源 | 现行 |
| [library-plan.md](./library-plan.md) | 资料库（相册分组 + 云盘 + 日记引用）实施方案：统一对象库、相册/云盘互斥、双「日记附件」系统分组、备份迁移 | 历史（分类模型已被 library-buckets-plan.md 取代） |
| [library-folders-plan.md](./library-folders-plan.md) | 日记云盘文件夹树：内置相册/云盘、带类型的嵌套文件夹、单归属与日记附件智能视图 | 历史（分类模型已被 library-buckets-plan.md 取代） |
| [library-buckets-plan.md](./library-buckets-plan.md) | 资料库分类重整：四桶（相册/视频库/文档库/其他附件）+ 全局后缀规则表 + 跨桶共享文件夹 + 日记引用实时镜头，含 v3 迁移与验收 | 已实施（2026-12-11，v3） |
| [web-auth-integration.md](./web-auth-integration.md) | 站点身份登录：LGroup 站点密钥、`/v1/sign` 端点与网站验签示例 | 现行 |
| [site-identity-app-integration.md](./site-identity-app-integration.md) | 站点身份 · 本机应用接入：端点文件自动发现、令牌鉴权、注册即发公钥，桌面软件免填地址与端口 | 现行 |
| [vault-folders-plan.md](./vault-folders-plan.md) | 保险箱托管文件夹实施方案 | 方案 |
| [diary-segment-model.md](./diary-segment-model.md) | 日记概念模型重整方案（含 Segment 碎片模型） | 草案 |
| [diary-tags.md](./diary-tags.md) | 日记标签模型与一致性约定 | 现行 |
| [diary-topic-progress-model.md](./diary-topic-progress-model.md) | 主题（Topic）与进展模型重构方案 | 草案（承载方式已由 diary-topic-entity.md 取代） |
| [diary-topic-entity.md](./diary-topic-entity.md) | 主题回归数据库实体：DDL、迁移、分阶段清单 | 现行（P1–P7 已实施） |
| [chat-read-receipt-plan.md](./chat-read-receipt-plan.md) | 终端聊天室消息「已读回执」实施方案：帧协议、DO `reads` 表、服务端/客户端改动点、P0/P1 | 方案 |
| [chat-bot-design.md](./chat-bot-design.md) | 终端聊天室「智能机器人」设计方案：**客户端执行**（复用 app 已配置 LLM）+ LLM function calling 循环 + 服务端仅校验注入 bot 身份 + 帧协议 + 分阶段 | 方案 |
| [auth-manager-and-cloudflare-ops-plan.md](./auth-manager-and-cloudflare-ops-plan.md) | 授权管理器与 Cloudflare 运维能力实施方案 | 方案 |
| [cloudflare-deploy-checklist.md](./cloudflare-deploy-checklist.md) | Cloudflare 云端服务部署核对清单（手动） | 清单 |
| [pack-dart-migration-plan.md](./pack-dart-migration-plan.md) | 跨仓：InputStoryClient 打包脚本迁移到 Dart 的执行计划 | 计划 |
| [apps-capability-plan.md](./apps-capability-plan.md) | 应用能力化：invokeSpec 数据模型、受控调用、机器人与自动化接线、owner 运行选项与会话续接 | 现行（P0–P5 已实施） |
| [remote-assist-removal-plan.md](./remote-assist-removal-plan.md) | 远程协助插件下线：终端名额 extra 注册、应用受控调用、ID 正则统一与分阶段实施 | 已实施（P0–P4；本机测试受 MSVC 阻断待 CI 复跑） |
| [workbuddy-invoke-design.md](./workbuddy-invoke-design.md) | WorkBuddy 单应用调用设计稿（CLI 事实保留） | 已被 apps-capability-plan.md 取代 |
| [app-center-plan.md](./app-center-plan.md) | 应用中心：管理员公共应用、账号清单跟随、应用精确依赖、便携包存储与「应用中心唯一来源 + 离线快照」的统一目录 | 已实施（P0–P6，2026-12-19 收敛完成） |
| [topics-and-app-skills-design.md](./topics-and-app-skills-design.md) | 主题化对话派发：主终端放行、主题双轨与 LLM 改名、应用技能仓库、全异步回填、任务中心迁 SQLite 与保留策略 | 已实施（P0–P3） |
| [cloud-chat-dispatch-design.md](./cloud-chat-dispatch-design.md) | 云端聊天室：多终端任务分发与通讯通道——名额即机器人、可选聊天通道、主终端 LLM 解析与审批（含 2026-12-13 复核器/allow_write_auto）、平台支持矩阵、分阶段实施 | 实施完成（P1–P4 主体已落地；P0 复核器已补，全量门禁待复跑） |
| [cloud-platform-feasibility.md](./cloud-platform-feasibility.md) | 共享服务器 + 用户中心 + 插件市场 + 全员群聊可行性（v2）：D1–D5 五项待拍板决策、分模块可行性与风险、迁移路径与分阶段估时 | 分析稿（待决策，2026-12-13） |
| [account-server-feasibility.md](./account-server-feasibility.md) | 账号登录 + 服务端化 + 前端 IA 重组可行性（v1）：现状基线、三个必须先定的语义问题、Option A~C 对比 | 已被 cloud-platform-feasibility.md 取代 |
| [plugin-marketplace-plan.md](./plugin-marketplace-plan.md) | 插件市场改造：编译内置 → 远程安装（manifest + 声明式 UI），包格式与签名、权限边界、六步实施与验收 | 服务端 `market.ts` + 客户端 S1–S5 已实施（2026-12-13） |
| [manage-console-plan.md](./manage-console-plan.md) | 统一管理台：owner 登录、应用高级设置与插件市场/管理从主界面外迁、双进程共享本机状态（文件锁 + 热加载）、服务端 owner 会话鉴权 | 已实施 P0–P6（2026-12-21），P7 下线 admin_console 待验证 |
| [plugin-repo-convention.md](./plugin-repo-convention.md) | 插件仓库规则：GitHub 唯一源码/构建来源、tag 与 Release 资产、zip/.sha256 命名、平台矩阵与上线步骤 | 现行约定（2026-12-13） |
| [plugin-ui-spec.md](./plugin-ui-spec.md) | 插件声明式 UI 契约：manifest / ui.json / 组件白名单 / 绑定 / 动作 / 加载与兼容 | 现行（S1–S5 已实施） |
| [dashboard-card-size-contract.md](./dashboard-card-size-contract.md) | 数据看点卡片尺寸契约（240×140）：统一最小槽位、`env.sizeClass/minWidth/minHeight`、顶部 `+N` 收起、最小尺寸适配模板与自检清单 | 现行（2026-12-27） |
| [plugin-page-shell-spec.md](./plugin-page-shell-spec.md) | 插件主界面规范：最小视窗 360×480、`env.viewportClass/minWidth/minHeight`、统一页头（返回 + 重载 + Esc）、脚本页返回栈与自检清单 | 现行（2026-12-27） |
| [plugin-sdk.md](./plugin-sdk.md) | 插件 SDK：包契约 + Host API + 工具链；开发者心智模型、权限边界、SDK 资产与发布 | 现行（2026-12-19） |
| [plugin-capabilities.md](./plugin-capabilities.md) | 插件能力总览（能力地图）：能力域 → 插件入口/权限/第三方可用性/限制，权限语义、官方专属边界、不能做的事、定时/事件选型 | 现行（2026-12-27） |
| [plugin-agent-playbook.md](./plugin-agent-playbook.md) | 插件 Agent 开发手册：形态选择、任务配方（设置/定时/联网/文件/卡片/脚本多页）、开发闭环、发布前自检与排障速查 | 现行（2026-12-27） |
| [plugin-capability-review-plan.md](./plugin-capability-review-plan.md) | 插件网络与定时能力审查修复计划：出口注入统一、超时自洽、观测点引擎释放、header 校验、文档限额表 | 已实施（2026-12-24） |
| [plugin-script-ui.md](./plugin-script-ui.md) | 插件脚本 UI（Weex-lite）：`render=script`、`pluginUi.render`、节点格式、限额与 SQLite 试点 | 试点（2026-12-19） |
| [plugin-ui-optimization-todo.md](./plugin-ui-optimization-todo.md) | DSL 引擎待优化清单：交互原语 / 布局样式 / 动效 / 数据逻辑 / 动作运行时 / 无障碍，含证据、方案与分批计划 | 待办清单（2026-12-23 审查，未开始） |
| [plugin-host-api.generated.md](./plugin-host-api.generated.md) | 插件 Host API 目录：动作、参数、返回、权限、官方专属与超时（从 `plugin_core` 生成） | 生成物，勿手改 |
| [plugin-market-integration.md](./plugin-market-integration.md) | 市场服务端 ↔ 客户端整合：接口映射、manifest 字段适配、下载/解压/安装流程与待补安全项 | 现行（2026-12-13） |
| [native-plugin-feasibility.md](./native-plugin-feasibility.md) | 原生插件可行性：以音乐键盘为例，DLL/sidecar、远端编译、平台签名与 ABI | 已落地 sidecar（见 native-plugin-platform-adr.md） |
| [native-plugin-platform-adr.md](./native-plugin-platform-adr.md) | 原生插件平台 ADR：per-plugin sidecar、manifest native、签名、生命周期与回退 | 已接受（2026-12-22） |
| [host-component-adr.md](./host-component-adr.md) | 可选系统组件 ADR：component 分类、复用便携安装器、`media.*` 宿主动作、LGPL 许可证与分发 | 已接受（P0/P1 已实施） |
| [plugin-remoteization-matrix.md](./plugin-remoteization-matrix.md) | 15 个插件远端化矩阵：T1/T2/T3 能力分层、逐插件结论与分批估时 | 分析稿（2026-12-13） |
| [plugin-ui-runtime.md](./plugin-ui-runtime.md) | 插件 UI 运行时选型：HTML/WebView vs DSL/QuickJS，Weex 式渲染层与 JS 层分离 | 分析稿（DSL 路线已采用） |
| [terminal-management.md](./terminal-management.md) | 终端管理：终端平台是唯一入口、一台设备 = 一个名额 = 一个实例、席位账本 / 原子配额、状态到动作的对应表与配对码面板规则 | 现行（2026-12-14） |
| [pixel-avatar.md](./pixel-avatar.md) | 内置像素头像：资源、id 白名单、终端头像与账号头像两条链路、渲染与测试 | 现行（2026-12-14） |
| [headless-agent-design.md](./headless-agent-design.md) | 无头 Agent 子包：独立产物边界、CLI/凭据口令加密/协议帧、只读能力白名单、systemd 部署与当前限制（轮换推送已按新文档删除） | 历史背景（已被架构稿取代） |
| [headless-agent-architecture.md](./headless-agent-architecture.md) | 无头 Agent 目标架构：纯 Dart 核心 + CLI/Flutter 宿主、能力注册表与平台裁剪、控制面凭据、迁移阶段 P0–P6 | 设计稿（当前实现为 `agent/` 单包；拆分试做在 `refactor/agent-core` 分支） |
| [satellite-runtime-engine-plan.md](./satellite-runtime-engine-plan.md) | 分身运行时引擎：core-first（`agent/` 纯 Dart daemon）、QuickJS fs/exec/工程 API、去能力勾选、Linux 首发、审批与安全模型 | 计划中（P0–P2 与 P4 部分已实施） |
| [satellite-runtime-engine-handoff.md](./satellite-runtime-engine-handoff.md) | 分身运行时引擎交接：当前架构、已完成提交、验证结果、未完成项与下一步 | 交接（2026-12-11） |
| [agent-deploy.md](./agent-deploy.md) | 无头 Agent 部署：Linux systemd / macOS launchd、配对、doctor 自检、升级与吊销 | 现行 |
| [satellite-cli-first-consolidation.md](./satellite-cli-first-consolidation.md) | 分身 CLI 优先收敛：以 `serve` 为唯一执行内核、能力与 UI 控制台对齐、分阶段迁移与验收 | 方案（待评审） |
| [satellite-project-clone-plan.md](./satellite-project-clone-plan.md) | 分身「账号工程克隆」方案：`project.clone` 能力、落点 `~/DoBuilder/projects/<工程名>`、`bot_parse` 账号工程清单注入、复用 `projects_report` 刷新 presence 与 P0–P2 阶段 | P0/P1 已实施（2026-12-22）；P2 待做 |
| [agent-host-api.md](./agent-host-api.md) | 分身宿主 API：能力只在 agent 实现一次，聊天能力与运行时脚本共用注册表、平台/权限/风险元数据与读写规则 | 现行（2026-12-13，Phase 1） |
| [windows-agent-plan.md](./windows-agent-plan.md) | Windows 分身：控制面端点抽象（回环 TCP）、登录自启、平台上报单一真源、DPAPI/ACL、构建与 CI，P0–P6 阶段与验收 | 已开放（2026-12-20）；P0–P5 已实施，P6 真机/CI 回归待补 |
| [capability-module-plan.md](./capability-module-plan.md) | 能力模块：描述符/注册表/可用性/会话 + 文档生成，daemon、CLI、QuickJS 与 Flutter 共用同一份 spec | 现行（P0–P6 完成，含已列例外） |
| [builtin-module-sync-plan.md](./builtin-module-sync-plan.md) | 内置模块（提醒中心/任务中心/数据大盘）：写能力（本机停用/取消、不删记录）、`runOn` 触发范围、账号同步边界（任务定义/脚本纯本机，不同步也不进备份） | 实施中（2026-12-18 起，进度见 §8） |
| [capabilities.generated.md](./capabilities.generated.md) | 能力参考文档（由 `dobuilder-agent cap docs` 生成，勿手改） | 自动生成，CI `--check` 守漂移 |
| [chat-core-ipc-plan.md](./chat-core-ipc-plan.md) | 聊天内核下沉：抽 `chat_core` 纯 Dart 包、daemon 持有 `role=chat` 连接、UI 经控制面拿快照发命令、分阶段实施与回滚 | 方案（待评审） |
| [stand-in-design.md](./stand-in-design.md) | 替身（主终端临时控制面）：限时控制权租约、一次性码、`role=proxy` 连接、自带模型解析、Web 优先与安全边界 | 历史设计：已被 [multi-primary-terminal-plan.md](./multi-primary-terminal-plan.md) 的多主终端方案替代，替身入口与网页已下线 |
| [deskflow-lan-kvm-plan.md](./deskflow-lan-kvm-plan.md) | 局域网键鼠共享（Deskflow）：分身网格「被控」复选框单点控制、配置模板、契约与历史实施记录 | 2026-12-24 简化收敛已实施（旧面板/分身侧开关/主控被控菜单均已下线）；headless 无法预置 TLS 指纹，生成配置默认 `tlsEnabled=false` |

| [cli-first.md](./cli-first.md) | 主终端 CLI 优先：审查结论、本机控制端点与命令注册表、`lgctl` 协议/安全/退出码、日志与自检调试命令、域覆盖矩阵与补齐流程 | 现行（P0+P1 首版已实施，P2/P3 待接入） |
| [vault-cli-usage.md](./vault-cli-usage.md) | 保险箱 CLI 使用指南：登录+解锁+授权管理页签发令牌、`lgctl vault` 文件夹/密码凭据命令速查、错误码与安全注意 | 现行（2026-12-27） |
| [primary-hub-design.md](./primary-hub-design.md) | 主终端中心化（Primary Hub）：桌面主终端为唯一工作站与在线判定，Hub 为独立本地 daemon，承接智能对话/任务/审批/名册；云端降级为中继、临时投递缓存与可选备份；含配对信任、消息/附件存放、数据模型、协议与分期验收 | P0 契约与骨架已落地（2026-12-28）；存储方案 A、DO 中继、Hub daemon 已拍板，P1+ 待实施 |

## 约定

- 文档只记录**结论与约束**，实现细节以代码为准；行号引用过期时以代码为准重新核对。
- 审查类文档按「状态行 → 分级清单（带 `file:line`）→ 待拍板」三段式组织，便于逐条销账。
- 跨仓文档（`pack-dart-migration-plan.md`）不属于本仓交付物，落地时另计。
