# 主终端托管服务器：部署运维 + 唯一 Owner 方案

> 状态：P0、P1（轨道 B 控制面）已实施，P2 / P3 待推进
> 前置：`6f57309` 曾把「云端」收敛为纯 IM，删除了 Cloudflare API 客户端、状态面板与运维面板；
> 当时没有「分身」，服务器被拆成人工部署。现在有分身产物，需要重新引入**有限**的部署能力，
> 并借它建立**唯一主终端（owner）**，解决「两台 Windows 主力端谁说了算」的问题。

## 0. 一句话结论

主终端负责**控制面**（开通 / 更新 / 迁移 / 密钥 / 认领 owner），服务器仍跑在 Cloudflare
（Worker + Durable Object + D1 + R2）作为**数据面**。不做「主终端进程当服务器」。
主终端关机不影响服务；服务器通过 owner 记录明确「谁是主」，不再靠 `artifact + 心跳` 猜。

## 1. 目标与非目标

目标：

1. 主力端在「设置 → 云端服务」完成首次开通、日常更新、D1 迁移、健康检查。
2. 部署成功后在服务端登记 `owner_terminal_id`，此后再判定主/从一律以 owner 为准。
3. 第二台误装主力端的 Windows：能被明确识别为「非 owner」，不参与主终端语义。
4. 不依赖本机 Node（默认走预编译 bundle + REST API），Node/wrangler 仅作可选轨道。
5. Token 不明文落盘，破坏性操作二次确认，所有运维动作写审计日志。

非目标：

- 不做主终端进程内嵌服务器；不做多端数据同步 / 合并。
- 不做多租户、不开放用户注册；仍是「一人多终端」。
- 不做自动回滚 UI（Cloudflare 跨 DO 迁移不可回滚，最多提供版本查看 + 手动指引）。

## 2. Owner 模型（核心）

### 2.1 所有权怎么产生

1. 主终端第一次部署时生成 `ADMIN_TOKEN`，写入 Worker secret，并加密保存在本机。
2. 部署完成后，主终端用自己的终端凭据 + `ADMIN_TOKEN` 调
   `POST /api/owner/claim`：服务端把 `terminal_id` 写进新表 `server_owner`。
3. 只有持有 `ADMIN_TOKEN` 的一方才能认领 / 转移 owner；`/api/terminals` 仍是开放的，
   但「创建终端」不等于「是 owner」。

### 2.2 服务端判定规则

新增 `server/migrations/0005_server_owner.sql`：
```sql
CREATE TABLE IF NOT EXISTS server_owner (
  id           INTEGER PRIMARY KEY CHECK (id = 1),
  terminal_id  TEXT NOT NULL,
  claimed_at   INTEGER NOT NULL,
  updated_at   INTEGER NOT NULL
);
```

- `GET /api/owner`：返回 `{ ownerTerminalId | null }`，供客户端显示与降级判断。
- `POST /api/owner/claim`：需 `ADMIN_TOKEN` + 有效终端凭据；`id=1` 已存在且不是当前终端时
  拒绝（需走 transfer）。
- `POST /api/owner/transfer`：需 `ADMIN_TOKEN`，显式转移给另一终端。
- `pairState()`（`server/src/room.ts:2537`）：
  - owner 存在 → `primary` 只认 owner；`primaryExists` 按 owner 最近 30 天心跳。
  - owner 为空（老部署）→ 回退现有 `artifact = primary | ''` 逻辑，保持兼容。
- `pairOffer()`：owner 存在时，只允许 owner 终端生成配对码，其余返回 403。
- 可选（P2，默认关）：`device_bots` 注册时，若 `artifact=primary` 且不是 owner，
  标记 `kind=satellite` 或直接拒绝主终端语义，避免第二台 Windows 变成「伪主」。

### 2.3 派发授权：分身只接受主终端

分身长期在线、无人值守，是「主终端不在时被人下指令」的唯一入口。规则（已实施）：

1. **只认 owner**：`bot.kind === 'satellite'` 的结构化派发，`requester` 必须是
   `server_owner.terminal_id`，否则 403。设备端的「允许谁 @ 我」名单对分身不再生效。
2. **未认领即拒绝**：服务器还没有 owner 时，分派直接失败并提示先认领（不放行）。
3. **在场是结构性的**：派发请求由 owner 自己的已认证连接发出，所以「只认 owner」
   本身等价于「owner 在线才派发」。不额外查心跳，也不用心跳停服。
