# 自动化任务：能力层与权限模型

面向“按计划执行手写脚本、到点动态执行”的设计说明。

> 2026-12-13：已移除「用一句话生成」（`AutomationTaskPlanner` / `AutomationSampleFetcher`），
> 任务脚本改为在表单里手写；下文与模型相关的段落仅作历史记录。

核心结论：**QuickJS 只负责执行 ECMAScript，DoBuilder 负责提供经过授权、校验和审计的宿主能力。** 这是 Node 的分层方式，但信任模型不同——Node 假设写脚本的人可信，这里的脚本也可能来自外部粘贴、并受网页内容影响，因此能力必须收窄到任务级白名单，而不是直接暴露 `fs` / `exec`。

## 目标与非目标

目标：

- 任务定义持久化，到点可靠触发（应用常驻托盘时）；
- 脚本能读取网址、抽取数据、比较结果、写任务记录、发通知；
- 每个任务只能使用自己声明的能力；
- 执行结果可回放、可审计、可测试。

非目标（当前阶段）：

- 不做任意 npm 包加载；
- 不做浏览器渲染（JS 渲染页需要 WebView2 / 无头浏览器，QuickJS 不负责）；
- 不做进程级强隔离（`memoryLimit` 不是安全边界，见 `flutter_qjs_next` 的安全说明）；
- 不自动执行外部生成的代码，必须先预览、确认。

## 分层

```
任务定义（JSON）        <- 用户手写，可预览/修改
    |
调度器（Dart）          <- 持久化 nextRunAt、补跑策略、串行执行
    |
执行器（Dart）          <- 组装权限、创建能力宿主、记录任务中心
    |
QuickJS（语言层）       <- 只执行脚本，不含文件/网络/进程
    |
app.*（能力层）         <- 白名单、参数校验、URL 策略、限流、审计
    |
Dart 实现               <- http / 通知 / KV / 脚本入口 / 备份 ...
```

对应代码：

| 文件 | 职责 |
|---|---|
| `lib/services/automation/url_policy.dart` | URL 协议/主机白名单、私网地址判定 |
| `lib/services/automation/task_api.dart` | `app.http` / `app.storage` / `app.notify` / `app.log` 的实现与权限检查 |
| `lib/services/automation/automation_engine.dart` | QuickJS 运行时、`sendMessage` 桥、执行前重置 |
| `lib/services/automation/task_runner.dart` | 组装权限、执行、写任务中心、释放资源 |
| `lib/services/automation/script_validator.dart` | 保存前把脚本包进 async 函数体，用 QuickJS 只编译不执行 |
| `lib/widgets/automation_task_panel.dart` | 任务页的「计划任务」列表与操作 |
| `lib/widgets/automation_task_dialog.dart` | 新建/编辑对话框（手写脚本 + 触发方式 + 权限） |
| `lib/services/automation/task_scheduler.dart` | 30 秒轮询、到期判断、错过周期只补跑一次 |
| `lib/data/automation_task_store.dart` | `automation_tasks.json` 的读写（定义 + `lastRunAt` / `nextRunAt`） |
| `lib/data/automation_task_storage_store.dart` | 每个任务的 `app.storage` 持久化（`automation_storage/<taskId>.json`） |
| `lib/models/automation_task.dart` | 任务定义与调度状态（`AutomationTask` / `AutomationTaskRecord`） |

## 信任模型

| 资产 | 风险 | 处理 |
|---|---|---|
| 用户网络与凭据 | 脚本访问任意 URL、泄露 API Key | 每任务主机白名单；私网/回环地址拒绝；密钥不进入 JS |
| 文件系统 | 任意读写/删除 | 当前阶段不提供文件能力；后续只提供领域动作并限制根目录 |
| 子进程 | 任意命令执行 | 只允许已注册的入口 ID，不接受命令行 |
| 其他任务 | 全局变量串味 | 每次执行前 `softReset()`，脚本之间不共享 `globalThis` |
| 应用 UI | 死循环卡死界面 | `timeout` 中断 + 任务总超时；长任务后续放独立 isolate |
| 任务记录 | 结果不可追溯 | 每次执行写 `TaskCenterService`，脚本原文随任务定义保存 |

QuickJS 的 `timeout` / `memoryLimit` 只限制 JS 执行，不限制宿主回调；能力层的参数校验和授权才是边界。

