# 插件发布 CLI（pluginctl）

> 状态：本地打包直传市场已落地（2026-12-17）；GitHub Release 路径保留为原生构建插件的可选通道
> 纯 Dart 包 `packages/plugin_publish_core` + `dist/pluginctl/pluginctl.exe`
> 相关：[plugin-repo-convention.md](./plugin-repo-convention.md)（仓库/产物约定）、
> [plugin-market-integration.md](./plugin-market-integration.md)（市场接口）、
> [plugin-marketplace-plan.md](./plugin-marketplace-plan.md)（整体方案）、
> [plugin-cleanup-spec.md](./plugin-cleanup-spec.md)（包内清理规则）。

---

## 0. 它是什么，不是什么

`pluginctl` 是**发布工具**，不是市场里可安装的插件：

- **纯声明式 / QuickJS 插件（默认路径）**：`pluginctl ship <目录> --version X.Y.Z`
  在本地校验、打成平台无关 zip（`universal`）、生成 SHA256，然后调市场的
  register → PUT 版本信息 → PUT zip → publish。**不需要 GitHub 仓库、tag、Actions
  或 GitHub token**；
- **原生构建插件（可选）**：仍可用 GitHub 仓库 + Actions 出多平台 zip，再通过
  `pluginctl release` / `publish` / `ship --github` 同步 Release 到市场；
- 插件身份是稳定的反向域名 id，一个版本只发布一次；已发布版本不可覆盖，修 bug 升版本号。

`pluginctl` 负责校验本地包、打包、上传与市场上架，不负责把插件写进应用安装包。

---

## 1. 构建

```powershell
powershell -NoProfile -File scripts/build_plugin_cli.ps1
# 产物：dist\pluginctl\pluginctl.exe
```

macOS / Linux：

```bash
dart compile exe packages/plugin_publish_core/bin/pluginctl.dart -o dist/pluginctl/pluginctl
```

---

## 2. 配置与凭据

配置按「显式参数 → 环境变量 → `~/.config/dobuilder/` 文件 → 默认值」解析。

| 项 | 来源 | 说明 |
| --- | --- | --- |
| 数据目录 | `--data-dir` → `config.json` 的 `dataDirectory` → `<root>/data` | 台账 `plugin_repos.json` 在这里 |
| 市场地址 | `--server` → `DOBUILDER_SERVER_URL` → `config.json` 的 `plugins.cloudflare_chat.serverUrl` → `https://chat.laizutuan.com` | 本地 `ship` / `publish` / `login` 需要 |
| 本机发布代理（推荐） | 管理台登录 owner 后自动监听 127.0.0.1；`<数据目录>/plugin_publish/{broker.json,keypass.txt}` | CLI 自动发现并复用管理台登录态；口令在管理台「CLI」分区里生成，默认 15 分钟、最长 60 分钟，退出登录即失效 |
| 市场登录态（回退） | `pluginctl login` 写入 `~/.config/dobuilder/market_session.json` | 没有管理台时用；只申请 `plugin_publish` 受限权限（不能重置账号/认领终端），只存轮换 refresh |
| 应急管理员口令 | `DOBUILDER_MARKET_ADMIN_TOKEN` → `~/.config/dobuilder/market_token` | 与服务端 `ADMIN_TOKEN` 相同；服务端必须显式设置 `MARKET_ALLOW_ADMIN_TOKEN=1` 才接受，平时不要配置 |
| GitHub 令牌 | `DOBUILDER_GITHUB_TOKEN` → `GH_TOKEN` → `~/.config/dobuilder/github_token` → `git credential fill` | **仅** `release` / `publish` 的 GitHub 分支 / `ship --github` 需要；纯声明式 / QuickJS 插件可完全不配置 |

**令牌不要放命令行参数**：会进进程列表和 shell 历史。文件权限按本机用户保护即可。
`--code` 只用于自动化传入一次性验证码，交互登录时直接按提示输入即可。

### GitHub 令牌最小权限

- 经典 PAT：`repo` + `workflow`（推送 `.github/workflows/*` 需要 `workflow`）；
- 细粒度 PAT：`Administration: Read and write`（建仓）、`Contents: Read and write`
  （推 tag/Release）、`Workflows: Read and write`。

组织仓库建议用 GitHub App 安装令牌；个人账号建仓需要个人 PAT（GitHub 的
`POST /user/repos` 不接受安装令牌）。本 CLI 只认上面的环境变量/文件，不碰保险箱。

---

## 3. 命令

