# LGroup 主终端 CLI 优先（lgctl + 本机控制端点）

> 状态：P0（协议 / 控制端点 / 调试能力）与 P1 首版数据域命令已实施（2026-12-27）；P2/P3 域按同一架构后续接入。
> 相关：`core/ctl_core`（协议、客户端、日志读取、`lgctl`）、`core/app_kit/lib/services/ctl/`（控制端点与命令注册表）、`lib/main.dart` / `lib/app.dart`（装配）、`doc/vault-cli-access.md`、`core/admin_cli/README.md`、`core/log_cli/bin/logctl.dart`。

## 1. 审查结论（实施前现状）

- 主终端自身没有任何本机控制端点：只有 `VaultCliServer`（保险箱字段只读）、`SingleInstanceService`（文件转发/激活）。
- 现有 CLI 都是专项工具，且多数不属于主终端：`remind`（直接读写提醒 JSON，无 snooze/顺延/通知确认/投递偏好/条件规则）、`vault`（keypass 只读字段）、`adminctl` / `pluginctl` / `logctl`（lg-admin 的 broker，其中 `logctl` 只查云端日志，不查本机 `dobuilder.log`）、`dobuilder-version`（版本巡检）。
- 调试能力缺口：本机日志只有 UI 页读当前文件尾部 40k 字符，无法读轮转历史（`dobuilder.previous.log` / `.2.log` / `.3.log`）、不能按级别/tag/时间过滤或 follow；无 `status`（版本/数据目录/解锁/登录/连接/任务/提醒/备份等）、无 `doctor`、无 CLI 调用审计、无机器可读命令目录。
- 可复用模式成熟：回环 `127.0.0.1` + 端点文件 + 每会话令牌（vault / admin broker / single-instance）；信封 `{"ok":true,"data":...}` / `{"ok":false,"error":{...}}`；退出码 `0/1/2/3/4/64`。
- 约束：`app_kit` 不得 import `package:lgroup/`；纯 Dart 包无 Flutter 依赖；状态型命令必须在主程序进程内调用同一批服务实例，避免双写与内存态漂移；仅 primary 产物启动控制端点（`main_agent.dart` 不启动）。

## 2. 架构

```
lgctl（独立单文件 CLI，纯 Dart）
  ├─ 离线：logs / audit / version / help      ← 直接读数据目录，主程序未运行也可用
  └─ 在线：<domain> <action> / status / doctor / catalog
            └─ HTTP 127.0.0.1:<port> + Bearer token（<数据目录>/ctl/endpoint.json）
                              ↓
LGroup 主终端（primary）进程
  └─ PrimaryCtlService（app_kit 单例，main.dart 启动/rebind）
       ├─ PrimaryCtlServer   /v1/health  /v1/catalog  /v1/invoke
       ├─ CtlCommandRegistry 参数校验 / 风险确认 / 解锁与登录前置 / 异常归一
       └─ 域命令：debug / reminders / diary / tasks / backup / settings（P1）
```

- 协议真源在 `core/ctl_core`（`ctl_protocol.dart`）：常量、信封、错误码、退出码、`CtlEndpoint`、`CtlCommandDescriptor`、`CtlRisk`、`CtlException`；参数校验器 `ctl_schema.dart`；客户端 `ctl_client.dart`；日志解析 `app_log_reader.dart`；数据目录解析 `ctl_data_dir.dart`。
- 端点文件：`<数据目录>/ctl/endpoint.json`，原子写入（临时文件 + rename），非 Windows 收紧为 `chmod 600`；内容 `{protocol:1, port, pid, startedAt, appVersion, token:"lgctl_<hex>"}`；`stop()` 只删除属于本进程 pid 的端点文件；异常退出残留的陈旧端点由 CLI 健康检查失败识别为 `app_not_running`，下次启动覆盖。
- 在线请求必须带 `Authorization: Bearer <token>` 与 `X-Lgroup-Ctl: 1`；校验 `Host` 必须是回环地址；无 CORS；请求体上限 64 KiB；响应 `Cache-Control: no-store`。`/v1/health` 免鉴权供 CLI 判断存活与版本。
- 路由：`GET /v1/health` → `{service, protocol, pid, startedAt, appVersion}`；`GET /v1/catalog` → `{protocol, commands:[descriptor...], offlineCommands}`；`POST /v1/invoke`，请求 `{command, args, confirmed, force, dryRun}`。

