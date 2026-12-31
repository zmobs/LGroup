# 插件声明式 UI 契约（v1）

> **宿主边界**：本文所有 UI 只在桌面主终端承载；`roles` 仅 `primary` 有效、`satellite` 废弃，`platforms` 只接受桌面平台（空集合表示在宿主允许平台上不限）。唯一判定见 [plugin-host-boundary.md](./plugin-host-boundary.md)。

> 状态：契约稿（未动代码）｜2026-12-13
> 实施进度：**S1 已完成**（`packages/plugin_core`，51 项测试）；**S2 已完成**（渲染器 + 页面宿主，12 项测试）；**S3 已完成**（宿主、动作注册表；motto 已改为市场分发）；**S4 已完成**（本地包安装/启停/卸载）；**S5 已完成**（客户端市场：目录 / resolve / 下载 / SHA256 / 安装，服务端 `market.ts` 已对接）；**S6 部分完成**（`uiKind` 三态 + `builtinId` + `permissions` 声明；`PluginHost` 把内置页面插件与声明式包合并成一份目录；市场支持更新与回退、显示撤销；新增 QuickJS 脚本运行时 `runtime.entry` + `actions`，DeepSeek 时段、二维码、OpenCode 工具、系统信息、本机 IP 已迁为随包分发插件包（声明式 / QuickJS，复用宿主动作）；座右铭已改为纯市场分发（内置包与注册表项已移除，旧版市场包由宿主兜底面板声明）；Web/原生加载仍未做）。
> 范围：只做官方插件；插件不碰本地数据；没有 JS、没有 HTML、没有脚本。
> 目标：插件 = `manifest.json` + `ui.json` + 资源；界面由宿主渲染，动作由宿主 Dart 实现（随 App 发版）。
> 首个验证插件：**motto（座右铭）**。

---

## 0. 设计原则

1. **插件包是数据，不是代码**：没有可执行脚本；`ui.json` 只能使用白名单组件。
2. **动作是宿主能力**：每个 `actionId` 由宿主注册 Dart 实现；插件必须在 `manifest.uses` 里声明，未声明/未注册一律拒绝。
3. **界面只做绑定，不做计算**：`{{path}}` 只能取值（动作参数里允许少量文本转换）；条件用 `visibleIf` 的有限操作符；格式化用宿主内置 `format` 枚举。
4. **样式只能用 token**：`tone` / `size` / `gap` / `align`，不允许自定义颜色、字体、像素值（motto 的字体/字号是**业务数据**，通过绑定传入，不算样式自定义）。
5. **新旧并存**：未迁移的内置插件继续用 `buildPage`；迁移一个、注册一个，不做大爆炸。

---

## 1. 包布局

```
# 官方插件源目录（市场分发的源码；默认不安装，可安装/卸载）
../lg-plugin/com.dobuilder.system_info/
  manifest.json
  ui.json
  icon.png

# 已安装（数据目录，可写）
<数据目录>/plugins/
  installed.json                          # 安装态索引
  com.dobuilder.motto/
    1.0.0/
      manifest.json
      ui.json
      icon.png
```

> 应用不再随包内置插件包：`assets/plugins/index.json` 与 `_loadBuiltin` 已删除，
> 官方插件统一放在 `../lg-plugin/` 作为市场源目录，用 `pluginctl ship` 发布。

`installed.json`：

```json
{
  "schemaVersion": 1,
  "plugins": {
    "com.dobuilder.motto": {
      "version": "1.0.1",
      "enabled": true,
      "installedAt": "2026-12-13T09:00:00Z",
      "sha256": "…",
      "pending": null
    }
  }
}
```

`pending` 取值：`null` / `"activate"` / `"remove"`。v1 不做 DLL，`activate` 只用于「下次启动生效」的预留；UI 文档与资源可以热加载。

---

## 2. manifest.json

```json
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "com.dobuilder.motto",
  "name": "座右铭",
  "version": "1.0.0",
  "description": "在首页卡片轮播多条座右铭。",
  "icon": "icon.png",
  "minAppVersion": "1.2.0",
  "kind": "ui",
  "render": "declarative",
  "uiKind": "declarative",
  "compatibility": { "roles": ["primary"], "platforms": [] },
  "ui": "ui.json",
  "uses": ["motto.load", "motto.save", "ui.close"],
  "dashboard": { "contributionId": "motto" }
}
```

字段约束：

| 字段 | 必填 | 约束 |
| --- | --- | --- |
| `schemaVersion` | 是 | 目前只接受 `1` |
| `apiVersion` | 是 | 宿主支持的 UI/动作 API 版本，目前只接受 `1` |
| `id` | 是 | `^[a-z][a-z0-9]*(\.[a-z][a-z0-9_-]*)+$`，≤64；`com.dobuilder.*` 保留给官方 |
| `name` | 是 | 1~40 字符 |
| `version` | 是 | 严格 semver `x.y.z` |
| `description` | 否 | ≤200 字符 |
| `icon` | 否 | 包内相对路径，png，≤256KB |
| `minAppVersion` | 否 | semver；当前 App 版本低于它时禁用 |
| `requires.hostFeatures` | 否 | 可选能力协商：`requires` 对象下的 `hostFeatures` 为字符串数组，最多 32 项，每项以字母开头、仅含字母/数字/点/下划线/连字符（大小写敏感），≤64 字符；声明了当前宿主 `kSupportedHostFeatures` 不包含的 feature 时 manifest 校验失败（插件禁用并给出原因）。`minAppVersion` 负责最低 App 版本，`hostFeatures` 负责宿主能力集协商；依赖 DSL 新特性的插件应声明对应 feature |
| `kind` | 否 | `ui` / `capability`，缺省 `ui`；`capability` 是无界面的能力插件，不得声明 `ui` / `render` / `runtime` |
| `render` | 否 | `declarative` / `script`，缺省 `declarative`；只在 `kind=ui` 时有意义 |
| `uiKind` | 否 | 已废弃：等价于 `render`，过渡期与 `kind` / `render` 同时写出 |
| `permissions` | 否 | 权限 id 数组，只接受 `kPluginPermissions`（含 `storage / vault / library / library.shared / network / clipboard / process / notifications / files / native / input.keyboard / audio.output / component.media / component.browser`）；声明即授权，安装/更新时须用户确认，`library.shared` 必须搭配 `library` |
| `compatibility.roles` | 否 | 仅 `primary` 有效；`satellite` 已废弃、新发布拒绝（旧清单兼容读取）；空数组 = 在宿主允许的平台上不额外限制 |
| `compatibility.platforms` | 否 | 仅 `windows` / `macos` / `linux`，移动平台新发布拒绝；空数组 = 在宿主允许的平台上不额外限制 |
| `ui` | 条件 | 包内相对路径；`kind=ui` 且 `render=declarative` 时必填，指向 `.json`；能力插件与脚本界面不能声明 |
| `cleanup` | 否 | 包内清理规则 `.json` 相对路径；宿主加载/安装时解析校验，契约见 [plugin-cleanup-spec.md](./plugin-cleanup-spec.md) |
| `uses` | 是 | 动作 id 列表，必须全部已注册；否则插件禁用并给出原因 |
| `dashboard.contributionId` | 否 | 关联已有大盘贡献；v1 只做校验，不动态注册面板 |
| `config` | 否 | v1 不启用（motto 用 `ui.json` 自绘配置页） |

**保留 id**：`com.dobuilder.*` 只能由内置包使用；已安装包用同 id 覆盖内置时，版本必须 ≥ 内置版本。

---

## 3. ui.json

```json
{
  "schemaVersion": 1,
  "title": "座右铭",
  "onLoad": { "action": "motto.load" },
  "subscriptions": [],
  "root": { "type": "column", "gap": "lg", "children": [] }
}
```

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `schemaVersion` | 是 | 目前只接受 `1` |
| `title` | 否 | 页面标题；缺省用 manifest.name |
| `onLoad` | 否 | 页面打开时执行一次；用于把配置读进 `state` / `form` |
| `subscriptions` | 否 | 事件订阅声明；宿主在页面打开时订阅，之后主动推事件（见 §3.3） |
| `refresh` | 否 | 页面级定时刷新：`{intervalSeconds, action}`；仅声明式 `PluginPageHost` 生效（见 §4.5） |
| `root` | 是 | 单个节点，通常是 `column` 或 `section` |

### 3.1 通用节点字段

```json
{
  "type": "text",
  "id": "optional-stable-id",
  "visibleIf": { "path": "state.loaded", "equals": true },
  "testKey": "motto-text-1"
}
```

- `type`：组件名，必须在白名单内。
- `id`：可选，仅用于调试与测试定位；不参与业务。
- `visibleIf`：条件显示，见 §5.3。
- `testKey`：可选，渲染为 `Key('plugin:<pluginId>:<testKey>')`，供测试使用。
- `onTap` / `onLongPress`：**所有节点**都可挂点击/长按动作（列表行、图片、卡片都能点）；`button` 用自己的 `onTap`，规则一致。
- `disabledIf`：条件成立时点击/长按不生效，语法同 `visibleIf`。
- `tooltip`：**所有节点**都可声明悬停提示（最长 200 字），支持字面量或绑定 `state.*` / `env.*`；卡片根节点常用它展示比紧凑正文更完整的动态说明。
- `transition`：内容变化时的过渡，见 §3.3。
- `padding`：token / 0–96 数值，也可以绑定 `state.*`；也可写四边对象 `{top?,right?,bottom?,left?}`，每边为 token（`none`/`xs`~`xl`）或 0–96 数值。
- `minWidth` / `maxWidth` / `minHeight` / `maxHeight`：通用布局尺寸约束，取 0–4096 数值或 `state.*` 绑定（映射为 `ConstrainedBox` 约束）。
- `semanticsLabel`：可选，字符串或绑定，最长 100 字；任意节点可声明，作为 `Semantics` 读屏名称。未提供显式 `focusOrder` 属性，键盘 Tab 顺序按渲染树默认顺序；可点击节点（通用 `onTap` / `onLongPress`）支持 Tab 聚焦与 `Enter` / `Space` 激活，聚焦时有可见高亮；图标按钮无可见文字时语义名优先 `tooltip`，其次 `semanticsLabel`，最后兜底「操作」。
- `heroTag`：可选，字符串或绑定，最长 64 字；任意节点可声明，渲染层用 Flutter `Hero(tag: ...)` 包裹，用于跨 Navigator 路由（如页面与弹窗之间）的共享元素过渡；DSL 暂不提供页面路由栈，跨页面转场依赖宿主路由。`tabs` 切换内容带约 180ms 的 fade + 轻微 slide 过渡。
- 调试辅助：`plugin_core` 提供 `describePluginUiTree(root)` 输出节点类型/关键属性/绑定摘要的结构树；`PluginUiController.debugSnapshot()` 返回当前 `state/form/local/ui` 与结构树摘要，供调试工具或日志排查（宿主内节点高亮与可点击校验定位仍未实现）。

### 3.3 过渡（transition）

```json
{ "transition": "fade" }
{ "transition": { "type": "slide", "durationMs": 260, "curve": "easeOutCubic",
                  "offset": 0.12, "direction": "up" } }
```

- `type`：`none` / `fade` / `slide`；字符串简写等价于默认参数。
- `durationMs`：80–600，默认 220。
- `curve`：`linear` `ease` `easeIn` `easeOut` `easeInOut` `easeInCubic` `easeOutCubic` `easeInOutCubic` `fastOutSlowIn`；默认 `easeOutCubic`。
- `offset`：0–0.5，`slide` 的起始位移比例；`direction`：`up` / `down` / `left` / `right`（默认 `down`）。
- 过渡按「绑定值变化」触发（`text` / `label` / `value` / `background` / `color` 作为切换键）；列表增删另有内置的行级淡入/收起动画。


### 3.2 样式 token

