# 工程模块

## 定位

工程 Tab 是本地源码目录的统一工作台，目标覆盖「源码版本管理 → 构建 → 发布 → 部署」的全流程辅助：查看 Git 状态、工作区改动、差异和提交历史，编辑文件，执行工程声明的构建 / 运行 / 发布能力，并验证线上部署版本。当前实现仍以只读 Git 查看 + 推送 / 获取两个写例外为主，提交、拉取、分支等写操作尚未提供；现状缺口与路线见 [engineering-module-review.md](./engineering-module-review.md)。自清单 v2 起能力拆成两层——**生命周期**（仓库 / 构建 / 部署验证，每个工程标配）与**按需能力**（运行 / 打开 / 手动发布；「本地调试」是运行的一种执行形态，`mode: "server"` / `"static"`）。工程默认不具备任何按需能力，只有在工程根 `.dobuilder/capabilities.json` 中显式声明后才会出现入口；构建环境（如 debug / release）与部署验证在 `lifecycle` 段配置，未配置部署验证的工程默认视为已部署成功。

Git 部分在本阶段保持**只读查看器**定位，除下面两个显式例外外，不提供任何 Git 写操作，包括但不限于：

- 暂存 / 取消暂存（`git add` / `git restore --staged`）
- 提交、修改提交、回滚（`git commit` / `git reset`）
- 拉取合并（`git pull`）—— 会改工作区、可能产生冲突，暂不提供
- 分支创建、切换、合并、变基（`git branch` / `git checkout` / `git merge` / `git rebase`）
- 储藏、冲突解决、标签、远程配置

两个已提供的例外：

- **推送（`git push`）**：工程列表支持单个/批量推送，推送前有远程地址与脏工作区确认。
- **获取（`git fetch`）**：工程卡片菜单「获取远端更新」，以及线上版本弹窗在「待 fetch」状态下给出的同名按钮。只更新本地的 remote-tracking ref，不改工作区、不合并、不切换分支；不挂在刷新按钮上，网络与凭据的代价由用户显式点击这一次承担。

需要其它写操作时，请使用外部工具：工程列表右键菜单提供“在工程位置打开命令行”和“在资源管理器中打开”，可以快速进入 Windows Terminal / cmd 或 IDE 处理。

这样设计的原因：

1. 避免在应用内误提交、误回滚或误改分支；
2. Git 写入需要完整的确认、撤销和错误恢复设计，不适合作为辅助工作台的附带能力；
3. 与专业 Git 工具职责分离，应用只负责“看清楚”；
4. 刷新是高频被动动作，不在其中自动 fetch：N 个仓库的网络请求会拖慢列表，还可能在后台弹出系统凭据窗口。

## 功能

### 工程列表

- 打开本地目录并记录最近工程；
- 卡片状态位，各维度独立判定、互不归约：
  - **代码（主状态）**：卡片左竖条与底色只由 Git 决定——冲突（红）> 待推送（蓝）> 有改动（琥珀）> 干净（绿），未关联远程的工程单独成态（灰，不常亮「待推送」）。左下角一行给出「分支 ↑领先 ↓落后 · 改动数」，推送云朵按钮就在这一行，数字与动作不再分居两侧；
  - **构建**：最右侧、更多菜单左边的图标，按配置的判定策略显示「已就绪 / 参与判定」（如 `1/2`）；绿 = 构建完毕，琥珀 = 部分环境未完成，灰 = 未声明构建环境。点击打开能力菜单（构建 / 重新构建 / 打开产物）；产物存在就能打开，不要求它是最新构建（缓存过期只影响「重新构建」那一项，见下文）；
  - **GitHub 产物**：标题行上的独立徽标（部署图标旁），与本地构建图标分开判定；显示平台上产物的齐全度（如 `3/3`）与状态色。只对声明了 `lifecycle.artifacts` 的工程显示。点击打开详情弹窗，列出本地 HEAD、工作流最新运行、每个平台的 artifact 状态与运行链接；
  - **部署**：标题 / 别名后面的图标，与代码、构建完全独立；绿 = 与线上一致，琥珀 = 本地超前 / 落后 N 个提交，红 = 分叉或检查失败；未配置部署的工程不画图标（部署维度恒为绿）。点击打开详情弹窗，**不提供手动部署**，线上更新由 git hook 完成；
  - **打开软件**：卡片右侧的播放按钮（不占状态，只在入口可用性上有区分），按构建环境（debug / release）列出 run 入口；产物存在即可点，源码变了但没重新构建时按运行能力的 `stale` 决定是否拦截——缺省仍可运行，并在提示里标注上次构建时间与「有改动」；`lifecycle.open.enabled=false` 时整块隐藏；
