# 插件能力总览（能力地图）

> 状态：现行（2026-12-27 起）。本文回答「插件开发具备哪些能力、走哪个入口、受什么限制」，
> 是插件能力的**索引层**，不重复动作参数与组件字段；逐动作细节见
> [`plugin-host-api.generated.md`](./plugin-host-api.generated.md) 与
> `plugin-template/docs/host-actions.md`，字段全集见 `plugin-template/schema/*.json`。
>
> 配套阅读：[`plugin-agent-playbook.md`](./plugin-agent-playbook.md)（按任务选能力的开发配方）。

## 1. 能力总览

| 能力域 | 插件入口 | 需要声明 / 权限 | 第三方可用性 | 关键限制 | 详读 |
| --- | --- | --- | --- | --- | --- |
| 声明式页面 | `kind=ui` + `render=declarative` + `ui.json` | 无 | 可用 | 白名单组件，不能写任意样式/Widget；最小视窗 360×480 | [`plugin-ui-spec.md`](./plugin-ui-spec.md)、[`plugin-page-shell-spec.md`](./plugin-page-shell-spec.md) |
| 脚本 UI 页面 | `render=script` + `runtime.entry=main.js` + `pluginUi.render(ctx)` | 无 | 可用 | 返回白名单组件树；无 DOM/定时器/任意 JS 库；`minAppVersion` 须覆盖旧宿主 | [`plugin-script-ui.md`](./plugin-script-ui.md) |
| 无界面能力插件 | `kind=capability` + `actions` / `provides` / `native` / `uses` 至少一项 | 无 | 可用（动作实现受权限/官方规则约束） | 不得声明 `ui` / `render` / `runtime`；供宿主或 `plugin.invoke` 调用 | [`plugin-ui-spec.md`](./plugin-ui-spec.md)、`plugin-sdk.md` §1.2 |
| 调用宿主动作 | `manifest.uses` + UI `onTap` / 脚本 `plugin.call` | 动作自身要求的 `permissions`；脚本还需 `uses` 白名单 | 大部分可用；部分仅官方 `com.dobuilder.*` + market 来源 | 动作未注册整包禁用；缺权限返回 `permission_missing` | [`plugin-host-api.generated.md`](./plugin-host-api.generated.md) |
| 动作提供者 | `manifest.provides` + `manifest.actions` | 按 implements 的宿主动作 | 受该动作策略限制 | 同名动作不能同时出现在 `provides` 与 `uses` | `plugin-template/schema/manifest.schema.json` |
| 表单与页面状态 | `form.*` / `state.*`、UI `bind`、`visibleIf` | 无 | 可用 | 输入态由宿主持有；条件支持 `equals/notEquals/inList/exists/empty/gt/gte/lt/lte/contains` | [`plugin-ui-spec.md`](./plugin-ui-spec.md) |
| 插件本地存储 | 脚本 `plugin.storage` / UI 状态通道（按宿主实现） | `storage` | 可用 | 键值存储，按插件隔离；不是任意文件访问 | `plugin-sdk.md` §4 |
| 联网 | 脚本 `plugin.network.get/post` 或宿主动作 | `network` + `networkHosts` | 可用 | 仅 GET/POST；不跟随重定向、2 MiB、8s 超时（不超过动作 10s）、DNS 私网/回环拦截、headers/body/URL 限额 | `plugin-sdk.md` §5.1 |
| 系统通知 | 脚本 `plugin.notify` 或宿主动作 | `notifications` | 可用 | title ≤80、body ≤1000；是否真正弹出受用户全局通知偏好约束 | `plugin-sdk.md` §5.1 |
| 文件 / 目录选择与保存路径 | `ui.pick_file` / `ui.save_file` | `files` | 可用 | 只返回用户选中的路径，不直接写文件；超时 600s | `plugin-host-api.generated.md` |
| 文件内容读写（窄接口） | `files.data.*` 等宿主动作 | `files` | 部分仅官方 | 只能作用应用数据目录，路径不能越界；按动作目录标记官方限制 | `plugin-host-api.generated.md` |
| SQLite 数据浏览/编辑 | `sqlite.*` | 按动作（`files` 等） | 仅官方插件（`kOfficialPluginActionAccess`） | 只操作用户在文件选择器选中的库；表/列名必须真实存在；原始 SQL 需 UI 二次确认 | `plugin-sdk.md` §3 |
| 应用痕迹 / 清理 / 进程 | `cleaner.*`、`app_traces.*`、`opencode_*` 等 | `files` / `process` 等（按动作） | 仅官方或受动作限制 | 目标由插件 `cleanup.json` 规则约束，动作参数不能越权指定目标 | [`plugin-cleanup-spec.md`](./plugin-cleanup-spec.md)、host API 目录 |
| 系统能力（hosts / 启动项 / 输入 / 音频 / 浏览器 / 媒体 / 服务 / GSM 等） | 对应宿主动作组（`hosts.*`、`startup.*`、`input.*`、`audio.*`、`browser.*`、`media.*`、`server_manager.*`、`gsm.*`、`vault.*`、`library.*` 等） | 按动作目录 | 多数仅官方或需组件/权限 | 新系统能力先在宿主加窄动作再声明 `uses`，不开放通用 `fs.*` / `process.run` | `plugin-host-api.generated.md` |
| 数据看点卡片（实时面板 / 千里眼） | `dashboard.panels` + `card.json` / `settings.json` + `tick` | 无（数据来源动作按自身） | 可用（`dataSource` 必须由宿主注册） | 统一最小槽位 240×140；`tick` 仅卡片挂载期间运行 1–3600s（默认 30s，连续失败 3 次退避）；顶部放不下按 `+N` 收起 | [`dashboard-card-size-contract.md`](./dashboard-card-size-contract.md) |
| 千里眼观测点 | `vision.points` / `vision.dependsOn` | 采集所需动作权限 | 可用 | 宿主统一调度；`interval` 最小 30s、`daily`、`manual`；`alwaysOn=false` 时仅大盘可见或被规则引用才采集 | [`vision-observation-plan.md`](./vision-observation-plan.md)、`plugin-sdk.md` §5 |
| 事件订阅（宿主推送） | `ui.json` 顶层 `subscriptions`（`id/source/channel/onEvent`） | `onEvent` 的处理动作须进 `uses` / `actions` | 可用（受事件源可用性约束） | 只在页面打开期间订阅，关闭自动取消；事件源不存在会提示且订阅不生效；不是定时器 | [`plugin-ui-spec.md`](./plugin-ui-spec.md) §3.3 |
| 清理规则 | `cleanup` 指向包内 `cleanup.json` | `cleanup` 字段 | 规则校验可用；执行动作多在官方动作组 | 文件必须存在且校验通过，否则加载/安装被拒；目标只能来自规则 | [`plugin-cleanup-spec.md`](./plugin-cleanup-spec.md) |
| 文件打开方式 | `fileOpeners` | 无 | 可用（按平台支持） | 由宿主文件打开入口调用，参数按 manifest schema | `plugin-template/schema/manifest.schema.json` |
| 原生 sidecar | `native` + `native.start/call/stop/status` | `native` | **仅官方** `com.dobuilder.*` + 官方市场签名 | 包内 `native/<platform>/<arch>/<entry>`；须 SHA256/架构匹配；第三方不可用 | [`native-plugin-platform-adr.md`](./native-plugin-platform-adr.md) |
| 主题与响应式环境 | `env.*`（`brightness` / `surface*` / `width` / `height` / `textScale` / `viewportClass` / `pane` / `sizeClass` / `minWidth` / `minHeight`；`layoutClass` / 页面 `compact` 仅兼容保留） | 无 | 可用 | 不得自行读取窗口尺寸；页面按 `env.viewportClass`、卡片按 `env.sizeClass` 切布局，`env.pane` 只做有意的副屏差异 | `plugin-ui-spec.md` §4.8、page shell / card 契约 |
| 打包与发布 | `pluginctl validate / pack / ship`、市场 | 无 | 可用（官方走官方市场发布） | 脚本 UI 校验会真实执行 `onLoad + render`；同版本重复安装会被拒绝 | [`plugin-publish-cli.md`](./plugin-publish-cli.md) |

