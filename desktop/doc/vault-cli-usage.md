# 保险箱 CLI 使用指南（lgctl vault）

> 状态：已实施（2026-12-27）。适用主终端 `LGroup/desktop` + `lgctl`（`LGroup/desktop/dist/lgctl/lgctl.exe`）。
> 相关：[cli-first.md](./cli-first.md)（CLI 总协议与命令规范）、[vault-cli-access.md](./vault-cli-access.md)（旧 `vault` CLI 字段级只读模型）、`core/app_kit/lib/services/ctl/vault_ctl_commands.dart`。

## 1. 前置条件（缺一不可）

1. 主程序已重新构建并以 **primary 主终端**运行（旧版本主程序没有 `vault.*` 命令与授权管理页）。
2. 已登录 LGroup 账号（左下角账号入口）。
3. 已在界面解锁保险箱（个人数据整组门禁）。
4. 已在「个人数据 → 授权管理」手动生成并保留一个敏感 CLI 授权令牌。

> CLI 不能自行解锁保险箱，也不能自行签发授权；锁箱、退出登录后 `vault.*` 命令立即不可用。

## 2. 在界面生成授权（个人数据 → 授权管理）

导航路径：侧栏「个人数据」组里的 **授权管理**（位于「备份」旁，受保险箱解锁门禁保护）。

1. 确认顶部提示为「账号已登录：可以生成敏感 CLI 授权」；未登录时「生成授权」按钮禁用。
2. 填写授权名称（用于辨认，例如 `lgctl vault`）。
3. 选择权限：
   - **只读**：只能执行 `list` / `show` / `listFiles` / `getFile`。
   - **读写（可写入 / 删除）**：额外允许 `create` / `import` / `mount` / `extend` / `lock` / `putFile` / `rename` / `remove` / `items.add/update/delete`。
4. 选择有效期：15 分钟 / 30 分钟 / 1 小时 / 24 小时 / 7 天。
5. 点击「生成授权」：
   - 令牌明文只显示这一次，同时写入本机文件 `<数据目录>/vault/ctl_grants/<id>.token`（非 Windows chmod 600，仅保存到本机，不要外传）。
   - 授权元数据保存在 `<数据目录>/vault/ctl_grants.json`，只存 SHA-256、权限范围、到期/撤销时间，不存明文。
6. 列表里可看到每条授权的名称/权限/状态（有效、已过期、已撤销）/到期时间/令牌文件路径；可「复制示例命令」或「撤销」（撤销即删除令牌文件）。
7. 同页下方「字段级只读授权（旧 vault CLI）」集中管理旧 `vault` 可执行文件的只读开关与 keypass 撤销。

## 3. CLI 使用

执行文件：`LGroup/desktop/dist/lgctl/lgctl.exe`（可用 `scripts/build_ctl_cli.ps1` 重建）。命令也支持全点号形式，例如 `lgctl vault.folders.list`。

### 令牌来源（按优先级）

1. `--grant <令牌>`
2. `--grant-file <令牌文件>`（推荐，命令里只出现文件路径）
3. 环境变量 `LGROUP_VAULT_GRANT` 或 `DOBUILDER_VAULT_GRANT`
4. 自动取 `<数据目录>/vault/ctl_grants/` 下最新的 `.token` 文件（不传 `--grant-file` 时生效）

`--data-dir` 解析顺序：`--data-dir` → `DOBUILDER_DATA_DIR` → `config.json` 的 `dataDirectory` → 平台默认数据目录。

### 常用选项

| 选项 | 说明 |
| --- | --- |
| `--json` | 输出 JSON 信封 `{"ok":true,"data":...}` / `{"ok":false,"error":{...}}` |
| `--grant-file FILE` | 指定授权令牌文件 |
| `--yes` | 确认写入类命令（write 必需） |
| `--force` | 高危命令二次确认（destructive 必需，配合 `--yes`） |
| `--dry-run` | 预览支持 dry-run 的命令计划，无需 `--yes` |
| `--grant TOKEN` | 直接传令牌明文（不推荐，会进 shell 历史） |

### 文件夹凭据（文件类型凭据）

```powershell
# 列出所有文件夹凭据（id / 名称 / 是否处于明文阶段 / 文件数 / 明文工作目录路径 / 到期时间）
& lgctl vault folders list --grant-file "<令牌文件>"

# 新建空文件夹凭据（写入 + 需 --yes + 读写授权；新建后保持加密）
& lgctl vault folders create --name 资料 --yes --grant-file "<令牌文件>"

# 把本机已有目录导入为凭据（源目录保留；导入即复制并加密，完成后保持加密）
& lgctl vault folders import "C:\path\to\dir" --name 资料 --yes --grant-file "<令牌文件>"

# 让某个文件夹凭据进入明文阶段（默认 60 分钟倒计时，到期自动回密文；需 --yes）
& lgctl vault folders mount <folderId> --yes --grant-file "<令牌文件>"

# 给明文阶段续期（倒计时重置为默认 60 分钟；需已进入明文阶段与 --yes）
& lgctl vault folders extend <folderId> --yes --grant-file "<令牌文件>"

# 立即结束明文阶段（强制落盘加密并删除明文工作目录；需 --yes）
& lgctl vault folders lock <folderId> --yes --grant-file "<令牌文件>"

# 往已有文件夹凭据放入单个文件（需已进入明文阶段；立即同步密文；相对路径可选，默认取文件名）
& lgctl vault folders putFile <folderId> "C:\path\a.txt" --relativePath docs/a.txt --yes --grant-file "<令牌文件>"
# 目标已存在时默认拒绝，加 --overwrite 覆盖

# 列出凭据内文件（来自密文 manifest）
& lgctl vault folders listFiles <folderId> --grant-file "<令牌文件>"

# 导出单个文件到本机路径
& lgctl vault folders getFile <folderId> docs/a.txt --out "C:\path\export.txt" --grant-file "<令牌文件>"

# 修改显示名（稳定工作目录路径不变）
& lgctl vault folders rename <folderId> --name 新名字 --yes --grant-file "<令牌文件>"

# 删除文件夹凭据（高危：需 --yes --force；可先 --dry-run 预览）
& lgctl vault folders remove <folderId> --dry-run --grant-file "<令牌文件>"
& lgctl vault folders remove <folderId> --yes --force --grant-file "<令牌文件>"
```

