# 插件 Agent 开发手册（Playbook）

> 状态：现行（2026-12-27 起）。面向 coding agent / 开发者：先按本文选形态与能力，
> 再跳到权威契约页，不重复抄 API 表。能力清单速查见
> [`plugin-capabilities.md`](./plugin-capabilities.md)。
>
> 推荐阅读顺序：`plugin-capabilities.md` → 本文 → 对应契约页
> （UI / SDK / Host API / 卡片 / 插件主页面）。

## 1. 先选插件形态

```text
需要页面给用户操作？
├─ 否 → 纯能力：kind=capability + actions / provides / native / uses
│        （无界面，供宿主或 plugin.invoke 调用）
└─ 是 → 页面简单、结构固定？→ render=declarative + ui.json
         页面需要运行时计算布局/条件？→ render=script + main.js(pluginUi.render)
```

- 两种页面共用同一套宿主外壳：最小视窗 **360×480**、页头固定（返回 + 重新加载 + Esc），
  禁止插件自绘页头/关闭按钮。见 [`plugin-page-shell-spec.md`](./plugin-page-shell-spec.md)。
- 卡片（数据看点 / 顶部实时面板）走 `dashboard.panels`，统一最小槽位 **240×140**，
  见 [`dashboard-card-size-contract.md`](./dashboard-card-size-contract.md)。

## 2. 最小可运行声明式页面

```json
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "com.example.demo",
  "name": "示例插件",
  "version": "1.0.0",
  "kind": "ui",
  "render": "declarative",
  "uiKind": "declarative",
  "compatibility": { "roles": ["primary"], "platforms": ["windows", "macos", "linux"] },
  "ui": "ui.json",
  "uses": ["ui.close"]
}
```

`ui.json` 元素结构、`visibleIf`、绑定与组件白名单见 [`plugin-ui-spec.md`](./plugin-ui-spec.md)
与 `plugin-template/schema/ui.schema.json`；从 `plugin-template/docs/quickstart.md` 起步。

## 3. 任务配方

### 3.1 保存/读取插件设置

- 界面输入写 `form.*`，展示读 `state.*`；`onLoad` 进入页面时把配置读进 `form/state`。
- 脚本里持久化用 `plugin.storage`（需 `permissions: ["storage"]`）；宿主动作模式用
  `manifest.actions` 实现保存/读取动作，或复用已有动作（如 `system_info.load/save`）。
- 布局与字段详见 `plugin-ui-spec.md`；`plugin.storage` 用法见 `plugin-sdk.md` §4。

### 3.2 定时刷新 / 后台采集 / 事件推送

| 需求 | 入口 | 约束 |
| --- | --- | --- |
| 顶部/千里眼卡片刷新 | `dashboard.panels[].tick` | 卡片挂载期间才跑；`intervalSeconds` 1–3600，默认 30；连续失败 3 次退避 |
| 周期采集到观测点 | `vision.points[].schedule` | `interval ≥ 30s` / `daily` / `manual`；`alwaysOn` 控制可见性条件 |
| 页面接收宿主事件 | `ui.json` `subscriptions` | 页面打开期间订阅；`onEvent` 处理动作必须在 `uses/actions`；事件源不存在会提示 |

- 插件的 QuickJS **没有定时器/cron**，不能声明关闭后后台运行。
- 定时选型细节见 [`plugin-capabilities.md`](./plugin-capabilities.md) §5，
  事件契约见 `plugin-ui-spec.md` §3.3，观测点见 `plugin-sdk.md` §5。

### 3.3 联网请求

```json
{
  "permissions": ["network"],
  "networkHosts": ["api.example.com"]
}
```

```js
const res = await plugin.network.get('https://api.example.com/data');
```

- 仅 GET/POST、不跟随重定向、响应 ≤2 MiB、超时 8s（且不超过动作 10s）、
  私网/回环/CGNAT 目标拒绝；`networkHosts` 必须声明目标主机。
- 脚本动作超时/调用次数/内存/headers/body 限额表见 `plugin-sdk.md` §5.1。
- 需要更长超时只能走带 `timeoutFor` 的宿主动作，不能靠调脚本 HTTP 超时绕过。

### 3.4 选文件后交给宿主动作

```json
{
  "type": "column",
  "gap": "sm",
  "children": [
    { "type": "button", "label": "选择文件", "variant": "primary",
      "onTap": { "action": "ui.pick_file", "params": { "title": "选择文件" } } },
    { "type": "text", "text": { "bind": "state.pickedPath" }, "visibleIf": { "path": "state.pickedPath", "exists": true } }
  ]
}
```

需要 `permissions: ["files"]` 与 `uses: ["ui.pick_file", ...后续动作]`。文件选择只返回路径；
后续内容读写/数据库/清理只能走白名单窄动作（不要找通用 `fs.*` / `process.run`）。

### 3.5 做一个数据看点卡片

1. `manifest.json` 声明 `dashboard.panels`（`id`、`title`、`display`、`card`、`metrics`、`dataSource`、`settings` 等）；
2. 写 `card.json`，默认按最小尺寸 `xs`（240×140，内容区约 216×120）排版；
3. 用 `env.sizeClass` / `env.height` 做渐进增强，底部元素必须落在可视区内；
4. `dataSource` 必须由宿主注册，否则退化为纯展示；指标 id 必须以面板 id 为前缀；
5. 卡片 tick 动作在 `manifest.uses` 声明，卡片动作 `dashboard.refresh` / `dashboard.open_settings` 无需声明。

