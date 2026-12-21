# ADR：用户积分与组团信息

- 状态：已采纳（2026-12-18）
- 关联：`doc/account-server-feasibility.md`（风险 #9「来组团定位不清」）、`doc/ui-conventions.md`（群组不占一级导航、终端聊天室非多人社交）

## 背景

云端分组需要新增一个「组团信息」栏目：用户发布拼团/组队公告（如 Open Code 拼团），设定目标人数与有效期，其他人报名；满员则成团并自动建一个群聊，到期人数不足则失败。发布与报名都消耗积分，积分通过每日签到获得。

本 ADR 先定规则与边界，再落实现。这是跨用户 UGC 与站内虚拟资产的引入，和既有的「一人多终端、非多人社交」约定不同：公告与群聊是**跨用户**的，账号体系（`users` + Bearer session）已经为此提供了身份基础，共享聊天室（`shared_rooms` / `SharedRoom` DO）提供了群聊基础，二者都直接复用，不新建平行体系。

## 决策

### 1. 积分

| 项 | 规则 |
| --- | --- |
| 获取 | 每天签到 +1 分；按 Asia/Shanghai 自然日判定，一天最多一次，重复签到返回当天已签到 |
| 属性 | 仅站内消耗，**不可转让、不可兑现、不可提现、不可抵扣真实货币** |
| 发布消耗 | **1 分 = 1 天有效期**，发布时一次扣除，任何情况不退 |
| 报名消耗 | **1 分/次**，报名时一次扣除，任何情况不退 |
| 余额 | 签到只增、发布/报名只减；不做冻结/托管三态，结算不涉及积分变动 |

**为什么报名失败不退**：积分不可兑现，失败扣除的是销毁，发布者无法借此获利，不存在「假团薅积分」的套利动机。收益是账本无需托管状态，且报名有真实成本，杜绝随手占坑。代价是用户报名后若不成团会损失积分——必须在报名前明确提示「报名即消耗，不成团不退还」。

**为什么放弃「积分越多有效期越长」**：那是准入限制而非定价，会让新用户无法发长团，与冷启动目标冲突。改为按时长明码标价（1/3/7 天），用户预期清晰。

### 2. 组团信息

| 项 | 规则 |
| --- | --- |
| 人数 | 目标人数 N 含发布者，N ∈ [2, 200]；发布者默认参团并占 1 席，可报名席位 = N-1 |
| 有效期 | 发布时刻起 N 天 × 24 小时（绝对时间戳 `expiresAt`），不是自然日；避免傍晚发的团只活几小时 |
| 发布频率 | 同一用户同时最多一条 `open` 状态的信息；结算（成功或失败）后立即释放，可发下一条 |
| 报名 | 每人每团一次（唯一键 `post_id + user_id`）；禁止发布者报自己的团 |
| 成团 | 报名人数达到 N-1 时**立即成团**（不等到期），建群并把发布者 + 全部报名者写成成员 |
| 失败 | 到期时人数不足，状态置 `failed`，不建群，积分已扣不退 |
| 建群 | 复用 `shared_rooms` + `shared_room_members`，房间名取公告标题（≤24 字）；群聊入口仍统一在「用户聊天室」页 |

**为什么满员即成团**：若等到期才判，报名者要干等数天才知道结果，群也建不起来。满员即成团只改变结算触发点（报名时校验 + cron 兜底），不改变规则本身。

**为什么用「同时一条」替代频率限制**：发布费随时长增长（7 天要攒 7 天签到），再加同时一条约束，垃圾团无法批量淹没列表，无需额外的每日发帖上限。

### 3. 导航

- 在云端分组新增一级入口「组团信息」（`NavSectionId.groupPosts`），遵循用户明确需求；放在「用户聊天室」之后。
- 侧栏 `_rowHeight` 从 30 压到 28，16 项仍能在 760px 默认窗口一屏平铺；更新 `test/app_sidebar_test.dart` 的注释与项数描述。
- 分身端 `_kSatelliteNavOrder` **不加入**——沿用现有约定「云端组在分身只显示终端聊天室」，且组团信息依赖账号会话，分身以「云端 / 用户聊天室」承接即可。
- 成团后的群聊不新增入口，统一出现在「用户聊天室」列表里。

## 数据模型

迁移追加在 `server/migrations/0026_credits.sql` 与 `0027_group_posts.sql`。

```sql
-- 0026_credits.sql
CREATE TABLE IF NOT EXISTS user_credits (
  user_id       TEXT PRIMARY KEY,
  balance       INTEGER NOT NULL DEFAULT 0,
  created_at    INTEGER NOT NULL,
  updated_at    INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS credit_ledger (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id     TEXT NOT NULL,
  delta       INTEGER NOT NULL,           -- 正=签到，负=发布/报名
  reason      TEXT NOT NULL,              -- checkin / publish / join
  ref_id      TEXT NOT NULL DEFAULT '',   -- 关联的 group_posts.id
  created_at  INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_credit_ledger_user ON credit_ledger (user_id, id DESC);

-- 签到按北京时间自然日去重
CREATE TABLE IF NOT EXISTS credit_checkins (
  user_id  TEXT NOT NULL,
  day      TEXT NOT NULL,                 -- Asia/Shanghai 的 YYYY-MM-DD
  created_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, day)
);
```

