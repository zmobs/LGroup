# adminctl（LGroup 管理台本机 CLI）

在管理台登录态下查看管理资源、执行已登记的管理动作，不需要把 `ADMIN_TOKEN`
交给命令行。

## 构建

```powershell
# Windows（产物默认 LGroup/desktop/dist/adminctl/adminctl.exe）
powershell -NoProfile -File ../desktop/scripts/build_admin_cli.ps1

# macOS / Linux
dart pub get
dart compile exe bin/adminctl.dart -o adminctl
```

## 前置条件

1. 打开 LGroup 管理台并登录 owner 账号（管理台没开 / 已退出时 CLI 直接提示）；
2. 在「CLI」分区生成一次性 CLI 口令（默认 15 分钟，最长 60 分钟）。

这个口令覆盖整个管理台的命令行入口，不只是插件发布：只读管理视图与需要
人工确认的敏感写入都用同一份口令；`pluginctl` 发布插件也复用同一个代理。

CLI 读取两个文件，都不落任何长期凭据：

- `<数据目录>/plugin_publish/broker.json`：本机回环端口；
- `<数据目录>/plugin_publish/keypass.txt`：一次性口令。

数据目录解析顺序：`--data-dir` → `DOBUILDER_DATA_DIR` → `config.json` 的
`dataDirectory` → 系统默认目录下的 `data/`。

## 命令

只读：

| 命令 | 说明 |
| --- | --- |
| `adminctl status` | 本机代理与登录状态 |
| `adminctl keys [list] [--json]` | 签名密钥状态（应用中心 / 插件市场 / 工作日） |
| `adminctl apps [list] [--json]` | 应用中心目录 |
| `adminctl plugins [--json]` | 插件市场目录 |
| `adminctl storage [list] [--json]` | 产物存储配置（COS 开关，密钥脱敏） |
| `adminctl calendar [show] [--json]` | 当前法定工作日数据包 |
| `adminctl calendar pubkey [--json]` | 法定工作日签名公钥 |
| `adminctl satellite [list] [--json] [--limit N]` | 分身最新产物与构建记录 |

写入（管理台弹窗确认，60 秒不确认自动拒绝）：

| 命令 | 说明 |
| --- | --- |
| `adminctl keys generate <用途>` | 生成 / 轮换签名密钥 |
| `adminctl keys backup <用途> --out <文件>` | 导出 AUTH_SECRET 加密的私钥备份 |
| `adminctl resign <用途> --yes` | 用当前密钥重签存量数据 |
| `adminctl apps publish --file <定义.json>` | 发布 / 覆盖应用中心定义 |
| `adminctl apps revoke <应用ID> <版本> [--reason 原因]` | 撤销一个应用版本 |
| `adminctl apps delete <应用ID> [版本] --yes` | 删除应用或单个版本 |
| `adminctl calendar publish --file <数据包.json>` | 发布法定工作日数据包 |
| `adminctl storage set --file <COS配置.json>` | 保存 / 覆盖 COS 配置与开关 |
| `adminctl storage test --file <COS配置.json>` | 写入并删除探针文件测试 COS 连接 |
| `adminctl account reset --email <邮箱> --yes` | 重置账号认证器并输出新 secret |
| `adminctl satellite backfill` | 把当前最新产物补写成构建记录 |

直连 GitHub（不经管理台代理，使用本机 GitHub 凭据链）：

| 命令 | 说明 |
| --- | --- |
| `adminctl satellite check [--repo owner/repo] [--ref main] [--json] [--strict] [--devices]` | 查看仓库提交、两个 workflow 状态、服务端当前分发的产物是否 HEAD 最新；`--devices` 一并比对分身实际运行的版本 |
| `adminctl satellite build [--repo owner/repo] [--ref main] --yes` | 触发未构建 / 未成功的产物 workflow |

用途均为 `apps` / `plugin` / `calendar`；仓库默认 `zmobs/LGroup`，分支默认 `main`。
`satellite check/build` 的 GitHub 凭据依次读 `DOBUILDER_GITHUB_TOKEN`、
`~/.config/dobuilder/github_token` 与系统 Git 凭据；令牌只存在保险箱 GitHub App
时，请先导出为环境变量或本机令牌文件。

`satellite check` 读产物优先走管理台代理；管理台没开或口令失效时自动退回
主终端数据目录里的凭据直接读 `/api/artifacts/latest`，`--devices` 同样复用这份凭据
读 `/api/terminals/slots`，所以不常驻管理台也能巡检。判定口径与管理台「分身构建」页
一致：分身界面按产物 sha 与仓库 HEAD 精确比对；分身本体按「HEAD 上
`build-satellite.yml` 已成功且产物构建时间不早于该次运行」判定。

`storage set/test --file` 的 JSON 字段：

```json
{
  "enabled": true,
  "secretId": "AKID...",
  "secretKey": "留空表示保留服务端已保存的密钥",
  "bucket": "lgroup-artifacts-1250000000",
  "region": "ap-nanjing",
  "customDomain": ""
}
```

退出码：`0` 成功、`1` 请求失败（`satellite check --strict` 时含产物落后）、
`2` 找不到本机代理、`3` 未登录或口令失效、`4` 被拒绝 / 缺少确认、`64` 用法错误。

## 安全边界

- 除 `satellite check/build` 直连 `api.github.com` 外，只访问 `127.0.0.1`，
  Host 必须是回环地址；
- 只转发管理台登记过的路径：插件市场发布、只读管理视图（密钥 / 应用目录 /
  存储 / 工作日 / 构建记录），以及应用中心、签名密钥、账号认证器、COS 配置、
  构建记录回填、私钥备份导出等写入；未登记路径一律拒绝，避免本机任意进程
  借口令提权；
- **敏感写入必须人工确认**：代理向界面发事件，管理台弹窗列出动作、路径、来源
  （`127.0.0.1:<端口>`）与请求体大小，点「确认执行」才转发；窗口最小化到托盘时
  会先自动唤起；无界面 / 超时一律拒绝；
- 不可撤销的操作（删除、重签、发布）还要求 CLI 显式加 `--yes`；
- 管理台退出登录后端点文件与口令立即失效。

## 说明

新增动作时要同时改三处：`lg-admin` 的 `admin_broker_service.dart`（路径白名单
与 `_requiresConfirm` 敏感表）、本 CLI、以及本条能力表。

管理台界面把口令与能力清单放在「CLI」分区；`插件 → 发布` 只保留打包发布本身，
避免把「整个管理台的 CLI 入口」误当成插件发布的一个开关。
