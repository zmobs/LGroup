# 主终端 Hub 配对 / 信任管理契约（2026-12-31）

> 关联：[primary-hub-handoff.md](./primary-hub-handoff.md) §3.4/§5、[primary-hub-design.md](./primary-hub-design.md)、[cli-first.md](./cli-first.md)、[primary-hub-satellite-unification.md](./primary-hub-satellite-unification.md)（2027-01 起 Hub 模式分身/设备统一与空白设备安装以该文为准）。
> 本文记录桌面侧已落地的配对 / 信任管理入口、安装脚本与 Hub 部署脚本的配对参数契约，以及仍待服务端包装脚本/后续端点补齐的遗留项。
> 桌面侧（本仓）不修改 worker Dart 源码；安装脚本改动限定在 `lg-agent-worker/agent/deploy/**`。

> **2027-01 更新**：Hub 模式分身/设备统一与空白设备安装已改按 [primary-hub-satellite-unification.md](./primary-hub-satellite-unification.md)：Hub 本地 `hub_satellites` 为分身唯一记录；设备通过安装命令自带的一次性 `hub-join-code` 在 HubLink 首帧完成双向 pin；云端只提供一次性安装码换产物票据。下文 §2/§3 中依赖 `hub.pair.code` 会合、静态 `hub-id/hub-key` 与云端 `pair` 凭据的部分仅作历史兼容保留。

## 1. 桌面侧已落地

- 入口：Hub 模式（`hub.enabled = true`）左下角设置 → **主终端配对**（`SettingsSection.hub`，非 Hub 模式隐藏）。
- 面板：`core/app_kit/lib/widgets/hub_pairing_panel.dart`，依赖 `HubPairingController`（`core/app_kit/lib/services/hub/hub_pairing_controller.dart`），由 `HubChatController` 实现。
- 能力：
  - 展示 `hub.status` 的 `hubId` / `hubKeyId` / `hubKey`（Hub 公钥），支持复制公钥；
  - 配对引导（目标设备/安装脚本 pin Hub 公钥 + 命令 `lgctl hub pair ...`）；
  - **一次性配对码**入口（控制器实现 `HubPairingCodeController` 时展示）：调用 `hub.pair.code` 生成配对码，展示配对码、状态与过期倒计时，轮询 `hub.pair.status`/自动认领，完成后刷新已配对列表；过期/失败给出提示与「重新生成」，支持复制与取消（`hub.pair.cancel`）；
  - 手动配对表单（`peerId` / `kind` / `publicKey` 必填，可选 `keyId` / `name` / `platform`），调用 `HubChatController.pairHubPeer`；
  - 已配对终端列表：名称、设备 ID、平台、类型、keyId、在线状态、可用传输（`lan` / `relay`）、已撤销标记；可切换显示已撤销记录；
  - 撤销（`revokeHubPeer`，保留审计记录并断开链路）与移除（`removeHubPeer`，彻底删除 pin 记录），均经 `showAppConfirm` 二次确认。
- 控制器状态（`HubChatController`）：
  - `hubPeers` / `hubPeersLoaded` / `hubPeersLoading` / `hubPeersError` / `hubPeerActionError` / `clearHubPeerActionError`；
  - `refreshHubPeers({includeRevoked})`：调用 `hub.peers.list` + `hub.link.status`，按 `peerId` 合并 `online` 与 `transports`；
  - SSE 收到 `peers.updated` / `link.changed` 自动刷新；
  - `pairHubPeer` / `revokeHubPeer` / `removeHubPeer` 成功后刷新缓存并保持原有返回签名兼容；
  - 配对码状态：`hubPairCode` / `hubPairError` / `hubPairBusy`，`generateHubPairCode` / `refreshHubPairStatus` / `cancelHubPairCode` / `clearHubPairError`（`HubPairingCodeController` 独立扩展接口，老假实现无需补齐）。
