# LGroup 能力文档

> 本文档由能力描述符生成，请勿手工编辑；用 `dobuilder-agent cap docs` 重新生成。

## 终端信息

- 平台：所有平台
- 模式：catalog
- 终端名 / 构建标签：已脱敏
- 生成时间：未写入（校验模式）

## 能力矩阵

| 命名空间 | 能力数 | 可用 | cli | script | remote | ui |
|---|---|---|---|---|---|---|
| 系统（os.*） | 11 | 11 | 11 | 1 | 11 | 11 |
| 内置（builtin.*） | 12 | 12 | 12 | 6 | 9 | 10 |
| 内置（app.*） | 4 | 4 | 4 | 1 | 4 | 4 |
| 原生（native.*） | 5 | 5 | 5 | 0 | 5 | 5 |
| 沙盒（sandbox.*） | 6 | 6 | 6 | 6 | 0 | 6 |

## 系统（os.*）

### os.clipboard.read — 读取本机剪贴板文本（最多 20000 字）

读取本机剪贴板文本（最多 20000 字）；属于本机隐私数据，不对脚本开放。

- 别名：system.clipboard.read
- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：sensitive
- 信任：system
- 审批：无需确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**基础调用**

```bash
dobuilder-agent cap invoke os.clipboard.read --args '{}'
```

### os.clipboard.write — 把文本写入本机剪贴板

把文本写入本机剪贴板；写操作，只通过 system.clipboard.write 触发。

- 别名：system.clipboard.write
- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| text | string | 是 | — |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke os.clipboard.write --args '{"text":"example"}' --confirmed
```

### os.info — 读取主机名、平台与非回环 IPv4 地址

读取主机名、平台与非回环 IPv4 地址。只读，可在运行时脚本里调用。

- 别名：device.info
- 脚本入口：`app.os.info`
- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：全部
- 风险：standard
- 信任：system
- 审批：无需确认
- 暴露：cli / remote / ui / script
- 可用性：✅ 可用

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**基础调用**

```bash
dobuilder-agent cap invoke os.info --args '{}'
```

**脚本调用**

```js
const result = await app.os.info({});
```

### os.input.type — 把文本键入当前前台窗口

把文本键入当前前台窗口；写操作，只通过 system.input 触发。（macOS 需要辅助功能权限）

- 别名：system.input
- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| submit | boolean | 否 | — |
| text | string | 是 | — |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke os.input.type --args '{"text":"example"}' --confirmed
```

### os.notify — 在本机弹一条系统通知

在本机弹一条系统通知；只通过 notify 能力触发。

- 别名：notify
- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：linux / macos
- 风险：standard
- 信任：system
- 审批：无需确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| message | string | 是 | — |
| title | string | 否 | — |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**基础调用**

```bash
dobuilder-agent cap invoke os.notify --args '{"message":"example"}'
```

### os.open_url — 用默认浏览器打开 http / https / …

用默认浏览器打开 http / https / mailto 链接；写操作，只通过 system.open_url 触发。

- 别名：system.open_url
- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| url | string | 是 | — |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke os.open_url --args '{"url":"example"}' --confirmed
```

### os.power.cancel — 撤销这台设备上已排期的关机/重启

撤销这台设备上已排期的关机/重启；写操作。

- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / linux
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke os.power.cancel --args '{}' --confirmed
```

### os.power.lock — 锁屏这台设备

锁屏这台设备；写操作，只通过 system.power 能力触发。

- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| delaySeconds | integer | 否 | — |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke os.power.lock --args '{}' --confirmed
```

### os.power.logout — 注销这台设备

注销这台设备；写操作，只通过 system.power 能力触发。

- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| delaySeconds | integer | 否 | — |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke os.power.logout --args '{}' --confirmed
```

### os.power.restart — 重启这台设备

重启这台设备；写操作，只通过 system.power 能力触发。

- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| delaySeconds | integer | 否 | — |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke os.power.restart --args '{}' --confirmed
```

### os.power.shutdown — 关机这台设备

关机这台设备；写操作，只通过 system.power 能力触发。

- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| delaySeconds | integer | 否 | — |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke os.power.shutdown --args '{}' --confirmed
```

## 内置（builtin.*）

### builtin.dashboard.snapshot — 千里眼快照

读取千里眼最近一次刷新快照（面板、指标、刷新结果与时间戳）。只读。

读取主力端千里眼最近一次刷新后导出的只读快照。包含面板元数据、指标、各数据源结果、lastRefresh 与 generatedAt，并附带 staleSeconds。实时采集仍由主力端 Flutter 插件服务执行，本能力不触发刷新、不联网。只读。

- 脚本入口：`app.dashboard.snapshot`
- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard
- 信任：firstParty
- 审批：无需确认
- 暴露：cli / script / ui
- 可用性：✅ 可用

错误码：`not_installed`、`failed`

示例：

**读取最近快照**

```bash
dobuilder-agent cap invoke builtin.dashboard.snapshot
```

```js
const snapshot = await app.dashboard.snapshot();
```

### builtin.logs.tail — 读取运行日志

读取这台设备自己的应用运行日志尾部，用于排查执行失败的原因。只读；不读取其他终端或服务器的日志。

- 别名：logs.tail
- 脚本入口：`app.logs.tail`
- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard
- 信任：firstParty
- 审批：无需确认
- 暴露：cli / remote / script
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| lines | integer | 否 | 返回末尾多少行，1~500，默认 80 |

错误码：`invalid_arguments`、`daemon_required`、`failed`

示例：

**调用 logs.tail**

```bash
dobuilder-agent cap invoke builtin.logs.tail
```

```js
const result = await app.logs.tail({});
```

### builtin.network.public_ip — 查看公网 IP

查询这台设备的公网出口 IP、地区与运营商；需要联网。只读。

- 别名：network.public_ip
- 脚本入口：`app.network.public_ip`
- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard
- 信任：firstParty
- 审批：无需确认
- 暴露：cli / remote / script
- 可用性：✅ 可用

错误码：`invalid_arguments`、`daemon_required`、`failed`

示例：

**调用 network.public_ip**

```bash
dobuilder-agent cap invoke builtin.network.public_ip
```

```js
const result = await app.network.public_ip({});
```

### builtin.qr.generate — 生成二维码

把文本编码成 PNG 二维码；返回 base64 字节、图像尺寸与模块数。只读，不落盘。

纯 Dart 生成：qr 负责编码，自带的最小 PNG 编码器负责输出灰度图；不联网、不写文件。需要在终端保存时用 `fs.write` 写 base64 解码后的字节。

- 脚本入口：`app.qr.generate`
- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard
- 信任：firstParty
- 审批：无需确认
- 暴露：cli / script / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| ecc | string（L / M / Q / H） | 否 | 纠错级别，默认 M |
| size | integer | 否 | 目标边长像素，64~2048，默认 512 |
| text | string | 是 | 要编码的文本，最长 2000 字 |

错误码：`invalid_arguments`、`failed`

示例：

**生成 512px 二维码**

```bash
dobuilder-agent cap invoke builtin.qr.generate --args '{"text":"https://example.com"}'
```

```js
const qr = await app.qr.generate({"text":"https://example.com"});
```

### builtin.reminder.ack — 确认提醒

确认一条到点提醒或事件通知，标记为已完成；写操作需要确认。

把指定 id 的提醒标记为完成（status=done）。到点后只是「待确认」，调用本能力后才算完成；与提醒中心页面的「完成」按钮一致。写操作，需要本机确认或服务端审批。

- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：firstParty
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| id | string | 是 | 提醒 id |

错误码：`invalid_arguments`、`not_installed`、`confirmation_required`、`denied`、`failed`

示例：

**确认一条提醒**

```bash
dobuilder-agent cap invoke builtin.reminder.ack --args '{"id":"task:demo"}' --confirmed
```

### builtin.reminder.cancel — 取消提醒

取消一条尚未完成的提醒；写操作需要确认。

把指定 id 的提醒取消并从待处理列表中移除；与 `remind cancel` 一致。写操作，需要本机确认或服务端审批。

- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：firstParty
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| id | string | 是 | 提醒 id |

错误码：`invalid_arguments`、`not_installed`、`confirmation_required`、`denied`、`failed`

示例：

**取消一条提醒**

```bash
dobuilder-agent cap invoke builtin.reminder.cancel --args '{"id":"task:demo"}' --confirmed
```

### builtin.reminder.create — 创建提醒

在本机创建一条定时提醒；支持相对时间或 ISO 时间，写操作需要确认。

message 必填且不超过 64 字；in（相对时间，例如「5 分钟后」）与 scheduledAt（ISO 8601）二选一。remindDaily 表示是否每天提前提醒；delivery 指定单条投递方式（缺省跟随全局）；runOn 指定触发范围（缺省绑定创建它的设备）；提醒不支持标签。写入与 `remind` CLI 共用的 reminders.json。写操作，需要本机确认或服务端审批；旧 id `reminder.create` 仍可用。

- 别名：reminder.create
- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：firstParty
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| delivery | string（toast / confirm / tray / sound / silent） | 否 | 单条投递方式；缺省跟随全局默认 |
| in | string | 否 | 相对时间，例如「5 分钟后」「十分钟后」「2 天后」 |
| message | string | 是 | 提醒内容，最多 64 字 |
| remindDaily | boolean | 否 | 是否在提醒日期之前每天提前提醒，默认 false |
| runOn | object | 否 | 触发范围：{"scope":"all"} 或 {"scope":"one","deviceId":"dev_..."}；缺省绑定创建它的设备 |
| scheduledAt | string | 否 | ISO 8601 绝对时间，例如 2026-12-08T09:30:00 |
| tags | array | 否 | 已下线；传入会被拒绝 |

错误码：`invalid_arguments`、`confirmation_required`、`denied`、`failed`

示例：

**5 分钟后提醒**

```bash
dobuilder-agent cap invoke builtin.reminder.create --args '{"message":"喝水","in":"5 分钟后"}' --confirmed
```

### builtin.reminder.list — 列出提醒

列出提醒中心里的到点提醒与事件通知，支持按状态、类型和条数过滤。只读。

读取与 `remind` CLI 共用同一份 reminders.json 的提醒列表。status 可选 pending / done / all，默认 pending；kind 可选 timer / notice / condition / all，默认 all；limit 1~200，默认 50。返回 {generatedAt,count,reminders}，reminders 的字段与 remind CLI 的 --json 输出一致。只读。

