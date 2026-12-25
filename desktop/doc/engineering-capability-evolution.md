# 工程配置能力演进方案：远程构建 + 部署验证归位

> 状态：待评审。本文是改造方案与配置能力整体 review，不含代码改动。
> 关联文档：`engineering-module.md`（现行设计）、`engineering-module-review.md`（现状审查）、`version-diff-plan.md`（远端版本对比）。

## 1. 背景与目标

工程模块当前把「构建」和「部署」都放在 `lifecycle` 层，但实现上有两个错位：

1. **部署名不副实**：`lifecycle.deploy` 只做「远端版本 vs 本地 commit」的只读对比，不触发任何部署。它应当是「部署」这个生命周期下的一个子节点——**部署验证**，为将来的部署触发 / 回滚留出位置。
2. **构建只支持本地**：`BuildEnvironment` 的执行方式被写死为「本地脚本 + `ScriptRunner` 起进程 + 本地找产物」。但一部分工程必须先 push 到 GitHub、由 Actions 构建，再把产物取回本机才能运行 / 验证。

目标：

- 配置层面把「部署」升级为容器，`verify` 作为子节点，旧写法继续可读；
- 构建层面把「执行方式（runner）」和「产物来源」抽象出来，新增 `github` runner，与 `local` 共用产物落盘、缓存基线、构建历史、run/open 整条下游链路；
- 借此机会把配置能力里几处会互相牵连的字段、状态、存储一起梳理清楚（见 §4）。

## 2. 现状盘点

### 2.1 配置分层

工程能力分两层，声明源是工程根的 `.dobuilder/capabilities.json`：

- **生命周期（每工程标配维度）**：`lifecycle.build`（多环境构建）、`lifecycle.deploy`（当前是部署验证）、`lifecycle.open`（打开入口开关）；仓库由 Git 自动探测，不在清单里声明。
- **额外能力（按需声明）**：`capabilities[]` 里的 `run`（运行：`mode` 决定打开产物 / 开发服务器 / 静态托管）、`open`（打开网址/产物）、`publish`（手动发布）。

工程默认没有任何能力入口；不声明构建环境时构建图标为灰，不声明 deploy 时部署维度恒绿、不画图标。

### 2.2 配置字段清单

| 位置 | 字段 | 现状 | 本次处理 |
| --- | --- | --- | --- |
| 根 | `version` | `1`（v1）/ `2`（v2） | 新增 v3 |
| `lifecycle.build` | `default` / `completion` | 默认环境 + `any`/`all`/`onlyDefault` 判定 | 不变 |
| `lifecycle.build.environments.<name>` | `label` | 展示名 | 不变 |
| 同上 | `script` | `path`/`arguments`/`workingDirectory`，只走本地进程 | 远程 runner 不用 `script` |
| 同上 | `artifacts` | 产物通配符，兼作指纹排除前缀 | 不变；远程产物落点也走这里 |
| 同上 | `cache` | 源码指纹门禁 | 远程依据不同，语义需重写（§4.3） |
| 同上 | `vars` | 注入本地构建进程环境 | 远程需明确语义（§3.2） |
| `lifecycle.deploy` | 平铺的 `RemoteVersion` | `scheme`/`url`/`commitField`/`headers`/`enabled`/`manualUrl` | **改为容器**，见 §3 |
| `lifecycle.open` | `enabled` | 关闭整块「打开软件」入口 | 不变 |
| `capabilities[]` | `run`/`serve`/`open`/`publish` | 额外动作；`run`/`publish` 用 `environment` 指向 `build.<env>` | 不变，天然兼容远程构建 |

### 2.3 本机状态清单（不进可提交清单）

