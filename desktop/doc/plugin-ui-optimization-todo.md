# DSL 引擎（plugin-ui）待优化清单

> 状态：审查完成（2026-12-23）；**批次 1 已落地**（P0-1/2/3/7/9/10/12）；**批次 2 全部完成**（2026-12-31：P0-8/P1-1/P1-17/P1-18 + P0-4/P0-5/P0-6/P1-19）；**批次 3 前半已落地**（2026-12-31：P1-15/P1-22 + P1-6/P1-7 主要能力 + P1-20 的 timeoutMs/debounceMs）；**批次 3 后半已落地**（2026-12-31：P1-20 retry/P1-23 版本协商/P1-5 textField/P1-2 列表排序搜索过滤/P1-3 列宽与行点击及排序部分）；**下一批已落地**（2026-12-31：P1-11 section 折叠/P1-12 grid/P1-21 fields 错误定位 + P1-4 部分组件 radioGroup/datePicker/timePicker/badge）；**再下一批已落地**（2026-12-31：P1-9 容器样式/P1-10 row shrink/P1-16 local 状态/P0-13 格式化器扩展）；**本轮已落地**（2026-12-31：P1-18 `then` 链/P1-4 `chips` + `numberField.stepper`/P1-6 `lineHeight`/`letterSpacing`/P1-7 `image.width` 档位/P1-13 `progress`/`keyValue` 数值动画）；**收尾批已落地**（2026-12-31：P1-3 固定表头与列排序/P1-6 `href`/P2-2 l10n 决策/P2-4 渲染测试基线/P2-5 脚本差异清单 + P2-1 路径缓存进展）；剩余：P0-11 共享元素、P1-14 手势动画评估、P2-1 完整性能优化（节点级订阅/局部重建）、P2-3 调试工具
> 基线：`main@10f2c3e`（审查时点）
> 范围：`core/plugin_core`（组件白名单 / ui.json 校验 / Host API 目录）+ `core/app_kit/lib/widgets/plugin_ui`（渲染器 / 控制器 / 页面宿主）+ `desktop/doc/plugin-ui-spec.md`
> 说明：本清单只记录「表达力 / 运行时」缺口，不评价具体插件。每条给出证据 `file:line` 与建议方案；`[ ]` 用于逐条销账，`[x]` 表示已处理。
> 优先级：**P0** = 阻塞当前插件表达或明显影响体验；**P1** = 体验完善；**P2** = 长期 / 工程化。
> 分层原则仍然适用（见 `plugin-ui-spec.md` §15.1）：**只增不改、通用原语才进白名单、系统能力留宿主、不做成通用 Flutter 框架**。

## 0. 结论摘要

引擎的「宿主能力」层已经比较完整：会话句柄、跨动作 job、事件订阅、流式进度/取消、文件选择、动作并发去重、`dialog/checkbox/segmented/dataGrid/keyGrid/codeEditor/dynamicForm` 都已落地。缺口集中在**展示层表达力**、**局部刷新与动效**、**可访问性**三块。

| 层 | 判定 | 主要缺口 |
| --- | --- | --- |
| 交互原语 | ⚠️ 部分 | 只有按钮能点；属性绑定不统一；无表单校验；无多页面栈 |
| 布局与样式 | ⚠️ 部分 | 间距/尺寸表达有限；无边框/阴影/卡片；固定宽高组件不能自适应 |
| 动效 | ❌ 很弱 | 只有单节点 fade/slide（参数写死）；无列表增删/重排、无共享元素 |
| 数据与逻辑 | ⚠️ 部分 | 无表达式；条件只能单条件；格式化器固定 8 种；页面无定时刷新 |
| 动作与运行时 | ✅ 基本够用 | 缺一个节点多动作组合、行级 busy、声明式超时/去抖 |
| 无障碍 / 工程 | ❌ 缺 | 无语义与焦点；未知属性静默降级；整页重建；调试工具缺失 |

## 1. 交互与组件表达力

### P0

- [x] **P0-1 通用点击事件**
  - 现状：只有 `button` / `keyGrid` / `dataGrid.rowActions` 能触发动作，`row` / `column` / `text` / `image` 都没有 `onTap` / `onLongPress`。
  - 证据：`core/plugin_core/lib/src/ui_schema.dart:182-195`（仅 button 有 `onTap`）；`core/app_kit/lib/widgets/plugin_ui/plugin_ui_renderer.dart:1180` 起只在 `_buildButton` 绑动作。
  - 方案：给所有节点加通用 `onTap` / `onLongPress`（复用 `disabledIf`），渲染层用 `InkWell` 包裹并保留现有 `key` 语义；列表行点击、图片点击、卡片跳转都靠它。
- [x] **P0-2 属性绑定覆盖补齐**
  - 现状：`text.text/tone/color/fontSize/fontFamily`、`status.*`、`background`、`icon` 支持绑定；`button.label/tooltip/variant/size`、`text.size/weight/align/maxLines`、`progress.label`、`list.emptyText`、`image.height/fit`、`dialog.title/description/closeLabel`、`gap/padding/transition` 都是静态读取。
  - 证据：`plugin_ui_renderer.dart:325-351`（绑定）vs `:1180-1193`（`_string` 直读）。
  - 方案：约定「展示类字符串属性一律走 `resolveNodeValue`」，逐组件补；校验器允许这些属性写 `{bind}`；在 spec 里标出可绑定属性集合。
- [x] **P0-3 `select.options` 支持绑定**
  - 现状：`options` 必须是静态数组，不能来自 `state.*`。
  - 证据：`core/plugin_core/lib/src/ui_document.dart:1145`（`_checkOptions` 只认数组）；`plugin_ui_renderer.dart:694`。
  - 方案：允许 `options: {bind: "state.options"}`（元素仍是 `{value,label}`），校验器放行 Map 绑定；顺带支持 `disabled` 选项。
