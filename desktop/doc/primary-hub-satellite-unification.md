# 主终端 Hub 模式：分身 / 设备统一与空白设备安装方案（2027-01）

> 关联：[primary-hub-pairing.md](./primary-hub-pairing.md)、[primary-hub-design.md](./primary-hub-design.md)、[primary-hub-handoff.md](./primary-hub-handoff.md)、[multi-primary-terminal-plan.md](./multi-primary-terminal-plan.md)。
> 本文是 Hub 模式下「分身实体、设备信任、空白设备安装」的目标架构与实施顺序；落地时若实现与本文有出入，以本文更新后的版式为准。

## 0. 结论与已拍板决策

目标模型：**一台分身 = 一台设备 = 一条记录**。云端的唯一职责是「安装时下发一次产物」，安装完成后的身份、信任、在线状态、策略全部由主终端 Hub 本地维护。

| 决策点 | 结论 |
|---|---|
| 权威数据源 | Hub 本地记录为唯一权威（新增 `hub_satellites`）；云端只提供一次性安装码与产物下载 |
| 设备 ↔ Hub 双向 pin | 本地一次性 join code：安装命令自带，设备连 Hub 首帧提交，Hub 校验后写 `trusted_peers` 并绑定分身记录 |
| 安装码 | 服务端新增轻量 `/api/artifacts/install-code`，只换产物票据，不绑定房间 / 席位 / 终端 |
| 分身身份 | 设备本地 `deviceId`（worker Ed25519 身份，`ensureLocalDeviceId`）；`devices.terminal_id` 列沿用旧名但存该值 |
| Hub peer 列表 | 分身列表只展示 `kind=satellite`；`ui/mobile/cli` 放「其他终端」折叠区 |
| Hub-only 升级 | 后续由 Hub 代理产物索引/下载；本方案不阻塞安装闭环 |

## 1. 现状问题（为什么要改）

1. **三个列表重复**：Hub 模式终端页同时展示「已配对终端链路」（`hub.peers`）、设置页「设备名册」（`hub.devices.list`）与云端分身席位（`terminal_slots`），同一台设备出现多份记录。
2. **双向信任只做了一半**：安装命令只带 `--hub-id/--hub-key`，仅让设备 pin 住 Hub；Hub 侧 `HubHandshake._hubOnPeerHello` 通过 `peerLookup` 查 `trusted_peers`，没有设备公钥 pin 就直接 `untrusted_peer`，安装后连不上 Hub。
3. **Hub 配对码会合链路断点**：`hub.pair.code` 需要 Hub 启动时带 `--pair-api-url/--pair-api-token`（`HubProcessLauncher` 只传 `serve --data-dir`）；服务端一键安装包装脚本 `artifact_install.ts` 也未接收 `--pair-code/--hub-pair-url`；且 worker `hub pair --code` 在云端 `pair` 之前执行会 fallback 到 `ensureLocalDeviceId`，与 serve 握手的 `config.terminalId` 不一致。
4. **安装对云端依赖过重**：`/api/artifacts/ticket` 只认绑定云房间与席位的 6 位 `pairing_codes`，安装脚本还会执行云端 `dobuilder-agent pair`，与「Hub 中心化、云端只在安装时用一次」不符。
5. **Hub 启动参数与下发参数不一致**：桌面把 `config.json` 的 relay/backup/blob 参数下发给安装设备，但自启 Hub 只执行 `serve --data-dir`，Hub 侧 relay/backup/blob 均为关闭。

## 2. 实体模型

### 2.1 Hub 数据库新增 `hub_satellites`

唯一的分身 / 设备记录（Hub 本地）：

