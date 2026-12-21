# 日记概念模型重整方案（草案）

> **已被 `diary-page-model.md` 取代（2026-12-15）**：碎片与分页合并为「页」，一页 = 一个碎片；
> 主题与页解耦，页头不再有 `topic/deltas/global/vars`。下文是历史设计记录。

> 状态：Phase 0–5 已实施（见 §12）。
> 核心目标：把"内容"收敛成唯一的原子 —— **Segment**，其余概念降级为它的属性或独立功能。
> 最新变更（Phase 5）：Topic 不再作为独立概念，历史话题一次性折叠为**全局 Segment**（见 §12）。
>
> **后续调整（2026-11-28）**：全局 Segment 重定位为**主题 Topic**，内嵌进展拆为独立
> Segment 并以 `topic` 归属，主题可定义数值变量、进展记增量、按定点数汇总（支持负数）。
> 详见 `doc/diary-topic-progress-model.md`。本文件 §1–§10 的定论仍成立。
>
> **后续调整（2026-12-07）**：主题进一步改为**数据库记录**，`global` 标记退役，
> 碎片用 `topic="tp_xxx"` 归属；详见 `doc/diary-topic-entity.md`。§1 第 4 条与 §2
> 关于"Segment 可升级为全局"的说法废止。

## 1. 先定死的三件事

这三条是讨论的前提，不再反复：

1. **Reminder（提醒）不是 Todo。** 提醒是独立的定时功能，有自己的 `reminders` 表、调度、通知与"稍后提醒"。它和 Segment 的关系最多是"从一个 Segment 创建一条提醒"，单向引用，不共享状态。
2. **Todo 只是状态，不是实体。** 没有"待办对象"，只有 Segment 上的一个状态位。
3. **Segment 默认没有状态。** 必须由用户显式把它设为"未完成"，才进入 todo/doing/done 的流程。默认渲染成普通卡片，不显示任何状态按钮。
4. **Segment 默认属于单日，但可升级为全局。** 默认情况下 Segment 只属于某一天；给头部加 `global="1"` 即成为**全局 Segment**，可跨日期查看/编辑。全局标记是 Segment 成为全局信息的唯一途径；原 Topic 已折叠为全局 Segment（见 D7、Phase 5）。历史上的 `continues` 延续链已移除。

第 3 条曾经是行为变更：旧代码里 `DiarySegmentBlock.status` 默认 `todo`，任何转成 Segment 的普通文字都长成"待办"。Phase 0 已改为默认无状态（见 §12）。

## 2. 概念定稿

| 概念 | 是什么 | 基数 | 一句话边界 |
|---|---|---|---|
| **Segment** | 唯一的内容原子：`标题(可选) + 正文` | 一天 N 个 | 只有 Segment 装内容。 |
| **状态 Status** | Segment 的可选状态位 | 0..1 | 只是状态，没有额外行为；默认不存在。 |
| **全局 Global** | Segment 的可选标记，使其跨日期可见 | 0..1 | 默认本地（只属于某一天）；标记后可在任意日期查看/编辑。 |
| **Tag 标签** | Segment / 提醒的轻量标记 | 0..N | 像便利贴，回答"这沾了哪些词"。 |
| **Reminder 提醒** | 独立的定时提醒 | 独立 | 可以引用 Segment，但不属于 Segment。 |

本地与全局的区别只在一个 `global` 标记：两者都存放在创建当天的日期目录下，但全局 Segment 不受当天约束，可从侧栏「全局」入口与全局选择器跨日期查看/编辑。原 Topic 已被折叠成全局 Segment（标题取话题名），不再作为独立概念存在。

### 术语对照（清掉旧名字）

| 旧叫法 | 新定位 |
|---|---|
| Segment 卡片 / 任务块（`DiaryTaskBlock`） | 统一叫 **Segment** |
| 正文里的"待办"块 | **Segment + 状态=未完成** |
| 提醒列表里的"待办" | **Reminder（提醒）**，页面文案同步改掉 |
| 历史话题 `topics` / 话题记录 `topic_entries` | **全局 Segment**：标题=话题名，成员正文=进展日志，话题标签=该 Segment 的标签（见 Phase 5） |
| 文本范围标签 | 已下线：标签只能打在 Segment / 提醒上 |
| `taggings.target_type = todo` | `reminder`（它存的其实是 `reminders.id`） |
| `taggings.target_type = topic` | 已删除：话题升级为全局 Segment 后不再有该目标类型 |

## 3. 存储布局

```
数据目录/diary/
  2026-11-11/
    2026-11-11.md          # 主日记文件：当天时间线（散文本 + Segment 引用）
    seg_1a2b3c4d/
      content.md           # 碎片正文（含 Segment 头部）
      会议记录.md           # 资料文档，0..n 份，平铺
```

文件本体不放在日记目录：全部进资料库（`<数据目录>/library`），正文只写
`library://item/<id>` 引用（见 §16）。历史遗留的 `attachments/` 在打开那天时
一次性迁走，迁完即删。

读取端永久兼容两种布局：`<date>.md`（旧扁平）与 `<date>/<date>.md`（新目录）。
写入端一律走目录布局，即使当天没有 Segment。

> Phase 6 起，碎片本身也可能是**一个目录**（自带正文与私有附件），见 §14。

### 3.1 Segment 文件

文件名固定为 `<id>.md`，**不含标题**，因此标题里的 `: / * ?` 不参与路径，也不需要清洗。
元信息用一行 HTML 注释头，复用现有的属性解析/转义逻辑（`_parseAttrs` / `_escapeAttr`），不引入 YAML 依赖：

```markdown
<!-- segment id="seg_1a2b3c4d" title="国债利率" status="todo" global="1" tags="利率,宏观" created="2026-11-11T21:04:00+08:00" -->
今天 10 年期国债收益率又下了一个台阶。

## 进展

- 2026-11-12 09:10 又降 3bp
```

- `status` 缺省 = 无状态；取值 `todo` / `doing` / `done`（存储值沿用旧名，UI 文案"未完成/进行中/已完成"）。
- `global` 缺省 = 本地（只属于当天）；`global="1"` 表示全局 Segment，可跨日期查看/编辑（DB 镜像 `segment_index.is_global`，见 D7）。编辑弹窗的「可见范围」chip 切换本地/全局。
- `tags` 存标签名，让文件自描述、可移植；改名走一次性重写（见 D4）。
- 旧的 `topic` 属性仅为文件兼容而解析，UI 不再写入，编辑时清空；`segment_index.topic` 列保留但不再使用。

### 3.2 主日记文件

```markdown
# 2026-11-11

早上开会，确定下周排期。

- [国债利率](seg_1a2b3c4d.md)

写完就先提交。

- [修 Wi-Fi](seg_5e6f7a8b.md)
```