- [x] **P0-4 表单校验与字段错误**
  - 现状：`textField.required` 只在校验器里当元数据，渲染器从不读取；没有字段级错误、没有「提交时校验」。
  - 证据：`ui_schema.dart:79-91`（`required` 声明）；渲染器全局 grep 无 `_props['required']`。
  - 方案（已落地 2026-12-31）：`textField` / `codeEditor` 支持 `required` / `minLength` / `maxLength` / `pattern`（正则字符串），`numberField` 支持 `required` / `min` / `max` 校验，`select` 支持 `required`，`checkbox` 支持 `required`（必须勾选）。`button.validate`（布尔或绑定）点击且为真时先调用宿主校验当前页面可见表单字段（`dialog` 仅在打开时校验其内容；`tabs` 有 `form.*` bind 时只校验当前 tab，否则校验全部 tab）；校验失败不弹 `confirm`、不执行 `onTap`；错误写入 `form.errors.<字段路径去掉 form. 前缀>`，无错误时清空；渲染器在 `textField` / `codeEditor` / `numberField` / `select` 下方展示错误文案。限制：错误文案为宿主内置中文（必填/长度/格式/数值范围），不支持自定义文案或插件侧多语言。契约见 `plugin-ui-spec.md` §4.3 / §4.3.1。
- [x] **P0-5 多页面 / 页面栈**
  - 现状：声明式 UI 只有 `dialog` + `visibleIf` 切换，没有 tabs / stepper / 路由 / 返回栈。
  - 证据：`ui_schema.dart` 组件白名单无导航类组件；`plugin_page_host.dart:224-250` 只有一个滚动页面。
  - 方案（已落地 2026-12-31）：新增 `tabs` / `tab` 组件（未做 `pages`/`page` 页面栈或 stepper）。`tabs` 容器：`bind`（可选，`form.*` 选中下标如 `form.activeTab`；缺省时选中态仅本地维护）、`gap`（数值/token/绑定）、children 至少 1 个 `tab`；`tab` 仅允许作为 `tabs` 的直接子节点，`label` 必填（字符串或绑定，≤40 字），可选 `icon`（动作图标 token/绑定）与 `badge`（字符串/绑定，≤20 字），children 为页内容节点。渲染为顶部可选标签栏 + 只显示当前 tab 内容；不引入任意路由，也不提供页面切换动画或返回栈。契约见 `plugin-ui-spec.md` §4.1。
- [x] **P0-6 列表虚拟化 / 本地分页**
  - 现状：`list` 用 `Column` 一次性构建全部行；`dataGrid` 用 `Table` 全量构建。
  - 证据：`plugin_ui_renderer.dart:595-615`、`:899-959`。
  - 方案（已落地 2026-12-31）：`list`（items 路径）行数 > 50 且所在布局有有限高度约束（如通过通用 `height`/`maxHeight` 限定）时切换为 `ListView.builder` 懒构建；高度无界或 ≤ 50 行仍走原有动画列表；行内仍可用 `item.index` / `item.count`（限制：虚拟化需有界高度，无界高度下不启用）。`dataGrid` 新增 `pageSize`（1–200）：提供且行数超过 `pageSize` 时做本地分页，表格下方显示「上一页 / 第 X / Y 页 / 下一页」，`selectBind` 行下标仍按原始行，未提供或行数 ≤ `pageSize` 保持原样（限制：是本地分页而非懒加载）。契约见 `plugin-ui-spec.md` §4.2。
- [x] **P0-7 条件表达式（and / or / 比较）**
  - 现状：`visibleIf` / `disabledIf` 只支持单条件 `equals/notEquals/inList/exists/empty`。
  - 证据：`core/plugin_core/lib/src/ui_document.dart:26-53`（枚举）；`plugin_ui_controller.dart:752-765`。
  - 方案：条件对象支持 `all` / `any` / `not` 组合，并加 `gt/lt/gte/lte`；宿主侧递归求值。注意保持 v1 单条件兼容。
- [x] **P0-14 `dataGrid.rowActions` 支持通用节点控件 / switch 事件值与异步态**
  - 现状：`rowActions` 只能写旧式按钮 `{label,variant,onTap,confirm,disabledIf}`；行内启停只能用「启用 / 停用」两个按钮，无法直接用 `switch`，且 `onChange` 拿不到事件新值、没有在途禁用与失败回滚。
  - 证据：`core/plugin_core/lib/src/ui_document.dart:1326`（`_checkDataGridActions` 已改为同时接受旧式按钮与带 `type` 的叶子节点）；`core/app_kit/lib/widgets/plugin_ui/plugin_ui_renderer.dart:893`（typed rowActions 按 `item.*` 渲染）；启动项插件 `lg-plugin/com.dobuilder.startup/ui.json` 行操作为 `switch` + `{{event.value}}`。
  - 方案（已落地 2026-12-31）：`rowActions` 条目保留旧式按钮并新增带 `type` 的通用叶子组件节点（`switch` / `checkbox` / `button` 等，与通用组件同校验同渲染、按 `item.*` 解析）；`switch` / `checkbox` / `select` 的 `onChange` 支持事件上下文 `{{event.value}}` / `{{event.checked}}`，渲染层等待动作完成、在途禁用、乐观态与状态驱动回落；`switch` 无 `label` / `description` 时渲染紧凑开关。契约见 `plugin-ui-spec.md` §4.2 / §4.3 / §4.4。

### P1

