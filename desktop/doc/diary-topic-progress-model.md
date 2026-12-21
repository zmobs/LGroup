# 主题（Topic）与进展模型重构方案（草案）

> **已被 `diary-page-model.md` 取代（2026-12-15）**：主题进展不再寄居在碎片/页上，
> 改为 `topic_records` 独立记录；页头不再写 `topic/deltas`。下文保留历史设计记录。

> 状态：Phase 1–4 已实施（2026-11-28）；D6 定为只做累计值、不做时间范围统计。
> 实施中调整：为保护历史迁移的时序，数据层**保留** `segment:log` 的读写能力作为垫片，
> 不在模型层删除 `DiarySegmentLog`；"去 logs"体现在编辑弹窗不再编辑/展示进展
> （保存时原样带回旧 logs），新文件自然不再产生 log 标记。
> **后续调整（2026-12-07）**：主题改为**数据库记录**（`topics` / `topic_variables`），
> 碎片用稳定 `topic="tp_xxx"` 归属，`global` 退役；详见 `doc/diary-topic-entity.md`。
> 本文 §2 的 P1/P4–P8 与 §4.5 的定点数结论继续有效，§4.2「字段名保持 global」废止。
> 核心目标：把"全局 Segment"重定位为**主题（Topic）**；把"进展"从 Segment 的内部
> 字段升级为 Segment 之间的**归属关系**——普通 Segment 可以挂到某个主题下，成为它
> 的一条进展；Segment 本身不再内嵌 `logs`。主题可定义一组**数值变量**，每条进展
> 携带各变量的增量，主题详情按增量汇总出统计值（支持负数，可用于记账）。
> 关系：本方案是 `diary-segment-model.md` Phase 5 的后续调整，不推翻其 §1–§10 的
> 定论（Markdown 是真相、DB 是可丢弃索引、D4 存名字），只改"全局"与"进展"两处语义。

## 1. 背景与动机

Phase 5 把历史 Topic 折叠成全局 Segment：每个 Topic 变成一个 `global="1"` 的 Segment，
成员 Segment 的文字成为它的 `logs`（进展）。这套"全局 Segment + 内嵌进展"的模型有三个
实际的别扭之处：

1. **进展不是一等公民**。它嵌在主题 Segment 文件里，没有自己的日期归属、不能被单独
   搜索/打标签/跳转/引用，也不出现在任何一天的日记时间线里。
2. **"全局"是个抽象的名称**。用户关心的是"这是一个长期主题"，而不是"它可跨日期"。
   全局只是实现手段，被当成了概念本身。
3. **Segment 职责过载**。Segment 既要装当天的一段内容，又要装一个主题的多条进展，
   两者共用编辑弹窗里同一个行组件，语义混杂。

重构后：**主题是一种身份，进展是一种关系，内容永远是 Segment**。

## 2. 已定决策

| 编号 | 决策 | 结论 |
|---|---|---|
| **P1** | 进展 Segment 是否保留当天日记归属 | **双归属**：既是当天日记的一段，又通过 `topic` 出现在主题时间线；内容不挪窝，只加归属字段 |
| **P2** | 主题用什么承载 | **复用全局 Segment**：`global="1"` 升级为"这是主题"，不新建文件类型、不重构索引 |
| **P3** | 交付顺序 | **先出方案文档**，评审通过后再分阶段实施 |
| **P4** | 普通 Segment 是否保留 `logs` | **去掉**：不再创建、不再编辑；旧文件的 `logs` 一次性迁出，解析层保留只读垫片 |
| **P5** | `topic` 存名字还是 id | **存名字**（沿用 D4）：文件自描述，删库可重建；主题改名走一次性重写 |
| **P6** | 主题变量的当前值是否落盘 | **不落盘，纯派生**：主题只定义变量，进展只记增量，当前值 = 所有增量之和，随时可从文件重算 |
| **P7** | 数值精度 | **定点数**：变量定义带小数位，增量按 `10^小数位` 缩放到整数再累加，规避浮点误差 |
| **P8** | 负数 | **支持**：增量可正可负，支出记负数；汇总不做非负校验 |

