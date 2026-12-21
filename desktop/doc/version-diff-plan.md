# 工程「远端部署版本 vs 本地代码版本」差异查看 —— 方案

> 状态：主体已实现并投入使用（只读版本对比 + 工程卡片徽标 + 能力面板区块）。v3 起 `remoteVersion` 归入 `lifecycle.deploy.verify` 容器，v1/v2 根节点写法仍双读兼容；凭据不进可提交清单。本文为原始方案记录，最新设计见 `engineering-module.md` 与 `engineering-capability-evolution.md`。

## 1. 目标与定位

在现有「构建 / 运行 / 本地调试 / 打开 / 发布」之外，为工程增加一种**只读**能力：查看**远端已部署的版本**与**本地当前代码**之间的差异，回答一个日常问题——「线上跑的是不是我手上这份代码？落后/超前了多少？」

这与工程 Tab 既有的**只读查看器**定位一致（见 `doc/engineering-module.md`），因此本特性**不引入任何 Git 写操作**，只做：HTTP 取远端版本 + 本地 `git` 只读命令比对 + 展示。

## 2. 关键结论：比对原语是 git commit，不是源码指纹

DoBuilder 现有的 `SourceFingerprintService` 算的是 `SHA-256(HEAD^{tree} + git status + git diff HEAD + 未跟踪文件摘要)`，**把本地未提交改动也哈希进去了**。这个值：

- 只能在本机算，**远端永远算不出来**——部署产物只知道自己是「哪个 commit 构建的」，不知道你现在工作区脏不脏；
- 所以它适合做「本地构建缓存门禁」（现状用途），**不适合**做「远端 vs 本地」的直接相等比对。

因此本特性采用两层判定，各司其职：

| 维度 | 用什么 | 谁能提供 |
| --- | --- | --- |
| 远端部署 vs 本地提交是否一致 | **git commit hash（短/长）** | 远端版本标记 + 本地 `git rev-parse HEAD` |
| 本地是否有未提交改动 | `git status`（工作区脏标志） | 仅本机 |

界面上明确区分这两件事：**「commit 是否对齐」** 与 **「本地工作区是否有未提交改动」**。即便 commit 对齐，本地脏了也要提示「这些改动尚未包含在远端」。

## 3. 两种远端版本来源（都要支持）

用户需要两种：web 静态文件、服务端接口。二者只是「怎么拿到远端 commit」不同，DoBuilder 侧的比对与展示完全复用同一套逻辑，只是取数适配器不同。

### 方案 A —— 静态版本文件（适合 web / Cloudflare Pages）

适用：`InputStoryCreator`、`InputStoryWeb` 等 Flutter web 工程（走 `wrangler pages deploy build/web`）。

机制：构建/发布脚本在产出 `build/web/` 时，**额外写一个 `build/web/version.json`**，随静态资源一起部署到线上。DoBuilder 直接 `GET <siteUrl>/version.json`。

`version.json` 约定字段（最小集）：

```json
{
  "commit": "a1b2c3d4e5f6...",        // 必填：构建时的 git 完整或短 hash
  "branch": "main",                    // 选填
  "builtAt": "2026-12-03T08:09:00Z",   // 选填：构建时间（ISO8601）
  "dirty": false                        // 选填：构建时工作区是否有未提交改动
}
```

要点 / 坑：

- **`version.json` 必须由构建脚本自己写，不能依赖 Cloudflare Pages 的部署元数据**。原因：`deploy.dart` 是本地 `wrangler pages deploy build/web --commit-dirty`（从上传目录部署，非 git push 触发），Pages 拿不到、也不会把本地 git commit 关联进来。只有 GitHub Actions（`.github/workflows/deploy-cloudflare.yml`，push 到 main 触发）那条路径 Pages 才知道 commit——所以两条部署路径**统一由构建脚本写 `version.json`** 才能保证任何入口部署都有版本标记。
- `version.json` 是构建产物，**不提交进仓库**，应落在 `build/web/` 下（`build/` 已在 `.gitignore`）。
- URL 要指向**用户实际访问的域名/分支**（生产域名 vs 预览分支）。Cloudflare Pages 预览部署每个 deployment 有独立 URL，主域名指向最近一次生产部署——`version.json` 里的 commit 即「该 URL 当前服务的版本」。

### 方案 B —— 服务端接口（适合 API server）

适用：`InputStoryServer`（Kotlin + Ktor 风格 routing，模块 `server-common` / `api-server`）。

机制：服务端暴露一个**只读、可公开（或带轻量鉴权）**的接口，返回部署时注入的版本信息。建议路径 `GET /api/version`（与现有路由前缀对齐，实现时确认），返回体与方案 A 同构：

```json
{ "commit": "a1b2c3d4...", "branch": "main", "builtAt": "2026-12-03T...Z", "dirty": false }
```

要点 / 坑：

