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