## 2. 权限 id 与实际能做什么

`manifest.permissions` 只接受 `kPluginPermissions` 里的已知 id：`storage` / `vault` / `library` / `library.shared` / `network` / `clipboard` / `process` / `notifications` / `files` / `native` / `input.keyboard` / `audio.output` / `component.media` / `component.browser`。
v1 是**声明 + 安装确认 + 宿主动作/脚本桥校验**语义，不等于授权任意系统调用：
安装/更新前会弹出权限确认框，逐项展示中文说明与敏感标记；更新新增权限必须重新确认。

| 权限 | 对应能力 | 说明 |
| --- | --- | --- |
| `storage` | 脚本 `plugin.storage` | 插件隔离的键值存储 |
| `network` | 脚本 `plugin.network.*` / 网络类宿主动作 | 脚本出口还需 `networkHosts` 白名单；私网/回环/CGNAT 拒绝 |
| `notifications` | 脚本 `plugin.notify` / 通知动作 | 受用户通知偏好约束 |
| `files` | `ui.pick_file` / `ui.save_file`、文件类宿主动作 | 文件选择只给路径；内容读写走窄动作且目录越界拒绝 |
| `vault` | 保险箱类宿主动作 | 仅当前插件名下条目；读取密钥需解锁 |
| `library` | 资料库类宿主动作（本插件导入条目） | 默认 `scope=own`；读写按来源隔离 |
| `library.shared` | 资料库共享读取（`scope=shared/all`、文件夹树、共享条目元数据/播放） | 必须与 `library` 同时声明；不声明时共享条目返回 `permission_missing` |
| `process` | 进程/应用痕迹类宿主动作 | 没有通用 `process.run`；仅声明 + 宿主动作审批语义 |
| `clipboard` / `native` / `input.keyboard` / `audio.output` / `component.media` / `component.browser` | 剪贴板 / sidecar / 输入音频 / 媒体与浏览器组件 | `native` 当前仅官方开放；键盘输入仅在插件页打开时生效 |