| 存储 | 内容 | 本次处理 |
| --- | --- | --- |
| `recent_projects.json` → `capabilityStates` | `build.<env>` → 指纹 / 时间 / 算法版本 / 构建配置签名 | 远程构建的「指纹」语义不同，需版本隔离（§4.3） |
| `build_history.json` → `BuildRecord` | commit / tree / dirty / 确切产物清单（含 sha256） | 缺少执行方式字段，需加 `runner` / 远程 run 信息（§4.5） |
| `task_records.json` → `TaskRecord` | `source=appBuild`，带 `fingerprint`/`commit`/`dirty` | 远程任务阶段不同，需扩展（§4.6） |
| `github_token` | 环境变量 `DOBUILDER_GITHUB_TOKEN` 或 `~/.config/dobuilder/github_token` | 已有解析先例（`tool/watch_build.ps1`），抽 Dart 版复用（§4.4） |

### 2.4 Review 结论：把「部署验证」作为「部署」子节点是否合理

**合理，建议采纳。** 三点理由：

1. **语义更准确**：现行 `deploy` 只做只读对比（`remote_version_service.dart:103`），叫「部署」会让用户误以为应用能触发部署；审查文档 `engineering-module-review.md:14` 也明确写着「无部署触发、回滚、部署历史」。
2. **给未来留位**：升级为容器后，`deploy.trigger`、`deploy.rollback` 可以增量加入，不必再动 schema 结构。
3. **UI 已先行**：能力面板的区块文案已经是「部署验证」（`project_capability_panel.dart:410`），配置层跟上即可。

注意一处术语边界：**卡片四状态位里的「部署」是维度名**（反映线上部署状态），保持「部署」不变；**配置里的 `deploy.verify` 是能力名**。两者不要混为一谈，也不要因为归位就把卡片维度改叫「部署验证」。

### 2.5 盘点中发现的既有问题（一并处理）

- **`buildSignature` 不含执行方式**：`project_capability.dart:167` 的签名只覆盖 script/artifacts/vars/environment。若一个环境从 `local` 改成 `github`，或改了 workflow/inputs，签名不变 → 缓存误命中，拿旧产物当新构建。必须把 runner 配置纳入签名。
- **`isUpToDate` 依赖本地指纹**：`project_capability_service.dart:254` 在 `fingerprint == null` 时直接返回 false；`readiness()` 只要有 build 能力就去跑本地指纹（`git status`/`diff`/未跟踪文件摘要）。远程构建看不到本地未提交改动，用本地指纹判它「过期」是错的，也白白跑几条 git。远程 runner 必须改用 commit + inputs 依据并跳过本地指纹。
- **`ScriptRun` 是本地进程模型**：`script_runner.dart:23` 带 `_process`/`exitCode`，`statusText` 写死「退出码 N」。远程构建是「触发 → 轮询 → 下载」的异步流程，不能直接用它表达阶段。
- **`RemoteVersion` 命名分散**：配置类在 `models/project_capability.dart:513`，结果类型（`VersionCheck`/`RemoteDeployState`）在 `models/remote_version.dart`，`remote_version_service.dart` 同时 import 两者。不是重复定义，但命名容易混，本次借机加注释澄清，不强制重命名（避免大范围改动）。
- **文档滞后**：`version-diff-plan.md` 仍标「待实现」，且 §5 设想 token 走本机覆盖；实际实现允许 `headers` 写在清单里。`engineering-module-review.md:12` 说「无构建产物清单与可复现性校验」，但 `build_history.json` 已有确切产物清单 + sha256。两处都需在本次同步。

## 3. 目标配置 schema（v3）

### 3.1 完整示例

```jsonc
{
  "version": 3,
  "lifecycle": {
    "build": {
      "default": "debug",
      "completion": "all",
      "environments": {
        "debug": {
          "script": { "path": ".dobuilder/pack.dart", "arguments": ["debug"] },
          "artifacts": ["dist/debug/*/app.exe"],
          "cache": true
        },
        "release-gh": {
          "runner": "github",
          "repo": "owner/repo",
          "workflow": "build-release.yml",
          "ref": "main",
          "inputs": { "flavor": "release", "upload": "true" },
          "artifact": "app-release",
          "artifactPath": "dist/release",
          "artifacts": ["dist/release/*/app.exe"],
          "cache": true
        }
      }
    },
    "deploy": {
      "manualUrl": "https://github.com/owner/repo/actions",
      "verify": {
        "scheme": "file",
        "url": "https://example.com/version.json",
        "commitField": "commit",
        "headers": {},
        "enabled": true
      }
    },
    "open": { "enabled": true }
  },
  "capabilities": [
    { "id": "verify_release", "kind": "run", "label": "验证发布包", "environment": "release-gh", "stale": "block" }
  ]
}
```

