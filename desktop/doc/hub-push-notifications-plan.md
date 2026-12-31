# 手机离线 / 后台系统推送方案（P5 后续）

> 状态：方案稿（2026-12-31），对应 `primary-hub-design.md` §9.3、§13.2 第 2 项。
> 结论先行：**不纳入首期实现**；只作为可选便利能力，必须满足"仅推最小元数据、绝不泄露内容、
> 不改变在线判定与消息权威、失败无副作用"。依赖厂商推送 + 云端触发，需单独评估合规与成本。

## 1. 现状与问题（代码依据）

- 手机端是独立 ArkTS 工程 `LGroup/mobile`（bundle `com.dobuilder.primary`），Hub 客户端在
  `entry/src/main/ets/hub/HubClient.ets`：LAN 直连 `ws://<host>:48987/hub-link` 优先，失败回退
  `lg-server` 的 `/api/hub/relay`（`relay_attach {role:client}` + `relay_envelope`）。
- 手机离线时的语义：消息权威只在 Hub `hub.db`，云端 relay 不落库（`lg-server/src/hub_relay.ts`），
  重连后按 `local_seq` 游标经 `history` 补拉；App 未运行时没有任何系统提醒。
- 手机缓存 `HubClientCache.ets` 只是只读快照，TTL 7 天。
- 因此"后台/离线通知"的唯一可行通路是：**第三方厂商推送服务（HarmonyOS Push Kit）** 由云端
  触发送达手机；Hub 本身在 NAT 后且手机离线，无法直接推送。
- 现有云端已有 `authenticateRelay`（账号会话 / 终端凭据 / ADMIN_TOKEN，见 `hub_relay.ts`）与
  `hub_pairing.ts` / `hub_backup.ts` / `hub_blobs.ts` 的模块化路由范式，可承载推送登记与触发。

## 2. 方案设计

### 2.1 角色与链路

