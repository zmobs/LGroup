# 保险箱本机 CLI 访问（keypass）

> 状态：已实现｜2026-12-20
> 相关：`doc/vault-basis.md`、`packages/vault_access_core`、`lib/screens/vault_cli_access_dialog.dart`

## 一句话

密码凭据里的**自定义选项**和**密钥项**可以逐项开启「允许本机 CLI 读取」；本机 CLI 用用户
生成的 `keypass` 通过 `127.0.0.1` 只读查询。签发时为每个字段生成一个随机 `shareId`，
读取只认 shareId，不再暴露数据库 id 与真实字段名。密码字段、账号、备注等内置字段永不开放；
保险箱锁箱后服务立即停止。

## 范围

**开放**

- 密码凭据的普通自定义选项（`PasswordOption.secret == false`）。
- 密码凭据的密钥项（`PasswordOption.secret == true`），但必须使用 secret keypass。
- 只读：`status / list / get`，一次一个字段；读取只接受 `shareId`。

**不开放**

- `PasswordEntry.password`、`username`、`notes`、`phone`、`email`、`website`、`title` 之外的内置字段。
- 写、删除、新增、修改选项。
- 批量导出；`list` 只返回 `shareId` / 显示标签 / 是否密钥项，不返回 `entryId` 与真实字段名。
- 远程/聊天/分身/插件/脚本能力；本功能不注册到 `BotCapabilities`、`capability_core`
  共享 spec 或 `kSatelliteCapabilityIds`。

## keypass

- 明文格式：`dbvk_` + base64url(32 字节随机数)，只在生成时显示一次。
- 磁盘只存 SHA-256：`<数据目录>/vault/cli_access.json`。
- 普通 keypass：默认 30 分钟，可选 5 分钟 / 30 分钟 / 2 小时 / 24 小时 / 7 天；最长 7 天。
- secret keypass：有效期固定 5 分钟，最多读取 20 次密钥项。
- 可撤销；撤销、过期、未知 token 分别返回 `keypass_revoked` / `keypass_expired` /
  `keypass_invalid`。
- 主开关关闭时不监听端口；已生成的 keypass 保留但不可用。
- 默认自动落盘：签发后写入 `<数据目录>/vault/keypasses/<id>.keypass`（Unix chmod 600），
  UI 主按钮只复制引用该文件的读取命令；「复制 keypass」是次要动作，并提示会进入聊天历史。
- **shareId 等同短期读取能力**：随机生成、只绑定一个字段、随 keypass 到期/撤销/次数耗尽失效。
  它与本地 keypass 文件组合后即可读取，必须按密钥对待；不要当成无害编号发到聊天或工单。
- 旧版 `external_access.json` 的令牌不迁移、不读取；旧 `external` 字段也不会自动
  变成 `cliReadable`。

## 服务

- 只在保险箱解锁期间运行；锁箱 / 退出立即停止并删除端点文件。
- 绑定 `127.0.0.1`，端口由系统分配；启动后写
  `<数据目录>/vault/cli_endpoint.json`：
  `{protocol:2, port, pid, startedAt}`。
- 所有数据接口要求：
  - `Authorization: Bearer <keypass>`
  - `X-Vault-Protocol: 2`
- `Host` 必须是 `127.0.0.1` / `localhost` / `[::1]`。
- 不返回 CORS 头；浏览器跨域请求无法读取。
- 请求体上限 8 KiB；单字段返回上限 256 KiB。

### 接口

| 方法 | 路径 | 鉴权 | 说明 |
|---|---|---|---|
| GET | `/v1/health` | 否 | `{ok:true, data:{service, protocol}}` |
| GET | `/v1/status` | 是 | 解锁状态、keypass label、过期时间、secret 权限与剩余次数 |
| GET | `/v1/options` | 是 | 已开放的 shareId 列表（只有 id / label / secret） |
| POST | `/v1/options/read` | 是 | body `{shareId}` → 字段值；shareId 必须属于该 keypass |

错误统一：

```json
{
  "ok": false,
  "error": { "code": "vault_locked", "message": "保险箱尚未解锁" }
}
```

稳定错误码：

| code | HTTP | 含义 |
|---|---|---|
| `keypass_missing` | 401 | 缺少 Authorization |
| `keypass_invalid` | 401 | 格式不对或不存在 |
| `keypass_revoked` | 401 | 已撤销 |
| `keypass_expired` | 401 | 已过期 |
| `secret_scope_required` | 403 | 普通 keypass 读密钥项 |
| `secret_limit_reached` | 403 | secret 读取次数用完 |
| `vault_locked` | 423 | 保险箱未解锁 |
| `not_found` | 404 | 凭据/字段不存在或未开放 |
| `too_large` | 413 | 请求体或字段超过上限 |
| `protocol_mismatch` | 400 | App 与 CLI 协议版本不一致 |
| `host_forbidden` | 403 | Host 不是回环地址 |

## CLI

构建：

