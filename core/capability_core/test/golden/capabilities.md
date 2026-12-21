# DoBuilder 能力文档

> 本文档由能力描述符生成，请勿手工编辑；用 `dobuilder-agent cap docs` 重新生成。

## 终端信息

- 平台：macos
- 模式：daemon
- 终端名：办公室 Mac
- Agent 构建标签：0.1.0+abc1234.20261214
- 生成时间：未写入（校验模式）

## 能力矩阵

| 命名空间 | 能力数 | 可用 | cli | script | remote | ui |
|---|---|---|---|---|---|---|
| 系统（os.*） | 2 | 2 | 2 | 1 | 2 | 0 |
| 内置（builtin.*） | 1 | 1 | 1 | 1 | 1 | 1 |
| 原生（native.*） | 1 | 0 | 1 | 0 | 0 | 1 |

## 系统（os.*）

### os.info — 主机信息

读取主机名、平台、CPU 数量、内存与磁盘容量，以及非回环 IPv4 地址。只读。

读取本机基础信息，不执行命令、不读取进程命令行。脚本可通过 app.os.info() 调用。

- 别名：device.info
- 脚本入口：`app.os.info`
- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard
- 信任：system
- 审批：无需确认
- 暴露：cli / script / remote
- 可用性：✅ 可用

错误码：`failed`

示例：

**读取主机信息**

```bash
dobuilder-agent cap invoke os.info
```

```js
const info = await app.os.info()
```

### os.power.shutdown — 关机

安排这台设备在指定延迟后关机；Windows/Linux 可用 cancel 撤销，macOS 不可撤销。

调用系统关机命令。延迟 5~600 秒，默认 5 秒；执行前必须由本机或服务端确认。

- 别名：system.power
- 分类：系统 API
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：destructive；写操作
- 信任：system
- 审批：本机或服务端确认
- 暴露：cli / remote
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| action | string（shutdown / restart / lock / logout / cancel） | 是 | 要执行的电源动作 |
| delaySeconds | integer | 否 | 5~600，默认 5 |

错误码：`unsupported_platform`、`denied`、`failed`

示例：

**5 秒后关机**

```bash
dobuilder-agent cap invoke os.power.shutdown --args '{"action":"shutdown","delaySeconds":60}' --confirmed
```

## 内置（builtin.*）

### builtin.qr.generate — 生成二维码

把文本编码成 PNG 二维码；返回字节或写入指定路径。

纯 Dart 生成二维码，Flutter 页面只负责预览与保存。

- 脚本入口：`app.qr.generate`
- 分类：环境能力
- 适用端：主终端 / 分身
- 平台：全部
- 风险：standard
- 信任：firstParty
- 审批：无需确认
- 暴露：cli / script / remote / ui
- 可用性：✅ 可用

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| size | integer | 否 | 像素边长，默认 512 |
| text | string | 是 | 要编码的文本 |

错误码：`invalid_arguments`、`failed`

示例：

**生成 512px 二维码**

```bash
dobuilder-agent cap invoke builtin.qr.generate --args '{"text":"https://example.com"}'
```

## 原生（native.*）

### native.screen.capture — 截屏

抓取整个桌面；需要屏幕录制权限与桌面会话。

Windows 用 GDI，macOS 用 screencapture，Linux 用 grim。Flutter 的选区浮层是另一个 ui 会话。

- 分类：开放调用
- 适用端：主终端 / 分身
- 平台：windows / macos / linux
- 风险：standard
- 信任：system
- 审批：无需确认
- 暴露：cli / ui
- 权限：screen-recording
- 需要桌面会话
- 可用性：⛔ 不可用（permission_missing） —— 在系统设置里授予权限：屏幕录制（macOS：隐私与安全性 → 屏幕录制）

| 参数 | 类型 | 必填 | 说明 |
|---|---|---|---|
| path | string | 否 | 保存路径，省略时返回字节 |

错误码：`permission_missing`、`no_desktop_session`、`failed`

示例：

**截取全屏**

```bash
dobuilder-agent cap invoke native.screen.capture
```

## 会话与有状态能力

当前终端没有有状态能力。

## 原生能力与权限

原生能力依赖系统 API 或桌面会话，换一台终端不一定可用。

| 能力 | 平台 | 权限 | 桌面会话 | 可用性 |
|---|---|---|---|---|
| native.screen.capture | windows / macos / linux | screen-recording | 需要 | ⛔ 不可用（permission_missing） |

