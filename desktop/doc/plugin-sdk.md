# LGroup 插件 SDK

> **宿主边界**：SDK 声明的 `compatibility.roles` 仅 `primary` 有效、`satellite` 废弃并在新发布校验中拒绝；`platforms` 只接受桌面平台，空集合表示在宿主允许的平台上不额外限制。插件只在桌面主终端承载，唯一判定见 [plugin-host-boundary.md](./plugin-host-boundary.md)。

> 状态：2026-12-19 初版。定义插件开发者看到的稳定契约；不是一个新的 Dart 包。

> 能力清单速查见 [`plugin-capabilities.md`](./plugin-capabilities.md)；
> 按任务落地的开发配方与自检清单见 [`plugin-agent-playbook.md`](./plugin-agent-playbook.md)。

LGroup 插件 SDK = **包契约 + 宿主 Host API + 发布工具链**。插件开发者不需要 import
Dart，也不需要把原生库打进插件；插件是 `manifest.json + ui.json + 可选 main.js` 的包，
能力通过 `manifest.uses` 调宿主已实现的动作。

---

## 1. 三层模型

| 层 | 内容 | 插件开发者怎么用 |
| --- | --- | --- |
| 包契约 | `packages/plugin_core` 的 manifest / UI DSL / 面板 / 权限校验 | 写 `manifest.json` / `ui.json`，用 `pluginctl validate` 校验 |
| Host API | `manifest.uses` 里的动作 id，宿主 Dart 实现 | 在 UI 按钮 / `main.js` 里 `action: "sqlite.table"`，参数按动作文档传 |
| 工具链 | `pluginctl` + `plugin-template` + 市场 | `pack` / `validate` / `ship` / `docs` / `sdk`；不需要 GitHub 也能本地直传 |

`plugin-template/` 里随包分发三份 SDK 资产：`schema/manifest.schema.json`、
`schema/ui.schema.json`、`plugin.d.ts`；宿主动作目录见
[`plugin-host-api.generated.md`](./plugin-host-api.generated.md)（`pluginctl docs`
同源）。这些都从 `packages/plugin_core` 生成，改契约后运行
`dart run tool/generate_plugin_sdk.dart` 再提交。

**apiVersion** 是 Host API / manifest 的兼容版本，目前为 `1`。新增动作只做向后兼容；
删除或改参数必须提升 `apiVersion` 并提供迁移说明。

### 1.1 脚本 UI（`render=script`）

复杂页面可以让 QuickJS 在运行时返回组件树：

```json
{
  "kind": "ui",
  "render": "script",
  "uiKind": "script",
  "runtime": { "entry": "main.js" }
}
```

> `uiKind` 是旧宿主的兼容别名，等价于 `render`；过渡期与 `kind` / `render` 同时写出。

```js
globalThis.pluginUi = {
  render(ctx) {
    return ui.column({ gap: 'lg' }, [
      ui.text({ text: `共 ${ctx.state.count || 0} 条` }),
    ]);
  },
};
```

- 不需要 `ui.json`；仍然只能使用白名单组件与 `manifest.uses` 动作
- 节点是扁平 JSON：`{ type, id?, ...props, children?, visibleIf? }`
- 输入状态仍由宿主持有，打字不跨桥
- 协议实现在 `packages/plugin_ui_runtime`，详细契约见
  [`plugin-script-ui.md`](./plugin-script-ui.md)

### 1.2 与 cube / bot capability 的区别

- **插件 Host API**：给声明式页面或 QuickJS 脚本用，入口是 `manifest.uses`，实现类在
  `PluginUiActionRegistry`。
- **cube / capability**：给机器人、无头 agent、CLI 用，入口是 `capabilities.catalog` /
  `cap invoke`，描述符在 `packages/capability_core`。

两者可以复用底层服务，但**不要互相冒充**：插件不能通过 `manifest.uses` 调 `os.*`，
机器人也不应该依赖某个插件包是否安装。

---

## 2. 插件开发者心智模型

```text
我的插件包
  ├─ manifest.json   —— 我是谁、要哪些权限、允许调哪些 Host API
  ├─ ui.json         —— 页面长什么样，按钮点下去调哪个 Host API
  └─ main.js（可选） —— 只做参数编排，不能直接读文件/起进程/开原生库
```

