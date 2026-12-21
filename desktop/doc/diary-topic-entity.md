# 主题（Topic）回归数据库实体：方案

> **部分被 `diary-page-model.md` 取代（2026-12-15）**：主题不再通过页/碎片归属来记录进展；
> 变量值改为独立的 `topic_records` / `topic_record_values`，页头不再写 `topic/topicName/deltas`。
> 变量定义、定点数、记录口径以新文档为准，下文保留历史实现细节。

> 状态：P1–P7 已实施（2026-12-07）：schema v12、主题仓储、迁移并接线、读写全部走数据库记录、
> 主题编辑面板、变量改名联动、归档/恢复、硬删入口、术语与旧类清理。`global` / `vars` 作为
> 旧数据垫片保留"只原样写回、不再新增"，理由见 §5 与 §10。
> 核心结论：**主题只是一条数据库记录**，不再是"带 `global="1"` 的碎片"。
> 碎片通过稳定的 `topic="tp_xxx"` 归属主题；主题名与变量定义只在 `diary_annotations.db`。
> 关系：取代 `doc/diary-topic-progress-model.md` 中"主题 = 全局 Segment"的承载方式
> （§3 概念表、§4.2 字段命名、§5.4 改名删除联动），该文关于"进展是归属关系、
> 当前值纯派生、定点数"的定论继续有效。

## 1. 现状与问题

主题目前是"一个 `global="1"` 的碎片"，一个文件同时承担三件事：身份、注册表、内容。
由此产生的实际缺陷（均可在代码里复现）：

| 缺陷 | 现状 | 位置 |
| --- | --- | --- |
| 改名不级联 | 主题标题即 `topic` 字段值；重命名只改标题，不重写进展的 `topic`，原进展立即"查不到主题" | `diary_segment_edit_dialog.dart:232-241`（只改 `_title`）、`diary_segment_markdown.dart:412` |
| 删除悬空 | 删除主题碎片后，进展的 `topic` 指向不存在的名字，UI 不可达 | `diary_page.dart:1133-1161` |
| 身份与可见范围耦合 | 编辑弹窗用「可见范围：仅当天 / 全局」开关兼任"这条是不是主题" | `diary_segment_edit_dialog.dart:660-685` |
| 主题只能有一个文件做载体 | 主题正文、变量定义、标签全挤在一个碎片里，删文件即删主题 | `diary_segment_markdown.dart:129-136` |
| 主题列表依赖索引 | `byGlobal()` 返回的是碎片索引行，索引重建期间主题会"消失" | `diary_segment_index_repository.dart:206-216` |

问题的本质：主题是**元数据**，却被建模成了**内容**。

## 2. 定稿决策

| 编号 | 决策 | 结论 |
| --- | --- | --- |
| **E1** | 主题的承载 | **数据库记录**（`topics` 表，schema v2 即存在，被 Phase 5 清空但未删表） |
| **E2** | 主题标识 | 稳定 id `tp_` + 8 位十六进制，由 App 生成；碎片用 id 归属 |
| **E3** | 碎片归属字段 | 头部 `topic="tp_xxxxxxxx"` 为连接键；`topicName="显示名"` 为**可过期快照**，只做兜底与可读性 |
| **E4** | 变量定义 | 进 `topic_variables` 表，按 `topic_id` 归属；不再写进碎片头部 `vars` |
| **E5** | 增量 | 仍写在进展碎片头部 `deltas="名称:值"`；聚合走 `segment_deltas` 派生表 |
| **E6** | 当前值 | 不落盘，仍由增量求和（沿用 P6/P7，定点数不变） |
| **E7** | 删除主题 | **软删**（`archived_at`），碎片与归属保留、可恢复；不级联删内容 |
| **E8** | 主题改名 | 只改 `topics.name`，**不扫描、不重写任何碎片** |
| **E9** | 主题判定 | 只看碎片的 `topic_id` 是否非空；`global` 标记退役（仅保留解析垫片） |
| **E10** | 主题正文/说明 | `topics.description` 纯文本（可为空），不承载 Markdown 结构、不带附件 |
| **E11** | 身份丢失的代价 | 明确接受：`segment_index` / `segment_deltas` 可清空重建，`topics` / `topic_variables` **不可**从文件重建 |