- [x] **P1-1 `dialog` 增强**：宽度可配（或 `sm/md/lg`）、`title/description` 可绑定、底部 `actions` 支持多个动作按钮、提交中禁用态。
  - 已落地（2026-12-31）：`dialog` 新增 `size`（`sm`/`md`/`lg` 对应内容区宽 360/520/720，默认 `md`，可绑定）与 `actions`（可选数组，带 `type` 的通用叶子组件节点，通常为 `button`，不允许容器/嵌套 dialog）；`actions` 非空渲染在底部操作区，为空保持标题栏关闭按钮布局；`title/description/closeLabel` 绑定延续。提交中禁用态未做统一声明，现仅依赖按钮自身忙碌态（`busyLabel`/动作在途禁用）。契约见 `plugin-ui-spec.md` §4.1。
- [x] **P1-2 列表排序 / 过滤 / 搜索**：`list` 增加 `sortBy` / `filter` / `searchBind`（宿主侧执行，插件只声明）；本地分页与 `source` 分页共用交互。
  - 已落地（2026-12-31 批次 3 后半）：`list` 新增 `sortBy`（字段名，支持点路径）、`sortOrder`（`asc`/`desc`，默认 `asc`）、`searchBind`（`form.*` 查询文本，大小写不敏感子串过滤）、`searchFields`（限定搜索字段数组，最多 16 项、每项 ≤64 字符，缺省搜索该项所有标量值）。限制：仅本地 `items` 列表生效，`list.source` 分页数据源不应用；过滤排序后的列表决定 `item.index` / `item.count`；未新增任意 `filter` 表达式（搜索关键字过滤由 `searchBind` / `searchFields` 承担）。契约见 `plugin-ui-spec.md` §4.2。
- [x] **P1-3 `dataGrid` 增强**：列宽（固定/弹性/内容）、列排序、行点击、固定表头、行级 busy。
  - 已落地（2026-12-31）：`columns[].width` 40–1200 固定列宽、`onRowTap` 数据单元格行点击（操作列按钮不触发）、`sortBy`/`sortOrder` 对 rows 排序后再分页/渲染、行内通用节点控件与节点级在途禁用/失败回滚（P0-14）、旧式 `rowActions` 行级 spinner（P1-19）。
  - 收尾（2026-12-31）：新增 `stickyHeader`（布尔或绑定，默认 `false`）——布局高度有界时（如外层 `height`/`maxHeight` 限定）表头固定、数据行区域在剩余高度内滚动；高度无界时退回普通整表；可与 `pageSize`/排序组合。`columns[]` 新增 `sortable`（静态布尔，默认 `false`）——至少一列可排序时点击表头切换排序（新列 `asc`，同列 `asc`/`desc` 切换），表头显示升降序指示；排序后决定 `item.index`/`item.count` 与分页。至此列宽、列排序、行点击、固定表头、行级 busy 全部完成。契约见 `plugin-ui-spec.md` §4.2。
- [x] **P1-4 补常见输入组件**：`slider`、`radio`、`datePicker` / `timePicker`、`chips`、`badge`；`numberField` 支持步进器样式与空值。
  - 已落地（2026-12-31 下一批）：`radioGroup`、`datePicker`、`timePicker`、`badge`；`button.validate` / `validateForm` 已纳入 `radioGroup` / `datePicker` / `timePicker` 的 `required`。
  - 已落地（2026-12-31 本轮）：新增 `chips` 输入组件（`bind` 可写绑定，值为选中值数组；`label`；`options` 静态数组或 `state.*` 绑定 `[{value,label}]`；`onChange` 动作，`event.value` 为新选中值数组），渲染为 Wrap 的 FilterChip 多选组；`numberField` 新增 `stepper`（布尔或绑定，为 `true` 时显示加减按钮按 `step`/`min`/`max` 调整数值）。`slider` 原本已有。至此 P1-4 全部组件完成（`slider` 既有、`radioGroup`/`badge`/`datePicker`/`timePicker`/`chips`/`numberField` 步进器）。契约见 `plugin-ui-spec.md` §4.2 / §4.3 / §4.3.1。
- [x] **P1-5 `textField` 交互补齐**：`onChange`（带去抖）、焦点/`autofocus`、错误态、`multiline` 行高控制、`secret` 的显示切换。
  - 已落地（2026-12-31 批次 3 后半）：`textField` 新增 `autofocus`（布尔或绑定）、`onChange`（动作，输入变化时先写回表单再触发，参数支持 `{{event.value}}`，可配合 `debounceMs`）；`secret:true` 输入框新增明文/密文切换按钮；字段错误提示已在 P0-4 实现。限制：`multiline` 行高控制未单独做。契约见 `plugin-ui-spec.md` §4.3。
- [x] **P1-6 文本能力**：可选复制（`selectable`）、链接（`href` + 宿主打开）、`overflow`（`ellipsis` / `clip` / `fade`）、行高与字距 token。
  - 进展（2026-12-31）：已落地 `selectable`（布尔或绑定，渲染为 `SelectableText`）、`overflow`（`ellipsis` / `clip` / `fade` / `visible` 或绑定；不写时沿用 `maxLines` 非空则 `ellipsis` 的旧行为）、`lineHeight`（0.5–4.0 数值或绑定，行高倍数）、`letterSpacing`（-5–20 数值或绑定）。
  - 收尾（2026-12-31）：`text.href` 落地（http/https 字符串或绑定，≤500 字）；非空时渲染链接样式（主题主色 + 下划线，可点击），点击通过页面控制器调用 `browser.open`（参数 `url`）。依赖：插件需在 `manifest.uses` 声明 `browser.open` 并具备 `component.browser` 权限（按现有 Host API 发布者/权限约束）。至此 P1-6 完成（`selectable`/`overflow`/`lineHeight`/`letterSpacing`/`href`）。契约见 `plugin-ui-spec.md` §4.2。
