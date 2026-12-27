# 数据看点卡片尺寸契约（240 × 140）

> 状态：现行（2026-12-27 起）。适用于所有 `dashboard.panels` 提供的 `ui.json` 卡片，
> 顶部实时信息面板与千里眼（数据大盘）页面**共用同一套尺寸与档位**。
>
> 面向插件开发者与 coding agent：写卡片前先读本文；实现真源在
> `core/app_kit/lib/modules/dashboard/domain/dashboard_card_size.dart`。

## 1. 宿主保证的尺寸

| 项 | 值 | 说明 |
| --- | --- | --- |
| 最小槽位（外框） | **240 × 140** | 逻辑像素；高度随系统字号缩放 1.0–1.5 倍 |
| 卡片内边距 | 左右 12 / 上下 10 | 顶部与页面统一，不随 `env.compact` 变化 |
| 最小内容区 | 约 **216 × 120**（textScale = 1.0） | 插件排版时按这个预算计算 |
| 槽位间距（顶部） | 10 | 顶部实时面板同一行卡片之间 |

- 宿主保证槽位**不会**低于 240 × 140（或当前字号缩放下的等效高度）。
- 高度不是“无限可用”：槽位定高，卡片内容必须在上面预算内完整展示；超出时宿主显示滚动条兜底，但需要滚动才能看到的正文不算合格卡片。
- 卡片宿主不因插件声明而抬高槽位高度；不要假设更大尺寸可用。

## 2. 窗口变化与顶部面板收起

- **千里眼页面**：按 240 基准求最大列数（上限 4，窄栏单列），卡片高度固定为 140 × 字号缩放。
- **顶部实时信息面板**：
  - 按 240 基准计算单行可放列数；
  - 放不下时按用户已选顺序**保留前 N 个，尾部收起**；
  - 收起的数量显示为 `+N` 提示格（单列时显示在右上角角标），不会把槽位压到 240 以下；
  - 不再像旧版那样换行堆叠成多行。
- 卡片会被父级 `InkWell` 包裹（顶部点击跳转到千里眼对应面板），卡片内的 `button` 仍可独立响应点击。

## 3. 注入给卡片的 `env`

卡片宿主在真实槽位约束下通过 `LayoutBuilder` 注入；槽位尺寸变化时同帧刷新并重渲染 DSL，
需要重算数据的会补跑一次 tick 动作。

| 字段 | 取值 | 用途 |
| --- | --- | --- |
| `env.width` / `env.height` | 槽位外框逻辑像素（含宿主内边距） | 细粒度阈值条件 |
| `env.textScale` | 系统字号缩放比（1.0–1.5） | 和宿主一致地估算文字高度 |
| `env.minWidth` | 240 | 宿主保证的最小宽度 |
| `env.minHeight` | 140 × 当前字号缩放 | 宿主保证的最小高度 |
| `env.sizeClass` | `xs` / `sm` / `md` / `lg` | **推荐主依据**：槽位空间档位 |
| `env.compact` | 顶部槽/紧凑壳为 `true`，页面为 `false` | 仅表示槽位类型；旧卡片分支兼容保留，不建议作为新适配主依据 |
| `env.pane` | `main` / `side` / `single` | 分栏角色；仅用于确实需要主/副屏不同形态的场景 |
| `env.layoutClass` | `compact` / `medium` / `expanded` | **兼容旧字段**：取祖先分栏档位（整栏宽度），不是槽位档位；新卡片不要用 |
| `env.brightness` / `env.surface*` / `env.onSurface*` | 主题语义色 | 配色 |

### `sizeClass` 判定

同时看宽高，取更低的一档：

- 宽度：`< 280 → xs`、`< 380 → sm`、`< 560 → md`，其余 `lg`
- 高度：`< 120 → xs`、`< 160 → sm`、`< 220 → md`，其余 `lg`

因此约定最小槽位 240 × 140 对应 `xs`；同尺寸在顶部与页面得到相同档位。

## 4. 推荐写法（可直接照抄）

条件比较支持 `equals` / `notEquals` / `in` / `exists` / `empty` /
`gt` / `gte` / `lt` / `lte` / `contains`（数值比较见 `PluginUiController.isVisible`）。

```json
{
  "type": "column",
  "gap": "xs",
  "children": [
    { "type": "text", "text": "完整说明", "visibleIf": { "path": "env.sizeClass", "equals": "sm" } },
    { "type": "text", "text": "最小尺寸说明", "visibleIf": { "path": "env.sizeClass", "equals": "xs" } },
    { "type": "row", "gap": "xs", "visibleIf": { "path": "env.height", "gte": 180 } }
  ]
}
```

- 默认按**最小尺寸 `xs`（内容区约 216 × 120）**写主布局，较大尺寸再渐进增强。
- 高度预算：`gap` 默认是 `md`（12px），最小槽位里每处间距都会计入高度，务必显式写 `xs` / `none`。
- 一行内标签 + 到期时间 + 百分比这类组合，用 `flex` + `maxLines: 1` 控制收缩，避免横向挤出。
- 详情、次要说明放 `tooltip`，或在 `xs` 下用 `visibleIf` 隐藏。
- 底部元素（最后一行指标、到期时间、百分比）必须落在卡片可视区内，不能依赖滚动才能看到。

### 最小尺寸自检清单

1. 在 240 × 140（内容区约 216 × 120）下，所有核心信息可见且底部不被裁切。
2. `xs` 档没有 `repeater` / `list` / `image`。
3. 放大字号到 1.5 倍后不溢出（槽位高度会同比例放大）。
4. 窗口变窄/变宽时，顶部卡片按 `+N` 收起且卡片自身 `env.sizeClass`/`height` 变化生效。
5. 若确实需要滚动，Debug 下能看到溢出角标与日志，Release 下有可见滚动条。

## 5. 宿主行为与调试

- 内容超出槽位高度时：
  - Release：显示可见滚动条，不再静默裁切；
  - Debug：额外显示右下角溢出角标（`unfold_more`）并写 `AppLogger.warn('Dashboard', ...)`。
- 卡片动作参数里同样会带 `width/height/textScale/sizeClass/pane/minWidth/minHeight`。
- 宿主动作：`dashboard.refresh`、`dashboard.open_settings` 无需写进 `manifest.uses`。

## 6. 相关代码与测试

- 契约真源：`core/app_kit/lib/modules/dashboard/domain/dashboard_card_size.dart`
- 卡片宿主：`core/app_kit/lib/modules/dashboard/presentation/dashboard_card_ui.dart`
- 顶部面板：`core/app_kit/lib/modules/dashboard/presentation/dashboard_panel.dart`
- 千里眼页面：`core/app_kit/lib/modules/dashboard/presentation/dashboard_page.dart`
- 官方卡片回归：`desktop/test/plugin_card_layout_test.dart`（含额度汇总底部可见性断言）
- 宿主注入/溢出：`desktop/test/dashboard_card_ui_test.dart`
- 顶部收起/字号缩放：`desktop/test/dashboard_service_test.dart`

完整 DSL 组件、绑定与动作契约见 [`plugin-ui-spec.md`](./plugin-ui-spec.md) §4.7–§4.8；
响应式总口径见 [`ui-conventions.md`](./ui-conventions.md) §1.4。