E11 是本次唯一的"原则让步"：项目此前坚持"Markdown 是唯一真相、DB 可丢弃"。
主题与提醒（`reminders` 表，见 `diary_content_blocks.dart:8-11`）一样，属于
"元数据只在 DB"的既有类别；因此**备份/恢复必须把 `diary_annotations.db` 与
Markdown 目录视为一个整体**（现有备份已包含，`backup_scanner.dart:96-111`）。

## 3. 概念模型

| 概念 | 是什么 | 基数 | 边界 |
| --- | --- | --- | --- |
| **碎片 Segment** | 唯一内容原子，一天目录下一个文件 | N | 装内容；不装主题身份 |
| **主题 Topic** | DB 记录：id、名称、说明、变量定义、归档状态 | 少量 | 只做归类与计量口径，不装内容 |
| **归属** | 碎片上的 `topic` 字段（id） | 每个碎片 0..1 | 一个碎片最多挂一个主题；跨日期聚合即主题时间线 |
| **变量 Variable** | 主题下具名计量项（名称/单位/小数位） | 每主题 0..12 | 只定义"统计什么" |
| **增量 Delta** | 进展碎片对变量的数值贡献 | 每碎片 0..N | 可正可负，当前值 = 全部增量之和 |

关键推论：

- 主题时间线 = `segment_index WHERE topic_id = ?` 按 `date_key + created_at` 排序，不复制、不移动文件。
- 主题不再出现在某一天的日记正文里；它没有碎片文件，也没有"创建日期目录"。
- 「可见范围」开关从碎片编辑里移除；`global="1"` 的历史文件在迁移中被清掉。

## 4. 数据库 v12

`DiaryMetaDatabase.schemaVersion` 从 11 升到 12（`diary_meta_database.dart:16`）。
`topics` 表已存在（`:114-124`），只做加法：

```sql
-- 1) 主题表补两列
ALTER TABLE topics ADD COLUMN description TEXT NOT NULL DEFAULT '';
ALTER TABLE topics ADD COLUMN archived_at INTEGER;            -- 毫秒时间戳；NULL = 在用

-- 2) 变量定义（一个主题多条）
CREATE TABLE IF NOT EXISTS topic_variables (
  topic_id TEXT NOT NULL,
  name     TEXT NOT NULL,
  unit     TEXT NOT NULL DEFAULT '',
  scale    INTEGER NOT NULL DEFAULT 0,                          -- 0..4，定点数精度
  position INTEGER NOT NULL DEFAULT 0,                          -- 展示顺序
  PRIMARY KEY (topic_id, name)
);
CREATE INDEX IF NOT EXISTS idx_topic_variables_topic ON topic_variables(topic_id);

-- 3) 碎片索引加稳定外键；旧 topic 列语义改为"名称快照"
ALTER TABLE segment_index ADD COLUMN topic_id TEXT NOT NULL DEFAULT '';
CREATE INDEX IF NOT EXISTS idx_segment_index_topic_id ON segment_index(topic_id);
```

`segment_deltas` 结构不变，聚合时经 `segment_index` 关联 `topic_id`：

```sql
SELECT d.var_name, SUM(d.value)
FROM segment_deltas d
JOIN segment_index i ON i.date_key = d.date_key AND i.file_name = d.file_name
WHERE i.topic_id = ?
GROUP BY d.var_name;
```

`DiarySegmentIndexRepository.clear()` 只删 `segment_index` / `segment_tags` /
`segment_deltas`（`:144-152`），不得波及 `topics` / `topic_variables`——这一点要在
方法注释里写明，避免以后"重建索引"顺手清掉主题。

## 4.1 数据库 v13：变量稳定 id 与变更流水

`schemaVersion` 12 → 13，仍是加法：

```sql
ALTER TABLE topic_variables ADD COLUMN variable_id TEXT NOT NULL DEFAULT '';
-- 老数据按 (topic_id, name) 补号；改名不换号

CREATE TABLE IF NOT EXISTS topic_variable_changes (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  topic_id TEXT NOT NULL,
  variable_id TEXT NOT NULL DEFAULT '',
  variable_name TEXT NOT NULL,          -- 变更时的名字快照，历史不改写
  fragment_id TEXT NOT NULL,
  fragment_title TEXT NOT NULL DEFAULT '',
  date_key TEXT NOT NULL,
  old_value INTEGER,                    -- null = 新增
  new_value INTEGER,                    -- null = 移除
  scale INTEGER NOT NULL DEFAULT 0,     -- 当时的精度快照
  kind TEXT NOT NULL,                   -- add / edit / remove
  created_at INTEGER NOT NULL
);
```