## 3. 安全与确认模型

- 仅 `127.0.0.1` + 端点文件内随机令牌（每个服务实例生成）；CLI 每次调用重新读取端点文件，主程序重启/切数据目录后自动最新。
- 风险分级在命令描述符声明，注册表统一拦截：
  - `read`：直接执行。
  - `write`：需要 `--yes`（请求 `confirmed: true`），否则 `confirmation_required`（退出 4）。
  - `destructive`：需要 `--yes --force`；支持 `--dry-run` 的命令在未确认时允许返回预览计划。
  - 不照搬管理台的 GUI 弹窗确认：CLI 优先要求无界面/脚本场景可完成操作，改由令牌 + 显式确认标志 + 审计约束。
- 前置条件：`requiresUnlock` 在调用前读取主程序解锁状态，未解锁返回 `vault_locked`（退出 5）；`requiresAccount` 未登录返回 `account_required`（退出 5）。CLI 不提供保险箱解锁，密码只走界面。
- 审计：每次 `invoke`（含失败）向 `<数据目录>/ctl/audit.log` 追加 JSONL：`ts/source(command)/risk/ok/code/durationMs/args`；schema 里标 `secret: true` 的参数只记 `***`；`destructive` 成功但审计写入失败时按失败返回（`internal`）。`lgctl audit` 可离线查看。
- 服务端事件写 `AppLogger` tag `Ctl`；不把异常栈回传 CLI，只回稳定错误码与消息。
- 已知边界：Windows 端点文件依赖用户目录 ACL（未额外调用 icacls）；日志与审计仅本机同用户可读。

## 4. CLI 约定（lgctl）

- 调用形态：`lgctl <domain> <action> [--参数 值 ...] [--json] [--yes] [--force] [--dry-run] [--data-dir DIR] [--endpoint-file FILE]`；也接受 `lgctl <domain>.<action>`；位置参数收集到 `positional`，仅声明了 `positional` 的命令接受（如 `reminders.ack <id>`、`diary.get <date>`、`tasks.show <id>`）。
- 在线命令先取 `/v1/catalog` 按参数 schema 精确解析（布尔不吞下一参数、整数/数字校验、未知参数直接用法错误）；`--json` 统一输出单行 JSON 信封，失败信封也写 stdout。
- `--data-dir` 解析顺序：`--data-dir` → `DOBUILDER_DATA_DIR` → `config.json` 的 `dataDirectory` → 平台默认 `data/`（`ctl_data_dir.dart` 集中实现）。
- 退出码：`0` 成功；`1` 执行失败；`2` 主程序未运行/端点不可达（含陈旧端点）；`3` 鉴权/协议失败；`4` 需要确认或被拒绝；`5` 前置条件不满足（`vault_locked` / `account_required` / `not_ready`）；`64` 用法/参数错误。
- 离线命令：
  - `lgctl logs`：`--level DEBUG,INFO,WARN,ERROR`、`--tag TAG`、`--since 10m|<ISO>`、`--until`、`--grep TEXT`、`-n/--lines N`（默认 80，上限 5000）、`--file current|previous|all`、`--follow`、`--raw`、`--json`（NDJSON）。按从旧到新拼接 `dobuilder.3.log` → `.2` → `.previous` → `dobuilder.log`；续行（error/堆栈）归入上一条；`--follow` 轮询当前文件，容忍轮转。
  - `lgctl audit [-n N] [--json]`：读取 `ctl/audit.log` 末尾记录。
  - `lgctl version` / `lgctl help`。
- 构建：`powershell -NoProfile -File scripts/build_ctl_cli.ps1`（产物 `dist/lgctl/lgctl.exe`）；纯 Dart 包可直接 `dart compile exe bin/lgctl.dart`。

## 5. 已实现命令（P0 + P1 首版）