- CLI（已有）：`lgctl hub status` / `hub.peers` / `hub.pair` / `hub.revoke` / `hub.remove`，桌面与 CLI 共用 `hub.peers.*` 与 `hub.link.status`；Hub daemon 新增 `lgroup-hub pair code|status|cancel`（控制命令 `hub.pair.code` / `hub.pair.status` / `hub.pair.cancel`）。
- Hub 一次性配对码会合（`core/hub_core/lib/src/link/hub_pairing_service.dart`）：
  - `HubPairingService` 对接 lg-server：`POST /api/hub/pair/create`（Hub Bearer）、`GET /api/hub/pair/status?code=...`、`POST /api/hub/pair/claim`；`joined` 后 claim，`approved` 的 `peer` 自动走 `HubPeerStore.pair` 写入 `trusted_peers`（`peerId` 取设备 `deviceId`/`peerId`，含 `publicKey` / `keyId` / `name` / `platform` / `kind`）；
  - 默认自动轮询（`HubPairingService.pollInterval`），支持本地取消与过期清理（会合服务契约未提供 cancel 端点，服务端按过期清理）；
  - 启动 Hub 时传 `--pair-api-url URL` / `--pair-api-token TOKEN`（`Authorization: Bearer`）/ `--hub-name NAME` 注入 endpoint/headers；未配置时 `hub.pair.*` 返回 `pairing_unavailable`；`HubPairingService` 的 endpoint/headers/client 均可注入，便于与 lg-server 实际实现对齐；
  - 控制命令返回：`hub.pair.code` → `{code, hubId, expiresAt, expiresAtMs, status, joined}`；`hub.pair.status`（可带 `code`，默认活动码）→ 同结构，完成后带 `status: consumed` 与 `peer`；`hub.pair.cancel` → `{cancelled}`。
- Hub 模式终端页（`desktop/lib/screens/terminal_platforms_page.dart`）新增「安装 / 配对命令」卡片，由 `desktop/lib/screens/hub_install_pair_command.dart` 生成命令：
  - 从 `hub.status` 的 `hubId` / `hubKey` / `hubKeyId` 拼入 `--hub-id` / `--hub-key` / `--hub-key-id`（Windows 为 `-HubId` / `-HubKey` / `-HubKeyId`）；
  - 从 Hub 配置（`config.json` 的 `hub` 区块，兼容 `<数据目录>/config.json`）或 `hub.status` 读取可选 `relay*` / `backup*` / `blobStage*` 参数，缺失时对应 flag 不传；
  - Hub 未运行或公钥/身份未就绪时只展示明确引导（启动 Hub / 重新对账），不生成无效命令；公钥非法（非 base64 32 字节）同样拦截。
  - **空白设备一键安装**（2027-01）：卡片为账号名下空闲分身席位生成带 Hub 配对参数的一键安装命令（`buildHubInstallCommandWithPairing`）：云端一次性 6 位名额码负责换产物票据、下载安装并写凭据，Hub `hubId`/`hubKey` 负责安装后自动 pin 主终端；支持在卡片内直接「添加分身」新建席位。未登录账号时给出去登录引导；手动 `dobuilder-agent hub pair ...` 命令折叠为「目标设备已装分身时」兜底。

## 2. Worker / 安装脚本配对契约（安装脚本侧已接）

目标：安装脚本或目标设备首次配对时，除写入本机凭据外，还要完成双向 pin：

1. **Hub 侧写入设备 pin**：在 Hub 数据目录调用控制端点命令（或等价 CLI）：
   ```
   lgctl hub pair --peer-id <目标设备 peerId> --kind <satellite|ui|mobile|cli> \
     --public-key <目标设备 Ed25519 签名公钥 base64> \
     [--key-id <keyId>] [--name <显示名>] [--platform <macos|linux|windows|harmonyos>]
   ```
   对应回环命令 `hub.peers.pair`，必填参数 `peerId` / `kind` / `publicKey`；`profile` 可选对象。重复配对会覆盖旧 pin 并清除撤销标记。
2. **目标设备 pin Hub 公钥**：从 `hub.status` 的 `hubKey`（base64 Ed25519）与 `hubKeyId` 取值，写入设备侧配对配置/安装脚本参数，握手时校验 `hubKey` 等于 pin。
3. **传输与端口**：
   - Hub 入站默认监听 `kHubLanClientDefaultPort`（48987），路径 `/hub-link`；worker 作为 peer 可按现有 LAN/relay 方案接入。
   - Hub 公钥、Hub ID 可从 `hub.status` 回读；一次性配对码会合端点已由 Hub 侧客户端与桌面面板接入；设备端（worker/移动端）仍需调用 `POST /api/hub/pair/join` 凭码提交自身 `deviceId` / `deviceKey`（base64 Ed25519 32B）/ `keyId?` / `name` / `platform` / `kind`，返回 `{hubId, hubKey, hubKeyId, hubName, expiresAt}` 后 pin 住 Hub 公钥。