- **只追加的审计日志**，不是真相：碎片的 `deltas` 才是，当前值仍由 deltas 求和。
  `DiarySegmentIndexRepository.clear()` 不碰这张表。
- `topic_variables` 的主键仍是 `(topic_id, name)`；`variable_id` 是稳定标识。
  变量改名时 renamer 仍重写碎片里的 `deltas` 键（汇总按名字走），但流水按 id 关联，
  历史行的名字快照不动。
- 写入点：`diary_page._editSegment` 文件保存成功后 diff 新旧 deltas；归属变化、碎片
  删除不记流水。失败只记日志，不回滚文件。
- 备份：`diary/diary_annotations.db` 已在备份白名单内，流水随库一起备份。
- 展示：主题详情的「变量记录」默认显示最近 5 条，可按变量筛选（按 `variable_id`，
  改名前后聚在一起），「查看全部」打开完整只读流水；一次最多载入最近 2000 条，
  超出部分需在库里查。改名前后的行会在副标题标注「现名：…」。

## 5. 文件格式变更

碎片头部（进展）：

```markdown
<!-- segment:start id="seg_1a2b" title="下午拿铁" topic="tp_3f9c1a2b" topicName="咖啡记录" deltas="杯数:2,花费:-35.5" created="…" -->
```

- `topic`：主题 id，唯一连接键。
- `topicName`：名称快照。**只用于** ① 该 id 在 DB 里查不到时的降级显示；② 外部编辑文件时的可读性。
  显示与查询一律以 DB 为准；快照在该碎片**下次保存**时顺带刷新，不做全库回写（接受改名后
  旧碎片里的快照过期）。
- 属性名用 `topicName` 而非 `topic-name`：属性解析器是 `(\w+)\s*=`，`\w` 不含连字符
  （`diary_segment_markdown.dart:177`）。
- `vars` / `global`：**旧数据垫片**。解析保留；写入只在值本来就存在时原样写回，
  新代码不再产生它们。不能直接停写：迁移链里的 `DiaryGlobalMigration` 会先把历史话题
  写成 `global="1"` 碎片再交给后续迁移，若保存时抹掉标记，实体迁移就找不到主题了
  （同理，迁移失败时用户随手一次保存也会丢身份/变量定义）。
  迁移成功后会显式把这两个字段清空，文件自然收敛。

主题碎片（历史）：迁移后 `global` 与 `vars` 被清掉，降级为普通碎片，正文原样保留
（见 §6 步骤 3）。

## 6. 迁移

### 6.1 位置与时序

在现有两条迁移之后执行，栅栏顺序：

```
topics_to_global_segments_v1  →  logs_to_topic_progress_v1  →  topics_as_entities_v1
（diary_global_migration.dart）  （diary_topic_progress_migration.dart）  （本次新增）
```

沿用既有模式：`app_meta` 打一次性标记、失败不写标记、下次启动续跑
（`diary_page.dart:339-388`）。

**接线时机**：迁移会把文件里的 `topic` 改写成 id，需要读端能把 id 解析成名称。
因此迁移与读端切换（P3）同批接线：迁移在日记页启动链的第三条执行，
读端（主题列表/详情/进度卡片）一律经 `topics` 表解析显示名。

### 6.2 步骤

```text
run():
  if readMeta('topics_as_entities_v1') == '1': return
  db = meta.database

  # 1. 收集主题：扫全部日期的 isTopic 碎片
  for dateKey in repository.entryDates():
      for block in splitBlocks(contentFor(dateKey)) where block.isTopic:
          name = block.title.trim()
          if name.isEmpty:            → 跳过，计入报告"未命名主题碎片"
          topic = SELECT * FROM topics WHERE name = ? COLLATE NOCASE
                  ?? INSERT topics(id=tp_xxx, name, description='', now, now)
          variables = TopicVariables.parseDefinitions(block.variables)
          replaceTopicVariables(topic.id, variables)      # 幂等：先删后插
          nameToId[name.lower()] = topic.id

  # 2. 逐日重写碎片头部
  for dateKey in repository.entryDates():
      blocks = splitBlocks(contentFor(dateKey)); changed = false
      for block in blocks where block is DiarySegmentBlock:
          if block.isTopic:
              block.global = false; block.variables = ''; changed = true   # 降级为普通碎片
          if block.hasTopicName:                                        # 旧文件：topic 存的是名字
              id = resolve(block.topic)                                 # 已是 tp_ 且存在 → 原样
                   ?? nameToId[lower(block.topic)]                       # 按名字索引
                   ?? createOrphanTopic(block.topic)                     # 兜底建主题，计入报告
              block.topic = id; block.topicName = topicNameOf(id); changed = true
      if changed:
          repository.save(dateKey, joinBlocks(blocks))
          refreshSegmentIndex(dateKey, blocks)

  # 3. 收尾
  writeMeta('topics_as_entities_v1', '1')
  输出报告：主题数 / 变量数 / 重写碎片数 / 降级主题碎片数 / 孤儿归属数 / 未命名数
```