```
Hub daemon（主终端） --(出站 HTTPS，账号/终端凭据)--> lg-server `/api/hub/push/*` --> 华为 Push Kit --> 手机
手机（在线时，经 HubLink 加密帧）--登记 push token--> Hub
```

1. **手机端**：用户显式开启"后台提醒"并授予系统通知权限；向系统获取 Push Kit token，在 HubLink
   会话中发 `hub_push_register {token, provider:'hms', env, appVersion}`（建议新增帧，走现有
   `hub_encrypted` 通道）；token 刷新时重发，关闭开关时发注销/本地清除。手机无需向 Hub 暴露其他信息。
2. **Hub 侧**：把该 peer 的推送登记与 `trusted_peers.profile_json` 分开存新表（建议 schema v5
   `hub_push_targets(peer_id PK, provider, token_cipher, enabled, updated_at, last_error)`），
   token 视作敏感凭据，落库前用本地密钥加密（可复用 `HubBackupKeyStore` 的密钥保护思路或
   `HubIdentityKeys` 派生的本地密钥）。Hub 只在"有新消息且目标 peer 当前没有 ready 客户端链路
   （或用户显式离开前台）"时，向 `lg-server` 发一次触发。
3. **云端（lg-server）**：新增模块（建议 `hub_push.ts`）：
   - `POST /api/hub/push/register`：Hub 上报/更新目标（`hubId` + 加密后的 token 由服务端存储或
     Hub 每次带上；建议服务端只存当前账号下 `(hubId, peerId, provider, token)`，按 `owner_actor` 绑定归属，参考 `hub_backup.ts`）。
   - `POST /api/hub/push/notify`：Hub 触发。请求体**只含最小元数据**：`hubId、peerId、eventId、
     kind（generic/new_message/task_confirm）、count?`，**不含消息正文、发送者名、主题名、文件名、附件摘要**。
   - Worker 用服务端保存的华为 AGC 凭据换取 access token（缓存），调用 Push Kit REST 下发通知。
   - 服务端执行配额/限流/去重（按 `eventId` 幂等，短 TTL 防重复骚扰）。
4. **手机收到推送**：通知文案只表达"主终端有新消息/有待处理确认"，点击打开 App 重连 Hub 后从
   `hub.db` 拉取权威内容（`history afterSeq`）。推送不携带可展示正文，也不写本地缓存。

### 2.2 Hub 在线判定不变

- 推送只是"提示"，**不参与** `device_status` / online 派生（在线仍只看 HubLink `ready`，
  见 `HubLinkManager`）；推送到达不代表在线，推送失败也不影响消息落库、广播与重连补拉。
- Hub 侧是否触发推送不作为业务门禁；即使推送全失败，业务闭环与现状一致。

### 2.3 隐私与开关

- 一级开关在手机设置页（默认关闭）；开启时展示"仅推送有新消息/待确认的最小提示，不含内容；
  推送需经厂商服务与云端触发"。
- 通知文案与 payload 固定模板，不放 `text`、`sender_name`、`topic.name`、`file.name`；通知渠道
  可设"隐藏详情"。
- 云端只保存推送路由所需 token 与归属，不保存消息内容（与 relay/blob/backup 的"云端不见明文"一致）；
  文档需说明 token 属于设备凭据、退出/注销/撤销 peer 时删除。
- 撤销 peer（`HubPeerStore.revoke`）或移除设备时同步删 `hub_push_targets` 并调用云端注销，防止
  旧设备继续收提醒。

### 2.4 失败降级

- 无 Push Kit 权限/用户拒绝/无网络/token 失效：静默失败并记录诊断（`status.json` 可加
  `push{enabled, targets, lastError}`，不落 token 明文）；手机再次打开 App 后正常重连补拉。
- 云端 Push 接口不可用：Hub 侧退避重试、丢弃过期事件；不阻塞任何聊天/任务路径，不做离线队列。
- 多条消息合并：同一短时间窗口内按 `hubId+peerId` 合并为一条（避免刷屏），由 Hub 或云端限流。

## 3. 合规与成本评估

- **厂商依赖**：鸿蒙端只能用华为 Push Kit（需 AGC 项目、应用签名/包名 `com.dobuilder.primary`、
  开通 Push 权益、配置服务端凭据）；换厂商/海外/其他平台需另接，非跨平台统一方案。
- **云资源**：`lg-server` 新增路由、凭据 secret、token 缓存与少量 D1 记录（若存 token）；Cloudflare
  Worker 出站请求华为 API。成本主要是 AGC 推送配额/可能的商业化额度与运维复杂度，**需在立项前按
  实际用户量确认**（待验证）。
- **合规**：系统通知权限需用户主动授权并说明用途；推送 token 与设备标识的收集/存储/删除需在隐私
  政策列明；中国大陆需遵循个人信息保护相关要求（最小必要、可关闭、可注销）；token 不得用于追踪。
- **安全**：服务端保存的 AGC 凭据与推送 token 必须加密/受控访问；notify 端点必须校验 Hub 归属
  （`hubId` 对应 `owner_actor`，参考 `hub_backup.ts` 的读归属逻辑），防止被滥用发推送。
- **待验证**：华为 Push Kit 在目标 HarmonyOS API 版本（工程 `compatibleSdkVersion 6.1.1(24)`）
  的 ArkTS 接入方式、token 获取与通知权限 API、后台/被杀进程下的到达率与配额限制。

## 4. 结论与待办

结论：

- **不纳入首期实现**（P5 可选、默认关闭）。
- 若立项：**建议**采用"HUB 触发 + 云端最小元数据转发 + 华为 Push Kit"；**不推荐**任何携带消息正文、
  发送者、主题名或附件信息的 payload；**不推荐**让推送参与在线判定或消息存储。

待办（未来立项时）：

- [ ] 手机端：Push Kit 接入原型、权限引导、token 获取/刷新、设置页开关、注销流程。
- [ ] 协议：定义 `hub_push_register` / `hub_push_unregister` 帧并写入 `core/chat_core`（`hub_protocol.dart`）与手机 `HubPure.ets`。
- [ ] Hub：`hub_push_targets` schema 迁移、触发条件（仅无 ready 链路时）、合并节流、撤销清理、诊断字段。
- [ ] 云端：`lg-server/src/hub_push.ts`（register/notify/unregister、归属校验、幂等与限流、AGC token 缓存）+ 对应 D1 迁移。
- [ ] 合规评审与成本测算；端到端真机验证到达率与失败降级。

风险：

- 厂商推送到达率不可控、可能被系统省电策略延迟；用户若依赖提醒需明确"尽力而为"。
- 云端新增 token 存储扩大隐私面，需严格最小化与撤销清理。
- 与现有"云端只见密文/不落业务"边界需在文档和审计中保持清晰，推送只在云端产生元数据触发，不改变消息权威位置。
