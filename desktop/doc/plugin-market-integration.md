# 插件市场：服务端 ↔ 客户端整合说明

> **宿主边界**：市场目录对所有终端只读开放；下载 / 安装 / 解析只对桌面主终端放行，非宿主在服务层被拒（统一文案「插件仅在桌面主终端可用」）。发布新包不得声明 `satellite` 或移动平台，旧包保持可读。唯一口径见 [plugin-host-boundary.md](./plugin-host-boundary.md)。

> 状态：S5 客户端接入（2026-12-13）
> 服务端：`server/src/market.ts`、`server/migrations/0016_plugin_market.sql`（commit `36616fd`，已 cherry-pick 到 `feat/plugin-declarative-ui`）。
> 客户端：`lib/services/plugins/plugin_market_service.dart`、`lib/widgets/plugin_market_dialog.dart`。

---

## 1. 服务端契约（已实现）

| 方法 | 路径 | 鉴权 | 客户端用途 |
| --- | --- | --- | --- |
| GET | `/api/market/plugins?q=&limit=&offset=` | 公开 | 市场列表 |
| GET | `/api/market/plugins/:id` | 公开 | 详情（暂未用） |
| GET | `/api/market/plugins/:id/resolve?platform=&arch=&appApi=&uiSchema=` | 公开 | 选当前平台唯一可用版本；无精确产物时回退 `universal` |
| GET | `/api/market/download?plugin=&version=&platform=&arch=` | 公开 | 下载 zip；带 `x-plugin-sha256` |
| GET | `/api/market/revocations?since=` | 公开 | 撤销列表（客户端暂未接） |
| POST | `/api/market/plugins` | owner 会话¹ | 登记插件；`repo` 可选（纯声明式/QuickJS 插件可留空） |
| PUT | `/api/market/plugins/:id/versions/:version` | owner 会话¹ | 本地直传：写入草稿版本 `{manifest, ui}` |
| PUT | `/api/market/plugins/:id/versions/:version/artifacts/:target` | owner 会话¹ | 本地直传：流式上传 zip（`x-plugin-sha256` 头，`target=universal` 或平台目标） |
| POST | `/api/market/plugins/:id/sync` | owner 会话¹ | 按 tag 从 GitHub Release 拉版本（原生插件可选路径） |
| POST | `/api/market/plugins/:id/versions/:v/publish` | owner 会话¹ | 上架 |
| POST | `/api/market/plugins/:id/versions/:v/revoke` | owner 会话¹ | 撤销 |

> ¹ 写接口默认只认 owner 账号会话（管理台登录 / `pluginctl login`）。部署级
> `ADMIN_TOKEN` 仅在服务端设置 `MARKET_ALLOW_ADMIN_TOKEN=1` 时作为应急通道放行；
> 它同时能重置账号认证器、认领终端，不应该作为日常发布凭据。

纯声明式 / QuickJS 插件走本地直传，不需要 GitHub 仓库：`pluginctl ship <目录> --version X`
会本地打 `universal` zip，再依次调用版本写入、产物上传、上架接口。已发布版本不可覆盖，
只能升版本号；直接上传的 zip 摘要由客户端放在 `x-plugin-sha256` 头里，Worker 校验格式并
透传给下载响应，客户端仍会在下载后复核摘要。

服务端存储：

- D1：`market_plugins` / `market_versions` / `market_artifacts` / `market_revocations` / `market_audit_log`
- R2：`PLUGINS` 桶，`plugins/<id>/<version>/<platform>-<arch>.zip`
- 一个插件同时只有一个 `published` 版本；发布新版本会把旧版本转 `archived`。
- GitHub Release 需包含 `manifest.json`、`ui.json`、`<id>-<version>-<platform>-<arch>.zip`、每个 zip 的 `.sha256`；可选 `manifest.json.sig`。

---

## 2. 客户端映射

### 2.1 列表

服务端 `plugins` 数组来自 D1，字段是 **snake_case**：

```json
{"id":"com.example.demo","name":"演示","description":"…","repo":"owner/repo",
 "version":"1.0.0","host_api_version":1,"ui_schema_version":1,"published_at":1700000000000}
```

客户端 `MarketPluginSummary.tryParse` 同时读 `host_api_version` 与 `hostApiVersion`，列表页不依赖 manifest。

### 2.2 解析

`resolve` 返回（camelCase）：

```json
{
  "pluginId":"com.example.demo","version":"1.0.0",
  "hostApiVersion":1,"uiSchemaVersion":1,
  "manifest": { "...": "GitHub Release 里的 manifest.json" },
  "ui": { "schemaVersion":1, "root": { "...": "ui.json" } },
  "signature":"base64…",
  "artifact":{"platform":"windows","arch":"x64","fileName":"…zip",
              "sha256":"64hex","size":123,"url":"/api/market/download?…"}
}
```

客户端适配：

| 服务端字段 | 客户端字段 | 说明 |
| --- | --- | --- |
| `hostApiVersion` | `manifest.apiVersion` | 宿主 API 版本，目前固定 1 |
| `uiSchemaVersion` | `manifest.schemaVersion` | UI schema，目前固定 1 |
| `manifest.id/name/version/description` | 同名 | `name` 缺省用 id |
| `manifest.compatibility` | 同名 | 缺省为不限 |
| `manifest.uses` | 同名 | 缺省时从 `ui.json` 里扫 `action` 自动推导 |
| `manifest.cleanup` | 同名 | 客户端规范化 manifest 时保留；指向 zip 内的清理规则文件，安装/加载时会校验 |
| `ui` | `ui.json` 文件 | 写入解压目录后再走本地安装校验 |
| `artifact.url` | 下载地址 | 相对路径会拼上 Worker 基地址 |

