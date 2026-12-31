# 插件脚本 UI（Weex-lite）

> 状态：2026-12-19 试点实现。仅服务官方 `com.dobuilder.*` 插件。
> 目标：让 QuickJS 在运行时返回组件树，突破 `ui.json` 静态树；仍然只允许白名单组件与宿主动作。

## 1. 与声明式 UI 的关系

| 形态 | `kind` / `render` | UI 来源 | 适用 |
| --- | --- | --- | --- |
| 声明式 | `ui` / `declarative` | 包内 `ui.json` | 配置页、详情页、简单列表 |
| 脚本 | `ui` / `script` | `main.js` 的 `pluginUi.render(ctx)` | 需要计算布局/条件的复杂页 |
| 能力 | `capability` | 无界面，只提供动作 | 供宿主或远程 `plugin.invoke` 调用 |

> `builtin`（宿主 Dart 页面）与 `web` 两种形态已移除：前者随内置页面通道一起删除，
> 后者从未开放。

脚本 UI 仍然：

- 只能使用 `plugin_core` 的组件白名单与 token 样式
- 只能调用 `manifest.uses` 里声明的宿主动作
- 输入状态 `form` 由宿主持有，打字不跨桥
- 不提供 DOM、HTML、CSS、npm、自定义组件

## 2. manifest

```json
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "com.example.script_ui",
  "name": "脚本页面示例",
  "version": "1.0.0",
  "kind": "ui",
  "render": "script",
  "uiKind": "script",
  "minAppVersion": "1.1.1",
  "runtime": { "entry": "main.js" },
  "uses": ["system_info.load", "ui.close"]
}
```

- 不需要 `ui.json`
- `runtime.entry` 必填
- `actions` 仍表示 `main.js` 实现的动作；只有 `render` 的页面可以省略
- 旧宿主不认识 `render=script`（它只读 `uiKind`），必须用 `minAppVersion` 门槛，
  并在过渡期同时保留 `uiKind` 别名

## 3. `main.js` 契约

```js
globalThis.pluginUi = {
  title: '示例页面',

  onLoad(ctx) {
    // 可选；异步允许。返回值和动作返回值同构。
    return { form: { keyword: '' } };
  },

  render(ctx) {
    // 同步返回组件树；ctx = { state, form, env, meta }
    return ui.column({ gap: 'lg' }, [
      ui.text({ text: `共 ${ctx.state.count || 0} 条` }),
      ui.button({
        label: '刷新',
        onTap: ui.action('system_info.load', {}),
      }),
    ]);
  },
};
```

- `render` 必须是同步函数；宿主会在页面打开、`onLoad` 后、动作完成后调用
- `ctx.env` 由宿主注入：除 `role` / `platform` / 主题色外，还带响应式字段 `env.viewportClass`（`xs` / `sm` / `md` / `lg`）、`env.pane`（`main` / `side` / `single`）、`env.width`、`env.height`、`env.textScale`、`env.minWidth`、`env.minHeight`；`env.layoutClass`（`compact` / `medium` / `expanded`）与 `env.compact` 仅为兼容旧脚本保留，新脚本不要再用。分栏尺寸变化后宿主会重新调用 `render`，脚本应直接按 `ctx.env` 返回对应树，不要缓存宽度。规则见 `doc/ui-conventions.md` §1.4、`doc/plugin-page-shell-spec.md` 与 `doc/plugin-ui-spec.md` §4.8
- 动作返回 `{ ok, state, form, toast, close, rerender }`；`rerender:false` 可跳过重渲染
- 事件仍是 `onTap: { action, params }`，不能传 JS 函数
- 需要点击时读取最新表单值时，用模板字符串：
  ```js
  ui.button({
    label: '保存',
    onTap: ui.action('sqlite.row.update', {
      values: '{{form.row}}',
    }),
  })
  ```
  宿主在派发动作前解析整串 `{{path}}`

## 4. 节点格式

节点是**扁平对象**，不是 `{ type, props }` 嵌套：

```js
{
  type: 'column',
  id: 'root',              // 可选；节点 id（同一父节点下建议唯一）
  key: 'row-42',           // 可选；渲染身份，增删/重排兄弟节点必须给
  gap: 'lg',               // 组件属性直接平铺
  children: [ ... ],
  visibleIf: { path: 'state.open', equals: true },
}
```

`ui.*` builders 只是语法糖：

```js
ui.column({ gap: 'lg' }, [
  ui.text({ text: 'hello' }),
  ui.button({ label: '关闭', onTap: ui.action('ui.close') }),
]);
```

可用组件：`column` / `row` / `section` / `divider` / `spacer` / `text` /
`status` / `progress` / `slider` / `keyValue` / `image` / `list` / `dataGrid` /
`keyGrid` / `dynamicForm` / `textField` / `codeEditor` / `numberField` / `select` /
`switch` / `checkbox` / `segmented` / `dialog` / `repeater` / `button`。

