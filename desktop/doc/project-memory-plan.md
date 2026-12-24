# 工程记忆（Project Memory）方案 —— 账号同步 + R2 对象存储

> 状态：方案（2026-12-24）。桌面主终端为主，`../lg-server` 配合；分身 / 无头 worker 不参与。
>
> 一句话：**本地按工程分文件保存，登录后按账号同步到 R2 对象存储；服务端只做合并与索引，D1 存元数据。**

## 1. 目标与非目标

### 目标

1. 每个工程记住「用起来顺手」的东西：偏好（构建环境、运行方式、常用命令、约定）与操作步骤（先 build 再 run、部署入口、踩过的坑）。
2. 换台电脑登录同一账号、打开/下载同一个工程，能自动拿到这份记忆。
3. 没有大模型也能生成记忆（显式 + 规则提炼）；有模型时只是增强。
4. 多设备同时改不丢条目。

### 非目标

- **不备份工程代码**，不改变现有备份口径（`backup_scanner.dart` 不收工程目录与 `recent_projects.json`）。
- **不进无头 worker / 分身**：分身不持有用户数据（`agent_runtime.dart:91`），工程记忆属于「人」。
- **不新增智能代理槽位**：记忆是数据不是调度路由，复用 `LlmAgentId.chat` 即可（见 §8 备选）。
- **不存密钥**：与 `user_projects` 的 `config_json` 同口径，任何 token / 密码 / 路径都不入库。

## 2. 现状与可复用的东西

| 能力 | 位置 | 复用方式 |
| --- | --- | --- |
| 记忆条目 / 存储 | `core/app_kit/lib/data/agent_memory_store.dart` | 复用条目的 JSON 形状与写队列思路；改成按工程分文件、按条目带 `updatedAt/deviceId` |
| 注入 system prompt | `services/chat/agent_memory.dart` | 新增 `ProjectMemoryCompiler`，按 `project:<id>` 过滤，独立 token 预算 |
| 自动提炼 | `services/chat/agent_memory_distiller.dart` | 保留正则预筛与 JSON 数组协议；补 `derived`（规则）来源 |
| 显式记住 | `chat_bot_runner.dart` 的 `RememberTool` | 加 `scope=project:<id>` 参数 |
| 工程身份 | `services/projects/project_extension_sync.dart`、`services/chat/inventory_service.dart` | 按规范化远程地址 / 云端 `pj_xxx` 认工程 |
| 账号级同步范式 | `../lg-server/src/module_sync.ts` | 抄 LWW + 墓碑 + 上限 + 双鉴权；但**记录内容落 R2**，不落 D1 记录表 |
| R2 + D1 索引范式 | `../lg-server/src/artifacts.ts`、`migrations/0028_app_center.sql` | 对象放 R2、元数据与生命周期放 D1 |

关键事实：

- 服务端 `user_projects.id` 是 `pj_<uuid>`（`migrations/0018_inventory.sql:11`），是跨设备唯一身份；没有远程地址的工程 `cloneable=0`，也能有 id。
- 客户端已有 `/api/me/inventory` 拉账号工程清单（`inventory_service.dart:396`），记忆索引可以搭这趟车。
- 现有 `agent_memory.json` 是「每个 bot 一份记忆」，全局 100 条上限，**不适合多工程**，也不在备份里。

## 3. 存储设计

### 3.1 本地（主终端）

```
<数据目录>/agent_memory/projects/<projectId>.json      # projectId = pj_xxx
<数据目录>/agent_memory/projects/local-<hash>.json     # 未登录 / 无 remote，localOnly
```

```json
{
  "version": 1,
  "projectId": "pj_xxx",
  "remoteKey": "github.com/a/b",
  "revision": 12,
  "updatedAt": 1735000000000,
  "entries": [
    {
      "id": "pm_1735...",
      "kind": "preference",
      "text": "默认用 release 环境构建",
      "source": "explicit",
      "deviceId": "term_xxx",
      "platform": "windows",
      "createdAt": 1735000000000,
      "updatedAt": 1735000000000,
      "deleted": false
    }
  ]
}
```

- `kind`：`preference` / `step` / `fact`；`source`：`explicit` / `derived` / `llm`。
- `platform`：步骤类必须有，避免 Mac 的构建命令被 Windows 采用。
- 上限：单工程 100 条、单条 240 字、单文件 64 KiB；超限按 `updatedAt` 淘汰最旧。
- `localOnly` 工程（无 remote）照常可记，只是不参与同步。

### 3.2 云端（R2 + D1）