完整契约、模板与自检清单：[`dashboard-card-size-contract.md`](./dashboard-card-size-contract.md)、
`plugin-ui-spec.md` §4.7。

### 3.6 脚本页多页导航

- `pluginUi` 提供 `render(ctx)`（同步）+ `onLoad(ctx)`；进入子页在脚本里发 `ui.navigate { page, params }`，
  返回发 `ui.back`；宿主页头返回箭头会先退页面栈，栈空才退出插件页。
- `ctx.meta.page` / `ctx.meta.params` 用于区分页面；无 `onShow/onHide`，需要刷新在 `render` 里自行判断。
- 协议与限额：[`plugin-script-ui.md`](./plugin-script-ui.md)。

## 4. 开发闭环（每轮都走）

```bash
pluginctl validate <插件目录>
# 或仓库内：
dart run core/plugin_core/bin/validate_plugin.dart <插件目录>
```

1. 改 `manifest.json` / `ui.json` / `main.js` / 卡片 JSON；
2. `pluginctl validate`（脚本 UI 会真实执行 `onLoad + render` 并校验组件树与动作白名单）；
3. LGroup「插件管理 → 安装本地插件」或升级 `-dev` 版本号重装（同版本重复安装会被拒绝）；
4. 打开插件页/卡片，看标题栏返回/重载/错误条、最小视窗与最小卡尺寸效果；
5. 看 `<数据目录>/logs/dobuilder.log`（`%APPDATA%\DoBuilder\data\logs\dobuilder.log`）；
6. 打包/发布：`pluginctl pack . --version x.y.z`、`pluginctl ship ...`
   （见 `plugin-publish-cli.md` / `plugin-repo-convention.md`）。

## 5. 发布前自检清单

- [ ] `manifest.uses` 覆盖 UI/脚本实际调用的每个动作；`manifest.permissions` 与动作/脚本桥一致；
      `kind=capability` 至少声明 `actions/provides/native/uses` 之一。
- [ ] `id` 非 `com.dobuilder.*`（第三方）；`version` 严格 semver；`compatibility` 只在桌面平台。
- [ ] `ui.json` 符合 schema；脚本 UI 声明了 `minAppVersion` 覆盖旧宿主（旧宿主不认 `render=script`）。
- [ ] 页面在 360×480（`env.viewportClass == xs`）下无横向滚动/遮挡，没有自绘页头。
- [ ] 卡片在 240×140（`env.sizeClass == xs`）下核心指标与底部元素完整可见；`xs` 档不用
      `repeater/list/image`；溢出仅在 Debug 角标可见、Release 有滚动条时仍不影响核心信息。
- [ ] 网络仅走 `plugin.network.*` / 白名单宿主动作，目标主机已进 `networkHosts`。
- [ ] 没有声明/调用被禁能力（通用 `fs.*`、`process.run`、定时器、DOM、`native` 第三方）。
- [ ] `pluginctl validate` 通过；已在真实插件页/卡片上验证一次交互与错误态。

## 6. 常见问题速查

| 现象 | 优先检查 |
| --- | --- |
| 插件禁用/加载失败 | `manifest_invalid` / 校验输出；`uses` 是否全部已注册；`minAppVersion`/`apiVersion` |
| 动作返回 `permission_missing` | `manifest.permissions` 是否声明动作要求；脚本是否漏 `networkHosts` |
| 动作返回 `action_unknown` | 动作 id 不在已注册目录，或脚本 `plugin.call` 未写进 `uses` |
| 脚本页面报错 | 页面错误条 + `dobuilder.log`；`render` 必须同步、组件树需符合白名单与限额 |
| 卡片底部被裁/出滚动条 | 是否按 240×140 排；`gap` 是否默认 12px；Debug 右下角溢出角标与日志 |
| 顶部卡片变少了 | 窗口不足时按用户顺序保留前 N 个并收起为 `+N`，不是加载失败 |
| 页面在窄窗口被压窄/遮挡 | 最小视窗 360×480；低于 360 宿主横向滚动；用 `env.viewportClass == xs` 单列 |
| 配置保存后不生效 | 动作是否写回 `state/form`；卡片配置保存后宿主会刷新数据源并通知 tick |

## 7. 文档地图

| 需要什么 | 看哪篇 |
| --- | --- |
| 能力清单 / 不能做什么 | [`plugin-capabilities.md`](./plugin-capabilities.md) |
| 逐动作参数/返回/权限/限制 | [`plugin-host-api.generated.md`](./plugin-host-api.generated.md)、`plugin-template/docs/host-actions.md` |
| manifest / ui.json 字段与组件 | [`plugin-ui-spec.md`](./plugin-ui-spec.md)、`plugin-template/schema/*.json` |
| 脚本 UI 协议与限额 | [`plugin-script-ui.md`](./plugin-script-ui.md) |
| SDK 模型 / SQLite / 安全 / 限额 | [`plugin-sdk.md`](./plugin-sdk.md) |
| 卡片尺寸 | [`dashboard-card-size-contract.md`](./dashboard-card-size-contract.md) |
| 插件主界面外壳 | [`plugin-page-shell-spec.md`](./plugin-page-shell-spec.md) |
| 原生 sidecar（仅官方） | [`native-plugin-platform-adr.md`](./native-plugin-platform-adr.md) |
| 清理规则 | [`plugin-cleanup-spec.md`](./plugin-cleanup-spec.md) |
| 发布/市场 | [`plugin-publish-cli.md`](./plugin-publish-cli.md)、[`plugin-repo-convention.md`](./plugin-repo-convention.md) |