引用形态是**标准 Markdown 链接**，链接文字是"标题的投影"，由 App 在标题变化时重写。
好处：可移植（Obsidian / 任意渲染器都能跳）、可 grep、可被 LLM 读懂；代价是"投影可能漂移"，
所以对账时以 Segment 文件为准修正主文件。

备选形态（更严格但不可移植）：`<!-- segment:ref id="seg_1a2b3c4d" -->`，见 D1。

### 3.3 文档格式版本

运行时解析器**只认规范格式**：`<!-- segment:start/log/end -->` 标记、状态仅
`todo` / `doing` / `done`、`global` / `vars` 等历史属性按原样读回但不再解释
别名。历史写法由 `lib/data/diary_format_migration.dart` 在解锁时一次性改写：

| 旧写法 | 处理 |
|---|---|
| `<!-- task:start/log/end -->` | 改写成 `segment:*` |
| `status="in_progress"` / `done="true"` / `state=` | 归一成 `status="todo/doing/done"` |
| `[#标签]文本[/#]` | 去掉标记，保留文本 |
| 正文提醒行 `<!-- r:xxx -->` | 提醒已入库时整行删除，否则原样保留 |

- 标记写在 `app_meta.diary_format_v2`；迁移幂等，标记缺失（换机只拷 `diary/`、
  恢复旧备份）时自动再跑一遍。
- 只改主文件、平铺碎片与碎片 `content.md`；资料条目里的普通文档原样保留。
- 迁移跑完后运行时不再有任何旧格式分支，`task:` 标记按普通文本显示。

## 4. 谁是真相

**Markdown 文件是真相，SQLite 是可丢弃的缓存/索引。** 这条定死后，其余问题都有唯一解。

| 数据 | 唯一真相 | 派生/缓存 |
|---|---|---|
| Segment 标题、正文、状态、可见范围（全局/本地）、标签 | `seg_xxx.md` 头部 + 正文 | DB `segment_index` |
| Segment 属于哪一天、当天顺序 | 主文件 `yyyy-MM-dd.md` 的引用行 | — |
| 标签目录（名字、颜色） | DB `tag_catalog` | — |
| 提醒 | DB `reminders` | — |

推论：
- DB 丢了 → 扫描目录 + 重建 `segment_index` 即可恢复搜索/列表；只有提醒会丢。
- `segment_index(id, date_key, title, status, is_global, mtime, size)` 是纯派生表，允许随时 `DELETE` 后重建；旧的 `topic` 列保留但不再使用。
- 标签关联不再需要 `taggings` 表；`taggings` 退化为索引，或者直接删掉（D3）。

## 5. 状态语义

```
（无状态） ──设为未完成──▶ todo ──开始──▶ doing ──完成──▶ done
     ▲                      │              │               │
     └──────── 清除状态 ─────┴──────────────┴───────────────┘
```

- 默认无状态，不显示状态按钮；卡片右上角有"设为未完成"入口。
- 状态是"人看的进度"，不驱动任何自动化。提醒的"到点没到点"是 `reminders` 自己的字段，两者不联动。
- 现有 `DiarySegmentLog` 的**每条进展自带状态**已取消（那是第二套状态机，也是"todo 概念乱"的来源之一）。进展只保留时间 + 文本。
- 统计口径分开：日记侧统计"未完成/进行中/已完成的 Segment 数"，提醒侧统计"待提醒/已完成提醒数"，不再混在一个"待办"标题下。

## 6. 单入口：选区 → 碎片（Segment）

选区 → 右键「转化为碎片」，按首行约定拆分标题与正文：

| 选中的文字 | 结果 |
|---|---|
| 首行以 `==` 结尾，如 `关于顺风车的思考==` + 换行 + `从四月一日开始…` | 首行去掉 `==` 成为标题，其余内容成为正文 |
| 没有 `==` 结尾的标题行，如 `从四月一日开始…` | 整段成为正文，标题为空（弹窗里补标题/可见范围） |

规则：
1. **幂等**：选区已在 Segment 内时不再套 Segment，提示"已在 Segment 中"。
2. **可逆**：任何 Segment 都能"取消 Segment"降级回普通文本（内容不丢，标记剥离）。
3. **单块内**：Phase 1 只支持单个文本块内的选区；跨块先提示，不做。
4. 标题为空时，列表/引用行回退显示正文首行。
5. 标题、正文都可为空，但不同时为空。

## 7. 一致性不变量

1. 一天的所有写入串行化，锁的 key 从"文件路径"改成"日期"（现在按文件加锁，多文件写入会绕开互斥）。
2. 主文件只放引用行和散文本，**不内联 Segment 正文**。
3. 引用行不携带任何业务字段（状态、标签），只有标题投影。
4. 删除 Segment = 删文件 + 删主文件引用行 + 清 DB 索引；任一步失败由对账修复。
5. 标题/状态/可见范围/标签变化 → 必须重写引用行的标题投影。
6. 附件路径变更后，旧路径继续可读。
7. 对账命令（可在设置里手动触发）：扫描当天目录，报告孤儿文件（无引用）、断链引用（引用了不存在的文件）、投影不一致，并给出修复。

## 8. 迁移分期

每一步都能独立发布、独立回滚。

### Phase 0：概念收口（不动文件布局）

- `status` 增加"无状态"，默认无状态；删 `DiaryTaskBlock` 别名。
- 取消 `DiaryTaskLog.status`。
- `taggings.target_type`：`todo` → `reminder`；UI 文案"待办"→"提醒"。（`topic` 目标后来随话题折叠为全局 Segment 一并删除，见 Phase 5。）
- 验收：导出旧数据仍能打开；所有"待办"文案不再指向提醒。

### Phase 1：目录化（只动存储层，不动内容模型）

- 新增 `DiaryLayout`：`mainFile(dateKey)` / `segmentsDir(dateKey)` / `attachmentsDir(dateKey)`，读写都走它。
- 迁移：`<date>.md` → `<date>/<date>.md`；`attachments/<date>/` → `<date>/attachments/`。
- `entryDates()` 同时识别两种布局并去重；空则删主文件 + 空目录。
- 验收：迁移后逐日比对正文一致；旧布局文件仍可读；备份/恢复路径同步。

### Phase 2：Segment 独立成文件（内容层）

- 主文件拆块 → 生成 `seg_xxx.md` + 引用行；旧 `topic:start` 块 → 带 `topic` 的 Segment（供 Phase 5 折叠成全局 Segment）。
- `topic_entries` → Segment（见 D5 的取数规则）。
- 新增 `segment_index` 重建；标签搜索改走索引。
- 验收：任意一天往返（打开→保存→再打开）内容字节级不变；标签、全局、状态全部可查。