4. **安装脚本位置与参数契约（`lg-agent-worker/agent/deploy/**`，已落地）**：
   - `lg-agent-worker/agent/deploy/install.sh`（Linux，kebab-case）
   - `lg-agent-worker/agent/deploy/macos/install.sh`（macOS，kebab-case）
   - `lg-agent-worker/agent/deploy/windows/install.ps1`（Windows，PascalCase）
   - 共同参数：`--hub-id <hubId> --hub-key <base64 Ed25519> [--hub-key-id <keyId>]`（Windows：`-HubId/-HubKey/-HubKeyId`）；Hub 参数只给一部分或格式非法时退出 64。
   - 安装完成后自动调用已实现的 `dobuilder-agent hub pair --hub-id ... --hub-key ... [--hub-key-id ...] --config-dir <基础目录> [--instance <名>]`，写入 `<实例目录>/hub/pin.json`（不重写写入逻辑）。
   - 可选透传：`--relay-url/--relay-token`、`--backup-enabled/--backup-url/--backup-token/--backup-interval`、`--blob-stage-url/--blob-stage-token/--blob-stage-threshold`；Unix/macOS 写入 systemd drop-in / LaunchAgent 的 `DOBUILDER_HUB_*` 环境变量，Windows 生成受 ACL 限制的 `run-agent.ps1` 启动器并让计划任务/快捷方式指向它（worker Dart 侧消费这些 `DOBUILDER_HUB_RELAY_*` / `BACKUP_*` 环境变量的接线仍待并行任务）。
   - 相关 worker 源码：`agent/lib/src/cli.dart` / `runtime.dart` / `hub_link_host.dart`（本任务未改 Dart）。
5. **后续可选项**：同网二维码离线配对（把 Hub ID + Hub 公钥 + 端点打包成配对串/二维码）；云端账号配对码会合已落地 Hub 侧自动写入 pin，设备侧 join 与安装脚本透传待 worker 侧补齐。
6. **远端一键安装包装脚本（遗留）**：桌面生成的远程安装命令指向服务端下发的 `/api/artifacts/install.sh` / `install.ps1`（`lg-server/src/artifact_install.ts`）。该包装脚本目前只接受 `--server/--code/--platform/--arch/--instance` 且不自动调用 `hub pair`；需在服务端仓库补齐 Hub 参数接收与透传/调用 `hub pair`，否则远端一键安装暂不能把 Hub pin 带到目标机（本仓本任务未改 `lg-server`）。

## 3. Worker 侧已落地（2026-12-31）

> 详细契约见 `lg-agent-worker/doc/primary-hub-link.md`；以下仅记录与桌面/安装脚本对接的入口。

- **pin 写入 CLI**：
  ```
  dobuilder-agent hub pair --hub-id <hubId> --hub-key <base64 Ed25519 公钥> \
    [--hub-key-id <keyId>] [--json] [--config-dir DIR] [--instance 名称]
  dobuilder-agent hub status [--json] [--config-dir DIR] [--instance 名称]
  ```
  写入 `<实例目录>/hub/pin.json`（校验 hubId/hubKey 格式；Unix 0600、Windows 仅当前用户 ACL），安装脚本可在 `pair` 之后调用以 pin Hub 公钥；环境变量 `DOBUILDER_HUB_ID` / `DOBUILDER_HUB_KEY` 仍可覆盖。
- **控制面状态**：`status` 在配置 Hub pin 时带 `hub` 区块；新增控制命令 `hub.status`（`dobuilder-agent ctl hub.status`）返回同一 `HubLinkHost.status()` 快照（`serving/port/path/online/hubId/deviceId/publicKey/keyId/sessionId/lastSeenAt/lastError/pendingConfirms/beacon?`）。未配置 pin 时返回明确错误。
- **写确认**：分身执行层对写/敏感能力（复用能力层 write/risk/ApprovalPolicy 声明，且仍先过机器人白名单、本机能力表与 canonical `remote` 暴露面）发送 `bot_confirm_request`，等待 Hub 回 `bot_confirm_result`：批准后继续；拒绝/超时/链路不可用均失败且不执行；等待期间收到 `bot_task_cancel` 按拒绝收敛。
- **CLI/脚本已接**：安装脚本（`agent/deploy/*/install.*`）接受 Hub pair 参数并在安装后自动调用 `dobuilder-agent hub pair` 写入 `<实例目录>/hub/pin.json`；可选 relay/backup/blob-stage 参数透传为服务环境变量。桌面 Hub 模式终端页按 `hub.status` + Hub 配置生成带 Hub 参数的安装/配对命令；Hub 未运行时给出启动引导。遗留：服务端 `artifact_install.ts` 远端包装脚本需要同步接受并透传 Hub 参数（见 §2.6）；一次性配对码会合端点已由 lg-server 并行实现，Hub 侧客户端/控制命令/桌面面板与单测已就绪，**worker 侧 `join` 调用（凭码提交设备公钥并 pin Hub 公钥）仍需在 `lg-agent-worker` 仓库配合实现**（本仓未改 worker Dart 源码）；若 lg-server 实际端点/鉴权/响应字段略有差异，以 `lg-server/src/hub_pairing.ts` 为准调整 `HubPairingService` 的 endpoint 与 headers 注入。