### 3.0 从模板起一个本地插件：`init`（GitHub 仓库可选）

纯声明式 / QuickJS 插件直接在本地起目录即可：

```bash
pluginctl init com.example.demo --dir ./plugins/com.example.demo \
  --from plugin-template --name 示例插件 --description "..." --version 1.0.0
# 改 manifest.json / ui.json / 资源后，校验并本地打包上架
pluginctl validate ./plugins/com.example.demo
pluginctl test ./plugins/com.example.demo
pluginctl ship ./plugins/com.example.demo --version 1.0.0
pluginctl smoke com.example.demo --version 1.0.0
```

> `render: "script"` 的 `validate / test / pack / ship` 会真实执行 `onLoad` + `render`
> 并过协议校验，需要本机 Node（`NODE_EXE` 可覆盖）。缺 Node 会直接失败；应急跳过
> 用 `DOBUILDER_SKIP_SCRIPT_UI_RENDER=1`（官方发布脚本为 `-SkipUiRenderCheck`）。
>
> `test` 额外检查 `plugin.call` / `ui.action` 字符串与 manifest 声明是否一致、执行
> 一次「打包 zip → 解包 → 重新校验」往返冒烟，并在插件存在 `tests/*.test.mjs` 时用
> `node --test` 运行（`--require-tests` 要求必须有测试；`--update-snapshots` 更新组件树快照；
> `--all --plugin-root <目录>` 批量跑整个插件仓库）。插件测试共享工具见 `lg-plugin/_testkit/`。
>
> `smoke <id> [--version X] [--target windows-x64]` 是发布后冒烟：从市场 resolve → 下载
> 当前平台产物 → 校验 SHA256/大小 → 解包并重新跑 `loadPluginPackage`；官方批量发布脚本在
> `ship` 后会自动执行。

需要把源码托管到 GitHub（例如原生构建插件、或协作/版本管理）时再建远端：

```bash
pluginctl repo create com.example.demo --owner my-org \
  --template my-org/dobuilder-plugin-template
pluginctl clone com.example.demo --dir ./plugins/com.example.demo
# 或已有本地目录时：push 完成提交与推送
pluginctl push ./plugins/com.example.demo --message "feat: 示例插件 1.0.0"
# 原生插件走 GitHub 构建；纯 JS 插件仍可本地 ship
pluginctl ship ./plugins/com.example.demo --version 1.0.0 --github
```

`init` 只复制模板并改写 `manifest.json` 的 `id` / `name` / `description` /
`version`，不初始化 git；目标目录非空时默认拒绝，`--force` 才覆盖。

`push` 会：目录不是 git 仓库时 `git init -b main` → 没有 origin 时用 `--repo`
拼 `https://github.com/<owner>/<name>.git` 添加 → `git add -A` → 有改动才提交 →
`git push -u`。已有 origin 与 `--repo` 不一致直接拒绝。

### 3.1 本地打包：`pack`

```bash
pluginctl pack ./plugins/com.dobuilder.opencode --version 1.0.0
# 生成 <插件目录>/dist/<id>-<version>-universal.zip 与同名 .sha256
pluginctl pack ./plugins/com.dobuilder.opencode --version 1.0.0 --out dist/plugins
```

只读本地文件，不需要配置、令牌或网络。跳过 `.git` / `.github` / `dist` /
`node_modules` / 测试目录等非运行期文件；`manifest.json` 引用的 UI、清理规则、
脚本、面板卡片/配置界面和 icon 一定会被打进包内。

### 3.2 日常：`ship`（默认本地直传）

发布凭据按以下顺序自动选择，不用每次手动指定：

1. **管理台本机代理**（推荐）：管理台登录 owner 后自动挂载 loopback 代理；在
   「CLI」分区里生成短期 CLI 口令后，`pluginctl ship` 直接复用该登录态。
   口令默认 15 分钟、最长 60 分钟；退出登录、撤销口令或管理台关闭即失效。
   代理放行管理台登记过的路径，敏感写入需要管理台人工确认。
2. **本机受限登录**（无管理台时）：
   ```bash
   pluginctl login --email you@example.com     # 按提示输入认证器验证码
   pluginctl ship ./plugins/com.dobuilder.opencode --version 1.0.0
   pluginctl logout
   ```
   只申请 `plugin_publish` 权限，泄露也接不了服务器。
3. **应急管理员口令**：服务端显式设置 `MARKET_ALLOW_ADMIN_TOKEN=1` 时才会接受，
   不用于日常发布。