说明：
- 位置参数也可用命名参数：`--folderId`、`--sourcePath`、`--relativePath`、`--out`。
- `putFile` 路径校验拒绝绝对路径、包含 `.`/`..` 的路径，且禁止覆盖 `AGENTS.md`/`SKILL.md`。
- 保险箱解锁后文件夹凭据默认保持加密；只有 `mount`（或界面点「进入明文」）后才会在 `by-name/<slug>` 保留明文供写入/导出，`listFiles` / `getFile` / `putFile` 在未进入明文阶段时报 `not_ready`。
- 明文阶段按文件夹独立倒计时（默认 60 分钟）；到期、`lock` 或锁箱后工作目录与别名被清理，密文在 `<数据目录>/vault_folders/`。

### 密码凭据（条目）

```powershell
# 列表（只返回元数据，不返回密码/备注/选项值）
& lgctl vault items list --grant-file "<令牌文件>"
& lgctl vault items list --query 关键词 --grant-file "<令牌文件>"

# 查看详情（默认密码/备注/选项值脱敏为 ***；--reveal 需要再加 --yes 才输出明文）
& lgctl vault items show <id> --grant-file "<令牌文件>"
& lgctl vault items show <id> --reveal --yes --grant-file "<令牌文件>"

# 新增（可选 --folderId 把文件夹凭据挂到该账号上）
& lgctl vault items add --title 示例 --username user --password pass --website https://example.com --group 我的分组 --folderId <folderId> --yes --grant-file "<令牌文件>"

# 修改（未提供的字段保持不变）
& lgctl vault items update <id> --password newpass --yes --grant-file "<令牌文件>"

# 删除（高危，需 --yes --force；账号挂载了文件夹凭据时需先移除文件夹）
& lgctl vault items delete <id> --yes --force --grant-file "<令牌文件>"
```

> 文件夹凭据在界面上不再有独立条目，而是账号凭据的自定义选项（`type: folder`）；上面的
> `vault folders *` 仍是底层存储管理命令，`vault folders create/import` 建出的文件夹可在
> `vault items add --folderId ...` 时挂到账号上，或下次解锁时自动收编为一条账号凭据。

## 4. 错误码与退出码

| 退出码 | 含义 | 常见 `error.code` |
| --- | --- | --- |
| 0 | 成功 | — |
| 1 | 执行失败 | `not_found`、`conflict`、`internal` |
| 2 | 主程序未运行/端点不可达 | `app_not_running` |
| 3 | 鉴权/授权失败 | `auth_invalid`、`grant_required`、`grant_invalid`、`grant_expired`、`grant_revoked`、`grant_scope_denied` |
| 4 | 需要确认或被拒绝 | `confirmation_required`（缺 `--yes`，删除还缺 `--force`；`items.show --reveal` 缺 `--yes`） |
| 5 | 前置条件不满足 | `vault_locked`（未解锁）、`account_required`（未登录）、`not_ready` |
| 64 | 用法/参数错误 | `usage`、`invalid_args`、`unknown_command` |

典型排查：
- `grant_required`：未传令牌且授权目录没有可用 `.token`；去「授权管理」生成或加 `--grant-file`。
- `grant_scope_denied`：只读授权执行了写命令；重新生成「读写」授权。
- `account_required` / `vault_locked`：先登录账号并解锁保险箱；锁箱/退出登录后授权不再生效。
- `confirmation_required`：写命令加 `--yes`；删除命令加 `--yes --force`。
- `unknown_command`：运行 `lgctl catalog vault` 查看当前可用命令与参数 schema。

## 5. 安全注意

- 授权令牌等同保险箱读写能力：只保存在本机数据目录，不要发到聊天、群、工单或提交到仓库。
- 不再使用时在「授权管理」点「撤销」；临时使用选短有效期（15 分钟 / 30 分钟）。
- 日志与审计只记录参数键值（schema 中 `secret: true` 的参数记 `***`），不会记录 `password`/`notes` 明文；但 `--grant TOKEN` 可能进入 shell 历史，优先用 `--grant-file`。
- 旧 `vault` 可执行文件（`core/vault_access_core`）仍是独立的只读 keypass 模型，不提供写入；本指南的写入能力只走 `lgctl vault`。