| 字段 | 说明 |
|---|---|
| `id TEXT PRIMARY KEY` | 本地分身 id（`sat_xxx`），对外展示与操作都用它 |
| `label TEXT NOT NULL` | 分身显示名（默认按平台常用名） |
| `platform TEXT NOT NULL` | `macos` / `linux` / `windows` |
| `arch TEXT NOT NULL DEFAULT ''` | `arm64` / `x64`，空表示不限 |
| `device_id TEXT UNIQUE` | 接入后的设备 `deviceId`（以 `hub_hello.deviceId` 为准） |
| `join_code_hash TEXT` | 一次性 join code 的 SHA-256；不存明文 |
| `join_expires_at INTEGER` | join code 过期时间（默认 30 分钟） |
| `join_used_at INTEGER` | 用掉时间；非空即失效 |
| `approval_mode TEXT NOT NULL DEFAULT 'confirm'` | 审批策略（与 `devices` 对齐） |
| `allow_write_auto INTEGER NOT NULL DEFAULT 0` | |
| `allow_medium_auto INTEGER NOT NULL DEFAULT 0` | |
| `created_at INTEGER NOT NULL` | |
| `updated_at INTEGER NOT NULL` | |

- 在线状态不落盘：由 `HubLinkManager.isOnline(device_id)` 与链路传输派生。
- 版本 / 能力 / 应用快照继续由 `devices` 承载；接入时把 `devices.slot_id` 设为 `hub_satellites.id`、`devices.terminal_id` 设为 `device_id`，保持两条记录 1:1。
- 旧 `trusted_peers` 仍是信任根：`peer_id = device_id`，由 join 校验通过时写入（与现有 `HubPeerStore.pair` 复用）。

### 2.2 统一列表投影 `satellite.list`

新增 Hub 控制命令（`hub.satellites.list`）返回合并行，桌面前端只消费这一份：

```json
{
  "satellites": [
    {
      "id": "sat_xxx",
      "label": "Mac mini",
      "platform": "macos",
      "arch": "arm64",
      "deviceId": "dev_xxx",
      "state": "pending_install|pending_join|online|offline|revoked",
      "online": true,
      "transports": ["lan"],
      "name": "Mac mini",
      "version": "0.1.0+abc1234.20270101",
      "approvalMode": "confirm",
      "allowWriteAuto": false,
      "allowMediumAuto": false,
      "joinExpiresAt": 1767225600000,
      "pairedAt": 1767220000000,
      "lastSeenAt": 1767225000000
    }
  ]
}
```

`state` 派生规则：无 `join_used_at` 且 `device_id` 为空 → `pending_install`；join 已用但从未上线 → `pending_join`；绑定且在线上 → `online`；绑定但无链路 → `offline`；`trusted_peers.revoked` → `revoked`。

### 2.3 操作面（Hub 控制命令）

- `hub.satellites.create`：`label/platform/arch`，生成 join code（明文只在返回值里出现一次），返回 `{satellite, joinCode, joinExpiresAt}`。
- `hub.satellites.update`：改名、平台/架构（未绑定前）、审批策略。
- `hub.satellites.rotate`：换一条 join code（旧码立即失效），用于重新安装 / 换机。
- `hub.satellites.remove`：删除分身记录，同时删除对应 `devices` 行与 `trusted_peers` pin（可选保留审计）。
- `hub.satellites.revoke`：撤销信任（保留记录与审计，握手一律拒绝）；`hub.satellites.restore` 恢复。
- 旧 `hub.peers.*` / `hub.devices.*` 控制命令已移除；`hub.satellites.*` 为唯一对外分身记录，`hub.satellites.list` 已合并设备在线 / 传输 / 版本等状态字段。

## 3. 本地 join 握手协议（hub_core + lg-agent-worker）

### 3.1 首帧