- [x] **P1-7 `image` 增强**：`placeholder` / `errorText`、圆角 token、`aspectRatio`、`width` 档位（配合 `xs` 图标）。
  - 已落地（2026-12-31 批次 3 前半）：`image` 新增 `placeholder` / `errorText`（字符串或绑定，≤80 字，分别用于加载中/无图与加载失败文案）、`aspectRatio`（0.1–10 数值或绑定）、静态 `radius`（`none` / `xs` / `sm` / `md` / `lg` 圆角 token）。已落地（2026-12-31 本轮）：`width` 档位完成（token `xs`/`sm`/`md`/`lg`/`xl` 对应 20/80/120/180/240，或 0–4096 数值，不支持绑定）；未写 `width` 时沿用通用布局 `width` / `height` 与 `aspectRatio`。
- [x] **P1-8 `progress` 支持 indeterminate**：`value` 缺失时显示不确定进度（已落地：`value` 缺省或绑定为空走 `AppLinearProgress(value: null)`，渲染不确定进度动画）。

## 2. 布局与样式表达

### P0

- [x] **P0-8 间距 / 尺寸表达扩展**
  - 现状：`gap` 只有 `xs~xl` 5 档；`padding` 只能四边同值；无 `margin`、`minWidth/maxWidth`、百分比、`alignSelf`、`aspectRatio`。
  - 证据：`ui_schema.dart:233-241`；`plugin_ui_renderer.dart:46-58`（只有 `width/height/flex`）。
  - 方案（已落地 2026-12-31）：`gap` 支持 token（`xs/sm/md/lg/xl`）或 0–96 数值及绑定；`padding` 支持 token / 0–96 数值 / 绑定 / 四边对象 `{top?,right?,bottom?,left?}`（每边 token 或 0–96 数值）；通用布局属性新增 `minWidth/maxWidth/minHeight/maxHeight`（0–4096 数值或绑定，渲染层映射 `ConstrainedBox`）。未包含 `margin` / 百分比 / `alignSelf` / `aspectRatio`。契约见 `plugin-ui-spec.md` §3.1 / §3.2 / §3.2.1。

### P1

- [x] **P1-9 容器样式**：`border`（宽/色/圆角 token）、`shadow`（低/中/高档位）、`hoverBackground` / `pressedBackground`；封面「卡片」场景不再只能靠 section 底色。
  - 已落地（2026-12-31）：通用布局属性（任意节点可声明）新增 `border`（静态对象 `{width?, color?, radius?}`，`width` 1–8 默认 1、`color` 为 6/8 位 hex 缺省主题 `outlineVariant`、`radius` 静态枚举 `none/xs/sm/md/lg` 缺省 `md`）、`shadow`（`none`/`low`/`medium`/`high`，静态或绑定，映射低/中/高三档阴影）、`hoverBackground` / `pressedBackground`（hex 颜色或绑定，鼠标悬停/按压时显示，可点击或声明了颜色的节点生效）。限制：`border` 为静态对象、不支持绑定；`hoverBackground` / `pressedBackground` 叠在彩色 `background` 上时可见性取决于颜色对比。契约见 `plugin-ui-spec.md` §3.2 / §3.2.1。
- [x] **P1-10 固定宽高组件的弹性行为**：`kPluginNaturalWidthComponents` 中的组件在剩余空间不足时应可收缩（当前会溢出），或在 row 上提供 `shrink` 开关。
  - 已落地（2026-12-31）：`row` 新增 `shrink`（布尔或绑定，默认 `false`）；为 `true` 时自然宽度子组件（`button` / `status` / `image` / `spacer`）改为可收缩的 `Flexible(loose)`，空间不足时不溢出；默认 `false` 保持旧布局。限制：只在 `row` 层面开启，默认关闭以免改变旧插件布局。契约见 `plugin-ui-spec.md` §3.2.1 / §4.1。
- [x] **P1-11 `section` 可折叠**：`collapsible` + `collapsedBind`（写 `form`），带展开态图标；`title` 右侧支持 `actions`。
  - 已落地（2026-12-31 下一批）：`section` 新增 `collapsible`（布尔或绑定）、`collapsedBind`（可选 `form.*` 绑定，`true` 表示折叠；缺省用节点本地状态）、`actions`（可选叶子组件节点数组，最多 4 个，显示在标题右侧，如 `button`）；折叠时隐藏 children，点击标题区箭头切换状态并写回 `collapsedBind`。限制：无自定义展开/收起动画。契约见 `plugin-ui-spec.md` §4.1。
- [x] **P1-12 栅格**：`grid` 组件（列数 / 等分 / 最小宽度），替代手写多层 row/column。
  - 已落地（2026-12-31 下一批）：新增 `grid` 组件，props `columns`（必填 1–12 整数或绑定）、`gap`（数值/token/绑定），children 为栅格子项；按可用宽度等分列宽并用 Wrap 换行排布；可用宽度无界时回退固定列宽。未单独提供最小宽度属性。契约见 `plugin-ui-spec.md` §4.1。

## 3. 动效

### P0

- [x] **P0-9 `transition` 参数化**
  - 现状：只有 `fade/slide`，时长固定 220ms、曲线固定、`slide` 位移固定 8%。
  - 证据：`plugin_ui_renderer.dart:59-81`。
  - 方案：`transition: {type, durationMs, curve, offset}`；保留字符串简写兼容。时长限制在 80–600ms，曲线取白名单（linear/easeIn/easeOut/easeInOut/spring 近似）。
- [x] **P0-10 列表增删 / 重排动画**
  - 现状：`list` 直接重建 `Column`，增删行没有过渡；`AnimatedSwitcher` 只换内容，尺寸变化是跳变。
  - 证据：`plugin_ui_renderer.dart:595-615`。
  - 方案：列表项包 `AnimatedSize` + 增删淡入淡出；行 `key` 已具备（`keyField`），可直接做 `AnimatedList` 或 `ImplicitlyAnimatedList` 子集。