桶：**独立 R2 桶 `dobuilder-project-memory`**（binding `PROJECT_MEMORY`，已定），与 `FILES` / `ARTIFACTS` / `PLUGINS` 分开，单独配配额、生命周期与访问策略。

对象（唯一正文来源）：

```
memory/v1/<userId>/<projectId>.json
```

`customMetadata`：`revision` / `updatedAt` / `deviceId` / `bytes` / `sha256`。R2 对同键读写强一致，且 `PUT` 支持 `onlyIf: { etagMatches }` 条件写，用它做乐观锁。

D1 索引（只为列表、配额、GC，可重建）：

```sql
CREATE TABLE IF NOT EXISTS user_project_memory (
  user_id      TEXT NOT NULL,
  project_id   TEXT NOT NULL,
  revision     INTEGER NOT NULL DEFAULT 0,
  etag         TEXT NOT NULL DEFAULT '',
  bytes        INTEGER NOT NULL DEFAULT 0,
  updated_at   INTEGER NOT NULL DEFAULT 0,
  updated_by   TEXT NOT NULL DEFAULT '',
  deleted      INTEGER NOT NULL DEFAULT 0,
  deleted_at   INTEGER,
  PRIMARY KEY (user_id, project_id)
);
```

- 为什么要 D1 索引：`/api/me/inventory` 要知道「这个工程有没有记忆、多大」，配额与「账号删除工程」级联也要有个地方记账；纯 R2 list 每次翻前缀既慢又难分页。
- 索引写失败不回滚对象（下一轮对账按 R2 前缀重建），对象与索引不一致时以对象为准。

## 4. 同步协议