- 卡片第二行是完整路径与「最后打开」时间；
- 构建完毕的判定策略由 `lifecycle.build.completion` 配置：`any`（任一环境）/ `all`（全部环境）/ 缺省只认 `default` 环境；
- 部署验证默认只读对比一次；`lifecycle.deploy.enabled=false` 表示工程当前不部署，部署维度恒为绿且不发起请求；
- 别名：卡片菜单「设置别名…」可给工程起一个本机别名。保存后标题显示为「别名 · 原目录名」，两段文字从同一个左起点连续排布（不再把目录名推到行尾，避免和下一行路径错位），过长时整体省略、悬停看全名；打开工程后的工作区标题同样显示别名。别名只影响显示，不改变磁盘上的目录，也不参与路径匹配；清除别名后回落到目录名。别名保存在 `recent_projects.json`，重新打开工程不会丢失；
- 分组：每个工程属于一个分组（空串为「未分组」），分组顺序保存在数据目录的 `project_groups.json`；列表按「分组名 → 未分组」渲染，分组标题上可重命名 / 删除，卡片菜单「移动到分组…」可改归属，新建分组可先建空组再移动工程；
- 分组归属的两个快捷入口：分组标题的「在此分组打开工程」选完目录后把工程直接加进该分组（同时写本机顺序表与账号分组）；工程卡片（本机与未下载）按下即拖（桌面不再要求长按），落入某个分组即改归属并自动展开该分组，未分组也接受拖入，分组收起时拖到标题上同样生效，悬停时高亮目标分组；
- 分组可折叠且**默认折叠**：分组标题行给出分组名与工程数，点标题文字或右侧箭头展开 / 收起；展开状态只存在当前会话（`_expandedGroups`），重启后回到默认折叠。没有定义任何分组时列表不显示分组标题，工程直接铺开；
- 右键菜单：打开工程、在工程位置打开命令行、在资源管理器中打开、设置别名、获取远端更新、查看线上版本、从记录中移除。

**账号化（登录后生效）**

- 列表来源 = 账号工程清单（`GET /api/me/inventory` 的 `projects` + `projectGroups`）合并本机绑定：本机按规范化 Git 远程地址与之匹配，匹配到就是「已下载」，只有账号里有的是「未下载」卡片（`cloud_project_card.dart`），两者渲染在同一分组里；
- 工程身份不再等于本地路径：绝对路径只留在本机 `recent_projects.json`（作为 remote → 本地目录的绑定表），云端只存名称、远程地址、别名、分组与 presence；
- 未登录时不展示任何工程条目（只给登录引导）；换账号后重新拉账号清单，本机绑定保留、按 remote 自动恢复；
- 未下载卡片支持「下载」与「设置本地路径」：下载默认落到工作目录（设置页「工程默认目录」，默认 `%USERPROFILE%\LGroup\projects`，与数据目录分开、不参与备份），目录已存在时改为关联；手动关联会校验 Git 远程地址，不一致需二次确认；同一目录不能被两个工程绑定；
- 分组顺序以账号级 `user_project_groups` 为准（含空分组），新建 / 重命名 / 删除会写回 `/api/me/project-groups`；服务端旧版本没有该接口时退回本机 `project_groups.json`；
- 「从本机移除」只解除本地绑定，账号条目保留为未下载；「从账号移除」才删除账号条目（软删，其它设备刷新后同步消失）。

### GitHub 产物状态（生命周期·产物）

构建维度回答「本机有没有对得上当前源码的产物」，这里回答「GitHub Actions 上有没有这个本地提交对应的多平台产物」；两者可能一真一假，不能相互归约。该功能只读，不触发构建、不下载产物、不做 Git 写操作。

- **声明式真源**：在工程清单 `lifecycle.artifacts` 中显式声明 workflow 与预期平台。平台不从 workflow / job 名字推断，artifact 按名字精确匹配；未声明则该维度不显示、也不发起请求。示例：

  ```jsonc
  {
    "version": 3,
    "lifecycle": {
      "artifacts": {
        "source": "github-actions",
        "repo": "owner/repo",              // 省略则取 origin
        "ref": "main",                     // 省略则不按分支过滤
        "workflow": "build-agents.yml",
        "targets": [
          { "platform": "windows", "artifact": "agent-windows" },
          { "platform": "macos",   "artifact": "agent-macos" },
          { "platform": "linux",   "artifact": "agent-linux" }
        ]
      }
    }
  }
  ```

  `artifacts` 是可选的；v2/v3 的 `lifecycle` 共用同一套解析，不需要为了它单独升版本。