- commit **必须在 Gradle 构建期注入**（写进随包资源，如 `version.properties` / BuildConfig 字段），运行时读取返回。**不能运行时再 `git rev-parse`**——生产机器上通常没有 `.git`。
- 注入方式：Gradle task 在 `processResources` 前执行 `git rev-parse HEAD` / `git status --porcelain`，写入生成的属性文件；打包进 jar。失败时降级为 `unknown`，不阻断构建。
- 接口保持**无副作用、无敏感信息**（只回 commit/branch/时间），以便 DoBuilder 无需复杂鉴权即可访问；若确需鉴权，见 §5「敏感信息不进可提交清单」。

## 4. capabilities.json 扩展：新增 manifest 级 `remoteVersion` 段

不把「版本差异」做成 `CapabilityKind`。原因：`build/run/serve/open/publish` 都是「起进程 + 看退出码 + 找产物/开网址」的执行型能力（见 `project_capability.dart` 的 `isValid` / `requiresScript`），而版本差异是「HTTP 取数 + 本地 git 比对 + 展示」的查询型能力，语义不同，且天然只读。硬塞进 `CapabilityKind` 会破坏现有「执行编排」的统一入口 `ProjectCapabilityService.execute()`。

改为在清单根节点加一段**工程级配置**（与 `capabilities` 平级）：

```jsonc
{
  "version": 1,
  "remoteVersion": {
    // 取数方式：file = 静态 version.json；endpoint = 服务端接口
    "scheme": "file",
    // 直接可 GET 的完整地址；DoBuilder 不猜路径，地址即真源
    "url": "https://inputstorycreator.pages.dev/version.json",
    // 可选，默认按下述规则从返回体取 commit：
    //   优先 commit → 其次 fields.commit 指定的键名
    "commitField": "commit",
    // 可选：额外请求头（仅放非敏感项，如自定义 UA）；鉴权见 §5
    "headers": {}
  },
  "capabilities": [ /* 现有 build/serve/open/publish 不变 */ ]
}
```

解析与兼容：

- `remoteVersion` **可省略**（已确认）：缺失时该字段为 `null`，UI 不显示「版本差异」入口（与「工程未声明能力则无入口」的既有约定一致）。不需要远程对比的工程（如 Admin）**直接不写这一段即可**。
- **声明式真源**：`remoteVersion` 由工程作者手写、可提交、团队共享。DoBuilder 只读取，不代写、不用 LLM 判定、不做配置向导或脚手架（见 §6）。
- `scheme` 只认 `file` / `endpoint`；非法值忽略并写 `AppLogger`（与现有能力 id 冲突处理风格一致）。
- `url` 必须是绝对 https 地址（复用 `build_config.dart` 里 `rejectedBaseUrl` 的校验思路，避免误指向本地 `:18841` 之类的开发地址）。

## 5. DoBuilder 侧数据流与判定逻辑

新增服务 `RemoteVersionService`（与 `SourceFingerprintService` 同层，只读、无写库副作用）：

1. **取远端**：按 `remoteVersion.scheme` 发 HTTP GET（超时沿用网络调用惯例，建议 8s），解析 `commitField`；失败/无 `remoteVersion` → 返回「未配置 / 取数失败」状态，界面给出原因。
2. **取本地**：`git rev-parse HEAD`（复用 `GitProcessRunner`）得本地 commit；`git status --porcelain` 得脏标志。
3. **比对**（`commit` 大小写/长度归一后比较前缀，**只算计数，不列提交**）：
   - **相等** → `已同步`；若本地 `dirty` 再补一句「本地有未提交改动未包含在远端」。
   - **不等，且远端 commit 在本地仓库可解析**（`git cat-file -e <remote>`）→ 用 `git rev-list --left-right --count <remote>...HEAD` 得「远端独有 N / 本地独有 N」两个计数，并标注方向（本地超前 / 本地落后 / 分叉）。**不展示提交列表**（已确认）。
   - **不等，且远端 commit 不在本地**（多为他人 push 部署、本地未 fetch）→ 降级为「不一致（远端 commit 未在本地仓库）」，提示用工程卡片菜单的「获取远端更新」（或外部工具 `git fetch`）后重试。对比本身不 fetch；获取是用户显式点击的独立入口，只更新本地 remote-tracking ref。
4. **展示**：远端 commit/branch/部署时间 + 本地 commit/脏标志 + 差异计数摘要（远端独有 N / 本地独有 N）。

**敏感信息不进可提交清单**：`capabilities.json` 是团队共享、会提交的文件，`remoteVersion.headers` 里不得放 token。若接口需鉴权：
- 优先做**无鉴权只读**版本接口；
- 确需 token 时，走**本机覆盖**（存 `recent_projects.json`，与指纹/执行时间存本机同一策略），清单里只留 `url` 与 `commitField`。

## 6. 界面落点

