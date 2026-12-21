# 授权管理器与 Cloudflare 运维能力实施方案

> 状态：C0、C1、C2 已完成，C3 待开始
> 基线：`main@c384235`（feat(diary): 新增本地语音录音与转写输入）
> 更新时间：2026-11-30
> 范围：`lib/models/`、`lib/data/`、`lib/services/auth/`、`lib/services/cloudflare/`、`lib/screens/`、`test/`、`doc/`
>
> 说明：本文件只覆盖本次新增能力。工作区同时存在并行的「保险箱托管文件夹」改动
> （`lib/services/vault/`、`lib/services/vault_session.dart`、`lib/app.dart`、
> `lib/composition/app_scope.dart` 等已进暂存区），本方案不修改这些文件，涉及处一律走
> `AppScope` 现成依赖读取，避免与他人提交混批。

## 背景与目标

原始诉求（用户原话）：

1. 把保险箱的密码管理功能增强为**授权管理器**；
2. 在里面存一条 Cloudflare 的账号密码，另外把生成的 **API Token 存为一个字段**，
   该字段以 **JSON 格式**存放，**允许对外暴露**；
3. 应用程序以 **API 的方式**访问这个对外暴露的字段并使用它；
4. 不止部署，还要包括**应用状态管理**（状态感知）与**运维能力**的集成。

已拍板决策：

| # | 决策 | 选定 | 理由 |
| --- | --- | --- | --- |
| D1 | JSON 放哪 | 新增 `auth_json` 列 | `notes` 是给人看的自由文本（`lib/screens/asset_detail_view.dart:454-458`），塞 JSON 会污染详情页且解析约定无处安放 |
| D2 | 暴露粒度 | 字段级 `expose` 标记 | 避免「一个接口吐出整个 JSON」，任何模块一次调用即拖走全部凭据 |
| D3 | 谁能取 | 注册表白名单 | 新模块要先注册才知道它有权取哪个服务 |
| D4 | 是否跨进程暴露 | 否，只做进程内 | 跨进程明文暴露正是「托管文件夹」在解决的问题（`doc/vault-folders-plan.md`），两套机制不重叠 |

## 现状核对

| 事实 | 证据 |
| --- | --- |
| 保险箱目前只是「页面级」数据源 | `lib/data/password_repository.dart:10-48` 五个方法，仅被 `lib/screens/assets_page.dart` 使用（`lib/screens/home_shell.dart:585-588`） |
| 密码库表只有四列 | `lib/data/app_database.dart:205-214`：`title/username/password/notes` |
| 库文件是 SQLCipher 加密 | `lib/data/app_database.dart:83-85`（`PRAGMA key`）+ `pubspec.yaml:67-71`（`source: sqlcipher`） |
| 保险箱受解锁门禁 | `lib/app.dart:196,320`（`passwordRepository: _session?.passwordRepository`），未解锁时为 null |
| 已有 HTTP 客户端范式 | `lib/services/chat/chat_usage_service.dart:6`（`package:http`） |
| 插件 `apiKey` 自动 DPAPI | `lib/data/app_config.dart:363,461-485` |
| 已有脚本执行范式 | `lib/services/script_runner.dart:78-145`（独立进程、实时输出），但**不支持环境变量注入**（`:168-191`） |
| 自有 Worker 已有业务状态面 | `server/README.md:60-70`：`/health`、`/admin/api/usage`、`/admin/api/terminals` |
| 部署指纹基线机制现成 | `lib/services/source_fingerprint_service.dart`、`lib/models/project_capability.dart`（`CapabilityState.fingerprint`） |

## 总体架构

```
密码库条目（password_entries）
  ├─ title / username / password   登录凭据：只给人看，程序不读
  └─ auth_json                     授权包：程序按字段取用
       { version, provider, fields: { 字段名: { value, expose } } }

        │ 解锁后才可读（AppScope → passwordRepository）
        ▼
AuthManager（进程内 API，lib/services/auth/auth_manager.dart）
  ├─ listProviders()          只列服务与字段名，不含任何值
  ├─ resolve(provider, field, consumer, reason)
  │     四道闸：已解锁 → 消费方在白名单 → 字段存在 → expose == true
  ├─ upsertProfile / rotateField / setFieldExposure
  └─ 审计：每次取用记 provider/field/consumer/时间/结果，绝不记值

        │ resolve 出来的 Token
        ▼
CloudflareApiClient → Cloudflare 控制面（状态感知 + 运维动作）
```

