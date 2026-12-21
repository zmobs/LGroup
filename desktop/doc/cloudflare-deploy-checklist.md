# Cloudflare 云端服务部署清单（手动）

面向 Windows + PowerShell，按默认资源名走：

| 资源 | 名字 | 来源 |
| --- | --- | --- |
| Worker | `dobuilder-chat` | [wrangler.toml](wrangler.toml) `name` |
| D1 数据库 | `dobuilder-chat` | [wrangler.toml](wrangler.toml) `database_name` |
| R2 存储桶 | `dobuilder-chat-files` | [wrangler.toml](wrangler.toml) `bucket_name` |
| 生产域名 | `https://chat.laizutuan.com` | Worker 的自定义域（`wrangler.toml` 的 `routes`） |

> 2026-12-12 起统一到 `laizutuan.com`：Worker 用 `chat.laizutuan.com`，替身网页用
> `dobuilder.laizutuan.com`。旧的 `dobuilder.inputstory.com` 已解绑；客户端里存下的
> 旧地址会在规范化时自动换成新域名（`kLegacyChatServerHosts`，同一套 Worker/D1，
> Terminal Token 仍有效，不必重新配对），只有还停在旧版本的客户端才需要重新构建。
> InputStory 的 `inputstory.com` / `creator.inputstory.com` 属于另一个产品，
> 不在这次迁移范围内。

这个清单只管 server 侧部署；客户端「云端」页只负责使用（聊天与文件），
不读 Cloudflare 管理 API，也不需要额外的 API Token。

> **重要**：`wrangler` 用浏览器 OAuth 登录即可，无需任何 Cloudflare API Token。

---

## 0. 前置检查

```powershell
node -v
npm -v
```

- Node 20 LTS 或更新（`wrangler 4` 的建议版本）。
- 登录 Cloudflare 的账号用你自己的账户；后续客户端只按 Worker 地址连接，
  不校验账户 ID，但资源必须建在这个账户下才能被 Worker 使用。
- 账户需能使用 Workers / D1 / R2 / Durable Objects，且已启用 R2
  （Dashboard → R2 → 开通；免费额度内不收费，但要绑付款方式）。
  Durable Objects（`Room` 类，SQLite 存储）若提示未开通，按 Dashboard 提示启用。

## 1. 生成 ADMIN_TOKEN 并存进保险箱

这是 Worker 管理员口令（客户端自动申领终端凭据时用），只写进 Worker secret，不进仓库。

```powershell
$bytes = New-Object byte[] 32
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
($bytes | ForEach-Object { $_.ToString('x2') }) -join ''
```

把输出（64 位十六进制）存到 DoBuilder 保险箱，例如 `cloudflare` 条目的备注或独立字段。
后面第 6、9 步都要用它。

## 2. 安装依赖并登录

```powershell
cd D:\DQQ\DoBuilder\server
npm install
npx wrangler login
npx wrangler whoami
```

`whoami` 输出里检查 Account 是不是 `f8f3963…`。不是的话：

```powershell
npx wrangler logout
npx wrangler login
```

## 3. 建 D1 并填 database_id

```powershell
npx wrangler d1 create dobuilder-chat
```

输出里有一行 `database_id = "xxxxxxxx-..."`。把它复制到
[wrangler.toml](wrangler.toml) 第 14 行，替换 `REPLACE_WITH_YOUR_D1_DATABASE_ID`：

```toml
database_id = "刚才复制的 id"
```

如果提示 **已存在同名数据库**，不要重复建，直接取 id：

```powershell
npx wrangler d1 list
```

## 4. 建 R2 存储桶

```powershell
npx wrangler r2 bucket create dobuilder-chat-files
```

提示已存在就复用，不要改名（名字要和 `wrangler.toml`、应用设置一致）。

## 5. 建表（D1 迁移）

```powershell
npm run db:migrate:remote
```

