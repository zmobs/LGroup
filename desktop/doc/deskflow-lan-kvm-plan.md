# 局域网键鼠共享（Deskflow）落地设计

> 状态：**2026-12-24 简化收敛版已实施**；下方 P1–P3 为历史设计与实施记录，
> 凡与「当前最终形态」冲突的内容均已作废。
> 适用范围：桌面主终端 + 所有分身形态（macOS / Linux / Windows 无头分身）
> 相关：[lan-direct-connect.md](./lan-direct-connect.md)（同局域网假设与防火墙口径）、
> [agent-host-api.md](./agent-host-api.md)（worker 宿主动作）、
> [terminal-management.md](./terminal-management.md)（终端/分身模型）

## 0. 当前最终形态（2026-12-24）

**唯一入口：主终端「分身 → 分身网格」中每张分身卡片上的「被控」复选框。勾选即生效，取消即停止。**

- 勾选时按勾选顺序自动分配屏幕方位（右 / 上 / 左 / 下，最多 4 台），写
  `<数据目录>/deskflow/server.conf`、`server-links.conf`，拉起本机 `deskflow-core server`，
  并把 `remoteHost / slotId / enabled` 派给该分身拉起/停止 `deskflow-core client`。
- 勾选状态按 slotId 持久化在 `<数据目录>/deskflow/controlled.json`；主端重启、名额变化或云端重连后
  自动与本机 server、分身 client 对齐，失效勾选（离线、停用、未装 Deskflow、无局域网 IP）会自动清除。
- **前置条件（勾选当场拦截并报错，不允许开启）**：主端本机已安装 `deskflow-core`；
  该分身的应用快照明确上报 `deskflow` 已安装；分身在线且上报局域网 IP。
- 已彻底下线的旧入口与概念：页头「键鼠共享」按钮与独立弹窗
  （`terminal_deskflow_panel.dart`）、操作菜单「Deskflow 主控 / Deskflow 被控」、
  「注册信息」里的 `deskflow.host`、分身 daemon 控制台「允许主端键鼠接管本机」开关
  与 `deskflowAllow` 配置、`deskflow.client` 能力门控、`deskflow.server` / `deskflow.status`
  调用契约。授权由主终端的复选框单点决定，分身不再需要二次确认。
- 网络、配置与 TCP 24800 端口口径沿用下文 §3、§7、§8、§14；`tlsEnabled=false` 原因不变。

## 1. 一句话

> **主终端按需当 Deskflow server，分身当 client；每台分身一个「允许被接管」开关，一次控一台，用屏幕边缘或热键切换。**

## 2. 已确认的产品形态

| 项 | 决定 |
| --- | --- |
| 主终端 server | **默认关**，终端页手动开启；关闭即停进程 |
| 分身 client | 每台一个「允许主端键鼠接管本机」开关，默认关 |
| 多分身 | 都接入后**一次只控一台**，用屏幕边缘 / 热键切换，不是按键广播 |
| 网络 | 仅**同局域网 / VPN**、双向可达（TCP 24800）；跨 NAT 不支持 |
| 配置 | LGroup 用独立 `-s` 配置文件，**不改用户自己的 Deskflow GUI 配置** |

## 3. 可行性实测（2026-12-23，本机 Deskflow 1.27.0）

| 结论 | 证据 |
| --- | --- |
| `deskflow-core` 只认 `server\|client` + `-s/--settings` | `deskflow-core --help`：无位置参数 / 无地址参数 |
| 1.27 **不支持** `client <IP>` | 实测 `deskflow-core client 127.0.0.1` → `No server addresses configured` |
| 分身侧可**纯配置**驱动，无需 GUI | 写 `[client] remoteHost=127.0.0.1` + `client -s <conf>` → `configured 1 server address(es)` / `started client` |
| 默认配置路径（本机） | `%APPDATA%\Deskflow\Deskflow.conf`（首次运行自动生成 `[core] computerName`） |
| 屏幕名可固定 | `[core] computerName=<name>` 可自定义，供服务端 `links` 引用 |
| server 用配置文件启动 | 官方文档：`deskflow-core server -s <settingsFile>` |

> **已实测（Windows / 1.27.0）**：`-s` 指向的全局配置必须用 `[computer_*]` 声明屏幕，
> 并把 `links` 放进 `externalConfigFile`；外部配置里的 `section: screens` 会被忽略并
> 报 `unknown computer name`。macOS / Linux 仍需各验一次（§19）。

## 4. 总体架构