### Phase 3：删遗留

- 删 `DiaryTopicBlock` 的写入与编辑器入口，仅保留解析兼容垫片。
- `DiarySegmentMarkdown` 从"块解析器"退化为"引用行 + Segment 文件解析"。
- 话题详情页曾改为"该话题下所有 Segment 的时间线"；Phase 5 后话题入口整体下线，由全局 Segment 取代。

## 9. 改动清单（文件级）

| 文件 | 改动 |
|---|---|
| `lib/data/diary_segment_markdown.dart` | 删 `DiaryTaskBlock`；status 支持无状态；头部支持 `global`；进展去掉状态；旧 `topic` 仅解析兼容；运行时不再解析 `task:` / 状态别名 / 内联标签 |
| `lib/data/diary_format_migration.dart` | 新增：解锁时按 `app_meta.diary_format_v2` 一次性把旧写法改写成规范格式（见 §3.3） |
| `lib/data/diary_repository.dart` | 加 `DiaryLayout`、目录读写、按日期加锁、兼容旧布局；`appendSegment` 支持全局 Segment |
| `lib/data/diary_global_migration.dart` | 新增：启动时一次性把历史话题折叠为全局 Segment（见 Phase 5） |
| `lib/data/diary_topic_repository.dart` | 删除：`DiaryTopic` / `DiaryTopicRepository` 随话题概念一并移除 |
| `lib/data/diary_meta_database.dart` | v10：`segment_index.is_global` + 索引；`topics` 表仅作遗留容器，由迁移清空 |
| `lib/models/diary_tagging.dart` | 枚举收敛到 `segment`/`reminder`（`topic` 目标已删除） |
| `lib/widgets/diary_block_editor.dart` | 话题录入入口移除，「可见范围」chip 在 Segment 弹窗切换本地/全局 |
| `lib/screens/diary_page.dart` | 移除话题双写；侧栏「全局」区 + 全局选择器入口 |
| `lib/modules/dashboard/application/reminder_service.dart` | 改用 `reminder` 目标类型，文案去"待办" |

## 10. 决策状态

| 编号 | 问题 | 结论 |
|---|---|---|
| **D1** | 主文件引用形态：标准链接（可移植，标题是投影）vs 纯注释 id（严格，无投影漂移） | **已定**：标准链接 + 对账修投影 |
| **D2** | Segment 能否属于多个 Topic（现为全局标记） | **已定**：不设多归属。旧的 0..1 `topic` 属性退为遗留；跨日期改用单一 `global` 标记，多样分类用 Tag 表达 |
| **D3** | 标签关联放 Segment 头部（可移植、可重建）还是只放 DB（改名便宜） | **已定**：放头部，DB 只留目录与索引 |
| **D4** | 全局 Segment / 标签改名：重写文件 vs 保留 id 间接层 | **已定**：文件里存名字，改名重写文件（理由见 §13） |
| **D5** | 旧数据 `topic_entries.content` 与正文块 body 不一致时以谁为准 | **已定**：以 `topic_entries.content` 为准，作为全局 Segment 的进展日志 |
| **D6** | 是否保留"给话题本身打标签" | **已定**：话题已升级为全局 Segment，标签直接打在该 Segment 上，不再有独立的话题标签目标 |
| **D7** | Segment 是否允许跨日期 | **已定**：默认本地（只属于某一天）；加 `global="1"` 后成为全局 Segment，可跨日期查看/编辑，DB 镜像 `segment_index.is_global`（schema v10）。旧的 `continues` 延续链已移除；文件里残留的 `continues` 属性解析忽略；`byTopic` / `topic` 列仅为遗留兼容，UI 不再使用。 |

配套的存储真相（§4）也一并定下：**Markdown 文件是真相，SQLite 是可丢弃的缓存/索引。**

## 11. 风险

- **文件数膨胀**：1000 天 × 每天 5 个 Segment ≈ 6000 个文件。必须靠索引 + 按需加载，不能全量扫描；`entryDates()` 现在就是全量列目录。
- **多文件写不再是原子操作**：`writeStringAtomically` 只保证单文件。需要"先写 Segment 文件、再写主文件"的固定顺序 + 对账兜底。
- **Windows 路径长度**：目录化后路径更深，附件名要短。
- **三处写入口**（日记页、提醒服务、插件/LLM 文件工具）必须共用同一个 writer，否则对账天天报错。
- **旧数据无人验收**：`topic_entries` 与正文块已经在漂移，迁移必须出报告让人核对，不能静默合并。

## 12. 实施进度

> 说明：Phase 2b–4 记录的是 **Topic 仍为独立实体时期**的历史。Topic 已在 Phase 5 中整体折叠为全局 Segment，
> 相关页面（话题详情/选择器）与 `DiaryTopic` 系列类均已删除；下文涉及话题的描述均为历史，当前模型以 §1–§10 与 Phase 5 为准。

### Phase 0 — 已完成

不改变文件布局，只收口概念；旧日记文件原样可读。

- `DiaryTaskStatus` → `DiarySegmentStatus`：新增 `none`（无状态），默认值改为无状态，`label` 文案改为 未完成 / 进行中 / 已完成 / 无状态。
- `DiaryTaskLog` → `DiarySegmentLog`：删除 `status` 字段，进展只剩时间 + 文本；旧数据里的 `segment:log status="..."` 解析时忽略，写回时不再输出。
- `DiaryTaskBlock` 别名删除，统一用 `DiarySegmentBlock`；`newTask` / `newTaskLog` 合并为 `newSegment` / `newSegmentLog`。
- 序列化：无状态 Segment **不写** `status` 属性，普通片段标记保持最简。
- UI：无状态卡片不显示状态徽标，编辑弹窗只给"设为未完成"入口；状态菜单新增"清除状态"；侧栏 Segment 区只列已设置状态的 Segment。
- 标签目标类型 `todo` → `reminder`（它存的本来就是 `reminders.id`），`DiaryTagTargetType.fromDb` 兼容旧值。
- 提醒状态常量 `statusTodo` → `statusPending`，值 `todo` → `pending`；提醒文案"待办"→"待提醒"，统计口径与 Segment 状态分开。
- DB schema v4 → v5：迁移 `taggings.target_type` 与 `reminders.status` 的旧值，缺表时跳过。
- 回归：`flutter test` 全部日记用例通过；新增状态往返、默认无状态、进展无状态、v5 迁移用例。

**留下的边界**：旧文件里显式写着 `status="todo"` 的 Segment 仍然保持"未完成"，不做静默改写——想清理需要用户手动点"清除状态"（批量清理留待 Phase 1 的对账工具）。