- **检查基准是本地 HEAD**：取本地 `git rev-parse HEAD`，再按该 commit 查 workflow 最新一次运行（`head_sha` 过滤，不按触发事件筛选，声明了 `ref` 时再按 `head_branch` 过滤）。本地分支未跟踪远端或领先远端时，在没有匹配运行的情况下会提示「可能尚未推送」，但不把远端已有产物误标成缺失。平台是否齐全只由 `targets` 中 artifact 的**准确名字**决定；Actions artifact 的 `expired` 视为缺失（过期），最新一次运行为失败 / 取消等非成功结论时整批标为失败（更早成功的 run 不作数）。
- **状态与识别**：单平台有「未构建 / 构建中 / 已构建 / 缺少产物 / 产物已过期 / 构建失败」；列表徽标汇总为「检查中 / 产物齐全 n/m / 产物不全 / 构建中 / 未构建 / 构建失败 / 检查失败」。网络、鉴权、限流、解析失败都落「检查失败」（中性），不会显示成没有产物。
- **取数**：复用远程构建的凭据链与 origin 解析（`GitHubCredentialResolver` / `resolveGitHubRepo`，环境变量 → 保险箱 GitHub App → 本机令牌文件 → `git credential fill`）；token 不写清单、日志或界面。GitHub REST 只读：`/repos/{repo}/actions/workflows/{workflow}/runs?head_sha=...`（按需做分支过滤）、`/repos/{repo}/actions/runs/{runId}/artifacts`（分页，最多 5 页）。`workflow_dispatch` 的 inputs 无法从运行列表可靠还原，所以状态语义是「这个 commit 的这个 workflow 跑过」；同一 workflow 有多套 inputs 产物时应拆分 workflow，或把不同 artifact 声明为不同目标。
- **列表侧刷新**：进入工程列表后按声明后台查询，只有声明了 `lifecycle.artifacts` 的工程参与；结果有 90 秒短缓存，手动整刷新强制重查，清单的 workflow / 目标变化会让旧结果立即失效。查询并发上限 3；运行仍在进行时每 20 秒复查一次直到结束。推送成功后会清掉该工程的旧结果，并在 12 秒 / 40 秒后各补查一次（看到构建中后自动继续轮询）。结果只存在内存里，不落盘；重启后重新查询。
- **不做的**：当前只接 GitHub Actions artifact，不接 Release 资产；不按 monorepo 子路径过滤；不自动触发构建，也不在状态查询中下载产物。后续 Release 资产源复用同一套状态模型。

### 目录失效处理

工程目录可能被用户在资源管理器里删除或改名，应用收不到任何通知，只能主动检查：

- `ProjectPresenceService.findMissing` 在加载列表、刷新、切回工程 Tab 时检查每条记录指向的目录；
- 发现目录已不存在时，卡片标出「目录不存在，可能已被删除或移动」，并弹出确认框列出失效工程，由用户选择「移除记录」或「稍后处理」；
- 「移除记录」只清理 `recent_projects.json` 里的历史记录，不会删除磁盘上的任何文件；
- 点击失效工程的卡片、在内置终端里打开失效工程时，同样走这个确认框，不再直接删掉记录。
- 同一条记录每次会话只提示一次；目录恢复后会重新允许提示，目录再次消失时再问一次。

### 文件

- 浏览工程目录树；
- 在应用内编辑文本文件、预览图片；
- 文件行显示 Git 状态徽标，目录显示改动圆点。

### 更改

- 按“冲突 / 已暂存 / 未暂存 / 未跟踪”分组展示工作区改动；
- 点击文件查看差异：
  - 已暂存分组：`git diff --cached`（暂存区相对 HEAD）；
  - 未暂存分组：`git diff`（工作区相对暂存区）；
  - 未跟踪文件：读取文本内容，按新增文件形式展示；
- 右键菜单：查看差异、在编辑器中打开、查看文件历史；
- 冲突文件按未暂存差异展示。

### 历史

- 展示当前分支最近 100 条提交：短哈希、标题、作者、时间、合并标记；
- 点击提交查看详情：完整哈希、作者/邮箱、时间、父提交、完整提交信息、改动文件列表；
- 提交详情中的改动文件可点击查看该提交中此文件的差异。

### 单文件历史

- 打开文件后，编辑器标题栏的“历史”按钮可查看该文件的提交历史；
- 更改列表右键菜单也可进入文件历史；
- 使用 `git log --follow`，会跟随文件重命名；
- 文件历史中的提交可继续打开提交详情和文件差异。

## 数据来源

所有 Git 数据均来自只读命令：

| 用途 | 命令 |
| --- | --- |
| 检测 Git | `git --version` |
| 定位仓库根目录 | `git rev-parse --show-toplevel` |
| 工作区状态 | `git status --porcelain=v2 -z --branch --untracked-files=normal` |
| 提交历史 | `git log --max-count=<n> --pretty=format:...` |
| 提交改动文件 | `git show --name-status -z --format= <hash>` |
| 工作区差异 | `git diff [--cached] --no-color -- <path>` |
| 提交内文件差异 | `git show --no-color --format= <hash> -- <path>` |
| 单文件历史 | `git log --follow --max-count=<n> --pretty=format:... -- <path>` |