| token | 取值 |
| --- | --- |
| `gap` | `xs` `sm` `md` `lg` `xl`，或 0–96 数值，也支持 `state.*` 绑定（不写时按 `md` = 12px） |
| `padding` | `none` `xs` `sm` `md` `lg` `xl`，或 0–96 数值 / 绑定 / 四边对象 `{top,right,bottom,left}`（每边 token 或 0–96 数值） |
| `minWidth` / `maxWidth` / `minHeight` / `maxHeight` | 通用布局尺寸约束，0–4096 数值或绑定 |
| `border` | 通用容器边框，静态对象 `{width?, color?, radius?}`；`width` 1–8 默认 1；`color` 为 6/8 位 hex（缺省主题 outlineVariant）；`radius` 静态枚举 `none` / `xs` / `sm` / `md` / `lg`（缺省 `md`） |
| `shadow` | 通用阴影档位，`none` / `low` / `medium` / `high`（静态或绑定），映射低/中/高三档阴影 |
| `hoverBackground` | 通用悬停底色，hex 颜色或绑定；鼠标悬停时显示（可点击或声明了颜色的节点生效） |
| `pressedBackground` | 通用按压底色，hex 颜色或绑定；鼠标按压时显示（可点击或声明了颜色的节点生效） |
| `align` | `start` `center` `end` `stretch` |
| `justify` | `start` `center` `end` `spaceBetween` |
| `tone` | `primary` `secondary` `error` `success` `warning` |
| `size` | `small` `body` `title` `large` |
| `weight` | `normal` `medium` `bold` |
| `variant` | `primary` `secondary` `text` `danger` |

不允许 `color`、`fontSize`、`width`、`height` 等原始样式；motto 的字体/字号属于业务值，走绑定。

### 3.2.1 布局语义（`row` / `column`）

这一节是 DSL 布局的**契约**，改引擎行为前先读它。

- **间距**：没写 `gap` 时按 `md`（12px）排布——官方插件包与第三方包都依赖这个
  默认值。卡片槽位最小高度 140px 里每一处间距都要算进高度预算，卡片应显式写更小
  的 `gap`（例如 `xs`）。
  `gap` 除 token 外也可写 0–96 数值或绑定；`padding` 支持整体 token / 0–96 数值 /
  绑定，也可写四边对象 `{top?,right?,bottom?,left?}`（每边 token 或 0–96 数值）。
- **尺寸约束**：所有通用节点可声明 `minWidth` / `maxWidth` / `minHeight` / `maxHeight`
  （0–4096 数值或绑定），渲染层映射为 `ConstrainedBox`；只约束自身，不改变行内 `flex`
  分配规则。
- **行内分配**：
  - 写了 `flex` 的子节点按权重瓜分剩余空间（`flex: 1` = 占满剩余部分）。
  - **固定尺寸组件**（`button` / `status` / `image` / `spacer`）按自然宽度排布，
    不参与剩余空间分配——尾部图标按钮因此贴在行尾，而不是被塞进右半区的
    左端（落在卡片正中）。
  - 其余组件（`text` 与各种表单控件）默认参与分配，需要收缩或换行。
  - `row.shrink`（布尔或绑定，默认 `false`）：为 `true` 时，自然宽度子组件
    （`button` / `status` / `image` / `spacer`）改为可收缩的 `Flexible(loose)`，
    空间不足时收缩而不溢出；默认 `false` 保持旧布局。
- **容器样式（通用布局属性，任意节点可声明）**：
  - `border`：静态对象 `{width?, color?, radius?}`，不支持绑定；`width` 取 1–8
    默认 1；`color` 为 `#RRGGBB` / `#RRGGBBAA`，缺省使用主题 `outlineVariant`；
    `radius` 为静态枚举 `none` / `xs` / `sm` / `md` / `lg`，缺省 `md`。
  - `shadow`：`none` / `low` / `medium` / `high`（静态或绑定），映射低/中/高三档阴影。
  - `hoverBackground` / `pressedBackground`：hex 颜色或绑定，鼠标悬停 / 按压时显示；
    仅对可点击节点或已声明颜色的节点生效。注意 `hoverBackground` / `pressedBackground`
    叠在已有彩色 `background` 上时的可见性取决于颜色对比，浅色底上的浅色悬停可能不明显。
  - 这三项让封面「卡片」类场景不必再只能依赖 `section` 底色。
- **纵向伸展**：`column` 里的 `flex` 是**纵向**伸展，只在高度有界的容器里成立；
  插件页是滚动容器（高度无界），此时 `flex` 会被忽略并给出警告。要控制宽度，
  把子节点放进 `row` 并在 `row` 的子节点上写 `flex`。
- **纵向对齐**：
  - `row` 的 `align` 决定子节点的**交叉轴**（竖直方向）对齐：`start`（贴顶）/
    `center`（居中）/ `end`（贴底）/ `stretch`（拉满）。`row` 不写 `align` 时
    按 `center` 处理——同一行里不同 variant 的按钮高度/字号不同，居中才不会
    底边和文字中线同时错开。卡片角标这类「贴右上角」的场景要显式写
    `align: start`，否则小图标会浮在标题文字的垂直中线上。
  - `column` 的 `justify` 决定子节点的**主轴**（竖直方向）分布：
    `start`（贴顶）/ `center`（居中）/ `end`（贴底）/ `spaceBetween`。
    卡片里有多段内容（标题行 + 正文）时用 `start`，别让整块内容浮在卡片
    垂直中间；正文若要留在剩余空间里居中，把它单独放进一个
    `column`（`flex: 1` + `justify: center`）。
- **按钮组**：多个 `button` 放在同一行时都按自然宽度排布，不会被摊开；
  用 `justify: end` / `spaceBetween` 决定它们贴左还是贴右。
- **按钮尺寸档位**（`button.size`）：

  | 档位 | 图标按钮命中区 | 图标 | 文字按钮高度 / 字号 |
  | --- | --- | --- | --- |
  | `xs` | 20×20 | 14px | 22px / 11.5px |
  | `sm`（= `compact: true`） | 24×24 | 20px | 24px / 12px |
  | `md`（默认） | M3 默认（48×48） | 24px | 34px / 13.5px |

  卡片角标（标题行右侧的编辑/设置图标）用 `xs`：它没有文字做视觉锚点，
  默认尺寸会在标题旁显得很重。注意 Material 3 的 `IconButton` 会把尺寸折进
  `ButtonStyle` 再被 `VisualDensity` 二次压缩，`style`/`constraints` 里的
  `minimumSize` 并不作数——命中区由宿主的 `SizedBox` 兜住，别指望插件自己
  写 `size` 就能得到 20×20。

```json
{
  "type": "row",
  "align": "start",
  "gap": "sm",
  "children": [
    { "type": "text", "text": { "bind": "state.panel.title" }, "flex": 1 },
    {
      "type": "button",
      "label": "",
      "icon": "edit",
      "tooltip": "编辑",
      "variant": "text",
      "size": "xs",
      "onTap": { "action": "dashboard.open_settings" }
    }
  ]
}
```

> 这一版之前，所有没写 `flex` 的子节点都被包进弹性约束（默认权重 1），
> 于是「标题 + 图标按钮」这种最常见的卡片头会变成：标题只占一半宽，
> 图标按钮跑到卡片正中，正文被挤到下面去。座右铭卡片就是这个症状。

### 3.2.2 颜色

- `background` / `color` 接受 `#RRGGBB`，也接受 `#RRGGBBAA`（带 alpha，
  例如 `#E1EFEB80`），便于在宿主表面上叠一层半透明强调色。
- 宿主把**真实表面色**注入 `env`：`env.surface` / `env.surfaceContainerLow` /
  `env.surfaceContainer` / `env.onSurface` / `env.onSurfaceVariant` /
  `env.brightness`。插件要调出「带一点强调色的卡片底」时，用
  `env.surface` 当底色去混，**不要假定底色是纯白**——宿主的表面色来自
  Material 3 主题（浅色 `surface` ≈ `#F7F9FF`，深色 ≈ `#101418`）。
- 卡片宿主会把动作参数里的 `surface` / `brightness` 一并传给插件动作，
  卡片 tick 因此能按当前主题重算配色；主题切换时宿主会立刻重跑一次。

### 3.3 事件订阅

```json
{
  "subscriptions": [
    {
      "id": "reminder",
      "source": "reminder.due",
      "channel": "diary",
      "onEvent": { "action": "reminder.refresh" }
    }
  ]
}
```

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `id` | 是 | 页面内唯一的订阅标识；事件负载落在 `state.events.<id>` |
| `source` | 是 | 事件源 id；宿主事件总线里的源名（如 `reminder.due`、`plugin.event`） |
| `channel` | 否 | 频道；带频道的订阅只收同频道事件 |
| `onEvent` | 否 | 事件到达时宿主调用的处理动作（handler）；必须在 `manifest.uses` / `manifest.actions` 里声明 |

语义：**宿主主动推送**，不经动作调用。页面打开时宿主按声明建立订阅，之后事件源
产生事件就直接推到页面；插件不需要发起任何动作调用就能收到。

事件信封（落在 `state.events.<id>`）：

```json
{
  "name": "due",
  "source": "reminder.due",
  "channel": "diary",
  "at": 1790000000000,
  "data": { "id": "r1", "message": "该写日记了" }
}
```

- 插件按 `state.events.<id>.data.<字段>` 取负载；`name` / `at` 表示「什么事件、
  什么时候到的」。
- 最近一条事件同时落在 `state.lastEvent`，累计条数落在 `state.eventCount`。
- 声明了 `onEvent` 时，宿主用信封调用该动作，动作参数里的 `event` 就是这份信封。
- 事件源不存在时页面给出提示，订阅不生效；页面销毁时订阅自动取消。

> 范围：目前只有**声明式页面**支持订阅。QuickJS 脚本插件还没有事件回调通道
> （脚本运行时是「动作调用 → 宿主」的单向模型），后续需要时按同一份信封契约
> 补 `plugin.subscribe`。

---

## 4. 组件白名单（v1）

### 4.1 布局

| 组件 | 字段 |
| --- | --- |
| `column` | `children` `gap` `align` `justify`（`justify` 控制纵向排布）、`background`（`#RRGGBB` 或 `state/form` 绑定） |
| `row` | `children` `gap` `align` `justify` `wrap`、`background`、`shrink`（布尔或绑定，默认 `false`；为真时自然宽度子组件 `button`/`status`/`image`/`spacer` 改为可收缩 `Flexible(loose)`，空间不足不溢出） |
| `section` | `title` `description` `children` `gap`、`background`（覆盖默认区块底色）；可选 `collapsible`（布尔或绑定）、`collapsedBind`（可选 `form.*` / `local.*` 绑定，`true` 表示折叠；缺省用节点本地状态）、`actions`（可选叶子组件节点数组，最多 4 个，显示在标题右侧，如 `button`） |
| `grid` | `columns`（必填 1–12 整数或绑定）、`gap`（数值/token/绑定）、`children`（栅格子项） |
| `divider` | — |
| `spacer` | `size`（`xs`~`xl`） |
| `dialog` | `bind`（`form.*` 或 `local.*`，为真时弹出模态框，关闭写回 `false`）、`title` `description` `closeLabel` `gap` `size` `actions` `children`（`title`/`description`/`closeLabel`/`gap`/`size` 都支持绑定） |
| `tabs` | `bind`（可选，`form.*` / `local.*` 选中下标，如 `form.activeTab`、`local.activeTab`；缺省时选中态仅本地维护）、`gap`（数值/token/绑定）、`children`（若干 `tab`，至少 1 个） |
| `tab` | `label`（必填，字符串或绑定，≤40 字）、`icon`（可选，动作图标 token/绑定）、`badge`（可选，字符串/绑定，≤20 字）、`children`（页内容节点） |

