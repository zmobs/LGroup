# 「分身对话」命名与概念模型方案审查（v5 · 定稿）

> 状态：审查意见 v5（2026-12-20，第四轮答复已吸收，方案定稿）｜ 对照基线：当前工作分支 `feature/files-section`

> **2026-12-22 变更（覆盖本文件中的标签相关拍板）**：应用标签功能已下线（`app_tags` 表、
> `PUT /api/admin/apps/:id/tags`、`AppDefinition.tags` 一并删除）。分类改为单一的
> **应用类型** `kind: smart | ordinary`，写进已签名定义，只由管理员在发布定义时设置；
> 只有智能应用能搭配远程分身对话。下文涉及标签的第 3 / 13 / 17 条及 §1.2 仅作历史记录。
> 当前契约以 [satellite-dialog-design.md](./satellite-dialog-design.md) §4.2 为准。
> 正式设计稿见 [satellite-dialog-design.md](./satellite-dialog-design.md)（本文件保留审查过程与历次拍板）。
> 相关：[ui-conventions.md](./ui-conventions.md) §2、[terminal-management.md](./terminal-management.md) §0、
> [remote-app-session-design.md](./remote-app-session-design.md)、[app-center-plan.md](./app-center-plan.md)、
> [cross-device-bot-design.md](./cross-device-bot-design.md)。

## 0. 已拍板

### 第一轮
| # | 结论 |
| --- | --- |
| 1 | **大厅保持纯洁**：只允许文本/文件，不允许发送指令。 |
| 2 | **任务群** 本期不动。 |
| 3 | **其他行为统一归入「分身对话」**；`remote-agent` 为空 = 主终端通过分身控制器（worker-proxy）下发指令。 |
| 4 | 内部名 `worker-proxy`。 |
| 5 | 每账号 4 个分身份额可为同平台（现状已支持）。 |

### 第二轮
| # | 结论 |
| --- | --- |
| 6 | 大厅旧记录不迁移，直接清除。 |
| 7 | 主终端不特殊处理，主终端内核也是 worker。 |
| 8 | controller 会话：分身对话里首次发消息自动创建/复用该实例的 controller 会话；消息/确认卡/进度卡/结果带 `topicId`。 |

### 第三轮（本轮）
| # | 结论 |
| --- | --- |
| 9 | 命名按 A 案：入口「分身对话」，第一层统一叫「实例」，主终端实例带角色徽标。 |
| 10 | **Agent 源**账号级存储，服务端加密；**多个分身控制器可共用一个 Agent 源**（如一个 kimi key 供多个分身使用），程序逻辑分开、额度共享。 |
| 11 | controller 模式「新开对话」= 真正新开，会话上下文与聊天工具按 topic 隔离。 |
| 12 | 离线/排队语义两模式统一。 |
| 13 | **所有应用都要有标签概念**（公共标签体系），`remote-agent` 是其中之一。 |
| 14 | 必须能获取并展示**远程 agent 的执行状态/进度**（如「思考中」等）。 |

### 收敛后的模型

```
云端
├─ 大厅           纯文本 / 文件，不接指令（旧记录清除）
├─ 分身对话       与任一 worker 实例的对话（主终端实例 2 + 分身实例 3）
│   ├─ 实例（带 主终端/分身 徽标）
│   │   ├─ 分身agent（派生：实例 + 已装应用；或虚拟「分身控制器」节点）
│   │   │   └─ 会话（ChatTopic, dialogMode=remoteAgent | controller）
│   └─ 会话状态：排队中 / 思考中 / 执行中 / 等待审批 / 已完成 / 失败 / 已取消
├─ 任务群         本期不动
└─ 用户聊天室     不动
```

---

## 1. 本轮三个新结构

### 1.1 Agent 源（agent source）——账号级、加密、多对一
```
agent_sources
  id, user_id, name, provider/base_url, model, api_key_enc, created_at, updated_at
worker_proxies.instance_id ──► agent_source_id     // 多个控制器可引用同一个源
```
- **加密**：沿用 `server/src/accounts.ts` 的 `encryptSecret/decryptSecret`（AES-GCM，密钥来自 `AUTH_SECRET`），
  库里只存密文（`api_key_enc`），接口永不回显明文；编辑时留空=不修改。建议 UI 只展示尾号。