- 沿用现有 HubLink 握手（Hub 先发 `hub_hello`，peer 回 `hub_hello`，双方 `hub_auth`、`hub_ready`，会话密钥为 X25519 ECDH + AES-256-GCM）。
- **Peer 的 `hub_hello` 新增可选字段**：`join: { code, name, platform, kind, profile? }`（`deviceKey` / `keyId` / `deviceId` 已在原帧中）。
- Hub 侧 `_hubOnPeerHello` 的 pin 查找改为：
  1. `peerLookup(deviceId)` 命中已信任 peer → 按原逻辑校验公钥/keyId；
  2. 未命中且帧内带 `join` → 校验 `code`：SHA-256 与某个 `hub_satellites.join_code_hash` 匹配、未用过、未过期 → 校验 `deviceKey` 为 32 字节 Ed25519 base64 与 `keyId` 格式 → 原子写入 `trusted_peers`（`peerId=deviceId`, `kind=satellite|...`, `publicKey`, `keyId`, `name`, `platform`, `profile`）并回填 `hub_satellites.device_id` / `join_used_at`，并 upsert `devices`（`slot_id=satellite.id`, `terminal_id=deviceId`）→ 继续原握手（后面 hub_auth 会用刚 pin 的公钥验签）。
  3. 未命中且无 `join` → 维持 `untrusted_peer`。
- 安全检查：
  - join code 用 CSPRNG 生成（建议 26 字符 base32 或 32 字符 hex，≥128 bit 熵），单次有效、TTL 30 分钟、过期清理；
  - 只存 hash；明文只在桌面生成命令时出现一次；
  - 协议字段为可选增量，旧 Hub / 旧 peer 行为不变（旧 Hub 忽略未知字段；新 Hub 无 `join` 走原 `peerLookup` 拒绝逻辑）。
- `HubLinkSession.forHubInbound` / peer 侧 `HubLinkHost` 需要透传 `join` 与 `peerLookup`/绑定回调；relay 与 LAN 两条传输共用同一握手状态机，所以两条路都自动获得 join 能力。

### 3.2 Worker 侧

- Worker 安装后把 join code 存到 `<实例目录>/hub/join.json`（0600 / Windows ACL）或环境变量 `DOBUILDER_HUB_JOIN_CODE`；`HubLinkHost` 首次连 Hub 时若本地尚无已信任状态 / 仍有 join code，就在 peer `hub_hello` 带上 `join`；收到 `hub_ready` 或服务端确认后清除本地 join code（只留 `pin.json`）。
- Worker `serve` 支持 **Hub-only 模式**：检测到 Hub pin（或 `--hub-only`）时不要求云端 `config.terminalId/token`：
  - 跳过云端 WebSocket、日志上传、账号清单同步（或后续经 Hub 代理）；
  - 设备身份统一为 `ensureLocalDeviceId(instance.root, platform)`，与 join / 握手使用同一值；
  - 保留 HubLink、本地能力、Hub 任务帧、runtime。
- 桌面/共享层已固定 Hub 模式，不再保留旧云端 Room 回退；`dobuilder-agent hub pair --hub-id/--hub-key` 手动兜底命令保留。

## 4. 安装链路（云端只出现一次）

### 4.1 生成安装命令（桌面 Hub 模式）

1. 「添加分身」：本地 `hub.satellites.create` → 得到 `satellite.id` + 一次性 `joinCode`。
2. 向云端申请安装凭据（主终端账号/终端凭据鉴权）：
   - Linux/macOS：`POST /api/artifacts/hub-install-link`，服务端同时签发一次性安装码（落 `install_codes`，TTL 30 分钟、不绑房间/席位/终端）并把 Hub pin 参数、`joinCode` 与可选 relay/backup/blob 参数存进 `hub_install_links`，返回 6 位短链码 `/j/<code>`。
   - Windows：`POST /api/artifacts/install-code` 取 `installCode`（一次性、TTL 30 分钟）。
3. 拼装命令：
   - Linux/macOS：短链命令 `curl -fsSL '<server>/j/<code>' | sh`。目标机拉取服务端生成的脚本，脚本下载 `/api/artifacts/install.sh` 并带入 `--server/--install-code/--platform/--arch/--hub-id/--hub-key/--hub-key-id/--hub-join-code` 及 relay/backup/blob 参数（参数全部单引号转义）。
   - Windows：PowerShell 版长命令（`-Server/-InstallCode/-Platform/-Arch/-HubId/-HubKey/-HubKeyId/-HubJoinCode`），暂不支持短链。