限制：

- 提交历史最多 100 条，单文件历史最多 50 条；
- 单个差异最多展示 30 万字符，超出会截断并提示；
- 不使用 `--exit-code`，`git diff` 有差异时仍视为成功。

## 代码结构

| 文件 | 职责 |
| --- | --- |
| `lib/models/project_record.dart` | 工程记录模型（路径、目录名、别名、分组、能力执行状态） |
| `lib/data/project_repository.dart` | 最近工程读写（`recent_projects.json`）、别名与分组变更 |
| `lib/widgets/project_alias_dialog.dart` | 设置工程别名的输入对话框 |
| `lib/widgets/project_card.dart` | 工程卡片（别名标题、路径/时间、Git 状态、能力图标、GitHub 产物徽标、部署徽标、工程操作菜单） |
| `lib/widgets/cloud_project_card.dart` | 账号里未下载的工程卡片（下载 / 设置本地路径 / 设置别名 / 从账号移除） |
| `lib/widgets/project_status_badges.dart` | 卡片上的能力图标行、GitHub 产物徽标与「线上 vs 本地」部署徽标 |
| `lib/models/git_status.dart` | 工作区状态、文件状态枚举与展示文案 |
| `lib/models/git_commit.dart` | 提交、提交内文件、历史结果模型 |
| `lib/services/git_status_service.dart` | Git 只读命令封装、输出解析、仓库根路径缓存 |
| `lib/screens/project_workspace.dart` | 文件 / 更改 / 历史标签页、diff 弹窗、提交详情、文件历史、能力面板入口 |
| `lib/screens/projects_page.dart` | 最近工程列表、分组渲染与分组菜单、分组内打开与拖放归属、分组折叠状态、能力菜单、GitHub 产物后台检查 |
| `lib/core/project_grouping.dart` | 分组归并（纯函数）：顺序、空分组、未分组排最后 |
| `lib/data/project_groups_store.dart` | 分组顺序持久化（`project_groups.json`） |
| `lib/models/project_capability.dart` | 能力清单模型（种类、脚本、产物、网址、缓存开关）、`remoteVersion` 与 `ArtifactsLifecycle` 声明 |
| `lib/data/project_capabilities_manifest.dart` | 读取 `&lt;工程&gt;/.dobuilder/capabilities.json`（含 `remoteVersion`、`lifecycle.artifacts`） |
| `lib/services/project_capability_service.dart` | 能力就绪计算与执行编排（缓存门禁、脚本、产物、打开网址、运行锁） |
| `lib/models/build_record.dart` | 一次成功构建的记录模型（指纹 / commit / 配置签名 / 确切产物清单） |
| `lib/data/build_history_store.dart` | 构建历史持久化（数据目录 `build_history.json`，串行写 + 保留策略） |
| `lib/services/remote_version_service.dart` | 远端部署版本 vs 本地代码的只读对比（HTTP 取数 + git commit 比对，纯函数可测） |
| `lib/services/github_access.dart` | GitHub 凭据链与 origin / repo 解析（远程构建与产物只读查询共用） |
| `lib/services/remote_artifact_service.dart` | 本地 HEAD → Actions 最新运行 → artifact 齐全度的只读查询 |
| `lib/models/project_artifact_status.dart` | 远端产物检查结果：平台状态、运行信息与汇总状态 |
| `lib/widgets/remote_artifact_dialog.dart` | GitHub 产物详情弹窗（本地 HEAD、运行、平台明细、刷新与打开链接） |
| `lib/services/project_presence_service.dart` | 检查工程目录是否还在磁盘上，找出失效记录 |
| `lib/widgets/missing_projects_dialog.dart` | 失效工程的清理确认对话框 |
| `lib/widgets/project_capability_panel.dart` | 工作区内的能力面板 |
| `lib/widgets/artifact_history_dialog.dart` | 历史产物弹窗（按构建批次 + 未记录构建信息的旧文件） |
| `lib/services/shell_service.dart` | 打开系统终端、资源管理器与网址 |

### 工程能力

工程默认不具备任何额外能力。在工程根创建 `.dobuilder/capabilities.json`，声明生命周期与运行 / 发布能力后，工作区「能力」面板与工程卡片的能力菜单才会出现对应入口。清单 v2 把「构建 / 部署验证」归入 `lifecycle`（每工程标配），`capabilities[]` 只留运行 / 打开 / 发布动作：