| 域 | 命令 | 风险/前置 | 实现依据 |
| --- | --- | --- | --- |
| debug | `debug.status` | 只读 | `main.dart` 提供 appVersion/pid/ctlPort/提醒待确认数/只读查询域，注册表附加解锁与登录状态 |
| debug | `debug.doctor` | 只读；主程序未运行时 CLI 降级离线基础自检 | `collectDefaultCtlChecks`（数据目录/日志目录/端点/审计）+ 可注入检查 |
| debug | `debug.screenshot` | 只读 | `AppScreenshotService` 从窗口 `RepaintBoundary` 截当前界面存 PNG；`--path` 指定文件或目录（默认 `<数据目录>/screenshots/`），`--scale` 0.5–4，`--region all|left|right` 截整窗/左屏/右屏（副屏），`--rect x,y,w,h` 自定义区域；`--baseline <png>` 做像素比对（`--tolerance` 默认 0.002，`--diffPath` 指定差异图，默认输出旁 `<name>-diff.png`） |
| reminders | `reminders.list`、`reminders.stats` | 只读 | `ReminderService` |
| reminders | `reminders.add`、`reminders.cancel`、`reminders.ack`、`reminders.snooze`、`reminders.postpone` | 写入（`--yes`） | `ReminderService` |
| diary | `diary.list`、`diary.get`、`diary.search`、`diary.topics.list`、`diary.tags.list` | 只读；需解锁 | `DiaryRepository`、`DiarySearchService`、`DiaryTopicRepository`、`DiaryTagRepository` |
| diary | `diary.save`、`diary.topics.create` | 写入；需解锁；支持 dry-run | 同上 |
| tasks | `tasks.list`、`tasks.show` | 只读 | `TaskCenterService` |
| backup | `backup.status`、`backup.list` | 只读；需解锁 | `BackupService` |
| backup | `backup.run` | 写入；需解锁；支持 dry-run | `BackupService.syncNow` |
| settings | `settings.get` | 只读 | `AppConfig`（安全项：themeMode / dataDirectory / workspaceDirectory / filesDirectory / editorFontSize / showLineNumbers / fileAssociationEnabled / textFileExtensions） |
| settings | `settings.set` | 写入；支持 dry-run；不含 dataDirectory 切换与敏感项 | `AppConfig` |
| hub | `hub.status` | 只读；主终端 Hub 未运行时返回 `not_ready`（提示启动服务） | `HubControlClient` → `hub.status`（状态含 hubKey/peers/tasks/chat） |
| hub | `hub.sync` | 只读；同上；`--flush` 触发幂等重放 | 组合现有控制命令对账/补拉：`hub.status` + `hub.peers.list` + `hub.link.status` + `hub.devices.list` + `task.list` + `task.confirm.pending`；`--flush` 再调 `task.sweep` 收敛过期项并按在线链路逐 peer 调 `task.redispatch` 重放未终态任务（不新建任务、不改 `hub_core` daemon） |
| hub | `hub.peers` | 只读；同上 | `hub.peers.list`（pin，可 `--includeRevoked`）+ `hub.link.status`（在线链路） |
| hub | `hub.pair` | 写入（`--yes`）；同上 | `hub.peers.pair`（peerId / kind / publicKey，可选 keyId / name / platform / profile） |
| hub | `hub.revoke`、`hub.remove` | 高危（`--yes --force`）；同上 | `hub.peers.revoke` / `hub.peers.remove`（撤销或删除 pin 并断开链路） |
| hub | `hub.devices` | 只读；同上 | `hub.devices.list`（本地设备名册，在线由 HubLink 派生） |
| hub | `hub.device.upsert` | 写入（`--yes`）；同上 | `hub.device.upsert`（terminalId 必填，可设能力/审批模式/allowWriteAuto 等） |
| hub | `hub.device.remove` | 高危（`--yes --force`）；同上 | `hub.device.remove`（按 botId 删除名册条目） |
| vault | `vault.folders.list`、`vault.folders.listFiles`、`vault.folders.getFile`、`vault.items.list`、`vault.items.show` | 只读；需解锁 + 已登录 + 用户授权令牌；`show --reveal` 还需 `--yes` | `VaultFolderService`、`PasswordRepository` |
| vault | `vault.folders.create`、`vault.folders.import`、`vault.folders.mount`、`vault.folders.extend`、`vault.folders.lock`、`vault.folders.putFile`、`vault.folders.rename`、`vault.items.add`、`vault.items.update` | 写入（`--yes`）；需解锁 + 已登录 + 读写授权令牌 | 同上 |
| vault | `vault.folders.remove`、`vault.items.delete` | 高危（`--yes --force`）；支持 dry-run；需读写授权 | 同上 |