- 屏幕录制权限（macOS）：系统设置 → 隐私与安全性 → 屏幕录制里勾选 DoBuilder Agent，改完要重启进程才生效。
- 无桌面会话：SSH / 无头 Linux 上没有 `DISPLAY` 或 `WAYLAND_DISPLAY`，需要在已登录的图形会话里运行 daemon。
- `native.*` 的 `remote` 暴露面默认关闭，需要在终端策略里显式放开。

## 不可用能力

| 能力 | 原因 | 修复建议 |
|---|---|---|
| native.screen.capture | permission_missing | 在系统设置里授予权限：屏幕录制（macOS：隐私与安全性 → 屏幕录制） |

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
    "catalogVersion": "8351a9e8d3535e18",
    "label": "办公室 Mac",
    "platform": "macos",
    "agentVersion": "0.1.0+abc1234.20261214",
    "mode": "daemon"
  },
  "tools": [
    {
      "name": "os_info",
      "description": "读取主机名、平台、CPU 数量、内存与磁盘容量，以及非回环 IPv4 地址。只读。；可在脚本中通过 app.os.info 调用",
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
          "remote"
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
      "name": "os_power_shutdown",
      "description": "安排这台设备在指定延迟后关机；Windows/Linux 可用 cancel 撤销，macOS 不可撤销。；写操作；破坏性操作；需要本机或服务端确认",
      "input_schema": {
        "type": "object",
        "properties": {
          "action": {
            "type": "string",
            "enum": [
              "shutdown",
              "restart",
              "lock",
              "logout",
              "cancel"
            ],
            "description": "要执行的电源动作"
          },
          "delaySeconds": {
            "type": "integer",
            "description": "5~600，默认 5"
          }
        },
        "required": [
          "action"
        ]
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
        "risk": "destructive",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "system.power"
        ]
      },
      "examples": [
        {
          "args": {
            "action": "shutdown",
            "delaySeconds": 60
          }
        }
      ]
    },
    {
      "name": "builtin_qr_generate",
      "description": "把文本编码成 PNG 二维码；返回字节或写入指定路径。；可在脚本中通过 app.qr.generate 调用",
      "input_schema": {
        "type": "object",
        "properties": {
          "text": {
            "type": "string",
            "description": "要编码的文本"
          },
          "size": {
            "type": "integer",
            "description": "像素边长，默认 512"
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
        "platforms": [],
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
    }
  ],
  "unavailable": [
    {
      "id": "native.screen.capture",
      "available": false,
      "reason": "permission_missing",
      "hint": "在系统设置里授予权限：屏幕录制（macOS：隐私与安全性 → 屏幕录制）"
    }
  ]
}
```

</details>

<details><summary>MCP tools JSON</summary>

```json
{
  "tools": [
    {
      "name": "os_info",
      "description": "读取主机名、平台、CPU 数量、内存与磁盘容量，以及非回环 IPv4 地址。只读。；可在脚本中通过 app.os.info 调用",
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
          "remote"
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
      "name": "os_power_shutdown",
      "description": "安排这台设备在指定延迟后关机；Windows/Linux 可用 cancel 撤销，macOS 不可撤销。；写操作；破坏性操作；需要本机或服务端确认",
      "inputSchema": {
        "type": "object",
        "properties": {
          "action": {
            "type": "string",
            "enum": [
              "shutdown",
              "restart",
              "lock",
              "logout",
              "cancel"
            ],
            "description": "要执行的电源动作"
          },
          "delaySeconds": {
            "type": "integer",
            "description": "5~600，默认 5"
          }
        },
        "required": [
          "action"
        ]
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
        "risk": "destructive",
        "approval": "localOrServer",
        "exposures": [
          "cli",
          "remote"
        ],
        "scriptable": false,
        "stateful": false,
        "requiresDesktopSession": false,
        "permissions": [],
        "aliases": [
          "system.power"
        ]
      }
    },
    {
      "name": "builtin_qr_generate",
      "description": "把文本编码成 PNG 二维码；返回字节或写入指定路径。；可在脚本中通过 app.qr.generate 调用",
      "inputSchema": {
        "type": "object",
        "properties": {
          "text": {
            "type": "string",
            "description": "要编码的文本"
          },
          "size": {
            "type": "integer",
            "description": "像素边长，默认 512"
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
        "platforms": [],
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
    }
  ]
}
```

</details>