```jsonc
{
  "version": 2,
  "lifecycle": {
    // 仓库 = Git，目录自动探测，不在此声明
    "build": {
      "default": "debug",                 // 参与主状态灯「待构建」判定的默认环境
      "environments": {
        "debug": {                         // 一个环境对应一个 {}
          "script": {
            "path": ".dobuilder/pack.dart",
            "arguments": ["debug", "admin"],
            "workingDirectory": "ui/geo-client"
          },
          "artifacts": ["dist/debug/admin/*/geo_client_admin.exe"],
          "cache": true,
          "vars": { "FLUTTER_MODE": "debug" }   // 环境级变量：注入构建脚本进程
        },
        "release": {
          "script": { "path": ".dobuilder/pack.dart", "arguments": ["release", "admin"] },
          "artifacts": ["dist/release/admin/*/geo_client_admin.exe"]
        }
      }
    },
    // 可选：整段缺省 = 默认视为已部署成功（绿）
    "deploy": {
      "scheme": "file",                    // file = 静态 version.json；endpoint = 服务端接口
      "url": "https://inputstorycreator.pages.dev/version.json",
      "commitField": "commit",             // 可选，默认 commit
      "headers": {},                       // 可选，仅放非敏感项；token 不要写这里
      "manualUrl": "https://github.com/zmobs/InputStoryServer/actions" // 可选：手动部署入口网页
    }
  },
  // 运行 / 打开 / 手动发布（按需声明）
  "capabilities": [
    { "id": "run_debug", "kind": "run", "label": "打开调试客户端", "environment": "debug" },
    // 运行·开发服务器：从源码起常驻服务，不等构建、不判过期。
    { "id": "dev_web", "kind": "run", "mode": "server", "label": "运行调试版 (Web)", "runner": "flutter-web", "port": "auto" },
    // 运行·静态托管：用内置服务器托管已构建的目录。
    { "id": "serve_release", "kind": "run", "mode": "static", "label": "运行 Release 网页", "staticRoot": "build/web", "url": "http://127.0.0.1:8080" },
    // 严格入口：源码变了但没重新构建就不许运行。
    { "id": "verify_release", "kind": "run", "label": "验证发布包", "environment": "release", "stale": "block" },
    // 先构建再运行：源码过期时自动构建，成功后才打开产物。
    { "id": "run_fresh", "kind": "run", "label": "构建后运行", "environment": "debug", "stale": "build" },
    { "id": "cf", "kind": "publish", "label": "发布 Cloudflare", "script": { "path": ".dobuilder/publish.bat" } }
  ]
}
```