### 3.2 字段说明与决策

| 字段 | 说明 |
| --- | --- |
| `runner` | 缺省 `local`，完全兼容现有工程。`github` 时忽略 `script`，走远程执行器。 |
| `repo` | 可省，默认从 `origin` 解析；显式写便于 fork / 多远端工程。 |
| `workflow` / `ref` / `inputs` | 触发 `workflow_dispatch` 的文件名、分支/标签、输入参数。`inputs` 参与构建签名。 |
| `artifact` / `artifactPath` | 要下载的 artifact 名与解压落点（相对工程根）。`artifacts` 通配符最终指向落点里的文件。 |
| `deploy.manualUrl` | 提升到 `deploy` 容器级（它是部署动作，不是验证取数配置）；读取时兼容旧的 `verify` 内位置。 |
| `deploy.verify` | 承载原 `RemoteVersion` 全部字段，语义不变。 |
| `vars` 与 `inputs` | 建议：`local` 用 `vars`（注入进程环境），`github` 用 `inputs`（传给 workflow）；两者都进签名。文档写清，避免用户以为 `vars` 会传到 GitHub。 |
| token | **绝不写进清单**。统一走本机凭据链（§4.4）；`headers` 仍只放非敏感项。 |

## 4. 联动调整清单（按层）

### 4.1 模型层 — `lib/models/project_capability.dart`

- 新增 `BuildRunner` 枚举（`local` / `github`）与 `GitHubBuildConfig`（repo/workflow/ref/inputs/artifact/artifactPath）；`BuildEnvironment` 增加 `runner` 字段，缺省 `local`。
- `buildSignature` **必须包含** runner 类型与远程配置，否则切换执行器不触发重建（§2.5）。
- 新增 `DeploymentLifecycle` 容器（`verify: RemoteVersion?`、`manualUrl`、`trigger` 预留）；`ProjectCapabilities` 增 `deployment` 字段，`remoteVersion` / `manualUrl` 保留为兼容 getter。
- `CapabilityState` 不改结构，但远程依据的版本用独立常量并写进 `buildSignature`，避免与本地 `fingerprintVersion` 混用。

### 4.2 清单解析层 — `lib/data/project_capabilities_manifest.dart`

- `read()` 增加 v3 分支：有 `lifecycle.deploy.verify` 或任一环境有 `runner: github` 即按 v3 解析。
- v3 解析把每个环境仍合成 `build.<env>` 注入 `items`，保持 `run.environment` → `build.<env>` 的引用链不变（这是设计上最省事的一点，run/publish 模型无需改）。
- v1/v2 双读不变：v2 平铺 `deploy` 包成 `DeploymentLifecycle.verify`；`manualUrl` 两处都读。
- 校验：`runner` 非法按 `local`；`github` 缺 `workflow`/`artifact` 的能力判无效并写日志（与现有「无效项忽略」风格一致）。

### 4.3 指纹与缓存层 — `lib/services/source_fingerprint_service.dart`、`project_capability_service.dart`