- **取用路径**：LLM 调用发生在主终端侧，主终端需要明文 key。建议「按需拉取」：主终端凭账号/终端凭据
  调账号接口取解密后的 key（HTTPS 内存态），**不随房间帧/对话下发**。（已定：只做配置加密备份，不做取用审计/吊销。）
- **共享额度**：多个 proxy 引用同一源 → 共用同一个 key 的供应商额度。
  （已定：只共用供应商额度，服务端不做计量/限流。）
- 与现有「智能代理」全局 `LlmConfig` 的关系：建议 proxy 缺省回落全局，配置了源就覆盖。

### 1.2 应用标签（所有应用）
- `AppDefinition` 增 `tags: string[]`（默认空）：
  - `builtin`：在 `config/apps/*.json` 写标签；
  - `adminPublic`：管理员维护标签（改后重新签名 + `tool/apps/build_snapshot.dart --check`）；
  - `personal`：用户给自己应用打标签。
- `remote-agent` 作为**保留标签**（规范 id，界面可显示「远程 Agent」），用于筛选/分类；
  **资格判定仍以动作级 `remoteSession/sessionResume/projectDirectory` 为准**，标签不参与准入。
- （已定）所有应用都有标签；应用只由管理员上传、标签只由管理员编辑；`remote-agent` 保留标签，
  只做筛选，不参与准入。

### 1.3 远程 agent 执行状态 / 进度（本轮新增范围）
原来 `remote-app-session-design.md` §10 把「长时运行 / 流式进度」列为不在本期；现在明确要展示。
- **现状约束**：`AppInvoker` 目前是 `Process.run` 一次性收集 stdout，结束后才 `_extractReply`；
  要出「思考中」必须改成 `Process.start` + 逐行读 stdout，边跑边解析。
- **事件来源**：OpenCode `--format json` 是行式事件流（已有 `_decodeLines` 基础）；WorkBuddy 是否支持
  流式输出（如 `--output-format stream-json` 之类）**必须在本机 `--help` 实测后再写 spec**，不能猜。
- **归一化状态**：建议 `phase: queued | thinking | tool_call | working | waiting_approval | done | failed | canceled`，
  每帧带 `{taskId, topicId, phase, label, note?, seq}`，适配器把各应用事件映射到 phase；
  不支持流式的应用只给粗粒度「执行中 → 完成/失败」。
- **传输与持久化**：执行端 → 服务端 → 房间按 topic 广播（复用/扩展现有 progress 帧），
  服务端保留每任务最新进度（`progress_json` 已有），终态清除；帧要节流（如仅 phase 变化或 ≥500ms）
  且带序号防乱序。
- **UI**：会话列表显示状态徽标；会话内展示进度卡（可复用 `ChatProgressBody`）；重进会话能看到当前状态。
- （已定）取消尽量支持；流式进度取决于 OpenCode / WorkBuddy 等应用能力，实测后按动作声明；
  部分输出不整段展示，只展示归一化 phase 与简短 label。

---

### 第四轮（定稿）

| # | 问题 | 结论 |
| --- | --- | --- |
| 15 | 共享额度口径 | **只共用供应商 key 的额度**；服务端不做计量/限流，不按 Agent 源记 token/请求数。 |
| 16 | key 取用方式 | **从简**：服务端只做配置的加密备份，不要求取用审计、一键吊销等额外机制。 |
| 17 | 标签维护 | 应用**只有管理员能上传**，标签也由**管理员编辑**；`remote-agent` 为保留标签。个人应用不可自行打 `remote-agent`，也不影响任何准入逻辑。 |
| 18 | 进度细节 | 取消「最好能支持」，是否支持流式进度取决于 OpenCode / WorkBuddy 等 agent 自身能力（实测后按动作声明）。 |
| 19 | 大厅清零清单 | 确认按 v3 清单执行（大厅消息 + bot 回复/确认卡/进度卡 + 未终态 task/confirm/agent_run，重置 `reads.last_seq`，清客户端缓存）。 |
| 20 | 状态口径 | 确认两维：会话生命周期（进行中/已结束）+ 当前轮次执行态，不新增独立 `sessionStatus`。 |
| 21 | 分身agent 形态 | 确认派生视图 `(instanceId, 应用定义, 动作)`，不做持久实体。 |

**未决问题：无。** 定稿设计见 [satellite-dialog-design.md](./satellite-dialog-design.md)。