- [x] **P0-11 共享元素 / 跨容器转场**
  - 现状：无 Hero/共享元素、无页面切换转场（页面栈本身也缺，见 P0-5）。
  - 证据：`plugin_ui_renderer.dart` 无 `Hero`；`plugin_page_host.dart` 只有 `AnimatedSwitcher(document.root)`。
  - 方案：依赖 P0-5；先做 `heroTag` 属性 + 宿主级 `PageRouteBuilder` 转场，避免在单页面内做伪转场。
  - 已落地（2026-12-31）：通用节点新增 `heroTag`（字符串或绑定 ≤64，渲染为 `Hero`）；`tabs` 切换内容使用约 180ms fade + slide 的 `AnimatedSwitcher` 过渡。限制：DSL 无页面路由栈，跨页面 hero 过渡依赖宿主 Navigator 路由（当前主要通过弹窗/页内 tab 切换体现）。

### P1

- [x] **P1-13 数值/进度动画**：`progress` 值变化补间、`keyValue` 数字滚动（`animate: true`）。
  - 已落地（2026-12-31 本轮）：`progress` 与 `keyValue` 新增 `animate`（布尔或绑定，默认 `false`）；`progress` 为真且 `value` 为数值时约 250ms 补间；`keyValue` 为真时数值型 `value` 补间并用其 `format` 格式化；值不确定/非数值时保持原行为。P1-14 手势动画仍待评估。契约见 `plugin-ui-spec.md` §4.2。
- [x] **P1-14 手势驱动动画**：评估 `swipeToDismiss` / 拖拽排序是否只做列表层面（不开放任意手势）。
  - 评估结论（2026-12-31）：不开放任意手势/拖拽；如未来有插件需要，仅在 `list` 组件层提供受控的 `swipeToDismiss`（带 confirm）或拖拽排序声明，不暴露底层手势事件。当前无实际插件需求，暂不实现。

## 4. 数据与逻辑

### P0

- [x] **P0-12 绑定表达式 / 字符串模板**
  - 现状：`resolveValue` 只支持整串 `{{path}}`；不能拼接、算术、取长度、条件取值。
  - 证据：`plugin_ui_controller.dart:510-517`；`ui_document.dart:1397`（禁止字符串内插值）。
  - 方案：动作参数支持 `{{...}}` 内嵌拼接（`https://{{host}}/{{path}}`）与少量函数（`len` / `join` / `default` / `upper`）；展示属性仍保持「整串绑定」以免样式注入，但允许 `format` 扩展。
- [x] **P0-13 格式化器扩展**
  - 现状：只有 `text/firstNonEmpty/joinLines/bytes/percent/datetime/countdown/duration`。
  - 证据：`core/plugin_core/lib/src/validation.dart:187-196`。
  - 方案（已落地 2026-12-31）：白名单新增 `number`（千分位，最多 2 位小数去尾零）、`currency`（`¥` 千分位两位小数）、`date`（epoch 毫秒或 ISO → `YYYY-MM-DD`）、`relativeTime`（刚刚 / N 分钟前 / N 小时前 / N 天前，更早显示日期）、`truncate`（超过 24 字符截断加 `…`）；原有格式化器不变。限制：`truncate` 固定 24 字符、不可配置；未做 `date` 自定义格式参数与 `filesize`。契约见 `plugin-ui-spec.md` §5.2。

### P1

- [x] **P1-15 页面级定时刷新**：声明 `refresh: {intervalSeconds, action}`（页面可见时执行，切后台暂停），替代「只能等用户操作」；与事件订阅互补。
  - 已落地（2026-12-31 批次 3 前半）：`ui.json` 顶层新增可选 `refresh: {intervalSeconds, action}`，`intervalSeconds` 取 1–3600 秒整数，`action` 为动作对象（需在 `manifest.uses` 声明）；页面可见时按间隔静默执行（不置全局 busy、不弹 toast/关闭，只合并 `state`），切后台/页面销毁暂停。限制：仅声明式 `PluginPageHost` 生效。
- [x] **P1-16 节点本地状态**：允许 `local` 命名空间（仅页面生命周期内、不落盘），支持展开态、页内 Tab、悬浮提示等不需要宿主持久化的状态。
  - 已落地（2026-12-31）：新增绑定根 `local`（如 `local.query` / `local.open`），仅页面生命周期内存状态、不落盘、跨页面不保留，新开页面/新建控制器时为空；所有输入组件的可写绑定及 `tabs.bind`、`section.collapsedBind`、`dataGrid.selectBind`、`list.searchBind`、`dialog.bind`、`dynamicForm.bind` 与展示属性绑定均可用 `local.*`。限制：`button.validate` 只校验 `form.*` 字段，`local.*` 不参与校验；不提供持久化。契约见 `plugin-ui-spec.md` §5.1。
- [x] **P1-17 列表项索引/总数**：`item.index` / `item.count` 内置字段，避免宿主为「第 N 项」「共 M 项」额外造字段。
  - 已落地（2026-12-31）：`list.item` / `dataGrid` 行内可使用 `item.index`（0-based 当前行下标）与 `item.count`（当前列表/表格总条数；分页列表为已加载条数），绑定与动作参数模板均可用。契约见 `plugin-ui-spec.md` §4.2 / §4.3。

## 5. 动作与运行时

### P1