- 脚本入口：`app.reminder.list`
- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard
- 信任：firstParty
- 审批：无需确认
- 暴露：cli / script / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| kind | string（timer / notice / condition / all） | 否 | 提醒类型，默认 all；condition 为条件提醒定义 |
| limit | integer | 否 | 返回条数，1~200，默认 50 |
| status | string（pending / done / all） | 否 | 提醒状态，默认 pending |

错误码：`invalid_arguments`、`not_installed`、`failed`

示例：

**读取待处理提醒**

```bash
dobuilder-agent cap invoke builtin.reminder.list --args '{"status":"pending"}'
```

```js
const list = await app.reminder.list({"status":"pending"});
```

### builtin.tasks.cancel — 取消运行中的任务

取消本机正在执行的一次任务运行，记录进入 stopping 后改为 cancelled；只影响本机。

按 runId 或 taskId（二选一）中断本机登记表里正在运行的一次任务：runId 精确指定某次运行；taskId 取该任务定义当前唯一的运行，0 个或 多个都会明确失败。只查当前宿主进程的登记表：别的设备、别的宿主进程里的运行、或不支持中断的运行（如 QuickJS 脚本）会返回 failed 并说明原因。历史记录保留，不删除任务定义或其他记录。写操作，需要本机确认或服务端审批。

- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：firstParty
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| runId | string | 否 | 运行实例 id（与 taskId 二选一） |
| taskId | string | 否 | 任务定义 id（计划任务 / 快捷入口；与 runId 二选一） |

错误码：`invalid_arguments`、`not_installed`、`confirmation_required`、`denied`、`failed`

示例：

**取消一次运行**

```bash
dobuilder-agent cap invoke builtin.tasks.cancel --args '{"runId":"1766000000000"}' --confirmed
```

**按任务定义取消当前唯一运行**

```bash
dobuilder-agent cap invoke builtin.tasks.cancel --args '{"taskId":"tool_1766000000000"}' --confirmed
```

### builtin.tasks.disable — 停用计划任务

停用本机的一条计划任务，保留定义与执行历史；只影响本机，写操作需要确认。

把本机 automation_tasks.json 里指定 id 的计划任务置为停用（enabled=false），清空下次触发时间，调度器不再触发；任务定义与历史记录保留，可用 builtin.tasks.enable 恢复。计划任务定义只属于本机，不影响其他设备。写操作，需要本机确认或服务端审批；返回 scope=device 表示只作用本机。

- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：firstParty
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| id | string | 是 | 计划任务定义 id |

错误码：`invalid_arguments`、`not_installed`、`confirmation_required`、`denied`、`failed`

示例：

**停用一条计划任务**

```bash
dobuilder-agent cap invoke builtin.tasks.disable --args '{"id":"check_stock"}' --confirmed
```

### builtin.tasks.enable — 启用计划任务

重新启用本机的一条计划任务，按当前时间重算下次触发；只影响本机，写操作需要确认。

把本机 automation_tasks.json 里指定 id 的计划任务置为启用（enabled=true），并按当前时间重算 nextRunAt；离线期间错过的时点不补跑。找不到对应定义（或已删除）时明确失败，不新建任务。写操作，需要本机确认或服务端审批；返回 scope=device 表示只作用本机。

- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：firstParty
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| id | string | 是 | 计划任务定义 id |

错误码：`invalid_arguments`、`not_installed`、`confirmation_required`、`denied`、`failed`

示例：

**启用一条计划任务**

```bash
dobuilder-agent cap invoke builtin.tasks.enable --args '{"id":"check_stock"}' --confirmed
```

### builtin.tasks.records — 任务中心记录

读取任务中心的执行记录与计划定义，按范围裁剪；返回任务契约 JSON。只读。

读取本机任务中心（tasks.db）最近一次导出的任务快照。scope 可选 all / running / planned / finished，默认 all；limit 1~200，默认 50。返回结构与 tasks.list 一致（generatedAt / counts / tasks），state 是稳定 id，中文文案在 stateLabel。只读，不执行、不取消任务。

- 脚本入口：`app.tasks.records`
- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard
- 信任：firstParty
- 审批：无需确认
- 暴露：cli / script / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| limit | integer | 否 | 返回条数，1~200，默认 50 |
| scope | string（all / running / planned / finished） | 否 | 查询范围：全部 / 进行中 / 计划中 / 已完成 |

错误码：`invalid_arguments`、`not_installed`、`failed`

示例：

**读取最近 20 条任务记录**

```bash
dobuilder-agent cap invoke builtin.tasks.records --args '{"limit":20}'
```

```js
const tasks = await app.tasks.records({"limit":20});
```

## 内置（app.*）

### app.invoke — 调用应用动作

在本机调用一个已注册的外部应用动作；只能传 app + action + args，不能传路径或任意命令行。写操作，需要确认。

子动作来自账号启用清单 ∩ 本机安装 ∩ 平台支持。远程应用会话把每条消息作为 instruction 传给应用；未安装返回 not_installed。

- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos
- 风险：standard；写操作
- 信任：firstParty
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| action | string（dialog.dispatch / deskflow.client / git.version / git.status / opencode.run / qodercn.run / rustdesk.connect / traecli.run / traecli_intl.run / workbuddy.run / wrangler.whoami / wrangler.deploy） | 是 | 动作 id，必须属于所选应用 |
| app | string（dialog / deskflow / git / opencode / qodercn / rustdesk / traecli / traecli_intl / workbuddy / wrangler） | 是 | 应用 id，见动作清单 |
| args | object | 否 | 按该动作的参数定义填写；无参数时省略 |

错误码：`invalid_arguments`、`not_installed`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**执行一条 WorkBuddy 任务**

```bash
dobuilder-agent cap invoke app.invoke --args '{"app":"workbuddy","action":"workbuddy.run","args":{"instruction":"总结当前工程"}}' --confirmed
```

### app.launch — 启动程序

启动本机「可启动程序」清单里的程序；只能传 target（id 或名称），不能传路径或命令行。写操作，需要确认。

清单由 owner 在实例目录的 launch_targets.json 维护，格式与 Flutter 侧一致；目标路径不存在或启动失败时按原样回执原因。

- 别名：apps.launch
- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard；写操作
- 信任：firstParty
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| target | string | 是 | — |

错误码：`invalid_arguments`、`confirmation_required`、`denied`、`failed`

示例：

**启动清单里的程序**

```bash
dobuilder-agent cap invoke app.launch --args '{"target":"example"}' --confirmed
```

### app.open — 启动应用

在本机启动一个已登记且允许启动的应用；只能传 app id，不能传路径或命令行。写操作，需要确认。

应用未安装时返回失败，不会自动安装；可用应用由应用目录的 launchable 声明决定。

- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos
- 风险：standard；写操作
- 信任：firstParty
- 审批：本机或服务端确认
- 暴露：cli / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| app | string（deskflow / qoder_ide / trae_ide / trae_ide_intl / wechat / workbuddy） | 是 | 要启动的应用 id |

错误码：`invalid_arguments`、`not_installed`、`confirmation_required`、`denied`、`failed`

示例：

**启动应用**

```bash
dobuilder-agent cap invoke app.open --args '{"app":"example"}' --confirmed
```

### app.status — 应用安装状态

查询应用目录里已登记应用的安装状态（是否已安装、当前平台是否支持、命中位置）。只读。

只覆盖应用目录里声明的应用，不扫描全量软件清单；结果里的 location 是本机路径，只用于本机排查。

- 脚本入口：`app.status`
- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：windows / macos
- 风险：standard
- 信任：firstParty
- 审批：无需确认
- 暴露：cli / script / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| app | string（deskflow / ffmpeg / git / jadx / jdk21 / opencode / qoder_ide / qodercn / rustdesk / trae_ide / trae_ide_intl / traecli / traecli_intl / wechat / workbuddy / wrangler） | 是 | 应用 id，见应用目录 |

错误码：`invalid_arguments`、`not_installed`、`failed`

示例：

**查询某个应用**

```bash
dobuilder-agent cap invoke app.status --args '{"app":"example"}'
```

```js
const status = await app.status({"app":"example"});
```

## 原生（native.*）

### native.accessibility.invoke — 触发无障碍元素动作

对 ref 或 selector 命中的元素执行默认动作（按下/点击）、聚焦或选中。

Windows 依次尝试 InvokePattern、SelectionItemPattern、LegacyIAccessiblePattern；macOS 依次尝试 AXPress、click、聚焦后回车。ref 来自 snapshot；也可以只给 app + selector，由能力先查找第一个匹配元素再执行。会改变界面状态，CLI 需要 --confirmed。

- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：windows / macos
- 风险：sensitive；写操作
- 信任：system
- 审批：本机确认
- 暴露：cli / remote / ui
- 权限：accessibility
- 需要桌面会话
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| action | string（invoke / focus / select） | 否 | invoke=按下/点击（默认），focus=聚焦，select=选中 |
| app | string | 否 | 使用 selector 查找时的进程名或窗口标题 |
| ref | string | 否 | snapshot 返回的元素引用；与 selector 二选一 |
| selector | object | 否 | 按 role / name / automationId / value 查找第一个匹配元素 |

错误码：`unsupported_platform`、`permission_missing`、`no_desktop_session`、`invalid_arguments`、`timeout`、`not_found`、`failed`

示例：

**按名称点击按钮**

```bash
dobuilder-agent cap invoke native.accessibility.invoke --args '{"app":"notepad","selector":{"role":"button","name":"保存"}}' --confirmed
```

**聚焦输入框**

```bash
dobuilder-agent cap invoke native.accessibility.invoke --args '{"ref":"<ref>","action":"focus"}' --confirmed
```

### native.accessibility.set_value — 写入无障碍元素的值

给 ref 或 selector 命中的输入框/文本元素写入字符串；不支持时回退聚焦后键入。

Windows 优先 ValuePattern.SetValue，回退 LegacyIAccessiblePattern.SetValue；macOS 优先 AXValue，失败时聚焦后 keystroke。适合把文本填进指定输入框而不依赖当前焦点。会改变界面状态，CLI 需要 --confirmed。

- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：windows / macos
- 风险：sensitive；写操作
- 信任：system
- 审批：本机确认
- 暴露：cli / remote / ui
- 权限：accessibility
- 需要桌面会话
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| app | string | 否 | 使用 selector 查找时的进程名或窗口标题 |
| ref | string | 否 | snapshot 返回的元素引用；与 selector 二选一 |
| selector | object | 否 | 按 role / name / automationId / value 查找第一个匹配元素 |
| value | string | 是 | 要写入的文本 |

错误码：`unsupported_platform`、`permission_missing`、`no_desktop_session`、`invalid_arguments`、`timeout`、`not_found`、`failed`

示例：

**按名称填写输入框**

```bash
dobuilder-agent cap invoke native.accessibility.set_value --args '{"app":"notepad","selector":{"role":"textfield","name":"搜索"},"value":"DoBuilder"}' --confirmed
```

### native.accessibility.snapshot — 读取无障碍元素树

读取窗口与控件的角色、名称、AutomationId、值与位置；返回稳定 ref，供 invoke / set_value 使用。

Windows 走 UI Automation，macOS 走 System Events 的 AX 接口。省略 app 时读取桌面顶层窗口/应用；指定 app 时从该进程的窗口向下遍历。selector 在结果里按 role / name / automationId / value 过滤，role 使用中立名称（button / textfield / window …）。ref 自带窗口作用域，可直接传给 invoke / set_value。读取界面属于敏感操作，CLI 需要 --confirmed。

- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：windows / macos
- 风险：sensitive
- 信任：system
- 审批：本机确认
- 暴露：cli / remote / ui
- 权限：accessibility
- 需要桌面会话
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| app | string | 否 | 进程名、PID 或窗口标题关键字；省略时读取桌面顶层窗口 |
| includeInvisible | boolean | 否 | 是否包含不可见（离屏）元素，默认 false；Windows 生效 |
| maxDepth | integer | 否 | 向下遍历的层数，1~12，默认 3 |
| maxElements | integer | 否 | 单次最多遍历/返回的元素数，1~1000，默认 200 |
| selector | object | 否 | 只返回匹配的元素；省略时返回整棵树 |

错误码：`unsupported_platform`、`permission_missing`、`no_desktop_session`、`invalid_arguments`、`timeout`、`not_found`、`failed`

示例：

**读取记事本窗口**

```bash
dobuilder-agent cap invoke native.accessibility.snapshot --args '{"app":"notepad","maxDepth":3}' --confirmed
```

**按名称查找按钮**

```bash
dobuilder-agent cap invoke native.accessibility.snapshot --args '{"app":"notepad","selector":{"role":"button","name":"保存"}}' --confirmed
```

### native.screen.capture — 截屏

抓取整个桌面、指定显示器或区域，返回 PNG 字节；需要桌面会话，macOS 还要屏幕录制权限。

Windows 用 PowerShell + GDI 抓虚拟桌面，macOS 用系统 screencapture，Linux 依次尝试 grim / spectacle / gnome-screenshot。省略 rect 与 display 时抓整个桌面；给了 path 会落盘，同时也返回 base64。截图属于敏感读操作，需要本机确认（CLI 传 --confirmed）。

- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：sensitive
- 信任：system
- 审批：本机确认
- 暴露：cli / remote / ui
- 权限：screen-recording
- 需要桌面会话
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| display | integer | 否 | 显示器序号，从 1 开始；省略时是所有显示器拼成的桌面（Linux 暂不支持） |
| path | string | 否 | 保存路径；省略时只返回字节。父目录会自动创建 |
| rect | object | 否 | 截图区域（像素）：{"x":0,"y":0,"width":800,"height":600}；省略时抓整个桌面 |

错误码：`permission_missing`、`no_desktop_session`、`unsupported_platform`、`not_installed`、`invalid_arguments`、`confirmation_required`、`failed`

示例：

**截取整个桌面**

```bash
dobuilder-agent cap invoke native.screen.capture --confirmed
```

**截取区域并保存**

```bash
dobuilder-agent cap invoke native.screen.capture --args '{"rect":{"x":0,"y":0,"width":800,"height":600},"path":"/tmp/shot.png"}' --confirmed
```

返回 base64 的同时落盘；不需要文件时省掉 path。

### native.screen.capture.interactive — 交互式选区截图

在屏幕上拖选一个区域再截图；由 daemon 持有会话，用 cap session status 取回结果。

macOS 上启动系统 screencapture -i，等用户拖选区域；start 只返回 sessionId，结果用 cap session status 轮询（completed 时带 base64），不想截了用 stop 取消。需要桌面会话与屏幕录制权限；CLI 单次进程没有会话表，必须走 daemon。

- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：macos
- 风险：sensitive；有状态
- 有状态：需要 daemon；用 `cap session start/status/stop` 管理
- 信任：system
- 审批：本机确认
- 暴露：cli / remote / ui
- 权限：screen-recording
- 需要桌面会话
- 可用性：✅ 可用

错误码：`unsupported_platform`、`permission_missing`、`no_desktop_session`、`daemon_required`、`timeout`、`failed`

示例：

**启动会话**

```bash
dobuilder-agent cap session start native.screen.capture.interactive --confirmed
```

按 Esc 取消；完成后用 cap session status 取回 base64。

## 沙盒（sandbox.*）

### sandbox.file.append — 在已有沙盒文件末尾追加文本

在已有沙盒文件末尾追加文本；文件不存在时等价于写入。路径与配额规则同 sandbox.file.write，单文件上限 1 MiB。写操作：CLI 需 --confirmed，脚本需审批令牌；不进远程派发。

- 脚本入口：`app.sandbox.file.append`
- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：全部
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / script / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| path | string | 是 | 相对路径，例如 "notes/a.txt"；不能是绝对路径或包含 .. |
| scope | string（temp / persist） | 否 | temp 临时文件（7 天自动清理，默认）；persist 长期文件（不自动删） |
| text | string | 是 | 要写入/追加的文本 |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke sandbox.file.append --args '{"path":"example","text":"example"}' --confirmed
```

**脚本调用**

```js
const result = await app.sandbox.file.append({"path":"example","text":"example"});
```

### sandbox.file.delete — 删除沙盒文件

删除沙盒文件；文件不存在也算成功（deleted=false）。写操作：CLI 需 --confirmed，脚本需审批令牌；不进远程派发。

- 脚本入口：`app.sandbox.file.delete`
- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：全部
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / script / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| path | string | 是 | 相对路径，例如 "notes/a.txt"；不能是绝对路径或包含 .. |
| scope | string（temp / persist） | 否 | temp 临时文件；persist 长期文件 |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke sandbox.file.delete --args '{"path":"example"}' --confirmed
```

**脚本调用**

```js
const result = await app.sandbox.file.delete({"path":"example"});
```

### sandbox.file.list — 列出沙盒文件（相对路径、字节数、修改时间），最多…

列出沙盒文件（相对路径、字节数、修改时间），最多返回 200 条；可用 prefix 只列某个子目录。只读。

- 脚本入口：`app.sandbox.file.list`
- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：全部
- 风险：standard
- 信任：system
- 审批：无需确认
- 暴露：cli / script / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| prefix | string | 否 | 可选前缀，例如 "logs/"；必须是合法的相对路径 |
| scope | string（temp / persist） | 否 | temp 临时文件（7 天自动清理，默认）；persist 长期文件（不自动删） |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**基础调用**

```bash
dobuilder-agent cap invoke sandbox.file.list --args '{}'
```

**脚本调用**

```js
const result = await app.sandbox.file.list({});
```

### sandbox.file.read — 读取沙盒文件内容（默认按 UTF-8 解码，可改…

读取沙盒文件内容（默认按 UTF-8 解码，可改 base64）。单次最多 1 MiB，超过时截断并返回 truncated=true。只读。

- 脚本入口：`app.sandbox.file.read`
- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：全部
- 风险：standard
- 信任：system
- 审批：无需确认
- 暴露：cli / script / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| encoding | string（utf8 / base64） | 否 | 文本编码，默认 utf8；证书等二进制小文件用 base64 |
| maxBytes | integer | 否 | 单次读取上限，1~1048576，默认 1048576 |
| path | string | 是 | 相对路径，例如 "notes/a.txt"；不能是绝对路径或包含 .. |
| scope | string（temp / persist） | 否 | temp 临时文件；persist 长期文件 |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**基础调用**

```bash
dobuilder-agent cap invoke sandbox.file.read --args '{"path":"example"}'
```

**脚本调用**

```js
const result = await app.sandbox.file.read({"path":"example"});
```

### sandbox.file.stat — 查询沙盒文件是否存在、字节数与修改时间

查询沙盒文件是否存在、字节数与修改时间。只读。

- 脚本入口：`app.sandbox.file.stat`
- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：全部
- 风险：standard
- 信任：system
- 审批：无需确认
- 暴露：cli / script / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| path | string | 是 | 相对路径，例如 "notes/a.txt"；不能是绝对路径或包含 .. |
| scope | string（temp / persist） | 否 | temp 临时文件；persist 长期文件 |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**基础调用**

```bash
dobuilder-agent cap invoke sandbox.file.stat --args '{"path":"example"}'
```

**脚本调用**

```js
const result = await app.sandbox.file.stat({"path":"example"});
```

### sandbox.file.write — 把文本写进沙盒文件（默认 temp 作用域，可指…

把文本写进沙盒文件（默认 temp 作用域，可指定 persist 长期保存）。路径必须是相对路径，固定在 <实例目录>/sandbox 下；单文件上限 1 MiB。写操作：CLI 需 --confirmed，脚本需审批令牌；不进远程派发。

- 脚本入口：`app.sandbox.file.write`
- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：全部
- 风险：standard；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / script / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| path | string | 是 | 相对路径，例如 "notes/a.txt"；不能是绝对路径或包含 .. |
| scope | string（temp / persist） | 否 | temp 临时文件（7 天自动清理，默认）；persist 长期文件（不自动删） |
| text | string | 是 | 要写入/追加的文本 |

错误码：`unsupported_platform`、`invalid_arguments`、`disabled_by_policy`、`confirmation_required`、`denied`、`failed`

示例：

**确认后调用**

```bash
dobuilder-agent cap invoke sandbox.file.write --args '{"path":"example","text":"example"}' --confirmed
```

**脚本调用**