- 需要**新系统能力**：在宿主加一个窄动作，随 App 发版；插件只声明 `uses`。
- 需要**改页面/文案/流程**：改包内 `ui.json` / `main.js`，发市场版本即可。
- 不要把 SQLite 驱动、任意 `fs.*` / `process.*` 塞进插件：脚本层没有这些 API，
  `process` / `files` 目前是“声明 + 宿主动作审批”语义，不是执行权限。
- **原生 sidecar（官方插件）**：manifest 可声明 `native`（只支持 `kind: sidecar`），
  包内提供 `native/<platform>/<arch>/<entry>` 可执行文件，通过 `native.start / call /
  stop / status` 调用。只对 `com.dobuilder.*` + 官方市场开放；manifest 必须带服务端
  Ed25519 签名，二进制必须带 SHA256 与正确架构。协议见 `native-plugin-platform-adr.md`。

---

## 3. `sqlite.*` Host API

SQLite 驱动留在宿主（`sqflite_common_ffi`）。插件只拿到一个**会话 id**，真正连接在
`PluginSessionStore` 里；页面关闭 / 调 `sqlite.close` 时宿主关闭连接。

### 3.1 会话流程

```text
ui.pick_file           → state.pickedPath
sqlite.open(path)      → state.sessionId + tables
sqlite.table(table)    → columns + rows + page
sqlite.row.*           → 结构化增删改
sqlite.exec(sql)       → 查询结果 / 影响行数（页面二次确认）
sqlite.close(id)       → 释放连接
```

会话 id 按插件隔离：A 插件拿不到 B 插件的数据库连接；插件卸载 / 页面销毁时自动关闭。

### 3.2 动作清单

| 动作 | 参数 | 返回 |
| --- | --- | --- |
| `sqlite.open` | `path` | `state: {open, sessionId, dbPath, tables, tableCount}` + 初始 `form` |
| `sqlite.close` | `id` | 清空数据库状态 |
| `sqlite.tables` | `id` | `state: {tables, tableCount}` |
| `sqlite.table` | `id, table, page?` | `state: {table, columns, rows, page, pageCount, total, hasPrev, hasNext, hasRowid}` |
| `sqlite.page` | `id, table, page, direction: prev/next` | 同上，页号由宿主夹紧 |
| `sqlite.row.load` | `id, table, rowid` | `form: {editOpen, editRowid, row}` |
| `sqlite.row.blank` | `id, table` | `form: {addOpen, row}` |
| `sqlite.row.insert` | `id, table, values, page?` | 刷新后的表状态，关闭新增弹窗 |
| `sqlite.row.update` | `id, table, rowid, values, page?` | 刷新后的表状态，关闭编辑弹窗 |
| `sqlite.row.delete` | `id, table, rowid, page?` | 刷新后的表状态 |
| `sqlite.exec` | `id, sql` | `state: {sqlKind, sqlColumns, sqlRows, sqlAffected, sqlResultLabel}` |

约束：

- 表名必须存在于当前库的 `sqlite_master`；列名必须来自 `PRAGMA table_info`，不能借
  `values` 塞任意列。
- 行级增删改依赖 `rowid`；`WITHOUT ROWID` 表先只支持 SQL 视图，`hasRowid=false`。
- 原始 SQL 只走 `sqlite.exec`，页面必须带 `confirm`；这和结构化 CRUD 是两条路径。
- 这些动作在 Host API spec 里声明 `kOfficialPluginActionAccess`（官方发布者 +
  市场/内置安装来源），本地文件夹安装的同名插件不能调用。

### 3.3 声明式页面片段

```json
{
  "type": "dataGrid",
  "rows": { "bind": "state.rows" },
  "columnsBind": { "bind": "state.columns" },
  "rowActions": [
    {
      "label": "删除",
      "variant": "danger",
      "confirm": { "title": "删除这一行", "message": "删除后无法恢复。", "actionLabel": "删除" },
      "onTap": {
        "action": "sqlite.row.delete",
        "params": {
          "id": "{{state.sessionId}}",
          "table": "{{state.table}}",
          "rowid": "{{item._rowid_}}",
          "page": "{{state.page}}"
        }
      }
    }
  ]
}
```

`columnsBind` 是本次为 SQLite 增加的 DSL 能力：`state.columns` 由
`sqlite.table` 返回，避免为每个库手写固定列。

---

## 4. 安全边界