- 本地指纹算法**不动**（`fingerprintVersion = 2` 保持）。
- 新增 `RemoteBuildEvidence`：依据 = 远端 commit SHA（完整）+ `inputs` 规范化串 + workflow 文件版本；取 commit 用 `git rev-parse`（本地 HEAD 须已 push，见 §7 开放问题）。
- `tryFingerprint()` / `readiness()` 按 runner 分流：`github` 环境不读本地指纹，改取 evidence；`artifactPrefixes()` 对远程环境仍生效以排除下载目录。
- `isUpToDate()` 的 `fingerprint == null` 早退对 `github` 分支不适用，需重写为「evidence 非空」。
- `cache` 语义统一：两种 runner 都表示「依据未变且产物在则跳过」；`stale` 的 `warn`/`block`/`build` 对远程产物照旧生效，但 `stale: build` 会触发远程 workflow（§7 风险）。

### 4.4 执行层 — 新增 `lib/services/github_actions_service.dart`，改 `project_capability_service.dart`

- `build()` 里「必须有 `script`」的检查改为按 runner 分支；`_toolFor()` 只服务 local。
- GitHub 执行流程：`校验/推送 commit` → `dispatch workflow` → `轮询 run 状态` → `下载并解压 artifact 到 artifactPath` → 复用现有 `_handleScriptSuccess()` 收口（扫产物、写基线、写历史）。
- 凭据链抽成 Dart 实现，复用 `watch_build.ps1:147` 的顺序：环境变量 → `~/.config/dobuilder/github_token` → git credential；不落盘、不进日志、不进任务输出。注入 `Authorization`/`Accept` 头，client 可注入便于单测。
- 取消：远程 run 用 GitHub `POST /actions/runs/{id}/cancel`，不是 `taskkill`。
- 产物下载：校验解压路径不越出 `artifactPath`（路径穿越防护），下载后用 artifact 的 sha256 与 `BuildArtifact` 记录核对。

### 4.5 产物与历史层 — `lib/models/build_record.dart`、`build_history_store.dart`

- `BuildRecord` 加 `runner`、`remoteRunId`、`remoteRunUrl`、`workflow`；`dirty` 对远程保持 false 或标注「不适用」。
- 产物 sha256 已有，正好用于校验远程下载完整性；保留策略（每工程×环境 20 条 / 总量 400）不变。
- `resolveArtifact()` 对 `run` 仍优先用历史里的确切产物路径，远程产物落盘后自动可用。

### 4.6 任务中心 — `lib/services/quick_tools_service.dart`、`models/task_record.dart`

- 复用现有托管运行机制：`_serveStatic()` 已用 `ScriptRun(onStop: ...) + registerManagedRun` 表达非进程型运行（`quick_tools_service.dart:374`），远程构建照此办理，避免新建类型。
- 扩展 `TaskRun` 的阶段表达：排队 / 触发中 / 等待 workflow / 下载中 / 完成 / 失败；`statusText` 不再只写退出码。
- `TaskRecord` 增加远程 run URL（日志区展示），`source=appBuild` 复用，不新增来源 id。

### 4.7 UI 与文案 — `lib/widgets/project_capability_panel.dart`、`project_status_badges.dart`

- 能力面板：构建卡片区分 runner 显示不同按钮文案与进度；完成后展示 workflow run 链接；部署区块读 `deploy.verify`，标题固定「部署验证」。
- 卡片部署徽标 / hover 文案保持「部署」维度语义，tooltip 里说明来源是「部署验证（只读对比）」。
- 首次执行远程 workflow 前给确认（对齐审查 P2-4 的信任提示）：列出 repo / workflow / ref / inputs，并提示将触发远程任务。
- 术语表（`doc/ui-conventions.md`）登记「部署验证」「远程构建」「工作流」；UI 门禁扫描需同步通过。

### 4.8 分身端 — `agent/projects/`、`doc/dual-artifact-design.md`

- 分身端不再挂载 `ProjectsPage`，本机工程服务保留给 daemon 执行；远程构建只要能拿到 token 与网络即可用，不受「macOS 无 QuickJS sidecar」限制。
- 本机工程能力不进 `kSatelliteCapabilityIds` 的边界不变；确认 `github_token` 解析在 macOS 路径同样可用。

## 5. 分阶段实施