```
主终端（Flutter，server）                         分身（worker / Flutter UI，client）
┌───────────────────────────┐                    ┌────────────────────────────┐
│ 键鼠共享面板（默认关）      │                    │ 设置页开关「允许键鼠接管」   │
│  ├ 勾选在线分身 + 方位      │                    │  └ 开：写 client.conf       │
│  ├ 写 <数据目录>/deskflow/  │                    │        computerName=        │
│  │   server.conf            │                    │        lgroup-<slotId>      │
│  └ deskflow-core server     │                    │        remoteHost=<主端IP>  │
│      -s server.conf         │◄── TCP 24800 ──────┤  deskflow-core client       │
│                             │                    │      -s client.conf         │
└───────────────────────────┘                    └────────────────────────────┘
                        云端（既有终端/聊天通道）：配对、能力上报、主端 LAN IP 下发
```

- Deskflow 只搬键鼠事件，**不搬画面**；画面仍在各自本机。
- 云端只负责「谁在线、谁允许、主端 IP 是多少」，连上之后键鼠直连局域网。

## 5. 主端：键鼠共享面板

入口：终端页头「键鼠共享」（或每台在线分身槽位「更多 → 键鼠接管」）。

- **默认关**，开启前提示：会接管全局键鼠，`Ctrl+Alt+←` 随时回本机。
- 列表只显示：在线 + 已打开分身开关 + 已装 Deskflow 的分身。
- 每台一个勾选框；勾选后按顺序自动分配方位（右 → 上 → 左 → 下，最多 4 台）。
- 「开始」→ 生成 `server.conf` → `deskflow-core server -s server.conf`。
- 「停止」→ 结束进程，删除/忽略临时配置。
- 主端自身也写 `computerName=lgroup-main`，作为回本机的目标屏幕。

> v1 不做「当前键鼠在哪台」的实时状态条（需读 Deskflow 日志），只给热键与文案提示。

## 6. 分身：允许被接管开关

| 分身形态 | 开关位置 | 实现 |
| --- | --- | --- |
| 分身（macOS / Linux，daemon 控制台） | 设置页「键鼠共享 → 允许主端键鼠接管本机」 | 开关写 daemon 配置 `deskflowAllow`；关闭时主端派发的 `deskflow.client` 会被拒绝 |
| 主端（所有平台） | 「键鼠共享」面板里选哪些分身接入 | 只列出上报了 `deskflow.client` 能力（=允许接管）的在线分身；开始共享时把 `remoteHost` + `slotId` 派给选中者 |
| Windows 分身 | 无 UI，只能由主端勾选 | `deskflowAllow` 默认开，主端勾选即可；如需禁用只能改配置 |

- 分身侧开关默认开；关闭后主端下发的被控会被拒绝。
- 分身侧提示：只在同一局域网有效；macOS 需授予辅助功能 / 输入监控。
- 停止共享：主端停 server，并给本次接入的分身派发 `enabled=false`。

## 7. 多分身：一次控一台

- 每台接入的分身对应服务端配置里的一块「屏幕」，用 `links` 定方位。
- 鼠标移出主屏边缘进入对应分身；再移出进入下一块（按配置）。
- 热键（写进 `options`）：
  - `Ctrl+Alt+←` → `switchToScreen(lgroup-main)` 回本机；
  - `Ctrl+Alt+方向` → `switchInDirection(...)` 在屏幕间切换。
- **不提供按键广播**：Deskflow 同一时刻只有一个活动屏幕，这是产品语义，不是缺陷。

## 8. 配置模板

存放：`<数据目录>/deskflow/`（不进备份、不上云）。

`client.conf`（分身）：

```ini
[core]
computerName=lgroup-<slotId>

[client]
remoteHost=<主端局域网 IP>
```

`server.conf`（主端全局配置；1.27 已实测，只有这里的 `[computer_*]` 能声明屏幕）：

```ini
[core]
computerName=lgroup-main

[server]
externalConfig=true
externalConfigFile=<数据目录>/deskflow/server-links.conf

[computer_lgroup-main]
name=lgroup-main

[computer_lgroup-<slotA>]
name=lgroup-<slotA>

[computer_lgroup-<slotB>]
name=lgroup-<slotB>
```

`server-links.conf`（服务端外部配置；**不要**再写 `section: screens`，1.27 会忽略）：

```
section: links
    lgroup-main:
        right = lgroup-<slotA>
        up    = lgroup-<slotB>
    lgroup-<slotA>:
        left  = lgroup-main
    lgroup-<slotB>:
        down  = lgroup-main
end

section: options
    keystroke(control+alt+Left) = switchToScreen(lgroup-main)
end
```

> 实测记录（Windows / Deskflow 1.27.0）：`-s server.conf` 启动后 24800 正常监听；
> 旧格式把 `screens` 写进外部配置会报 `Screens have moved to the general config`
> 并退出。故屏幕声明与 links 必须拆成两个文件。

- 屏幕名统一 `lgroup-<slotId>`，只含 `[a-z0-9-]`，避免特殊字符。
- 主端与分身端都用 `-s <自己的 conf>`，与用户 `Deskflow.conf` 隔离。