`tabs` 渲染为顶部可选标签栏 + 只显示当前 tab 内容，不引入任意路由（无页面栈/路由切换动画）；`tab` 仅允许作为 `tabs` 的直接子节点，其他位置视为非法。

`section` 声明 `collapsible` 时标题区显示可点击的展开/折叠箭头，点击切换折叠状态并写回 `collapsedBind`（未提供 `collapsedBind` 时用节点本地状态）；折叠时隐藏 children；`actions` 中的叶子组件显示在标题右侧（最多 4 个）。无自定义展开/收起动画。

`grid` 将 children 作为栅格子项，按可用宽度等分列宽并用 Wrap 换行排布；可用宽度无界时回退为固定列宽。

`dialog.size` 取 `sm` / `md` / `lg`，内容区宽度分别为 360 / 520 / 720，缺省 `md`，可绑定。
`dialog.actions` 为可选数组，元素是带 `type` 的通用叶子组件节点（通常是 `button`），不允许容器组件或嵌套 `dialog`；
`actions` 非空时渲染在弹窗底部操作区，为空时保持原「标题栏关闭按钮」布局。

### 4.2 展示

| 组件 | 字段 |
| --- | --- |
| `text` | `text`（字符串或 `{bind,format}`）、`tone` `size` `weight` `align` `maxLines`（都可绑定）；可选 `fontFamily` / `fontSize`（仅绑定，见 §4.6）、`autoFit`（布尔或绑定，为真时按可用空间等比缩小，保留声明字号字体样式）、`selectable`（布尔或绑定，渲染为可选文本 `SelectableText`）、`overflow`（`ellipsis` / `clip` / `fade` / `visible` 或绑定；不写时沿用 `maxLines` 非空则为 `ellipsis` 的旧行为）、`lineHeight`（0.5–4.0 数值或绑定，行高倍数）、`letterSpacing`（-5–20 数值或绑定）、`href`（http/https 字符串或绑定，≤500 字）；`href` 非空时渲染为链接样式（主题主色 + 下划线，可点击），点击通过页面控制器调用 `browser.open`（参数 `url`）；插件需在 `manifest.uses` 声明 `browser.open` 并具备 `component.browser` 权限（按现有 Host API 发布者/权限约束） |
| `status` | `text` `tone` `icon`（`info` `success` `warning` `error`） |
| `badge` | `label`（必填，字符串或绑定，≤40 字）、`tone`（`neutral` / `primary` / `success` / `warning` / `error`，静态或绑定）；渲染为小胶囊标签 |
| `progress` | `value`（绑定 0~1；缺省或绑定为空时显示不确定进度）、`label`（支持绑定）、`tone`（支持 `state/form` 绑定）、`color`（`#RRGGBB` 或绑定）、`thickness`（1~24dp，默认 6，支持绑定）、`animate`（布尔或绑定，默认 `false`；为真且 `value` 为数值时约 250ms 补间，值不确定/非数值保持原行为） |
| `keyValue` | `items: [{label, value}]`，`value` 支持绑定；`animate`（布尔或绑定，默认 `false`；为真时数值型 `value` 补间并用其 `format` 格式化，值不确定/非数值保持原行为） |
| `image` | `src`（包内相对路径，或 `data:image/...;base64,...`）、`height`（token：`xs` 20px 行内小图标 / `sm` 80 / `lg` 180，缺省 120）、`fit`；可选 `placeholder`（字符串或绑定，≤80 字，加载中/无图时显示文案）、`errorText`（字符串或绑定，≤80 字，加载失败显示）、`aspectRatio`（0.1–10 数值或绑定，按比例约束容器）、`radius`（静态枚举 `none` / `xs` / `sm` / `md` / `lg` 圆角 token）、`width`（token `xs` / `sm` / `md` / `lg` / `xl` 对应 20 / 80 / 120 / 180 / 240，或 0–4096 数值，不支持绑定）；未写 `width` 时仍沿用通用布局 `width` / `height` 与 `aspectRatio` |
| `list` | `items`（绑定数组）、`item`（模板节点）、`emptyText`（支持绑定）、`loadingBind`（`{bind: "state.loading"}`，为真时显示宿主骨架屏）；行增删带淡入/收起过渡。行数 > 50 且所在布局有有限高度约束（例如通用 `height` / `maxHeight` 限定）时切换为 `ListView.builder` 懒构建；高度无界或 ≤ 50 行仍走原有动画列表；行内仍可用 `item.index` / `item.count`；支持 `sortBy`（字段名，支持点路径）、`sortOrder`（`asc`/`desc`，默认 `asc`）、`searchBind`（`form.*` / `local.*` 查询文本，大小写不敏感子串过滤）、`searchFields`（限定字段数组，最多 16 项，缺省搜索该项所有标量值）。仅本地 `items` 列表生效，`list.source` 分页数据源不应用；过滤排序后的列表决定 `item.index` / `item.count` |
| `dataGrid` | `rows`（绑定数组）、`columns: [{key,label,align?,format?,width?,sortable?}]` 或 `columnsBind`（绑定 `state.*` / `env.*` 的动态列）、`emptyText`、`selectBind`（`form.*` / `local.*` 行勾选）、`rowActions`、`pageSize`（1–200）、`stickyHeader`（布尔或绑定，默认 `false`）；行内 `item.*` 可用于参数绑定。`pageSize` 提供且行数超过 `pageSize` 时做本地分页，表格下方显示「上一页 / 第 X / Y 页 / 下一页」，`selectBind` 行下标仍按原始行，未提供或行数 ≤ `pageSize` 保持原样（本地分页，非懒加载）。`rowActions` 条目既支持旧式按钮 `{label,variant?,onTap,confirm?,disabledIf?}`，也支持带 `type` 的通用叶子组件节点（如 `switch` / `checkbox` / `button`），按行内 `item.*` 解析，与通用组件同校验同渲染，不允许容器组件；列支持 `width`（40–1200 数值，固定列宽）；`onRowTap`（动作，点击数据单元格按当前行 `item.*` 触发，操作列按钮不触发）、`sortBy` / `sortOrder`（对 `rows` 排序后再分页/渲染）。`stickyHeader` 在布局高度有界时（如外层 `height` / `maxHeight` 限定）固定表头、数据行区域在剩余高度内滚动；高度无界时退回普通整表；可与 `pageSize` / 排序组合。`columns[].sortable`（静态布尔，默认 `false`）：至少一列可排序时点击表头切换排序（新列按 `asc`，同列 `asc` / `desc` 切换），表头显示升降序指示；排序后决定 `item.index` / `item.count` 与分页。至此列宽、列排序、行点击、固定表头、行级 busy 全部完成（P1-3 收尾） |
| `keyGrid` | `keys: [{id,label?,x,y,w,h,kind?}]`（相对坐标，`kind` 为 `white`/`black`）、`columns` `rows` `emptyText`、`active: {session?,bind?,field?}`（session 走宿主状态通道，bind 走 `state.*`）、`onPress: {action,params?}`（鼠标点击预览，低频） |
| `dynamicForm` | `fields`（绑定数组，schema 来自 `state`/`env`/`form`）、`bind`（必须是 `form.*` 或 `local.*`，字段值写到 `bind.<key>`）、`emptyText` `gap`；字段描述 `{key,label?,type?,placeholder?,description?,enabled?,options?,min?,max?,suffix?,maxLength?,minLines?,maxLines?,onChange?}`，`type` 支持 `text`（默认）/ `multiline` / `secret` / `number` / `select` / `switch` / `checkbox` / `code` |

### 4.3 输入

| 组件 | 字段 |
| --- | --- |
| `textField` | `bind` `label` `placeholder` `maxLength` `multiline` `enabled` `required` `minLength` `pattern`（正则字符串） `autofocus`（布尔或绑定） `onChange`（动作，输入变化先写回表单再触发，参数支持 `{{event.value}}`，可配合 `debounceMs`）；`secret: true` 时显示明文/密文切换按钮；`multiline` 行高未单独提供 |
| `codeEditor` | `bind` `label` `placeholder` `enabled` `required` `minLines` `maxLines` `minLength` `maxLength` `pattern`（带行号，复用 `CodeEditor`） |
| `numberField` | `bind` `label` `min` `max` `step` `suffix` `required`（`min`/`max` 同时作为校验范围）、`stepper`（布尔或绑定，为 `true` 时显示加减按钮，按 `step` / `min` / `max` 调整数值） |
| `slider` | `bind`（`form.*`）、`label`、`min` `max` `step`、`format`（`percent` / `int`）、`enabled`、`onChange: {action, params}`（可选，拖动结束后先写回表单再触发动作） |
| `select` | `bind` `label` `options`（静态数组或 `state.*` 绑定，元素为 `{value,label}`）`placeholder` `required` `onChange: {action, params}`（可选，选完后先写回表单再触发动作） |
| `radioGroup` | `bind`（必填 `form.*`）、`label`、`options`（静态数组或 `state.*` 绑定 `[{value,label}]`）、`required`、`onChange`（动作，选中的 `option.value` 通过 `{{event.value}}` 传入） |
| `datePicker` | `bind`（必填 `form.*`，值为 `YYYY-MM-DD` 字符串）、`label`、`placeholder`、`required`、`onChange`（动作，选定新日期通过 `{{event.value}}` 传入） |
| `timePicker` | `bind`（必填 `form.*`，值为 24 小时 `HH:mm` 字符串）、`label`、`placeholder`、`required`、`onChange`（动作，新时间通过 `{{event.value}}` 传入） |
| `chips` | `bind`（可写绑定，值为选中值数组）、`label`、`options`（静态数组或 `state.*` 绑定 `[{value,label}]`）、`onChange`（动作，`event.value` 为新选中值数组）；渲染为 Wrap 排列的 FilterChip 多选组 |
| `switch` | `bind` `label` `description` `onChange: {action, params}`（可选，切换后先写回表单再触发动作；无 `label` / `description` 时渲染紧凑开关） |
| `checkbox` | `bind` `label` `description` `required`（必须勾选） `onChange: {action, params}`（可选，同 switch） |
| `segmented` | `bind` `label` `options: [{value,label}]`（配合 `visibleIf` 做视图切换） |
| `repeater` | `bind`（字符串数组）、`item`（模板，`bind:"item"`）、`minItems` `maxItems` `itemMaxLength` `addLabel` `removeLabel` |

`bind` 必须是 `form.*` 或 `local.*`（可写；`local.*` 仅页面内存态、不落盘、不参与 `button.validate` 校验）；展示组件用 `state.*` / `env.*` / `local.*`。

`select` / `switch` / `checkbox` / `radioGroup` / `datePicker` / `timePicker` 的 `onChange` 动作参数支持事件上下文：`{{event.value}}`（切换/选中的新值，布尔目标状态；`radioGroup` 为选中项 `option.value`，`datePicker` 为 `YYYY-MM-DD`，`timePicker` 为 `HH:mm`，`chips` 为新选中值数组）与 `{{event.checked}}`（勾选新值）。动作执行期间该控件进入在途禁用并呈现乐观态，动作返回后以宿主 state 为准（如 `item.*` 绑定，失败时回落到原值）；`form.*` 绑定保留切换时即刻写回的兼容语义。

`list.item` / `dataGrid` 行内模板可使用内置字段 `item.index`（0-based 当前行下标）与 `item.count`（当前列表/表格总条数；分页列表为已加载条数），绑定与动作参数模板均可用。

列表项模板（`list.item` / `repeater.item`）里的 `form.<key>` 绑定按「当前项槽位」解释：读取 `form[key][index]`，写入走 `setFormListItem`，适合勾选/启停列表行；`item.<field>` 仍用于读取当前项数据。模板内任意层容器里的 `visibleIf: {path: item.<field>}` 与 `image.src: {bind: item.icon}` 都按当前项解析（配合宿主返回的 `data:image/png;base64,...` 可显示本地图标）。

### 4.3.1 表单校验与字段错误