## 3. 目标模型

| 概念 | 是什么 | 基数 | 一句话边界 |
|---|---|---|---|
| **Segment** | 唯一内容原子：`标题(可选) + 正文`，零个或多个 | 一天 N 个 | 只有 Segment 装内容；默认无状态、无主题 |
| **主题 Topic** | 带 `global="1"` 的 Segment，标题即主题名 | 少量 | 身份标记，不装进展列表；正文可写主题说明、可定义变量 |
| **进展** | `topic` 指向某主题的普通 Segment | 0..N | 不是一种实体，是 Segment 上的一个归属字段 |
| **主题变量 Variable** | 主题上定义的一个具名计量项（含单位、小数位） | 一个主题 0..N | 只定义"统计什么"，不存当前值 |
| **增量 Delta** | 一条进展对某变量的数值贡献 | 一条进展 0..N | 可正可负；当前值 = 全部增量之和 |
| **Tag 标签** | Segment / 提醒的轻量标记 | 0..N | 与主题正交，回答"这沾了哪些词" |
| **Reminder 提醒** | 独立的定时提醒 | 独立 | 可引用 Segment，不属于 Segment |

关键推论：

- 主题本身也是一个 Segment，占一个 `seg_xxx.md` 文件，仍存放在创建当天的日期目录下。
- 进展 Segment **留在创建当天的目录和主文件里**（双归属），主题时间线只是 `byTopic` 的
  查询结果，不移动、不复制文件。
- 一个 Segment 最多归属一个主题（沿用 D2"不设多归属"），多样分类用标签表达。
- 普通 Segment 的正文就是它自己，没有"第一条是正文、后面是进展"的层级。
- 主题变量只挂在主题上；只有归属该主题的进展才能贡献该主题的增量。变量的值不落盘，
  重算代价是"读该主题的全部进展文件"，靠 DB 派生索引缓存加速（可丢弃重建）。

### 术语对照

| 旧叫法 | 新定位 |
|---|---|
| 全局 Segment | **主题（Topic）**——`global="1"` 语义升级 |
| Segment 的 `logs` / `segment:log` 块 | 历史概念，迁出为独立进展 Segment |
| 编辑弹窗「新增进展」 | 删除；改为编辑弹窗里的「归属主题」选择器 |
| 侧栏「全局」区 | **「主题」区** |
| 「新建全局 Segment」 | **「新建主题」** |
| 历史话题 `topics` 表 | 已由 Phase 5 清空，本方案不再涉及 |

## 4. 数据模型

### 4.1 Segment 文件头部

```markdown
<!-- segment id="seg_topic_1" title="国债利率" global="1" tags="利率,宏观" created="..." -->
长期关注国债收益率曲线。
```

```markdown
<!-- segment id="seg_progress_1" title="降息观察" topic="国债利率" created="2026-11-12T09:10:00+08:00" -->
今天 10 年期又下 3bp。
```

- `global="1"`：主题身份标记。字段名保持不变（见 §4.2）。
- `topic="主题名"`：进展归属。**存标题名，不存主题 Segment 的 id**。
- `segment:log` 标记：写入端彻底停止；读取端保留解析垫片（见 §4.3）。

### 4.2 字段名：语义重命名，存储保持兼容

**推荐做法（P2 的直接推论）**：存储层继续用 `global="1"` 与 `segment_index.is_global`，
只在代码语义与 UI 文案上改称"主题"：

- `DiarySegmentBlock` 增加 `bool get isTopic => global`，业务代码与新 UI 一律用 `isTopic`。
- Markdown 头部的 `global` 属性继续写、继续解析，旧文件自动成为主题。
- DB schema 保持 v10，`is_global` 列与 `idx_segment_index_global` 索引不动。

