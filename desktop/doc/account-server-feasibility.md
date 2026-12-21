# 登录 + 服务端化 + 前端信息架构重组：可行性分析

> **已被 [cloud-platform-feasibility.md](./cloud-platform-feasibility.md) 取代（2026-12-13）。**
> 四个产品决定确认后（共享服务器 / 云端管三类基础数据 / 插件市场 / 全员群聊 / 邮箱密码），
> 本文的 Option A~C 对比仍可参考，但范围、估时与结论以 v2 为准。

> 状态：分析稿（未动代码）｜2026-12-13
> 范围：给当前本地优先的 Flutter 桌面端加「用户登录」，把现有 Cloudflare Worker 从「单人终端中转」升级为「账号服务端」，并让应用/插件/工程按用户呈现；一级导航按新四组重排。
> 结论基于当前工作区（`main` 领先 origin 9 / 落后 1，`agent/` 有未提交改动），未拉取远端、未修改任何业务代码。

---

## 0. 一页结论

1. **技术上可行，而且底子比想象中好**：服务端已有 D1 + Durable Object + R2、终端/名额/配对/替身/聊天协议全套；客户端已有加密凭据存储（DPAPI / 钥匙串）、多数据目录切换与重绑、离线降级路径。缺的只是「账号」这一层，不需要推倒重来。
2. **但这是三件独立的事，风险相差一个数量级**，建议拆开排期，不要合成一个「大改造」：
   - **A. 账号登录**（新增一层管理面身份）：低风险，MVP 15~20 人日。
   - **B. 按用户的资源配置**（应用/插件/工程）：中风险，取决于「云端权威还是本地权威」，15~60 人日不等。
   - **C. 多租户服务端化**（每用户独立房间/终端/文件/替身）：高风险，服务端 18~26 人日，且会动到现网在线的设备与 DO 内历史数据。
   - **D. 前端信息架构重组**：低风险、可独立上线，1.5 人日（纯改名分组）/ 5~7.5 人日（含两个新页面）。
3. **需求与代码里三条既有产品约定正面冲突**，必须先做产品决策，否则做出来一定自相矛盾：
   - `doc/architecture.md` 与 `doc/cloud-ops-owner-plan.md` 明写「不做多租户、不开放用户注册；仍是一人多终端」；
   - `doc/ui-conventions.md:72` 明写「软件无用户体系，终端凭 ID+Token 接入」；
   - `doc/ui-conventions.md:79` 明写「群组/任务群不占一级导航」——而新架构里的「来组团」就是它。
4. **最大的技术风险不是写登录，而是三件事**：账号会话与保险箱主密码被搅在一起（本地数据被登录绑架）、房间命名空间切换导致现网设备集体掉线、DPAPI/钥匙串密文被「重建式迁移」覆盖导致凭据永久丢失。
5. **建议的目标形态**：账号只做「云上管理面 + 配置镜像」，本地仍是数据权威（Option B）；「来组团」若真是跨用户群聊，则它是独立的新子系统（成员 ACL / 邀请 / 权限），不要混进这次改造里。
6. **前端 IA 有一个硬约束**：15 个入口 + 4 个分组标题在默认 1280×760 窗口里放不下（可用约 617px，需要约 644px），而侧栏产品规则是「不折叠、所有分区始终可见」。这条必须先决策：接受滚动，还是做折叠/二级导航。

---

## 1. 现状基线（只列与本需求相关的事实）

### 1.1 身份：只有「终端」，没有「人」

| 事实 | 证据 |
| --- | --- |
| 终端 = 身份。`terminals` 表只有 `id / token_hash / label / display_name` 等，无 user 列 | `server/migrations/0001_init.sql` |
| 服务端没有 users / sessions / password 任何表（15 个迁移全查过） | `server/migrations/0001..0015` |
| `ADMIN_TOKEN` 是唯一根口令：认领/转移 owner、建/吊销终端、运维部署 | `server/src/auth.ts` `requireAdmin`、`server/src/owner.ts` |
| owner 是单行记录 `server_owner(id=1).terminal_id`，全局唯一 | `server/migrations/0005_server_owner.sql` |
| 房间是**客户端自选字符串**：`/ws?room=`，只有 `sanitizeRoom` 清洗字符，不校验归属；默认 `lobby` | `server/src/index.ts`、`server/src/shared.ts`、`packages/chat_core/lib/src/chat_models.dart:24` |
| 终端凭据**永不过期**：无 `expires_at`，只能靠轮换/吊销 | `server/src/auth.ts` |
| `POST /api/terminals` 在引导期**开放申领**（不需要任何口令） | `server/src/index.ts:86`、`lib/services/chat/terminal_provision_service.dart:63-68` |
| 客户端凭据落盘：`<数据目录>/chat/credentials.json`，DPAPI/钥匙串加密 | `lib/services/chat/chat_credentials_store.dart`、`lib/core/secret_protector.dart` |