输入组件支持以下校验属性（缺省不校验）：`textField` / `codeEditor` 的 `required` `minLength` `maxLength` `pattern`（正则字符串）；`numberField` 的 `required` `min` `max`；`select` 的 `required`；`checkbox` 的 `required`（必须勾选）；`radioGroup` / `datePicker` / `timePicker` 的 `required`。`button.validate` / `validateForm` 已将这些组件的 `required` 纳入校验。

- 校验由 `button.validate`（布尔或绑定）触发：点击且 `validate=true` 时，先调用宿主校验当前页面可见的表单字段；`dialog` 仅在打开时校验其内容；`tabs` 有 `form.*` `bind` 时只校验当前 tab，否则校验全部 tab。`validate` 缺省/为假保持原行为。
- 校验失败时不弹 `confirm` 确认框、不执行 `onTap`；无错误时清空 `form.errors`。
- 错误写入 `form.errors.<字段路径去掉 form. 前缀>`（如 `form.addName` → `form.errors.addName`）；渲染器在对应输入组件（`textField` / `codeEditor` / `numberField` / `select` / `radioGroup` / `datePicker` / `timePicker` 等）下方展示字段错误文案；错误文案为宿主内置中文（必填 / 长度 / 格式 / 数值范围）。
- 动作返回 `PluginActionResult.fields` 时，宿主控制器同样将其合并写入 `form.errors.<字段路径>` 并在字段下方展示，见 §6.3。

### 4.4 动作

| 组件 | 字段 |
| --- | --- |
| `button` | `label`（可为空，但非空或提供 icon 之一）`variant` `onTap: {action, params}` `confirm: {title,message,actionLabel}` `disabledIf` `validate`（布尔或绑定，为真时点击先做表单校验，见 §4.3.1）；可选 `icon`（语义 token，支持绑定）、`tooltip` `compact`（图标按钮或紧凑文字按钮）、`size`（`xs`/`sm`/`md`，控件尺寸档位）、`busyLabel`（动作执行期间替换显示文案，如「保存中…」） |

**多动作**：`onTap` / `onLongPress` / `button.onTap` 既支持单个动作对象，也支持动作对象数组（最多 8 个）。数组按顺序**串行执行**，任一动作失败/超时/异常即停止后续动作；`confirm` 仍只确认一次（在整组动作开始前）。旧的单对象写法完全兼容。

**动作对象超时 / 去抖**：动作对象写作 `{action, params?, timeoutMs?, debounceMs?}`（适用于 `onTap` / `onLongPress` / `onChange` / `onLoad` / `onEvent` / `refresh.action` 等动作位置）。`timeoutMs` 取 100–600000 毫秒整数，运行时超出范围按此区间钳制，且优先于宿主动作的默认超时；`debounceMs` 取 0–5000 毫秒，对「同一动作 + 同一参数」的连续触发只执行最后一次（比较时忽略顶层 `value` / `event`）。动作对象还可声明 `retry`（0–3 整数）：动作返回失败、超时或异常时最多重试 `retry` 次（间隔约 100ms），中间失败不提前定稿状态，最终成功按成功处理，最终仍失败才设置错误。

**动作对象 `then` 链**：动作对象新增可选 `then: [动作对象...]`（非空、最多 8 项，then 内不支持嵌套 then）。动作本身成功后按顺序执行 `then` 中动作；每个动作各自应用自身的 `params` / `timeoutMs` / `debounceMs` / `retry` 与自身 `then`；任一环节失败/超时/异常即停止后续。语义与 `onTap` 数组串行一致（数组串行 + `then` 链共同构成 P1-18 完整多动作能力）。

`disabledIf` 与 `visibleIf` 用同一套条件语法（叶子 `{path, equals/notEquals/in/exists/empty/gt/gte/lt/lte/contains}`，组合 `{all:[…]}` / `{any:[…]}` / `{not:{…}}`，见 §5.3），
语义是**条件成立即禁用**；没有 `disabledIf` 的按钮永远可用。`dataGrid.rowActions`
里的 `disabledIf` 同样按行内 `item.*` 取值（例如
`{"path": "item.enabled", "equals": true}` 表示「该项已启用时禁用该操作」）。
带 `type` 的通用叶子组件节点（typed rowActions，如 `switch` / `checkbox` / `button`）
沿用同一套 `disabledIf` 语义，其中的 `item.*` 条件与绑定都按当前行解析。

**Loading 与忙碌态（统一规范）**：动作执行期间按钮自动进入忙碌态——立即禁用防重复提交，超过 150ms 在按钮内显示宿主统一转圈（可用 `busyLabel` 替换文案）；页面顶部由宿主显示细进度条，150ms 内完成的快操作不闪一下；`progress.value` 缺省／绑定为空显示不确定进度；`list.loadingBind` 为真时用宿主骨架屏占位，不显示空态。动画与时长由宿主统一实现（`widgets/app_loading.dart` + `AppMotion`），插件只声明状态，不自定义转圈动画。

**行级 busy**：旧式 `dataGrid.rowActions` 按钮在动作在途时按钮内显示行内 spinner 并禁用；typed rowActions 控件此前已支持在途禁用/乐观态。页面控制器另有内建动作 `ui.set_busy`（参数 `value`，布尔，缺省 `true`）：设置/清除页面手动忙碌态，反映在 `ui.busy` 绑定与宿主页面顶部进度条；该手动忙碌态与在途动作计数相互独立，插件使用 `ui.set_busy` 时需把它写进 `manifest.uses`（见 §6.5）。

### 4.5 生命周期动作

`ui.json` 顶层可声明 `lifecycle`，宿主在对应时机调用；动作同样受
`manifest.uses / manifest.actions` 约束：

```json
"lifecycle": {
  "show": { "action": "test.on_show" },
  "hide": { "action": "test.on_hide" },
  "dispose": { "action": "test.on_dispose" }
}
```

- `show`：进入插件页或应用回到前台；
- `hide`：切走页面、最小化、托盘、应用进入后台；
- `dispose`：关闭页面、卸载插件、退出应用（尽力而为，失败只记日志）；
- `suspend` / `resume` 预留，暂不保证每个平台都触发。

高频输入（如键盘捕获）必须在 `hide` 时停止；宿主后续会对全局捕获会话做强制兜底。

**页面级定时刷新（`refresh`）**：`ui.json` 顶层可选声明 `refresh: {intervalSeconds, action}`：

```json
"refresh": { "intervalSeconds": 30, "action": { "action": "status.load", "timeoutMs": 5000 } }
```

- `intervalSeconds`：1–3600 秒整数；
- `action`：动作对象（必须是 `manifest.uses` / `manifest.actions` 声明的动作）；
- 语义：页面可见时宿主按间隔**静默**执行 `action`——不置全局 busy、不弹 toast / 关闭，只合并返回的 `state`；页面切后台或销毁时暂停；
- 仅声明式 `PluginPageHost` 生效（脚本 UI / 卡片宿主不启用）。

### 4.6 motto 需要的两个特殊点

- `text` 支持 `fontFamily` / `fontSize` **绑定**（只接受 `form.*`），用于实时预览；这是业务值，不是任意样式。
- `text.text` 支持 `format: "firstNonEmpty"`，用于「取第一条非空座右铭」；宿主内置格式化，不是脚本。

### 4.7 数据看点卡片 profile

数据看点复用同一份 `ui.json` 渲染 widget 卡片（见 [`dashboard-widget-host-plan.md`](./dashboard-widget-host-plan.md)；尺寸契约、`env` 字段与最小尺寸适配模板见 [`dashboard-card-size-contract.md`](./dashboard-card-size-contract.md)），额外约束：

- 根节点只允许 `column` / `row` / `section`；可用展示组件为 `text` / `status` / `progress` / `keyValue` / `divider` / `spacer`；需要操作时可用 `button`（图标按钮用 `compact`）。
- 顶部紧凑槽位（`env.compact == true`）禁用 `repeater` / `list` / `image`；宿主统一保证卡片最小槽位尺寸为 **240 × 140**（顶部实时面板与千里眼页面一致，高度随系统字号缩放 1.0–1.5 倍），卡片内边距统一为左右 12、上下 10（最小内容区约 216 × 120）。窗口变窄时顶部按 240 计算单行可放列数，放不下的按已选顺序尾部收起为 `+N` 提示格，不再压缩槽位；页面卡片按 240 基准减少列数。
- 卡片宿主把真实槽位尺寸注入 `env`：`env.width` / `env.height`（逻辑像素，含宿主内边距的卡片外壳尺寸）、`env.textScale`（系统字号缩放比）、`env.sizeClass`（槽位空间档位：`xs` / `sm` / `md` / `lg`）、`env.minWidth` / `env.minHeight`（宿主保证的最小尺寸，`minHeight` 随字号缩放）；卡片 tick 动作的参数里也会带上这些值。插件可用条件比较（如 `{"path":"env.width","gte":300}`、`{"path":"env.sizeClass","equals":"xs"}`）在最小尺寸内降级隐藏次要信息，或按 `env.height` 调整展示行数；默认最小尺寸下必须能完整展示核心信息。
- 指标绑定根为 `state.metrics.<指标 id 按 . 分段>.<字段>`，字段含 `value` / `text` / `unit` / `ratio` / `status` / `label` / `updatedAt`；单指标卡片可用 `state.metric`（面板第一个可用指标），刷新结果在 `state.result.{ok,message}`，面板信息在 `state.panel.{id,title,description}`。
- 宿主动作：`dashboard.refresh`（刷新指标）、`dashboard.open_settings`（打开配置界面）；这两个动作不需要写进 `manifest.uses`，其余动作走插件自己的执行器。
- `onLoad` 在卡片挂载时执行一次；快照变化时宿主只覆盖 `state.panel` / `state.metrics` / `state.metric` / `state.result`，动作写回的 `state` 字段保留。
- 宿主不再为单个面板写 Dart 卡片；需要复杂外观时用通用组件组合，或在 `ui.json` 之外声明 `tick` 动作推送状态。
- **高度预算**：槽位统一为定高 140px（随字号缩放 1.0–1.5 倍），卡片内容应优先放进基准高度。
  超出槽位时宿主会显示滚动条改为纵向滚动兜底（Debug 下另记日志并显示溢出角标），但需要滚动才能
  看到的正文不算好的卡片设计，应配合 `env.width` / `env.height` / `env.sizeClass` 精简内容或把详情
  放进 `tooltip`；卡片里不要绑定自由字号（座右铭的卡片字号由宿主按槽位封顶：紧凑 16px / 页面 22px）。
- **配色**：卡片根节点可以声明 `background`，宿主会把它铺满整张卡（含宿主内边距）。
  底色请用 `env.surface` 派生：动作参数里宿主会带上 `surface` / `brightness`，
  主题切换时宿主会立刻重跑一次 tick 重新配色。
  根节点背景是**满铺**的，一块大面积底色会被放大，注意别用接近纯白的颜色。

### 4.8 页面响应式环境

插件页面运行在宿主分栏内，宿主按分栏自身可用视窗注入响应式 `env`，规则见 `doc/ui-conventions.md` §1.4 与 [`plugin-page-shell-spec.md`](./plugin-page-shell-spec.md)：

| 字段 | 取值 | 用法 |
| --- | --- | --- |
| `env.viewportClass` | `xs` / `sm` / `md` / `lg` | **页面推荐主依据**：`{"visibleIf": {"path": "env.viewportClass", "equals": "xs"}}` |
| `env.pane` | `main` / `side` / `single` | 仅做有意的副屏差异（如副屏只读摘要）；常规适配不要依赖它 |
| `env.width` / `env.height` | 有效视窗逻辑像素（不低于最小保证） | 细粒度阈值 |
| `env.textScale` | 1.0–1.5 | 配合最小高度估算文字占用 |
| `env.minWidth` / `env.minHeight` | 360 × 480（高度随字号缩放） | 宿主保证的最小视窗 |
| `env.layoutClass` / `env.compact` | `compact` / `medium` / `expanded`；`compact == true` | **仅兼容旧插件保留输出**，新代码不要再用 |