## 能力清单

脚本里通过全局 `app` 调用，所有调用都是异步的（宿主返回 `Future` 时 JS 得到 Promise）：

| 调用 | 参数 | 返回 | 权限 |
|---|---|---|---|
| `await app.http.get(url, options?)` | `url`；`options.headers` | `{status, headers, body}` | `http` + 主机白名单 |
| `await app.storage.get(key)` | `key` | `string \| null` | `storage` |
| `await app.storage.set(key, value)` | `key`、`value` | `true` | `storage` |
| `await app.notify(title, body)` | 标题、正文 | `true` | `notify` |
| `app.log(level, message)` | `debug/info/warn/error` | `null` | 无（永远允许） |

限制（当前实现）：

- `http.get` 只支持 GET；只接受 `http/https`；URL 最长 2048；
- 响应上限 2 MiB，超限直接失败而不是截断；
- 只接受文本类响应（`text/*`、JSON、XML、JavaScript、表单）；二进制返回错误；
- 请求头最多 32 个、单值 2048 字符；`host`、`cookie`、`authorization` 等敏感头拒绝；
- 单次 HTTP 超时 15 秒；
- `storage` 按任务 id 隔离，持久化到配置根目录的 `automation_storage/<taskId>.json`；最多 200 个键、总大小 512 KiB，键 `[A-Za-z0-9_.-]{1,64}`，单值上限 64 KiB；写入是原子的，重启后仍可读到上次结果；
- 通知当前显示为应用内提示条（`showGlobalAppMessage`），后续接系统通知；

## 权限声明

任务定义自带权限，执行器据此组装 `TaskPermissions`：

```json
{
  "id": "check_stock",
  "name": "检测库存",
  "script": "const res = await app.http.get('https://example.com/api/stock'); const data = JSON.parse(res.body); const value = data.stock; await app.storage.set('last', String(value)); if (value > 0) { await app.notify('有货了', '库存：' + value); } return { value };",
  "httpHosts": ["example.com"],
  "notify": true
}
```

规则：

- 没有 `http` 能力：`app.http.get` 直接抛错；
- URL 主机必须在 `httpHosts` 内（支持 `*.example.com`，默认允许子域）；
- 当前实现不自动跟随重定向：遇到 3xx 直接失败，要求任务填写最终地址，避免跳到未校验的主机；后续如要支持，必须逐跳重新校验；
- 生成任务时把 `httpHosts` 展示给用户确认，不能由脚本自己扩大；
- 未解锁时涉及保险箱/备份的能力应拒绝（后续接入 `VaultSession` 状态）。

## URL 策略与 SSRF

`UrlPolicy` 做三层检查：

1. 协议只允许 `http` / `https`，拒绝 `file:`、`ftp:`、内嵌凭据；
2. 主机必须在白名单内；
3. 字面量 IP 与 DNS 解析结果都拒绝私网/回环/链路本地/CGNAT 地址。

注意：解析后再请求存在 TOCTOU；生产环境应把“解析 + 连接”绑定到同一个已验证地址，或通过自定义 `HttpClient` 固定连接。当前实现先校验解析结果，属于“够用的第一版”，设计上承认这个边界。

## 执行流程

### 编写期（手写脚本）

1. 用户在「新建/编辑计划任务」里填写名称、触发方式、可用主机、权限与脚本；
2. 脚本在表单里手写，不经过大模型：`AutomationTaskPlanner` / `AutomationSampleFetcher` 已移除，
   不再支持「用一句话生成」；
3. 用户检查脚本与权限后点保存；保存前 `QuickJsScriptValidator` 把脚本包进 `(async () => { ... })()`，
   用 QuickJS `compile` 只编译不执行，语法错误直接显示在脚本框下方，不会先把坏脚本写进任务列表；
4. 运行期不会调用任何大模型。

### 运行期（不再调 LLM）

1. 调度器到点，调用 `AutomationTaskRunner.run(task)`；
2. 执行器写一条“进行中”任务记录；
3. 组装 `TaskApiHost` 与 `QuickJsAutomationEngine`；
4. `engine.run(task.script)`：
   - 执行前 `softReset()`，清掉上一个任务的全局状态；
   - 包装成 `(async () => { ...script... })()`；
   - 等待 Promise，超时中断；