- [x] **P1-18 一节点多动作**：`onTap` 支持数组（串行执行、失败即停）或 `then` 链；覆盖「打开弹窗 + 重置表单」「保存 + 刷新列表」。
  - 已落地（2026-12-31）：`onTap` / `onLongPress` / `button.onTap` 支持单个动作对象或动作对象数组（最多 8 个）；数组按顺序串行执行，某动作失败/超时/异常即停止后续动作；`confirm` 仍只确认一次；旧单对象完全兼容。已落地（2026-12-31 本轮）：动作对象新增可选 `then: [动作对象...]`（非空、最多 8 项，可递归）；动作本身成功后按顺序执行 `then` 中动作，每个动作各自应用 `params`/`timeoutMs`/`debounceMs`/`retry` 与自身 `then`；任一环节失败即停止后续，与 `onTap` 数组串行语义一致。至此 P1-18 完整（数组串行 + `then` 链）。契约见 `plugin-ui-spec.md` §4.4。
- [x] **P1-19 行级 / 节点级 busy**：当前去重按 `action+params`，按钮会单独变灰，但页面进度条是全局一条；补行内 spinner 与 `ui.set_busy` 声明。（已落地 2026-12-31：旧式 `dataGrid.rowActions` 按钮在动作在途时按钮内显示行内 spinner 并禁用；typed rowActions 控件此前已支持在途禁用/乐观态。页面控制器新增内建动作 `ui.set_busy`：参数 `value`（布尔，缺省 true），设置/清除页面手动忙碌态，反映在 `ui.busy` 绑定与宿主页面顶部进度条，与在途动作计数相互独立；插件使用需把 `ui.set_busy` 写进 `manifest.uses`。限制：`ui.set_busy` 是页面级手动忙碌态，不是节点/行级独立计数；节点级 busy 仍按动作在途推导）
- [x] **P1-20 声明式超时 / 去抖 / 重试**：动作对象支持 `timeoutMs`（宿主校验不超过硬上限）、`debounceMs`，替代只能靠宿主动作实现 `PluginActionTimeoutAware`。
  - 已落地（2026-12-31 批次 3 前半）：`timeoutMs`（100–600000，运行时按此钳制，优先于宿主动作默认超时）与 `debounceMs`（0–5000，对同一动作+同一参数连续触发只执行最后一次，忽略顶层 `value`/`event`）。
  - 已落地（2026-12-31 批次 3 后半）：动作对象新增 `retry`（0–3 整数），动作失败（返回 `ok=false` / 超时 / 异常）时最多重试 `retry` 次、间隔约 100ms；最终成功按成功处理，最终失败才显示错误。至此 P1-20 完成。契约见 `plugin-ui-spec.md` §4.4。
- [x] **P1-21 错误定位**：失败结果支持 `fields: {路径: 文案}`，渲染器把错误挂到对应输入组件，而不是只显示页面顶部 error 条。
  - 已落地（2026-12-31 下一批）：`PluginActionResult`（`plugin_engine`）新增可选 `fields: {字段路径: 文案}`；动作成功或失败返回 `fields` 时，宿主控制器将其合并写入 `form.errors.<字段路径>`，渲染器在对应输入组件下方展示字段错误（与 `form.errors` 契约一致）；字段路径使用去掉 `form.` 前缀的键（如 `addName` / `user.name`）；`ok=false` 时页面仍显示顶部错误条。契约见 `plugin-ui-spec.md` §6.3 / §4.3.1。

## 6. 无障碍、平台与工程

### P1

- [x] **P1-22 语义与键盘**：节点支持 `semanticsLabel`；图标按钮必须有可读名称（tooltip 兜底）；页面声明 `focusOrder`；支持 Tab 顺序与 Enter/Space 激活。
  - 已落地（2026-12-31 批次 3 前半）：任意节点新增 `semanticsLabel`（字符串或绑定，≤100 字，用于 `Semantics` 读屏名称）；可点击节点（通用 `onTap`/`onLongPress`）支持 Tab 聚焦与 `Enter`/`Space` 激活，聚焦时有可见高亮；图标按钮无可见文字时语义名优先 `tooltip`，其次 `semanticsLabel`，最后兜底「操作」。限制：未提供自定义 `focusOrder` 属性，Tab 顺序按渲染树默认顺序。
- [x] **P1-23 未知属性 / 版本协商**：未知属性当前是 warning 并静默忽略（`ui_document.dart:387-397`），新包在旧宿主上会「少一块样式」。建议 manifest 增加 `minHostVersion` 或 `requires.hostFeatures`，安装/加载时显式提示。
  - 已落地（2026-12-31 批次 3 后半）：manifest 顶层新增可选 `requires: {hostFeatures: [...]}`（数组最多 32 项，每项匹配 `^[a-z][a-z0-9._-]*$` 且 ≤64）；宿主维护 `kSupportedHostFeatures`，声明当前宿主不支持的 feature 时 manifest 校验失败（插件禁用并给出原因），旧宿主会拒绝依赖新能力的插件。与 `minAppVersion` 分工：`minAppVersion` 继续负责最低 App 版本，`requires.hostFeatures` 负责能力集协商。限制：UI 文档未知属性仍为 warning 并静默忽略，未改为错误；能力依赖需显式写入 `requires.hostFeatures`。契约见 `plugin-ui-spec.md` 字段约束表与 §13.1。

### P2

- [ ] **P2-1 渲染性能**：整页 `AnimatedBuilder` 重建（`plugin_page_host.dart:198-202`）+ 任意 notify 全树 rebuild + `resolvePath` 每次 `split('.')`。方案：按节点粒度订阅（`ListenableBuilder` + 绑定路径依赖收集）、缓存解析结果、列表项 `const` 化。
  - 进展（2026-12-31）：页面控制器 `resolvePath` 增加路径分段缓存，减少重复 `split('.')`；渲染器 `_node` 解析增加按 props map 实例的 `Expando` 缓存，避免列表/rowActions 模板重复解析。完整节点级订阅/局部重建（页面级 `AnimatedBuilder` 仍会在任意 notify 时重建根树）仍待后续优化，本项保持未完成。