**备选（不推荐，除非明确要求物理改名）**)：新增 `kind="topic"` 属性 + schema v11 +
一次性重写所有主题文件头部。收益是字段名与概念一致，代价是兼容面变大、备份恢复路径
要跟着改，且违背"少动存储"的一贯取舍。若要采用，单列一个 Phase。

### 4.3 去掉 logs 的兼容策略

- **写入端**：`DiarySegmentMarkdown.joinBlocks` 不再输出 `segment:log`；
  `newSegmentLog` / `DiarySegmentLog` 的写入路径删除。
- **读取端**：`splitBlocks` 保留 `segment:log` 解析能力，但不再生成 `logs` 字段；
  遇到日志标记时把其文本**追加到 Segment 正文**（用换行连接），保证漏迁的旧文件
  不丢内容。这是与 `topic:start` 同类的兼容垫片。
- **迁移完成后**：`logs` 字段从 `DiarySegmentBlock` 移除，相关测试改为垫片用例。

### 4.4 DB 索引（全部复用现有设施）

- `segment_index.topic` 列 + `idx_segment_index_topic`：写入 `block.topic.trim()`，
  `byTopic(name)` 直接给出主题时间线（按 `date_key + created_at` 排序，已实现）。
- `segment_index.is_global` + `byGlobal()`：返回所有主题，改名为 `byTopics()` 语义，
  保留 `byGlobal()` 作为兼容别名。
- `IndexedSegment` 增加 `isTopic => isGlobal`，字段 `isGlobal` 保留。

### 4.5 主题变量与增量（Topic variables）

主题可以定义若干数值变量，用来记录可累计的量——咖啡杯数、支出金额、体重、步数。
每条归属该主题的进展可为这些变量各写一个增量。当前值不落盘，由增量之和得出。

#### 4.5.1 主题文件头部：变量定义

```markdown
<!-- segment id="seg_topic_1" title="咖啡记录" global="1" vars="杯数:杯:0,花费:元:2" created="..." -->
每天一杯，记录摄入与开销。
```

`vars` 每个变量三段，英文冒号分隔：`名称:单位:小数位`。多个变量用英文逗号分隔。

- **名称**：显示名，同时是进展里引用它的键；区分大小写，不能含 `:` / `,`。
- **单位**：可空（如次数），展示在数值后面，如 `3 杯` / `-35.50 元`。
- **小数位**：0..4 的整数，`0` 表示整数（杯数），`2` 表示分（金额）。这是定点数的
  精度基准，见 §4.5.3。缺省为 `0`。

#### 4.5.2 进展文件头部：增量

```markdown
<!-- segment id="seg_progress_1" title="下午拿铁" topic="咖啡记录" deltas="杯数:2,花费:-35.5" created="2026-11-12T15:20:00+08:00" -->
下午那杯拿铁，顺手记一下。
```

`deltas` 用 `名称:数值`，多个用逗号分隔。数值是**带符号的十进制字符串**，可正可负
（`2` / `-35.5` / `+0.5`），允许小数位不超过该变量定义的小数位。一条进展可只写部分
变量，没写的视为 0。既是文本又能手写，符合文件自描述（D4）。

#### 4.5.3 定点数与精度（关键）

记账场景不能用 `double` 累加：`0.1 + 0.2` 的浮点误差会随进展数量累积。做法是**整数存储**：

- 解析变量定义得到 `scale`（小数位），增量数值乘 `10^scale` 后四舍五入成 `int`：
  `杯数(scale=0)`: `2` → `2`；`花费(scale=2)`: `-35.5` → `-3550`（分）。
- 累加全程用 `int`（Dart int 任意精度，无溢出风险）；展示时除 `10^scale` 并按 `scale`
  补零格式化：`-3550` → `-35.50 元`。