## 数据模型

### 表结构

`password_entries` 新增一列：

```sql
auth_json TEXT NOT NULL DEFAULT ''
```

- 数据库版本 `3 → 4`（`lib/data/app_database.dart:72`）；
- `createSchema` 的 `CREATE TABLE IF NOT EXISTS` 不会给已存在的表补列，
  因此 `_onUpgrade`（`lib/data/app_database.dart:195-201`）必须显式
  `ALTER TABLE password_entries ADD COLUMN auth_json ...`；
- 明文库迁移路径（`lib/data/app_database.dart:87-134`）导出后 user_version 仍为旧值，
  打开时同样走 `_onUpgrade`，列会被补齐。

### auth_json schema

```json
{
  "version": 1,
  "provider": "cloudflare",
  "fields": {
    "apiToken":  { "value": "cf-xxxx…", "expose": true },
    "accountId": { "value": "abc…",    "expose": true }
  }
}
```

- 兼容简写：`"fields": { "apiToken": "cf-xxxx…" }` → `expose` 默认 **false**；
- `version` 用于将来加字段而不破解析；
- `expose` 默认关闭，逐字段显式开启。

### Cloudflare 条目示例

| 列 | 内容 |
| --- | --- |
| `title` | `cloudflare` |
| `username` | 账号（仅显示与核对，程序不用于登录）；邮箱、手机号另有独立列 |
| `password` | Dashboard 登录密码（仅给人，程序不读） |
| `auth_json` | `apiToken` / `accountId`，`apiToken.expose = true` |

## 授权管理器 API 契约

```dart
class AuthManager {
  AuthManager({required PasswordRepository? repository});

  // 目录：只列服务名、字段名、是否已授权，不含任何值
  Future<List<AuthProfileSummary>> listProfiles();

  // 取值：定向、按字段、带消费方与用途
  Future<SecretValue> resolve({
    required String provider,
    required String field,
    required String consumer,
    required String reason,
  });

  // 写入与维护
  Future<void> upsertProfile({required String provider, required AuthProfile profile});
  Future<void> setFieldExposure({required String provider, required String field, required bool expose});
  Future<void> rotateField({required String provider, required String field, required String newValue});
}
```

四道闸与拒绝语义：

| 闸 | 失败时 | 异常 |
| --- | --- | --- |
| 保险箱已解锁 | `passwordRepository == null` | `AuthLockedException` |
| 消费方已注册且对该服务有权 | 白名单不含 | `AuthConsumerNotAllowedException` |
| 字段存在 | 找不到 | `AuthNotFoundException` |
| `expose == true` | 未授权暴露 | `AuthNotExposedException` |

- `SecretValue.toString()` 覆写为 `***`，防止被日志或异常信息带出去；
- 审计写 `AppLogger`（tag `Auth`），只记 provider / field / consumer / 用途 / 结果；
- 消费方白名单集中在 `AuthConsumerRegistry`，一处可查可改。

## 暴露边界（必须写进代码注释与 UI 文案）

| 范围 | 是否支持 | 说明 |
| --- | --- | --- |
| 同进程 Dart 模块 | ✅ 支持 | 本方案的唯一暴露面 |
| 跨进程（agent / CLI） | ❌ 不走本方案 | 由「托管文件夹」承担，解锁期明文工作目录，安全边界另行声明 |
| 网络 / 本地 HTTP 服务 | ❌ 禁止 | 等于发一把无认证钥匙 |
| 落盘 | ✅ SQLCipher 加密 | 与现有密码库同级；备份时数据库原样上传、仍是密文（`doc/vault-folders-plan.md:98`） |
| 日志 | ❌ 禁止记录值 | 只记「谁在何时取了哪个字段」 |

## Cloudflare 侧设计

### 凭据映射（澄清）

Cloudflare 的程序接口**不接受登录密码**，只认两样：

| 方式 | 请求头 | 权限 | 结论 |
| --- | --- | --- | --- |
| API Token | `Authorization: Bearer <token>` | 可裁剪 | ✅ 用这个 |
| Global API Key + 邮箱 | `X-Auth-Email` + `X-Auth-Key` | 等于整个账号 | ❌ 权限过大；如需，`expose` 默认 false |

`accountId` 不用手填：`GET /accounts` 可由 Token 直接读出账户与 ID；多账户时由用户选择。