### 6.3 边界与幂等

- **重名**：`topics.name` 是 `UNIQUE COLLATE NOCASE`（`:119`），大小写不同视为同一主题，合并。
- **孤儿归属**：`topic` 有值但没有对应主题碎片，兜底建主题（内容不能因此丢归属），报告单列。
- **幂等**：`topic` 已是存在的 `tp_` id 时跳过；`replaceTopicVariables` 先删后插；
  只在 `changed` 时落盘，重跑不产生 diff。
- **中断**：无标记即续跑；已重写过的碎片再过一遍不产生变化。
- **不可逆**：步骤 2 会重写用户文件。执行前必须提示备份（复用现有备份入口），
  并先写一份迁移前快照报告到日志。
- **主题碎片正文**：不搬进 `description`、不删文件，原样保留为普通碎片；
  用户若要"主题说明"，在主题编辑框里另写。理由：搬移会丢 Markdown 结构，删除是丢内容。

## 7. 代码改动

### 7.1 新增

| 文件 | 内容 |
| --- | --- |
| `lib/data/diary_topic_repository.dart` | `DiaryTopic` 模型 + `DiaryTopicRepository`：`list(includeArchived)`、`byId`、`byName`、`create`、`rename`、`updateDescription`、`variablesOf`、`setVariables`、`archive`/`restore` |
| `lib/data/diary_topic_entity_migration.dart` | §6 的一次性迁移 |
| `lib/data/diary_topic_variable_renamer.dart` | 变量改名联动：逐日重写归属主题的进展 `deltas` 键，支持批量/互换映射，撞名保留最后一条并计数 |
| `lib/widgets/diary_topic_edit_dialog.dart` | 主题编辑面板：名称、说明、变量的增删改与校验（最多 12 个，小数位 0..4）；返回变量改名映射 |

### 7.2 修改

| 文件 | 改动 |
| --- | --- |
| `lib/data/diary_meta_database.dart` | v12：§4 DDL；`clear()` 注释写明不得清主题表 |
| `lib/data/diary_segment_markdown.dart` | `DiarySegmentBlock` 增加 `topicName`；`isTopic` 语义退役（仅迁移读取 `global` 用）；`global`/`vars` 只原样写回旧值，不再新增；读取端兼容 |
| `lib/data/diary_segment_index_repository.dart` | 写入 `topic_id` + 名称快照；`byTopic(topicId)`、`sumForTopic(topicId)`；`byGlobal` 删除（`is_global` 列保留兼容） |
| `lib/data/diary_topic_variables.dart` | 定义读写从"解析 `vars` 原文"改为"从 `topic_variables` 构造"；定点数逻辑不动 |
| `lib/screens/diary_page.dart` | `_globals` → `_topics`（DB 列表）；新建主题只插 DB 不 `appendSegment`；详情用 `topicId`；挂第三条迁移；变量改名先重写文件再落定义 |
| `lib/screens/diary_topic_dialogs.dart` | 原 `diary_global_dialogs.dart`；类名改 `TopicNameDialog` / `TopicPickerDialog` / `TopicListDialog` |
| `lib/widgets/diary_segment_edit_dialog.dart` | 删「可见范围」开关与 `global`/`vars` 编辑；「归属主题」返回 id（`_pickTopic` 用 `DiaryTopic` 列表）；保留「变量增量」原文输入 |
| `lib/widgets/diary_block_editor.dart` | `segment.isTopic` 分支删除，归属 chip 优先显示 `topicName` 快照 |
| `lib/widgets/diary_segment_grid.dart` | 删除全局 chip |
| `lib/widgets/segment_chips.dart` | `SegmentGlobalChip` 删除；保留 `SegmentTopicChip` / 增量 chips |