### 1.2 数据：本地 JSON + SQLCipher，配置几乎都不在库里

| 数据 | 现在存哪 | 是否可跨机 |
| --- | --- | --- |
| 日记 / 音乐 / 资料库 / 备份 | 数据目录下文件 + 各库 | 否（靠备份搬运） |
| 保险箱 | SQLCipher `do_builder.db`，主密码解锁 | 否（且不该上云） |
| 应用 | **清单是代码常量**（`kManagedAppCatalog`，6 个）；用户配置 = 安装包归档 + 静默参数 + 运行选项，在 `<数据>/apps/config.json` | 元数据可，路径/检测结果不可 |
| 插件 | **编译进程序**（`PluginCatalog` 常量，无安装、无启用开关）；配置在根 `config.json` 的 `plugins.<id>`，`apiKey` 由 DPAPI/vault 保护 | 非密钥可，密钥不可 |
| 工程 | `recent_projects.json`：**绝对路径** + 名称 + 分组 + 别名 + 本机能力状态；能力清单在工程仓库内 `.dobuilder/capabilities.json` | 仅元数据可，路径不可 |
| 工程（服务端已有雏形） | 房间 DO 内 `projects` + `terminal_projects`：只收「名称 + 远程地址」，设备每次上报替换，无终端上报即删除 | 已是「派生视图」，不是用户配置 |

### 1.3 服务端已有的工程/会话骨架

- Durable Object `Room`：每房间一个实例，内置 SQLite 存 `messages / topics / projects / terminal_projects / device_bots / bot_tasks / reads / control_lease`（`server/src/room.ts` 初始化段）。
- 会话类表已有成熟范式可抄：`proxy_sessions`（只存 token_hash + 过期 + 撤销）、`proxy_claim_throttle`（限流）。
- 可复用工具：`sha256Hex`、`constantTimeEqual`、`randomHex`、`json/isRecord`、bearer 解析。
- **DO 内数据无法用 D1 SQL 迁移**：房间改名后旧 DO 里的历史消息不会跟过来，只能做搬运接口或接受历史留在旧房。

### 1.4 客户端启动：本地优先，没有任何登录门禁

- `main.dart` 启动链里唯一网络动作 `OwnerBootstrapService.ensureOwner()` 是 `unawaited`，失败不阻塞；`RemoteBotAgent.start()` 8 秒超时后转后台重试；`runApp` 不依赖网络。
- `app.dart` 的 `home` 直接是 `HomeShell`；保险箱是**按需解锁弹窗**，不是启动门禁。
- 已有现成降级：云端凭据四态 `CloudCredentialPhase.ready/mismatch/unreadable/needCredentials`（`lib/services/chat/cloud_credential_gate.dart`）、云端页 `_CloudPhase` 分支。
- 已有现成「整页登录/接入」范式：`AgentPairingView`（桌面）、`stand_in/lib/src/login_page.dart`（网页）；弹窗式输入范式：`VaultUnlockDialog`。

### 1.5 前端 IA：13 个分区、3 组、单一数据源

- `lib/core/nav_sections.dart` 是唯一真源；`home_shell._buildSectionPage` 用穷尽 switch 映射（加 id 不补分支编译不过）。
- 分组渲染在 `lib/widgets/app_sidebar.dart`：`ListView` 可滚动、**组标题不可折叠**（有测试锁死）；行高 34、组标题占 26、固定占位约 112px。
- 默认窗口 1280×760（客户区约 729），13 项 + 3 标题约 546px，**余量已不多**。
- 快捷键 `Ctrl+1~9` 按 `kNavSections` 顺序生成，`Ctrl+0` 固定最后一项；13 项时已有 3 项无键。

---

## 2. 需求拆解与三个必须先定的语义问题

你给的目标可以拆成四层，四层的可行性完全不同：

```
① 登录            —— 我是谁（账号会话）
② 服务端化        —— 数据在哪、谁拥有（租户边界）
③ 我的应用/插件/工程 —— 用户配置指什么（数据权威）
④ 前端 IA         —— 入口怎么摆（纯界面，可独立交付）
```