说明：`remind` 独立 CLI 继续保留（离线读写提醒 JSON）；`vault` CLI 继续保留只读 keypass 模型；`adminctl` / `logctl` / `pluginctl` 属于 lg-admin，不在本次范围。

### 5.1 保险箱敏感 CLI 授权（个人数据 → 授权管理）

> 面向使用者的完整步骤、命令参数与排障见 [vault-cli-usage.md](./vault-cli-usage.md)。

- `vault.*` 命令在描述符上同时声明 `requiresUnlock`、`requiresAccount` 与 `requiresVaultGrant`：必须保险箱已解锁、账号已登录，并携带用户在界面手动签发的授权令牌；CLI 不能自签发。
- 授权管理页：`lib/screens/cli_access_page.dart`（导航分区 `NavSectionId.cliAccess`，归「个人数据」组，随组受解锁门禁）。可在此：生成「只读 / 读写」授权（有效期 15 分钟～7 天，未登录时按钮禁用）、查看状态/到期时间/令牌文件、复制示例命令、撤销；同时集中管理旧 `vault` CLI 的字段级只读开关与 keypass 撤销。
- 存储：`core/app_kit/lib/services/vault/vault_ctl_grant_store.dart`。授权元数据在 `<数据目录>/vault/ctl_grants.json`（只存 SHA-256、权限范围、过期/撤销时间）；明文令牌写入 `<数据目录>/vault/ctl_grants/<id>.token`（非 Windows chmod 600），撤销即删除文件；退出登录/锁箱后命令直接失败（`account_required` / `vault_locked`）。
- CLI 令牌来源优先级：`--grant <token>` → `--grant-file <path>` → 环境变量 `LGROUP_VAULT_GRANT` / `DOBUILDER_VAULT_GRANT` → `<数据目录>/vault/ctl_grants/` 最新 `.token`。错误码 `grant_required` / `grant_invalid` / `grant_expired` / `grant_revoked` / `grant_scope_denied` 统一映射退出码 3；允许通过 `lgctl vault folders list` 这类多段动作写法（CLI 按 catalog 最长前缀解析）。
- 文件夹凭据 API（`VaultFolderService`）：`loadFolders`（解锁只读元数据）、`mountFolder` / `lockFolder`（按文件夹进入明文阶段，默认 60 分钟倒计时，到期自动回密文）、`createFolder`（不依赖临时目录）、`putFile`（需明文阶段，写入工作目录后强制同步密文并校验 manifest）、`listFiles`（需明文阶段）、`readFileBytes` / `exportFile`；路径校验拒绝绝对路径、`..` 与覆盖应用管理文件。
- 示例：
  ```powershell
  lgctl vault folders create --name 资料 --yes --grant-file <token文件>
  lgctl vault folders mount <folderId> --yes --grant-file <token文件>
  lgctl vault folders putFile <folderId> <本机文件> --relativePath docs/a.txt --yes --grant-file <token文件>
  lgctl vault folders lock <folderId> --yes --grant-file <token文件>
  lgctl vault folders listFiles <folderId> --grant-file <token文件>
  lgctl vault folders getFile <folderId> docs/a.txt --out <导出路径> --grant-file <token文件>
  lgctl vault items add --title 示例 --username u --password p --yes --grant-file <token文件>
  ```

## 6. 覆盖矩阵与后续阶段

每个一级导航分区映射到 CLI 域（`core/app_kit/test/ctl_coverage_test.dart` 守护，新增分区必须补映射）：

