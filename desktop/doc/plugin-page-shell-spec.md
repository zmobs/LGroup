# 插件主界面规范（最小视窗 + 统一外壳）

> 状态：现行（2026-12-27 起）。适用于 `PluginPageHost` / `PluginScriptPageHost` 承载的
> 声明式与脚本 UI 插件主页面；实现在 `core/app_kit/lib/widgets/plugin_ui/plugin_page_shell.dart`
> 与 `plugin_page_size.dart`。数据看点卡片另有 [`dashboard-card-size-contract.md`](./dashboard-card-size-contract.md)。

## 1. 最小视窗契约

| 项 | 值 | 说明 |
| --- | --- | --- |
| 最小视窗 | **360 × 480** | 逻辑像素；高度随系统字号缩放 1.0–1.5 倍 |
| 实测窗口小于 360 宽 | 宿主提供**横向滚动**兜底 | 内容仍按 360 排版，不再压窄 |
| 实测窗口小于最小高度 | 宿主提供纵向滚动 | 头部固定，正文滚动 |

- 宿主保证插件页至少按 360 × 480 排版，并通过 `env` 下发：

| 字段 | 取值 | 用途 |
| --- | --- | --- |
| `env.viewportClass` | `xs` / `sm` / `md` / `lg` | **推荐主依据**：视窗空间档位（按宽高共同判定） |
| `env.pane` | `main` / `side` / `single` | 分栏角色；仅用于确实需要主/副屏不同形态的场景 |
| `env.width` / `env.height` | 有效视窗（不低于最小保证），逻辑像素 | 细粒度阈值 |
| `env.minWidth` | 360 | 宿主保证的最小宽度 |
| `env.minHeight` | 480 × 当前字号缩放 | 宿主保证的最小高度 |
| `env.textScale` | 1.0–1.5 | 系统字号缩放比 |
| `env.layoutClass` / `env.compact` | `compact` / `medium` / `expanded`；`compact == true` | **仅兼容旧插件保留输出**，新代码不要再用 |
| `env.brightness` / `env.surface*` | 主题语义色 | 配色 |

副屏（`env.pane == "side"`）是固定 360–460px 的窄栏，始终为 `viewportClass == xs`；主屏按常规档位响应。内置模块若声明 `NavSection.placement == PanePlacement.right`（默认落右屏），必须在 `NavSection.supportsCompactPane` 声明支持 compact 并具备对应的窄栏形态；compact 下核心操作与表单必须可用，不能靠隐藏核心入口来规避溢出。

### `viewportClass` 判定

同时看宽高，取更低的一档：

- 宽度：`< 480 → xs`、`< 760 → sm`、`< 1100 → md`，其余 `lg`
- 高度：`< 520 → xs`、`< 760 → sm`、`< 1000 → md`，其余 `lg`

最小保证视窗 360 × 480 对应 `xs`。

## 2. 统一页头与交互

宿主头部动作**固定由宿主提供**，不允许插件在头部自定义按钮；插件需要操作时把按钮放进正文。

| 位置 | 元素 | 规则 |
| --- | --- | --- |
| 左侧 | 返回箭头（插件主页面） | 浮动提示「返回」，点击退出插件页回插件列表；脚本页有页面栈时先回上一页，栈空再退出 |
| 左侧 | 关闭 `×`（对话框/弹层宿主） | 浮动提示「关闭」；`PluginPageHost(useBackArrow: false)` |
| 中部 | 标题 | 单行省略，可带可选副标题；`Esc` 等价于返回/关闭 |
| 右侧 | 重新加载 | 浮动提示「重新加载」，busy 时禁用；静态页重跑 `onLoad`，脚本页重建脚本上下文并重载 |
| 状态区 | busy 进度条 / 错误条 + 重试 | 固定在标题下方，不挤占正文；错误条含「重试」 |
| 正文 | 单一纵向滚动容器 | 统一 `AppSpacing.pagePadding`，保持滚动位置（按插件 id 记忆） |

交互约束：

- 返回/关闭：未保存表单的确认由插件在动作里处理；宿主不静默丢弃已提交表单。
- 按钮语义沿用 `doc/ui-conventions.md`：主操作 primary、次操作 outlined/text、危险操作 error + 二次确认；提示统一走宿主 `showAppConfirm` / `showGlobalAppMessage`。
- 最小视窗内核心操作与表单必须可用、无横向滚动；窄视窗下用 `env.viewportClass == xs` 收成单列。
- 插件页固定在副屏时不再叠右栏标题栏，右栏操作（移到左屏 / 取消固定 / 退出双屏）由宿主注入到 `PluginPageShell` 页头菜单；插件不要自绘这类宿主操作。
- 长列表只允许一个纵向滚动容器；正文不要嵌套无限高度滚动区。
- 头部不要去渲染插件自己的标题栏/关闭按钮，否则会出现双页头。

## 3. 最小视窗适配模板

```json
{
  "type": "column",
  "gap": "md",
  "children": [
    {
      "type": "text",
      "text": "宽屏说明",
      "visibleIf": { "path": "env.viewportClass", "equals": "md" }
    },
    {
      "type": "row",
      "gap": "sm",
      "children": [
        { "type": "textField", "bind": "form.a", "label": "字段 A", "flex": 1 },
        { "type": "textField", "bind": "form.b", "label": "字段 B", "flex": 1 }
      ],
      "visibleIf": {
        "any": [
          { "path": "env.viewportClass", "equals": "sm" },
          { "path": "env.viewportClass", "equals": "md" },
          { "path": "env.viewportClass", "equals": "lg" }
        ]
      }
    },
    { "type": "textField", "bind": "form.a", "label": "字段 A", "visibleIf": { "path": "env.viewportClass", "equals": "xs" } },
    { "type": "textField", "bind": "form.b", "label": "字段 B", "visibleIf": { "path": "env.viewportClass", "equals": "xs" } }
  ]
}
```

## 4. 原生插件页

原生插件 `AppPlugin.buildPage` 返回的页面目前由插件自行构建；新增原生插件应复用
`PluginPageShell` 保持与声明式/脚本页一致的头部与交互，`onBack` 回调直接传入宿主的返回动作。

## 5. 自检清单

1. 360 × 480（`viewportClass == xs`）下核心操作/表单可用，无横向滚动与内容遮挡。
2. 头部不包含插件自绘的返回/关闭/重载按钮；正文按钮语义正确。
3. 需要返回历史的脚本页：返回箭头能逐级退栈，栈空后才触发退出。
4. 未保存表单、危险操作有确认或明确文案。
5. 窗口尺寸变化后页面按最新 `env.viewportClass` / `env.width` / `env.height` 重渲染。
6. 新代码只用 `env.viewportClass` / `env.sizeClass` 适配，不再用 `env.layoutClass` 做布局分支。
7. 提交前跑 `pluginctl validate .` 与相关测试。

## 6. 相关代码与测试

- 契约与解析：`core/app_kit/lib/widgets/plugin_ui/plugin_page_size.dart`
- 统一外壳：`core/app_kit/lib/widgets/plugin_ui/plugin_page_shell.dart`
- 宿主：`core/app_kit/lib/widgets/plugin_ui/plugin_page_host.dart`、`plugin_script_page_host.dart`
- 测试：`core/app_kit/test/plugin_page_responsive_test.dart`、`desktop/test/plugin_script_page_test.dart`、`desktop/test/plugin_pages_golden_test.dart`