### Phase 1a — 已完成：主文件进日期目录

- `DiaryRepository` 的路径规则改成：新布局 `<数据目录>/<date>/<date>.md`，旧布局 `<数据目录>/<date>.md` 兼容只读。
- 读路径优先新布局、旧布局兜底；写路径 `_prepareMainFile` 先建目录，再把旧的平铺文件 **rename** 进来（同卷原子），保证不会出现新旧两份。
- `migrateToDirectoryLayout()`：启动时（解锁后）跑一次，逐天 rename，可重复执行，返回搬迁天数。
- `entryDates()` 同时识别两种布局：目录必须具备同名主文件才算有效的一天。
- 内容清空时删主文件，再 `_pruneDayDirectory` 删空目录；目录里还有别的文件（比如将来的 Segment 文件）就保留。
- 锁从"按文件路径"改成"按日期目录"，为后续一天多个文件做准备。
- 备份/恢复同步：`backup_scanner` 原来靠 `diary/<date>.md` 的路径形状反推"按日期加密"的密钥，
  新布局路径匹配不到会导致日记**被静默跳过备份**。改为统一的 `_classify()`，
  两种布局都识别，且日期目录下的任意 Markdown（将来的 Segment 文件）都按当天密钥备份。
  `restore_service` 的日记/附件计数同样改成兼容两种布局。
- 回归：仓库用例新增 6 条（新布局写入、空目录清理、保留非空目录、旧文件只读不动、写入时搬迁、批量迁移幂等）；
  备份扫描新增新布局用例；恢复统计新增双布局用例。

**已知边界**：`entryDates()` 要求日期目录里有同名主文件才算"当天有日记"。等 Phase 2 把
Segment 拆成独立文件后，会出现"只剩 Segment 文件、主文件被清空"的日期，需要一并调整。

### Phase 1b — 已完成：附件进日期目录

附件从 `<数据目录>/attachments/<date>/` 挪到 `<数据目录>/<date>/attachments/`，正文链接从
`attachments/<date>/<file>` 改成相对当天目录的 `attachments/<file>`。

- `DiaryAttachmentMarkdown` 同时认识两种链接：新格式按当天目录解析，旧格式按日记根目录解析；
  读取显示名、计数、删除引用时两种都匹配。
- 新附件一律写进 `<date>/attachments/`，生成的链接不带日期段。
- 迁移在 `_migrateDayLayout` 里与主文件搬迁共用**同一把日期锁**，一天内按
  「主文件进目录 → 附件搬家 → 改写正文链接」顺序完成，避免出现"文件搬了、链接还指向旧路径"的窗口。
- 旧附件根目录 `attachments/` 搬空后自动删除；同名 id 已存在时跳过、不覆盖。
- 只删了正文、还留着附件的日期也会被迁移（`entryDates ∪ attachmentDates`）。
- 回归：新增附件目录、旧位置只读、迁移改写链接、附件孤立日四条用例；链接解析新增新旧格式与越界拒绝用例。

### Phase 2a — 已完成：Segment 独立成文件

- 新增 `DiarySegmentFile`：一个 Segment 一个文件，文件内容就是一段内联标记块，
  复用 `DiarySegmentMarkdown`，不引入第二套格式。
- 主文件只留引用行 `- [标题](seg_xxx.md)`；标题是投影，改标题时重写这一行。
- 读写分层：`contentFor` 把引用行**展开**成内联块，`save` 再把内联块**拆**回文件，
  编辑器和预览不用改，仍然只看见一段正文。
- 只写真正变化过的 Segment 文件；引用消失的 Segment 文件随引用删除（引用是
  "这一段还在不在"的唯一依据）。
- 引用行指向的文件缺失、或文件不是合法 Segment 时，该行原样保留，不吞内容。
- 迁移：`migrateToDirectoryLayout` 在链接改写之后，把旧的**内联** Segment 拆成文件，
  可重复执行。
- 回归：新增文件名/引用行往返、保存拆文件、改标题、删除、缺失文件、迁移幂等、
  多 Segment 顺序七组用例。

### Phase 2a+ — 已完成：对账与自愈

文件化之后必然出现的三种漂移，`DiaryRepair` 统一处理（打开当天时自动跑一次）：

| 漂移 | 判定 | 处理 |
|---|---|---|
| 孤儿文件 | Segment 文件存在，主文件没有引用它 | 只报告不删除（用户可能手改过文件） |
| 断链引用 | 主文件引用了不存在的文件名 | 报告并保留原始行，不吞内容 |
| 标题漂移 | 引用行标题 ≠ Segment 文件里的标题 | 按 Segment 文件重写引用行 |
| 清单丢失 | 主文件不见了但 Segment 还在 | 按现有文件重建引用清单 |

只做安全修复：重建清单与改标题都不丢内容；孤儿与断链交给用户判断。
回归用例覆盖上述四种情况，以及 `fix: false` 只报告不落盘。

### Phase 2b-1 — 已完成：Segment 头部承载分类信息

- `DiarySegmentBlock` 新增 `topic`（话题名，0..1）、`tags`（标签名，0..N）、`created`（创建时间）。
- 标记格式扩展为 `id / title / status / topic / tags / created / collapsed`；没有值时一律不写，
  普通 Segment 的标记仍然最简。
- 存名字不存 id（D4）：文件自描述，删掉数据库也能看懂。
- 标签名之间用英文逗号分隔，解析时去空白、丢空项；标签名里不能出现英文逗号。
- `newSegment` 默认写入创建时间；编辑弹窗保存时**原样带回** topic / tags / created，
  避免改一段正文就把文件里的分类信息抹掉。
- 回归：属性往返、缺省不写、tags 解析、newSegment 默认值、弹窗保留字段五组用例。

### Phase 2b-2 — 已完成：Segment 派生索引

- 元数据库 v6 新增 `segment_index`（date_key, file_name, segment_id, title, status, topic,
  created_at）与 `segment_tags`（date_key, file_name, tag）两张表，纯派生。
- `DiarySegmentIndexRepository`：`replaceDay` / `deleteDay` / `clear` / `forDay` / `byTag` /
  `byTopic` / `count`。按话题、标签查询都忽略大小写。
- `DiaryPage` 在**打开当天**与**每次保存成功**后用内存里的块刷新当天索引；
  索引只服务跨天查询，写失败只记日志，不影响正文保存。
- `DiaryTagSearchService` 取 Segment 标题优先走索引，索引缺失或不完整时回退到逐日回读
  Markdown——索引没建好不会导致搜索缺结果。
- 索引可以随时清空重建，不承担任何写入权威。
- 回归：新增索引写入、重复替换、按话题、按标签、删天与清空、空值六组用例。