- **两层划分**：`lifecycle` 是每工程标配的生命周期（仓库 = Git 自动探测；构建 = 多环境；部署验证 = 可选，缺省即默认成功），`capabilities[]` 只承载按需的额外动作。旧 v1 写法（`version: 1`，`capabilities[]` 内含 `kind: build`，远端对比用根节点 `remoteVersion`）仍被双读兼容，写盘统一产出 v2。
- **种类**：`capabilities[]` 只放运行 / 打开 / 手动发布——`run` 的运行形态由 `mode` 决定：缺省 `artifact`（打开已构建产物，受源码新鲜度约束）、`server`（从源码起常驻开发服务器，占端口、可停止、不等构建）、`static`（内置静态服务器托管 `staticRoot`）；`open` 打开网址或产物；`publish` 手动发布，脚本自带构建 + 上传。`build` 自 v2 起归生命周期，由 `lifecycle.build.environments` 按环境合成，不再是可自由堆叠的能力。清单里历史写法 `kind: "serve"` 仍兼容解析为 `run` + `server` / `static`，写回统一产出 `kind: "run"` + `mode`。
- **构建环境**：每个环境 `{}` 支持 `label` / `script` / `artifacts` / `cache` / `vars`；`vars` 在构建 / 开发服务器 / 发布脚本启动时注入进程环境（同名覆盖），打开产物 / 打开网址不启动脚本。运行 / 发布可用 `environment: "debug"` 简写指向对应环境构建（等价 `buildId: "build.debug"`）。
- **有效性**：`publish` 必须配置脚本；`run` 的 `artifact` 形态要有产物通配符或 `environment` / `buildId`，`server` 形态要有 `runner` 或脚本，`static` 形态要有 `staticRoot`；`open` 要有 `url` 或产物。无效项与重复 `id` 会被忽略并写日志。
- **缓存门禁**：`cache: true` 的构建会比对源码指纹与上次成功执行的记录。指纹 = `HEAD^{tree}`（内容树，不是 commit hash）+ `git status` + `git diff HEAD` + 未跟踪文件摘要（路径 / 大小 / 内容哈希；单文件超过 256 KB 或超出总预算时退化为大小 + mtime，构建产物目录按产物通配符排除）。另有两道失效条件：构建配置签名（脚本 / 参数 / 工作目录 / 变量 / 产物通配符）变化、指纹算法版本（当前 `2`）与记录不一致。三项都通过且产物仍能匹配到时才跳过执行，界面提示「源码未变化」并提供强制构建；升级到新指纹算法后，旧基线会自动失效一次并需要重新构建。`cache: false` 只表示「不跳过构建」，产物新鲜度照常判定（运行入口与构建图标不会因此永远显示过期）。
- **运行旧产物**：能不能运行只看「产物在不在」；「产物是不是当前源码构建的」只负责提示，不再单独决定运行许可。源码已改但未重新构建时按运行能力的 `stale` 决策：`warn`（缺省）仍可运行上次构建，按钮提示「构建于 …，当前源码有改动」；`block` 直接置灰，留给「验证发布包」这类不能含糊的入口；`build` 先构建依赖环境（命中缓存则跳过），成功后再打开产物，构建失败就不启动。
- **状态存储**：能力清单属于工程（可提交、团队共享），源码指纹、算法版本、构建配置签名与执行时间属于本机，存在 `recent_projects.json` 的 `capabilityStates` 字段，不写回工程清单。构建状态 key 规范为 `build.<env>`，读取时兼容重构前按能力 id 存的旧指纹，迁移前记录继续生效。
- **构建历史**：每次成功构建另存一条记录到数据目录的 `build_history.json`（与工程清单、`recent_projects.json` 分开）：完成时间、指纹 / 算法版本 / 构建配置签名、commit / tree / 是否脏、以及**确切产物清单**（路径、大小、mtime、sha256；超过 64 MB 只留大小 + mtime）。保留策略为每个工程 × 环境 20 条、总量 400 条；写入串行 + 原子替换。运行 / 打开优先使用记录里的产物路径，不再靠「目录里最新的文件」猜；构建中的环境会拒绝启动同一个产物。面板的「历史产物」弹窗按构建批次展示时间、commit 与「含未提交改动」，没记录构建信息的旧文件单列在「更早的产物」。
- **执行**：本地构建复用 `QuickToolsService` / `ScriptRunner`，任务来源标为 `appBuild`，日志与产物可在任务中心查看；执行前注入 `DOBUILDER_PROJECT_ROOT=<工程根>`。任务记录同时保存本次构建的源码依据（指纹 / commit / 是否脏），任务卡与复制文本会带上 `commit …`，任务库 schema 同步升到 v3。
- **远程构建（清单 v3）**：构建环境可声明 `runner: "github"`，配 `github: { repo, workflow, ref, inputs, artifact, artifactPath }`，不再配 `script`。执行链：读本机凭据 → 触发 `workflow_dispatch` → 轮询 run 至完成 → 下载并解压 artifact 到落点（逐条校验路径不越界）→ 走与本地构建相同的产物 / 基线 / 历史收口。`artifactPath` 缺省为 `build/dobuilder/<env>`，`artifacts` 通配符指向其中文件。
  - **依据不同**：远程只看「已推送的 commit + workflow inputs」（`GitHubActionsService.evidence`），不把本地未提交改动算进去；本地 dirty 时不会误判远程产物过期。构建配置签名纳入 runner / workflow / ref / inputs，切换执行方式即失效。
  - **凭据链**：`DOBUILDER_GITHUB_TOKEN` → 保险箱 GitHub App → `~/.config/dobuilder/github_token` → `git credential fill`，实现收在 `lib/services/github_access.dart`，GitHub 产物只读查询共用；token 不写清单、不进日志与任务输出，API 错误体也会脱敏。
  - **边界**：应用不自动 push（只读取本地 HEAD 作为依据），触发前弹确认列出仓库 / 工作流 / 分支 / 输入；用户须自行确保 commit 已推送。取消远程 run 走 GitHub API，不是 `taskkill`。
  - **兼容**：v1/v2 清单双读、行为不变；v3 的 `lifecycle.deploy` 升级为容器（`verify` + `manualUrl`），`manualUrl` 也兼容写在 `verify` 内。完整设计见 `engineering-capability-evolution.md`。
- **运行产物**：产物通配符支持 `*` / `?` / `**`（见 `core/artifact_resolver.dart`），面板可查看全部历史产物。
- **运行·长驻入口**：`mode: "server"` / `"static"` 有三种启动方式，按清单字段决定——① `runner` 内置运行器（`flutter-web` / `go` / `java`，见下）；② `staticRoot` 由内置静态服务器托管；③ 工程自带 `script`。启动后按 `url` 的 host/port 轮询 TCP（配了 `healthUrl` 则改按 HTTP 健康检查），最多等 120s，就绪再用系统浏览器打开；面板上可「停止运行」（结束进程树）。