- 数据模型给每个变量/增量一个 `int microValue`（或 `scaledValue`），UI 层才转成显示串。
- 解析非法数值（非数字、超出小数位）时忽略该增量并记日志，不让一条脏数据毁掉整个汇总。

#### 4.5.4 当前值 = 派生，不落盘

- 主题的当前值 = 遍历所有 `topic` 等于该主题名的进展，按变量名分组累加 `scaledValue`。
- 主题文件**不保存**当前值，避免出现"存的值和进展对不上"的双真相。
- 重算需要读该主题的全部进展文件，量可能很大。加速手段（都是可丢弃缓存）：
  1. `segment_index` 派生一张 `segment_deltas(date_key, file_name, var_name, value)` 表，
     打开主题详情时走 SQL `SUM(var_name)`，索引缺失则回退逐文件读。
  2. 主题详情页只在打开时算一次，结果缓存在页面状态里；保存进展后立即失效重算。
- 增量改动（编辑/删除进展）后必须刷新派生索引，否则汇总读到旧值——与标签/状态刷新
  走同一条"保存后刷新索引"的路径。

#### 4.5.5 负数与统计口径

- 增量可正可负，**汇总不做非负校验**：`花费:-35.5` 表示支出 35.5 元，累计自然为负。
- 咖啡场景用正数累加杯数；记账场景支出记负、收入记正，累计即结余。
- 主题详情页展示每个变量的**累计值**；可选补一个按日期的分组小计（如"本月 -53.5 元"），
  从进展的 `created` 日期过滤，不新增存储。
- 一个变量在同一主题内名字唯一；不同主题可有同名变量（作用域是主题）。

#### 4.5.6 改名与删除的联动

- **变量改名**：改写主题 `vars` 里的名字，并重写所有归属该主题的进展的 `deltas` 键
  （逐日扫描，不只查索引——同 §5.4 的理由）。漏改会让该变量的累计值断崖下跌。
- **变量删除**：从 `vars` 去掉定义；进展里的同名 `deltas` 成为"未定义变量"，汇总时
  忽略但**不删除原文**（避免不可逆丢数据），UI 提示有多少条残留增量。
- **主题改名**（§5.4）时变量名不变，只有 `topic` 键要重写；两条改名规则互不干扰。
- **进展取消归属主题**：`deltas` 原样留在文件里，但该主题汇总不再计入（因为不再按
  `topic` 命中）；重新归属后增量自动回归汇总。

#### 4.5.7 边界

- 变量定义最大数量设上限（如 12），避免头部无限膨胀；变量名长度上限（如 20 字）。
- 单位、名称里的英文冒号/逗号用不了（分隔符冲突），校验时明确提示。
- 未归属主题的 Segment 即使写了 `deltas` 也不参与任何统计，解析时保留原文。
- 负数零值（`-0`）按 `0` 处理，避免显示成 `-0 杯`。
- 本功能是新增字段，旧文件没有 `vars` / `deltas`，解析为空即可，**无需数据迁移**。

## 5. 历史数据迁移

### 5.1 新迁移：`diary_logs_to_topic_progress_v1`

时机：在 `DiaryGlobalMigration`（`topics_to_global_segments_v1`）**之后**跑。后者先把
历史 Topic 变成带 logs 的全局 Segment，本迁移再把 logs 拆成独立进展。

触发：日记页启动时，沿用 `app_meta` 一次性标记模式，中途失败不写标记、下次继续。
幂等：每条 log 的 `id` 作为派生 Segment 的 id（如 `log_1a2b` → `seg_log_1a2b`），
`DiarySegmentFile.fileNameFor` 据此生成文件名，重跑时按 id 去重、不产生重复文件。

### 5.2 拆分规则

对每个 `isTopic` 的 Segment（全局 Segment）的每条 log：

