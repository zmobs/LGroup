# 插件宿主边界：桌面主终端唯一判定

> 状态：现行原则（2026-12-21）｜本文是插件「谁能装、谁能跑、谁能调用」的唯一口径。
> 代码位置：`lg-plugin-engine/packages/plugin_engine/lib/src/plugin_host_policy.dart`（私有引擎仓，本地与 `LGroup` 并列检出）。
> 其它文档只引用本文，不再各写一套判定规则。

## 1. 原则一句话

**插件只能在「桌面主终端」上加载、安装、启停、卸载和执行；分身、移动主终端、
未知 / 空平台既不装、不跑、不调用，跨端最多读取结果或发消息让桌面主终端处理。**

「桌面主终端」= 产物为 `primary` **且** 系统平台在桌面白名单里。两个条件缺一不可：
`AppArtifact` 只有 `primary` / `satellite`，单看 `primary` 会把桌面平台上的分身误放行；
单看平台又会把鸿蒙主终端误放行。

## 2. 唯一谓词与策略对象

所有判定集中在一个文件，禁止在页面 / 服务里重新拼角色与平台条件：

| 符号 | 用途 |
| --- | --- |
| `isDesktopPrimaryHost` | 当前进程是否为唯一合法宿主（`bool` 快捷谓词） |
| `canHostPlugins({role, platformId})` | 纯函数，供测试与非当前进程的显式判定 |
| `PluginHostEligibility.current` | 当前进程的完整判定结果 |
| `PluginHostEligibility.evaluate(...)` | 显式注入角色 / 平台，返回可注入到服务层的结果 |
| `PluginHostEligibility.unsupported` | 非宿主常量，供 UI 与日志共用 |
| `kPluginHostDesktopPlatformIds` | 桌面宿主平台白名单 |

`PluginHostEligibility` 同时给出：

- `allowed`：能不能装 / 跑 / 调用；
- `reason`：`not_primary` / `unknown_platform` / `not_desktop_platform`，日志用；
- `message`：统一展示文案 **「插件仅在桌面主终端可用」**，UI 用；
- `describe`：稳定日志片段，例如 `not_primary role=satellite platform=windows`。

## 3. 平台口径：对齐服务端，但更严

服务端 `lg-server/src/shared.ts` 的 `primaryKindForPlatform` 把
`windows / macos / linux` 归为 `desktop`，`harmonyos / android / ios` 归为 `mobile`；
为了让旧数据可用，它把**未知平台兜底成 desktop**。客户端
`terminal_platforms.dart` 的 `isMobilePrimaryPlatform` 与它同口径。

**插件宿主不能照搬这个兜底**：否则新增或拼错的平台 id 会被「非移动端即桌面」意外放行。
因此宿主用显式常量白名单：

```dart
const Set<String> kPluginHostDesktopPlatformIds = {'windows', 'macos', 'linux'};
```

- 空平台 → `unknown_platform`；
- 白名单外的非空平台（含 `harmonyos` / `android` / `ios` 与任何未知 id）→ `not_desktop_platform`。

当前插件市场实际只产出 Windows / macOS 制品；Linux 桌面主终端仍可安装本地包，
所以三个平台都留在宿主白名单里。**市场可用性由 `PluginMarketService` 按制品平台
再收窄一层**，宿主白名单不替市场做决定。若将来要只认 Windows，改这一处常量即可。

## 4. 门禁分层：服务层拦截，UI 只展示

判定结果由服务层强制，UI 只根据同一份结果显示或隐藏入口。**即使某个页面漏藏按钮，
非宿主也无法写入 `installed.json` 或执行插件。**

| 层 | 位置 | 拦截方式 |
| --- | --- | --- |
| 目录 / 加载 | `PluginCatalogService.load/reload`、`PluginHost.load` | 非宿主返回空目录，不读不写 `installed.json` |
| 安装 | `PluginInstallService`（安装 / 回退 / 切版本 / 启停 / 卸载 / 本地包） | 抛 `PluginInstallException(eligibility.message)` |
| 市场 | `PluginMarketService.resolve/installResolved`（列表只读可保留） | 抛 `PluginMarketException(eligibility.message)` |
| 宿主动作 | `PluginUiActionRegistry`、`PluginActionRegistry` | 返回失败 / 空动作清单，不执行 |
| 远程调用 | `BotCapabilities` / `RemoteBotAgent` 的 `plugin.invoke` | 不登记该能力；即使收到调用也返回 `hostUnsupported` |
| 大盘 / 同步 | `PluginDashboardBridge`、`LocalManageWatch`、`PluginExtensionSync` | 非宿主不注册写入型监听 / 不同步安装态 |
| UI | `ToolsPage`、`PluginManagerPanel`、`PluginMarketPanel`、`HomeShell` 快捷入口 | 不显示安装 / 管理入口，显示 `eligibility.message` |

每处服务都接受可注入的 `PluginHostEligibility`（测试或组合根显式覆盖），生产环境默认
取 `PluginHostEligibility.current`。这是测试非宿主行为的唯一注入点。

## 5. 契约收口

- `core/plugin_core` 的 `PluginCompatibility` 保留 `roles` / `platforms` 字段做兼容，
  但收紧语义：`roles` 只有 `primary` 有效，`satellite` 标记废弃并在新发布校验中拒绝；
  `platforms` 只接受桌面平台（空集合仍表示「在宿主允许的平台上不额外限制」）。
- 已发布的旧包保持可读；新包不声明 `satellite` 或移动平台。客户端宿主门禁是最终兜底。
- 公开市场下载本身是公开接口；若需更强约束，再考虑给安装下载加登录 / 签名令牌，
  不作为第一步。

## 6. 远程经桌面主终端使用插件（分阶段）

### 第一阶段（最小闭环，本文口径）

固化宿主边界：非桌面主终端不装、不跑、不调用；跨端最多读取结果，或发消息让桌面主终端处理。
**不改派发协议**，风险最低。这也是当前实现的状态。

### 第二阶段（如确需移动 / 分身直接请求插件动作，另写协议规格）

需要单独规格，明确：

1. 目标只能是桌面主终端，且在线 / 已授权；
2. 只允许只读 / 白名单插件动作，写动作必须确认；
3. 不远程渲染插件 UI，只回传结果；
4. 服务端用 `control_lease` 的 epoch / 终端类别做鉴权；
5. 现有「主终端不接收其他终端任务」规则开一个受控例外，并补审批与审计。

在第二步规格落地前，任何「移动 / 分身直接调用插件」的实现都视为越界。

## 7. 测试口径

- 纯函数：`canHostPlugins` 覆盖桌面主终端 / 移动主终端 / 分身 / 未知平台 / 空平台。
- 服务：非宿主调用安装 / 目录 / 市场服务被拒并返回统一 `message`。
- 组件：非宿主不显示安装 / 管理入口，显示「插件仅在桌面主终端可用」。
- `ui_conventions_gate` 保证文案与 UI 规范一致。