- **工作区**：`project_workspace.dart` 的能力面板（`project_capability_panel.dart`）新增「版本差异」区块，仅当 `remoteVersion != null` 时渲染；展示比对结果 + 「刷新」按钮（重新发一次只读请求）。
- **工程卡片徽标本期不做**（已确认）：批量拉取的节流/缓存成本单独评估，留待后续。
- **无配置向导 / 无脚手架生成器**（已确认）：`remoteVersion` 由工程作者在 `capabilities.json` 手写；`version.json` 生成、`/api/version` 端点由各工程自己的构建/部署脚本实现。DoBuilder 既不代写清单、也不生成工程代码，只读取 + 比对 + 展示——与 `doc/engineering-module.md`「脚本契约：业务逻辑在工程自己的脚本里」一致。

## 7. 各 DoStory 工程接入清单（示例）

### InputStoryAdmin（不部署 → 不配置）

- Admin 当前不部署到远端，**不接入版本差异**：`.dobuilder/capabilities.json` 里**不写 `remoteVersion`**，UI 自然不显示入口。保留现有 `serve_debug` + `build_web` 能力不动。

### InputStoryCreator（web → 方案 A）

- `.dobuilder/build_web.dart`：`flutter build web` 成功后，写 `build/web/version.json`（`commit` / `branch` / `builtAt` / `dirty`）。
- `.dobuilder/deploy.dart`：`wrangler pages deploy build/web` 会把 `version.json` 一起上传，无需额外参数。
- `.dobuilder/capabilities.json` 加 `remoteVersion`，`url` = 生产 Pages 域名（如 `https://inputstorycreator.pages.dev/version.json` 或自定义域）。
- 与 GitHub Actions（`.github/workflows/deploy-cloudflare.yml`）**共用同一份 `version.json` 生成逻辑**：建议把「写 version.json」抽成 `build_config.dart` 里的一个函数，Actions 和本地脚本都调用，避免只有一处生成。

### InputStoryWeb（web → 方案 A）

- 该工程当前**无 `.dobuilder/`**，尚未在 DoBuilder 注册任何能力。接入版本差异前，需先建 `.dobuilder/capabilities.json` 声明 `build`/`publish`（参照 Creator），再按方案 A 写 `version.json` 与 `remoteVersion`。属于「先补基础能力，再加版本差异」的情况。

### InputStoryServer（服务端 → 方案 B）

- Gradle：新增构建期任务，`git rev-parse HEAD` + `git status --porcelain` 写入 `server-common`（或 `api-server`）的资源文件（如 `version.properties`），打进 jar；非 git 环境降级为 `unknown`。
- 路由：在现有 Ktor 路由中加 `GET /api/version`，读取该资源返回 JSON。
- 契约：若 `/api/version` 纳入 `:tool:cli-contract` 的 API 契约生成范围，按现有契约流程补一条（仅只读元数据，不涉业务）。
- 对应 web 工程的 `.dobuilder/capabilities.json` 里，如想同时看「后端接口版本」，再单独配一个 `scheme: endpoint` 的 `remoteVersion`（一个工程一个 `remoteVersion`；后端与前端是不同仓库，各自配各自）。

## 8. 落地步骤（评审通过后执行）

1. 模型：`project_capability.dart` / `project_capabilities_manifest.dart` 增加 `remoteVersion` 解析与校验。
2. 服务：新增 `lib/services/remote_version_service.dart`（HTTP 取数 + commit 归一）；比对逻辑可放纯函数便于测试（参考 `core/project_grouping.dart` 纯函数风格）。
3. Git：复用 `GitProcessRunner` / `git_status_service.dart`，新增只读命令：`rev-parse HEAD`、`cat-file -e`、`rev-list --left-right --count`（只取计数，不用 `log`）。
4. UI：能力面板加「版本差异」区块 + 刷新；不做卡片徽标。
5. 工程侧：按 §7 给 Creator/Server 补 `version.json` 生成 / `/api/version` 端点（由工程自己的脚本实现），并在各自 `capabilities.json` 手写 `remoteVersion`；Admin 不配；InputStoryWeb 先补基础能力。
6. 测试：`remoteVersion` 解析用例、比对纯函数用例（相等/超前/落后/分叉/脏工作区/远端 commit 不可解析）、`/api/version` 与 `version.json` 契约用例。
7. 门禁：跑仓库 `tool/check.ps1`（format + analyze + test）确认无新增红。
8. 文档：把结论回填 `doc/engineering-module.md` 的「工程能力」小节，新增 `remoteVersion` 说明。

## 9. 已确认决策（评审结论）

1. **允许不配置**：`remoteVersion` 缺失 → UI 不显示入口。Admin 不部署，不写此段。
2. **只显示计数**：仅「远端独有 N / 本地独有 N」+ 方向（已同步/超前/落后/分叉），不列提交、不分页。
3. **不支持多环境**：一个工程一个 `remoteVersion`。
4. **卡片徽标本期不做**：只在工作区面板落地。
5. **方案内置、选择声明式、不引入 LLM/向导/脚手架**：`file` / `endpoint` 两种取数方式内置于 DoBuilder；用哪个方案由工程作者在 `capabilities.json` 手写 `remoteVersion` 决定；DoBuilder 不自动识别、不代写清单、不生成工程脚手架。`version.json` 生成与 `/api/version` 端点是各工程自己脚本的职责。