Token 所需权限：`Workers Scripts:Edit`、`D1:Edit`、`R2:Edit`、`Account Settings:Read`。
应用内要提供引导入口（写清勾选项 + 打开 `dash.cloudflare.com/profile/api-tokens`），
因为 Token 只在生成时显示一次。

### 状态感知（只读）

| 维度 | 来源 | 端点 |
| --- | --- | --- |
| 账户 | Cloudflare | `GET /accounts` |
| 资源清单 | Cloudflare | `GET /accounts/{id}/workers/scripts`、`/d1/database`、`/r2/buckets`、`/durable_objects/namespaces` |
| 单 Worker 配置 | Cloudflare | `GET .../scripts/{name}/settings`（bindings）、`.../subdomain` |
| 版本与部署 | Cloudflare | `GET .../scripts/{name}/versions`、`.../deployments` |
| 业务状态 | 自有 Worker | `/health`、`/admin/api/usage`、`/admin/api/terminals` |
| 运行时日志 | Cloudflare | Observability / Logpush / tails（**端点与套餐待实测**，Tail Workers 仅付费版） |

**漂移检测**：部署时把本地 Git 指纹写进 Worker 的 deployment annotation，
状态面板对比「本地源码指纹 vs 云端部署版本」，提示云端版本落后于本地。
指纹基线机制见 `lib/services/source_fingerprint_service.dart`、
`lib/models/project_capability.dart`（`CapabilityState.fingerprint`）。

### 运维动作（写）

| 动作 | 实现 |
| --- | --- |
| 一键开通 | 建 D1 → 执行 `server/migrations/0001_init.sql`、`0002_usage.sql` → 建 R2 → 部署脚本 → 开 `workers.dev` 子域 → 写 `ADMIN_TOKEN` secret（服务端读 `env.ADMIN_TOKEN`，`server/src/auth.ts:62`）→ 回写 `serverUrl` → 调 `/admin/api/terminals` 建终端 → 写入 `ChatCredentialsStore`（DPAPI）→ 自动登录 |
| 更新 | 复用已有 `database_id` / 桶名，幂等重部署 |
| 回滚 | `POST .../deployments` 把 100% 流量指回旧版本。**限制**：跨 DO 迁移的版本不可回滚；只能回最近 100 个版本，UI 需明示 |
| 密钥轮换 | `PUT .../secrets` |
| 终端运维 | rotate / revoke / restore / delete（`server/README.md:67-70`） |
| 资源清理 | 删脚本 / 删库 / 删桶（破坏性，需二次确认） |

### 部署轨道

| 轨道 | 做法 | 适用 |
| --- | --- | --- |
| A 直连 REST API | 上传预编译 bundle（需加 `server/dist` + 构建脚本 + CI 防漂移） | 状态感知与日常运维，不依赖 Node |
| B 跑 wrangler | 本机 Node + `npx wrangler deploy`，直接吃 `server/src/*.ts` 源码 | 部署与更新 |

轨道 B 需要给 `lib/services/script_runner.dart:78-85` 增加环境变量注入能力，
否则 `CLOUDFLARE_API_TOKEN` 会写进临时 cmd 文件落盘。

## 分级清单

### C0 授权管理器（已完成，提交 `875d67a`）

| 文件 | 动作 | 要点与实际位置 |
| --- | --- | --- |
| `lib/data/app_database.dart` | 修改 | 版本 `3→4`（`:72`）；`createSchema` 补 `auth_json` 列（`:211`）；`_ensureAuthJsonColumn` 显式 `ALTER TABLE` 补列（`:223-235`） |
| `lib/models/password_entry.dart` | 修改 | 加 `authJson` 字段与 `copyWith`；`toMap/fromMap` 同步 |
| `lib/models/auth_profile.dart` | 新增 | `AuthField`（`:16`）、`AuthProfile`（`:66`）、`tryParse`（`:127`） |
| `lib/services/auth/auth_manager.dart` | 新增 | `SecretValue`（`:42`）、`AuthConsumerRegistry`（`:56`）、`AuthManager`（`:111`）、`resolve`（`:148`）、`setFieldExposure`（`:202`）、`rotateField`（`:226`） |
| `lib/screens/asset_detail_view.dart` | 修改 | 授权配置控制器（`:59`）、「授权配置（供程序调用）」区（`:522`）、字段授权开关 |
| `test/auth_profile_test.dart` | 新增 | 解析、简写、默认 `expose=false`、非法输入、往返 |
| `test/auth_manager_test.dart` | 新增 | 四道闸、取用、审计不记值、轮换与暴露开关写回 |
| `test/app_database_test.dart` | 修改 | `auth_json` 列存在、旧库升级补列且原数据不丢 |