```powershell
powershell -NoProfile -File scripts/build_vault_cli.ps1
# 产物：dist/vault/vault.exe
```

用法：

```text
vault status [--json]
vault list [--json]
vault get <shareId> [--json]
vault help
```

通用参数：

- `--data-dir DIR`：数据目录；默认按平台解析。
- `--endpoint-file FILE`：覆盖 `cli_endpoint.json` 路径。
- `--keypass-file FILE`：从文件读取 keypass。
- `--keypass-stdin`：从标准输入读取 keypass。
- `--json`：输出 `{ok:true,data:...}` / `{ok:false,error:{...}}`。

keypass 来源优先级：

```text
--keypass-file > DOBUILDER_VAULT_KEYPASS > --keypass-stdin
```

不提供 `--keypass` 参数，避免明文进进程列表和 shell 历史。

退出码：

| 退出码 | 含义 |
|---|---|
| 0 | 成功 |
| 2 | 用法错误 |
| 3 | keypass 缺失/无效/过期/撤销，或 secret 权限不足 |
| 4 | 应用未运行 / 未解锁 |
| 5 | 凭据或字段不存在 |
| 6 | 网络 / 协议 / 响应格式错误 |

示例：

```powershell
& dist\vault\vault.exe list --json --keypass-file "$env:APPDATA\LGroup\data\vault\keypasses\<id>.keypass"
& dist\vault\vault.exe get vsh_a1b2c3d4e5f60718 --json --keypass-file "$env:APPDATA\LGroup\data\vault\keypasses\<id>.keypass"
```

## UI / 分享说明

- **倒计时**：首页顶部提示条、生成成功弹窗与 keypass 列表都显示秒级「剩余 mm:ss」；
  1 小时以上显示「h 小时 mm 分」，1 天以上显示「d 天 h 小时」，到期显示「已过期」。
  secret keypass 同时显示剩余读取次数。实现见 `widgets/vault_countdown.dart`。
- **分享 ID**：每次签发在弹窗顶部与列表卡片显示 keypass id（12 位，审计用）；
  读取仍使用字段级 `shareId`（`vsh_...`），一个 keypass 绑定多个字段时不会合并读取。
- **复制给 LLM**：生成成功弹窗与每条有效 keypass 都提供「复制给 LLM」，复制一段
  Markdown：分享 ID、到期时间（含剩余）、字段清单、keypass 路径与 PowerShell 命令。
  单字段直接给 `get <shareId>`；多字段先 `list` 再按 `shareId` `get`，不提供整组读取。
  文案由 `services/vault/vault_cli_usage.dart` 的 `buildVaultLlmPrompt` 生成（纯 Dart，可测）。
- 命令优先使用能定位到的 `vault.exe` 绝对路径（当前目录 / 应用目录 / `dist/vault`），
  找不到时回退相对路径，避免 LLM 因工作目录不同执行失败。

## 安全边界

- **同用户进程不是沙盒**：任何与 App 同用户的进程都可以尝试连接 loopback，也可以读取
  用户保存 keypass 的文件；没有 keypass 读不到数据。不要把「本机」当成防恶意软件的边界。
- **keypass 与 shareId 都按密钥对待**：两者组合后就是完整读取权限，不要发到聊天、群、
  工单或截图。给模型/助手使用时，让它通过 `--keypass-file` 读本地文件，命令里只带 shareId。
- **聊天历史会保存凭证**：消息落库并作为上下文发给模型；把 keypass 或 shareId 粘进对话，
  等于把读取权限写进历史（有效期内任何能看到历史的人都能复用）。模型一旦 get 到值，
  值本身也永久进入模型上下文，这一步无法靠改分享方式避免。
- **结果会进入模型上下文**：只开放短时、低敏、用完能轮换的字段；密钥项用 secret keypass，
  固定 5 分钟、最多 20 次，且锁箱即失效。
- **常驻提示条**：只要存在有效 share/keypass，首页顶部常驻显示字段数、剩余时间与剩余次数，
  并提供「立即撤销」；到期自动消失，解锁/锁箱事件实时刷新。由 `VaultCliKeypassStore` 的
  listener 驱动。
- **日志审计**：`logs/dobuilder.log` 的 `VaultCli` 记录 token id、shareId、是否 secret、
  结果码；**不记录值**。
- **备份**：`<数据目录>/vault/cli_access.json` 不在备份扫描范围（备份只扫
  `vault_folders/`）。恢复备份后需要重新生成 keypass。

## 失败与回退

- 应用未运行 / 未解锁：CLI 退出码 4，`app_unavailable` / `vault_locked`。
- 端点文件残留：CLI 连接失败并提示应用未运行或未解锁；重新解锁会覆盖端点文件。
- keypass 文件损坏：`keypass_file_invalid`；重新生成。
- 需要整体关闭：设置页关闭「启用本机 CLI 访问」，或删除
  `<数据目录>/vault/cli_access.json` 后重启应用。