仪表盘卡片另用 `env.sizeClass` 与槽位类型 `env.compact`，见 §4.7 与 [`dashboard-card-size-contract.md`](./dashboard-card-size-contract.md)。

- 副屏（`env.pane == "side"`）是固定 360–460px 的窄栏，始终为 `viewportClass == xs`；主屏按常规档位响应。
- 分栏尺寸变化时宿主会刷新 `env` 并重渲染插件树，**不要缓存旧宽度**或假设窗口尺寸不变。
- 窄栏（`xs`）下不要把关键内容藏在并排第二栏：改为单列、折叠次要信息进 `tooltip`，或用 `visibleIf` 切换紧凑节点。
- 窄栏内不要写死过宽的固定宽度或横向并排的长文本；插件没有任意 CSS/布局能力，只能通过白名单组件与 `env.viewportClass` / `env.sizeClass` 组合适配。

---

## 5. 绑定、格式化与条件

### 5.1 取值

```json
{ "bind": "form.intervalSeconds" }
{ "bind": "state.savedMottos", "format": "firstNonEmpty" }
```

- 路径根只能是 `state` / `form` / `ui` / `env` / `item` / `local`。
- 路径按 `.` 分段，只支持对象字段与数组下标（`form.mottos.0`）；不支持函数、运算、括号。
- 缺失路径返回 `null`；`text` 渲染为空串，动作参数得到 `null`（由动作校验决定是否报错）。
- `local` 根：节点本地状态（如 `local.query` / `local.open`），仅页面生命周期内保留在
  内存中，**不落盘**、跨页面不保留；新开页面或新建控制器时 `local` 为空。
  - 可写范围：所有输入组件的可写绑定，以及 `tabs.bind`、`section.collapsedBind`、
    `dataGrid.selectBind`、`list.searchBind`、`dialog.bind`、`dynamicForm.bind`
    与展示属性绑定均可使用 `local.*`。
  - 表单校验 `button.validate` 只校验 `form.*` 字段，`local.*` 不参与校验。

### 5.2 格式化（白名单）

| `format` | 作用 |
| --- | --- |
| `text`（默认） | 原样转字符串；`null` → 空串 |
| `firstNonEmpty` | 数组里第一条非空字符串 |
| `joinLines` | 数组按换行拼接 |
| `bytes` | 数字 → `1.2 MB` |
| `percent` | 0~1 → `42%` |
| `datetime` | 毫秒时间戳 → 本地时间 |
| `number` | 千分位分隔，最多保留 2 位小数并去掉尾部零 |
| `currency` | 人民币格式，`¥` + 千分位 + 两位小数 |
| `date` | epoch 毫秒或 ISO 字符串 → `YYYY-MM-DD` |
| `relativeTime` | `刚刚` / `N 分钟前` / `N 小时前` / `N 天前`，更早显示日期 |
| `truncate` | 超过 24 字符截断并追加 `…`（固定 24 字符，无参数配置） |

原有格式化器（`text` / `firstNonEmpty` / `joinLines` / `bytes` / `percent` / `datetime` /
`countdown` / `duration`）行为不变；新格式化器只在宿主实现，插件只能引用名字。

### 5.3 条件

```json
{ "visibleIf": { "path": "ui.error", "exists": false } }
{ "visibleIf": { "path": "env.role", "equals": "primary" } }
{ "visibleIf": { "all": [
    { "path": "state.count", "gt": 0 },
    { "not": { "path": "state.readonly", "equals": true } }
] } }
```

叶子操作符：`equals`、`notEquals`、`in`（数组）、`exists`（布尔）、`empty`（布尔）、`gt` / `gte` / `lt` / `lte`（数值比较）、`contains`（字符串子串或数组包含）。
组合条件：`{ "all": [条件…] }` / `{ "any": [条件…] }` / `{ "not": 条件 }`；最多 6 层嵌套、一次解析最多 32 个节点。
仍不是通用表达式：没有算术与三元运算，需要计算的值请让动作返回视图字段。

---

## 6. 动作契约

### 6.1 声明

manifest 的 `uses` 列出动作 id；宿主注册表里必须存在同名实现。未声明就调用 → 运行时拒绝并报错（不是静默忽略）。

参数目前由各宿主动作自行校验；`plugin-template/schema/host-actions.json` 与
`docs/host-actions.md` 里的参数 schema 是开发者参考（`pluginctl docs` 同源），
宿主尚未统一做 JSON Schema 校验。

### 6.2 调用

```json
{ "action": "motto.save",
  "params": {
    "mottos": "{{form.mottos}}",
    "intervalSeconds": "{{form.intervalSeconds}}",
    "fontFamily": "{{form.fontFamily}}",
    "fontSize": "{{form.fontSize}}"
  } }
```

参数解析规则：

- 字符串整体等于 `{{path}}` → 取原始值（数组/数字保持类型）；
- 混排字符串里的 {{path}} 会被替换后拼接（https://{{state.host}}/{{state.path}}），值转文本；\n- 表达式支持 路径 | 转换(参数)，转换白名单：len upper lower 	rim join(分隔符) default(兜底值) int loat；\n- 没有 {{ / }} 的字符串 → 原样；
- `null` / 缺失 → 原样传给动作，由动作校验。

### 6.3 返回

```json
{ "ok": true, "state": { "savedMottos": ["…"] }, "form": {}, "toast": "已保存", "close": true }
```

| 字段 | 说明 |
| --- | --- |
| `ok` | 必填；`false` 时读 `code` / `message` |
| `state` | 浅合并进 `state` |
| `form` | 浅合并进 `form`（`onLoad` 用它初始化表单） |
| `toast` | 成功提示，走 `showGlobalAppMessage` |
| `close` | `true` 时关闭插件页 |
| `code` / `message` | 失败时的稳定错误码与可读文案 |
| `fields` | 可选，`{字段路径: 文案}`（`PluginActionResult` 字段）；字段路径使用去掉 `form.` 前缀的键（如 `addName` / `user.name`）。动作成功或失败返回时，宿主控制器将其合并写入 `form.errors.<字段路径>`，渲染器在对应输入组件下方展示字段错误（与 `form.errors` 契约一致）。返回 `ok=false` 且带 `fields` 时页面仍显示顶部错误条 |

宿主行为：有动作执行期间 `ui.busy = true`；不同动作可并发执行，仅相同 `action + 解析后 params` 的 `button` 会去重禁用并显示统一忙碌态（转圈 + 可选 `busyLabel`），页面顶部显示延迟出现的细进度条；输入组件不再因其他动作执行而整页锁定。失败显示错误条并结束忙碌态，不抛异常、不白屏。

**进度与取消**：一次动作调用期间，宿主动作用 `context.report(state: …, form: …, toast: …)`、脚本用 `plugin.report({state, form, toast})` 上报增量（`state` / `form` 浅合并，`toast` 弹轻提示）；`context.isCancelled` / `plugin.cancelled()` 感知页面取消。页面发 `ui.cancel`，参数 `{action}` 取消该动作的全部在途调用，再加 `{params}` 只取消参数完全相同的那次，不传则取消全部；取消只是信号，耗时动作应自行尽快返回。页面销毁时也会取消全部在途动作。见 §6.5。

**常驻 job**：耗时任务可以「先返回、后推送」——宿主动作（Dart）调用 `context.startJob(name, onCancel: …)` 得到 `PluginJobHandle`，把 `job.id` 写进 `state` 后先返回；随后用 `job.report(state/form/toast)` 持续推送、`job.complete(...)` 正常结束或 `job.fail(message, code: …)` 写入页面错误条。`ui.cancel` 传 `{job: jobId}` 取消指定 job，传 `{action}` 或留空也会取消同名/全部 job；页面销毁时自动取消全部 job。job 不向脚本暴露（QuickJS 没有定时器/后台生命周期），只有宿主动作可以持有。

### 6.4 Dart 形状

```dart
abstract class PluginActionHandler {
  String get id;                       // 例：motto.save
  Map<String, dynamic> get params;     // 简化的 JSON Schema 子集
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, dynamic> args,
  );
}

class PluginInvocationContext {
  final String pluginId;
  final Directory dataDirectory;
  final PluginConfigStore config;
  final Future<bool> Function(PluginConfirmRequest) confirm;
  final void Function(String message) toast;
}
```

### 6.5 v1 内置动作

| id | 参数 | 返回 | 用途 |
| --- | --- | --- | --- |
| `ui.close` | — | `{ok:true, close:true}` | 取消/关闭页面 |
| `ui.cancel` | `job?` `action?` `params?` | — | 页面控制器内建：取消指定 job / 在途动作（置位取消信号，动作自行尽快返回） |
| `ui.set_form` | 字段名 → 值（如 `{"addOpen":true}`） | — | 页面控制器内建：把字段写进 `form`（`add.name` 这种带点的键写嵌套字段）；按钮打开弹窗等纯页面交互用它 |
| `ui.set_busy` | `value`（布尔，缺省 `true`） | — | 页面控制器内建：设置/清除页面手动忙碌态，反映在 `ui.busy` 绑定与宿主页面顶部进度条；与在途动作计数相互独立，使用需写进 `manifest.uses` |
| `ui.pick_file` | `title` `extensions`（如 `["db","sqlite"]`）`multiple` `directory` `initialDirectory` | `state:{pickedCancelled,pickedPath,pickedPaths,pickedName,pickedCount}` | 弹出系统文件/目录选择器，把用户选中的路径写进 `state`；需 `permissions:["files"]`，超时 10 分钟 |
| `ui.save_file` | `title` `fileName` `extensions` `initialDirectory` | 同 `ui.pick_file`（`pickedPath` 为目标路径；取消时 `pickedCancelled:true`） | 弹出系统保存对话框，只返回路径、不写文件；需 `permissions:["files"]` |
| `motto.load` | — | `{ok:true, form:{mottos,intervalSeconds,fontFamily,fontSize}}` | 读配置 |
| `motto.save` | `mottos` `intervalSeconds` `fontFamily` `fontSize` | `{ok:true,toast,close}` | 写配置 |

`motto.load` / `motto.save` 复用 `MottoService`，行为与现有弹窗一致（去空白、去重、按码点截断、上限 10 条、间隔 1~3600、字号取预设档、字体取预设值）。

SQLite 编辑工具的 `sqlite.*` Host API（打开、分页、行级增删改、SQL 执行）与字段约定见
[`plugin-sdk.md`](./plugin-sdk.md)。

---

## 7. 配置存储

- **内置插件**：沿用 `AppConfig` 的 `plugins.<id>`（motto 现有数据不动）。
- **已安装插件**：`<数据目录>/plugins/<id>/config.json`，原子写、串行队列。
- 统一接口：

```dart
abstract class PluginConfigStore {
  Future<Map<String, dynamic>> read();
  Future<void> write(Map<String, dynamic> values);
}
```

- v1 不开放 `secret` 字段；需要密钥的插件等后续接 `SecretProtector`。
- 配置读取失败不阻塞页面：动作返回 `code=config_unreadable`，页面显示错误 + 重试。

---

## 8. 加载、合并与兼容

1. 启动时只读 `<数据目录>/plugins/installed.json`；内置页面描述（`PluginCatalog`）当前为空，作为旧版兼容通道保留。
2. 读每个包的 `manifest.json`，用 `plugin_core` 校验；失败 → 该插件标记 `invalid` 并记日志，不阻塞其他插件。
3. 同 id 合并：已安装版本 ≥ 内置页面合成版本 → 用已安装。
4. 兼容性：`minAppVersion`、`apiVersion`、`compatibility.roles/platforms`、`requires.hostFeatures` 任一不满足 → 禁用并给出原因。
5. `uses` 里有未注册动作 → 禁用（防止运行到一半报错）。
6. 插件卡片显示：名称、描述、版本、来源（内置/已安装）、状态（可用/禁用/更新/加载失败）。