**使用路径**：侧栏「保险箱」（`lib/core/nav_sections.dart:41`）→ 点条目进详情 →
「授权配置（供程序调用）」区填 JSON（或点「插入模板」）→ 逐字段打开「允许程序使用」→ 保存。

程序侧取用：

```dart
final manager = AuthManager(repository: passwordRepository);
final token = await manager.resolve(
  provider: 'cloudflare',
  field: 'apiToken',
  consumer: 'cloudflare-ops',   // 必须在 AuthConsumerRegistry 白名单里
  reason: '部署聊天室 Worker',
);
final value = token.value;      // token.toString() 恒为 ***
```

### C1 Cloudflare API 客户端（已完成，提交 `9f26114`）

| 文件 | 要点与实际位置 |
| --- | --- |
| `lib/services/cloudflare/cloudflare_api_client.dart` | `CloudflareApiClient`（`:26`）、统一请求入口 `request`（`:55`）、对象/列表取值（`:121`、`:133`）、退避策略（`:243`） |
| `lib/services/cloudflare/cloudflare_settings.dart` | `CloudflareSettings`（`:7`）、插件配置 id `cloudflare_ops`（`:35`）、读写存储 `CloudflareSettingsStore`（`:91`） |
| `lib/services/cloudflare/cloudflare_credentials.dart` | `CloudflareCredentials`（`:5`）、`CloudflareCredentialProvider`（`:18`）、按字段名取用 `load`（`:29`） |
| `lib/services/cloudflare/cloudflare_identity.dart` | `CloudflareIdentityService`（`:42`）、令牌校验 `verifyToken`（`:48`）、账户列表 `listAccounts`（`:61`） |
| `test/cloudflare_api_client_test.dart` | 成功路径、错误信封映射、HTTP 状态码、429/5xx 退避重试（用 MockClient，不发真实请求） |
| `test/cloudflare_credentials_test.dart` | 自定义字段名取用、字段名不符、Account ID 未暴露、保险箱锁定 |

**字段名自定义的落地**：保险箱里 Token 存的键名可以和默认值不同，只要让设置对上即可。
设置项持久化在 `config.json` 的 `plugins.cloudflare_ops`：

```json
{
  "provider": "cloudflare",
  "tokenField": "我的Token字段",
  "accountIdField": "accountId",
  "workerName": "dobuilder-chat",
  "d1Name": "dobuilder-chat",
  "bucketName": "dobuilder-chat-files"
}
```

程序侧取凭据：

```dart
final credentials = await CloudflareCredentialProvider(
  AuthManager(repository: passwordRepository),
  settings,
).load();

final client = CloudflareApiClient(credentials.token);
final identity = CloudflareIdentityService(client);
final accounts = await identity.listAccounts();   // GET /accounts
```

### C2 状态感知与「云端」页（已完成）

| 文件 | 要点与实际位置 |
| --- | --- |
| `lib/services/cloudflare/cloudflare_inventory_service.dart` | 资源清单读取（`:170`）、`workerState` 汇总脚本/版本/部署/子域（`:219`），单项失败只记备注不抛异常 |
| `lib/services/cloudflare/cloudflare_ops_state.dart` | 快照模型（`:15`）、聚合与轮询 `CloudflareOpsState`（`:52`）、`refresh`（`:98`） |
| `lib/widgets/cloudflare_status_card.dart` | 状态视图 `CloudflareStatusView`（`:18`）：账户 / Worker / 版本 / workers.dev / D1 / R2 / 可达性 |
| `lib/screens/chat_page.dart` | 页内分段 `_segment`（`:60`）、状态视图入口 `_buildStatusView`（`:405`）、分段控件 `_SegmentSwitch`（`:985`） |
| `test/cloudflare_inventory_test.dart` | 脚本/D1/R2 解析、Worker 状态汇总、单项失败降级 |
| `test/cloudflare_ops_state_test.dart` | 刷新后快照、无账户报错、未解锁报错 |
| `test/cloudflare_status_view_test.dart` | 未解锁提示、面板骨架 |