字段类型见 `plugin-template/schema/ui.schema.json` 的 `$defs.node`，
TypeScript 类型见 `plugin-template/plugin.d.ts`。

### 4.1 渲染身份与重建

- 节点身份优先级：`key` > `testKey` > `id`。`key` 必须在**同一父节点下唯一**，
  重复会被协议层拒绝并显示错误条。
- 列表数据用 `list` 的 `keyField`（默认 `id`）从数据取稳定身份；数据缺这个字段
  时退回下标，重复身份只让第一个生效，不会把宿主断言打崩。
- `repeater` 的行身份由宿主生成，删除中间行不会让后面的输入框继承前一行的选区
  与组合输入状态。
- 每次 `render` 后宿主对整棵树做一次 keyed diff：结果与当前页一致时**不替换文档**，
  跳过整页重建（例如只改 `state` 不改界面的动作）。

### 4.2 布局子集

所有组件都可选填下列布局属性（数值样式，不接受 CSS 字符串）：

| 属性 | 取值 | 效果 |
| --- | --- | --- |
| `flex` | 1–24 | 在 `row` / `column` 里占弹性权重（其余兄弟按内容宽度） |
| `width` | 0–4096（dp） | 固定宽度 |
| `height` | 0–4096（dp） | 固定高度 |
| `padding` | `xs/sm/md/lg/xl` 或 0–96 | 节点内边距，叠加在组件自带内边距之上 |

- `flex` 只在 `row` / `column` 直接子节点上生效，其它容器忽略。
- 仍然没有绝对定位、百分比、负边距与嵌套滚动容器；复杂布局用
  `column` / `row` / `section` / `spacer` 组合。

### 4.3 数据源列表（list.source）

`list` 支持「内联数据」与「分页取数」二选一：

- 内联：`items: { bind: 'state.xxx' }`（原有用法）。
- 分页：`source: { action: 'xxx.page', params: {...} }`，动作必须写进
  `manifest.uses`。

分页契约：

- 宿主给动作追加 `offset`（已加载条数）与 `limit`（= `pageSize`，1–200，
  默认 50）两个参数。
- 动作把本页数组放进 `state.<itemsKey>`（默认 `items`）返回；数据项结构不变，
  模板里仍用 `item.xxx` 绑定。
- 返回条数 `< pageSize` 视为没有更多；否则底部出现「加载更多」，点击继续取数。
- 加载失败显示错误文案并可重试；加载中显示进度条。
- 只渲染已加载的窗口，因此再长的数据也不会撞单页 2000 节点上限。
- 可选 `itemsKey`（默认 `items`）、`keyField`（默认 `id`）、`emptyText`。

适合表级浏览、搜索结果、日志等大数据量页面；每页几十行的场景用内联 `items`
更简单。

## 5. 限额与安全

默认限额（`packages/plugin_ui_runtime`）：

| 项 | 上限 |
| --- | --- |
| 节点数 | 2000 |
| 深度 | 32 |
| 单节点 children | 200 |
| 单文本 | 4000 字符 |
| 单节点 props | 64 |
| 单字符串 | 8 KiB |
| 整树 | 512 KiB |

- 未知组件、未声明动作、非 JSON 值、循环引用、超限 → 错误页/错误条
- `render` 超时沿用 QuickJS 动作超时；后续单独加渲染超时
- 组件属性、权限、官方专属限制沿用现有宿主校验
- 脚本里的 `plugin.network.*` / `plugin.notify` 由宿主统一注入出口：工具页、数据大盘
  卡片 tick、千里眼观测点三处行为一致，不再只有工具页能用（限额见 `plugin-sdk.md` §5.1）

实测（`packages/plugin_ui_runtime/test/tree_parse_benchmark_test.dart`，开发机）：
1990 节点整树解析中位约 4.4 ms，同树 diff 约 4.8 ms。当前「整树替换 + diff 跳过」
足够，暂不需要增量补丁；节点规模或重渲染频率上去再考虑。

## 6. 页面栈

```js
ui.button({
  label: '详情',
  onTap: ui.action('ui.navigate', { page: 'detail', params: { id: 7 } }),
});
ui.button({ label: '返回', onTap: ui.action('ui.back') });
```

- 两个导航动作已登记在 Host API 目录（`ui` 分组），写进 manifest `uses` 即可用。
- `ui.navigate` 先快照当前页的组件树、`state` 与 `form`，再以新
  `ctx.meta.page` / `ctx.meta.params` 重跑 `onLoad` + `render`。
- `ui.back` 恢复快照并重绘，**不重跑 `onLoad`**；需要刷新时在 `render` 里按
  `ctx.meta.page` 自行判断。
- 页面栈不为空时，`onLoad` 返回 `close: true` 视为返回上一页；栈空才关闭插件页。
- 暂不提供 `onShow` / `onHide`；从子页返回后如需刷新，在 `render` 里按
  `ctx.meta.page` 与 `state` 自行判断。