### 问题 1：登录之后，「看到自己的应用/插件/工程」到底是什么？

现有代码里这三种东西的性质完全不同：

- **应用**：清单是代码常量，用户能「配置」的只有安装包、静默参数、运行选项 → 上云只能同步**元数据**，装没装、路径在哪必须本机判断。
- **插件**：编译进程序，**没有启用开关**，只有配置项（间隔、apiKey、面板选择）→ 若产品要「用户自己配置的插件」，得先做出「插件启用/安装/分发」这个能力（现在根本不存在），那是另一个项目。
- **工程**：身份就是本机绝对路径。跨机同步必须引入稳定 ID（例如 remote URL 或生成的 `projectUid`）+ 本机路径映射，否则换机后云端清单全是「找不到」。

**必须先回答**：是「云端保存一份配置，换机登录后能恢复我的偏好」？还是「云端是权威，没网/没登录就用不了这些功能」？还是「云端提供应用/插件市场，用户订阅安装」？三者工作量差 3~5 倍。

### 问题 2：账号和保险箱是什么关系？

现在是两套完全不同的东西：

- **保险箱主密码**：SQLCipher 口令，决定能否解密本地数据；派生密钥 `vault:v1:` 只在本机进程内。
- **云端终端 token**：网络身份，DPAPI 加密落盘。
- 两者都没有「用户」概念。

加账号后**必须保持独立**：登录成功 ≠ 解锁保险箱；未登录 ≠ 本地不可用；托盘静默启动不能弹登录框。否则「没网就不能写日记」会直接摧毁这个产品。

### 问题 3：「来组团」是不是跨用户？

- 若是「同一个人的多台终端按主题聊天」：现有 `topics_page`（任务群）+ 服务端 `topics/topic_terminals` 已经是一半，缺的是成员权限（文档已注明「真正的进群权限 L1 尚未实现」）。
- 若是「不同终端用户之间」：这是**多用户社交**，需要成员 ACL、邀请、踢人、内容治理、举报，且与 `ui-conventions.md:72`「不是多人社交群聊」的定位相反——这是一个新产品，不是改造。

---

## 3. 三种目标形态对比

| | A. 账号只做管理面 | B. 账号 + 配置镜像（推荐） | C. 全云化多租户平台 |
| --- | --- | --- | --- |
| 登录用途 | 申领/轮换终端、配对、owner、订阅 | A + 同步应用/插件/工程**元数据** | B + 云端资源库、团队共享、跨用户群聊 |
| 数据权威 | 本地 | 本地权威，云端镜像（outbox + revision） | 云端 |
| 服务端改动 | users/sessions + 终端归属 | + 4 张用户资源表 + 同步接口 | + 房间命名空间 + 租户隔离 + 配额 + 计费 |
| 客户端改动 | 登录页 + 会话存储 + 401 刷新 | + 同步层（拉取/合并/冲突提示） | + 全量远端化，离线模式重做 |
| 离线可用 | 完整 | 完整（读到的是上次镜像） | 降级，体验受损 |
| 估时 | 15~20 人日 | +15~25 人日（按字段族同步） | +40 人日以上 |
| 风险 | 低 | 中（冲突/迁移/密钥边界） | 高（安全/费用/合规/现网迁移） |

**建议**：先 A，再 B；C 只做「来组团」需要的部分，且单独立项。

---

## 4. 分模块可行性

### 4.1 服务端（Cloudflare Worker）

可行，且不需要换技术栈；但「加 user_id」不是加点字段就完事，房间名才是真正的租户边界。

需要做的事：

1. **账号基座**：`users`、`sessions`（照抄 `proxy_sessions` 的 hash+过期+撤销）、`login_throttle`（照抄 `proxy_claim_throttle`）、`requireUser` 中间件、`/api/auth/*`。
2. **归属列**：`terminals`、`terminal_slots`、`pairing_codes`、`proxy_codes`、`proxy_sessions`、`usage_daily` 加 `user_id`，可空列 + 回填第一个用户，不重建表。
3. **房间命名空间**：`room` 改成服务端派生（`u_<userId>/<name>`），**不能再由客户端自选**；同时 R2 路径 `room/fileId` 必须加用户前缀，否则两个用户的 `lobby` 会撞目录。
4. **owner 多账号化**：`server_owner` 单行 → 每用户一条；`ADMIN_TOKEN` 保留为部署者应急后门，不再承担日常管理。
5. **用户资源表**：`user_apps / user_plugins / user_projects / user_settings`（JSON 列 + 服务端白名单校验，照抄 `slots.extra_json` 与 `device_bots.apps_json` 的清洗方式）。
6. **关闭开放申领**：`POST /api/terminals` 改成「session 或 owner 终端」二选一。