### 2.3 安装流程

```
list/resolve
  → 下载 zip（流式写临时文件，边算 SHA256）
  → 校验 artifact.sha256（并核对 x-plugin-sha256 / size）
  → 解压到临时目录（拒绝 .. / 绝对路径 / 符号链接，限 500 文件 / 200MB 解压后）
  → 写入规范化 manifest.json + 服务端 ui.json
  → PluginInstallService.installFromDirectory(...)
  → installed.json + <数据目录>/plugins/<id>/<version>/
```

本地安装后的目录与 S4 完全一致，`PluginHost` 直接能读到，不需要额外格式。

### 2.4 基地址

优先级：构造参数 `baseUrl` → `chat/credentials.json` 的 `serverUrl` → `kDefaultChatServerUrl`（`https://chat.laizutuan.com`）。
市场只读接口不需要终端凭据；因此没登录/没配对的机器也能浏览与安装。

---

## 3. 安全边界与待补项

| 项 | 现状 | 说明 |
| --- | --- | --- |
| SHA256 | ✅ 流式校验，和 `artifact.sha256`、`x-plugin-sha256`、`size` 三方核对 | 防传输损坏 / 半包 |
| Ed25519 签名 | ⚠️ 服务端返回 `signature`，客户端暂未验签 | 需要客户端内置公钥（keyId 轮换），后再校验 `manifest.json.sig` |
| 撤销列表 | ✅ 服务端 `/revocations` + 客户端落盘 `plugins/revocations.json` | 打开市场时合并撤销记录；`PluginHost` 在启动/重载时把已安装的撤销版本标成停用；服务端下载接口也会拒绝撤销版本 |
| 原生二进制 | ⚠️ 只下载/落盘，未加载 | 键盘音乐等原生插件才需要；加载器是 S6 |
| 已发布版本不可变 | ✅ `/sync` 与本地直传都只允许覆盖草稿；已发布/已归档版本必须升版本号 | 避免悄悄替换客户端已缓存并校验过的版本 |
| 平台 | Windows x64 / macOS x64 / macOS arm64 | 其它平台直接报「不支持插件市场」 |
| ZIP 解压 | 一次性读入内存 | 100MB 上限内可接受；超大包后续换流式解压 |

---

## 4. 服务端上线清单

1. `npx wrangler r2 bucket create dobuilder-plugins`（`wrangler.toml` 已加 `PLUGINS`）。
2. `npm run db:migrate:remote`（执行 `0016_plugin_market.sql`）。
3. `npx wrangler secret put MARKET_GITHUB_TOKEN`（私有仓库必需；公开仓库可跳过）。
4. 用 owner 账号登录管理台（或用 `pluginctl login` 拿本机登录态）后：
   `POST /api/market/plugins` 登记 `{id,name,description,repo}`。
5. `POST /api/market/plugins/:id/sync` 拉某个 tag（Release 必须带 `.sha256` 旁路）。
6. `POST /api/market/plugins/:id/versions/:v/publish` 上架。
7. 客户端：插件页 →「插件市场」→ 安装。

> 写接口 4–6 默认只认 owner 账号会话。仅应急时在服务端显式设置
> `MARKET_ALLOW_ADMIN_TOKEN=1`，才额外接受部署级 `ADMIN_TOKEN`。

---

## 5. 与现有客户端实现的差异（需要知道的）

1. **manifest 字段**：市场 manifest 用 `hostApiVersion` / `uiSchemaVersion`；本地声明用 `apiVersion` / `schemaVersion`。客户端在 `PluginMarketService.resolve` 里做映射，市场包不需要改字段。
2. **UI 来源**：市场包把 `ui.json` 放在 Release 旁路，服务端单独存；客户端下载 zip 后把服务端返回的 `ui.json` 写入解压目录，**不依赖 zip 内是否带 UI**。
3. **原生产物**：zip 是平台原生产物（DLL/dylib 或资源），不要求包含 manifest/ui；这两份由客户端用服务端返回内容补齐。
4. **id 约束**：客户端 `plugin_core` 仍要求反向域名（如 `com.example.demo`）；服务端允许更宽（大小写、下划线）。官方插件请统一用反向域名，否则客户端会拒绝。
5. **签名**：服务端存 `manifest.json.sig`，但客户端还没有公钥；当前只保证 HTTPS + SHA256。正式发布前必须补 Ed25519 验签。

---

## 6. 测试

- `test/plugin_market_service_test.dart`：用 `MockClient` 模拟列表 / resolve / download，覆盖 snake_case 解析、流式下载 + SHA256、zip 解压、写入 manifest/ui、安装后 `PluginHost` 可见、SHA256 不匹配拒绝安装。
- `test/plugin_install_service_test.dart`：本地包安装、启停、卸载、覆盖内置。
- 插件页「插件市场」按钮在 `tools_page_host_test.dart` 的页面测试中间接覆盖（按钮可见）。