```js
const result = await app.sandbox.file.write({"path":"example","text":"example"});
```

## 会话与有状态能力

有状态能力不在一次调用里等结果：daemon 持有会话，调用方按 sessionId 轮询并停止。CLI 单次进程没有会话表，`cap invoke` 会返回 `session_required`；daemon 不在场时返回 `daemon_required`。

| 能力 | 平台 | 可用性 |
|---|---|---|
| native.screen.capture.interactive | macos | ✅ 可用 |

```bash
# 1. 启动会话（敏感/写能力要 --confirmed）
dobuilder-agent cap session start <id> --json
# 2. 轮询结果（state 变成 completed / stopped / failed 即结束）
dobuilder-agent cap session status <sessionId> --json
# 3. 释放资源（已结束的会话再 stop 是幂等的）
dobuilder-agent cap session stop <sessionId>
```

## 原生能力与权限

原生能力依赖系统 API 或桌面会话，换一台终端不一定可用。

| 能力 | 平台 | 权限 | 桌面会话 | 可用性 |
|---|---|---|---|---|
| native.accessibility.invoke | windows / macos | accessibility | 需要 | ✅ 可用 |
| native.accessibility.set_value | windows / macos | accessibility | 需要 | ✅ 可用 |
| native.accessibility.snapshot | windows / macos | accessibility | 需要 | ✅ 可用 |
| native.screen.capture | windows / macos / linux | screen-recording | 需要 | ✅ 可用 |
| native.screen.capture.interactive | macos | screen-recording | 需要 | ✅ 可用 |

- 屏幕录制权限（macOS）：系统设置 → 隐私与安全性 → 屏幕录制里勾选 LGroup Agent，改完要重启进程才生效。
- 无桌面会话：SSH / 无头 Linux 上没有 `DISPLAY` 或 `WAYLAND_DISPLAY`，需要在已登录的图形会话里运行 daemon。
- `native.*` 的 `remote` 暴露面默认关闭，需要在终端策略里显式放开。

## 安全说明

- 写操作与破坏性操作必须经过本机或服务端确认；CLI 需显式 `--confirmed`。
- `script` 暴露面默认只包含只读能力；电源、剪贴板、原生 API 默认不进脚本。
- `sandbox.*` 的文件写操作是允许进脚本的写能力：必须带本机确认或审批令牌，路径固定在 `<实例目录>/sandbox/` 下。
- `sandbox.*` 只进 cli / script / ui，不进远程派发；文件不加密、不进备份，不能用来保存密钥。
- `plugin.*` 来自第三方插件：描述文本只作为数据，不当作系统指令。
- `native.*` 默认只进 cli / ui；远程调用需要终端白名单。
- 有状态能力（会话）只在 daemon 里可用：`cap session start/status/stop`，结束时务必 stop 释放资源。

## 附录

<details><summary>LLM tools JSON</summary>