主要障碍与不确定点：

- **PBKDF2 在 Workers 的 CPU 预算**：10 万次迭代可能超限，必须实测；超了就降迭代次数 + 强口令 + 登录限流，或改用 OAuth 不存密码。
- **DO 内历史数据**：房间改名后旧 DO 里 `messages / bot_tasks / device_bots / projects` 不会自动跟过来；要么写一次性搬运接口（2~5 人日），要么接受「历史留在旧房」。
- **费用**：房间数从 1 变 N，DO 请求/存储按量计费；必须加「每用户房间数/消息量」配额，否则可被刷。
- **迁移当天在飞的配对码/替身码**：`pairing_codes.room`、`proxy_sessions.room` 必须同步改写或加别名期。

### 4.2 客户端（Flutter）

登录本身不难，难在「不破坏本地优先」和「不改坏已有的加密凭据」。

需要做的事：

1. **账号会话层**：`AccountSession` 模型 + `AccountStore`（复用 `SecretProtector` + `writeStringAtomically`）+ `AccountService`（登录/刷新/登出）+ 401 拦截重放。
2. **登录 UI**：整页式（抄 `AgentPairingView` / `stand_in/login_page.dart`）+ 设置页账号卡片；不做启动门禁。
3. **配置镜像层**：本地 JSON 仍是读写入口，新增 `remoteRevision / updatedAt / deviceId` 与 outbox；按字段族合并（别名/分组 = 用户维度 last-writer；安装包/运行选项 = 设备维度；密钥 = 永不同步）。
4. **工程稳定 ID**：`projectUid` + 本机路径映射表；否则换机后清单不可用。
5. **并发补课**：`apps/config.json` 目前是「读-改-写」且**没有写队列**（`recent_projects.json` 有），上云合并前必须先补串行化，否则会放大丢更新。

主要障碍：

- **凭据不可重建**：`SecretProtector` 明确「文件在但读不出绝不覆盖」；任何「清空重配/重建凭据」的方案都是数据丢失。账号数据必须新文件、新前缀、只读旧凭据。
- **密钥上云无意义**：`dpapi:v1:` 绑 Windows 账户、`vault:v1:` 绑保险箱密码，密文换机即废；明文上云违背现有约束。结论：密钥只做「本机保管」，最多做「账号级 E2EE 信封」（工作量另计）。
- **锁箱态拿不到云端配置**：登录了但没解锁 → 插件 Key、LLM Key、备份都不可用，UI 必须能解释这个状态。

### 4.3 分身 / 替身

- **分身（`agent/`）影响最小**：配对码换终端 token，`role=agent` 握手，不依赖 owner 在线；账号化只需在配对响应里带 `accountId`（可选字段），旧配置按「无账号」处理。
- **替身影响最大**：所有入口都硬绑 owner 终端（`requireOwner`），账号化后要变成「属于当前账号且是账号主终端」，且 `proxy_sessions` 要加 `user_id`；否则换账号不踢替身 = 越权。
- **配对码签发方要换**：现在必须 owner 终端签发；账号化后如果还这样，用户在新电脑登录账号却要回老机器生成码 = 死结。应改成「账号服务端签发为主，owner 终端签发为兼容」。

### 4.4 前端 IA

纯重组本身很便宜：`nav_sections.dart` 一个文件 + 15 个 `group:` 字段 + 2 个新 id，页面映射按 id、徽标按 id、解锁按 id，迁移成本接近 0。

但有三条硬约束：

1. **容量**：15 入口 + 4 组标题 ≈ 644px，默认窗口可用 ≈ 617px → **默认窗口就要滚动**，与「所有分区始终可见」冲突；且 `test/app_sidebar_test.dart` 写死了「760 一屏平铺、13 项」。
2. **快捷键**：`Ctrl+1~9` 顺序即键位，把「云端」从第 1 位挪到最后会让所有键位整体位移；15 项时 6 项无键。
3. **术语冲突**：新组名「云端」与既有「云端备份」撞名；「终端聊天室」从文档用词升为界面用词，与 `ui-conventions.md:71-72` 的现行规则相反；「八爪鱼」要替换全仓 9 处「到终端平台去」的指路文案。