`ship` 等价于 `pack` + 市场 `register → PUT 版本信息 → PUT 产物 → publish`，
不需要 GitHub token、git 仓库和 `v*` tag。`--repo` 只作为可选台账信息保留。

原生构建插件仍可显式走 GitHub 路径：

```bash
pluginctl ship ./plugins/com.example.native --version 1.0.0 --github
```

### 3.3 只发 GitHub Release / 只上架 GitHub tag（原生插件可选）

```bash
pluginctl release ./plugins/com.example.native --version 1.0.0
pluginctl release ./plugins/com.example.native --version 1.0.0 \
  --targets windows-x64,macos-arm64 --verify-bytes
```

预检不推送：`--no-push --no-wait`（会建本地 tag，方便先看校验结果）。

```bash
pluginctl publish com.example.native --version 1.0.0
```

需要台账里已有仓库，或显式 `--repo owner/name` 与 `--name/--description`。
只做本地直传时可以完全不带仓库：`pluginctl publish <id> --version X --dir <目录>`
会打包上传，不查询 GitHub。

### 3.3.1 多插件共仓（官方插件推荐）

官方插件可以全部放在一个仓库里，各自一个子目录（例如 `lg-plugin/com.dobuilder.motto`），
构建时按目录分别打包：

`ash
pluginctl ship ./com.dobuilder.motto --version 1.0.1
pluginctl ship ./com.dobuilder.cleaner --version 1.0.0
`

GitHub 路径下，tag 使用 `<插件id>-v<版本>`（`com.dobuilder.motto-v1.0.1`），
避免同一仓库里不同插件的 1.0.0 互相撞 tag；服务端 `market.ts` 的 `parseVersion`
同时兼容老 `v1.2.3` 与新格式。仓库字段在市场上按插件登记，共仓时所有插件填同一个
`owner/repo` 即可。

远程构建要求仓库里有监听 `*-v*` 的 workflow：从 tag 截出插件目录、只打包该子目录，
并产出 `manifest.json` / `ui.json` / `<id>-<version>-<target>.zip` / `.sha256`。
`lg-plugin` 已带 `.github/workflows/release.yml`；管理台「插件 → 发布」也封装了同一条链路。
`ui.json` 缺失的脚本 UI 插件需要一个 `{}` 占位资产，否则市场 `sync` 会拒绝。

### 3.4 建仓库

```bash
pluginctl repo create com.dobuilder.motto \
  --owner dobuilder-plugins \
  --template dobuilder-plugins/dobuilder-plugin-template
```

走 GitHub 模板仓库的 `generate` 接口；模板仓库必须在 Settings 里勾选
**Template repository**。默认私有，`--public` 可改。建完把本地代码
`git remote add origin ... && git push -u origin main` 即可。

### 3.5 状态与自检

```bash
pluginctl status                 # 人读表格
pluginctl status --json          # 给脚本/AI
pluginctl status com.dobuilder.motto --json
pluginctl doctor
```

`status` 合并四份信息：台账、GitHub Release 资产数、市场 published 版本、
本机 `<数据目录>/plugins/installed.json` 的安装版本。

### 3.6 撤销

```bash
pluginctl revoke com.dobuilder.motto --version 1.0.0 --reason "崩溃，请升级"
```

### 3.7 首个真实闭环（2026-12-14）

- 模板仓库：`zmobs/dobuilder-plugin-template`（私有，已勾选 Template repository）；
- 插件仓库：`zmobs/com.dobuilder.motto`（私有）；
- `v1.0.1` Release 由 GitHub Actions 产出 8 个资产（3 平台 zip + `.sha256` +
  `manifest.json` + `ui.json`）；
- 市场 `com.dobuilder.motto` 1.0.1 已 published；
- 客户端用生产市场真实下载 → SHA256 校验 → 安装 → `PluginHost` 可用，已跑通；
- Worker 需配置 `MARKET_GITHUB_TOKEN`（私有源仓必需；公开仓也建议配，避免匿名
  GitHub API 限流导致 `sync` 返回 502/403）。

---

## 4. 输出与退出码

`--json` 统一信封：

```json
{"ok":true,"data":{...}}
{"ok":false,"code":"release_invalid","error":"Release 资产不合格：..."}
```

| 退出码 | 含义 |
| --- | --- |
| 0 | 成功 |
| 2 | 参数错误 |
| 3 | 凭据缺失/无效 |
| 4 | 网络或 GitHub 接口错误 |
| 5 | Actions 构建失败/超时、git 失败 |
| 6 | Release 资产不合格 |
| 7 | 市场状态冲突 |
| 8 | 本地插件包校验失败 |
| 9 | 台账/市场找不到 |