- `uses` 是白名单；宿主缺少动作时整包不可用，不会运行时才报错。
- `permissions` 是真实执行边界：宿主动作通过 `PluginActionPermissionAware` 在调度前
  统一校验，缺权限直接返回 `permission_missing`；脚本桥的 `storage` / `network` /
  `notifications` 也按同一份声明放行。`native` / `process` / `files` 在脚本层没有
  通用 API，只能走宿主窄动作（文件选择器、清理、启动项等）。
- 安装与更新前会弹出权限确认框：按 `kPluginPermissionCatalog` 逐项展示中文说明与
  敏感标记；升级新增权限/域名/原生能力时高亮提示并重新确认。
- 个人数据按域拆分：`library` 只覆盖本插件导入条目；读取用户共享资料库条目、文件夹树
  或播放共享音频还需额外声明 `library.shared`。未被任何 `uses` 动作、脚本桥或原生能力
  消费的声明会在校验中告警，新发布直接拒绝。
- SQLite 只操作用户在文件选择器里选中的库；宿主校验 SQLite 文件头，避免把任意文件
  当数据库打开。
- 写操作经过结构化参数校验；原始 SQL 必须在 UI 里二次确认。
- 不要给插件开放通用 `fs.*` / `process.run`；新增能力按 `sqlite.*` 这种窄接口加。

---

## 5. 定时任务的真实语义

插件脚本**没有定时器**（`webApis: JsWebApis.none()`），也没有 DOM 或后台常驻调度。
所有「定时」都是宿主驱动的，插件只声明意图：

- `dashboard.panels[].tick`：只在卡片**挂载期间**跑——页面关闭、切走分区、应用进入
  后台都会停；周期 1–3600s，默认 30s；连续失败 3 次停表，等下一次页面重新挂载。
  卡片 tick 里的网络请求会形成高频请求，声明了 `network` 且 `tick < 10s` 的卡片
  在评审时会被要求给出理由。
- `vision.points[].schedule`：真实采集调度，支持 `interval`（最小 30s）、`daily`
  （`HH:mm` + 周几 + `cn-workday`）与 `manual`；插件观测点 `alwaysOn=false`，
  只有大盘可见或被有条件规则引用时才采集。
- 事件订阅（`subscriptions`）是宿主推送，不是定时器：不产生周期执行。

插件**不能声明 cron**，也**不能声明应用关闭后仍运行的任务**。需要后台执行请走
自动化任务 / worker / 宿主动作（`uses`），由宿主负责生命周期。

### 5.1 限额表

| 项目 | 当前值 | 位置 |
| --- | --- | --- |
| 脚本动作超时 | 10s | `plugin_script_runtime.dart` `PluginScriptConfig.timeout` |
| HTTP 超时 | 8s（不超过动作超时） | `PluginScriptConfig.effectiveHttpTimeout` |
| HTTP 响应上限 | 2 MiB，仅 UTF-8 文本 | `plugin_http_client.dart` |
| 重定向 | 不跟随 | `plugin_http_client.dart` |
| DNS 预检 | 解析到私网 / 回环 / CGNAT 拒绝 | `plugin_http_client.dart` |
| headers | ≤20 个，name ≤64（RFC 7230 token）、value ≤256，禁控制字符 | `parsePluginScriptHeaders` |
| POST body | ≤2 MiB | `_networkPost` |
| URL | ≤2048 字符 | `_networkGet` / `_networkPost` |
| 单次动作宿主调用 | ≤100 次 | `PluginScriptConfig.maxHostCalls` |
| 脚本内存 | 32 MiB | `PluginScriptConfig.memoryLimit` |
| 通知 | title ≤80、body ≤2000 | `_notify` |
| 面板 tick | 1–3600s，默认 30s，失败 3 次停表 | `dashboard.dart` |
| 观测点 interval | ≥30s | `vision_points.dart` |

插件若要更长的网络时间，必须在 `uses` 宿主动作里实现（动作有自己的 `timeoutFor`），
不能靠调大脚本 HTTP 超时绕过。

---

## 6. 发布

```bash
pluginctl validate ../lg-plugin/com.dobuilder.sqlite_editor
pluginctl pack ../lg-plugin/com.dobuilder.sqlite_editor --version 1.1.0
pluginctl ship ../lg-plugin/com.dobuilder.sqlite_editor --version 1.1.0
```

宿主 App 的 `apiVersion` 低于包要求时，市场解析会拒绝；插件升级前先确认 `minAppVersion`。