4. **投递前复核**：`claimPendingTasks()` 补发排队任务时，分身的任务再按 owner 校验一次，
   升级前由其他成员排下的任务会被作废（canceled），不会留到主终端离开后执行。
5. **客户端预检**：`ready` 下发 `ownerTerminalId`；非 owner 的终端在设备抽屉里看不到
   「派发」按钮，LLM 工具也会先返回拒绝原因，避免模型把「被拒」当成「已派发」。
   旧服务端不下发该字段时客户端不拦截，由服务端兜底（升级顺序无关）。
6. **不做**：心跳断链 → 暂停服务；自动开通 Worker；主终端离线租约。

### 2.4 自动认领与失效清理（已实施）

管理员口令只需要在设置页填写一次，之后不再需要单独点「认领主终端」：

1. 主终端启动时读取本机终端凭据与加密保存的管理员口令，先 `GET /api/owner`。
2. 本机已是 owner → 直接具备管理权，不再发口令。
3. 服务器**明确未认领** → 自动 `POST /api/owner/claim` 一次。
4. 已认领给其他终端 → 不抢占，保持非主终端。
5. 读不到、超时或旧部署没有接口 → 保持原状，下次启动再试，不把「读失败」当成空 owner。

设置页保存口令、部署成功后也会触发一次同样的核对。服务端在 owner 终端被吊销、
删除或解绑名额时清空 `server_owner`，避免自动核对一直指向失效终端。

## 3. 客户端界面

位置：`lib/screens/settings_page.dart` 的「云端服务」分区，新增「服务器部署与运维」卡片。
**不改**云端聊天页（保持纯 IM，符合 `6f57309` 的方向）。

卡片内容：

- 连接信息：Worker 地址（现有字段）、Account ID、资源名（worker / d1 / r2）。
- 凭据：Cloudflare API Token（`SecretProtector` 加密存 `config.json`，见 §5）。
- 状态：`/health`、`/api/version`（线上 commit）vs 本地 HEAD、owner 终端 id、是否已认领。
- 动作：
  - 首次开通（建 D1 → 迁移 → 建 R2 → 部署 → 写 ADMIN_TOKEN → 回写地址 → 申领终端 → 认领 owner）
  - 更新部署（复用资源，幂等）
  - 应用迁移（有新迁移时）
  - 测试连接 / 刷新状态
  - 高级：转移 owner、轮换 ADMIN_TOKEN（二次确认）
- 进行中状态与失败原因逐条展示（哪一步失败、可重试），写任务中心一条记录。

## 4. 部署轨道

| 轨道 | 做法 | 依赖 | 用途 |
| --- | --- | --- | --- |
| A（默认） | 用 `server/dist/worker.js` 预编译产物，走 Cloudflare REST API 上传 + 设置 bindings/secret | 无 Node | 开通与日常更新 |
| B（可选） | 本机 `wrangler`，经 `ScriptRunner.extraEnvironment` 注入 `CLOUDFLARE_API_TOKEN` | 本机 Node | 开发者手动部署 |

轨道 A 需要：

- `server/` 增加构建脚本（`npm run build:worker`），产出单文件 `dist/worker.js`；
- CI 校验 `dist/worker.js` 与 `server/src` 同步，避免产物漂移；
- REST API 侧要能创建/更新 script、D1、R2、secret 与 subdomain；
- 版本信息仍通过 `--var`/脚本注入等价机制写 `BUILD_COMMIT/BRANCH/TIME`。

轨道 B 已具备基础：`lib/services/script_runner.dart:133` 已支持 `extraEnvironment`，
旧方案担心的「Token 写临时 cmd 落盘」已可避免（`script_runner.dart:169-175`）。
`npm run deploy`（`server/scripts/deploy.mjs`）现成，可直接复用。

## 5. 凭据与安全

- 当前代码库**没有** `AuthManager`（`auth_json` 已下线，见 `test/app_database_test.dart:52`），
  因此不复用旧文档的授权管理器；改为：
  - Cloudflare API Token / ADMIN_TOKEN 用 `SecretProtector.protect` 加密后存 `config.json`
    的插件配置段（与 `AppConfig` 现有插件 `apiKey` 保护同一机制，见 `lib/data/app_config.dart:336`）；
  - 内存里只在执行动作时短暂明文，`toString`/日志一律脱敏。
- Cloudflare Token 必须是**最小权限 scoped token**（Workers Scripts/D1/R2 读写即可）。
- 删除库/桶、覆盖 secret、转移 owner：`showAppConfirm` 二次确认。
- 每次运维动作写 `AppLogger` 审计：动作、目标资源、结果，不含 token 值。