- 暂无页面间的路由参数校验与深链，页名由插件自己约定（`home` / `detail` …）。

## 7. 开发与发布

- 开发期仍用「插件管理 → 安装本地插件…」；同版本重装限制暂未放开
- 脚本错误看页面错误条与 `dobuilder.log`；QuickJS 报错已带出源码位置，
  形如 `main.js:12:5`，错误条与日志里能直接看到行号
- 每次渲染宿主会记 DEBUG 日志（节点数与耗时，tag `PluginScriptUi`）
- `plugin.reload` 对脚本 UI 会先重建 QuickJS 上下文（丢弃 main.js 全局状态）
  再重跑 onLoad + render；源码内容仍是安装时的 main.js，改了文件要重装
- `pluginctl validate / pack / ship` 对 `render=script` 会真实执行 `onLoad` + `render`，
  再用客户端同一套协议校验组件树；校验通过才输出“manifest / ui / render 校验通过”
- 执行器是本机 Node（`NODE_EXE` 可覆盖，默认 `node`）：发布机必须安装 Node；
  确需应急跳过时设置 `DOBUILDER_SKIP_SCRIPT_UI_RENDER=1`，官方发布脚本对应
  `-SkipUiRenderCheck`
- CI 另跑 `flutter test test/plugin_script_ui_render_test.dart`，与发布门禁同源
- 视觉回归另由 `plugin_pages_golden_test.dart` 承担（Windows、固定尺寸与主题、
  Ahem 字体；只覆盖布局/颜色，不覆盖字形）
- 回退：manifest 改回 `render: "declarative"`（同步 `uiKind`）并保留 `ui.json`

## 8. 与声明式 UI 的能力差异

> 状态：2026-12-31 如实清单（只记录当前事实，不代表所有能力已对齐）。

### 8.1 组件覆盖

- 脚本侧 `ui.*` builder（QuickJS prelude 与校验 harness）只注入 §4 列出的组件集合：`column` / `row` / `section` / `divider` / `spacer` / `text` / `status` / `progress` / `slider` / `keyValue` / `image` / `list` / `dataGrid` / `keyGrid` / `dynamicForm` / `textField` / `codeEditor` / `numberField` / `select` / `switch` / `checkbox` / `segmented` / `dialog` / `repeater` / `button`。
- 声明式当前额外提供、脚本侧 builder 尚未注入的组件：`tabs` / `tab`、`grid`、`radioGroup`、`chips`、`badge`、`datePicker`、`timePicker`（即 `kPluginComponents` 新增项；`dataGrid` / `keyGrid` / `dynamicForm` / `codeEditor` 两侧已有）。
- 两侧共用同一份组件白名单校验与同一个 `PluginUiRenderer` / `PluginUiController`；脚本侧新增组件支持需同步补 JS builder。

### 8.2 事件订阅与作用域

- 声明式在 `ui.json` 顶层声明 `subscriptions`；脚本在 `main.js` 里返回静态 `pluginUi.subscriptions`，由脚本页面宿主在首次加载时建立订阅。
- 两侧事件信封与处理动作语义一致（`state.events.<id>`、`state.lastEvent`、`state.eventCount`、`onEvent` 动作）；脚本页面栈 `ui.navigate` / `ui.back` 切页时不会重新声明/建立订阅。

### 8.3 页面级定时刷新

- 声明式支持 `ui.json` 顶层 `refresh: {intervalSeconds, action}`（页面可见时静默执行）。
- 脚本侧没有等价声明：不读 `ui.json`，QuickJS 也没有定时器；当前无页面级定时刷新能力。

### 8.4 节点 `local` 状态

- 两侧渲染共用 `PluginUiController.local` 与同一渲染器，节点绑定 `local.*` 在脚本返回的树中同样可用（页面生命周期内存态、不落盘、不参与 `button.validate`）。
- 脚本 `render(ctx)` 的 `ctx` 只含 `state` / `form` / `env` / `meta` / `pluginId`，不直接暴露 `local` 映射；`local.*` 由共享控制器按绑定解析。

### 8.5 表单校验、动作与局部刷新

- 表单校验：共用 `PluginUiController.validateForm` 与渲染器，`button.validate` / `required` 等规则两侧一致。
- 多动作 / `then`：节点上的动作对象由共享控制器解析，数组串行、`then` 链、`timeoutMs` / `debounceMs` / `retry` 两侧一致；脚本 `pluginUi.onLoad` 是 JS 函数而非动作对象。
- 局部刷新：两侧都还没有节点级订阅/局部重建；声明式整页重建，脚本动作完成后整树 `render` 并做 keyed diff，结果一致时跳过替换文档（`rerender:false` 也可跳过）。
- 页面栈：脚本侧有 `ui.navigate` / `ui.back` 页面栈（`ctx.meta.page` / `ctx.meta.params`）；声明式只有 `tabs` 页签切换，没有页面栈/路由。