### 7.3 不动

`diary_repository.dart`（文件布局不变）、`diary_repair.dart`、备份路径
（`diary_annotations.db` 已在扫描清单内）、`taggings` 的 `target_type='topic'`
（本期不恢复给主题打标签）。

### 7.4 增量：详情页「新增进展」（2026-12-10）

主题实体化之后，详情页原先只读（变量累计 + 变量记录 + 进展时间线），记一笔要绕回今天日记、
选文字转碎片。补一个「以当前主题发起」的入口：

| 位置 | 改动 |
| --- | --- |
| `lib/screens/diary_topic_dialogs.dart` | `TopicDetailDialog` 加可选 `onCreateProgress`：「进展 · N 条」行右侧的「新增进展」先 pop 再回调；归档态不传（不给入口）；空态文案跟着提示 |
| `lib/widgets/diary_segment_edit_dialog.dart` | 新增 `isNew` 模式：隐藏只对已存在碎片有意义的菜单（重命名 / 取消 / 删除）；标题为空时取正文首个非空行（重新引入 `DiarySegmentMarkdown.titleFromBody`）；标题与正文都空时拒绝保存 |
| `lib/screens/diary_page.dart` | `_createTopicProgress`：预置 `topic`/`topicName` 与今天，复用同一套碎片编辑器；保存后 `_saveNow` → `appendSegment(今天)` → 刷新索引 → 同步标签 → `_recordNewProgressChanges` → 今天正在显示就 `_reloadEditorContent` → 重开详情 |
| 变量流水 | 新建碎片的首次数值不经过 `_recordVariableChanges`（它只对比「保存前后都归属同一主题」的编辑），由 `_recordNewProgressChanges` 按 `old=''` 写 `kind=add`，否则刚填的数不出现在「变量记录」里 |

不改数据模型：碎片仍是一条归属该主题、落在今天的普通碎片，`appendSegment` 负责追加到当天
主文件末尾；与「选区转碎片」的区别只是入口和标题来源，能力（标签、状态、变量、附件）完全一致。
存档口径见 `doc/ui-consistency-todo.md` §4.12。

## 8. 分阶段清单

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| **P0** | 本文档 + 决策拍板 | 本文通过 |
| **P1（已实施）** | v12 DDL + `DiaryTopicRepository` + 模型加 `topicName` + 单测 | 建/改/归档/恢复主题；变量增删改；名称唯一（大小写不敏感）；`clear()` 不动主题表 |
| **P2（已实施）** | `topics_as_entities_v1` 迁移 + 迁移测试 | 历史主题全部成行、`vars` 进变量表、全部 `topic` 变 id；中断重跑无重复；报告数字正确 |
| **P3（已实施）** | 读端切换：主题列表、详情、时间线、汇总 | 详情显示 DB 名称与变量累计；改名后列表/详情立即变、碎片文件零改动；索引清空重建后时间线仍正确 |
| **P4（已实施）** | 写端切换：新建主题、归属选择器返回 id、变量编辑框、删 `global` 开关、chips | 归属/取消归属即时生效；编辑碎片不再出现「全局」；主题编辑不打开碎片弹窗 |
| **P5（已实施）** | 变量改名联动 `deltas` + 清理与文档 | 改名后汇总前后一致；`global`/`vars` 不再新增（旧值原样保留）；旧文件仍可读；`./tool/check.ps1` 全绿 |
| **P6（已实施）** | 归档/恢复入口 | 详情可归档（二次确认、软删）；列表可切「已归档」并打开/恢复；进展与碎片零删除 |
| **P7（已实施）** | 硬删入口 | 二次确认后清空归属碎片的 `topic` / `topicName`，删变量定义与主题行；碎片正文、附件、`deltas` 一律保留 |

P1→P2 必须先行：迁移要靠 `topicName` 字段做旧格式回退。
P3 与 P4 不可颠倒：读端先能按 id 工作，写端再停止写名字。

## 9. 验收标准

