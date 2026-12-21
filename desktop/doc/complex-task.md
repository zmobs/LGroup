# 远程应用会话（Complex Topic，旧称复杂任务）

> 2026-12-13 新增；2026-12-17 起界面术语改为「远程应用会话」，并按
> [remote-app-session-design.md](./remote-app-session-design.md) 补齐按应用定制的
> 运行参数、动作级资格标志、OpenCode 会话续接与目录强校验。本文记录原始模型，
> 冲突处以设计稿和实施记录为准。
>
> 任务群保持不变；远程应用会话是并列的第二种会话形态。

## 1. 定位

**远程应用会话 = 唯一执行分身 × 一个应用动作 × 一个项目 的持续对话。**

场景：在主终端上，以分身身份调用分身本机安装的应用（例如 WorkBuddy），
在一个项目目录里一轮一轮地聊下去。主终端只负责输入和看结果，应用、目录、
会话都在那台分身上。

与任务群的分工：

| | 任务群（`kind=group`） | 远程应用会话（`kind=complex`） |
|---|---|---|
| 场景 | 多终端共享上下文，分身 A 要知道终端和其他分身的上下文 | 单分身 + 单应用 + 单项目，长期对话 |
| 终端 | 多个（≥1） | **恰好 1 台**（执行分身；主终端是操作者，不入名单） |
| 应用 / 项目 | 可选 | **必选**，且动作必须带 `instruction` 参数 |
| 触发 | `@` 助手才派发 | **每条消息直达应用**，不用 @ |
| 上下文 | 群内共享历史 | 应用会话续接（`--resume`） |
| 可见性 | 房间内共享（L1 未实现） | 只有创建者与执行分身 |

两者共用同一套时间线、分页、归档与 30 天清理：数据仍是 `topics` 一行 +
`messages.topic_id`，没有第二套存储。

## 2. 领域模型

`ChatTopic` 新增三个字段（`packages/chat_core/lib/src/chat_models.dart`）：

- `kind`：`group` / `complex`；旧数据没有该列，一律按 `group` 处理。
- `actionId`：远程应用会话绑定的应用动作（如 `workbuddy.run`），任务群为空串。
- `appSessionId`：远程应用会话续接的应用会话 id，由服务端保管。

服务端 `topics` 表补 `kind` / `action_id` / `app_session_id` 三列
（`CREATE TABLE` 与 `ensureColumn` 两处都要加，旧库靠后者补）。

## 3. 创建与编辑校验

服务端 `complexBindingError` 一次校验五件事，缺一项就拒绝：

1. `participants.length === 1`；
2. `appId` 与 `actionId` 非空，且动作前缀属于该应用（`actionId.startsWith("$appId.")`）；
3. `projectId` 非空，且存在于项目注册表；
4. 那台**执行终端自己上报过**这个项目（`projects.terminals` 含它）；
5. 目标分身的 `app.invoke` 子动作清单里有这个动作，且 `parameters.required`
   含 `instruction`——远程应用会话把消息文本原样当指令，没有它就无处落。

编辑走同一份校验：先算「改完是什么样」再校验，不允许把必填项清空。
绑定（应用/动作/项目/执行终端）任一变化都会清空 `app_session_id`：换了坐标
就不是同一段对话了。

### 3.1 名称（可自动生成）

任务名称**可以留空**：客户端按「应用 · 项目」生成（如 `WorkBuddy · DoBuilder`），
撞名加「（2）」，并按服务端上限截断到 24 字（`buildComplexTaskName`，
`lib/screens/topics_page.dart`）。用户填了就用用户的，不覆盖。

默认名必须在客户端生成：服务端对空名只回落到「新主题」，列表里认不出是哪个任务。

表单里的位置也是规定：**名称排在最后、标成「任务名称（可选）」、不自动聚焦**。
放在最前面会被当成唯一必填项——用户填完名字才发现还缺终端／应用／动作／工程，
只会觉得这个界面坏了。

### 3.2 表单结构与空态