1. 造一个进展 Segment：`title` 取 log 文本首行（超 40 字截断，沿用
   `convertSelectionToTopicSegment` 的口径），`body` 取其余内容，`topic` 取主题标题，
   `created` 取 `log.time`，`global=false`。
2. **落盘日期取 `log.time` 的日期部分**（`DateTime.tryParse`）。用
   `repository.appendSegment(dateKey, segment)` 追加到那天的主文件——与
   `DiaryGlobalMigration` 往今天追加的做法一致，只是日期来自 log。
3. 全部追加完成后，把主题 Segment 的 `logs` 清空、重写主题文件；主题正文若无内容，
   保持为空（或由用户后续补主题说明）。
4. 清掉主题与进展在 `taggings` 里的旧关联；标签已经在 Segment 文件头部，
   索引刷新即可。

### 5.3 日期兜底与边界

- `log.time` 为空或解析失败：落盘到主题创建那天的日期（`segment.created` 的日期部分），
  再失败则落到今天。
- `log.text` 为空：跳过该条，不产生空 Segment。
- 同一天多条进展：逐条 `appendSegment`，主文件出现多个引用行，顺序即追加顺序。
- 日期越界（log.time 早于日记起始日）：照常建新日期目录，`entryDates()` 会自动识别。
- 迁移只写文件与索引，不碰 `topics` 表（Phase 5 已清空）。

### 5.4 主题改名与删除的连锁处理

- **改名**：主题标题即 `topic` 字段的值。改名时逐日扫描所有 Segment（不只查索引，
  索引可能缺未打开过的日期），把 `topic` 等于旧名的重写为新名，同步刷新索引。
  复用 Phase 2b-5 `DiarySegmentTopics.reassign` 的思路。
- **删除**：主题文件与主文件引用行删除；所有归属它的进展 Segment 清空 `topic` 字段、
  **内容原样保留**（降级为普通 Segment），不删除内容。

## 6. UI 改造

| 位置 | 改动 |
|---|---|
| `diary_segment_edit_dialog.dart` | 删「新增进展」与各条 log 行；元数据区新增「归属主题」chip（picker 选主题、可清空）；主题 Segment 的编辑入口只显示标题/正文/标签，不显示主题选择器 |
| `diary_global_dialogs.dart` | `GlobalSegmentNameDialog` → `TopicNameDialog`；`GlobalSegmentPickerDialog` → `TopicPickerDialog`（供归属选择）；列表弹窗 → 主题列表 |
| `diary_page.dart` | 侧栏「全局」→「主题」；`_globals` → `_topics`；新增主题详情页入口（点击主题 → 展示 `byTopic(name)` 时间线 + 变量汇总） |
| `diary_global_dialogs.dart` | 新增 `TopicVariablesDialog`：主题编辑面板里定义变量（名称/单位/小数位，增删改） |
| `segment_chips.dart` | 「全局」chip → 「主题」chip；进展卡片可变增量 chip（`+2 杯` / `-35.50 元`） |
| `diary_preview.dart` / `diary_block_editor.dart` | 删 logs 渲染与"N 条进展"计数；有 `deltas` 时展示增量 chip |
| `diary_tag_editor.dart` 附近 | 主题选择器复用被删掉的 Phase 4 `TopicPickerDialog` 思路，但只做归属、不做话题管理 |
| 编辑弹窗（进展） | 归属主题后，元数据区下方按该主题的变量定义渲染数字输入框（可负、可空），保存写入头部 `deltas` |
| 主题详情页 | 顶部变量汇总卡片（定点数格式化 `3 杯` / `-53.50 元`）+ 下方进展时间线；保存进展后失效重算 |

**核心交互**：选中一段文字 →「转化为碎片」→ 编辑弹窗里点「归属主题」→ 选一个主题 →
填写该主题变量的增量（如杯数 `2`、花费 `-35.5`）→ 保存。这条 Segment 就同时出现在
当天日记和主题时间线里，并计入主题的变量汇总。主题侧在编辑面板里先定义好变量，
没有变量定义的主题不显示增量输入框。