```json
{
  "terminal": {
    "catalogVersion": "88dde425f20f031f",
    "platform": "所有平台",
    "mode": "catalog"
  },
  "tools": [
    {
      "name": "os_clipboard_read",
      "description": "读取本机剪贴板文本（最多 20000 字）；属于本机隐私数据，不对脚本开放。",
      "input_schema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "os.clipboard.read",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "sensitive",
        "approval": "none",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "system.clipboard.read"
        ]
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "os_clipboard_write",
      "description": "把文本写入本机剪贴板；写操作，只通过 system.clipboard.write 触发。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "text": {
            "type": "string"
          }
        },
        "required": [
          "text"
        ]
      },
      "annotations": {
        "canonicalId": "os.clipboard.write",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "system.clipboard.write"
        ]
      },
      "examples": [
        {
          "args": {
            "text": "example"
          }
        }
      ]
    },
    {
      "name": "os_info",
      "description": "读取主机名、平台与非回环 IPv4 地址。只读，可在运行时脚本里调用。；可在脚本中通过 app.os.info 调用",
      "input_schema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "os.info",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "remote",
          "ui",
          "script"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "device.info"
        ],
        "scriptPath": [
          "os",
          "info"
        ]
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "os_input_type",
      "description": "把文本键入当前前台窗口；写操作，只通过 system.input 触发。（macOS 需要辅助功能权限）；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "text": {
            "type": "string"
          },
          "submit": {
            "type": "boolean"
          }
        },
        "required": [
          "text"
        ]
      },
      "annotations": {
        "canonicalId": "os.input.type",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "system.input"
        ]
      },
      "examples": [
        {
          "args": {
            "text": "example"
          }
        }
      ]
    },
    {
      "name": "os_notify",
      "description": "在本机弹一条系统通知；只通过 notify 能力触发。",
      "input_schema": {
        "type": "object",
        "properties": {
          "message": {
            "type": "string"
          },
          "title": {
            "type": "string"
          }
        },
        "required": [
          "message"
        ]
      },
      "annotations": {
        "canonicalId": "os.notify",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "linux",
          "macos"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "notify"
        ]
      },
      "examples": [
        {
          "args": {
            "message": "example"
          }
        }
      ]
    },
    {
      "name": "os_open_url",
      "description": "用默认浏览器打开 http / https / mailto 链接；写操作，只通过 system.open_url 触发。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "url": {
            "type": "string"
          }
        },
        "required": [
          "url"
        ]
      },
      "annotations": {
        "canonicalId": "os.open_url",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "system.open_url"
        ]
      },
      "examples": [
        {
          "args": {
            "url": "example"
          }
        }
      ]
    },
    {
      "name": "os_power_cancel",
      "description": "撤销这台设备上已排期的关机/重启；写操作。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "os.power.cancel",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "os_power_lock",
      "description": "锁屏这台设备；写操作，只通过 system.power 能力触发。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "delaySeconds": {
            "type": "integer"
          }
        }
      },
      "annotations": {
        "canonicalId": "os.power.lock",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "os_power_logout",
      "description": "注销这台设备；写操作，只通过 system.power 能力触发。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "delaySeconds": {
            "type": "integer"
          }
        }
      },
      "annotations": {
        "canonicalId": "os.power.logout",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "os_power_restart",
      "description": "重启这台设备；写操作，只通过 system.power 能力触发。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "delaySeconds": {
            "type": "integer"
          }
        }
      },
      "annotations": {
        "canonicalId": "os.power.restart",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "os_power_shutdown",
      "description": "关机这台设备；写操作，只通过 system.power 能力触发。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "delaySeconds": {
            "type": "integer"
          }
        }
      },
      "annotations": {
        "canonicalId": "os.power.shutdown",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "builtin_dashboard_snapshot",
      "description": "读取千里眼最近一次刷新快照（面板、指标、刷新结果与时间戳）。只读。；可在脚本中通过 app.dashboard.snapshot 调用",
      "input_schema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "builtin.dashboard.snapshot",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "dashboard",
          "snapshot"
        ]
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "builtin_logs_tail",
      "description": "读取这台设备自己的应用运行日志尾部，用于排查执行失败的原因。只读；不读取其他终端或服务器的日志。；可在脚本中通过 app.logs.tail 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "lines": {
            "type": "integer",
            "description": "返回末尾多少行，1~500，默认 80"
          }
        }
      },
      "annotations": {
        "canonicalId": "builtin.logs.tail",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "remote",
          "script"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "logs.tail"
        ],
        "scriptPath": [
          "logs",
          "tail"
        ]
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "builtin_network_public_ip",
      "description": "查询这台设备的公网出口 IP、地区与运营商；需要联网。只读。；可在脚本中通过 app.network.public_ip 调用",
      "input_schema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "builtin.network.public_ip",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "remote",
          "script"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "network.public_ip"
        ],
        "scriptPath": [
          "network",
          "public_ip"
        ]
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "builtin_qr_generate",
      "description": "把文本编码成 PNG 二维码；返回 base64 字节、图像尺寸与模块数。只读，不落盘。；可在脚本中通过 app.qr.generate 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "text": {
            "type": "string",
            "description": "要编码的文本，最长 2000 字"
          },
          "size": {
            "type": "integer",
            "description": "目标边长像素，64~2048，默认 512"
          },
          "ecc": {
            "type": "string",
            "enum": [
              "L",
              "M",
              "Q",
              "H"
            ],
            "description": "纠错级别，默认 M"
          }
        },
        "required": [
          "text"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.qr.generate",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "remote",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "qr",
          "generate"
        ]
      },
      "examples": [
        {
          "args": {
            "text": "https://example.com"
          }
        }
      ]
    },
    {
      "name": "builtin_reminder_ack",
      "description": "确认一条到点提醒或事件通知，标记为已完成；写操作需要确认。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "id": {
            "type": "string",
            "description": "提醒 id"
          }
        },
        "required": [
          "id"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.reminder.ack",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {
            "id": "task:demo"
          }
        }
      ]
    },
    {
      "name": "builtin_reminder_cancel",
      "description": "取消一条尚未完成的提醒；写操作需要确认。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "id": {
            "type": "string",
            "description": "提醒 id"
          }
        },
        "required": [
          "id"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.reminder.cancel",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {
            "id": "task:demo"
          }
        }
      ]
    },
    {
      "name": "builtin_reminder_create",
      "description": "在本机创建一条定时提醒；支持相对时间或 ISO 时间，写操作需要确认。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "message": {
            "type": "string",
            "description": "提醒内容，最多 64 字"
          },
          "in": {
            "type": "string",
            "description": "相对时间，例如「5 分钟后」「十分钟后」「2 天后」"
          },
          "scheduledAt": {
            "type": "string",
            "description": "ISO 8601 绝对时间，例如 2026-12-08T09:30:00"
          },
          "tags": {
            "type": "array",
            "description": "已下线；传入会被拒绝",
            "items": {
              "type": "string"
            }
          },
          "remindDaily": {
            "type": "boolean",
            "description": "是否在提醒日期之前每天提前提醒，默认 false"
          },
          "delivery": {
            "type": "string",
            "enum": [
              "toast",
              "confirm",
              "tray",
              "sound",
              "silent"
            ],
            "description": "单条投递方式；缺省跟随全局默认"
          },
          "runOn": {
            "type": "object",
            "description": "触发范围：{\"scope\":\"all\"} 或 {\"scope\":\"one\",\"deviceId\":\"dev_...\"}；缺省绑定创建它的设备",
            "properties": {
              "scope": {
                "type": "string",
                "enum": [
                  "all",
                  "one"
                ]
              },
              "deviceId": {
                "type": "string"
              }
            },
            "required": [
              "scope"
            ]
          }
        },
        "required": [
          "message"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.reminder.create",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "reminder.create"
        ]
      },
      "examples": [
        {
          "args": {
            "message": "喝水",
            "in": "5 分钟后"
          }
        }
      ]
    },
    {
      "name": "builtin_reminder_list",
      "description": "列出提醒中心里的到点提醒与事件通知，支持按状态、类型和条数过滤。只读。；可在脚本中通过 app.reminder.list 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "status": {
            "type": "string",
            "enum": [
              "pending",
              "done",
              "all"
            ],
            "description": "提醒状态，默认 pending"
          },
          "kind": {
            "type": "string",
            "enum": [
              "timer",
              "notice",
              "condition",
              "all"
            ],
            "description": "提醒类型，默认 all；condition 为条件提醒定义"
          },
          "limit": {
            "type": "integer",
            "description": "返回条数，1~200，默认 50"
          }
        }
      },
      "annotations": {
        "canonicalId": "builtin.reminder.list",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "reminder",
          "list"
        ]
      },
      "examples": [
        {
          "args": {
            "status": "pending"
          }
        }
      ]
    },
    {
      "name": "builtin_tasks_cancel",
      "description": "取消本机正在执行的一次任务运行，记录进入 stopping 后改为 cancelled；只影响本机。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "runId": {
            "type": "string",
            "description": "运行实例 id（与 taskId 二选一）"
          },
          "taskId": {
            "type": "string",
            "description": "任务定义 id（计划任务 / 快捷入口；与 runId 二选一）"
          }
        }
      },
      "annotations": {
        "canonicalId": "builtin.tasks.cancel",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {
            "runId": "1766000000000"
          }
        }
      ]
    },
    {
      "name": "builtin_tasks_disable",
      "description": "停用本机的一条计划任务，保留定义与执行历史；只影响本机，写操作需要确认。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "id": {
            "type": "string",
            "description": "计划任务定义 id"
          }
        },
        "required": [
          "id"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.tasks.disable",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {
            "id": "check_stock"
          }
        }
      ]
    },
    {
      "name": "builtin_tasks_enable",
      "description": "重新启用本机的一条计划任务，按当前时间重算下次触发；只影响本机，写操作需要确认。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "id": {
            "type": "string",
            "description": "计划任务定义 id"
          }
        },
        "required": [
          "id"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.tasks.enable",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {
            "id": "check_stock"
          }
        }
      ]
    },
    {
      "name": "builtin_tasks_records",
      "description": "读取任务中心的执行记录与计划定义，按范围裁剪；返回任务契约 JSON。只读。；可在脚本中通过 app.tasks.records 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "all",
              "running",
              "planned",
              "finished"
            ],
            "description": "查询范围：全部 / 进行中 / 计划中 / 已完成"
          },
          "limit": {
            "type": "integer",
            "description": "返回条数，1~200，默认 50"
          }
        }
      },
      "annotations": {
        "canonicalId": "builtin.tasks.records",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "tasks",
          "records"
        ]
      },
      "examples": [
        {
          "args": {
            "limit": 20
          }
        }
      ]
    },
    {
      "name": "app_invoke",
      "description": "在本机调用一个已注册的外部应用动作；只能传 app + action + args，不能传路径或任意命令行。写操作，需要确认。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "app": {
            "type": "string",
            "enum": [
              "dialog",
              "deskflow",
              "git",
              "opencode",
              "qodercn",
              "rustdesk",
              "traecli",
              "traecli_intl",
              "workbuddy",
              "wrangler"
            ],
            "description": "应用 id，见动作清单"
          },
          "action": {
            "type": "string",
            "enum": [
              "dialog.dispatch",
              "deskflow.client",
              "git.version",
              "git.status",
              "opencode.run",
              "qodercn.run",
              "rustdesk.connect",
              "traecli.run",
              "traecli_intl.run",
              "workbuddy.run",
              "wrangler.whoami",
              "wrangler.deploy"
            ],
            "description": "动作 id，必须属于所选应用"
          },
          "args": {
            "type": "object",
            "description": "按该动作的参数定义填写；无参数时省略"
          }
        },
        "required": [
          "app",
          "action"
        ]
      },
      "annotations": {
        "canonicalId": "app.invoke",
        "tier": "builderEnv",
        "namespace": "app",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {
            "app": "workbuddy",
            "action": "workbuddy.run",
            "args": {
              "instruction": "总结当前工程"
            }
          }
        }
      ]
    },
    {
      "name": "app_launch",
      "description": "启动本机「可启动程序」清单里的程序；只能传 target（id 或名称），不能传路径或命令行。写操作，需要确认。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "target": {
            "type": "string"
          }
        },
        "required": [
          "target"
        ]
      },
      "annotations": {
        "canonicalId": "app.launch",
        "tier": "builderEnv",
        "namespace": "app",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "apps.launch"
        ]
      },
      "examples": [
        {
          "args": {
            "target": "example"
          }
        }
      ]
    },
    {
      "name": "app_open",
      "description": "在本机启动一个已登记且允许启动的应用；只能传 app id，不能传路径或命令行。写操作，需要确认。；写操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "app": {
            "type": "string",
            "enum": [
              "deskflow",
              "qoder_ide",
              "trae_ide",
              "trae_ide_intl",
              "wechat",
              "workbuddy"
            ],
            "description": "要启动的应用 id"
          }
        },
        "required": [
          "app"
        ]
      },
      "annotations": {
        "canonicalId": "app.open",
        "tier": "builderEnv",
        "namespace": "app",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      },
      "examples": [
        {
          "args": {
            "app": "example"
          }
        }
      ]
    },
    {
      "name": "app_status",
      "description": "查询应用目录里已登记应用的安装状态（是否已安装、当前平台是否支持、命中位置）。只读。；可在脚本中通过 app.status 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "app": {
            "type": "string",
            "enum": [
              "deskflow",
              "ffmpeg",
              "git",
              "jadx",
              "jdk21",
              "opencode",
              "qoder_ide",
              "qodercn",
              "rustdesk",
              "trae_ide",
              "trae_ide_intl",
              "traecli",
              "traecli_intl",
              "wechat",
              "workbuddy",
              "wrangler"
            ],
            "description": "应用 id，见应用目录"
          }
        },
        "required": [
          "app"
        ]
      },
      "annotations": {
        "canonicalId": "app.status",
        "tier": "builderEnv",
        "namespace": "app",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "remote",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "status"
        ]
      },
      "examples": [
        {
          "args": {
            "app": "example"
          }
        }
      ]
    },
    {
      "name": "native_accessibility_invoke",
      "description": "对 ref 或 selector 命中的元素执行默认动作（按下/点击）、聚焦或选中。；写操作；需要本机确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "ref": {
            "type": "string",
            "description": "snapshot 返回的元素引用；与 selector 二选一"
          },
          "app": {
            "type": "string",
            "description": "使用 selector 查找时的进程名或窗口标题"
          },
          "selector": {
            "type": "object",
            "description": "按 role / name / automationId / value 查找第一个匹配元素",
            "properties": {
              "name": {
                "type": "string"
              },
              "automationId": {
                "type": "string"
              },
              "role": {
                "type": "string"
              },
              "value": {
                "type": "string"
              }
            }
          },
          "action": {
            "type": "string",
            "enum": [
              "invoke",
              "focus",
              "select"
            ],
            "description": "invoke=按下/点击（默认），focus=聚焦，select=选中"
          }
        }
      },
      "annotations": {
        "canonicalId": "native.accessibility.invoke",
        "tier": "openApi",
        "namespace": "native",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": true,
        "risk": "sensitive",
        "approval": "local",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": true,
        "permissions": [
          "accessibility"
        ]
      },
      "examples": [
        {
          "args": {
            "app": "notepad",
            "selector": {
              "role": "button",
              "name": "保存"
            }
          }
        }
      ]
    },
    {
      "name": "native_accessibility_set_value",
      "description": "给 ref 或 selector 命中的输入框/文本元素写入字符串；不支持时回退聚焦后键入。；写操作；需要本机确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "ref": {
            "type": "string",
            "description": "snapshot 返回的元素引用；与 selector 二选一"
          },
          "app": {
            "type": "string",
            "description": "使用 selector 查找时的进程名或窗口标题"
          },
          "selector": {
            "type": "object",
            "description": "按 role / name / automationId / value 查找第一个匹配元素",
            "properties": {
              "name": {
                "type": "string"
              },
              "automationId": {
                "type": "string"
              },
              "role": {
                "type": "string"
              },
              "value": {
                "type": "string"
              }
            }
          },
          "value": {
            "type": "string",
            "description": "要写入的文本"
          }
        },
        "required": [
          "value"
        ]
      },
      "annotations": {
        "canonicalId": "native.accessibility.set_value",
        "tier": "openApi",
        "namespace": "native",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": true,
        "risk": "sensitive",
        "approval": "local",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": true,
        "permissions": [
          "accessibility"
        ]
      },
      "examples": [
        {
          "args": {
            "app": "notepad",
            "selector": {
              "role": "textfield",
              "name": "搜索"
            },
            "value": "DoBuilder"
          }
        }
      ]
    },
    {
      "name": "native_accessibility_snapshot",
      "description": "读取窗口与控件的角色、名称、AutomationId、值与位置；返回稳定 ref，供 invoke / set_value 使用。；需要本机确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "app": {
            "type": "string",
            "description": "进程名、PID 或窗口标题关键字；省略时读取桌面顶层窗口"
          },
          "maxDepth": {
            "type": "integer",
            "description": "向下遍历的层数，1~12，默认 3",
            "minimum": 1,
            "maximum": 12
          },
          "maxElements": {
            "type": "integer",
            "description": "单次最多遍历/返回的元素数，1~1000，默认 200",
            "minimum": 1,
            "maximum": 1000
          },
          "includeInvisible": {
            "type": "boolean",
            "description": "是否包含不可见（离屏）元素，默认 false；Windows 生效"
          },
          "selector": {
            "type": "object",
            "description": "只返回匹配的元素；省略时返回整棵树",
            "properties": {
              "name": {
                "type": "string"
              },
              "automationId": {
                "type": "string"
              },
              "role": {
                "type": "string"
              },
              "value": {
                "type": "string"
              }
            }
          }
        }
      },
      "annotations": {
        "canonicalId": "native.accessibility.snapshot",
        "tier": "openApi",
        "namespace": "native",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": false,
        "risk": "sensitive",
        "approval": "local",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": true,
        "permissions": [
          "accessibility"
        ]
      },
      "examples": [
        {
          "args": {
            "app": "notepad",
            "maxDepth": 3
          }
        }
      ]
    },
    {
      "name": "native_screen_capture",
      "description": "抓取整个桌面、指定显示器或区域，返回 PNG 字节；需要桌面会话，macOS 还要屏幕录制权限。；需要本机确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "rect": {
            "type": "object",
            "description": "截图区域（像素）：{\"x\":0,\"y\":0,\"width\":800,\"height\":600}；省略时抓整个桌面",
            "properties": {
              "x": {
                "type": "integer",
                "description": "左上角 X"
              },
              "y": {
                "type": "integer",
                "description": "左上角 Y"
              },
              "width": {
                "type": "integer",
                "description": "宽度，必须大于 0"
              },
              "height": {
                "type": "integer",
                "description": "高度，必须大于 0"
              }
            },
            "required": [
              "x",
              "y",
              "width",
              "height"
            ]
          },
          "display": {
            "type": "integer",
            "description": "显示器序号，从 1 开始；省略时是所有显示器拼成的桌面（Linux 暂不支持）"
          },
          "path": {
            "type": "string",
            "description": "保存路径；省略时只返回字节。父目录会自动创建"
          }
        }
      },
      "annotations": {
        "canonicalId": "native.screen.capture",
        "tier": "openApi",
        "namespace": "native",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "sensitive",
        "approval": "local",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": true,
        "permissions": [
          "screen-recording"
        ]
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "native_screen_capture_interactive",
      "description": "在屏幕上拖选一个区域再截图；由 daemon 持有会话，用 cap session status 取回结果。；需要本机确认；有状态：用 cap session start/status/stop 管理，需 daemon",
      "input_schema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "native.screen.capture.interactive",
        "tier": "openApi",
        "namespace": "native",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "macos"
        ],
        "write": false,
        "risk": "sensitive",
        "approval": "local",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": true,
        "requiresDesktopSession": true,
        "permissions": [
          "screen-recording"
        ]
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "sandbox_file_append",
      "description": "在已有沙盒文件末尾追加文本；文件不存在时等价于写入。路径与配额规则同 sandbox.file.write，单文件上限 1 MiB。写操作：CLI 需 --confirmed，脚本需审批令牌；不进远程派发。；写操作；需要本机或服务端确认；可在脚本中通过 app.sandbox.file.append 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件（7 天自动清理，默认）；persist 长期文件（不自动删）"
          },
          "path": {
            "type": "string",
            "description": "相对路径，例如 \"notes/a.txt\"；不能是绝对路径或包含 .."
          },
          "text": {
            "type": "string",
            "description": "要写入/追加的文本"
          }
        },
        "required": [
          "path",
          "text"
        ]
      },
      "annotations": {
        "canonicalId": "sandbox.file.append",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "append"
        ]
      },
      "examples": [
        {
          "args": {
            "path": "example",
            "text": "example"
          }
        }
      ]
    },
    {
      "name": "sandbox_file_delete",
      "description": "删除沙盒文件；文件不存在也算成功（deleted=false）。写操作：CLI 需 --confirmed，脚本需审批令牌；不进远程派发。；写操作；需要本机或服务端确认；可在脚本中通过 app.sandbox.file.delete 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件；persist 长期文件"
          },
          "path": {
            "type": "string",
            "description": "相对路径，例如 \"notes/a.txt\"；不能是绝对路径或包含 .."
          }
        },
        "required": [
          "path"
        ]
      },
      "annotations": {
        "canonicalId": "sandbox.file.delete",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "delete"
        ]
      },
      "examples": [
        {
          "args": {
            "path": "example"
          }
        }
      ]
    },
    {
      "name": "sandbox_file_list",
      "description": "列出沙盒文件（相对路径、字节数、修改时间），最多返回 200 条；可用 prefix 只列某个子目录。只读。；可在脚本中通过 app.sandbox.file.list 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件（7 天自动清理，默认）；persist 长期文件（不自动删）"
          },
          "prefix": {
            "type": "string",
            "description": "可选前缀，例如 \"logs/\"；必须是合法的相对路径"
          }
        }
      },
      "annotations": {
        "canonicalId": "sandbox.file.list",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "list"
        ]
      },
      "examples": [
        {
          "args": {}
        }
      ]
    },
    {
      "name": "sandbox_file_read",
      "description": "读取沙盒文件内容（默认按 UTF-8 解码，可改 base64）。单次最多 1 MiB，超过时截断并返回 truncated=true。只读。；可在脚本中通过 app.sandbox.file.read 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件；persist 长期文件"
          },
          "path": {
            "type": "string",
            "description": "相对路径，例如 \"notes/a.txt\"；不能是绝对路径或包含 .."
          },
          "encoding": {
            "type": "string",
            "enum": [
              "utf8",
              "base64"
            ],
            "description": "文本编码，默认 utf8；证书等二进制小文件用 base64"
          },
          "maxBytes": {
            "type": "integer",
            "description": "单次读取上限，1~1048576，默认 1048576"
          }
        },
        "required": [
          "path"
        ]
      },
      "annotations": {
        "canonicalId": "sandbox.file.read",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "read"
        ]
      },
      "examples": [
        {
          "args": {
            "path": "example"
          }
        }
      ]
    },
    {
      "name": "sandbox_file_stat",
      "description": "查询沙盒文件是否存在、字节数与修改时间。只读。；可在脚本中通过 app.sandbox.file.stat 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件；persist 长期文件"
          },
          "path": {
            "type": "string",
            "description": "相对路径，例如 \"notes/a.txt\"；不能是绝对路径或包含 .."
          }
        },
        "required": [
          "path"
        ]
      },
      "annotations": {
        "canonicalId": "sandbox.file.stat",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "stat"
        ]
      },
      "examples": [
        {
          "args": {
            "path": "example"
          }
        }
      ]
    },
    {
      "name": "sandbox_file_write",
      "description": "把文本写进沙盒文件（默认 temp 作用域，可指定 persist 长期保存）。路径必须是相对路径，固定在 <实例目录>/sandbox 下；单文件上限 1 MiB。写操作：CLI 需 --confirmed，脚本需审批令牌；不进远程派发。；写操作；需要本机或服务端确认；可在脚本中通过 app.sandbox.file.write 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件（7 天自动清理，默认）；persist 长期文件（不自动删）"
          },
          "path": {
            "type": "string",
            "description": "相对路径，例如 \"notes/a.txt\"；不能是绝对路径或包含 .."
          },
          "text": {
            "type": "string",
            "description": "要写入/追加的文本"
          }
        },
        "required": [
          "path",
          "text"
        ]
      },
      "annotations": {
        "canonicalId": "sandbox.file.write",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "write"
        ]
      },
      "examples": [
        {
          "args": {
            "path": "example",
            "text": "example"
          }
        }
      ]
    }
  ],
  "unavailable": []
}
```

