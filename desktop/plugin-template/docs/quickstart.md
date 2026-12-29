# 插件开发快速上手

> 开始前先查能力边界与任务配方：LGroup 主仓 `doc/plugin-capabilities.md`（插件能做什么/不能做什么）、
> `doc/plugin-agent-playbook.md`（选形态、设置/定时/联网/文件/卡片等配方与发布前自检）。

插件是 `manifest.json + ui.json + 可选 main.js` 的数据包，不是 Dart/JS 工程：

```text
manifest.json   我是谁、要哪些权限、允许调用哪些宿主动作（uses）
ui.json         页面结构；只能使用白名单组件
main.js         可选；用 QuickJS 编排宿主动作，不能读写文件/起进程
```

## 1. 最小 manifest

```json
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "com.example.demo",
  "name": "示例插件",
  "version": "1.0.0",
  "changelog": "首次发布。",
  "kind": "ui",
  "render": "declarative",
  "uiKind": "declarative",
  "compatibility": { "roles": [], "platforms": [] },
  "ui": "ui.json",
  "uses": ["ui.close"]
}
```

字段说明与校验规则见 `schema/manifest.schema.json`（VS Code 已通过
`.vscode/settings.json` 关联）。`changelog` 可选，写当前版本的更新日志（纯文本，可按行分条），
会展示在插件市场卡片和安装/更新确认框里；发版时随 `manifest.json` 一起进市场。

## 2. 写页面（ui.json）

```json
{
  "schemaVersion": 1,
  "title": "示例插件",
  "onLoad": { "action": "system_info.load" },
  "root": {
    "type": "column",
    "gap": "lg",
    "children": [
      {
        "type": "textField",
        "bind": "form.keywords",
        "label": "关键词",
        "placeholder": "输入后点击查询"
      },
      {
        "type": "button",
        "label": "查询",
        "variant": "primary",
        "onTap": {
          "action": "web_bookmarks.save",
          "params": { "title": "{{form.keywords}}", "url": "https://example.com" }
        }
      }
    ]
  }
}
```

- 输入组件写 `form.*`，展示组件读 `state.*` / `env.*`。
- 参数模板只支持整串 `{{path}}`，不支持 `"前缀{{x}}"` 这种字符串内插值。
- 条件只有 `equals` / `notEquals` / `in` / `exists` / `empty`。
- 组件与字段全集见 `schema/ui.schema.json`；复杂列表用 `list` / `repeater` /
  `dataGrid` / `dynamicForm`。

## 2.0 响应式环境速查（主屏 / 副屏）

宿主用分栏自身可用视窗注入 `env`，插件不得自行读取窗口尺寸：

| 场景 | 推荐主依据 | 取值 | 说明 |
| --- | --- | --- | --- |
| 插件主页面 | `env.viewportClass` | `xs` / `sm` / `md` / `lg` | 按有效视窗宽高判定；最小 360 × 480 为 `xs` |
| 仪表盘卡片 | `env.sizeClass` | `xs` / `sm` / `md` / `lg` | 按槽位宽高判定；最小 240 × 140 为 `xs` |
| 主/副屏差异 | `env.pane` | `main` / `side` / `single` | 仅用于有意区分（如副屏只读摘要），常规适配用档位即可 |
| 尺寸细节 | `env.width` / `env.height` / `env.textScale` / `env.minWidth` / `env.minHeight` | 逻辑像素 / 1.0–1.5 | 细粒度阈值与高度估算 |

- **副屏是固定窄栏**：默认 420px，可拖 360–460px，始终是 `viewportClass == xs`；主屏按常规档位响应。
- `env.compact` 在卡片里只表示槽位类型（顶部紧凑槽 / 页面大卡）；`env.layoutClass` 仅为兼容旧插件保留，
  **新代码不要再用**。

## 2.0.1 数据看点卡片（`dashboard.panels` + `card.json`）

要在千里眼 / 顶部实时信息面板展示卡片，在 `manifest.json` 里声明 `dashboard.panels`，
并用 `card.json` 描述卡片 DSL。顶部与页面共用同一最小槽位 **240 × 140**
（内容区约 216 × 120，随系统字号缩放 1.0–1.5 倍），卡片应默认按最小尺寸 `xs` 排版，
用 `env.sizeClass` / `env.height` 渐进增强；窗口不足时顶部会保留前 N 个并把其余收起为 `+N`。

完整契约、可复制的 `visibleIf` 模板与最小尺寸自检清单见 LGroup 主仓
`doc/dashboard-card-size-contract.md`。

## 2.05 插件主界面的最小视窗与页头