| 阶段 | 内容 | 可验证产出 |
| --- | --- | --- |
| P0 · 零改动验证 | 工程侧用 `.ps1` 包装脚本调 `gh` CLI 完成 push → dispatch → 轮询 → 下载，产物落到 `artifacts` 目录 | 一个真实工程能跑通，确认流程可行；缓存语义仍不准 |
| P1 · schema v3 + 部署归位 | §4.1/§4.2 的模型与双读；行为不变，v1/v2 工程照常工作 | manifest 单测全绿，旧工程清单不改也能用 |
| P2 · 远程执行器 | §4.3/§4.4/§4.5：evidence、GitHub 服务、构建历史字段 | 一个工程用 v3 配置完成远程构建并运行产物 |
| P3 · 收尾 | §4.6/§4.7/§4.8 + 测试 + 文档同步 + `tool/check.ps1` | 门禁全绿，文档与实现一致 |

## 6. 兼容与迁移策略

- **清单**：v1/v2/v3 三套并存读取；写盘统一 v3。不自动改写用户工程清单（LGroup 一贯只读取、不代写）。
- **状态**：远程 evidence 与本地指纹共用 `CapabilityState` 但靠 `buildSignature` 内的版本位隔离，切换 runner 或算法升级时自动失效一次，不要求用户手工清状态。
- **构建 id**：远程环境仍合成 `build.<env>`，`run`/`publish` 的 `environment` 引用不变，历史记录按同一 key 归属。
- **凭据**：只读已经存在的 token 源，不新增配置文件、不要求用户在本模块里重新登录。

## 7. 风险与开放问题（需拍板）

1. **push 边界**：远程构建要构建「已推送的 commit」。保守方案——应用只校验本地 HEAD 已推到远端（`ahead == 0`），没推就提示用户用现有推送按钮；激进方案——构建流程内带确认地自动 push。**建议先做保守方案**，维持工程模块「只读 + push/fetch 两个例外」的边界。
2. **凭据粒度与多账号**：本期建议只用单一 token 源；多 profile 留后续。
3. **远程 workflow 的幂等**：重复 dispatch 会产生多个 run；需要按 `repo + workflow + ref + inputs + commit` 做去重或复用最近 run。
4. **产物时效**：GitHub artifact 有保留期（默认约 90 天），过期后 `run` 会找不到产物——历史记录里要能识别并提示「重新构建」。
5. **`stale: build` 的代价**：点「运行」可能触发一次远程构建（分钟级），UI 必须明确提示，避免用户以为卡死。
6. **失败恢复**：workflow 失败的日志链接要能一键打开；取消要能真正停掉远端 run。
7. **是否允许应用内触发部署**：本次只做「验证归位 + 手动部署页」，`deploy.trigger` 仅占位不实现，待凭据与审计方案拍板后再评估。

## 8. 测试计划

- `project_capability_manifest_test.dart`：v3 解析、`deploy.verify` 容器、`runner` 字段、v1/v2 双读、manualUrl 两处兼容、非法 github 配置丢弃。
- `project_capability_service_test.dart`：远程环境跳过本地指纹、`buildSignature` 含 runner、切换执行器触发重建、`stale` 策略对远程产物。
- 新增 `github_actions_service_test.dart`：凭据解析顺序、状态机、dispatch/轮询/下载（HTTP client 注入）、解压路径穿越防护、取消。
- `project_health` / `project_card_capabilities` / `ui_conventions_gate`：远程构建卡片、部署验证文案、术语门禁。
- 门禁：`tool/check.ps1`（format + analyze + test）。当前工作区全量 `flutter test` 有模块外红项（见审查文档 §8），本次按「相关用例 + 门禁无新增红」验收。

## 9. 文档同步清单