映射结论：**8 项原样保留、5 项纯改名**（提醒工具/任务中心/数据看点/八爪鱼/终端聊天室）、**2 项要新页面**（来组团、智能大脑）。其中「智能大脑」是唯一需要从零做功能的：LLM 配置可以从设置页抽出来，但「主终端 agent 管理」全仓**没有任何 UI**。

---

## 5. 数据归属矩阵（Option B 的落地口径）

| 数据 | 云端权威 | 可同步字段 | 必须本机 | 备注 |
| --- | --- | --- | --- | --- |
| 账号资料 | ✅ | 邮箱、昵称、头像、订阅 | — | 新增 |
| 终端名额 | ✅ | 名称、平台、能力、审批模式 | 本机凭据文件 | 已有，加 user 维度 |
| 应用配置 | 本机权威 | 静默参数、运行选项、归档来源 | 安装包路径、检测结果、CLI 会话 id | 清单仍是代码常量 |
| 插件配置 | 本机权威 | 间隔、开关、非密钥参数 | apiKey（DPAPI/vault） | 现在没有启用开关 |
| 工程元数据 | 本机权威 | 别名、分组、顺序、remote URL、标签 | 绝对路径、能力状态、Git 指纹 | 需 `projectUid` |
| 日记/音乐/资料库/备份 | 本机 | —（本期不做） | 全部 | 备份是另一个通道 |
| 保险箱 | 本机 | — | 全部，永不上云 | 主密码不离开本机 |
| 聊天/主题 | ✅（服务端） | 全部 | 本地缓存 | 已有 |

---

## 6. 关键风险与对策

| # | 风险 | 影响 | 对策 |
| --- | --- | --- | --- |
| 1 | 账号与保险箱耦合 | 没网/未登录就不能用本地功能，产品定位崩 | 账号只做旁路状态；`HomeShell` 构建路径不读登录态；托盘启动不弹登录 |
| 2 | 凭据迁移覆盖 | DPAPI/钥匙串密文永久丢失，用户要重配所有终端 | 新文件新前缀；只读旧凭据；绝不「清空重建」；升级前自动备份凭据文件 |
| 3 | 房间改名 + 现网设备 | 全量设备 401 掉线；DO 历史留在旧房 | 服务端派生房间名 + 别名期 + 客户端灰度；历史搬运单独评估 |
| 4 | 多租户越权 | 任一查询漏 user 维度 = 水平越权（名额、用量、替身会话、R2 路径） | 统一 `requireUser`；所有列表接口强制 user 过滤；补「跨用户反向用例」测试 |
| 5 | 开放申领 + 永不过期 token | 知道地址就能注册终端；token 泄露永久有效 | 关闭开放申领；加过期/轮换；登录限流 + 审计 |
| 6 | 配置合并冲突 | 两端同时改同一份配置丢更新 | 本地写队列 + revision + 字段族合并；冲突给用户选，不静默覆盖 |
| 7 | 工程身份是绝对路径 | 换机后云端工程清单全不可用 | 引入 `projectUid`（remote URL 优先）+ 本机路径映射 + 「未找到」态 |
| 8 | 前端入口过载 | 侧栏首屏看不全，快捷键错位 | 先决策：滚动 / 折叠 / 二级导航；快捷键改成显式声明 |
| 9 | 来组团定位不清 | 做成半成品社交，或违反既有「非多人社交」约定 | 先定义「同一人跨终端」还是「跨用户」；后者单独立项 |
| 10 | ADMIN_TOKEN 后门 | 泄露 = 接管所有租户 | 只留部署者应急；日常管理走账号；轮换与审计 |

---

## 7. 建议路线（按依赖与风险排序）

### Phase 0：决策与验证（3~5 人日，不改产品代码）

- 写 ADR：数据权威（本机 vs 云端）、账号与保险箱边界、来组团定位、IA 折叠策略。
- 在 staging Worker 验证：PBKDF2 迭代上限、DO 数量与费用、登录限流。
- 产出「数据归属矩阵」（本文件 §5 作为初稿）。

### Phase 1：账号登录（管理面，15~20 人日）

- 服务端：users/sessions/throttle + `/api/auth/*` + 终端归属回填（**不动房间名**）。
- 客户端：账号会话存储 + 登录页 + 设置页账号卡片 + 401 刷新；本地功能零感知。
- 验收：老用户升级后不登录也能用全部本地功能；登录后能管理自己的终端；旧服务端（无 `/api/auth`）自动降级。

### Phase 2：配置镜像（15~25 人日）