- [x] **P2-2 多语言钩子**：文案全部硬编码在 `ui.json`；评估 `$t` 占位 + 宿主语言包，或明确「插件自带文案、不做 l10n」。
  - 决策（2026-12-31）：明确「插件自带文案，不做 l10n」——DSL 不提供「$t」/ 宿主语言包替换；宿主仅负责组件内置文案（校验错误、分页按钮、默认空态等，当前为中文）。作为明确决策关闭。契约见 `plugin-ui-spec.md` §15.1。
- [ ] **P2-3 调试工具**：`plgb` / 宿主加「UI 结构树 + 节点高亮 + 绑定值检查」，安装校验失败给出可点击定位。
  - 进展（2026-12-31）：`plugin_core` 新增 `describePluginUiTree(root)` 结构树文本输出（节点类型/属性/绑定摘要），`PluginUiController.debugSnapshot()` 返回当前 `state/form/local/ui` 与结构树，供调试工具/日志排查使用；宿主节点高亮与安装校验可点击定位仍未实现，本项保持未完成。
- [x] **P2-4 渲染测试基线**：新组件必须同时有校验测试与渲染测试（golden 或 widget 断言），纳入 `plugin-ui-spec.md` §15.1 的「只增不改」检查表。
  - 基线（2026-12-31）：现有门禁已具备组件白名单与渲染器类型集合一致性测试（`kPluginUiRendererComponentTypes` vs `kPluginComponents`）+ 校验/渲染测试；后续新增组件必须同时补校验测试与渲染测试，契约已写进 `plugin-ui-spec.md` §15.1 检查表。
- [x] **P2-5 脚本 UI 对齐**：`uiKind=script` 与声明式共用组件时，补齐两边能力差异清单（事件、局部刷新、节点 local 状态）。
  - 清单（2026-12-31）：已在 `plugin-script-ui.md` 新增「与声明式 UI 的能力差异」小节，如实列出组件覆盖、事件订阅/作用域、页面级刷新、节点 local 状态、表单校验、多动作/`then`、局部刷新等事实清单；脚本运行时能力补齐另记后续。

## 7. 实施计划（建议）

### 批次 1：表达力 + 动效（性价比最高）——✅ 已完成（2026-12-23）

实现摘要：通用 `onTap/onLongPress/disabledIf`；展示属性绑定补齐（含 `gap/padding` 与 `button.label`、
`text.size/weight/align/maxLines`、`dialog.title/description/closeLabel`、`select.options`、`image.height/fit` 等）；
条件支持 `all/any/not` 与 `gt/gte/lt/lte/contains`；`transition` 支持对象参数（时长/曲线/位移/方向）；
本地列表增删淡入/收起；动作参数支持混排 `{{path}}` 与 `| len/upper/lower/trim/join/default/int/float` 转换。
测试：`plugin_ui_dsl_enhancements_test`（点击/绑定/下拉/过渡/列表动画/模板）+ `plugin_core` 条件与模板用例。

1. P0-1 通用 `onTap` / `onLongPress`
2. P0-2 属性绑定补齐（含 `button.label`、`text.size/weight/align`、`dialog.title`、`list.emptyText`）
3. P0-3 `select.options` 绑定
4. P0-7 条件 `and/or` + 比较
5. P0-9 `transition` 参数化 + P0-10 列表增删动画
6. P0-12 动作参数字符串模板

验收：`plugin-ui-spec.md` 更新 + `ui_document_test` 正反例 + 渲染 widget 测试；用网址收藏（列表行点击、分组下拉）与启动项（多动作）各做一次真实插件回归。

### 批次 2：结构与体验 —— ✅ 已完成（2026-12-31）

已完成：P0-8 尺寸表达、P1-1 dialog 增强、P1-17 列表项索引/总数、P1-18 多动作；本轮收尾 P0-4 表单校验与字段错误、P0-5 `tabs`/`tab`（不含页面栈/路由）、P0-6 `list` 虚拟化与 `dataGrid.pageSize` 本地分页、P1-19 行级 spinner 与 `ui.set_busy`。
说明与限制：`tabs` 无路由/页面切换动画；`list` 虚拟化需有界高度；`dataGrid` 是本地分页而非懒加载；校验文案为宿主内置中文；`ui.set_busy` 是页面级手动忙碌态。

### 批次 3：长期 / 工程

前半已完成（2026-12-31）：P1-15 页面级定时刷新（仅声明式页面宿主静默刷新）、P1-22 无障碍（`semanticsLabel` + Tab 聚焦/Enter/Space 激活 + 图标按钮语义名兜底，未提供自定义 `focusOrder`）、P1-6 文本能力（`selectable` / `overflow`，未做链接与行高字距）、P1-7 `image` 增强（`placeholder` / `errorText` / `aspectRatio` / `radius`，`width` 档位未单独做）、P1-20 声明式超时/去抖（`timeoutMs` / `debounceMs` 已落地，`retry` 待做）。

后半已完成（2026-12-31）：P1-20 `retry`（0–3 次、约 100ms 间隔，最终成功按成功处理，最终失败才报错，P1-20 完成）、P1-23 版本协商（manifest 可选 `requires.hostFeatures`，宿主 `kSupportedHostFeatures` 校验不支持即禁用并给出原因；`minAppVersion` 仍负责最低 App 版本；UI 未知属性仍为 warning）、P1-5 `textField` 交互（`autofocus` / `onChange` + `{{event.value}}` / `secret` 明文密文切换；`multiline` 行高未单独做）、P1-2 `list` 排序搜索过滤（`sortBy` / `sortOrder` / `searchBind` / `searchFields`，仅本地 `items` 列表、不含 `source` 分页源，过滤排序后决定 `item.index` / `item.count`）、P1-3 `dataGrid` 部分增强（`columns[].width` / `onRowTap` / `sortBy` / `sortOrder`；`P1-3` 仍保持未完成）。