远程应用会话表单的字段顺序固定：**执行终端 → 应用 → 动作 → 项目 → 任务名称（可选）**。

- 候选动作只从「目标分身已上报、且带 `instruction` 参数」的动作清单里取；
  一个候选都没有时**不再摆一张只剩名称输入框的表单**，而是显示空态
  （`EmptyState`）：标题「现在还不能创建远程应用会话」+ 分档原因文案，
  同时把「创建」按钮置灰。理由很直接：没有可选项时那句
  「必须选择执行终端、应用和动作」等于无解。
- 空态文案按卡住的层级分档（没有分身／全部离线／没开 `app.invoke`／
  没上报带 `instruction` 的动作／应用未标记支持远程应用会话），别再共用一句；
  有在线但不可执行的分身时**点名设备与本机版本**，并说明「在线只代表有连接，
  无头 Agent 没有 `app.invoke`」。判定统一收在
  `lib/services/chat/complex_task_readiness.dart`，终端实例行读同一份。
- 弹窗**不等工程清单就先出来**：清单要打网络与 Git，等它回来才弹窗会让
  「点新建」像卡住好几秒。弹窗打开后后台读清单，项目位置显示「正在读取工程…」；
  清单没读完时不允许创建远程应用会话（工程是必填项），任务群不受影响（项目可选）。
- 动作下拉显示目录里的中文短名（「执行 WorkBuddy 任务」），不显示
  `workbuddy.run` 这种 id。

### 3.3 失败必须可见

创建/编辑/改名/归档失败时服务端回 `error.code == 'topic'`，客户端走
`ChatSession.onTopicError` → `ChatPage` 的 `showAppError`。这条回调不能断：
表单在本地校验通过后就关窗，失败若不提示，用户看到的就是「点了创建、没有任何
变化」，很容易误判成「创建成功但界面没刷新」。

## 4. 派发链路

```
主终端发消息（带 topicId）
  → room.ts: selectedTopic.kind === 'complex'
  → dispatchComplexMessage()
      · 只认 server_owner 发起
      · 找 ownerTerminalId === participants[0] 的分身 bot
      · 校验在线、app.invoke 已开放、项目已上报
      → 建 bot_task（actionId = app.invoke，
                     args = {app, action, args:{instruction: 消息文本}}，
                     sessionId = topic.appSessionId）
      → 投给那台分身的 agent 连接
  → 分身 RemoteBotAgent._runStructuredTask()
      → BotCapabilities app.invoke → AppInvocationService
      → 结果回传（带上新的 sessionId）
  → 服务端写回 topics.app_session_id
```

不经过 `bot_parse`：动作在创建时就定死了，模型没有选择空间，也就不会编参数。

## 5. 会话续接

`AppInvocationService.invoke(..., resumeSessionId:)`：

- 传了 `resumeSessionId` 就拼 `--resume <id>`，并且**不写本机按应用的全局会话**
  ——否则两个远程应用会话会互相覆盖；
- 没传就沿用旧行为（owner 在「应用」页开的「复用上次会话」）；
- 结果里的 `AppInvokeResult.sessionId` 由 `app.invoke` 的 JSON 回传，
  `RemoteBotAgent` 随 `bot_response` 一起发回，服务端写回主题。

## 6. 确认策略

- 服务端**不再叠确认卡**：远程应用会话的 `bot_task.approval = 'trusted'`。
- 执行端本机闸门：`app.invoke` 属于 `alwaysConfirmActionIds`，仍然每次都要过
  `_requestWriteConfirm`；但用户点过一次确认后，`BotWritePolicy` 记一条
  `complex|<topicId>|<actionId>` 的 **10 分钟**窗口（`complexGrantMinutes`），
  窗口内同一任务、同一动作直接放行。
- 窗口按任务隔离：换远程应用会话、换动作、过期都要重新确认；「撤销全部临时授权」
  会一并清掉。

## 7. 可见性（1:1 隔离）

`canSeeTopic(topic, terminalId)`：远程应用会话只有 `createdBy` 与 `participants` 可见。
四处过滤缺一不可：

