# 账号与云端数据源约定

账号相关状态与全部网络接口数据只有一个读模型：`AccountController` + `AccountDataStore`
（`core/app_kit/lib/services/chat/account_controller.dart`、`account_data_store.dart`）。

## 边界

- **账号/云端数据进 AccountDataStore**：会话/资料、房间目录、设备列表与配额、
  终端名额与配额、产物索引、应用/工程/插件清单、积分概况、组团信息，以及聊天连接
  下发的设备能力/群列表快照（`attachChat`）。
- **本地领域数据自管**：日记、音乐、资料库、保险箱、任务中心、数据大盘、文件阅读、
  提醒内核、插件运行时、SSH 服务配置、LLM 配置不依赖账号，保留各自领域存储。
- **传输服务降级**：`AccountService`、`PairingService`、`InventoryService`、
  `ArtifactIndexService`、`EnrollService` 只做协议调用，不持有页面展示状态。
  页面不直接调用它们；写操作经 `AccountController` 暴露的方法，成功后由 controller
  刷新对应域。

## 统一规则

1. 所有域按 `serverUrl|userId` 隔离；未登录（`AccountService.signedIn == false`）时
   `loadX` 直接返回空/默认值，不发起任何网络请求。
2. 先读本地快照立即渲染，再按域 TTL 在后台刷新（stale-while-revalidate）。
3. 同域同刻只有一个请求在飞（单飞）；刷新失败保留旧快照，只记录 `error`。
4. 登出 / 换账号清空内存与 `account/account_data.json`，不缓存 token。
5. 聊天实时快照由 `AccountController.attachChat(chat)` 统一写入，页面读
   `data.chatDevices` / `data.chatTopics` / `data.chatControl`，不要自己拼连接状态。
6. 新增云端域时同时补：store 字段/getter/`loadX`/`refreshX`、持久化（业务域）、
   `_resetMemory`、对应 controller 写方法（成功后刷新域）与测试。

## 页面与门禁

- 依赖账号的分区在 `NavSection.requiresAccount` 声明；未登录时侧栏显示锁定态，
  点击弹登录框，主壳渲染层也有兜底锁定面板；退出登录自动回到本地分区（数据大盘）。
- 分身页的在线/名额、能力就绪、被控前置检查统一读 store（名额、聊天快照），
  不再各自读终端凭据或聊天连接。