## 7. 文件级改动清单

| 文件 | 改动 |
|---|---|
| `lib/models/diary_tagging.dart` | 无需改（标签目标仍是 segment / reminder） |
| `lib/data/diary_segment_markdown.dart` | 删 logs 写入与 `DiarySegmentLog`；保留 `segment:log` 只读垫片；复活 `topic` 语义；解析/序列化 `vars`、`deltas` |
| `lib/data/diary_topic_variables.dart` | **新增**：变量定义与增量的模型、定点数解析/格式化、汇总计算 |
| `lib/data/diary_global_migration.dart` | 保留不动（老数据入口）；确认其产物作为新迁移输入 |
| `lib/data/diary_topic_progress_migration.dart` | **新增**：logs → 独立进展 Segment |
| `lib/data/diary_segment_index_repository.dart` | `byTopic` 复活为时间线主查询；`byGlobal` → `byTopics` 语义（保留别名）；`IndexedSegment.isTopic`；新增 `segment_deltas` 派生表读写与 `sumForTopic` |
| `lib/data/diary_meta_database.dart` | schema v11：新增 `segment_deltas` 表（见 §4.5.4）；若走备选物理改名一并处理 |
| `lib/data/diary_repository.dart` | 无结构改动，迁移复用 `appendSegment` / `save` / 按日期锁 |
| `lib/widgets/diary_segment_edit_dialog.dart` | 删 logs UI；加主题归属选择器 |
| `lib/widgets/diary_preview.dart` | 删 logs 渲染与计数 |
| `lib/widgets/diary_block_editor.dart` | 删 logs 渲染与计数 |
| `lib/widgets/segment_chips.dart` | 全局 chip → 主题 chip |
| `lib/screens/diary_global_dialogs.dart` | 改名/改语义为主题对话框 + picker |
| `lib/screens/diary_page.dart` | 侧栏与入口改主题；新增主题详情页 |
| `lib/data/backup_scanner.dart` 等备份路径 | 无需改（路径形状不变） |
| `test/*` | 更新涉及 logs / global 的用例；新增迁移、双归属、改名删除用例 |

## 8. 分阶段实施

### Phase 1：模型收口（不动 UI）

- `DiarySegmentBlock` 加 `isTopic`，保留 `topic` 的正常读写（编辑弹窗不再清空它）。
- 写入端停止输出 `segment:log`；读取端把 `segment:log` 文本并入正文（垫片）。
- `byTopic` / `byGlobal` 语义调整，`IndexedSegment.isTopic`。
- 验收：旧文件（含 log）打开不丢内容；新文件不再写出 log 标记；`byTopic` 可查。

### Phase 2：历史迁移

- 实现 `diary_logs_to_topic_progress_v1`，启动时在 Phase 5 迁移之后跑一次。
- 验收：历史 Topic 的每条 log 都变成一条可搜索、可跳转、有日期的进展 Segment；
  主题文件不再含 logs；迁移可重跑不重复。

### Phase 3：变量定义与增量（模型层）

- `DiarySegmentBlock` 加 `variables`（主题）/ `deltas`（进展）；`diary_topic_variables.dart`
  实现定点数解析、缩放、格式化与按主题汇总；schema v11 建 `segment_deltas` 派生表。
- 验收：整数（杯数）与小数（金额）往返不丢精度；`0.1 + 0.2` 类累加无误差；
  负数按预期累计；删库后可从文件重算出同样的汇总。

### Phase 4：UI 改造

- 编辑弹窗去 logs、加主题归属选择器与增量输入；主题编辑面板定义变量；
  侧栏/对话框改主题；主题详情页展示变量汇总 + 时间线。
- 验收：能把任意 Segment 挂到主题并填增量；主题时间线按日期展示进展并可跳转；
  汇总数字随进展编辑实时更新；普通 Segment 编辑界面不再出现"进展"。