### Phase 2b-3 — 已完成：标签与话题改为文件权威

已完成的一步（过渡）：

- `DiaryTagRepository.segmentTagsByDate(dateKey)` 一次取某天全部 Segment 的标签。
- `DiarySegmentTags.mergeIntoContent` 只补文件里缺的标签、不覆盖已有值，可重复执行。
- 打开当天时回填；编辑弹窗改完标签后同步写进块，让文件跟随界面编辑。

这样文件与数据库在标签上已经一致，下一步才能安全地把读取权威切到文件。

随后完成（均已落地）：

- 标签与话题从 `taggings` / `topic_entries` 迁到 Segment 文件头部，DB 只留
  `tag_catalog` 与索引；停止写 `taggings(segment)`。
- `topic_entries` 合入 Segment（D5：以 `topic_entries.content` 为准），话题块 → 带 `topic` 的 Segment；
  话题部分在 Phase 5 中进一步折叠为全局 Segment。

### Phase 2b-4 — 已完成：话题块并进 Segment

- `DiaryTopicMigration.convert` 把正文里的 `<!-- topic:start … -->` 块就地转成带 `topic`
  的 Segment：内容只留在 Segment 里，话题成为它的一个属性（名字，见 D4）。
- 取数按 D5：**以 `topic_entries.content` 为准**；记录已被删除时退回正文原文，
  保证内容不丢，并把这种情况记进日志。
- 标题取正文首行（超过 40 字截断），正文为空时退回话题名；`created` 取记录时间。
- 打开当天时自动转换一次，转换后正文里不再有话题块，可重复执行。
- 「记入话题」改为直接产出**带 topic 的 Segment**（`convertSelectionToTopicSegment`），
  不再先造话题块等下次转换；过渡期仍写一条话题记录，供话题详情页继续使用，
  两边内容一致不会分叉。
- 顺带把「用块替换选区」的重复逻辑收成 `_replaceSelectionWithBlock`，三个入口共用。
- 回归：转换规则六组用例（记录优先、记录缺失、话题已删、标题截断、无块、多块），
  以及编辑器「选中文字转话题 Segment」用例。

### Phase 2b-5 — 已完成：话题改名/删除同步文件

话题在 Segment 文件里存的是名字（D4），所以话题生命周期必须带着文件一起走：

- 改名：`DiarySegmentTopics.reassign` 逐日重写归属该话题的 Segment 的 `topic` 属性，
  同步刷新索引；`TopicDetailDialog` 新增 `onRenamed` 回调驱动这个过程。
- 删除：清空 Segment 的 `topic` 属性（内容保留），旧的话题块清理逻辑继续兜底。
- 逐日扫描而不是只查索引：索引可能不含从未打开过的日期，而改名/删除是低频操作，
  正确性优先。

### Phase 2b-7 — 已完成：存量日记一次性整理

把"打开哪天才转换哪天"的懒迁移补成确定性的全量整理：

- `DiaryMetaDatabase.readMeta/writeMeta` 读写 `app_meta` 里的迁移标记。
- 首次打开日记后，后台把**其余日期**逐天整理一遍（话题块 → Segment、标签回填、
  刷新索引），完成后写标记 `diary_files_migration_v1`；中途失败不写标记，下次启动继续。
- 当天不参与这一轮（加载流程已经整理过），避免与编辑器写入交错。
- 整理失败只记日志：它是加速手段，单天打开时仍会各自转换，不会因为一轮失败而卡住。
- 回归：`app_meta` 读写与覆盖语义。

这一步是 Phase 3 的前置条件——只有存量都进了新格式，旧话题块的解析才可能退出。

### Phase 2b-6 — 已完成：话题详情页改读 Segment 时间线

按"新记录落在今天"的取舍实现（时间只影响 `created` 与排序）：

- 详情页列表改读 `segment_index.byTopic(name)`，每条显示标题 + 日期 / 状态 / 标签，
  点一下跳到当天日记；不再读 `topic_entries`。
- 话题详情页提供过「添加记录」（写一条归属该话题、落在今天的 Segment，仓库
  新增 `appendSegment`）；该入口已移除——话题归属统一在日记编辑器的 Segment
  弹窗里选择，详情页只做查看时间线与话题本身的重命名/删除。
  （2026-12-10 起主题详情重新提供「新增进展」，复用同一套碎片编辑器、预置归属与今天，
  见 `diary-topic-entity.md` §7.4；本条描述的是当时的历史取舍。）
- `TopicDetailDialog` 保留旧入口：没有注入索引时仍按 `topic_entries` 渲染，
  老测试与其它调用点不受影响。
- 回归：仓库 `appendSegment`（追加到末尾、主文件只留引用行），以及话题 UI 用例
  改为等待异步落盘后断言语义（时间线出现记录、空状态消失）。

### Phase 2c — 已完成：让 `topic_entries` 退出

- 「记入话题」不再写 `topic_entries`：内容已经完整落在 Segment 文件里。
- 新增 `DiaryTopicEntryBackfill`：把**只活在数据库里**（加过但没记进日记）的旧记录
  补成当天的一条 Segment——按 `source_date_key` 或记录时间那天落盘，幂等
  （同一话题 + 同一时间已存在就跳过）。否则详情页切到时间线后这些记录会不可见。
- 一次性迁移里先逐日转换、再跑回填，最后才写完成标记。
- `IndexedSegment` 增加 `createdAt`（索引表本来就有 `created_at`）。
- 回归：回填三条用例（补录、幂等、空话题）。

### Phase 2c-2 — 已完成：`taggings(segment)` 退出

- 搜索里的 Segment 命中改读 `segment_index.byTag`（文件是标签的真相）；
  索引缺失时才退回旧的 `taggings` + 逐日回读路径。
- 编辑弹窗不再写 `taggings(segment)`：标签随块写进 Segment 文件头部，
  坐标只存在文件里。
- `tag_catalog` 保留（名字与颜色），标签改名/删除仍会重写文件头部。
- 旧关联在迁移收尾时由 `deleteAllForType(segment)` 清掉。

### Phase 2c-3 — 已完成：删掉遗留表

- **`topic_entries` 表**：迁移收尾时 `DROP TABLE IF EXISTS`；新库不再创建这张表。
  删除前必须满足两个条件：文件迁移标记已写、回填已跑完（`_cleanupLegacyAssociations`
  里的顺序保证）。
- 写接口（`addEntry` / `updateEntry` / `deleteEntry`）与话题详情页的旧"记录列表"
  一起删除；读取接口对"表已不存在"容错，恢复旧备份时返回空列表而不是抛 SQL 错误。