声明了但没有被任何 `uses` 动作、脚本桥或原生能力消费的权限，校验会告警，发布校验直接拒绝。

## 3. 第三方插件 vs 官方插件

- **第三方可用**：声明式/脚本 UI、白名单宿主动作、`storage/network/notifications/files` 权限对应能力、数据看点卡片、事件订阅、`cleanup.json` 规则、文件打开方式、打包发布。
- **仅官方**（`com.dobuilder.*` + 官方市场/内置安装来源，详见 host API 目录「限制」列）：
  `sqlite.*`、多数 `files.data.*`、`native.*`、系统级 `hosts/startup/input/audio/media/browser/cleaner/app_traces/vault/library/*` 等。
- **平台/角色**：插件只在桌面主终端承载体加载；`compatibility.roles` 只有 `primary` 有效，`satellite` 已废弃且新发布拒绝；`compatibility.platforms` 只接受 `windows/macos/linux`，空集合表示在宿主允许平台不额外限制。

## 4. 明确不能做的事

- 没有通用 `fs.*`（任意文件读写）、`process.run`（任意命令执行）、任意 `fetch`/HTTP 库、DOM、任意 Flutter Widget/CSS。
- 脚本没有定时器 / cron，不能声明应用关闭后继续运行的后台任务；定时能力只能走 `dashboard.panels[].tick`、`vision.points[].schedule` 或事件订阅。
- 不能修改宿主的页头/窗口外壳；不能在页面里塞无限高度嵌套滚动或自绘标题栏。
- 不能跨插件访问其他插件的数据、连接、存储；`sqlite` 连接按插件会话隔离。
- 不能绕过 `uses` 白名单与 `manifest.permissions`；未声明的动作在 UI/脚本里直接被拒绝。
- 第三方不能使用 `native` sidecar，也不能伪造官方市场签名。

## 5. 定时 / 事件 / 刷新怎么选

| 需求 | 用哪个 | 何时运行 | 备注 |
| --- | --- | --- | --- |
| 实时面板卡片刷新 | `dashboard.panels[].tick` | 卡片挂载期间，按 `intervalSeconds` | 连续失败 3 次停表并退避；网络请求高频会被评审质疑 |
| 后台/周期采集并落到千里眼 | `vision.points[].schedule` | 宿主常驻调度（`interval ≥ 30s` / `daily` / `manual`） | 需要 `alwaysOn` 或大盘可见/被规则引用 |
| 宿主事件变化主动告知页面 | `ui.json` `subscriptions` | 页面打开期间，由宿主事件总线推送 | 不是周期执行；关闭页面自动取消 |
| 用户点按钮立即执行 | UI `onTap` / 脚本 `plugin.call` | 点击时 | 受动作超时与脚本调用次数上限约束 |