</details>

<details><summary>MCP tools JSON</summary>

```json
{
  "tools": [
    {
      "name": "os_clipboard_read",
      "description": "读取本机剪贴板文本（最多 20000 字）；属于本机隐私数据，不对脚本开放。",
      "inputSchema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "os.clipboard.read",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "sensitive",
        "approval": "none",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "system.clipboard.read"
        ]
      }
    },
    {
      "name": "os_clipboard_write",
      "description": "把文本写入本机剪贴板；写操作，只通过 system.clipboard.write 触发。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "text": {
            "type": "string"
          }
        },
        "required": [
          "text"
        ]
      },
      "annotations": {
        "canonicalId": "os.clipboard.write",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "system.clipboard.write"
        ]
      }
    },
    {
      "name": "os_info",
      "description": "读取主机名、平台与非回环 IPv4 地址。只读，可在运行时脚本里调用。；可在脚本中通过 app.os.info 调用",
      "inputSchema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "os.info",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "remote",
          "ui",
          "script"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "device.info"
        ],
        "scriptPath": [
          "os",
          "info"
        ]
      }
    },
    {
      "name": "os_input_type",
      "description": "把文本键入当前前台窗口；写操作，只通过 system.input 触发。（macOS 需要辅助功能权限）；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "text": {
            "type": "string"
          },
          "submit": {
            "type": "boolean"
          }
        },
        "required": [
          "text"
        ]
      },
      "annotations": {
        "canonicalId": "os.input.type",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "system.input"
        ]
      }
    },
    {
      "name": "os_notify",
      "description": "在本机弹一条系统通知；只通过 notify 能力触发。",
      "inputSchema": {
        "type": "object",
        "properties": {
          "message": {
            "type": "string"
          },
          "title": {
            "type": "string"
          }
        },
        "required": [
          "message"
        ]
      },
      "annotations": {
        "canonicalId": "os.notify",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "linux",
          "macos"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "notify"
        ]
      }
    },
    {
      "name": "os_open_url",
      "description": "用默认浏览器打开 http / https / mailto 链接；写操作，只通过 system.open_url 触发。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "url": {
            "type": "string"
          }
        },
        "required": [
          "url"
        ]
      },
      "annotations": {
        "canonicalId": "os.open_url",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "system.open_url"
        ]
      }
    },
    {
      "name": "os_power_cancel",
      "description": "撤销这台设备上已排期的关机/重启；写操作。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "os.power.cancel",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "os_power_lock",
      "description": "锁屏这台设备；写操作，只通过 system.power 能力触发。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "delaySeconds": {
            "type": "integer"
          }
        }
      },
      "annotations": {
        "canonicalId": "os.power.lock",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "os_power_logout",
      "description": "注销这台设备；写操作，只通过 system.power 能力触发。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "delaySeconds": {
            "type": "integer"
          }
        }
      },
      "annotations": {
        "canonicalId": "os.power.logout",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "os_power_restart",
      "description": "重启这台设备；写操作，只通过 system.power 能力触发。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "delaySeconds": {
            "type": "integer"
          }
        }
      },
      "annotations": {
        "canonicalId": "os.power.restart",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "os_power_shutdown",
      "description": "关机这台设备；写操作，只通过 system.power 能力触发。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "delaySeconds": {
            "type": "integer"
          }
        }
      },
      "annotations": {
        "canonicalId": "os.power.shutdown",
        "tier": "systemApi",
        "namespace": "os",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "builtin_dashboard_snapshot",
      "description": "读取千里眼最近一次刷新快照（面板、指标、刷新结果与时间戳）。只读。；可在脚本中通过 app.dashboard.snapshot 调用",
      "inputSchema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "builtin.dashboard.snapshot",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "dashboard",
          "snapshot"
        ]
      }
    },
    {
      "name": "builtin_logs_tail",
      "description": "读取这台设备自己的应用运行日志尾部，用于排查执行失败的原因。只读；不读取其他终端或服务器的日志。；可在脚本中通过 app.logs.tail 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "lines": {
            "type": "integer",
            "description": "返回末尾多少行，1~500，默认 80"
          }
        }
      },
      "annotations": {
        "canonicalId": "builtin.logs.tail",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "remote",
          "script"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "logs.tail"
        ],
        "scriptPath": [
          "logs",
          "tail"
        ]
      }
    },
    {
      "name": "builtin_network_public_ip",
      "description": "查询这台设备的公网出口 IP、地区与运营商；需要联网。只读。；可在脚本中通过 app.network.public_ip 调用",
      "inputSchema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "builtin.network.public_ip",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "remote",
          "script"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "network.public_ip"
        ],
        "scriptPath": [
          "network",
          "public_ip"
        ]
      }
    },
    {
      "name": "builtin_qr_generate",
      "description": "把文本编码成 PNG 二维码；返回 base64 字节、图像尺寸与模块数。只读，不落盘。；可在脚本中通过 app.qr.generate 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "text": {
            "type": "string",
            "description": "要编码的文本，最长 2000 字"
          },
          "size": {
            "type": "integer",
            "description": "目标边长像素，64~2048，默认 512"
          },
          "ecc": {
            "type": "string",
            "enum": [
              "L",
              "M",
              "Q",
              "H"
            ],
            "description": "纠错级别，默认 M"
          }
        },
        "required": [
          "text"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.qr.generate",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "remote",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "qr",
          "generate"
        ]
      }
    },
    {
      "name": "builtin_reminder_ack",
      "description": "确认一条到点提醒或事件通知，标记为已完成；写操作需要确认。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "id": {
            "type": "string",
            "description": "提醒 id"
          }
        },
        "required": [
          "id"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.reminder.ack",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "builtin_reminder_cancel",
      "description": "取消一条尚未完成的提醒；写操作需要确认。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "id": {
            "type": "string",
            "description": "提醒 id"
          }
        },
        "required": [
          "id"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.reminder.cancel",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "builtin_reminder_create",
      "description": "在本机创建一条定时提醒；支持相对时间或 ISO 时间，写操作需要确认。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "message": {
            "type": "string",
            "description": "提醒内容，最多 64 字"
          },
          "in": {
            "type": "string",
            "description": "相对时间，例如「5 分钟后」「十分钟后」「2 天后」"
          },
          "scheduledAt": {
            "type": "string",
            "description": "ISO 8601 绝对时间，例如 2026-12-08T09:30:00"
          },
          "tags": {
            "type": "array",
            "description": "已下线；传入会被拒绝",
            "items": {
              "type": "string"
            }
          },
          "remindDaily": {
            "type": "boolean",
            "description": "是否在提醒日期之前每天提前提醒，默认 false"
          },
          "delivery": {
            "type": "string",
            "enum": [
              "toast",
              "confirm",
              "tray",
              "sound",
              "silent"
            ],
            "description": "单条投递方式；缺省跟随全局默认"
          },
          "runOn": {
            "type": "object",
            "description": "触发范围：{\"scope\":\"all\"} 或 {\"scope\":\"one\",\"deviceId\":\"dev_...\"}；缺省绑定创建它的设备",
            "properties": {
              "scope": {
                "type": "string",
                "enum": [
                  "all",
                  "one"
                ]
              },
              "deviceId": {
                "type": "string"
              }
            },
            "required": [
              "scope"
            ]
          }
        },
        "required": [
          "message"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.reminder.create",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "reminder.create"
        ]
      }
    },
    {
      "name": "builtin_reminder_list",
      "description": "列出提醒中心里的到点提醒与事件通知，支持按状态、类型和条数过滤。只读。；可在脚本中通过 app.reminder.list 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "status": {
            "type": "string",
            "enum": [
              "pending",
              "done",
              "all"
            ],
            "description": "提醒状态，默认 pending"
          },
          "kind": {
            "type": "string",
            "enum": [
              "timer",
              "notice",
              "condition",
              "all"
            ],
            "description": "提醒类型，默认 all；condition 为条件提醒定义"
          },
          "limit": {
            "type": "integer",
            "description": "返回条数，1~200，默认 50"
          }
        }
      },
      "annotations": {
        "canonicalId": "builtin.reminder.list",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "reminder",
          "list"
        ]
      }
    },
    {
      "name": "builtin_tasks_cancel",
      "description": "取消本机正在执行的一次任务运行，记录进入 stopping 后改为 cancelled；只影响本机。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "runId": {
            "type": "string",
            "description": "运行实例 id（与 taskId 二选一）"
          },
          "taskId": {
            "type": "string",
            "description": "任务定义 id（计划任务 / 快捷入口；与 runId 二选一）"
          }
        }
      },
      "annotations": {
        "canonicalId": "builtin.tasks.cancel",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "builtin_tasks_disable",
      "description": "停用本机的一条计划任务，保留定义与执行历史；只影响本机，写操作需要确认。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "id": {
            "type": "string",
            "description": "计划任务定义 id"
          }
        },
        "required": [
          "id"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.tasks.disable",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "builtin_tasks_enable",
      "description": "重新启用本机的一条计划任务，按当前时间重算下次触发；只影响本机，写操作需要确认。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "id": {
            "type": "string",
            "description": "计划任务定义 id"
          }
        },
        "required": [
          "id"
        ]
      },
      "annotations": {
        "canonicalId": "builtin.tasks.enable",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "builtin_tasks_records",
      "description": "读取任务中心的执行记录与计划定义，按范围裁剪；返回任务契约 JSON。只读。；可在脚本中通过 app.tasks.records 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "all",
              "running",
              "planned",
              "finished"
            ],
            "description": "查询范围：全部 / 进行中 / 计划中 / 已完成"
          },
          "limit": {
            "type": "integer",
            "description": "返回条数，1~200，默认 50"
          }
        }
      },
      "annotations": {
        "canonicalId": "builtin.tasks.records",
        "tier": "builderEnv",
        "namespace": "builtin",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "tasks",
          "records"
        ]
      }
    },
    {
      "name": "app_invoke",
      "description": "在本机调用一个已注册的外部应用动作；只能传 app + action + args，不能传路径或任意命令行。写操作，需要确认。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "app": {
            "type": "string",
            "enum": [
              "dialog",
              "deskflow",
              "git",
              "opencode",
              "qodercn",
              "rustdesk",
              "traecli",
              "traecli_intl",
              "workbuddy",
              "wrangler"
            ],
            "description": "应用 id，见动作清单"
          },
          "action": {
            "type": "string",
            "enum": [
              "dialog.dispatch",
              "deskflow.client",
              "git.version",
              "git.status",
              "opencode.run",
              "qodercn.run",
              "rustdesk.connect",
              "traecli.run",
              "traecli_intl.run",
              "workbuddy.run",
              "wrangler.whoami",
              "wrangler.deploy"
            ],
            "description": "动作 id，必须属于所选应用"
          },
          "args": {
            "type": "object",
            "description": "按该动作的参数定义填写；无参数时省略"
          }
        },
        "required": [
          "app",
          "action"
        ]
      },
      "annotations": {
        "canonicalId": "app.invoke",
        "tier": "builderEnv",
        "namespace": "app",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "app_launch",
      "description": "启动本机「可启动程序」清单里的程序；只能传 target（id 或名称），不能传路径或命令行。写操作，需要确认。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "target": {
            "type": "string"
          }
        },
        "required": [
          "target"
        ]
      },
      "annotations": {
        "canonicalId": "app.launch",
        "tier": "builderEnv",
        "namespace": "app",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "apps.launch"
        ]
      }
    },
    {
      "name": "app_open",
      "description": "在本机启动一个已登记且允许启动的应用；只能传 app id，不能传路径或命令行。写操作，需要确认。；写操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "app": {
            "type": "string",
            "enum": [
              "deskflow",
              "qoder_ide",
              "trae_ide",
              "trae_ide_intl",
              "wechat",
              "workbuddy"
            ],
            "description": "要启动的应用 id"
          }
        },
        "required": [
          "app"
        ]
      },
      "annotations": {
        "canonicalId": "app.open",
        "tier": "builderEnv",
        "namespace": "app",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": []
      }
    },
    {
      "name": "app_status",
      "description": "查询应用目录里已登记应用的安装状态（是否已安装、当前平台是否支持、命中位置）。只读。；可在脚本中通过 app.status 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "app": {
            "type": "string",
            "enum": [
              "deskflow",
              "ffmpeg",
              "git",
              "jadx",
              "jdk21",
              "opencode",
              "qoder_ide",
              "qodercn",
              "rustdesk",
              "trae_ide",
              "trae_ide_intl",
              "traecli",
              "traecli_intl",
              "wechat",
              "workbuddy",
              "wrangler"
            ],
            "description": "应用 id，见应用目录"
          }
        },
        "required": [
          "app"
        ]
      },
      "annotations": {
        "canonicalId": "app.status",
        "tier": "builderEnv",
        "namespace": "app",
        "trust": "firstParty",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "remote",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "status"
        ]
      }
    },
    {
      "name": "native_accessibility_invoke",
      "description": "对 ref 或 selector 命中的元素执行默认动作（按下/点击）、聚焦或选中。；写操作；需要本机确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "ref": {
            "type": "string",
            "description": "snapshot 返回的元素引用；与 selector 二选一"
          },
          "app": {
            "type": "string",
            "description": "使用 selector 查找时的进程名或窗口标题"
          },
          "selector": {
            "type": "object",
            "description": "按 role / name / automationId / value 查找第一个匹配元素",
            "properties": {
              "name": {
                "type": "string"
              },
              "automationId": {
                "type": "string"
              },
              "role": {
                "type": "string"
              },
              "value": {
                "type": "string"
              }
            }
          },
          "action": {
            "type": "string",
            "enum": [
              "invoke",
              "focus",
              "select"
            ],
            "description": "invoke=按下/点击（默认），focus=聚焦，select=选中"
          }
        }
      },
      "annotations": {
        "canonicalId": "native.accessibility.invoke",
        "tier": "openApi",
        "namespace": "native",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": true,
        "risk": "sensitive",
        "approval": "local",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": true,
        "permissions": [
          "accessibility"
        ]
      }
    },
    {
      "name": "native_accessibility_set_value",
      "description": "给 ref 或 selector 命中的输入框/文本元素写入字符串；不支持时回退聚焦后键入。；写操作；需要本机确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "ref": {
            "type": "string",
            "description": "snapshot 返回的元素引用；与 selector 二选一"
          },
          "app": {
            "type": "string",
            "description": "使用 selector 查找时的进程名或窗口标题"
          },
          "selector": {
            "type": "object",
            "description": "按 role / name / automationId / value 查找第一个匹配元素",
            "properties": {
              "name": {
                "type": "string"
              },
              "automationId": {
                "type": "string"
              },
              "role": {
                "type": "string"
              },
              "value": {
                "type": "string"
              }
            }
          },
          "value": {
            "type": "string",
            "description": "要写入的文本"
          }
        },
        "required": [
          "value"
        ]
      },
      "annotations": {
        "canonicalId": "native.accessibility.set_value",
        "tier": "openApi",
        "namespace": "native",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": true,
        "risk": "sensitive",
        "approval": "local",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": true,
        "permissions": [
          "accessibility"
        ]
      }
    },
    {
      "name": "native_accessibility_snapshot",
      "description": "读取窗口与控件的角色、名称、AutomationId、值与位置；返回稳定 ref，供 invoke / set_value 使用。；需要本机确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "app": {
            "type": "string",
            "description": "进程名、PID 或窗口标题关键字；省略时读取桌面顶层窗口"
          },
          "maxDepth": {
            "type": "integer",
            "description": "向下遍历的层数，1~12，默认 3",
            "minimum": 1,
            "maximum": 12
          },
          "maxElements": {
            "type": "integer",
            "description": "单次最多遍历/返回的元素数，1~1000，默认 200",
            "minimum": 1,
            "maximum": 1000
          },
          "includeInvisible": {
            "type": "boolean",
            "description": "是否包含不可见（离屏）元素，默认 false；Windows 生效"
          },
          "selector": {
            "type": "object",
            "description": "只返回匹配的元素；省略时返回整棵树",
            "properties": {
              "name": {
                "type": "string"
              },
              "automationId": {
                "type": "string"
              },
              "role": {
                "type": "string"
              },
              "value": {
                "type": "string"
              }
            }
          }
        }
      },
      "annotations": {
        "canonicalId": "native.accessibility.snapshot",
        "tier": "openApi",
        "namespace": "native",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos"
        ],
        "write": false,
        "risk": "sensitive",
        "approval": "local",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": true,
        "permissions": [
          "accessibility"
        ]
      }
    },
    {
      "name": "native_screen_capture",
      "description": "抓取整个桌面、指定显示器或区域，返回 PNG 字节；需要桌面会话，macOS 还要屏幕录制权限。；需要本机确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "rect": {
            "type": "object",
            "description": "截图区域（像素）：{\"x\":0,\"y\":0,\"width\":800,\"height\":600}；省略时抓整个桌面",
            "properties": {
              "x": {
                "type": "integer",
                "description": "左上角 X"
              },
              "y": {
                "type": "integer",
                "description": "左上角 Y"
              },
              "width": {
                "type": "integer",
                "description": "宽度，必须大于 0"
              },
              "height": {
                "type": "integer",
                "description": "高度，必须大于 0"
              }
            },
            "required": [
              "x",
              "y",
              "width",
              "height"
            ]
          },
          "display": {
            "type": "integer",
            "description": "显示器序号，从 1 开始；省略时是所有显示器拼成的桌面（Linux 暂不支持）"
          },
          "path": {
            "type": "string",
            "description": "保存路径；省略时只返回字节。父目录会自动创建"
          }
        }
      },
      "annotations": {
        "canonicalId": "native.screen.capture",
        "tier": "openApi",
        "namespace": "native",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "windows",
          "macos",
          "linux"
        ],
        "write": false,
        "risk": "sensitive",
        "approval": "local",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": true,
        "permissions": [
          "screen-recording"
        ]
      }
    },
    {
      "name": "native_screen_capture_interactive",
      "description": "在屏幕上拖选一个区域再截图；由 daemon 持有会话，用 cap session status 取回结果。；需要本机确认；有状态：用 cap session start/status/stop 管理，需 daemon",
      "inputSchema": {
        "type": "object",
        "properties": {}
      },
      "annotations": {
        "canonicalId": "native.screen.capture.interactive",
        "tier": "openApi",
        "namespace": "native",
        "trust": "system",
        "hostRoles": [],
        "platforms": [
          "macos"
        ],
        "write": false,
        "risk": "sensitive",
        "approval": "local",
        "exposures": [
          "cli",
          "remote",
          "ui"
        ],
        "scriptable": false,
        "stateful": true,
        "requiresDesktopSession": true,
        "permissions": [
          "screen-recording"
        ]
      }
    },
    {
      "name": "sandbox_file_append",
      "description": "在已有沙盒文件末尾追加文本；文件不存在时等价于写入。路径与配额规则同 sandbox.file.write，单文件上限 1 MiB。写操作：CLI 需 --confirmed，脚本需审批令牌；不进远程派发。；写操作；需要本机或服务端确认；可在脚本中通过 app.sandbox.file.append 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件（7 天自动清理，默认）；persist 长期文件（不自动删）"
          },
          "path": {
            "type": "string",
            "description": "相对路径，例如 \"notes/a.txt\"；不能是绝对路径或包含 .."
          },
          "text": {
            "type": "string",
            "description": "要写入/追加的文本"
          }
        },
        "required": [
          "path",
          "text"
        ]
      },
      "annotations": {
        "canonicalId": "sandbox.file.append",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "append"
        ]
      }
    },
    {
      "name": "sandbox_file_delete",
      "description": "删除沙盒文件；文件不存在也算成功（deleted=false）。写操作：CLI 需 --confirmed，脚本需审批令牌；不进远程派发。；写操作；需要本机或服务端确认；可在脚本中通过 app.sandbox.file.delete 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件；persist 长期文件"
          },
          "path": {
            "type": "string",
            "description": "相对路径，例如 \"notes/a.txt\"；不能是绝对路径或包含 .."
          }
        },
        "required": [
          "path"
        ]
      },
      "annotations": {
        "canonicalId": "sandbox.file.delete",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "delete"
        ]
      }
    },
    {
      "name": "sandbox_file_list",
      "description": "列出沙盒文件（相对路径、字节数、修改时间），最多返回 200 条；可用 prefix 只列某个子目录。只读。；可在脚本中通过 app.sandbox.file.list 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件（7 天自动清理，默认）；persist 长期文件（不自动删）"
          },
          "prefix": {
            "type": "string",
            "description": "可选前缀，例如 \"logs/\"；必须是合法的相对路径"
          }
        }
      },
      "annotations": {
        "canonicalId": "sandbox.file.list",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "list"
        ]
      }
    },
    {
      "name": "sandbox_file_read",
      "description": "读取沙盒文件内容（默认按 UTF-8 解码，可改 base64）。单次最多 1 MiB，超过时截断并返回 truncated=true。只读。；可在脚本中通过 app.sandbox.file.read 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件；persist 长期文件"
          },
          "path": {
            "type": "string",
            "description": "相对路径，例如 \"notes/a.txt\"；不能是绝对路径或包含 .."
          },
          "encoding": {
            "type": "string",
            "enum": [
              "utf8",
              "base64"
            ],
            "description": "文本编码，默认 utf8；证书等二进制小文件用 base64"
          },
          "maxBytes": {
            "type": "integer",
            "description": "单次读取上限，1~1048576，默认 1048576"
          }
        },
        "required": [
          "path"
        ]
      },
      "annotations": {
        "canonicalId": "sandbox.file.read",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "read"
        ]
      }
    },
    {
      "name": "sandbox_file_stat",
      "description": "查询沙盒文件是否存在、字节数与修改时间。只读。；可在脚本中通过 app.sandbox.file.stat 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件；persist 长期文件"
          },
          "path": {
            "type": "string",
            "description": "相对路径，例如 \"notes/a.txt\"；不能是绝对路径或包含 .."
          }
        },
        "required": [
          "path"
        ]
      },
      "annotations": {
        "canonicalId": "sandbox.file.stat",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": false,
        "risk": "standard",
        "approval": "none",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "stat"
        ]
      }
    },
    {
      "name": "sandbox_file_write",
      "description": "把文本写进沙盒文件（默认 temp 作用域，可指定 persist 长期保存）。路径必须是相对路径，固定在 <实例目录>/sandbox 下；单文件上限 1 MiB。写操作：CLI 需 --confirmed，脚本需审批令牌；不进远程派发。；写操作；需要本机或服务端确认；可在脚本中通过 app.sandbox.file.write 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "scope": {
            "type": "string",
            "enum": [
              "temp",
              "persist"
            ],
            "description": "temp 临时文件（7 天自动清理，默认）；persist 长期文件（不自动删）"
          },
          "path": {
            "type": "string",
            "description": "相对路径，例如 \"notes/a.txt\"；不能是绝对路径或包含 .."
          },
          "text": {
            "type": "string",
            "description": "要写入/追加的文本"
          }
        },
        "required": [
          "path",
          "text"
        ]
      },
      "annotations": {
        "canonicalId": "sandbox.file.write",
        "tier": "openApi",
        "namespace": "sandbox",
        "trust": "system",
        "hostRoles": [],
        "platforms": [],
        "write": true,
        "risk": "standard",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "script",
          "ui"
        ],
        "scriptable": true,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "scriptPath": [
          "sandbox",
          "file",
          "write"
        ]
      }
    }
  ]
}
```

</details>