### 4.2 目标设备执行

1. `/api/artifacts/ticket` 用 `installCode` 换下载票据（新路径；旧 6 位 `code` 路径保留给非 Hub / 移动端）。
2. 下载、SHA256 校验、解压、调用包内安装脚本（附带 `--hub-join-code`，写入 `<实例>/hub/join.json`，并调用 `hub pair --hub-id/--hub-key` 写 Hub pin）。
3. **不执行** 云端 `dobuilder-agent pair --server --code`；服务以 Hub-only 模式启动，读取 Hub pin + join code 后主动发现/拨入 Hub（LAN beacon 或 relay）。
4. Hub 首帧校验 join code 完成 Hub → 设备信任 pin 与分身绑定；之后设备进入在线状态，商业列表该行从 `pending_install` 变为 `online`。

### 4.3 命令生成器改动

- 新增 `buildHubSatelliteInstallCommand`（`desktop/lib/screens/hub_install_pair_command.dart` 或新文件）：
  - 必填：`serverUrl`、`installCode`、`platform`、`hubId`、`hubKey`、`hubJoinCode`；可选：`arch`、`hubKeyId`、relay/backup/blob；
  - 旧 `buildHubInstallCommandWithPairing`（云端 6 位码 + hub-id/hub-key）已删除，桌面只保留 Hub 安装命令生成路径。
- Linux/macOS 的 Hub 卫星改为短链：`HubInstallCodeClient.createHubInstallLink` 申请 `/j/<code>`，命令复用 `buildJoinCommand`；Windows 仍走 `createInstallCode` + `buildHubSatelliteInstallCommand`。
- 手动兜底 `options.pairCommand()`（`dobuilder-agent hub pair ...`）保留折叠区，说明「仅目标设备已装分身且 Hub 已手动加过该设备公钥时可用」。

## 5. 各仓改动清单

### 5.1 `LGroup/core/hub_core`

- `storage/schema.dart` + 迁移：`hub_satellites` 表、索引（`device_id`、`join_code_hash`）；旧库自动迁移。
- 新增 `storage/hub_satellite_store.dart`（增删改查、join code 生成/校验/消费、绑定 device/terminal、状态派生）。
- `link/hub_handshake.dart`：Hub 侧 `peerLookup` 未命中时处理 `join`（校验 + pin + 绑定回调）；peer 侧透传 `join`；`HubLinkSession.forHubInbound` 传入 join handler。
- `daemon/hub_daemon.dart`：入站/relay 握手接 join handler；控制命令 `hub.satellites.*`；`peers.updated` / `link.changed` 事件保持。
- `link/hub_pairing_service.dart` 与 `lg-server` `/api/hub/pair/*` 已移除，Hub 只保留本地 join code 路径。
- 测试：join 成功/过期/重复用/错公钥/无 code；旧握手回归；状态派生；迁移。

### 5.2 `lg-agent-worker`

- `agent/lib/src/hub_link_host.dart`：`HubLinkHost` 支持可选 `joinCode`，在 peer `hub_hello` 带 `join`；成功后清除；本地 pin + join 读取。
- `agent/lib/src/cli.dart`：`serve` 支持 Hub-only（无云端凭据可启动）；`hub join` / `hub pair` 写入 join/pin；身份统一 `ensureLocalDeviceId`。
- `agent/deploy/{install.sh, macos/install.sh, windows/install.ps1}`：新增 `--hub-join-code` / `-HubJoinCode`，写 `hub/join.json`；保留 `--hub-id/--hub-key`、`--pair-code` 兼容。
- 测试：hub-only serve 启动、join 首帧、脚本参数校验。