#### 内置运行器（`runner`）

`run` 能力可以不自带脚本，直接声明运行器类型，由 LGroup 负责检测工具链、构造命令、预检端口与等待就绪（注册表见 `packages/app_kit/lib/models/serve_runner.dart`）：

| `runner` | 适用 | 启动命令 | 端口 |
| --- | --- | --- | --- |
| `flutter-web` | 运行 · server | `flutter run -d web-server --web-hostname 127.0.0.1 --web-port <port>` | 必需 |
| `go` | 运行 · server | `go run .` | 必需（写进 `PORT` / `SERVER_PORT` 环境变量） |
| `java` | 运行 · server | `java -jar <artifact>` | 必需（同上，产物取自 `artifacts`） |
| `flutter-windows` | 运行 · artifact | 直接启动产物 exe | 不需要 |

```jsonc
{
  "id": "dev_web",
  "kind": "run",
  "mode": "server",
  "runner": "flutter-web",
  "workingDirectory": "ui/admin", // 相对工程根；缺省工程根
  "port": 8123,                    // 缺省或 "auto" 为自动分配
  "url": "http://127.0.0.1:8123",  // 自动分配时端口会被改写成实际值
  "healthUrl": "/healthz"          // 可选：按 HTTP 判就绪，而非只探 TCP
}
```

规则：

- `runner` 与 `script` 互斥；同时配置时按运行器执行，清单校验记一条警告。
- 未知运行器 id 会让该能力失效（不静默回退成脚本能力），日志列出可用值。
- 固定端口会在启动前预检：被占用时直接报「已被 PID x（进程名）占用」，不再只抛出裸的 10048；`port: "auto"` 由系统分配。
- `run` + `flutter-windows` 缺产物时按 `stale: "build"` 先构建，再启动。
- 运行器起的是「运行预览」：不提供热重载 / 断点，改码后需停止再启动；需要热重载仍走 IDE。

#### 部署器（`lifecycle.deploy.deployer`，P3 定形）

部署侧沿用运行器的注册表模式，生命周期固定为 `detect → transfer → activate → rollback`：

```jsonc
{
  "lifecycle": {
    "deploy": {
      "deployer": {
        "id": "ssh-scp",              // ssh-scp / docker / cloud
        "environment": "release",     // 用哪个构建环境的产物
        "remotePath": "/var/www/app",
        "host": "deploy.example.com"  // 非敏感配置
      }
    }
  }
}
```

- 契约与注册表在 `packages/app_kit/lib/models/deployer.dart`；清单里的凭据键（`password` / `privateKey` / `token` / `accessKey`，以及 `*key` 结尾的键）在解析时**剥离并记警告**——凭据只能来自本机凭据库，不进团队共享清单。
- 未知部署器只丢弃该字段并列出可用 id，`verify` / `manualUrl` 等其余部署配置不受影响。
- **本阶段只定形**：`kDeployerImplementations` 为空，执行前必须用 `isDeployerImplemented` 拦截并提示「已定形但尚未实现」；不会发生任何真实传输或远端写入。

#### 脚本契约

能力只负责「起进程 + 看退出码 + 找产物 / 打开网址」，业务逻辑在工程自己的脚本里：

- **可执行类型**：`.bat` / `.cmd` / `.exe` 直接由 cmd 调用；`.ps1` 经 `powershell -NoProfile -ExecutionPolicy Bypass -File` 启动；`.dart` 经 `dart run "<script>" <args>` 启动（包解析由工作目录里的 `.dart_tool/package_config.json` 决定）。
- **工作目录**：`workingDirectory` 为空时 cwd 是脚本所在目录；非空时按相对工程根（或绝对）解析。Dart 脚本若依赖包，应显式设为包根（如 `ui/geo-client`）；其他脚本可用自身位置（批处理 `%~dp0`、PowerShell `$PSScriptRoot`）定位仓库，不依赖调用方 cwd。
- **参数**：逐个作为独立 argv 透传；脚本路径与参数不能包含引号或换行。
- **成功判定**：退出码 `0` 记为成功。构建若配了产物通配符却在退出码 0 时匹配不到产物，不会写入指纹基线，避免把空跑当成成功。
- **路径写法**：脚本路径与产物通配符都可写绝对路径，或相对工程根的路径（`core/build_paths.dart`）。
- **取消**：没有固定超时；在任务中心取消会结束整个进程树（`taskkill /T /F`）。

#### 远端版本对比

部署验证作为「生命周期·部署验证」声明：v2 写在 `lifecycle.deploy`（见上），v1 兼容根节点里与 `capabilities` 平级的 `remoteVersion`。它让工程支持「远端部署版本 vs 本地代码」的只读对比（详见 `doc/version-diff-plan.md`），不属于 `CapabilityKind` 执行型能力：