- 服务端：4 张用户资源表 + `GET/PUT /api/me/*`。
- 客户端：本地权威 + outbox + revision；先做「工程元数据」，再做「应用/插件非密钥参数」。
- 验收：两台机器登录同一账号，能看到同一份工程别名/分组；安装包路径各自本机解析；密钥从不上云。

### Phase 3：多租户服务端化（18~26 人日，风险最高）

- 房间命名空间 + R2 前缀 + owner 多账号化 + 替身账号化 + 配额。
- 验收：两个账号互不可见；改名灰度期设备不掉线；跨账号越权用例全绿。

### Phase 4：前端 IA（可与 1~3 并行，1.5~7.5 人日）

- 先做 8 保留 + 5 改名 + 4 组重排（1.5 人日），同步术语表与测试。
- 再做「来组团」「智能大脑」两个页面；「智能大脑」的 agent 管理是新增功能，单独估 3~5 人日。

---

## 8. 工作量汇总（粗估，单人，不含测试维护）

| 工作包 | 人日 | 风险 |
| --- | --- | --- |
| 账号登录（服务端 + 客户端，MVP） | 15~20 | 低 |
| 配置镜像（工程元数据 → 应用/插件） | 15~25 | 中 |
| 多租户服务端化（含迁移与灰度） | 18~26 | 高 |
| 前端 IA 改名与分组 | 1.5 | 低 |
| 来组团页面（拆页 + 连接生命周期） | 1.5~2 | 中 |
| 智能大脑页面（LLM 配置抽取） | 2~3 | 中 |
| 智能大脑的 agent 管理（新功能） | 3~5 | 中高 |
| **合计（到 Option B + 新 IA，不含跨用户群聊）** | **约 60~85** | — |

这些数字是「有经验的人、一次做对」的量级；实际会受测试、迁移演练、灰度周期影响，建议按 1.5 倍排。

---

## 9. 待确认问题（回答后才能定方案）

1. **谁来托管**：所有用户共用 `chat.laizutuan.com` 这一个 Worker（SaaS），还是每个用户/团队自己部署一套？前者要做多租户、配额、滥用防护；后者登录只是「本部署的管理员账号」。
2. **应用/插件/工程上云的语义**：云上存的是「配置/偏好」，还是「资源本体」？插件是否需要变成可安装/可分发的（现在编译进程序，没有安装概念）？
3. **「来组团」是跨用户还是同一人跨终端**？是否要邀请、权限、内容治理？
4. **登录方式**：邮箱密码（需要邮件服务做验证/找回）、GitHub/Google OAuth（桌面走 loopback 或 device code）、还是「终端码 + 账号绑定」的轻量方式？
5. **老用户怎么归属**：现网已有终端/owner/替身会话，首登时自动归到第一个账号，还是要求手动认领？归属错了能否转移？
6. **离线策略**：未登录时本地功能是否完整可用（强烈建议是）；云端配置是「镜像」还是「权威」？
7. **IA 容量**：15 个入口接受「默认窗口需要滚动」吗？还是先做折叠/二级导航？「云端」组名是否改成「云端协作」以避免与「云端备份」撞名？
8. **智能大脑的范围**：「LLM 配置」只是把设置页搬出来，还是要做多模型/多 agent 编排？「主终端 agent 管理」管的是分身、设备助手，还是 LLM agent？

---

## 10. 附：本次审计覆盖的文件

服务端：`server/src/*.ts`（auth/owner/slots/index/room/standin/usage/artifacts/shared/platforms）、`server/migrations/0001..0015`、`server/wrangler.toml`、`server/README.md`。
客户端：`lib/main.dart`、`lib/app.dart`、`lib/core/nav_sections.dart`、`lib/widgets/app_sidebar.dart`、`lib/screens/home_shell.dart`、`lib/data/app_config.dart`、`lib/data/project_repository.dart`、`lib/services/apps/app_manager_service.dart`、`lib/services/chat/{terminal_provision_service,pairing_service,chat_credentials_store,cloud_credential_gate}.dart`、`lib/services/cloudflare/*`、`packages/app_core/lib/src/catalog.dart`、`packages/chat_core/lib/src/chat_models.dart`。
文档：`doc/architecture.md`、`doc/cloud-ops-owner-plan.md`、`doc/ui-conventions.md`、`doc/terminal-management.md`、`doc/cloud-presence.md`、`doc/stand-in-design.md`。
测试约束：`test/nav_sections_test.dart`、`test/app_sidebar_test.dart`、`test/agent_app_test.dart`、`test/quick_tool_navigation_test.dart`。
