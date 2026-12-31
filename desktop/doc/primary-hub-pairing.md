# 主终端 Hub 配对 / 信任管理契约（2026-12-31）

> 关联：[primary-hub-handoff.md](./primary-hub-handoff.md) §3.4/§5、[primary-hub-design.md](./primary-hub-design.md)、[cli-first.md](./cli-first.md)。
> 本文记录桌面侧已落地的配对 / 信任管理入口，以及仍需 `lg-agent-worker` 与安装脚本配合的契约（本仓不修改 worker 文件）。

## 1. 桌面侧已落地

- 入口：Hub 模式（`hub.enabled = true`）左下角设置 → **主终端配对**（`SettingsSection.hub`，非 Hub 模式隐藏）。
- 面板：`core/app_kit/lib/widgets/hub_pairing_panel.dart`，依赖 `HubPairingController`（`core/app_kit/lib/services/hub/hub_pairing_controller.dart`），由 `HubChatController` 实现。
- 能力：
  - 展示 `hub.status` 的 `hubId` / `hubKeyId` / `hubKey`（Hub 公钥），支持复制公钥；
  - 配对引导（目标设备/安装脚本 pin Hub 公钥 + 命令 `lgctl hub pair ...`）；
  - 手动配对表单（`peerId` / `kind` / `publicKey` 必填，可选 `keyId` / `name` / `platform`），调用 `HubChatController.pairHubPeer`；
  - 已配对终端列表：名称、设备 ID、平台、类型、keyId、在线状态、可用传输（`lan` / `relay`）、已撤销标记；可切换显示已撤销记录；
  - 撤销（`revokeHubPeer`，保留审计记录并断开链路）与移除（`removeHubPeer`，彻底删除 pin 记录），均经 `showAppConfirm` 二次确认。
- 控制器状态（`HubChatController`）：
  - `hubPeers` / `hubPeersLoaded` / `hubPeersLoading` / `hubPeersError` / `hubPeerActionError` / `clearHubPeerActionError`；
  - `refreshHubPeers({includeRevoked})`：调用 `hub.peers.list` + `hub.link.status`，按 `peerId` 合并 `online` 与 `transports`；
  - SSE 收到 `peers.updated` / `link.changed` 自动刷新；
  - `pairHubPeer` / `revokeHubPeer` / `removeHubPeer` 成功后刷新缓存并保持原有返回签名兼容。
- CLI（已有）：`lgctl hub status` / `hub.peers` / `hub.pair` / `hub.revoke` / `hub.remove`，桌面与 CLI 共用 `hub.peers.*` 与 `hub.link.status`。

## 2. Worker / 安装脚本需配合的契约（待办，不在本仓改）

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
   - Hub 公钥、Hub ID 可从 `hub.status` 回读；配对码/一次性邀请码当前 Hub 侧未实现，桌面先提供公钥 + 手动/CLI 配对引导。
4. **安装脚本位置（`lg-agent-worker`，仅列出，不改）**：
   - `lg-agent-worker/agent/deploy/install.sh`
   - `lg-agent-worker/agent/deploy/macos/install.sh`
   - `lg-agent-worker/agent/deploy/windows/install.ps1`
   - 相关 worker 源码：`agent/lib/src/cli.dart` / `runtime.dart` / `lan_direct_host.dart`。
5. **后续可选项**：同网二维码离线配对（把 Hub ID + Hub 公钥 + 端点打包成配对串/二维码），以及云端账号配对码会合后自动写入两端 pin。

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
- **CLI/脚本仍待接**：安装脚本（`agent/deploy/*/install.*`）若需自动完成配对，可由安装编排在拿到 `hub.status.hubKey` 后调用 `dobuilder-agent hub pair`；一次性配对码会合端点仍由云端/Hub 后续提供。