提示 `About to apply N migrations` 时输入 `y`。会执行
[0001_init.sql](../lg-server/migrations/0001_init.sql)（`terminals`）、
[0002_usage.sql](../lg-server/migrations/0002_usage.sql)（`usage_daily`）、
[0003_avatar.sql](../lg-server/migrations/0003_avatar.sql)（`terminals.avatar`，终端聊天室换头像用）、
[0004_pairing.sql](../lg-server/migrations/0004_pairing.sql)（配对码）、
[0005_server_owner.sql](../lg-server/migrations/0005_server_owner.sql)（主终端）、
[0006_terminal_slots.sql](../lg-server/migrations/0006_terminal_slots.sql)（终端名额）、
[0007_slot_capabilities.sql](../lg-server/migrations/0007_slot_capabilities.sql)（名额能力）和
[0008_slot_bot_identity.sql](../lg-server/migrations/0008_slot_bot_identity.sql)（名额即机器人：`chat_enabled` / `approval_mode` / `bot_id`）。
后续迁移（0009–0014）一并执行，其中
[0013_slot_allow_write_auto.sql](../lg-server/migrations/0013_slot_allow_write_auto.sql)
给名额加 `allow_write_auto`：自动审批模式下是否允许复核器放行写操作（默认关）；
[0014_slot_allow_medium_auto.sql](../lg-server/migrations/0014_slot_allow_medium_auto.sql)
加 `allow_medium_auto`：是否允许自动批准 L2（部分可逆）写操作（默认关）。

验收：

```powershell
npx wrangler d1 execute dobuilder-chat --remote --command "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"
npx wrangler d1 execute dobuilder-chat --remote --command "PRAGMA table_info(terminal_slots)"
```

应能看到 `terminals`、`usage_daily`、`terminal_slots` 等表；`terminal_slots` 的列里应有
`chat_enabled`、`approval_mode`、`bot_id`、`allow_write_auto`、`allow_medium_auto`。

## 6. 写管理员口令

```powershell
npx wrangler secret put ADMIN_TOKEN
```

粘贴第 1 步生成的口令后回车（交互式输入，不要用管道，避免带上换行符）。

验收：

```powershell
npx wrangler secret list
```

应列出 `ADMIN_TOKEN`。

## 7. 部署

```powershell
npm run deploy
```

首次部署会按 `wrangler.toml` 的 `[[migrations]]` 创建 Durable Object 类 `Room`。

`npm run deploy` 会先读取当前 `git rev-parse HEAD` / 分支 / 时间，通过 `--var`
注入 `BUILD_COMMIT` / `BUILD_BRANCH` / `BUILD_TIME`，部署后 `/api/version`
即可返回这些信息，供 DoBuilder 工程列表对比「线上部署版本 vs 本地代码」。
**不要绕过脚本直接 `wrangler deploy`**，否则线上不会带版本信息，`/api/version`
会返回 503。

从输出里记下地址。生产环境走自定义域：

```
https://chat.laizutuan.com
```

`workers.dev` 子域（`https://dobuilder-chat.zmobs0.workers.dev`）保留作备用与直连调试。
自定义域在 Dashboard → Workers → `dobuilder-chat` → Settings → Domains & Routes 绑定，
DNS 由 Cloudflare 自动生成（当前解析到 Cloudflare 代理地址）。

## 8. 验证服务可达

```powershell
curl.exe https://chat.laizutuan.com/health
```

期望返回 `{"ok":true,"time":...}`。

再验证部署版本接口：

```powershell
curl.exe https://chat.laizutuan.com/api/version
```

期望返回 `{"commit":"<部署时的 HEAD>","branch":"...","builtAt":"..."}`；
返回 503 说明这次部署没有走 `npm run deploy`，缺少版本变量。

打不开时依次查：URL 是否抄错、Worker 是否真的部署（`npx wrangler deployments list`）、
自定义域是否绑定（Dashboard → Workers → 该 Worker → Settings → Domains & Routes），
以及 `workers.dev` 子域是否开通（部分网络访问不到 `*.workers.dev`，此时用自定义域验证）。

## 9. 把 ADMIN_TOKEN 存进保险箱

服务端**不分发网页管理后台**（`/admin` 返回 404），终端凭据由客户端自动申领。

打开保险箱里 `cloudflare` 那条密码 →「授权配置」，添加字段 `adminToken`
（值为第 1 步生成的口令），并把字段开关设为「允许」。
字段名要与 `chat_credential_settings.dart` 的 `adminTokenField` 一致（默认 `adminToken`）。

## 10. 接进应用

1. 设置 → 云端服务 → **服务器地址**：`https://chat.laizutuan.com`
   （只填到域名，不要带 `/` 或 `/admin`；应用会自动去掉末尾斜杠）。点「保存地址」。
   客户端默认值 `kDefaultChatServerUrl`（`lib/models/chat_models.dart`）就是它，
   本机没改过地址时不用手填。