下一批已完成（2026-12-31）：P1-11 `section` 可折叠（`collapsible` / `collapsedBind` / `actions`，折叠隐藏 children、点击箭头切换并写回，无自定义展开动画）、P1-12 `grid`（`columns` 1–12、`gap`，按可用宽度等分列宽并用 Wrap 换行，无界宽度回退固定列宽）、P1-21 错误定位（`PluginActionResult.fields` 合并写入 `form.errors` 并在对应输入组件下方展示，`ok=false` 仍显示顶部错误条）、P1-4 部分落地（新增 `radioGroup` / `datePicker` / `timePicker` / `badge`，并将三者 `required` 纳入表单校验；`chips`、`numberField` 步进器样式/空值增强未做，P1-4 保持未完成）。

再下一批已完成（2026-12-31）：P1-9 容器样式（通用布局属性 `border` / `shadow` / `hoverBackground` / `pressedBackground`，`border` 为静态对象不支持绑定）、P1-10 `row.shrink`（默认 `false`，为真时自然宽度子组件改 `Flexible(loose)`）、P1-16 `local` 本地状态（页面内存态不落盘、不参与 `button.validate`，各可写绑定与展示绑定均可用）、P0-13 格式化器扩展（`number` / `currency` / `date` / `relativeTime` / `truncate`，`truncate` 固定 24 字符）；`kSupportedHostFeatures` 追加 `ui.localState` / `ui.layout.containerStyle` / `ui.layout.rowShrink` / `ui.format.extended`。

本轮已完成（2026-12-31）：P1-18 `then` 链（动作对象可选 `then` 数组，非空最多 8 项，then 内不支持嵌套，逐项应用自身参数，失败即停；P1-18 完整）、P1-4 `chips`（FilterChip 多选组，`event.value` 为新选中值数组）+ `numberField.stepper`（按 `step`/`min`/`max` 加减；P1-4 全部组件完成）、P1-6 `lineHeight`（0.5–4.0）/`letterSpacing`（-5–20）（仅剩 `href` 链接待做）、P1-7 `image.width` 档位（token `xs/sm/md/lg/xl` = 20/80/120/180/240 或 0–4096 数值，不支持绑定；P1-7 完成）、P1-13 `progress`/`keyValue` 数值动画（`animate` 默认 `false`，数值型 value 约 250ms 补间，不确定/非数值保持原行为；P1-14 手势动画仍未做）；`kSupportedHostFeatures` 追加 `ui.action.then` / `ui.input.chipsStepper` / `ui.text.lineHeightLetterSpacing` / `ui.image.widthToken` / `ui.animation.progressKeyValue`。

收尾批已完成（2026-12-31）：P1-3 固定表头与列排序交互（`dataGrid.stickyHeader`、`columns[].sortable`；P1-3 全部完成）、P1-6 `href` 链接（点击经页面控制器调用 `browser.open`，需 `manifest.uses` 声明与 `component.browser` 权限；P1-6 全部完成）、P2-2 多语言明确决策（插件自带文案、不做「$t」；关闭）、P2-4 渲染测试基线（白名单/渲染器类型集合一致性门禁 + 新组件须补校验与渲染测试，契约入 §15.1；关闭）、P2-5 脚本 UI 差异清单（补在 `plugin-script-ui.md`「与声明式 UI 的能力差异」；脚本运行时能力补齐另记后续）、P2-1 路径分段缓存进展（节点级订阅/局部重建仍待后续，保持未完成）；`kSupportedHostFeatures` 追加 `ui.dataGrid.stickyHeaderSort` / `ui.text.href`。

剩余：P2-1 完整渲染性能优化（节点级订阅/局部重建）、P2-3 调试工具（宿主节点高亮/可点击定位）。

收尾批 2 已完成（2026-12-31）：P0-11 `heroTag` 共享元素与 `tabs` 切换过渡（限制：无 DSL 路由栈，跨页面依赖宿主路由）、P1-14 手势动画评估（不做任意手势/拖拽，记录仅在列表层按需提供受控手势的决策）、P2-1 再进展（`resolvePath` 分段缓存 + `_node` map 实例 Expando 缓存；节点级局部重建仍待后续）、P2-3 初版调试辅助（`describePluginUiTree` + `debugSnapshot()`；宿主节点高亮/可点击校验定位仍待后续）；`kSupportedHostFeatures` 追加 `ui.heroTag` / `ui.tabsTransition`。

## 8. 验收与门禁

- 协议变更：`core/plugin_core` 的 `ui_schema.dart` / `ui_document.dart` 同步更新，`dart test` 全绿；`dart run tool/generate_plugin_sdk.dart` 重新生成 `plugin-template/*` 与 `plugin-host-api.generated.md`，`plugin_sdk_assets_test` 守漂移。
- 渲染变更：`core/app_kit/lib/widgets/plugin_ui` + `desktop/test/*plugin*` 至少各有一条渲染断言；布局改动补 `dsl_layout_regression_test`。
- 文档：每个新组件/属性同时改 `desktop/doc/plugin-ui-spec.md`（组件表、绑定表、§13 版本策略），并在本节勾选销账。
- 兼容：所有新增属性可选，保留字符串简写；旧 `ui.json` 不改也能加载。

## 9. 明确不做

- 不做任意布局/任意 Widget 映射（不引入 Flutter 代码执行）。
- 不开放网络图片、任意文件路径、原始 fs/process（仍走 Host API + 权限）。
- 音乐键盘这类实时键流/音频/原生钩子继续 builtin，不迁 DSL。
- 不做完整 IDE（`codeEditor` 只做等宽/行号/大文本）。
