# GitHub App 安装令牌

远程构建（`GitHubActionsService`）需要的 GitHub 凭据默认按本机链解析。为了让
**保险箱里的私钥**也能参与，这里接了一套 GitHub App：私钥不离开保险箱，进程内签
JWT 换 1 小时安装令牌，令牌只存在内存里。

## 为什么不是 PAT

| | 经典 PAT | GitHub App 安装令牌 |
|---|---|---|
| 有效期 | 可设不过期 | 固定 1 小时 |
| 权限 | 账号级，很难收窄 | 安装范围 + 只能往下调 |
| 泄露后 | 手动吊销 | 自动过期；卸载 App 立即全失效 |
| 审计 | 显示成人 | 显示成 App |

长期秘密从「一把能直接调 API 的令牌」换成「一把只能签令牌的私钥」，且私钥存在
保险箱的密钥项里（`secret: true`）。密钥项默认读不到；只有用户在编辑页显式开启
「允许本机 CLI 读取」并生成 5 分钟 secret keypass 后，才可由本机 CLI 只读，普通
keypass 与远程通道都读不到。

## 配置步骤（一次性）

1. 在 <https://github.com/settings/apps/new> 建 App：
   - **Callback URL / Webhook 全部留空**，Webhook 的 Active 不要勾——桌面端没有公网地址；
   - Repository permissions：`Contents` RW、`Actions` RW、`Workflows` RW、
     `Administration` RW（要建仓库才需要）、`Metadata` RO（强制）；
   - 安装时选 **All repositories**（不然新建的仓库不在可见范围内）。
2. 生成私钥（只能下载一次），安装 App，记下 App ID 与 installation id
   （安装页地址里的数字）。
3. 保险箱里建一条密码凭据（名字随意），自定义选项：

   | 名称 | 类型 | 值 |
   |---|---|---|
   | `app_id` | 普通选项 | App ID（纯数字） |
   | `installation_id` | 普通选项 | 安装实例 id；留空时按安装列表自动解析，装了多个账号必须填 |
   | `private_key` | **密钥项** | 私钥 PEM（用「从文件导入」选 `.pem`） |

判据是「有 `app_id` 选项 + 有带 `PRIVATE KEY` 的密钥项」，与凭据标题无关。

## 运行期

- `GitHubActionsService._resolveCredential()` 的顺序：环境变量 `DOBUILDER_GITHUB_TOKEN`
  → **保险箱 GitHub App** → `~/.config/dobuilder/github_token` → `git credential fill`。
  App 没配好、保险箱锁着、换令牌失败都只是跳过这一层，不影响后面的来源。
- 令牌缓存到 `expiresAt - 5min`，并发调用共用一次请求；换了私钥（缓存键含 PEM
  指纹）立即作废。
- 失败只写 `[GitHubApp]` 日志，消息经 `_redact` 去掉 `gh[pousr]_` / `github_pat_` 前缀串。
- 凭证解析失败**不会**把令牌写进清单、任务输出或构建历史。

## 推送 / 获取也用安装令牌

`GitStatusService.push` / `fetch` 在远程是 **GitHub 的 HTTPS 地址**时，会把安装令牌
交给 git，而不是依赖系统凭据：

- 令牌放进子进程环境 `GIT_CONFIG_COUNT=1` / `GIT_CONFIG_KEY_0=http.https://github.com/.extraheader`
  / `GIT_CONFIG_VALUE_0=Authorization: Basic base64("x-access-token:<token>")`；
- **不用** `-c http.extraheader=...`（令牌会进命令行），**更不** `remote set-url`（令牌会进
  `.git/config`）；
- SSH 远程不管（走公钥，令牌帮不上忙）；
- 令牌推送认证失败时（例如安装时没选这个仓库）**自动退回系统凭据重试一次**，
  不让「配了 App」反而把原本能推的仓库推不动；
- 失败提示与原来一致，令牌不会出现在消息、日志或命令行里。

## 建仓库（不把令牌发出去）

`github.repo.create` 是聊天能力里的一条写动作：模型只能描述「在哪个组织下建什么仓」，
拿不到令牌，也拿不到建仓用的 HTTP 细节。

- 参数：`owner`（组织名）、`name`、`private`（默认 true）、`description`（可选）；
- 执行前必须由本机用户确认（`BotWriteConfirmation`），拒绝就一个请求都不发；
- 先做本地校验（owner / 仓库名 / 描述长度），不合规不发请求；
- 建仓走 `POST /orgs/{owner}/repos` + `auto_init: true`，所以建完就有 README 可以推；
- 失败信息按状态码翻译：404 → 「安装令牌只能建组织仓库」、403 → 「补 Administration
  并重新接受权限」、422 → 「名字可能被占用」。
- 能力默认关闭，要在「能力配置」里打开。

个人账号下建仓库这件事安装令牌做不到（`POST /user/repos` 只收用户身份），
所以要么把仓库建在组织下，要么在凭据里放一个 `user_token`：

| 名称 | 类型 | 内容 |
|---|---|---|
| `user_token` | **密钥项** | 细粒度 PAT：`Administration: Read and write` + `Metadata: Read`，仓库范围必须选 **All repositories**（建新仓库时还不存在，没法按仓库授权），过期设短（7–30 天） |

判定与分流在 `GitHubRepoService._plan`：先用 App 的 JWT 查 `/app/installations`
拿到安装账号，owner 与它同名（大小写不敏感）就走 `/user/repos` + `user_token`，
否则走 `/orgs/{owner}/repos` + 安装令牌。没有 App 配置时，只要配了 `user_token`
也能建自己名下的仓库。确认框会写明这次用的是哪把凭据（「保险箱个人令牌」/
「保险箱 GitHub App 安装令牌」），不使用户在不知情的情况下把权限交给调用方。

## 代码

- `lib/services/github_app_jwt.dart`：PEM（PKCS#1 / PKCS#8）解析 + RS256 签名，
  纯 `BigInt` + `crypto`，不引额外加密库。
- `lib/services/github_app_token_service.dart`：从保险箱读配置、换令牌、缓存、
  错误降级；`tryToken()` 锁箱时返回 null。
- `lib/services/github_repo_service.dart`：建组织仓库、参数校验、状态码翻译。
- `test/github_app_jwt_test.dart`：签出的 JWT 与 OpenSSL 参考签名逐字节一致。
- `test/github_app_token_service_test.dart`：缓存 / 刷新 / 自动解析安装 id /
  多账号 / 401 / 锁箱。
- `test/github_repo_service_test.dart`：建仓参数与失败文案。
- `test/bot_capabilities_test.dart`：`github.repo.create` 的确认与令牌不出机。

## 已知限制

- **个人账号下创建仓库** 用安装令牌做不到（`POST /user/repos` 只收用户令牌），
  要先建在组织下，或改用 App 的用户令牌；建**组织**仓库是 `Administration: write`。
- JWT 有效期上限 10 分钟，`iat` 回拨 60 秒抵时钟漂移。
- App 权限改动后，已安装实例要回安装页点一次接受新权限，否则新权限一律 403。
