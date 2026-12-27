# 分身向主终端写入数据（保险箱 / 资料库）

> 适用范围：Windows / macOS / Linux 主终端与独立分身、同机委托模式。
> 相关契约：`LGroup/core/capability_core/lib/src/shared_capability_specs.dart`、
> `LGroup/core/chat_core/lib/src/chat_data_write.dart`、`lg-server/src/room_data_write.ts`。

## 1. 能力契约（默认关闭）

| 聊天动作 id | canonical id | 风险 | 默认 | 说明 |
|---|---|---|---|---|
| `vault.entry.create` | `data.vault.entry.create` | sensitive | 关闭 | 向主终端保险箱**新增**一条密码凭据；不开 `cliReadable`，不修改/删除已有凭据，不返回密码或密钥值 |
| `library.import` | `data.library.import` | standard | 关闭 | 按现有后缀规则落桶、按内容去重导入主终端资料库；不返回本地绝对路径 |

- 唯一真源：`kCanonicalCapabilityIds` + `kSharedCapabilitySpecs`（`capability_core`），
  主终端 `BotCapabilities` 与 worker `dataWriteCapabilities` 都从它投影，worker 副本由
  `lg-agent-worker/tool/sync_packages.sh` 同步，漂移由 `check_packages_sync.sh` 拦截。
- 能力开关：主终端「本机助手 → 能力设置」逐项开启，默认关闭；写策略
  `BotWritePolicy.alwaysConfirmActionIds` 与 `everyTimeConfirmActionIds` 都包含这两项，
  即使信任某成员或远程应用会话处于 10 分钟免确认窗口，也**每次都要确认**。
- 云端白名单：`kPrimaryDataWriteCapabilities`（Dart）与 `DATA_WRITE_CAPABILITIES`（TS）只含
  上述两项 canonical id；服务端不解析业务参数、不落盘、不持有私钥。

## 2. 两种传输路径

### 2.1 同机委托模式（host 能力）

主终端 `BotCapabilities._createVaultEntry` / `_importLibrary` 直接调用
`SatelliteDataWriteService.execute(transport: 'delegated')`：

- `vault.` 前缀已加入 `kDelegatedHostCapabilityPrefixes`，
  `_delegatedHostRegistration()` 会把两条 spec 随 `host.register` 下发；
- 参数校验、保险箱解锁检查、确认卡片、幂等与审计只实现一次；
- `library.import` 接收本机绝对路径（同机直用），由 `SatelliteDataWriteService`
  校验后调用 `LibraryService.importPaths`。

### 2.2 独立分身模式（云端 E2E 中继）

```
分身 DataWriteClient              云端 Room                     主终端 SatelliteDataWriteRelay
  terminal.key.get ─────────────► 读 device_bots.公钥 ──────────► (设备档案上报 terminalWritePublicKey)
  ◄────────────────────────────── terminal.key.result(publicKey)
  data.write(envelope) ─────────► 白名单 + 路由 + 120s 超时 ───► X25519 解密 → 写服务 → 确认卡
  ◄────────────────────────────── data.write.result
  data.upload.begin/chunk/finish ► 同 requestId 同连接 + TTL ──► 逐片解密落临时文件 → 导入资料库
  ◄────────────────────────────── data.upload.ack / data.upload.result
```

- 密钥：主终端首次启动生成 X25519 密钥对，私钥经 `SecretProtector` 加密保存在
  `<数据目录>/chat/terminal_write_key.json`；公钥随 `device` 档案上报，服务端落到
  `device_bots.terminal_write_public_key`（43 字符 base64url 校验）。
- 信封：`v1.<ephPub>.<nonce>.<cipher+tag>`（X25519 + HKDF-SHA256 + AES-256-GCM），
  编解码在 `chat_core/chat_data_write.dart`，Flutter 与 worker 共用同一份。
- 分片上传：分身按 256 KB 分片读取本机文件，逐片加密并等 `data.upload.ack` 后再发下一片；
  服务端限制信封 ≤512 KB、分片索引 ≤4096、TTL 10 分钟；主终端限制单文件 ≤200 MB
  （分身侧默认 ≤90 MB 与 R2/服务端上限对齐），只按文件名在临时目录重组，不接收分身路径。

## 3. 主终端写入服务（`SatelliteDataWriteService`）

依赖通过 `vaultRepositoryProvider` / `libraryServiceProvider` 注入，确认经
`SatelliteWriteConfirmer` 注入；同机委托与云端中继共用同一实例契约：

1. **校验**：capability 白名单、开关、必填字段、`options` 禁止 `cliReadable`；
   `library.import` 只接受绝对路径，解析符号链接后二次校验，拒绝 `do_builder.db`、
   `vault_folders`、`vault_workspaces`、`library` 目录。
2. **确认**：弹窗/`BotWriteConfirmation` 只展示标题、分组、账号、文件名与大小；
   绝不把 `password`、`secret` 选项或本地绝对路径放进 `target`。
3. **幂等**：按 `requesterTerminalId|requestId|capabilityId` 缓存成功结果 10 分钟；
   失败结果不缓存，允许重试。
4. **审计**：`AppLogger` 只记能力 id、传输模式、发起方、结果码与计数，不记参数与内容。

## 4. 确认文案

- 云端中继（主终端弹窗）：「分身请求{添加保险箱凭据 / 导入到资料库}」，
  正文说明「{发起方} 请求对这台设备执行「…」」＋ 非秘密摘要 `target`。
- 同机委托（聊天确认卡片）：沿用 `BotWriteConfirmation`，`actionLabel` 与 `target` 同上。
- 用户拒绝统一返回 `denied`；确认异常按拒绝处理（fail-closed）。

## 5. 门禁与测试

- `LGroup/core/chat_core`：`dart analyze lib test`、`dart test`（E2E 信封编解码与帧契约）。
- `LGroup/core/app_kit`：`dart analyze lib test`、`dart test`（写服务校验/确认/幂等/路径/审计，
  中继分片上传与密钥存取）。
- `lg-agent-worker`：`dart analyze`、`dart test`（writer 客户端、分片上传、能力声明与共享包同步）。
- `lg-server`：`npm run typecheck`、`npm test`（canonical 映射、帧校验、公钥校验、结果回帧）。
- 共享包同步：`bash lg-agent-worker/tool/check_packages_sync.sh`（`capability_core` / `chat_core`）。