### 5.3 `lg-server`

- `src/artifacts.ts`：`POST /api/artifacts/install-code`（账号/终端鉴权，落 `install_codes` 表）、`POST /api/artifacts/hub-install-link`（同时落 `install_codes` + `hub_install_links`，返回 `/j/<code>` 短链）、`handleTicket` 支持 `installCode`（兼容旧 `code`）。
- `src/hub_install_links.ts` + `migrations/0060_hub_install_links.sql`：短链参数校验、`/j/<code>` 脚本渲染与过期/已用提示；`enroll.ts` 的 `GET /j/<code>` 在 `enroll_invites` 未命中时回退到 Hub 安装短链。
- `src/artifact_install.ts`：`INSTALL_SH` / `INSTALL_PS1` 支持 `--install-code` / `-InstallCode`、`--hub-join-code` / `-HubJoinCode`；Hub 模式（带 hub 参数/join code）跳过云端 `pair` 步骤；旧模式不变。
- 测试：安装码签发/换票/过期/重放；Hub 模式不创建 slot/terminal。

### 5.4 `LGroup/desktop`（及 `core/app_kit`）

- 终端页（`terminal_platforms_page.dart`）已收敛为 Hub-only：只读 `hub.satellites.*` 渲染唯一「分身」列表；旧云端 `terminal_slots` 席位卡、`PairingService` 发码、预置/新增席位、邀请与旧安装命令 UI 均已删除；`pairing_code_panel.dart` / `enroll_install_panel.dart` / `install_command_panel.dart` / `terminal_slot_editor_dialog.dart` / `terminal_extra_dialog.dart` 已删除。
- `HubChatController`：实现 `HubSatelliteController`（create/update/rotate/remove/revoke/restore/list）与 `HubDeviceManagementController`，并继续兼容 `HubPairingController`；`hub.satellites.list` 已合并设备状态字段。
- `hub_install_pair_command.dart`：保留 Hub 卫星安装命令构建（installCode / join code）与 `resolveHubPairOptions`；旧 `buildHubInstallCommandWithPairing` 已删除。
- `hub_install_code_client.dart`：保留 `createInstallCode` 与 `createHubInstallLink`（请求 `/api/artifacts/hub-install-link` 并解析 `/j/<code>` 短链），旧云端 6 位码配对方法已删除。
- `HubProcessLauncher` / `hub_cli.dart`：Hub 启动读取或接收 `<数据目录>/config.json` 的 `hub` 区块（relay/backup/blob），与设备下发的环境变量一致。
- `HubDevicePanel`：挂在设置页「主终端配对」Hub 身份卡下方，审批策略/移除能力已并入 `hub.satellites.*` / 设备名册数据源。
- `lgctl`：`hub.satellites.*` 命令与 `ctl_coverage_test` 同步；旧 `hub.peers.*` / `hub.devices.*` / `hub.pair.*` 命令已移除。
- 测试：terminal page（Hub-only）、hub_install_pair_command、HubChatController、hub_startup_policy（固定 Hub 策略）、settings_hub（身份卡 + 设备面板）。

### 5.5 文档与门禁

- 更新 `primary-hub-pairing.md`（去掉把 `hub.pair.code` 当主路径的描述，链到本文；记录服务器包装脚本已支持的参数）。
- 本文作为 Hub 模式安装与身份统一真源；`primary-hub-handoff.md` 同步阶段状态。
- 各仓门禁：hub_core `dart format/analyze/test`；worker（`lg-agent-worker` 仓库）同门禁；lg-server tests；desktop `tool/check.ps1`；架构门禁。

## 6. 迁移与兼容

