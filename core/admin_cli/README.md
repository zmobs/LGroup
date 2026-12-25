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
2. 在「插件 → 发布」里生成一次性 CLI 口令（默认 15 分钟，最长 60 分钟）。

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
| `adminctl storage [--json]` | 产物存储配置（COS 开关，密钥脱敏） |
| `adminctl calendar [show] [--json]` | 当前法定工作日数据包 |

写入（管理台弹窗确认，60 秒不确认自动拒绝）：

| 命令 | 说明 |
| --- | --- |
| `adminctl keys generate <用途>` | 生成 / 轮换签名密钥 |
| `adminctl resign <用途> --yes` | 用当前密钥重签存量数据 |
| `adminctl apps publish --file <定义.json>` | 发布 / 覆盖应用中心定义 |
| `adminctl apps revoke <应用ID> <版本> [--reason 原因]` | 撤销一个应用版本 |
| `adminctl apps delete <应用ID> [版本] --yes` | 删除应用或单个版本 |
| `adminctl calendar publish --file <数据包.json>` | 发布法定工作日数据包 |

用途均为 `apps` / `plugin` / `calendar`。

退出码：`0` 成功、`1` 请求失败、`2` 找不到本机代理、`3` 未登录或口令失效、
`4` 被拒绝 / 缺少确认、`64` 用法错误。

## 安全边界

- 只访问 `127.0.0.1`，Host 必须是回环地址；
- 只转发管理台登记过的路径：插件市场发布、只读管理视图（密钥 / 应用目录 /
  存储 / 工作日）、应用中心与签名密钥的写入；账号重置、COS 配置修改、终端
  认领等动作一律拒绝，避免本机任意进程借口令提权；
- **敏感写入必须人工确认**：代理向界面发事件，管理台弹窗列出动作、路径、来源
  （`127.0.0.1:<端口>`）与请求体大小，点「确认执行」才转发；窗口最小化到托盘时
  会先自动唤起；无界面 / 超时一律拒绝；
- 不可撤销的操作（删除、重签、发布）还要求 CLI 显式加 `--yes`；
- 管理台退出登录后端点文件与口令立即失效。

## 说明

新增动作时要同时改三处：`lg-admin` 的 `publish_broker_service.dart`（路径白名单
与 `_requiresConfirm` 敏感表）、本 CLI、以及本条能力表。