新增 `../lg-server/src/project_memory.ts`，`index.ts` 按 `/api/me/projects` 前缀分流（现有 `handleInventory` 里加分支，避免再抢一个顶级前缀）。鉴权复用 `module_sync.ts` 的 `resolveSyncUser`：账号 Bearer 或终端凭据都认。

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/me/projects/:id/memory` | 返回整份文档；支持 `If-None-Match` → 304 |
| PUT | `/api/me/projects/:id/memory` | 提交变更，服务端按条目合并后返回合并结果；带 `baseRevision` |
| DELETE | `/api/me/projects/:id/memory` | 整份删除（墓碑 30 天），用于「忘记这个工程」 |
| GET | `/api/me/inventory`（扩展） | `projects[]` 增加 `memory: { revision, updatedAt, bytes }` |

### 4.1 合并语义（条目级 LWW）

沿用 `module_sync.ts` 的口径：

- 同一 `id`：`updatedAt` 大者胜；相同时 `deviceId` 字典序大者胜；完全相同的重复提交幂等。
- 删除写墓碑（`deleted: true` + `updatedAt`），保留 30 天后清理，避免旧设备把删掉的记忆复活。
- 服务端读 R2 当前对象 → 解析 → 按 `id` 合并 → `PUT onlyIf etagMatches`；ETag 冲突最多重试 3 次，仍失败返回 409 与当前文档，由客户端合并后再提交。
- 每次成功写入 `revision + 1`，返回整份合并后的文档，客户端以它覆盖本地缓存（收敛）。

### 4.1.1 多终端并发（A 口径下的真实行为）

- **不同条目并发写**：不会丢，服务端按 `id` 合并后一起落盘。
- **同一条目并发改**：`updatedAt` 大的胜出，另一台的文本被覆盖（LWW 的固有代价）。界面上标注「该条最近由 <设备> 更新」，不做无提示的静默覆盖。
- **写-写竞态**：R2 条件写（ETag）只允许一个成功，另一个重读-合并-重写，最多 3 次；因此**传输层不会整份互相覆盖**。
- **时钟**：`updatedAt` 由客户端提供，服务端拒绝大于「服务器时间 + 5 分钟」的值，防止错误时钟长期压制他人写入；仍慢于真实时间的设备，其编辑可能按 LWW 落败（已知限制，写进文档而不是假装没有）。
- **冲突副本（可选，P3）**：同一条目被覆盖时，客户端可选择把败方文本另存为一条 `source=conflict` 的记忆，由用户手动合并。

### 4.2 请求体

```json
{
  "baseRevision": 12,
  "deviceId": "term_xxx",
  "entries": [
    { "id": "pm_...", "kind": "step", "text": "…", "source": "derived",
      "platform": "windows", "updatedAt": 1735000000000, "deleted": false }
  ]
}
```

服务端不再信任客户端带来的其它字段：`createdAt` 只在首次出现时保留，`source` 只允许枚举值。

### 4.3 限额与安全

- 单请求 ≤ 200 条；单工程对象 ≤ 64 KiB；单账号 ≤ 4 MiB（按索引求和，超限 413）。
- 条目文本做长度校验；拒绝包含绝对路径（`^[A-Za-z]:[\\/]`、`^/`、`^\\\\`）的文本，防止把本机目录带上云。
- 复用 `inventory.ts` 的 `SECRET_FIELD_PATTERN` 对 `text` 做一次敏感词扫描，命中即 400（宁可误杀，不落库）。
- 工程被账号移除（`user_projects.deleted_at`）时级联写记忆墓碑，30 天后删对象。

### 4.4 加密口径（已定：A 服务端托管密钥）

先澄清一个误解：**没有「跨端搜索」需求**。客户端本地始终持有全量明文，搜索、筛选、注入都在本地完成；服务端从不需要读内容。加密真正影响的只有「服务端合并 / 服务端校验」，不影响功能。

**已选 A：服务端托管密钥（at-rest 加密）**

- 对象 AES-256-GCM，密钥来自 Worker secret `MEMORY_SECRET`，与 `secrets.ts` 的 TOTP / agent key 同口径；R2 自身也有平台层加密，这里是应用层再加一层。
- 服务端能解密 → 保留 §4.1 条目级合并与 §4.3 的路径 / 敏感词校验。
- 零用户摩擦，多终端可后台静默同步；代价是平台侧（持有 `MEMORY_SECRET` 的运维）理论上可解密，**不是端到端**。

**后续演进：B 端到端（E2E）**

若以后要求「服务端不可见」，再切换成每设备分片 + 客户端合并：

```
memory/v1/<userId>/<projectId>/<deviceId>.json
```

每台设备只写自己的分片（传输层零写冲突），客户端拉全部分片按条目确定性合并；服务端只存密文与 `etag/bytes/updatedAt`。切换时 §4.1 的服务端合并作废，§4.3 的路径 / 敏感词校验移到客户端。当前版本不实现。

## 5. 客户端改动（`core/app_kit`）

| 模块 | 职责 |
| --- | --- |
| `data/project_memory_store.dart` | 按工程分文件读写、写队列、上限淘汰、`localOnly` 标记 |
| `services/chat/project_memory.dart` | `ProjectMemoryCompiler`：`scope=project:<id>` + 全局记忆，独立预算 400 token |
| `services/memory/project_memory_deriver.dart` | **无 LLM 的规则提炼**（§6） |
| `services/projects/project_memory_sync.dart` | GET/PUT/DELETE、`baseRevision`、离线待推送队列、指数退避 |
| `services/chat/chat_bot_runner.dart` | `RememberTool` 接受工程 scope；自动提炼在 `shouldDistill` 命中时带上工程 scope |
| `widgets/project_memory_panel.dart` | 工作区「记忆」面板：列表、来源标记、删除、关闭同步 |

接线：

- `ProjectMemorySync` 在 `ProjectExtensionSync` 同一层装配（`services/projects/`），复用 `AppConfig` 的 base URL 与登录态。
- 打开工程时：先读本地 → 异步 GET 云端 → 按条目合并写回；关闭工程 / 提炼完成 / 手改后 debounce 2s 推送。
- 离线或未登录：只写本地，队列挂在数据目录，下次登录补推。
- 服务端 404（旧服务端）→ 静默降级成本地模式，不当错误弹窗。

## 6. 没有 LLM 时的提炼（默认路径）

1. **显式**：用户说「记住…」→ `RememberTool` 直接写，零模型。
2. **规则派生（主力）**：从 `.dobuilder/capabilities.json` + 任务中心执行记录生成
   - `step`：最近一次成功的 `build.<env>` → `run` 顺序、使用的 script / 运行器；
   - `preference`：最常用的构建环境、最近成功的运行目标、部署验证入口；
   - 失败过的组合只记「不要再直接 publish，先 build」，不记具体报错。
   - 这些全部带 `platform`，并绑定清单签名；**清单签名变化时对应 `derived` 条目自动失效**（保留 `explicit`）。
3. **统计**：按环境使用频次排序，只保留 Top N。
4. **LLM（可选）**：`AgentMemoryDistiller` 扩一个工程 scope，把规则结果自然语言化 / 合并同类；`config == null` 时直接跳过（现有行为）。

## 7. 分阶段

### P0 本地记忆（无服务端）

- `ProjectMemoryStore` + `Deriver` + 工作区面板 + 显式记住。
- 验收：断网可用；清单变化后 `derived` 步骤失效；`explicit` 不被覆盖。

### P1 服务端

- 迁移 `0038_project_memory.sql`；`project_memory.ts`；独立 R2 桶 `dobuilder-project-memory`（binding `PROJECT_MEMORY`，已定，不复用 `FILES`）。
- 单测 `test/project_memory.test.ts`：LWW、墓碑、ETag 重试、限额、敏感词、非本人工程 403。
- 验收：`npm test` / `npm run typecheck` 通过；本地 `wrangler dev` + `db:migrate:local` 可跑通。

### P2 客户端同步

- `ProjectMemorySync` + 登录态接线 + 离线队列 + 打开工程拉取。
- 验收：两台机器交替增删，最终一致；单边离线补推不丢条目。

### P3 面板与治理

- `inventory` 增加 `memory` 字段；面板显示来源 / 大小 / 最后同步；「忘记工程记忆」；配额提示。
- 验收：删除账号工程级联清理；超限有明确提示；`doc/README.md` 状态更新。

## 8. 备选方案与取舍

| 方案 | 结论 |
| --- | --- |
| 复用 `module_sync`（D1 记录表） | 代码最少，但正文进 D1，且与「R2 对象存储」的诉求不符；只作为回退 |
| 纯 R2 无 D1 索引 | 列表 / 配额 / 级联都要翻前缀，分页与对账成本高；不选 |
| 放工程仓库 `.dobuilder/` | 随 git 提交会泄漏个人习惯与本机路径，且团队共享语义错误；不选 |
| 新增 `LlmAgentId.projectMemory` 槽位 | 只有「记忆提炼要走独立模型」时才值得；默认复用 `chat`，需时再加（枚举 + 槽位卡 + 配置继承） |
| 走个人数据备份 | 备份是整包恢复，做不到「下载单个工程带出记忆」；且现有口径明确排除工程相关，不选 |

## 9. 风险与未决

- **隐私**：R2 上存的是个人习惯。**桶已定独立（`dobuilder-project-memory`），加密已定做**；当前口径为 A（`MEMORY_SECRET` + AES-256-GCM，服务端可解密），端到端 B 留作后续演进（§4.4）。
- **多终端并发**：A 口径下服务端按条目合并，不同条目不丢；同条目按 LWW 取新（可选冲突副本）。写-写竞态由 R2 条件写 + 重试解决，不会整份覆盖。
- **记忆污染**：错误记忆比没有更糟。`derived` 必须可解释、可一键失效；`llm` 来源默认低优先级，冲突时让位 `explicit`。
- **跨平台步骤**：同一工程 Windows / macOS 命令不同，按 `platform` 分区展示与注入。
- **旧客户端**：服务端新增字段必须可选；旧客户端忽略 `memory` 不报错。
- **工程删除语义**：账号移除 vs 本机移除 vs 目录失效，三者只有「账号移除」级联记忆，其余保留。

## 10. 实施状态（2026-12-24）

已落地：

- **服务端**：`migrations/0038_project_memory.sql`、`src/project_memory.ts`（GET / PUT / DELETE、条目级 LWW、30 天墓碑、R2 条件写 + 重试、账号 / 工程级限额、路径与密钥校验）、`inventory.ts` 路由与工程删除级联、`secrets.ts` 增加 `MEMORY_SECRET` 派生、`wrangler.toml` 独立桶 `PROJECT_MEMORY=dobuilder-project-memory`；单测 `test/project_memory.test.ts`。
- **客户端**：`models/project_memory.dart`、`data/project_memory_store.dart`（分工程文件、去重、墓碑、派生替换、本地→云端迁移）、`services/memory/project_memory_deriver.dart`（无 LLM 规则派生）、`services/memory/project_memory_compiler.dart`（prompt 片段）、`services/projects/project_memory_sync.dart`（拉取 / 推送 / 409 收敛）、`widgets/project_memory_panel.dart` + 工作区「记忆」入口。
- **聊天注入**：`ChatBotRunner` 在 `_withMemory` 中按 `projectMemoryId` 追加工程记忆（与 bot 记忆互不影响）；聊天页用当前话题的 `activeGroup.projectId` 注入，并在回复前最多等 2 秒把云端记忆拉到本地；`RemoteBotAgent` 按任务 `projectId` 注入（主终端装配 `ProjectMemoryStore`，分身不装配）。
- **门禁**：`lg-server` typecheck / 单测通过；`core/app_kit` analyze + 全量测试通过；`desktop` `flutter analyze` 与架构门禁通过。

未做（按 P3 / 后续）：

- 同一条目被覆盖时的「冲突副本」UI。
- 端到端加密（B 口径）与跨设备口令。
- 部署侧动作：建 R2 桶、`wrangler secret put MEMORY_SECRET`、`db:migrate:remote`。