```sql
-- 0027_group_posts.sql
CREATE TABLE IF NOT EXISTS group_posts (
  id            TEXT PRIMARY KEY,          -- gp_<uuid>
  author_id     TEXT NOT NULL,
  title         TEXT NOT NULL,             -- 1~24 字，兼作群名
  description   TEXT NOT NULL DEFAULT '',  -- ≤500 字
  target_count  INTEGER NOT NULL,          -- 含发布者，2~200
  duration_days INTEGER NOT NULL,          -- 1 / 3 / 7
  cost          INTEGER NOT NULL,          -- = duration_days
  status        TEXT NOT NULL DEFAULT 'open', -- open / success / failed
  room_id       TEXT NOT NULL DEFAULT '',  -- 成团后写入 shared_rooms.id
  created_at    INTEGER NOT NULL,
  expires_at    INTEGER NOT NULL,
  settled_at    INTEGER
);
CREATE INDEX IF NOT EXISTS idx_group_posts_status_exp ON group_posts (status, expires_at);
CREATE INDEX IF NOT EXISTS idx_group_posts_author ON group_posts (author_id, status);

CREATE TABLE IF NOT EXISTS group_signups (
  post_id    TEXT NOT NULL,
  user_id    TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (post_id, user_id)
);
CREATE INDEX IF NOT EXISTS idx_group_signups_user ON group_signups (user_id, post_id);
```

`balance` 与 `credit_ledger` 的写入必须在同一批（`env.DB.batch`）里完成，避免扣了分没流水或反之。签到用 `INSERT OR IGNORE credit_checkins` 判重，插入成功才加分并记流水。

## API 契约

全部走 `userFromRequest`（Bearer session），鉴权失败 401；404/409/403 语义与 `rooms.ts` 对齐。

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/credits/me` | 返回 `{ balance, checkedInToday, today }` |
| POST | `/api/credits/checkin` | 签到；当天已签返回 `{ ok:false, already:true, balance }`（不报错） |
| GET | `/api/credits/ledger?limit=50` | 最近流水 |
| GET | `/api/groups` | 公告列表（`?mine=1` 只看自己发布的），含报名人数、状态、剩余时间 |
| POST | `/api/groups` | 发布 `{ title, description, targetCount, durationDays }` |
| GET | `/api/groups/:id` | 详情（含报名者列表） |
| POST | `/api/groups/:id/join` | 报名，扣 1 分 |
| GET | `/api/me/groups` | 我发布的 / 我报名的（客户端可选，也可由 `/api/groups?mine=1` 覆盖） |

错误码：余额不足 402、已有进行中团 409、重复报名 409、自己报自己的团 400、已过期/已结算 409。

## 结算时机

1. **报名时即时结算**：写入 `group_signups` 后统计人数，`>= target_count - 1` 则在同一批里把 `status` 置 `success`、建群、写成员。条件更新 `WHERE status='open'`，保证并发报名只有一次成功建群。
2. **cron 兜底**：`wrangler.toml` 的 crons 增加每 5 分钟一条，扫描 `status='open' AND expires_at <= now` 的团，逐条 `WHERE status='open'` 条件更新为 `failed`（幂等，重复执行无副作用）。
3. 到期判定全用服务端绝对时间戳，不信任客户端时间。

## 后果

**正面**：身份与群聊零新建；经济模型简单可解释；发布/报名即时扣费，账本无托管态；满员即成团体验好。

**负面与缓解**：
- 报名失败不退积分 → 报名页必须显式提示；后续如投诉集中，可调低报名费或引入「X 小时内撤回」而不是直接改成托管。
- 积分持续通胀 → 先设余额上限 1000（签到达到上限后不再增加，或签到照记但封顶），运行一期看数据再调。
- 跨用户 UGC 的内容治理 → v1 只做长度限制 + 发布频率约束，举报/下架留作后续；ADR 明确这是「信息公告」而非交易撮合，不碰资金。
- 侧栏从 15 项增至 16 项 → 行高压缩，牺牲少量可读性换取一屏可见。

## 备选方案（已否决）

- **报名积分托管、失败退还**：上一轮评审曾建议，但积分不可兑现使套利动机不成立；且引入冻结/解冻三态，复杂度不成比例。否决。
- **改成「用户聊天室」页内 Tab，不占一级入口**：更省侧栏空间，但与用户明确的「云端分组增加栏目」需求冲突。否决，保留一级入口。
- **按自然日算有效期**：傍晚发布的团只能活几小时，体感不公平。否决，改用 N×24 小时。