**页面形态**：导航项由「聊天室」改名为「云端」（`lib/core/nav_sections.dart`），页内分「聊天 / 状态」两段：
「状态」段显示 Cloudflare 资源状态，30 秒轮询一次，只在可见时轮询。
不新增顶层导航项，也不改 `home_shell.dart`——这两个文件正被并行的托管文件夹 / 工程构建改动占用，
避免索引映射与侧栏项数同时变动。

**改名范围**：`nav_sections.dart` 标题与图标、`chat_page.dart` 页头与按钮、
`settings_page.dart` 云端分区文案、`chat_service.dart` / `chat_usage_service.dart` 的用户提示语。
内部日志 tag 仍用 `Chat`，便于按历史日志排查。

### C3 运维动作

- `lib/services/cloudflare/cloudflare_ops_service.dart`：一键开通、更新、回滚、密钥、终端；
- `lib/services/script_runner.dart`：增加环境变量注入；
- `server/` 侧：构建脚本（`tool/build-worker.ps1` 或 npm script）与 `server/dist` 产物；
- `lib/screens/cloudflare_ops_page.dart`：运维面板。

## 测试

- `test/auth_profile_test.dart`：合法 JSON、简写字段、`expose` 默认 false、未知版本、非法 JSON、
  provider 缺失、`toJson` 往返稳定。
- `test/auth_manager_test.dart`：已暴露字段可取；未暴露字段被拒；未注册消费方被拒；
  锁定（repository 为 null）被拒；取用后审计有记录且不含值；`rotateField` / `setFieldExposure` 写回数据库。
- `test/app_database_test.dart`：新建库含 `auth_json` 列；旧库（无该列）升级后补齐且原数据不丢。
- 质量门禁：`./tool/check.ps1`（format + analyze + test）。

## 阶段划分

1. **阶段 1（C0）**：表结构 + 模型 + `AuthManager` + 详情页 JSON 编辑区 + 单测。
2. **阶段 2（C1）**：Cloudflare API 客户端 + 令牌校验 + 账户发现。
3. **阶段 3（C2）**：状态感知 + 漂移检测 + 状态卡片。
4. **阶段 4（C3）**：运维动作 + 部署轨道 + 运维面板。

## 风险与约束

- **暴露面**：同一进程内的任何代码理论上都能拿到已授权字段的值；这是「进程内 API」的固有边界，
  用白名单 + 审计 + 字段级开关把风险压到最小，不承诺防同进程恶意代码。
- **Token 落盘**：`auth_json` 随密码库存进 SQLCipher 加密库，备份时仍是密文；不会额外做 DPAPI
  （DPAPI 只用于 `config.json` 的插件 `apiKey`，见 `lib/data/app_config.dart:461-485`）。
- **回滚受限**：Cloudflare 不允许跨 Durable Object 迁移回滚，且只保留最近 100 个版本，UI 必须明示。
- **部署轨道依赖**：轨道 B 需要本机 Node；轨道 A 需要预编译 bundle 产物，两者都会引入「产物与源码漂移」
  的维护成本，需配套构建脚本或 CI 校验。
- **并行改动**：`lib/app.dart`、`lib/composition/app_scope.dart`、`lib/services/vault_session.dart`
  已被并行的托管文件夹改动占用，本方案不修改这三个文件。

## 待确认

已定（2026-11-30）：

1. 消费方白名单初始只放 `cloudflare-ops → cloudflare` 一条（`lib/services/auth/auth_manager.dart:58-60`）；
2. 字段名允许每个服务自定义，由 `CloudflareSettings.tokenField` 对齐保险箱里的键名。

仍待确认：

3. 破坏性操作（删库 / 删桶 / 覆盖 secret）是否需要二次确认或额外授权。
4. 取用审计只写 `AppLogger`，还是另存一份独立清单文件。
5. 「云端」页里的资源名（Worker / D1 / R2）与保险箱字段名要在设置页可改，
   目前 `CloudflareSettings` 只落盘在 `plugins.cloudflare_ops`，尚未做设置界面。

已定（2026-11-30）：

- 消费方白名单初始只放 `cloudflare-ops → cloudflare` 一条（`lib/services/auth/auth_manager.dart:58-60`）；
- 字段名允许每个服务自定义，由 `CloudflareSettings.tokenField` 对齐保险箱里的键名；
- 状态面板不新增顶层 tab，放在「云端」页内的「状态」分段。