- 新增 `_legacyCleanupKey` 标记，清理只跑一次；若文件迁移中途失败则不清理，下次启动重来。
- 回归：`deleteAllForType` 只删指定类型、索引型搜索不依赖 `taggings`、回填用例改为手工建旧表。

### Phase 3 — 已完成：删遗留话题块 UI

- 编辑器与预览里的**话题块卡片**整段删除：卡片渲染、折叠、操作菜单（解除 / 删除）、
  `_topicBlockInfos` 与 `_refreshTopicBlockInfos` 整条管线一起下线（净减约 490 行）。
- 旧话题块写入器 `convertSelectionToTopic` 删除——「记入话题」只产出带 topic 的 Segment。
- `DiaryTopicBlockInfo` 删除；预览的兜底改为直接渲染块正文。
- **保留** `DiaryTopicBlock` 的**解析**与 `unwrapTopicBlocks`：迁移要靠它认出
  `topicId` / `entryId`，恢复旧备份回来的文件也要能读。编辑器遇到未转换的话题块时
  就地展平成普通文本（标记行丢弃、正文保留），不会再出现无法编辑的卡片。

### Phase 4 — 已完成：右键菜单按选区过滤，话题归属改到 Segment 弹窗

右键菜单此前把"依赖选区"和"依赖无选区"的项一股脑混在一起：无选区时出现
「打开文件」（点了把空文字当路径）、有选区时出现「插入 JSON 块」（会吃掉选区）
和「记入 Topic」。现在每个菜单项**自己声明依赖的场景**，编辑器按场景过滤：

- `EditorContextMenuVisibility`（`core/editor_context_menu_registry.dart`）：
  `selectionOnly` / `noSelectionOnly` / `always`；`EditorContextMenuEntry` 与
  编辑器侧的 `DiaryEditorMenuEntry` 都带这个字段。
- 文本块菜单：有选区 → 系统项 + 「转化为碎片」+ selectionOnly 项
  （选中文字作参数）；无选区 → 系统项 + 「插入 JSON 块」+ noSelectionOnly 项。
- 「打开文件」注册为 selectionOnly；「记入 Topic」菜单项与
  `_recordSelectionToTopic` / `convertSelectionToTopicSegment` 一并删除——
  话题归属改在 **Segment 编辑弹窗**里选择：弹窗新增「话题」行（chip 展示，
  可点开 `TopicPickerDialog` 更换、可删除图标清空），保存时随文件头部
  `topic` 属性写回；未注入 `onPickTopic` 回调时只读展示。
- 话题录入的正式入口变为：选区 →「转化为碎片」→ 弹窗里选题；编辑器工具栏
  「新建 Segment」也会打开同一弹窗选题。话题详情页**不再提供**「添加记录」入口。
- 上述话题 chip 与选择器在 Phase 5 中一并删除，取而代之的是弹窗里的「可见范围」chip
  （本地 / 全局）与侧栏「全局」入口。

### Phase 5 — 已完成：Topic 折叠为全局 Segment（当前模型）

话题不再作为独立概念存在，`DiaryTopic` / `DiaryTopicRepository` / 话题对话框 / `DiarySegmentTopics` /
`DiaryTagTargetType.topic` 全部删除。跨日期能力改由 Segment 的全局标记承载：

- Segment 默认本地（只属于某一天）；头部加 `global="1"` 即为全局 Segment，可跨日期查看/编辑。
  DB 镜像为 `segment_index.is_global`（schema v10，新增 `idx_segment_index_global` 索引）。
- 入口：侧栏「全局」区 + 全局选择器；Segment 编辑弹窗用「可见范围」chip 切换本地/全局。
- 一次性迁移 `lib/data/diary_global_migration.dart` 在启动时跑一次（标记 `topics_to_global_segments_v1`）：
  每个历史 Topic → 一个全局 Segment（标题=话题名）；其下每个成员 Segment 的纯文字 → 该全局 Segment
  上的一条进展日志（`DiarySegmentLog`）；话题标签 → 该 Segment 的标签。迁移清空并保留 `topics` 表
  作为遗留容器，同时清掉 `taggings(target_type=topic)` 旧关联；中途失败不写标记，下次继续。
- `byTopic()`、话题时间线与 `topic` 属性退为遗留：仍解析以兼容旧文件，UI 不再使用，编辑时清空；
  `segment_index.topic` 列保留但不参与查询。
- 标签目标类型收敛为 `segment` / `reminder`；`taggings` 里旧 `text_range` / `todo` 由迁移兜底处理。

### 已知边界（收尾时的取舍）

- `topics` 表仅作为迁移用的遗留容器保留（迁移会清空它），新代码不再读写；`segment_index.topic` 列同理保留不用。
- 话题块的解析是**兼容垫片**而不是死代码：它保证"恢复旧备份"和"某天转换失败"两种情况都不丢内容，
  并供 Phase 5 的迁移识别成员 Segment。

## 13. 决策笔记：D4（全局 Segment / 标签在文件里存名字还是 id）

| | 文件里存**名字**（选定） | 文件里存 **id** |
|---|---|---|
| 改名成本 | 改目录 + 重写所有引用文件（可续跑） | 改一行 DB，原子、瞬时 |
| 文件自描述 | 能 `grep`、能在 Obsidian / 编辑器里直接看懂 | `tag_9f8e` 无意义，必须查库 |
| 与 §4 真相模型 | 成立：删掉数据库也能重建目录 | **不成立**：删库后 id 无法还原成名字 |
| 迁移成本 | 无（新文件直接写名字） | 要给所有历史文件补 id，遇到未登记名字还得先建目录 |
| 手改文件 | 改个名字就生效 | 改不了，得查 id |
| 删除后重建同名 | 自动合并（个人日记里通常正是想要的） | 分成两个身份，容易留下"幽灵标签" |
| 改名中途崩溃 | 可能半新半旧，用临时别名兜底 | 无风险 |

**结论：存名字。** 决定性的一条不是改名的成本，而是顺序：一旦 id 成为文件的必需信息，
SQLite 就从"可丢弃的缓存"变回"不可或缺的数据库"，§4 的真相模型连同它带来的
"扫目录即可重建"能力一起作废。为了省一次改名去换掉整个存储前提，不划算。

id 层唯一真正的优势是"删除后重建同名仍能区分两个身份"，这在个人日记里是负担不是收益。

### 名字方案的改名落地