```jsonc
{
  "version": 1,
  "remoteVersion": {
    "scheme": "file",            // file = 静态 version.json；endpoint = 服务端接口
    "url": "https://inputstorycreator.pages.dev/version.json",
    "commitField": "commit",      // 可选，默认 commit
    "headers": {},                // 可选，仅放非敏感项；token 不要写这里
    "manualUrl": "https://github.com/zmobs/InputStoryServer/actions" // 可选：手动部署入口网页
  },
  "capabilities": [ /* 不变 */ ]
}
```

- **可省略 = 默认绿**：缺失即代表该工程不参与对比，UI 不显示入口（不部署的工程直接不写）；此时「生命周期·部署验证」默认视为已部署成功，主状态不会因缺部署验证标「待部署」。主状态优先级里「待构建」高于「待部署」——先把本地产物构建出来，再谈线上一致。
- **声明式真源**：由工程作者手写、可提交、团队共享；LGroup 只读取，不代写清单、不自动识别、不生成脚手架。
- **比对原语是 git commit**，不是构建用的源码指纹（后者含未提交改动，远端算不出）。`version.json` / `/api/version` 必须携带构建时的 commit。
- **只读**：对比本身仅 HTTP GET + 本地 `git rev-parse / cat-file / rev-list --left-right --count`，不 fetch、无 Git 写操作；远端 commit 不在本地时，弹窗里给「获取远端更新」（只更新 remote-tracking ref）后重试，也可继续用外部工具 fetch。
- **只显示计数**：已同步 / 本地落后 / 本地超前 / 已分叉 + 「远端独有 N · 本地独有 M」，不列提交。
- **手动部署（可选）**：配 `manualUrl` 后，工程列表的部署弹窗与能力面板的部署验证区块会出现「手动部署」按钮，点击用系统浏览器打开该网页，由用户在页面里自行触发（如 GitHub Actions 的 Run workflow）；LGroup 不代为调用部署接口。`manualUrl` 仅接受 http / https 绝对地址，非法时只丢弃该字段并写日志，不影响版本对比。
- 入口在能力面板（`project_capability_panel.dart`）「生命周期」段的部署验证区块，以及工程列表卡片上的部署徽标；`scheme` 非法或 `url` 非 https（本机 http 除外）会被忽略并写日志。
- **未部署判定**：只有远端明确返回 HTTP 404 / 410 时才标「未部署」；DNS 失败、断网、超时、解析失败等无法区分「没部署」和「暂时连不上」，标「检查失败」并把原因放进悬停提示。
- **列表侧取数**：工程列表加载完成后按工程后台对比（有缓存不重复请求），切换 Tab 复用缓存，手动刷新才强制重新取数；结果只存在内存里，不落盘，重启应用后重新检查。

## 分身端的本机工程能力（无 UI 入口）

分身端侧栏只保留「分身对话」，不再挂载 `ProjectsPage`。本机工程仓储仍由 `AgentRuntime` 装配，供 daemon 执行派发任务使用，与主力端数据源无关：

- 分身组合根 `AgentRuntime` 在 `agent/projects/` 下装配独立的 `ProjectRepository` / `TaskCenterService` / `QuickToolsService` / `ProjectCapabilityService`；最近工程、分组、任务记录与脚本日志都写在这个子目录，不碰 `AgentSettings` 的 `agent/config.json`，也不碰主力端数据目录。
- `ProjectsPage` 的 `capabilityService` / `quickTools` 与 `QuickToolsService` 的 `taskCenter` 均为可选注入：不传时沿用全局单例；这些服务类仍由分身组合根注入给 daemon 侧执行，页面本身不再在分身端出现。
- Git 保持只读查看（既有 `push` / `fetch` 例外不变）；macOS 上 `.sh` / `.dart` 可用，`.ps1` 明确拒绝。
- 本机工程能力不进 `kSatelliteCapabilityIds`，主力端不能远程派发 `project.list` / `git.status` 命令分身。边界契约见 `dual-artifact-design.md` §4.4。

## 扩展约束

后续如果确实需要加入 Git 写操作，应作为独立能力重新评估，至少需要：

- 明确的用户确认和操作预览；
- 失败恢复 / 撤销路径；
- 操作后的状态刷新与并发保护；
- 对合并冲突、分离 HEAD、浅克隆等特殊仓库状态的处理。

除已开列的 `git push` 与 `git fetch` 两个例外，工程 Tab 内新增功能应继续保持只读，不得直接调用 `git add`、`git commit`、`git reset`、`git checkout`、`git pull`、`git merge`、`git rebase` 等写命令。若要再开例外（尤其是会改工作区的 `git pull`），按上面的清单重新评估。