1. `broadcastMessage`：新消息只发给可见连接（`broadcast` 会泄漏）；
2. `broadcastTopics` / `topic_list` / `ready.topics`：列表按连接过滤；
3. `topic_messages`：读不到时间线，直接回错误；
4. `ready.history` / `handleHistory`：首屏与向前翻页都要过滤。

发消息时也会校验：不在名单里的终端发不进远程应用会话。

## 8. 边界与已知限制

- **执行端必须支持 `app.invoke`**：Flutter 主力端与无头 daemon 现在共用
  `packages/app_core` 的 `AppInvoker`；daemon 注册 `app.invoke` 后，可执行集合是
  「账号启用清单 ∩ 本机安装 ∩ 平台支持」。应用需先在主终端「应用」页配置过
  （配置即启用），daemon 通过 `apps list --json` 可查；未安装返回 `notInstalled`，
  不会自动安装。
- **一个远程应用会话一段会话**：不支持在一个任务里切多个应用；需要并行就建两个任务。
- **任务群的 L1 仍未实现**：远程应用会话做了 1:1 过滤，任务群维持房间广播。
- **主终端换人**：远程应用会话只认 `server_owner` 发起；主终端变更后旧任务仍在原点，
  新主终端也能接着发（归属按创建者 + 执行终端判定）。

## 9. 排查

- 界面：左侧「群组」分「任务群 / 远程应用会话」两段；远程应用会话 tile 显示
  应用 · 项目 · 最近活动。
- 创建成功会**直接切进新会话**：`topic_created` 只带单条 `topic`（不是整份名册），
  客户端按单条 upsert 后再 `selectGroup`；别再按 `map['topics']` 解析那一帧。
- 看不到新任务时先看有没有红色错误提示：`error.code == 'topic'` 的拒绝文案
  会原样弹出来（项目未上报、动作不带 instruction、只能由主终端发起……）。
- 服务端错误文案即原因：`远程应用会话只能由主终端发起`、`…当前离线`、
  `那台分身上没有动作 …`、`执行终端还没有上报项目 …`。
- 终端实例展开后直接列出「执行终端 = 这台」的远程应用会话，点一项即回到原会话
  （复用，不新建）；在线但不可执行的分身会在实例行标出原因（如「未开放
  「调用应用」」）。无头 Agent 只有 presence，不能跑远程应用会话，需要启动带界面的
  分身端。
- 界面报「没有可用的执行终端」但设备抽屉里有在线分身时，先核对版本而不是能力：
  前端从 `capabilitySpecs[app.invoke].actions` 取「应用 + 动作」，旧服务端
  （`1b1e160` 之前）会把 `actions` 整个过滤掉，旧分身端也不会上报它。先后顺序是
  `curl <server>/api/version` 确认线上 commit ≥ `1b1e160`，再确认分身端构建同样够新。
  空态文案已按「没有分身 / 全部离线 / 没开 app.invoke / 没上报带 instruction 的动作 /
  应用未标记支持远程应用会话」分档，照抄那一句就能定位卡点。
- 新建对话框「点新建 → 弹窗出现」慢：清单要打网络（`/api/me/inventory`）并逐个工程
  跑一次 Git 读远程地址。现在弹窗不等清单（后台读，项目位置显示「正在读取工程…」），
  清单请求与 Git 查询并行；清单还有 30 秒保鲜期，反复开窗不重复打网络。
  仍然慢就查 `/api/me/inventory` 的响应时间与本机 Git 是否在 PATH 里。
- daemon 托管的界面走 `AgentChatHost.snapshot()` → `_deviceToJson`；给
  `ChatCapabilitySpec` 加字段时两处要一起加，`test/chat_dual_host_consistency_test.dart`
  会比对终端的 `capabilitySpecs`（含 `actions` 与 `risk`）。
- 客户端日志 tag：`RemoteBot`（确认与执行）、`AppsInvoke`（应用调用与会话 id）。