5. 成功/失败写回任务中心；失败保留错误文本；
6. 释放引擎与 HTTP client。

### 结果与通知

- 任务记录来源新增 `TaskRecordSource.automation`；
- 需要“只在变化时通知”时，用 `app.storage` 保存上次值，脚本里比较；
- 抓取样本可写进任务记录 detail 或后续的快照文件，便于回放。

## 调度与持久化

- 任务定义与调度状态保存在配置根目录的 `automation_tasks.json`（原子写）；
- `AutomationTaskScheduler` 每 30 秒检查一次，`nextRunAt` 到期即触发；
- 新任务的第一次触发时间是“现在 + 间隔”，不会保存后立刻执行；
- 应用关闭期间错过的任务，下次启动只补跑一次；不会按错过的周期逐次补跑；
- 触发前先把 `lastRunAt` / `nextRunAt` 落盘，执行中崩溃不会重复触发同一轮；
- 单条任务失败只记录错误，不阻塞后续到期任务；
- 当前没有任务时不会创建 QuickJS 引擎；调度器只读文件、起一个定时器。

`main.dart` 在启动时初始化调度器；任务页的「计划任务」视图已接入新建、编辑、启停、删除、立即执行：脚本手写，保存前做语法预检，用户确认后才保存。

### 手工验证

也可以直接编辑配置根目录下的 `automation_tasks.json`（默认 `%APPDATA%\DoBuilder\automation_tasks.json`）：

```json
{
  "version": 1,
  "tasks": [
    {
      "id": "check_example",
      "name": "检测示例站点",
      "script": "const res = await app.http.get('https://example.com'); console.log('status ' + res.status); return { status: res.status };",
      "httpHosts": ["example.com"],
      "notify": false,
      "intervalMinutes": 1,
      "enabled": true,
      "lastRunAt": null,
      "nextRunAt": null
    }
  ]
}
```

启动应用后，`nextRunAt` 为空会自动排到“现在 + 1 分钟”；到点后任务页会出现一条来源为“自动化”的记录。把 `nextRunAt` 改成过去的毫秒时间戳，可以在下一次 30 秒轮询时立即触发。

## 引擎生命周期

- 每个任务一次执行创建一个引擎，执行完立即释放；后续有性能需要再引入引擎池；
- 复用引擎时必须在任务之间 `softReset()`，否则 `globalThis` 会串；
- 引擎使用 `JsWebApis.none()`：不安装 `fetch`、timers、console 等 Web API，网络只能走 `app.http`，减少能力面和堆占用；
- `app` 用 `Object.freeze` 固定，脚本不能替换能力对象；
- 脚本错误、宿主拒绝、超时都归一为失败结果，不向 UI 抛未捕获异常。

## 错误约定

宿主能力抛出的错误统一为 `TaskApiException(code, message)`，在 JS 侧表现为 rejected Promise。稳定错误码：

| code | 含义 |
|---|---|
| `permission_denied` | 任务未声明该能力 |
| `url_denied` | 协议/主机/URL 形态不允许 |
| `private_address` | 解析到私网或回环地址 |
| `dns_error` | 主机名无法解析 |
| `redirect_denied` | 遇到 3xx 重定向 |
| `http_error` | 连接失败或被对端断开 |
| `invalid_argument` | 参数缺失或超长 |
| `response_too_large` | 响应超过上限 |
| `unsupported_content_type` | 非文本响应 |
| `timeout` | HTTP 请求超时 |
| `notify_unavailable` | 没有配置通知通道 |
| `unknown_op` | 脚本调用了不存在的能力 |

## 测试策略

- `UrlPolicy` / `TaskApiHost` 是纯 Dart，可用 `MockClient` 覆盖成功、白名单拒绝、私网拒绝、超限、超时、权限拒绝；
- `AutomationTaskRunner` 注入假引擎，验证任务记录与资源释放；
- QuickJS 桥属于集成测试：单元测试用假引擎，避免依赖原生插件；真实执行放到 `integration_test` 或手动验证；

## 后续路线

1. 支持按参考样本试跑（只读、限流），把结果回填给用户确认；
2. 增加 `app.script.run(toolId)`、`app.openUrl`、系统级通知；
3. 需要更强隔离时，把引擎放到独立 isolate/进程，并做进程级内存限制。