## 9. 启动 / 停止时序

```
主端                              分身
 │ 1. 确认自己的局域网 IP（同分身网段）
 │ 2. 写 server.conf
 │ 3. 启动 server（监听 24800）
 │ 4. 向已勾选分身派发 deskflow.client(remoteHost)
 │ ───────────────────────────────► 5. 写 client.conf
 │                                  6. 启动 client
 │ ◄─────────────────────────────── 7. 回报已启动（任务结果）
 │ 8. 键鼠直连
 │
 │ 关闭：先停 server，再向分身派发停止；分身停 client。
```

- client 掉线会自动重连，主端不用反复派发。
- 先起 server 再起 client，减少首次连接失败噪音。

## 10. 主端 LAN IP 从哪来

- 槽位 `TerminalSlot.ip` 已有设备上报的局域网 IP（注意 `ChatDeviceStatus` 没有 `ip`，
  需要时从槽位取）。
- 主端枚举本机网卡，选与**该分身 `ip` 同网段**的私有 IPv4 作为 `remoteHost`。
- 多网卡 / VPN / 多分身不同网段时：
  - v1：要求所有接入分身与主端在同一子网；不满足时明确提示「不在同一局域网」。
  - 后续：每台分身单独记录选中的主端网卡（`[core] interface`）。

## 11. 能力与状态上报

- 分身打开开关后，在设备状态里带上「可被接管」标记：
  - 方案 A（推荐）：新增设备能力 `deskflow.client`，主端按 `device.capabilities` 过滤。
  - 方案 B：设备状态新增布尔字段 `deskflowAllowed`（需同时改 `core/chat_core`、服务端与 worker）。
- 开关切换需触发一次状态刷新（重新上报握手/设备状态），主端才能立即看到。
- 未打开开关的分身不出现在主端可选列表；强行派发时分身拒绝并回「未允许键鼠接管」。

## 12. `app.invoke` 契约变更（已实施）

> 主端 server 仍走本地进程直启（§18）：它常驻不退出，需要进程句柄才能停止。
> 分身 client 走远程派发，契约与宿主实现已落地。

`deskflow.client` 增加可选参数（argv 仍只带 coremode，地址不进命令行）：

```dart
parameters: {
  properties: {
    remoteHost: { type: 'string', maxLength: 253 }, // 主控局域网 IP / 主机名
    slotId:     { type: 'string', maxLength: 64 },  // 生成稳定屏幕名
    enabled:    { type: 'boolean' },                // false = 停止被控
  },
  required: [],
  additionalProperties: false,
}
argvTemplate: ['client']
```

- worker 的 `AppInvokeService` 特判 `deskflow.client`：用 `remoteHost` + `slotId`
  在实例目录写 `deskflow/client.conf`，再 `client -s <conf>`；`enabled=false` 时停进程。
- 没有 `remoteHost` 时保留旧行为：用分身自己的 Deskflow 配置启动。
- `deskflow.server` 不参数化：主端自己写两个配置文件并直启。

## 13. 无头分身：配置落盘（已实施）

`app.invoke` 只拼命令行、不写文件，所以 worker 在 `AppInvokeService` 里对
`deskflow.client` 做特判：调用 `DeskflowClientManager`（`agent/lib/src/deskflow_client.dart`），
用 `remoteHost` + `slotId` 写 `<实例目录>/deskflow/client.conf` 再 `client -s`。

- 路径固定在实例目录，不接受模型传路径。
- `enabled=false` 停进程；同一次启动会先停旧进程再起。
- 与主仓 `app_core` 契约同步：`lg-agent-worker/packages/app_core` 由
  `tool/sync_packages.ps1` 从 `LGroup/core/app_core` 复制。

## 14. 权限、防火墙与安全

- **macOS**：`deskflow-core` 需辅助功能 + 输入监控；首次启动会弹权限引导。
- **Windows**：入站 TCP 24800（私网）；无头 worker 以登录任务运行，不能控制提权窗口。
- **Linux**：X11 可用；Wayland 输入注入受限，需明确提示。
- **TLS（实测结论）**：1.27 的 headless client 在 TLS 开启时要求**预先信任对端指纹**；
  没有 GUI 就无法确认，实测直接报 `fingerprint does not match trusted fingerprint` 并反复超时。
  设置 `checkPeerFingerprints=false` 也不能绕过 client 侧校验。因此 LGroup 生成的
  `server.conf` / `client.conf` 默认写 `[security] tlsEnabled=false`，只用于**已配对的
 可信局域网**；需要加密时应先在 GUI 里完成一次指纹互信，再改配置开启 TLS。
- 配置文件不含凭据，只有屏幕名与内网地址；仍放在数据目录、不参与备份上传。

## 15. 失败与降级