| 分区（NavSectionId） | CLI 域 | 状态 |
| --- | --- | --- |
| diary | diary | ✅ P1 |
| reminders（顶部栏） | reminders | ✅ P1 |
| tasks（顶部栏） | tasks | ✅ P1（只读；cancel/retry/automation 待补） |
| backup | backup | ✅ P1（status/list/run；verify/restore/trash 待补） |
| files | ui | ⏳ P2（`ui.open-file` / `ui.activate`） |
| projects | projects | ⏳ P2 |
| library | library | ⏳ P2 |
| plugins | plugins | ⏳ P2 |
| apps | apps | ⏳ P2 |
| dashboard（千里眼） | vision | ⏳ P2 |
| terminalPlatforms（分身） | terminals | ⏳ P3 |
| cloud（智能对话） | chat | ⏳ P3 |
| satelliteDialog（分身任务） | chat | ⏳ P3 |
| cloudRooms（来组团） | rooms | ⏳ P3 |
| brain（智能代理） | brain | ⏳ P3 |
| vault | vault | ✅ 首版（文件夹/密码凭据读写，需登录 + 授权管理页签发令牌；旧 keypass 只读模型保留） |
| cliAccess（授权管理） | vault | ✅ 授权管理页（生成/查看/撤销敏感 CLI 授权 + 旧 keypass 集中管理） |

> `hub` 域（`hub.status` / `hub.sync` / `hub.peers` / `hub.pair` / `hub.revoke` / `hub.remove` / `hub.devices` / `hub.device.upsert` / `hub.device.remove`）是主终端中心化基础设施的 CLI 入口，不绑定单个导航分区；后续按 §10 补 `hub.backup` 与任务管理命令。

P2/P3 待补项还包括：`settings` 敏感项（LLM 密钥用 `--value-stdin`、账号登出、切数据目录）、`debug.llmTraces`、`doctor` 的 SQLite/插件锁/任务心跳等深度检查、`reminders` 通知 dismiss/update/投递偏好/条件规则、`tasks` cancel/retry/automation、`backup` verify/restore。

## 7. 新增功能时的 CLI 补齐流程

1. 在 `core/app_kit/lib/services/ctl/domains/` 或对应域文件新增 `CtlCommand`：描述符（name/summary/params schema/risk/requiresUnlock/requiresAccount/supportsDryRun）与处理函数（通过提供者闭包取当前服务实例，禁止缓存路径，禁止捕获 BuildContext）。
2. 在 `main.dart`（长生命周期服务）或 `_LGroupAppState`（数据组/保险箱相关服务）注册；切换数据目录时用闭包或 `context.dataDirectory` 读取当前目录，必要时调用 `PrimaryCtlService.instance.rebind(paths)`。
3. 若引入新一级导航分区：更新 `ctl_coverage_test.dart` 的 `kNavToCtlDomain`，把域加入 `kImplementedCtlDomains` 后再收紧测试。
4. 补测试：注册表风险/确认/前置、服务端安全边界、域命令真实服务或 fake 提供者。
5. 更新本文「已实现命令」与「覆盖矩阵」表；跑 `ctl_core` 门禁与 `desktop/tool/check.ps1`。

## 8. 门禁与验证

- `cd core/ctl_core && dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test`（CI 包矩阵已加 `ctl_core`，`tool/check.ps1` 同步）。
- `core/app_kit`：`test/ctl_server_test.dart`（Host/鉴权/协议/确认/解锁/审计脱敏/端点清理）、`test/ctl_coverage_test.dart`（分区映射与域注册）、`test/ctl_data_commands_test.dart`（日记读写/搜索与设置读写）。
- `desktop`：`flutter analyze lib/main.dart lib/app.dart`；完整门禁 `tool/check.ps1`（受本机 SDK 环境限制时以 CI 为准）。
- 手工冒烟：启动主程序后 `lgctl status --json`、`lgctl doctor`、`lgctl catalog --json`、`lgctl diary list --json`（未解锁应退出 5）、`lgctl reminders stats --json`；关闭主程序后 `lgctl status` 退出 2、`lgctl logs -n 20 --level ERROR` 仍可用；写命令不加 `--yes` 退出 4；审计文件出现记录且不含 secret 值。

## 9. 回滚

纯新增能力：移除 `main.dart` / `app.dart` 中的注册与 `PrimaryCtlService` 启动/rebind 调用、删除 `core/app_kit/lib/services/ctl/` 与 `core/ctl_core` 包、撤销 `pubspec.yaml` / `tool/check.ps1` / CI 矩阵与文档登记即可完全回退；无数据迁移、无数据库 schema 变更；端点文件为运行期产物，停服即删除。