---

## 5. 常见失败

| 现象 | 原因 |
| --- | --- |
| `工作区有未提交改动` | GitHub 路径（`release` / `ship --github`）复用 git tag；本地 `ship` 不需要 git |
| `tag vX 已存在且指向...` | 已发布版本不要重发；升版本号 |
| `Actions 构建未成功` | 看输出里的 run URL；修 `release.yml` 后发新版本 |
| `Release 缺少 manifest.json / ui.json` | workflow 没把这两份放进 Release |
| `缺少 xxx.zip.sha256` | CI 没生成旁路；见 `plugin-repo-convention.md` §2.2 |
| `缺少或无效的 x-plugin-sha256 头` | 本地直传客户端没有把 zip 摘要放进请求头 |
| `已发布的版本不可覆盖` | 直接上传只能更新草稿版本；修 bug 请升版本号 |
| `插件包超过上限` | 本地 zip 超过 `MARKET_MAX_ZIP_BYTES`（默认 100MB） |
| `必须是纯 64 位十六进制` | `.sha256` 里带了文件名或换行之外的文本 |
| `市场同步成功但没有任何产物` | Release 的 zip 名不符合 `<id>-<version>-<target>` |
| `市场返回 502（GitHub API 返回 403）` | Worker 没配 `MARKET_GITHUB_TOKEN`，匿名请求被 GitHub 限流；或 token 失效/无仓库权限。用 `npx wrangler secret put MARKET_GITHUB_TOKEN` 配一个只读 token（公开仓库也建议配，5,000 次/小时） |
| `市场返回 401` | 未登录或登录已失效：在管理台重新生成 CLI 口令，或重新 `pluginctl login` |
| `市场返回 403` | 用了 `ADMIN_TOKEN` 但服务端没开 `MARKET_ALLOW_ADMIN_TOKEN=1`；改用管理台代理或受限登录 |
| `发布口令缺失、无效或已过期` | 在管理台「CLI」分区重新生成 CLI 口令（默认 15 分钟） |
| `当前登录态只能发布插件` | 用了 `pluginctl login` 的受限会话去调管理接口；管理操作请在管理台完成 |
| `无法确定插件仓库` | 没配 origin，也没传 `--repo`，台账里也没有 |

---

## 6. 安全边界

- 令牌只在 HTTP Header 里出现，错误消息统一脱敏（`ghp_*` / `github_pat_*`）；
- 市场发布凭据优先级：**管理台本机代理（短期口令，退出登录即失效）** >
  `pluginctl login`（`plugin_publish` 受限会话，可撤销、可审计到 `owner:<id>`）>
  服务端显式开启的应急 `ADMIN_TOKEN`；
- 代理只监听 127.0.0.1、校验 Host、只代理市场发布路径，不把 owner token 暴露给 CLI；
- 受限会话调用账号重置、终端认领、COS 配置等管理接口一律 403；
- 不把令牌拼进 git remote URL，推送沿用系统 git 凭据/SSH；
- 市场管理员口令与 GitHub 令牌分开，不写进插件仓库的 Secrets；
- `release` 失败不会自动删 tag、不会自动改版本；已发布版本只能靠 `revoke` 撤销；
- 台账写入走临时文件 + 原子替换，损坏时报错而不是静默清空。

---

## 7. 测试与门禁

```bash
cd packages/plugin_publish_core
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze
dart test
```

测试覆盖：配置解析、台账原子读写、GitHub 客户端（模板建仓 / runs 过滤 / Release /
资产下载 / 令牌脱敏）、市场客户端（register 409 / sync / putVersion /
putArtifact / publish / 权限）、Release 校验（缺资产 / 摘要格式 / 版本不一致 /
期望平台 / 字节复核）、git（解析 / tag / init / commit / push / clone）、
模板 init、push 编排、本地打包（universal zip / SHA256 旁路）、
发布编排（本地 shipLocal / release / publish / ship / status）、CLI 信封与退出码。

CI job `plugin_publish_core` 与 `tool/check.ps1` 使用同一条命令。

---

## 8. 后续（不在 P0）

1. App 内「插件发布」页：复用同一 core，补配置、状态与一键发布；
2. Ed25519 签名产物与服务端/客户端验签；
3. 市场撤销列表客户端消费、已安装版本停用；
4. 模板仓库升级检查（`doctor` 比对模板版本）、可复用 workflow；
5. 批量 `status --all` 的漂移报告与导出。