1. 重命名主题前后，`git status` 显示**零个**碎片/日记文件变更。
2. 归档主题后进展列表不消失、内容不丢；恢复后归属自动回归。
3. 同一碎片在所属日期与主题时间线两处可见；取消归属后只从时间线消失。
4. 变量汇总 = 全部 `deltas` 之和；`0.1 × 10` 显示 `1.00`；负数记账正确。
5. 迁移后：主题数、变量数、重写碎片数与报告一致；中断续跑不重复；未命名/孤儿项均有报告条目。
6. 只有名字、没有 id 的旧文件（外部编辑器改回）仍能显示归属（按名字降级解析）。
7. `segment_index`/`segment_deltas` 清空重建后，`byTopic`/`sumForTopic` 结果与重建前一致。
8. 删掉 `diary_annotations.db` 后：碎片文件仍可正常读写，归属显示降级为 `topicName` 快照，
   UI 明确提示"主题信息缺失"，不崩溃、不篡改文件。

## 10. 风险与边界

- **E11 的代价要写进用户提示**：主题只在库里。恢复"只有 Markdown"的旧备份时，主题与变量定义会缺；
  恢复必须以 App 备份单元为准（含 `diary/diary_annotations.db`）。
- **迁移不可逆**：`topic` 从名字改成 id 后，旧版 App 打开会显示乱码般的 `tp_xxx`。升版需单向；
  若必须回退，用迁移前备份。
- **快照过期**：`topicName` 只在保存碎片时刷新；改名后旧碎片里是旧名。任何查询/展示不得依赖它。
- **变量改名**：`deltas` 仍按变量名引用。改名走 `DiaryTopicVariableRenamer`：一次读入、
  批量映射（支持互换）后写回，值原文照搬；两个旧键撞到同一新键时保留最后一条并计数。
  页面必须先重写文件、再 `setVariables`，否则汇总会静默变少。
- **`global`/`vars` 为何还写回**：迁移链内部的 `DiaryGlobalMigration` 会生成
  `global="1"` 碎片再交给后续迁移；若保存时抹掉，后续迁移就找不到主题。所以保留
  "旧值原样写回、新代码不再新增"的垫片，等迁移清空后自然收敛；彻底删除这两个字段
  要等两条历史迁移下线。
- **硬删顺序**：必须先清碎片归属、再删 `topics` 行。反了会留下指向不存在主题的 id；
  先清归属则可重跑（第二次扫描不再命中，删行幂等）。硬删**不碰**正文、附件和
  `deltas` 原文，只解除归属。
- **同名主题**：由 DB 唯一约束挡住；UI 新建时给出明确错误而不是静默加后缀。
- **多库隔离**：`diary_annotations.db` 位于日记根目录（`diary_meta_database.dart:26`），
  天然按保险箱/库隔离；不要把它移到全局 data 目录。
- **并发写入**：迁移与自动保存共用按日期锁（`diary_repository.dart:65`），迁移必须在
  日记页加载当天内容之前完成（与现有两条迁移一致，`diary_page.dart:337-338`）。

## 11. 待定

| 编号 | 问题 | 建议 |
| --- | --- | --- |
| D1 | 是否保留 `topicName` 快照 | 保留（可读性 + DB 缺 id 时降级），接受过期 |
| D2 | 历史主题碎片正文 | 原样保留为普通碎片，不搬不删 |
| D3 | 是否允许硬删主题 | 已实现（P7）：详情「删除」二次确认 → 清归属（保留内容）→ 删变量与主题行；顺序不可反 |
| D4 | 变量改名是否自动重写 `deltas` | 是；扫描一次 + 前后汇总对比，差异非零则中止并要求确认 |
| D5 | 是否恢复"给主题打标签" | 不在本期；`taggings` 表结构本就支持，后续单开 |

## 12. 技术债清理（2026-12-13）

- `DiarySegmentBlock.isTopic` 别名删除：它等价于已退役的 `global`，新代码一律看
  `topic`（归属）而不是这个旧标记；迁移代码改用 `isGlobal`。
- 主题改名后立即刷新派生索引展示名：`DiarySegmentIndexRepository.refreshTopicName`
  按 `topic_id` 更新 `segment_index.topic`，并按旧名兜底更新尚未解析出 id 的旧行；
  碎片文件与 `topicName` 快照仍不重写（快照过期是既定取舍）。
- 硬删主题的中断可观测：`DiaryTopicDeletion` 中途失败抛
  `DiaryTopicDeletionException`，带出「已成功写盘的天数 / 解除归属的碎片数」；
  界面提示「已解除 N 条、可重试」，而不是笼统的失败。计数只算写盘成功的天。