1. 标签改名：`tag_catalog` 一次 UPDATE；全局 Segment 标题改名随文件重写（它本身就是标题）。
2. 起一个**可续跑**的重写任务：按 `segment_index` 挑出带旧名的文件逐个改写；中断后重跑只处理剩下的。
3. 任务执行期间保留一条**临时别名**（旧名 → 同一 id），加载时按别名解析，避免"标签看起来突然空了"；任务完成后删除别名。
4. 改写与编辑器写入共用同一把按日期的锁（§7 不变量 1），避免互相覆盖。
5. 成本量级：一个标签出现在 300 个片段 ≈ 300 次小文件原子写，几百毫秒，不需要为它建 id 层。

**被否掉的第三种方案**：文件里同时写 id 和名字（`tag: tag_9f8e` + `tagName: 国债利率`）。
好处是改名原子且文件仍可读，但它等于把"同一事实存两份"重新引回来——正是这次要消掉的病。

## 14. Phase 6：碎片自带一套文件（目录形态）

> 状态：**C0 已完成**（读端支持目录形态，零行为变更）；C1–C3 待实施。
> 起因：碎片要能**自带一套文件**（图片、PDF、数据），并能整体搬走、整体删除。
> 平铺形态（一个碎片一个 `seg_xxx.md`）能引用当天的附件，但附件始终属于"那天"，
> 不属于碎片本身——附件归属说不清，删除碎片时附件也不知道该跟谁走。

### 14.1 决策

| 编号 | 问题 | 结论 |
|---|---|---|
| **D5** | 碎片的存储形态：平铺的一个 md 文件，还是一个目录？ | **目录形态**：一个碎片 = 一个目录，自带 `content.md` 与 `attachments/` |
| **D6** | 碎片内附件链接的基准目录 | **磁盘上相对碎片目录**（`attachments/x.png`），**内存里相对当天目录**（`seg_x/attachments/x.png`），读写时互相改写 |
| **D7** | 删除碎片时附件怎么办 | 跟随碎片一起删除（碎片目录整体删除） |
| **D8** | 「取消碎片」时附件怎么办 | 降级为当天共享附件：文件搬到 `<日期>/attachments/`，引用行改写成天相对，内容不丢 |
| **D9** | 存量碎片怎么迁移 | **惰性升级**：读端两种形态都认；碎片被改动并保存时升级为目录形态 |

### 14.2 目录布局

```
数据目录/diary/
  2026-11-11/
    2026-11-11.md              # 主文件：- [标题](seg_1a2b3c4d/content.md)
    seg_1a2b3c4d/              # 一个碎片一个目录，目录名就是碎片 id
      content.md               # 碎片正文（内容仍是内联 segment 标记块）
      attachments/             # 碎片私有附件
        3f2a9c4b7d6e8f10.png
    attachments/               # 当天共享附件（保持不变）
      9a8b7c6d5e4f3021.pdf
```

- 目录名沿用碎片 id → 碎片目录同样自描述、可整体搬走（§13 的"存名字"结论不受影响）。
- 碎片正文文件仍叫 `content.md`：引用行里的目标必须是 `<目录>/content.md`，
  否则用户自己写的 `docs/notes.md` 之类会被误当成碎片引用。

### 14.3 D6 的两个基准为什么都要

| 场景 | 磁盘上 | 内存里 | 原因 |
|---|---|---|---|
| Obsidian / 外部编辑器打开 `seg_x/content.md` | `attachments/x.png` | — | 相对链接按**所在文件**解析，碎片相对才能在 Obsidian 里正常显示、整体搬走也不坏 |
| App 内预览与查看附件 | — | `seg_x/attachments/x.png` | App 的预览是**整个日记正文一个 Markdown**，只能按天目录解析；链接改写只发生在内存里，磁盘不动 |

读端把碎片展开成内联形态时把碎片内的 `attachments/x.png` 改写成 `seg_x/attachments/x.png`，
写端拆回碎片文件时再改回来。改写只认**该碎片自己的** `attachments/` 前缀，不会动别的碎片或
当天的共享附件。

### 14.4 分批实施

| 批次 | 内容 | 状态 |
|---|---|---|
| **C0** | 读端支持目录形态：引用目标校验（只认 `xxx.md` 与 `<目录>/content.md`）、仓库读路径、对账能发现目录形态碎片 | ✅ 已完成（零行为变更） |
| **C1** | 写端切目录形态：碎片写入 `<目录>/content.md`、旧形态惰性升级（迁移与保存时都会升级）、删除碎片连带删目录、索引 `file_name` 保持 id 派生的稳定键 | ✅ 已完成 |
| **C2** | 附件私有化：碎片附件增删查 API、链接基准双向改写、当天附件列表与容量统计的口径、删除/取消碎片时附件的去向 | ✅ 已完成 |
| **C3** | UI：碎片弹窗附件区、碎片卡片附件角标、删除/取消碎片的确认文案 | ✅ 已完成（正文里的碎片标题行角标未做，见 §14.6） |

### 14.6 界面长什么样

- **碎片编辑弹窗**：正文下面多一块「碎片附件」：列出这个碎片自带的文件（显示名 +
  大小），可以添加、点开预览、移除。添加时把引用行自动写进碎片正文，移除时把
  正文里的那一行一起去掉——正文是唯一真相，文件与正文永远一致。
- **碎片网格卡片**：右下角显示附件数量角标。
- **确认文案**：删除碎片会说明"碎片自带的附件一起移除"；取消碎片会说明"附件降级成
  当天的附件，不会被删除"。

### 14.7 遗留项

- **正文里的碎片标题行没有附件角标**：`lib/widgets/diary_block_editor.dart` 当时正被
  另一项功能的改动占用，动它会把别人的在制品一起带进提交，所以留到那一摊收工后再做
  （网格卡片已有角标，位置不同但信息一致）。
- **碎片正文里不能再引用当天的共享附件**：碎片正文里的附件链接一律按"碎片自己的
  附件"解释，要共享文件请放在日记正文里。


### 14.5 已知边界

- **备份不用改**：分类器按"日期目录 + 扩展名"判定，`diary/<日期>/seg_x/content.md` 仍按
  当天密钥加密（算日记正文），`diary/<日期>/seg_x/attachments/x.png` 仍算附件；
  恢复端的附件计数正则补了一条目录形态。
- **碎片私有附件只属于碎片**：不出现在当天的附件列表里，只在碎片自己的地方管理；
  但**占当天的 100 MB 额度**，不能从碎片目录绕过限额。
- **碎片之间不能互相引用附件**：碎片 A 的正文里写不出指向碎片 B 附件的链接
  （链接相对各自目录），要共享文件就用当天的共享附件。
- **Windows 路径深度 +2**（`<日期>/seg_<id>/attachments/<16位id>.png`），§11 已记过这个风险。
- **存量碎片里被摘走的附件引用找不回来**：历史上碎片正文里的附件引用行会被
  `DiaryContentBlocks.split` 摘到日记层，归属信息随之丢失，只能靠用户手工重挂。

