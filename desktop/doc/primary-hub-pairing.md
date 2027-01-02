# 主终端 Hub 配对 / 信任管理契约（2026-12-31）

> 关联：[primary-hub-handoff.md](./primary-hub-handoff.md) §3.4/§5、[primary-hub-design.md](./primary-hub-design.md)、[cli-first.md](./cli-first.md)、[primary-hub-satellite-unification.md](./primary-hub-satellite-unification.md)（2027-01 起 Hub 模式分身/设备统一与空白设备安装以该文为准）。
> 本文记录桌面侧已落地的配对 / 信任管理入口、安装脚本与 Hub 部署脚本的配对参数契约，以及仍待服务端包装脚本/后续端点补齐的遗留项。
> 桌面侧（本仓）不修改 worker Dart 源码；安装脚本改动限定在 `lg-agent-worker/agent/deploy/**`。

> **2027-01 更新**：Hub 模式分身/设备统一与空白设备安装已改按 [primary-hub-satellite-unification.md](./primary-hub-satellite-unification.md)：Hub 本地 `hub_satellites` 为分身唯一记录；设备通过安装命令自带的一次性 `hub-join-code` 在 HubLink 首帧完成双向 pin；云端只提供一次性安装码换产物票据。旧 `hub.pair.code` 会合、`hub.peers.*` / `hub.devices.*` 命令与桌面配对码面板已移除，历史段落仅作变更记录。

## 1. 桌面侧已落地（2027-01 收敛后现状）

- 固定 Hub 模式：不再有 `hub.enabled` 开关；设置页左下角设置 → **主终端配对**（`SettingsSection.hub`）始终显示。
- 设置页「主终端配对」：展示 Hub 身份卡（Hub ID / Key ID / 公钥）并挂载 `HubDevicePanel`（`core/app_kit/lib/widgets/hub_device_panel.dart`）；旧 `hub_pairing_panel.dart` 已删除。
- 终端页（`desktop/lib/screens/terminal_platforms_page.dart`）只保留 Hub 分身列表：数据来自 `hub.satellites.*`（`HubSatelliteController`），支持添加分身、生成 / 换一次性 join code 安装命令、撤销 / 恢复 / 移除；旧云端 `terminal_slots` 席位卡、6 位码发码面板、预置席位、邀请 / 安装命令等 UI 已删除。
- 安装命令：空白设备由 `hub.satellites.create/rotate` 取得 join code，再向云端申请一次性安装凭据（Linux/macOS `HubInstallCodeClient.createHubInstallLink` 生成 `/j/<code>` 短链并用 `buildJoinCommand` 拼命令；Windows `createInstallCode` + `buildHubSatelliteInstallCommand`）。旧 `buildHubInstallCommandWithPairing` 与 `hub_install_code_client.dart` 中旧云端 6 位码配对方法已删除。
- 控制器：`HubPairingController` 只保留 Hub 身份 / 链路状态；`HubSatelliteController` 提供 `hub.satellites.*` 读写；`HubDeviceManagementController` 提供设备名册与策略管理（均兼容旧测试假实现）。
- Hub 一次性配对码会合 `HubPairingService`、`hub.pair.*` / `hub.peers.*` / `hub.devices.*` 控制命令、服务器 `/api/hub/pair/*` 均已移除；分身接入只走 Hub 本地 join code 首帧握手（见 [primary-hub-satellite-unification.md](./primary-hub-satellite-unification.md)）。

## 2. Worker / 安装脚本配对契约（安装脚本侧已接）

目标：安装脚本或目标设备首次配对时，除写入本机凭据外，还要完成双向 pin：

1. **Hub 侧写入设备 pin**：在 Hub 数据目录调用控制端点命令（或等价 CLI）：
   ```
   lgctl hub pair --peer-id <目标设备 peerId> --kind <satellite|ui|mobile|cli> \
     --public-key <目标设备 Ed25519 签名公钥 base64> \
     [--key-id <keyId>] [--name <显示名>] [--platform <macos|linux|windows|harmonyos>]
   ```
   旧回环命令 `hub.peers.pair` 已随 `hub.peers.*` 一并移除；空白设备接入改由安装命令内置的一次性 join code 在 HubLink 首帧完成双向 pin（见统一方案文档），手动兜底保留 `dobuilder-agent hub pair --hub-id/--hub-key` 写入设备侧 pin。