2. 打开保险箱，切到「云端」分区。客户端会自动从保险箱取 `adminToken`，
   调 Worker 的 `/admin/api/terminals` 申领本机终端凭据，Token 生成后
   **直接加密写入本机凭据文件**（DPAPI），不经过网页与剪贴板，并自动连上聊天。
   之后启动只需凭据仍在本地，不会重复生成。

## 11. 期望结果

云端页直接进入聊天界面，顶部状态显示「已连接」，可发消息与上传文件。

---

## 以后更新服务

改了 `server/src/*` 或迁移后：

```powershell
cd D:\DQQ\DoBuilder\server
npm run db:migrate:remote   # 只有新增迁移时才需要
npm run deploy
```

不需要重建 D1 / R2，也不会丢数据。

如果这次改动包含新增终端聊天室预设头像：先部署服务端（`src/shared.ts` 的白名单），
再发布客户端；顺序反过来会让新头像被服务端回退成默认头像。

## 常见报错对照

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `This Worker does not exist on your account.` | Worker 名不对 | `npx wrangler whoami` 查账户；确认 `wrangler.toml` 里 `name = "dobuilder-chat"` |
| `wrangler r2 bucket create` 报未开通 R2 | 账户没启用 R2 | Dashboard → R2 开通并绑付款方式 |
| `d1 create` 报已存在 | 之前建过 | `npx wrangler d1 list` 取 id 填进 `wrangler.toml` |
| 申领终端提示“服务器未配置 ADMIN_TOKEN” | secret 没写成功 | 重做第 6 步，`npx wrangler secret list` 验收 |
| 申领终端提示“管理员口令无效” | 保险箱里的口令与 secret 不一致（多了空格/换了值） | 重做第 6、9 步，注意不要带换行 |
| 申领终端提示“读取管理员口令失败” | 保险箱没配 `adminToken` 字段或没设为「允许」 | 按第 9 步添加字段并打开开关 |
| 应用连不上云端（WebSocket 失败） | 服务器地址写成带 `/admin`、或 http/https 不匹配 | 设置里改成纯域名，重新连接 |
| 部署报 Durable Objects 相关错误 | 账户未启用 DO 或迁移类名冲突 | 按 Dashboard 提示启用；`[[migrations]]` 的 `new_sqlite_classes` 不要改 |

---

## 替身（stand-in）部署

替身由两部分组成：Worker 上的 `/api/standin/*` 与 `role=proxy` 控制面（跟 Worker 一起部署），
以及独立托管的替身网页（Flutter Web）。网页走 Cloudflare Pages，与 Worker 跨域，
Worker 的 CORS 已经是 `*`，不需要额外配置。

```powershell
# 1) 迁移（新增 0011_standin.sql 时必须先执行）
cd D:\DQQ\DoBuilder\server
npm run db:migrate:remote

# 2) 部署 Worker
npm run deploy

# 3) 构建并发布替身网页
cd D:\DQQ\DoBuilder\stand_in
flutter pub get
flutter build web --release --no-wasm-dry-run
cd ..\server
npx wrangler pages deploy ..\stand_in\build\web --project-name dobuilder-standin --branch main
```

- 替身网页地址：`https://dobuilder.laizutuan.com/`（自定义域，绑在 Pages 项目 `dobuilder-standin`；
  备用 `https://dobuilder-standin.pages.dev/`。首次部署会创建 Pages 项目）。
- **部署前确认工作区干净**：`wrangler d1 migrations apply` 会执行 `server/migrations/` 下所有
  未执行的迁移，包括别人未提交的文件；建议从 `git worktree` 的干净 `main` 部署。
- 替身的模型解析走 `/api/standin/llm` 中转时，默认只允许常见 OpenAI 兼容域名
  （见 `server/src/standin.ts` 的 `DEFAULT_LLM_HOSTS`）；要加别的域名用 `wrangler secret`/`vars`
  配 `STANDIN_LLM_HOSTS`（逗号分隔）。Key 只在请求头里经过 Worker，不落库、不记日志。
- 验收：
  - `curl https://chat.laizutuan.com/api/version` 的 `commit` 与部署的 `main` 一致；
  - `POST /api/standin/codes`、`POST /api/standin/llm` 无凭据返回 `401`；
  - 网页根路径返回 `200`；
  - 主终端「终端平台 → 替身」发码，手机打开网页输码，能接管并收到 `ready.control.holder=proxy`；
  - 替身网页里配置模型后，`@分身` 能解析出动作；未配置时回可读错误，仍可用「派发」按钮。
