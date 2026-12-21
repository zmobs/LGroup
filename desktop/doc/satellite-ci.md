# 分身 worker 的 CI 构建（私有源码 + 公开仓免费额度）

`lg-agent-worker` 源码私有，但三平台产物由公开的 `LGroup` 仓库构建：公开仓的标准 runner
不计分钟（Windows ×2、macOS ×10 都不计），私有仓只承担源码托管。

## 一次性配置

在 `LGroup`（公开仓）的 **Settings → Secrets and variables → Actions** 里加：

| 类型 | 名称 | 值 |
| --- | --- | --- |
| Variable | `WORKER_REPO` | 私有 worker 的 `owner/repo`（默认 `zmobs/dobuilder-agent-worker`） |
| Secret | `WORKER_REPO_TOKEN` | fine-grained PAT，**只**勾该仓库的 `Contents: Read` |

不要给它写权限、不要勾别的仓库。workflow 只做 `actions/checkout`，不推送任何东西。

## 触发方式

- 手动：Actions → **Build satellite worker** → Run workflow，填 `worker_ref`（commit / 分支 / tag）
- 打 tag：`git push origin worker-v1.2.3` 自动触发

只在 `workflow_dispatch` 和 tag 上触发，**不要**加 `pull_request` / `pull_request_target`：
fork 的 PR 拿不到 secret，但错误的触发器会让凭据暴露给可被外部修改的代码。

## 产物

- 名称：`dobuilder-agent-<platform>-<worker sha7>`，保留 14 天
- 内容：`dist/linux`、`dist/windows`、`dist/macos` 整目录
- 公开仓的 Actions artifact 不是私有分发通道；正式分发仍走自建产物服务器
  （`ARTIFACT_SERVER` / `ARTIFACT_TOKEN`），或把产物搬到私有 Release。

## 本地打包时怎么对上

`desktop/scripts/package_worker_windows.ps1` 按这个顺序找 worker：环境变量
`DOBUILDER_WORKER_DIR` → 工作区兄弟目录 `../../lg-agent-worker` → 旧的仓内目录。

它还会校验 `scripts/worker_release.json` 里的 `commit` 与实际 worker HEAD 一致：换版本后
要把该字段改成新构建的 commit，否则打包会直接报 mismatch（本地调试可加 `-AllowDirty`）。

`build_windows.ps1` 在没有 worker 时不会失败：加 `-SkipWorkerBuild` 会跳过 worker 打包，
产出不含分身的纯主终端包。