## 6. 改动清单

服务端：

| 文件 | 改动 |
| --- | --- |
| `server/migrations/0005_server_owner.sql` | 新增 owner 表 |
| `server/src/index.ts` | `/api/owner`、`/api/owner/claim`、`/api/owner/transfer`；`pairOffer` owner 校验 |
| `server/src/room.ts` | `pairState()` 优先 owner；可选非 owner primary 降级 |
| `server/scripts/build-worker.mjs` | 轨道 A 预编译产物 |
| `server/README.md` / `doc/cloudflare-deploy-checklist.md` | 同步 owner 与自动化说明 |

客户端：

| 文件 | 改动 |
| --- | --- |
| `lib/services/cloudflare/cloudflare_api_client.dart` | 重新引入：统一 REST 请求、退避、错误映射 |
| `lib/services/cloudflare/cloudflare_ops_service.dart` | 开通/更新/迁移/密钥/owner 认领编排 |
| `lib/services/cloudflare/cloudflare_settings.dart` | Account ID、资源名、Token 密文读写 |
| `lib/widgets/cloud_server_ops_card.dart` | 设置页运维卡片 |
| `lib/screens/settings_page.dart` | 挂载卡片，处理进行中/错误/确认 |
| `lib/services/chat/pairing_service.dart` | 读取 owner、区分「非 owner 不能生成配对串」 |

复用：`TerminalProvisionService`（申领终端）、`ChatCredentialsStore`（DPAPI 凭据）、
`PairingService`（状态读取）、`AppConfig`（加密配置）、`showAppConfirm`、`TaskCenterService`。

## 7. 分阶段

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| P0 Owner 落地（已完成） | 0005 迁移、owner 接口、`pairState`/`pairOffer` 以 owner 为准（空 owner 兼容旧逻辑）；客户端 `PairingState`/`PairingService` 读取 owner，配对卡片按 owner 限制 | 两台 Windows：先认领者成为唯一 primary；另一台生成配对串被拒 |
| P1 状态与部署（轨道 B，已完成控制面） | 设置页「服务器部署与运维」卡片：`CloudServerOpsService` 读 `/health`、`/api/version`、`/api/owner`；在本机 `server/` 跑 `npm run db:migrate:remote` / `npm run deploy`；凭据经 `SecretProtector` 加密存 `config.json`；一键认领 owner。因 `npm` 不是脚本文件路径，命令用 `Process.start` 直接拉起（未走 `ScriptRunner`） | 一台机器从零完成开通、更新、迁移；失败有明确步骤提示 |
| P2 轨道 A | 预编译 bundle + REST API，去 Node 依赖；加入 CI 漂移校验 | 无 Node 环境也能开通/更新 |
| P3 治理 | owner 转移、ADMIN_TOKEN 轮换、非 owner primary 自动降级、审计面板 | 转移/轮换有确认与审计；第二台 Windows 不再表现为主终端 |

## 8. 测试

- 服务端：owner claim 幂等、重复认领被拒、transfer 需 ADMIN_TOKEN、空 owner 回退旧逻辑、
  `pairOffer` 非 owner 返回 403。
- 客户端：API 客户端错误/退避（MockClient）、设置校验、Token 加密落盘与脱敏、
  开通失败定位到具体步骤、破坏性操作必须确认。
- 集成：同机跑主力端 + 分身端，完成开通 → 配对 → 派发任务；
  再起第二个主力端，验证被识别为非 owner。
- 质量门禁：`./tool/check.ps1`。

## 9. 风险与待定

| 风险 | 处理 |
| --- | --- |
| Cloudflare Token 高权限泄露 | 最小权限 token、加密存储、脱敏、审计、仅设置页可见 |
| 轨道 A 产物与源码漂移 | CI 构建/校验 `dist/worker.js`；发布前强制重新生成 |
| 旧部署无 owner | 空 owner 保持旧 `artifact` 逻辑；UI 提示「可认领」 |
| 回滚限制 | 不做自动回滚；只展示部署版本，附手动指引 |
| 首次开通中断（半成品资源） | 步骤幂等，重试从失败步骤继续；资源已存在则复用 |
| 认领错终端 | 提供 transfer（需 ADMIN_TOKEN + 二次确认） |

待定：

1. 轨道 A 是否需要在本仓库维护 `dist/worker.js`，还是发布时临时构建。
2. 非 owner 的 `artifact=primary` 默认「拒绝主语义」还是「仅告警」，需产品确认。
3. Cloudflare Token 的字段名与设置是否需要像旧方案一样可自定义。