## 15. 碎片 → 资料条目：多文档 + 引用（2026-12-12）

> 状态：已实施（数据层 + 编辑弹窗文档区 + 测试）。
> 起因：碎片如果只能装一份 `content.md`，遇到"一份资料由一篇说明 + 几份图片/PDF
> 组成"就不够用。结论是**不新增实体**：碎片本来就住在目录里，把目录用起来即可。

### 15.1 模型

| | 位置 | 说明 |
|---|---|---|
| **主文档** | `<seg_id>/content.md` | 固定文件名，承载 segment 头（标题/状态/标签/主题/变量增量）；当天主文件只引用它 |
| **额外文档** | `<seg_id>/*.md` | 任意多份纯 Markdown，平铺；不参与标签、主题索引与全文搜索 |
| **资料文件** | 资料库条目，正文写 `library://item/<id>` | **引用，不复制**：图片/PDF 只存资料库一份，不占日记配额 |
| **子目录** | 不支持 | 所有文档与引用平铺在资料条目目录一层 |

- 资料条目的"文件夹式编辑"= 详情弹窗里的「资料文档」区：文件列表（主文档置顶）、
  新建文档、打开/重命名/删除额外文档、`在文件夹中打开`（系统资源管理器）。
- 主文档的编辑入口仍然只有弹窗顶部的正文框，避免同一份文件两个编辑入口。
- 额外文档的标题取首个 Markdown 标题，没有标题时取文件名去 `.md`。
- 主题进展本来就是普通碎片，因此**每条进展也是资料条目**：主文档之外同样可以
  挂额外文档与引用资料库文件；主题时间线与索引仍只看主文档。

### 15.2 命名与写入规则

- 文档名平铺、只收 `.md`、不允许路径分隔符与 `..`；非法字符替换为 `_`，
  Windows 保留名（`CON` 等）前缀 `_`，主体最长 60 字符。
- 新建文档重名自动编号（`新文档.md` → `新文档 2.md`）；新建内容为 `# <标题>`。
- 文档写入走 `writeStringAtomically`；读写都在当天日记锁内。
- 碎片还没落盘（目录里没有 `content.md`）时拒绝新建文档，避免孤儿目录。

### 15.3 接口与改动

- `lib/data/diary_segment_docs.dart`：`DiarySegmentDoc`、命名规则与标题推导。
- `DiaryRepository`：`segmentDocs` / `segmentDocTexts` / `readSegmentDoc` /
  `saveSegmentDoc` / `createSegmentDoc` / `renameSegmentDoc` / `deleteSegmentDoc` /
  `segmentHasExtraDocs` / `segmentDirectoryPath`。
- `lib/widgets/diary_segment_docs.dart`：资料文档区 + 额外文档编辑器。
- `DiarySegmentEditDialog`：正文下方新增「资料文档」区；文档增删改后重建参考资料区。
- `DiarySegmentAttachments`：参考资料扫描从"主文档正文"扩到"全部文档"。
- `DiaryPage` 与编辑弹窗的「取消碎片」：有多份文档时**拒绝**，提示先删除或合并
  额外文档——取消只会把主文档还原进正文，碎片目录会整体删掉。

### 15.4 已知边界

- 额外文档不参与标签、主题变量与 `segment_index`；但**日记搜索会搜到它们**
  （界面顶栏「搜索」与 CLI/远程 `diary.search`），见 §15.6。
- 引用只支持资料库条目：文件先导入资料库再引用；资料库条目被删除后，引用显示
  「缺失」，不自动清理正文。
- 旧碎片里的 `attachments/` 私有附件由迁移搬进资料库（见 §16），不再长期保留在碎片目录；新资料一律走引用，不复制文件进日记目录。
- 备份无需改动：`diary/` 目录整体加密备份，资料库单独备份（`library/` + `library.db`）。

### 15.5 角标、删除与恢复口径

- 卡片角标：当天一次目录遍历同时算「额外文档数」与「`library://item/` 引用次数」
  （`DiaryRepository.segmentDocStatsForDate`），主题时间线的每条进展也显示同样的
  统计；引用扫描跳过超过 4 MB 的文档，宁可少算也不拖慢当天加载。
- 删除碎片：确认框会先查一次文档数，有额外文档时明确写「额外 N 份文档会一起移除」。
- 恢复预览的「N 篇日记」按天算：资料条目的主文档与额外文档属于当天内容，
  不重复计成多篇；恢复本身对所有 `diary/**/*.dbb` 通用解密写回，额外文档不会丢。

### 15.6 搜索：正文 + 资料文档

- 数据层 `DiarySearchService`（`lib/data/diary_search.dart`）：从最近 400 天倒序扫
  当天正文（含内联碎片）与 `extraDocsForDate` 给出的额外文档，大小写不敏感，
  最多 50 条；额外文档超过 1 MB 不参与搜索，避免一次请求读空大文件。
- 命中结构：`entry`（当天正文）与 `doc`（资料文档）；`doc` 带资料标题、资料 id
  与文档文件名，点开后先跳日期再打开对应资料条目。
- 界面：日记编辑区顶栏「搜索」按钮，弹窗输入防抖 250ms；CLI/远程
  `diary.search` 的命中同样会带 `segment` 与 `doc` 字段。

## 16. Phase 7：文件统一进资料库（落地）

- 归属唯一：二进制只存在资料库，日记与碎片都只保存 `library://item/<id>` 引用；侧栏模块由「当天文件」改为「引用」，只做导航，删除只去掉正文里的那一行。
- 本地附件池下线：`DiaryRepository` 的 `attachmentsFor` / `addAttachment` / `removeAttachment` / `attachmentDates` / `attachmentBytesFor` / `saveAttachmentBytes` 以及碎片私有附件的增删查全部删除，日历上的附件圆点同步移除。
- 迁移：`DiaryLocalAttachmentMigration`（`lib/data/diary_local_attachment_migration.dart`）扫描三种位置——`<日期>/attachments/`、`attachments/<日期>/`、`<日期>/<碎片目录>/attachments/`；先导入资料库，再改写正文/`content.md` 的链接，最后删本地副本。导入失败就保留原文件与原链接，可重复执行。
- 时机：解锁后的后台整理里跑一次（`diary_attachment_library_v1` 标记），打开某一天时再补一次该天的迁移；`DiaryPage.migrateLocalAttachments` 可关闭，供 widget 测试使用。
- 只读兜底：`DiaryAttachmentMarkdown.resolveLocalPath` 与 D6 的碎片目录前缀逻辑保留，未迁移的旧链接仍能渲染和解析路径，不再是主路径。

