# 插件清理规则契约（cleanup.json）

> 状态：已落地（2026-12-17）；OpenCode 工具是首个使用方（`com.dobuilder.opencode`）

插件的清理规则放在包内 `cleanup.json`，由 `manifest.json` 的 `cleanup` 字段指向
（包内 `.json` 相对路径）。规则是**数据**，只描述清理目标和默认重装命令；真正的
扫描、删除、结束进程、执行重装命令由宿主 Dart 提供，QuickJS 不直接接触文件系统或
进程。

## 1. manifest 声明

```json
{
  "cleanup": "cleanup.json"
}
```

`cleanup` 可省略；声明后文件必须存在且校验通过，否则插件加载/安装会被拒绝。

## 2. cleanup.json 结构

```json
{
  "schemaVersion": 1,
  "appId": "opencode",
  "name": "OpenCode",
  "processNames": ["opencode", "opencode.exe"],
  "reinstallCommand": "npm i -g opencode-ai@latest",
  "reinstallHint": "可选说明",
  "docsUrl": "https://opencode.ai/docs/",
  "targets": [
    {
      "path": "$HOME/.config/opencode",
      "label": "配置与插件",
      "group": "配置与数据",
      "level": "data",
      "note": "opencode.jsonc、插件依赖、服务配置"
    },
    {
      "path": "$NPM_ROOT",
      "childrenPrefix": ".opencode-ai-",
      "label": "npm 临时安装目录",
      "group": "程序安装",
      "level": "program"
    }
  ]
}
```

| 字段 | 说明 |
| --- | --- |
| `schemaVersion` | 固定为 `1` |
| `appId` | 可选；配置存储键（`traceDataDirectories` / `traceReinstallCommands` 的分组）。为空时使用插件 id。 |
| `name` | 可选；界面和提示里的应用名，缺省用插件 id |
| `processNames` | 可选；要结束的进程名，精确匹配，禁止路径分隔符，最多 32 项 |
| `reinstallCommand` | 可选；默认重装命令，每行一条，`#` 开头为注释；为空时禁用「一键重装」入口 |
| `reinstallHint` / `docsUrl` | 可选说明与文档链接 |
| `targets` | 清理目标数组，最多 100 项 |
| `targets[].path` | 必需；路径模板，见 §3 |
| `targets[].label` | 必需；列表展示名，≤40 字符 |
| `targets[].group` | 可选；分组名，缺省「其他」 |
| `targets[].level` | `data`（缺省）只清数据；`program` 表示程序安装/快捷方式，仅在开启「同时卸载软件」时清理 |
| `targets[].note` | 可选说明，≤200 字符 |
| `targets[].childrenPrefix` | 可选；不删除 `path` 本身，只清理该目录下名称以此前缀开头的**子目录**（例如 npm 的 `.opencode-ai-*` 临时安装目录） |

## 3. 路径模板

`path` 必须用 `/` 分隔，从允许的宿主变量开始，不能含 `..`、通配符、盘符或反斜杠。
可用变量由宿主固定解析，插件不能读取任意环境变量：

| 变量 | 含义 |
| --- | --- |
| `$HOME` / `$USERPROFILE` | 用户主目录 |
| `$APPDATA` | Windows 漫游应用数据目录 |
| `$LOCALAPPDATA` | Windows 本地应用数据目录 |
| `$TEMP` | 临时目录 |
| `$DESKTOP` | 桌面目录 |
| `$START_MENU` | Windows 开始菜单「程序」目录 |
| `$NPM_ROOT` | `%APPDATA%/npm/node_modules` |
| `$NPM_BIN` | `%APPDATA%/npm` |
| `$LOCAL_BIN` | `~/.local/bin` |

宿主展开变量后会规范化路径并再次用 `isSafeCustomPath` 过滤：磁盘根目录、用户/系统
目录本身及其上级目录不会被当作清理目标；`childrenPrefix` 的基准目录也必须通过同一
过滤。用户额外填写的自定义目录走同一套安全校验，并单独保存到配置中。

## 4. 权限与调用边界

- 清理规则只从调用方插件自己的包读取（`PluginHost` 在加载时解析成
  `PluginInvocationContext.cleanup`），动作参数不能传目标路径或 `appId` 覆盖规则；
- `app_traces.*` 动作在 Host API spec 里声明官方发布者 + 市场/内置安装来源，
  本地文件夹安装的插件不能调用；第三方插件开放前还需要签名、审核与授权机制；
- 删除、结束进程和重装仍需界面二次确认；重装命令会在宿主执行，开放第三方插件前
  应进一步收紧命令执行策略；
- 只管界面和配置的声明式插件不需要 `main.js` / QuickJS；规则能随插件包更新，但新增
  宿主能力语义（例如通过注册表卸载）仍需更新宿主并随 App 发版。