2. **目标设备 pin Hub 公钥**：从 `hub.status` 的 `hubKey`（base64 Ed25519）与 `hubKeyId` 取值，写入设备侧配对配置/安装脚本参数，握手时校验 `hubKey` 等于 pin。
3. **传输与端口**：
   - Hub 入站默认监听 `kHubLanClientDefaultPort`（48987），路径 `/hub-link`；worker 作为 peer 可按现有 LAN/relay 方案接入。
    - Hub 公钥、Hub ID 可从 `hub.status` 回读；设备端在 `hub_hello` 首帧提交一次性 `join` code 与自身 `deviceId` / `deviceKey` / `keyId` / `name` / `platform` / `kind`，Hub 校验通过后写入 `trusted_peers` 并绑定 `hub_satellites`。
4. **安装脚本位置与参数契约（`lg-agent-worker/agent/deploy/**`，已落地）**：
   - `lg-agent-worker/agent/deploy/install.sh`（Linux，kebab-case）
   - `lg-agent-worker/agent/deploy/macos/install.sh`（macOS，kebab-case）
   - `lg-agent-worker/agent/deploy/windows/install.ps1`（Windows，PascalCase）
   - 共同参数：`--hub-id <hubId> --hub-key <base64 Ed25519> [--hub-key-id <keyId>]`（Windows：`-HubId/-HubKey/-HubKeyId`）；Hub 参数只给一部分或格式非法时退出 64。
   - 安装完成后自动调用已实现的 `dobuilder-agent hub pair --hub-id ... --hub-key ... [--hub-key-id ...] --config-dir <基础目录> [--instance <名>]`，写入 `<实例目录>/hub/pin.json`（不重写写入逻辑）。
   - 可选透传：`--relay-url/--relay-token`、`--backup-enabled/--backup-url/--backup-token/--backup-interval`、`--blob-stage-url/--blob-stage-token/--blob-stage-threshold`；Unix/macOS 写入 systemd drop-in / LaunchAgent 的 `DOBUILDER_HUB_*` 环境变量，Windows 生成受 ACL 限制的 `run-agent.ps1` 启动器并让计划任务/快捷方式指向它（worker Dart 侧消费这些 `DOBUILDER_HUB_RELAY_*` / `BACKUP_*` 环境变量的接线仍待并行任务）。
   - 相关 worker 源码：`agent/lib/src/cli.dart` / `runtime.dart` / `hub_link_host.dart`（本任务未改 Dart）。
5. **后续可选项**：同网二维码离线配对（把 Hub ID + Hub 公钥 + 端点打包成配对串/二维码）。
6. **远端一键安装包装脚本（遗留）**：桌面生成的远程安装命令指向服务端下发的 `/api/artifacts/install.sh` / `install.ps1`（`lg-server/src/artifact_install.ts`）；Hub 参数与 join code 透传由服务端并行任务处理（本仓不改 `lg-server`）。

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
- **CLI/脚本已接**：安装脚本（`agent/deploy/*/install.*`）接受 Hub pair 参数并在安装后自动调用 `dobuilder-agent hub pair` 写入 `<实例目录>/hub/pin.json`；可选 relay/backup/blob-stage 参数透传为服务环境变量。桌面 Hub 模式终端页按 `hub.status` + Hub 配置生成带 Hub 参数的安装/配对命令；Hub 未运行时给出启动引导。遗留：服务端 `artifact_install.ts` 远端包装脚本需同步接受并透传 Hub 参数（见 §2.6）；`hub.pair.*` 会合端点与 `HubPairingService` 已移除，分身只走本地 join code 首帧握手，worker 侧 `join` 实现由 `lg-agent-worker` 仓库并行推进。