**保留旧路径**：`AppPlugin.buildPage` 不为空且没有 `ui` 的插件，继续走旧渲染；迁移一个就删一个旧入口。

---

## 9. 错误模型

| code | 场景 | UI |
| --- | --- | --- |
| `manifest_invalid` | manifest 解析/校验失败 | 卡片禁用 + 原因 |
| `ui_invalid` | ui.json 解析/校验失败 | 打开时错误页 + 「重试」 |
| `api_unsupported` | `apiVersion` 不匹配 | 卡片禁用 |
| `app_too_old` | `minAppVersion` 不满足 | 卡片禁用 + 「请更新应用」 |
| `action_unknown` | 调用未注册/未声明动作 | 错误条，动作不执行 |
| `action_failed` | 动作返回 `ok=false` | 错误条 + `message` |
| `action_timeout` | 超过 10s | 错误条，可重试 |
| `component_unknown` | 遇到未知组件 | 该节点渲染为错误占位，其余正常 |

原则：**任何插件错误都不能导致 App 崩溃或白屏**。

---

## 10. 安全边界（v1）

- 无脚本、无 HTML、无网络、无文件系统访问；`image.src` 只允许包内相对路径，解析后必须仍在包目录内（禁 `..`）。
- 组件白名单；未知组件不执行。
- 动作是宿主代码，参数经 schema 校验；破坏性动作由宿主 `confirm` 二次确认。
- `uses` 声明 + 注册表双重校验；插件不能调用未声明动作。
- 只做官方插件；包签名与市场校验放到市场阶段（v1 先校验 SHA256）。

---

## 11. motto 完整示例

> 座右铭最初是首个内置验证插件，现已改为纯市场分发；下面的 manifest 与
> `ui.json` 作为标准插件包示例保留，不再放在 `assets/plugins/`。

### 11.1 `com.dobuilder.motto/manifest.json`

```json
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "com.dobuilder.motto",
  "name": "座右铭",
  "version": "1.0.0",
  "description": "在首页卡片轮播多条座右铭。",
  "icon": "icon.png",
  "minAppVersion": "1.2.0",
  "kind": "ui",
  "render": "declarative",
  "uiKind": "declarative",
  "compatibility": { "roles": ["primary"], "platforms": [] },
  "ui": "ui.json",
  "uses": ["motto.load", "motto.save", "ui.close"],
  "dashboard": { "contributionId": "motto" }
}
```

### 11.2 `ui.json`

```json
{
  "schemaVersion": 1,
  "title": "座右铭",
  "onLoad": { "action": "motto.load" },
  "root": {
    "type": "column",
    "gap": "lg",
    "children": [
      {
        "type": "text",
        "text": "可以写下多条座右铭，卡片会按设定的间隔自动滚动切换；保存后立即生效。",
        "tone": "secondary",
        "size": "body"
      },
      {
        "type": "section",
        "title": "内容",
        "children": [
          {
            "type": "repeater",
            "bind": "form.mottos",
            "minItems": 1,
            "maxItems": 10,
            "itemMaxLength": 120,
            "addLabel": "添加一条",
            "removeLabel": "删除这条",
            "item": {
              "type": "textField",
              "bind": "item",
              "maxLength": 120,
              "multiline": true,
              "placeholder": "例如：把复杂留给自己，把简单留给用户。"
            }
          }
        ]
      },
      {
        "type": "row",
        "gap": "md",
        "children": [
          {
            "type": "numberField",
            "bind": "form.intervalSeconds",
            "label": "滚动间隔",
            "min": 1,
            "max": 3600,
            "suffix": "秒"
          },
          {
            "type": "select",
            "bind": "form.fontFamily",
            "label": "字体",
            "options": [
              { "value": "", "label": "跟随应用默认" },
              { "value": "Microsoft YaHei UI", "label": "微软雅黑 UI" },
              { "value": "SimSun", "label": "宋体" },
              { "value": "SimHei", "label": "黑体" },
              { "value": "KaiTi", "label": "楷体" },
              { "value": "Consolas", "label": "等宽 Consolas" }
            ]
          },
          {
            "type": "select",
            "bind": "form.fontSize",
            "label": "字号",
            "options": [
              { "value": 12, "label": "12 px" },
              { "value": 14, "label": "14 px" },
              { "value": 16, "label": "16 px" },
              { "value": 18, "label": "18 px" },
              { "value": 20, "label": "20 px" },
              { "value": 24, "label": "24 px" },
              { "value": 28, "label": "28 px" },
              { "value": 32, "label": "32 px" }
            ]
          }
        ]
      },
      {
        "type": "section",
        "title": "预览",
        "children": [
          {
            "type": "text",
            "text": { "bind": "form.mottos", "format": "firstNonEmpty" },
            "fontFamily": { "bind": "form.fontFamily" },
            "fontSize": { "bind": "form.fontSize" },
            "autoFit": true,
            "align": "center",
            "maxLines": 2
          }
        ]
      },
      {
        "type": "row",
        "justify": "end",
        "gap": "sm",
        "children": [
          {
            "type": "button",
            "label": "取消",
            "variant": "text",
            "onTap": { "action": "ui.close" }
          },
          {
            "type": "button",
            "label": "保存",
            "variant": "primary",
            "onTap": {
              "action": "motto.save",
              "params": {
                "mottos": "{{form.mottos}}",
                "intervalSeconds": "{{form.intervalSeconds}}",
                "fontFamily": "{{form.fontFamily}}",
                "fontSize": "{{form.fontSize}}"
              }
            }
          }
        ]
      }
    ]
  }
}
```

---

## 12. 竖切任务（15~22 人日）

| 步骤 | 文件 | 验收 |
| --- | --- | --- |
| S1 核心包 | `packages/plugin_core/lib/src/{manifest,ui_document,compatibility,validation,semver}.dart` | 解析/校验/兼容性单测；无 Flutter import |
| S2 渲染器 | `lib/widgets/plugin_ui/{plugin_page_host,plugin_ui_renderer,plugin_ui_state,binding}.dart` + `components/` | 12 个组件；绑定/条件/动作/错误态 widget 测试 |
| S3 宿主 | `lib/services/plugins/{plugin_host,plugin_action_registry,plugin_config_store}.dart` + `actions/motto_actions.dart` | 合并内置/已安装；动作注册；`uses` 校验 |
| S4 motto 包 | 历史：首个内置验证包（现已改为市场分发，宿主保留动作与卡片） | 从市场安装后插件页出现「座右铭」；打开、编辑、保存、关闭；卸载后入口与面板消失 |
| S5 门禁 | `test/plugin_*_test.dart` + `tool/check.ps1` | 全部测试通过；架构门禁不新增反向依赖 |
| S6 统一目录 | `packages/plugin_core/lib/src/manifest.dart`（`uiKind`/`builtinId`/`permissions`）+ `plugin_host.dart`（内置页面合成）+ `plugin_market_service.dart`（撤销/更新） | 内置页面、声明式包、已安装包出现在同一份 `PluginHost` 目录；市场版本更高时可更新，旧版本可回退，撤销版本有提示 |

**验收清单**：

1. 只放一个文件夹到数据目录，插件页就出现入口；删掉就消失。
2. motto 页面能显示已保存的多条内容、间隔、字体、字号；保存后首页卡片立即变化。
3. 改坏 `ui.json`（未知组件/未知动作/坏 JSON）→ 显示可读错误，不崩溃。
4. 卸载已安装的 motto → 插件入口与数据大盘面板一起消失；从市场重新安装后恢复。
5. 全程没有为 motto 写新的 Flutter 页面代码。
6. 插件页只有一份目录：内置页面插件、声明式包、已安装包都来自 `PluginHost.load`；同 id 包接管内置页面时不重复出现。

---

## 13. 版本策略

- `schemaVersion` / `apiVersion` 各自由宿主维护；不兼容时**拒绝加载**而不是猜测。
- 新增字段必须可选；新增组件只增不改；删除/改语义要升 `apiVersion`。
- 插件 `version` 用 semver；已安装版本低于内置版本时不覆盖。
- 组件/字段弃用先标记、后移除；至少保留一个大版本。

### 13.1 能力协商（`requires.hostFeatures`）

- manifest 顶层新增可选 `requires: {hostFeatures: [...]}`：`hostFeatures` 为字符串数组，最多 32 项，每项以字母开头、仅含字母/数字/点/下划线/连字符，≤64 字符。
- 宿主维护能力集 `kSupportedHostFeatures`；manifest 声明了当前宿主能力集不包含的 feature 时，manifest 校验失败（插件禁用并给出原因）。旧宿主能力集较小，因此会拒绝依赖新能力的插件。
- 与 `minAppVersion` 分工：`minAppVersion` 继续负责最低 App 版本，`requires.hostFeatures` 负责宿主 DSL 能力集协商；两者独立，可同时声明。
- 未知 UI 属性仍是 warning 并静默忽略；依赖新 DSL 特性的插件应把对应 feature 写进 `requires.hostFeatures`，以便在能力不足的宿主上显式失败而不是静默降级。
- 本版本 `kSupportedHostFeatures` 列表（以 `core/plugin_core/lib/src/manifest.dart` 为准）：

``
ui.rowActions.node
ui.control.eventValue
ui.layout.gapNumber
ui.layout.paddingSides
ui.layout.constraints
ui.action.multi
ui.action.timeoutDebounceRetry
ui.template.itemIndexCount
ui.dialog.sizeActions
ui.tabs
ui.form.validation
ui.list.virtualization
ui.list.sortFilterSearch
ui.dataGrid.pageSize
ui.dataGrid.rowTapColumnWidth
ui.action.setBusy
ui.refresh.interval
ui.text.selectableOverflow
ui.image.placeholderAspectRadius
ui.a11y.semanticsLabel
ui.field.onChangeAutofocus
ui.localState
ui.layout.containerStyle
ui.layout.rowShrink
ui.format.extended
ui.action.then
ui.input.chipsStepper
ui.text.lineHeightLetterSpacing
ui.image.widthToken
ui.animation.progressKeyValue
ui.dataGrid.stickyHeaderSort
ui.text.href
ui.heroTag
ui.tabsTransition
``

---

## 14. 非目标（v1 明确不做）

- 脚本/JS/HTML/WebView；任意样式；任意网络；文件系统访问。
- 插件自定义窗口、自定义绘制、拖拽、图表、富文本。
- 第三方作者、签名、市场审核、评分、内购。
- 动态注册大盘面板（v1 只关联已有贡献）。
- macOS/Linux 的安装包与公证（先 Windows 主端验证）。

---

## 15. 后续能力路线（v2+ 规划）

> 状态：Phase A（UI 原语 + 文件选择宿主动作 + 流式进度/取消）与 Phase B（`codeEditor` / `dataGrid` / `dynamicForm`）已落地；Phase C 的会话句柄、常驻 job 与事件订阅已落地；启动项管理已完成端到端迁移验证｜2026-12-19
> 背景：存量 5 个系统工具页面插件（清理 / Hosts / 启动项 / SQLite 编辑 / 音乐键盘）已全部
> 迁到随包分发的插件包（声明式 / 脚本）；内置页面通道已在 manifest 模型重构中删除，
> 「长期保持 builtin」这一层不再存在。

### 15.1 分层原则