插件主界面由宿主统一提供页头（返回/关闭、标题、重新加载、`Esc` 返回）和滚动正文，
插件不要在正文里自绘标题栏或关闭按钮。宿主保证至少 **360 × 480** 的逻辑视窗，
并通过 `env.viewportClass`（主依据）、`env.pane`、`env.width/height`、`env.textScale`、
`env.minWidth/minHeight` 下发；窄视窗按 `env.viewportClass == "xs"` 收成单列。
插件页固定在副屏时，右栏操作（移到左屏 / 取消固定 / 退出双屏）由宿主注入页头菜单，
插件不要自绘。完整规则、交互约束与 `ui.json` 模板见 LGroup 主仓 `doc/plugin-page-shell-spec.md`。

## 2.1 脚本 UI（`render=script`，可选）

页面结构需要运行时计算时，可以不用 `ui.json`，让 QuickJS 返回组件树：

```json
{
  "kind": "ui",
  "render": "script",
  "uiKind": "script",
  "runtime": { "entry": "main.js" },
  "uses": ["system_info.load", "ui.close"],
  "minAppVersion": "1.1.1"
}
```

> `uiKind` 是旧宿主的兼容别名，等价于 `render`；过渡期请和 `kind` / `render`
> 一起写，等宿主最低版本上调后再删。

```js
globalThis.pluginUi = {
  title: '示例页面',
  render(ctx) {
    const count = ctx.state.count || 0;
    return ui.column({ gap: 'lg' }, [
      ui.text({ text: `共 ${count} 条` }),
      ui.button({
        label: '刷新',
        onTap: ui.action('system_info.load', {}),
      }),
    ]);
  },
};
```

节点是扁平对象：`{ type, id?, ...props, children?, visibleIf? }`。
需要点击时读取最新表单值时，用 `'{{form.x}}'` 模板。限额与完整契约见
LGroup 主仓的 `doc/plugin-script-ui.md`，节点字段见
`schema/ui.schema.json` 里的 `$defs.node`。

## 3. 写逻辑（main.js，可选）

`manifest.json` 里声明：

```json
{
  "runtime": { "entry": "main.js" },
  "actions": ["summarize"],
  "uses": ["ui.close", "web_bookmarks.load"]
}
```

`main.js`：

```js
globalThis.pluginActions = {
  async summarize(params) {
    const result = await plugin.call('web_bookmarks.load', {});
    const items = Array.isArray(result.state?.bookmarks)
      ? result.state.bookmarks
      : [];
    plugin.log('info', `共 ${items.length} 条收藏`);
    return {
      state: { count: items.length },
      toast: `共 ${items.length} 条`,
    };
  },
};
```

- 返回值是 `{ ok?, state?, form?, toast?, close?, code?, message? }`。
- 只能用 `plugin.call / storage / network / notify / log / report / cancelled`；
  没有 DOM、文件系统、进程、`fetch`、模块 `import`。
- `plugin.call` 只能调用 `manifest.uses` 里声明过的动作。
- `plugin.storage` 需要 `permissions: ["storage"]`；
  `plugin.network.get` 需要 `permissions: ["network"]` + `networkHosts`；
  只支持 GET、不跟随重定向、2MB、15 秒超时。
- 类型提示见 `plugin.d.ts` 与 `jsconfig.json`。

## 4. 宿主动作

完整清单（参数、返回、权限、超时、是否仅官方）在
[`host-actions.md`](./host-actions.md) 与 `schema/host-actions.json`。
常用：

| 动作 | 用途 |
| --- | --- |
| `ui.close` / `ui.cancel` / `ui.set_form` | 页面内建交互 |
| `ui.pick_file` / `ui.save_file` | 系统文件对话框（需要 `files`） |
| `system_info.load/save` | 系统信息刷新间隔 |
| `web_bookmarks.*` | 网址收藏 |
| `network.load` | 公网 IP（需要 `network`） |
| `sqlite.*` | SQLite 会话式读写（仅官方） |

宿主没有通用 `fs.*` / `process.run` / 任意 HTTP。需要新系统能力时，先在
LGroup 宿主里加一个窄动作，再让插件声明 `uses`。

## 5. 本地调试

1. 用 LGroup「插件管理 → 安装本地插件…」选择本目录。
2. 改 `ui.json` 后需要重新安装；**同版本重复安装会被拒绝**，开发期请卸载后
   重装，或每次升一个 `-dev` 版本号（`1.0.1`）。
3. 脚本里用 `plugin.log('info', ...)`，日志写入 LGroup 的 `dobuilder.log`；
   页面错误条会显示 `ok:false` 的 `message`。
4. 提交前跑：

```bash
pluginctl validate .
```

（在主仓内也可以跑
`dart run packages/plugin_core/bin/validate_plugin.dart <插件目录>`。）

## 6. 打包发布

```bash
pluginctl pack . --version 1.0.0
pluginctl ship . --version 1.0.0
```

详见 `../README.md`；发布 CLI 的完整参数见 LGroup 主仓
`doc/plugin-publish-cli.md`。