1. **旧库升级**：启动时按 `devices.terminal_id` + `trusted_peers` 回填 `hub_satellites`（label 取 devices.name，platform 取 devices.platform，状态按在线情况派生；已撤销的保留记录并标 revoked）。已有 `slot_id` 写到 `hub_satellites.id` 或新生成 id 并把 `devices.slot_id` 对齐。
2. **桌面/共享层固定 Hub 模式**：已删除 `hub.enabled` 回退开关、旧云端 Room 运行路径、旧 6 位码/席位安装配对 UI 与 `PairingService` 旧发码方法；账号 / 共享聊天室等可选云端基础设施仍在，但不作为主终端的在线 / 派发权威。
3. **旧 Hub 安装命令**：桌面已删除旧 `--hub-id/--hub-key` + 6 位码云端 `pair` 命令生成器；仅保留手动 `dobuilder-agent hub pair ...` 兜底展示与新 Hub join code 安装命令。
4. **旧 Hub 启动方式**：新 join 不依赖 `--pair-api-url/token`，`serve --data-dir` 启动即可工作；旧 `hub.pair.*` 参数与端点已移除。
5. **回滚**：新 schema/命令/协议字段均增量；桌面回退仅支持恢复本地 `hub.db` 备份 / 升级修复版本，不再提供云端 Room 模式回退。

## 7. 实施顺序与验收

| 阶段 | 范围 | 验收 |
|---|---|---|
| P1 | hub_core：`hub_satellites` 表/store/命令、HubLink join 首帧校验与自动 pin、入站/relay 接入 | hub_core 全量测试；join 成功/过期/重放/错误公钥；旧 peer 握手不回归 |
| P2 | lg-agent-worker：Hub-only serve、本地身份统一、join code 存储与首帧携带、安装脚本 `--hub-join-code` | worker 测试 + 脚本测试；无云端凭据可起服务并成功连 Hub |
| P3 | lg-server：`install-code` 端点、ticket 兼容、包装脚本 Hub 模式 | 安装码换票/过期/重放；Hub 模式不建 slot/terminal |
| P4 | desktop + app_kit：单列表 UI、新命令生成器、Hub 启动参数一致性、删重复面板、lgctl | terminal page / hub 相关 widget 测试；实机：添加分身→空设备执行命令→Hub 列表变在线 |
| P5 | 迁移、文档、`primary-hub-pairing.md` 收口、全量门禁 | 各仓 format/analyze/test 全绿；`tool/check.ps1` 通过 |

## 8. 明确不在本次范围（后续）

- Hub-only 模式下 worker 的在线升级与云端能力同步（由 Hub 代理产物索引/下载或保留可选云端凭据）：后续阶段设计，不影响安装闭环。
- 双主终端接管等能力：沿用既有设计文档；桌面端固定 Hub 模式，不再提供非 Hub 云房间回退。
- 手机端 / UI 客户端通过 HubLink join 接入：协议天然支持（`kind=ui|mobile`），本次只做 `satellite` 展示与安装，其余终端保留既有配对路径。

## 9. 风险与注意

- **join code 传输**：首帧在完成加密前发送，协议上等同配对码；用高熵 + 一次性 + 短 TTL + 只存 hash 控制风险，relay 链路走 TLS；后续可升级为带 transcript 的 proof（HMAC）而不改流程。
- **握手兼容**：`join` 是可选字段，需确认旧版 Hub 对未知字段是忽略而不是拒绝（旧 `_hubOnPeerHello` 只检查已知字段，未知字段会被忽略）；仍建议加协议版本兼容测试。
- **devices.terminal_id / name 唯一约束**：接入绑定需处理 `name` 冲突与 `slot_id` 对齐；`hub_satellites.device_id` 唯一约束兜底。
- **Hub 任务引擎 / 聊天运行时**按 `devices` / `trusted_peers` 读写，不要改成只认 `hub_satellites`，保持运行时路径不变，只在面板/列表层用投影。
- **跨仓同步**：hub_core 的协议/常量变化要同步到 worker 仓（worker 通过 `tool/sync_packages.*` 维护 `core/hub_core` 副本），改完两边都要跑测试。