### Phase 5：清理与回归

- 移除 `DiarySegmentLog` 类与残留字段（垫片除外）；更新全部文档文案；
  `./tool/check.ps1` 全绿。
- 验收：`flutter test` 全通过；`doc/diary-segment-model.md` 同步标注本方案。

## 9. 验收标准

1. 任意历史 Topic 的进展，迁移后能在对应日期的日记里找到、能打标签、能搜索到。
2. 主题详情页按日期列出全部进展，点击跳转到进展所在当天。
3. 给普通 Segment 设置/清除主题后，主题时间线同步增删，当天日记正文不变。
4. 主题改名后所有进展的归属跟着更新；删除主题后进展内容一条不少。
5. 旧备份恢复后，`segment:log` 内容以正文形式可见，不报错、不丢字。
6. 迁移标记写入后重跑无副作用；中断后下次启动可续跑。
7. 主题定义「杯数:杯:0 / 花费:元:2」后，两条进展分别写 `+2/-35.5`、`+1/-18`，
   主题详情显示 `3 杯` / `-53.50 元`。
8. 定点累加无浮点误差：10 条 `+0.1` 显示 `1.00`，不是 `0.9999999`。
9. 变量改名/删除后，所有归属进展的 `deltas` 键同步更新/残留可提示；主题改名不影响变量名。

## 10. 风险与边界

- **文件数膨胀**：进展从"主题文件里的一段"变成"一个独立文件"，§11 的文件数风险放大。
  靠索引 + 按需加载，不做全量扫描。
- **迁移可逆性**：拆分是不可逆的内容重组。迁移前应提示用户备份（软件已有备份功能），
  并输出迁移报告（多少主题、多少条进展、落盘到哪些日期）。
- **同一天多主题的进展**：都追加到当天主文件，引用行数量增长，需确认编辑器性能。
- **主题名冲突**：`topic` 存名字，两个同名主题会让归属混淆。新建/改名时按
  `byTopics()` 校验重名（大小写不敏感）。
- **`global` 字段命名不一致**：语义叫主题、存储叫 global，新人读代码会困惑；
  靠 `isTopic` getter 与注释缓解（见 §4.2）。
- **变量汇总的性能**：当前值靠读全部进展重算，主题用得越久进展越多。必须走
  `segment_deltas` 派生索引 + 打开时算一次，别在卡片构建里逐文件累加。
- **变量改名漏改**：漏掉一个进展的 `deltas` 键，累计值会静默变少且难察觉。改名后
  用汇总前后对比 + 残留旧键扫描做校验，不能只依赖 UI 操作。
- **增量与文字不一致**：用户可能写"喝了三杯"却填 `deltas=2`。增量是权威、文字是描述，
  不校验两者一致性，但汇总卡片要标明数据来源是增量，避免误解。

## 11. 待定决策

| 编号 | 问题 | 建议 |
|---|---|---|
| **D1** | 存储字段是否物理改名为 `kind="topic"`（schema v11 + 文件头重写） | **不改**：保持 `global`，语义重命名；如坚持，单列 Phase |
| **D2** | 主题正文放什么 | 默认空，由用户补主题说明；迁移不自动填 |
| **D3** | 主题详情页是独立弹窗还是嵌入侧栏 | 独立弹窗（沿用现有对话框风格），降低改动面 |
| **D4** | 进展 `title` 为空时如何显示 | 回退到正文首行（现有规则），不额外造标题 |
| **D5** | 变量小数位上限 | 建议 0..4；金额用 2（分），次数/计数用 0 |
| **D6** | 是否支持按时间范围统计（本月/本周） | 第一版只做累计值；分组小计作为可选增强，从 `created` 过滤、不增存储 |
| **D7** | 变量删除时进展里的残留 `deltas` | 保留原文不删（防不可逆丢失），汇总忽略并提示残留条数 |