1. **通用原语进白名单**：至少有 2~3 个插件真实需要才新增组件，优先组合现有节点，不为单个插件开特例。
2. **系统能力留宿主**：文件选择、SQLite、注册表、hosts 写入、提权等继续通过宿主动作 + `uses` + 权限声明暴露，DSL 只声明与展示，不开放原始 fs/process。
3. **实时/原生交互不硬迁**：全局键盘钩子、实时按键流、音频、动画等不进入声明式界面职责。
4. **只增不改**：新增节点/属性必须可选，沿用 §13 版本策略；每个新组件同时更新 `ui_schema.dart`、校验器、渲染器、组件测试与渲染测试。新增组件必须同时补校验测试与渲染测试，并纳入「组件白名单与渲染器类型集合一致性门禁」（`kPluginUiRendererComponentTypes` vs `kPluginComponents`，见 P2-4 渲染测试基线）。
5. **页面级视觉基线**：官方插件主页面改动必须同步更新 `desktop/test/goldens/plugin_pages/<id>.png`；新增插件默认纳入 `plugin_pages_golden_test.dart`（仅 Windows 维护，Ahem 字体，覆盖布局/颜色/间距，不覆盖字形）。更新命令：`cd desktop && flutter test --update-goldens test/plugin_pages_golden_test.dart`。
6. **复用边界**：涉及新权限 id 时同步更新 `doc/plugin-marketplace-plan.md#4.3` 与能力文档。
7. **l10n 决策**：插件自带文案，不做 l10n——DSL 不提供「$t」/ 宿主语言包替换；宿主仅负责组件内置文案（校验错误、分页按钮、默认空态等，当前为中文）。
8. **脚本 UI 能力差异**：脚本 UI（`uiKind=script`）与声明式 UI 的组件覆盖、事件订阅、刷新、节点 local 状态等差异清单维护在 [plugin-script-ui.md](./plugin-script-ui.md)「与声明式 UI 的能力差异」小节；脚本运行时能力补齐另记后续。

### 15.2 第一层：通用 UI 原语

| 能力 | 解决什么 | 备注 |
| --- | --- | --- |
| `dialog` / 模态表单 | 新增/编辑条目等「弹一个表单」场景；目前只有按钮级 `confirm` | 复用现有输入组件；支持打开/提交/取消，动作返回关闭 |
| `tabs` / `segmented` | Hosts 的条目/源码、分区切换 | 只做切换与 `visibleIf` 联动，不做任意布局 |
| `checkbox` / 多选态 | 清理勾选、表格行选择 | 同时修 `list` 模板里的输入组件无法写回 `form` 数组的模型缺陷 |
| 逐项 busy / 有限并发 | 当前 `PluginUiController.busy` 是整页唯一布尔，逐条启停/翻页会互相锁死 | 改为节点/行级忙态，动作可声明并发策略 |
| `dataGrid` | SQLite 动态列、排序、分页、行选择、行内动作 | 高阶复合组件：仅列定义 + 排序/分页/行选择/行内动作，不开放任意渲染 |
| 动态表单 | SQLite 按表结构生成新增/编辑表单 | 已实现 `dynamicForm`：schema 来自 `state`，优先于让插件手拼 `repeater` |
| `codeEditor`（或增强 `textField`） | Hosts 源码、SQL、配置文本 | 最低要求等宽/行号/大型多行；不做完整 IDE |

### 15.3 第二层：宿主能力与运行时（不是 UI 组件）

| 能力 | 解决什么 | 备注 |
| --- | --- | --- |
| 文件/目录选择宿主动作 | `FilePicker` 选数据库、选 exe、导出保存 | 已实现 `ui.pick_file` / `ui.save_file`：路径写入 `state.pickedPath(s)`；复用 `files` 权限与 `uses` 白名单 |
| 流式进度 / job 事件 | 清理扫描等耗时任务需要增量进度与取消 | 已实现动作级进度/取消通道 `PluginActionReporter`（`context.report` / `plugin.report`）与跨动作 `PluginJobHandle`（`context.startJob` / `job.report/complete/fail`）；`ui.cancel` 支持按 `job` / `action` / 参数取消，页面销毁自动收尾 |
| 有状态会话句柄 | SQLite 连接、提权上下文等跨动作资源 | 已实现 `PluginSessionStore`：宿主动作层按插件隔离保存资源与 `onDispose`，通过 `context.openSession / sessionValue / closeSession` 使用；插件 `state` 只存句柄 id，调度器销毁时自动关闭该插件全部会话 |
| 事件订阅 | 提醒到点、设备状态变化等**宿主主动推送**的场景 | 已实现 `PluginEventBus`：`ui.json` 声明 `subscriptions`（`id/source/channel/onEvent`），页面打开时建立订阅，宿主事件到达即推到 `state.events.<id>` 并按 `onEvent` 调处理动作；不需要插件发起动作调用。首个真实事件源：`reminder.due`（提醒到点） |
| 系统能力白名单动作 | 注册表、hosts 写入、提权、sqlite | 继续走 `manifest.uses` 校验与权限策略，安全边界不因组件变多而放松 |

### 15.4 第三层：长期保持 builtin

- **音乐键盘**：全局键盘钩子、实时按键事件、虚拟键盘高亮动画、音频播放属于原生实时交互；除非未来引入受控 native view / audio 能力，否则不迁 DSL。
- **提权/系统级 UX**：UAC 提权、写前备份失败提示等由宿主动作 + 状态展示承载，不做成通用组件。
- **高度定制卡片**：清理分类卡等可后续用通用组件组合替代，优先级最低。

### 15.5 存量插件缺口对照与迁移时机

| 插件 | 主要缺口 | 可迁时机 |
| --- | --- | --- |
| 启动项管理 | dialog（或页内展开）、文件选择宿主动作、逐项 busy、表格化展示 | ✅ 已迁移（声明式包 `com.dobuilder.startup`，Phase A + `dataGrid` + `ui.set_form`；原生页面已删除，未安装时不在插件目录） |
| Hosts 编辑 | `codeEditor`、`tabs/segmented`、dialog、逐项状态、未保存拦截 | Phase A + `codeEditor` 后 |
| SQLite 编辑 | `dataGrid`、动态表单、有状态会话、文件选择 | Phase B + 会话句柄后 |
| C 盘清理 | 流式进度、勾选多选、自定义卡片信息密度 | Phase A/C 后视情况部分迁移 |
| 音乐键盘 | 实时事件、动画、音频、原生钩子 | 长期保持 builtin |

### 15.6 分阶段建议

- **Phase A（短期，性价比最高）**：`dialog`、`tabs/segmented`、`checkbox` 与 list 输入写回、逐项 busy、文件选择宿主动作、流式进度。
  - 已完成（2026-12-19）：`dialog`、`checkbox`、`segmented`、list 项 `form` 槽位写回、`switch`/`checkbox` 的 `onChange` 动作、动作并发执行与按 `action+params` 去重（取代全局互斥）、`ui.pick_file` / `ui.save_file` 文件选择与保存对话框宿主动作（复用 `files` 权限与 `uses` 白名单）。
  - 已完成（2026-12-19）：动作级流式进度与取消——`PluginActionReporter` 提供 `state` / `form` 增量浅合并与 `toast`，宿主动作用 `context.report` / `context.isCancelled`，脚本用 `plugin.report` / `plugin.cancelled()`；页面 `ui.cancel` 按动作/参数取消在途调用，页面销毁时自动取消。跨动作常驻 job/事件通道留待 Phase C。
- **Phase B（中期）**：`dataGrid`、动态表单、`codeEditor`。
  - 已完成（2026-12-19）：`codeEditor`（带行号的多行输入）、`dataGrid`（列定义、行勾选、行内动作、`item.*` 参数绑定）、`dynamicForm`（按 `state`/`env`/`form` 里的字段描述生成输入项，值写到 `form.<bind>.<key>`，支持字段级 `onChange`）。
- **Phase C（长期）**：会话型资源模型、job/事件通道，支撑「工具型插件」而不只是「表单型插件」。
  - 已完成（2026-12-19）：有状态会话句柄 `PluginSessionStore` / `PluginSessionHandle`——按插件 id 隔离、单插件上限（默认 16）、`onDispose` 释放、`context.openSession / sessionValue / findSession / closeSession`；`PluginUiActionRegistry.dispatcherFor` 每次绑定一份会话表，调度器 `dispose` 时关闭该插件全部会话（脚本调度器同时释放宿主调度器）。
  - 已完成（2026-12-19）：跨动作常驻 job——`context.startJob(name, onCancel)` 返回 `PluginJobHandle`，动作返回后继续 `report` / `complete` / `fail`；`ui.cancel` 支持 `{job}`、`{action}`、`{params}`，页面销毁自动取消全部 job。
  - 已完成（2026-12-19）：事件订阅——`ui.json` 顶层 `subscriptions` 声明 `id/source/channel/onEvent`；宿主 `PluginEventBus` 在页面打开时建立订阅，事件到达即写入 `state.events.<id>`（信封含 `name/source/at/data`）并按 `onEvent` 调用处理动作，**不经插件的动作调用**；宿主动作可用 `context.publishEvent(...)` 往通用源 `plugin.event` 广播。首个真实事件源是 `reminder.due`（日记提醒到点，`ReminderService._fireDue` 推事件）。契约见 §3.3。
  - 已完成（2026-12-19）：存量插件端到端迁移验证——启动项管理迁为声明式包 `../lg-plugin/com.dobuilder.startup/`（`ui.json` + 宿主动作 `startup.load/set_enabled/delete/add`），安装后接管原生页面、卸载后回落原生页面；迁移记录见 [`plugin-standardization-plan.md`](./plugin-standardization-plan.md) §8.1。
  - 仍待做：Hosts / SQLite / C 盘清理的端到端迁移（Hosts 源码编辑按本节末尾的规则保留原生页面，只迁包与安装态）。
- 每个阶段完成后，用对应存量插件做一次端到端迁移验证；若 DSL 表达仍明显劣化原页面体验（如 Hosts 源码编辑），保留 builtin 页面并只迁包与安装态。
- **变更记录 2026-12-31（批次 2 布局/动作/dialog/模板）**：`gap` 支持 token 或 0–96 数值及绑定；`padding` 支持 token / 0–96 数值 / 绑定 / 四边对象 `{top,right,bottom,left}`；通用布局属性新增 `minWidth/maxWidth/minHeight/maxHeight`（0–4096 数值或绑定）。`onTap` / `onLongPress` / `button.onTap` 支持动作对象数组（最多 8 个，串行执行、失败即停、`confirm` 只确认一次），旧单对象兼容。`list.item` / `dataGrid` 行内新增内置字段 `item.index`（0-based）与 `item.count`（分页列表为已加载条数），绑定与动作参数模板均可用。`dialog` 新增 `size`（`sm/md/lg` = 360/520/720，默认 `md`，可绑定）与 `actions`（可选叶子组件数组，通常为 `button`，非空渲染在底部操作区）。
- **变更记录 2026-12-31**：`dataGrid.rowActions` 支持带 `type` 的通用叶子组件节点（typed rowActions，按 `item.*` 解析、与通用组件同校验同渲染）；`switch` / `checkbox` / `select` 的 `onChange` 支持事件上下文 `{{event.value}}` / `{{event.checked}}`，渲染层等待动作完成、在途禁用并有乐观态与失败回滚；`switch` 无 `label` / `description` 时渲染紧凑开关。启动项插件行内「启用 / 停用」按钮已改为 `switch` 节点。
- **变更记录 2026-12-31（批次 2 收尾）**：新增容器/结构组件 `tabs` / `tab`（`tabs.bind` 可选 `form.*` 下标、`gap` 数值/token/绑定、children 至少 1 个 `tab`；`tab.label` 必填 ≤40 字，可选 `icon` / `badge` ≤20 字；顶部标签栏只显示当前 tab 内容，不引入任意路由）；表单校验：`textField` / `codeEditor` 支持 `required`/`minLength`/`maxLength`/`pattern`，`numberField` 支持 `required`/`min`/`max` 校验，`select` / `checkbox` 支持 `required`，`button.validate` 触发校验，失败不弹确认框、不执行 `onTap`，错误写入 `form.errors.<字段路径去掉 form. 前缀>`（无错误时清空），错误文案为宿主内置中文并展示在对应输入组件下方；`list` 在 >50 行且有有限高度约束时切 `ListView.builder` 懒构建，`dataGrid` 新增 `pageSize`（1–200）本地分页（非懒加载，`selectBind` 仍按原始行下标）；旧式 `dataGrid.rowActions` 按钮在途显示行内 spinner 并禁用；新增页面控制器内建动作 `ui.set_busy`（`value` 缺省 true，页面级手动忙碌态，与在途动作计数独立，使用需写入 `manifest.uses`）。
- **变更记录 2026-12-31（批次 3 前半）**：`ui.json` 顶层新增可选 `refresh: {intervalSeconds (1–3600), action}`，页面可见时由声明式 `PluginPageHost` 按间隔静默执行（不置全局 busy、不弹 toast/关闭，只合并 `state`），切后台/销毁暂停；动作对象新增 `timeoutMs`（100–600000，运行时钳制，优先于宿主动作默认超时）与 `debounceMs`（0–5000，对同一动作+同一参数连续触发只执行最后一次，忽略顶层 `value`/`event`），`retry` 未实现待做；通用节点新增 `semanticsLabel`（≤100 字，字符串或绑定），可点击节点支持 Tab 聚焦与 `Enter`/`Space` 激活并带聚焦高亮，图标按钮语义名优先 `tooltip`、其次 `semanticsLabel`、兜底「操作」，未提供自定义 `focusOrder`（按渲染树默认顺序）；`text` 新增 `selectable` 与 `overflow`（`ellipsis`/`clip`/`fade`/`visible` 或绑定，缺省沿用旧行为）；`image` 新增 `placeholder` / `errorText`（≤80 字，字符串或绑定）、`aspectRatio`（0.1–10 数值或绑定）与静态 `radius`（`none`/`xs`/`sm`/`md`/`lg`），`width` 档位未单独做、沿用布局 `width`/`height`。