| 情况 | 表现 |
| --- | --- |
| 分身未安装 Deskflow | 主端列表标「未安装」并给安装指引；不发起 |
| 分身未打开开关 | 不进入可选列表；强派返回「未允许」 |
| 不同网段 / 不可达 | 连接超时提示「仅同局域网可用，检查 24800 端口与防火墙」 |
| Deskflow 版本不兼容 | `deskflow.status` 返回版本；低于基线时提示升级 |
| server 启动失败 | 回滚为关闭状态，展示日志尾部关键行 |
| 24800 被占用 / 未监听 | 启动前报「已被占用」；启动后 3 秒内未监听则终止进程并回带日志 |
| 鼠标进入分身无响应 | 提示先检查分身权限（macOS 辅助功能）与 client 进程；主端「诊断」可看地址/端口/配置/日志 |

## 16. 非目标

- 不做按键广播 / 镜像到多台。
- 不做跨公网 / 跨 NAT 的键鼠传输（如需远程桌面，用 RustDesk 等画面方案）。
- 不替代现有 RustDesk 入口，两者并存：Deskflow 低延迟但需同网段，RustDesk 可跨网。

## 17. 与既有 LAN 直连的关系

- 复用同一套「同网段、私网防火墙放行」的前提与文案（见 `lan-direct-connect.md`）。
- 不复用 UDP beacon 做 Deskflow 发现：主端 IP 由云端/设备信息下发更直接；
  beacon 可作为后续「无云端离线首配」的发现手段。

## 18. 实施阶段

| 阶段 | 内容 | 主要文件 |
| --- | --- | --- |
| P1（已实施 2026-12-23） | 主端「键鼠共享」面板：选在线分身/方位、生成 server.conf、本地启停；终端页头入口 | `core/app_kit/lib/services/deskflow/deskflow_lan_service.dart`、`desktop/lib/screens/terminal_deskflow_panel.dart`、`desktop/lib/screens/terminal_platforms_page.dart` |
| P2（已实施 2026-12-23） | `deskflow.client` 加 `remoteHost/slotId/enabled`；worker 代写 client.conf 并启停；主端开始/停止时派发 | `core/app_core/lib/src/app_runtime_contract.dart`、`lg-agent-worker/agent/lib/src/{deskflow_client,app_invoke_service}.dart` |
| P2.5（已实施 2026-12-23） | 分身设置页「允许主端键鼠接管本机」开关；daemon 持久化 `deskflowAllow` 并作为启动闸门 | `desktop/lib/screens/agent/agent_app.dart`、`core/app_kit/lib/services/agent/agent_daemon_bridge.dart`、`lg-agent-worker/agent/lib/src/{config,cli,deskflow_client}.dart` |
| P3（已实施 2026-12-23） | `Ctrl+Alt+方向` 热键、运行中显示接入分身/屏幕名/方位、主端按 `deskflow.client` 能力过滤、24800 端口占用/监听自检、诊断面板、macOS 辅助功能设置入口 | 主端面板 + 分身设置 |

## 19. 待验证 / 开放问题

1. **1.27 服务端配置格式**：Windows 已验证（`[computer_*]` + 独立 links 文件，24800 正常监听）；
   macOS / Linux 各再验一次。
2. **分身侧开关上报**：已实施。开关关闭时 worker 把 `deskflow.client` 能力 unregister 并重连，
   主端只列出能力清单里含该 id 的分身。旧 worker 不上报该能力，会从面板里消失。
3. **主端多网卡选路**：当前按 `/24` 同网段自动选，跨子网/VPN 需手动指定。
4. **Windows 无头分身**：没有分身 UI，`deskflowAllow` 默认开，由主端勾选即可；如需禁用只能改配置。
5. **首配权限**：分身设置页已提供「辅助功能设置」入口跳转；能否自动检测权限状态仍需真机验证。
6. **TLS 指纹预配对**：Windows 实测（同机 server/client）：TLS 开 + 有效 `deskflow.pem` 仍然
   `fingerprint does not match trusted fingerprint`；`checkPeerFingerprints=false` 也无效。
   当前默认关 TLS；若要加密，需要先查清 1.27 的信任存储位置或等 Deskflow 提供 CLI 信任入口。
7. **桌面环境冲突**：主端 server 全局 hook 与远程桌面 / 游戏 / 输入法的兼容性需实测。

## 20. 测试计划

- 单测：server/client 配置生成（屏幕名、links、热键、网段选路）；`app.invoke` 参数渲染。
- 集成：两台同网段机器，主端起 server、分身开开关，验证边缘切换与热键回本机。
- 降级：不同网段、分身未装、未开开关、关闭 server 后 client 行为。
- 回归：终端页弹窗操作（本次已把配对/注册信息等收进「更多」）不受影响。