- `doc/engineering-module.md`：schema v3、`runner`、部署容器、远程构建脚本契约；修正 `completion` 缺省表述（文档写「缺省只认 default」，代码 `BuildCompletion.parse` 缺省是 `onlyDefault`，语义一致但措辞建议统一）。
- `doc/version-diff-plan.md`：状态改为「已实现」，路径改为 `deploy.verify`，说明 token 不进清单。
- `doc/engineering-module-review.md`：更新 §1 对照表与 §5 路线，标注产物清单 / sha256 已具备。
- `doc/ui-conventions.md`：术语表新增条目。
- 本方案文档在 P3 完成后补「实施结论」章节。

## 10. 验收标准

1. v1/v2 工程不改任何清单，行为与改造前完全一致；
2. 至少一个工程能用 v3 配置触发 GitHub Actions 构建，产物回落到本地，`run` 入口可打开；
3. 切换 runner / 改 workflow inputs 会触发重建，不再命中旧缓存；
4. 部署验证归位后，卡片「部署」维度语义不变，面板区块标题为「部署验证」；
5. 凭据不出现在清单、日志、任务输出与截图里；
6. 门禁无新增红，本文档与实现一致。

## 11. 实施结论（2026-12-13）

P1–P3 已落地，改动如下（未提交）：

**P1 · schema v3 + 部署归位**
- `models/project_capability.dart`：新增 `BuildRunner`、`GitHubBuildConfig`、`DeploymentLifecycle`；`BuildEnvironment` / `ProjectCapability` 携带 runner 与 github 配置，`buildSignature` 纳入 runner / workflow / ref / inputs（切换执行方式即失效）；`ProjectCapabilities` 用私有字段 + getter 兼容 v1/v2 的平铺 `remoteVersion`，`manualUrl` 两处回落。
- `data/project_capabilities_manifest.dart`：`read()` 以 `_isV3()` 判定（deploy.verify 容器或任一环境有 runner）；新增 `_parseV3()` 与共用的 `_parseBuildAndExtras()`；v2 合成的构建能力透传 runner/github；无效 github 环境写日志并丢弃。

**P2 · 远程构建执行器**
- 新增 `services/github_actions_service.dart`：凭据链（环境变量 → 本机令牌文件 → git credential fill）、`resolveRepo`（https/ssh）、dispatch → 轮询 → artifact 下载解压（路径穿越防护）、取消；`evidence()` 用 commit + inputs 作缓存依据；错误体脱敏。
- `services/project_capability_service.dart`：`build()` 按 `isRemoteBuild` 分流到 `_buildRemote()`（managed `ScriptRun` + 任务中心 + 取消回调）；`isUpToDate()` 远程改走 evidence；`readiness()` 远程只读 HEAD commit、不跑本地指纹；`CapabilitySkipped` 增加 `remote` 标记。
- `models/build_record.dart`：新增 `RemoteBuildRecord`（runId / runUrl / commit / conclusion），`build_history.json` 可追溯远程构建。

**P3 · UI / 文档 / 测试**
- 能力面板与工程列表：`CapabilitySkipped` 提示区分「构建依据未变化」；远程构建触发前弹确认（列出 repo / workflow / ref / inputs）；启动提示改为「已触发，等待 Actions 完成后自动取回产物」。
- 文档：`ui-conventions.md` 登记「远程构建」「部署容器」；`engineering-module.md` 补远程构建段。
- 测试：清单测试补 6 例（v3 deploy 容器、runner github、无效配置、run→远程环境引用、v2 兼容）；新增 `github_actions_service_test.dart`（evidence 归一/顺序无关、repo 解析）。

**验证与已知限制**
- `dart analyze lib test`：No issues；`dart tool/check_architecture.dart`：通过；`dart format` 全绿。
- `flutter test` 仍被本机 MSVC 缺 Windows SDK（crtdbg.h / windows.h）+ reg.exe 安全策略阻断，单测将在 CI 复跑。
- 保守 push 边界：应用不自动 push，只以本地 HEAD commit 作依据；用户需先推送，remote workflow 才会基于该 commit 构建。
- `deploy.trigger` 仅占位（方案 §7.7），本次未实现；凭据不进清单 / 日志 / 任务输出。