- **变更记录 2026-12-31（批次 3 后半）**：动作对象新增 `retry`（0–3，失败/超时/异常最多重试 `retry` 次、间隔约 100ms，最终失败才显示错误），P1-20 完成；manifest 新增可选 `requires.hostFeatures`（最多 32 项、每项 ≤64 字符，当前宿主 `kSupportedHostFeatures` 不含则校验失败并禁用插件），`minAppVersion` 继续负责最低 App 版本；`textField` 新增 `autofocus`、`onChange`（先写回表单再触发，参数支持 `{{event.value}}`，可配合 `debounceMs`），`secret: true` 增加明文/密文切换按钮（`multiline` 行高未单独提供）；`list` 新增 `sortBy` / `sortOrder` / `searchBind` / `searchFields`（仅本地 `items` 列表生效，`list.source` 分页源不应用，过滤排序后决定 `item.index` / `item.count`）；`dataGrid` 新增 `columns[].width`（40–1200 固定列宽）、`onRowTap`（点击数据单元格按当前行 `item.*` 触发，操作列按钮不触发）、`sortBy` / `sortOrder`（排序后再分页/渲染），固定表头与完整列排序交互仍未实现。

- **变更记录 2026-12-31（下一批：新组件 / section 折叠 / grid / fields 错误定位）**：
  - 新增输入组件 `radioGroup`（`bind` 必填 `form.*`、`label`、`options` 静态数组或 `state.*` 绑定 `[{value,label}]`、`required`、`onChange`，选中 `option.value` 通过 `{{event.value}}` 传入）、`datePicker`（`bind` 必填 `form.*`，值 `YYYY-MM-DD`；`label`/`placeholder`/`required`/`onChange`，新日期通过 `{{event.value}}` 传入）、`timePicker`（`bind` 必填 `form.*`，值 24 小时 `HH:mm`；`label`/`placeholder`/`required`/`onChange`）；展示组件新增 `badge`（`label` 必填字符串或绑定 ≤40、`tone` 静态或绑定 `neutral/primary/success/warning/error`，渲染为小胶囊标签）。`button.validate` / `validateForm` 已将 `radioGroup` / `datePicker` / `timePicker` 的 `required` 纳入校验。未做：`chips`、`numberField` 步进器样式/空值增强。
  - `section` 新增 `collapsible`（布尔或绑定）、`collapsedBind`（可选 `form.*` 绑定，`true` 表示折叠；缺省用节点本地状态）、`actions`（可选叶子组件节点数组，最多 4 个，显示在标题右侧，如 `button`）；折叠时隐藏 children，点击标题区箭头切换并写回 `collapsedBind`；无自定义展开动画。
  - 新增布局组件 `grid`：`columns`（必填 1–12 整数或绑定）、`gap`（数值/token/绑定）、`children` 为栅格子项；按可用宽度等分列宽并用 Wrap 换行排布，无界宽度回退固定列宽。
  - `PluginActionResult`（`plugin_engine`）新增可选 `fields: {字段路径: 文案}`；动作成功或失败返回 `fields` 时宿主控制器合并写入 `form.errors.<字段路径>`，渲染器在对应输入组件下方展示字段错误；字段路径使用去掉 `form.` 前缀的键（如 `addName` / `user.name`）；`ok=false` 时页面仍显示顶部错误条。
- **变更记录 2026-12-31（容器样式 / row shrink / local 状态 / 格式化器扩展）**：
  - 通用布局属性（任意节点可声明）新增 `border`（静态对象 `{width?, color?, radius?}`，`width` 1–8 默认 1、`color` 为 6/8 位 hex 缺省主题 `outlineVariant`、`radius` 静态枚举 `none/xs/sm/md/lg` 缺省 `md`，不支持绑定）、`shadow`（`none/low/medium/high`，静态或绑定，映射低/中/高三档阴影）、`hoverBackground` / `pressedBackground`（hex 颜色或绑定，鼠标悬停/按压时显示，可点击或声明了颜色的节点生效；注意叠在彩色背景上的可见性）。
  - `row` 新增 `shrink`（布尔或绑定，默认 `false`）；为 `true` 时自然宽度子组件（`button`/`status`/`image`/`spacer`）改为可收缩 `Flexible(loose)`，空间不足时不溢出，默认保持旧布局。
  - 新增绑定根 `local`（如 `local.query` / `local.open`）：仅页面生命周期内存状态、不落盘、跨页面不保留，新开页面或新建控制器时为空；输入组件的可写绑定及 `tabs.bind`、`section.collapsedBind`、`dataGrid.selectBind`、`list.searchBind`、`dialog.bind`、`dynamicForm.bind` 与展示属性绑定均可用 `local.*`；`button.validate` 只校验 `form.*`，`local.*` 不参与。
  - 格式化器白名单新增 `number`（千分位、最多 2 位小数去尾零）、`currency`（`¥` 千分位两位小数）、`date`（epoch 毫秒或 ISO → `YYYY-MM-DD`）、`relativeTime`（刚刚 / N 分钟前 / N 小时前 / N 天前，更早显示日期）、`truncate`（超过 24 字符截断加 `…`）；原有格式化器不变。
  - `kSupportedHostFeatures` 追加 `ui.localState`、`ui.layout.containerStyle`、`ui.layout.rowShrink`、`ui.format.extended`。
- **变更记录 2026-12-31（then 链 / chips+stepper / 行高字距 / image width / 数值动画）**：
  - 动作对象新增可选 `then: [动作对象...]`（非空、最多 8 项，then 内不支持嵌套）；动作本身成功后按顺序执行 `then` 中动作，每个动作各自应用 `params`/`timeoutMs`/`debounceMs`/`retry` 与自身 `then`；任一环节失败即停止后续，与 `onTap` 数组串行语义一致。P1-18 完整（数组串行 + `then` 链）。
  - 新增输入组件 `chips`（`bind` 可写绑定，值为选中值数组；`label`；`options` 静态数组或 `state.*` 绑定 `[{value,label}]`；`onChange` 动作，`event.value` 为新选中值数组），渲染为 Wrap 的 FilterChip 多选组；`numberField` 新增 `stepper`（布尔或绑定），为 `true` 时显示加减按钮按 `step` / `min` / `max` 调整数值。P1-4 全部完成。
  - `text` 新增 `lineHeight`（0.5–4.0 数值或绑定，行高倍数）与 `letterSpacing`（-5–20 数值或绑定）；链接 `href` 仍未提供。
  - `image` 新增 `width` 档位：token `xs`/`sm`/`md`/`lg`/`xl`（20/80/120/180/240）或 0–4096 数值（不支持绑定）；P1-7 完成。
  - `progress` 与 `keyValue` 新增 `animate`（布尔或绑定，默认 `false`）：`progress` 为真且 `value` 为数值时约 250ms 补间；`keyValue` 为真时数值型 `value` 补间并用其 `format` 格式化；值不确定/非数值时保持原行为。P1-13 完成，手势动画 P1-14 仍未做。
  - `kSupportedHostFeatures` 追加 `ui.action.then`、`ui.input.chipsStepper`、`ui.text.lineHeightLetterSpacing`、`ui.image.widthToken`、`ui.animation.progressKeyValue`。
- **变更记录 2026-12-31（P1-3/P1-6 收尾 / 路径缓存 / l10n 决策 / 脚本差异清单）**：
  - `dataGrid` 新增 `stickyHeader`（布尔或绑定，默认 `false`）：布局高度有界时表头固定、数据行区域在剩余高度内滚动；高度无界时退回普通整表；可与 `pageSize` / 排序组合。`columns[]` 新增 `sortable`（静态布尔，默认 `false`）：至少一列可排序时点击表头切换排序（新列 `asc`，同列 `asc`/`desc` 切换），表头显示升降序指示；排序后决定 `item.index` / `item.count` 与分页。P1-3 全部完成（列宽/列排序/行点击/固定表头/行级 busy）。
  - `text` 新增 `href`（http/https 字符串或绑定，≤500 字）：非空时渲染链接样式（主题主色 + 下划线，可点击），点击通过页面控制器调用 `browser.open`（参数 `url`）；插件需在 `manifest.uses` 声明 `browser.open` 并具备 `component.browser` 权限。P1-6 完成（`selectable` / `overflow` / `lineHeight` / `letterSpacing` / `href`）。
  - 页面控制器 `resolvePath` 增加路径分段缓存，减少重复 `split('.')`（P2-1 进展；节点级订阅/局部重建仍待后续）。
  - 多语言决策：插件自带文案，不做 l10n；DSL 不提供 `$t` / 宿主语言包替换，宿主仅负责组件内置文案（校验错误、分页按钮、默认空态等，当前为中文）。P2-2 明确关闭。
  - 渲染测试基线：组件白名单与渲染器类型集合一致性测试（`kPluginUiRendererComponentTypes` vs `kPluginComponents`）+ 校验/渲染测试已作为门禁；后续新增组件必须同时补校验测试与渲染测试，契约写进 §15.1。P2-4 完成。
  - 脚本 UI 与声明式 UI 的能力差异清单补齐至 [plugin-script-ui.md](./plugin-script-ui.md)「与声明式 UI 的能力差异」小节（P2-5 清单完成，脚本运行时能力补齐另记后续）。
  - `kSupportedHostFeatures` 追加 `ui.dataGrid.stickyHeaderSort`、`ui.text.href`。
- **变更记录 2026-12-31（收尾：heroTag/调试结构树）**：通用布局属性新增 `heroTag`（字符串或绑定 ≤64，渲染为 `Hero` 共享元素，跨 Navigator 路由生效）；`tabs` 切换内容改为约 180ms fade + slide 过渡；`plugin_core` 新增 `describePluginUiTree`，控制器新增 `debugSnapshot()`；`kSupportedHostFeatures` 追加 `ui.heroTag`、`ui.tabsTransition`；渲染器对 `_node` 解析增加按 map 实例的 Expando 缓存。
