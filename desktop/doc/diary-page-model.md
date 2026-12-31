# 日记页模型（当前）

> 状态：实施中。本文件取代 `diary-segment-model.md`（碎片=原子）、`diary-tags.md`（标签目标含提醒）、
> `diary-topic-entity.md` / `diary-topic-progress-model.md`（主题进展=碎片）中相互冲突的章节。
> 一句话：**日记里只有「页」，一页就是一个碎片；提醒不属于日记内容；主题只做变量统计。**

## 1. 定稿

| 概念 | 是什么 | 边界 |
|---|---|---|
| **页 Page** | 日记里唯一的内容原子：标题（可空）+ 正文 + 状态 + 标签 + 创建时间 | 一天 N 页；页签即页；默认页承载自由文本 |
| **页附件/文档** | 页目录下的额外 Markdown 与资料库引用 | 归属页，不归属"当天" |
| **提醒 Reminder** | 独立的定时功能 | 不属于页、不打标签；日记只记录"某页/某天发起了提醒" |
| **日记变量 Variable** | 全局声明的具名变量 + 带日期的增量记录 | 不关联页、不承载内容；只写 `diary_annotations.db` |
| **标签 Tag** | 页的轻量标记 | 目标只有页，没有提醒/主题 |

推论：

- 一天的主文件只是**有序索引**，不存正文。
- "引用"（`library://item/<id>`）只写在页正文里，不再有"当天引用"这一层。
- 变量记录与日记页互不依赖：删页不影响统计，记一笔不碰任何 Markdown。

## 2. 存储

```
数据目录/diary/
  2026-12-15/
    2026-12-15.md                 # 日索引：只有有序引用行
    pages/pg_1a2b3c4d/
      content.md                  # 页正文（唯一真相）
      会议记录.md                 # 额外资料文档，0..n 份，平铺
    pages/pg_5e6f7a8b/
      content.md
```

日索引：

```markdown
- [上午](pages/pg_1a2b3c4d/content.md)
- [下午](pages/pg_5e6f7a8b/content.md)
```

- 引用行里的标题是投影，改标题时由 App 重写；真正的 id、标题与正文都在 `content.md`。
- 索引行缺失/断链只报告不吞内容（对账见 §6）。
- 一天没有内容时不写索引文件；打开新日期时 UI 用内存里的一个空默认页，首次保存才生成 `pg_` id。
- 空目录清理与旧布局读兼容（扁平 `<date>.md`）保留，但写入只走新布局。

页正文头：

```markdown
<!-- page id="pg_1a2b3c4d" title="上午" status="todo" tags="会议,排期" created="2026-12-15T09:12:00+08:00" -->
正文是纯 Markdown，可以含图片、普通链接与 `library://item/<id>` 引用行。
```

- `id` 统一 `pg_` + 8 位十六进制，目录名 = id。
- `status` 缺省不写（无状态）；取值 `todo` / `doing` / `done`，文案"未完成 / 进行中 / 已完成"。
- `tags` 存标签名（文件自描述，改名重写文件）。
- `created` 为创建时间。
- **已删除字段**：`segment:start/end` 块标记、`topic`、`topicName`、`deltas`、`global`、`vars`。旧文件里的这些值只在迁移时解析，迁移后不再写。
- **内联碎片入口已移除**：顶部「碎片」网格与右键「转化为碎片」都不再提供；`DiarySegmentMarkdown` 的解析/渲染只保留给旧格式兼容与迁移前兜底，新内容只通过页签分页创建页。

## 3. 数据库（`diary_annotations.db` v16）

```sql
CREATE TABLE page_index (
  date_key TEXT NOT NULL, page_id TEXT NOT NULL, file_name TEXT NOT NULL,
  title TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT '',
  created_at INTEGER, mtime INTEGER, size INTEGER,
  PRIMARY KEY (date_key, page_id)
);
CREATE INDEX idx_page_index_tag_keys ON page_index(date_key, page_id);

CREATE TABLE page_tags (
  date_key TEXT NOT NULL, page_id TEXT NOT NULL, tag TEXT NOT NULL,
  PRIMARY KEY (date_key, page_id, tag)
);

CREATE TABLE diary_variables (
  id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE,
  unit TEXT NOT NULL DEFAULT '', scale INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
);

CREATE TABLE diary_variable_records (
  id TEXT PRIMARY KEY, variable_id TEXT NOT NULL, date_key TEXT NOT NULL,
  delta_micros INTEGER NOT NULL, note TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL
);
```

- `page_index` / `page_tags` 是纯派生表，可清空重建。
- `diary_variables` / `diary_variable_records` 是日记变量的唯一真相，`clear()` 不得触碰。
- 旧主题表（`topics` / `topic_variables` / `topic_records` / `topic_record_values`）已在 v16 删除，旧数据舍弃。
- 已删除表：`taggings`、`segment_index`、`segment_tags`、`segment_deltas`、`topic_variable_changes`。
- 保留表：`tag_catalog`（名字/颜色）、`reminders`、`app_meta`。

## 4. 日记变量

- 变量是全局声明的具名计量项（名称/单位/小数位），不再有主题层；改名不影响历史记录。
- 每条记录是某天的一次增量（可正可负）+ 可选备注，统一按 micros 落库；当前值 = 全部增量求和，操作后数值按日期顺序累加派生，不落盘。
- 记录不关联日记页；日记界面展示当日变量变化条（名称、增量、操作后数值），并提供「记一笔」与变量工作区（声明/编辑/删除变量、查看与编辑全部记录）。
- 删除变量级联删除其记录（二次确认）。

## 5. 提醒

- 提醒独立：调度、通知、稍后提醒都在 `reminder_core` / `DiaryReminderService`，与页无关。
- **提醒不打标签**：`tag_catalog` / `page_tags` 只服务页。
- 日记里唯一与提醒有关的界面是底部只读区：列出"本篇日记里发起过的提醒"（时间 + 文案，点击打开提醒详情）。当天到点的提醒不在日记里展示，去「提醒工具」看。
- 日记顶部保留"新建提醒"入口，日期预填当前选中日期；创建成功后记入底部只读区。

## 6. 迁移（`pages_unified_v1`）

一次性把旧数据拆成"一页一碎片"，要求正文逐字保留：

1. 旧页标记 `<!-- page:start -->` 拆成页；页内内联碎片与 `seg_x.md` / `seg_x/content.md` 引用**各自变成独立页**。
2. 旧的整天引用（`library://` 行）统一挂到当天第一页，报告中单列（旧模型无法还原页位置）。
3. 旧碎片头部的 `topic` + `deltas` 不再迁移为变量记录（旧主题数据舍弃），正文保留为普通页。
4. `seg_x/*.md` 额外文档移到 `pages/pg_x/*.md`；旧 id 统一改为 `pg_`。
5. 重建 `page_index` / `page_tags`；删除 §3 列出的旧表与 `taggings`；`tag_catalog` 保留。
6. 迁移前快照 `diary/` 与 `diary_annotations.db` 到 `<数据目录>/.migration_snapshots/pages_unified_v1/`；失败不写标记、可续跑；成功后写迁移报告。

## 7. 一致性与排障

1. 一天所有写入走按日期锁；写序固定"页文件 → 日索引"。
2. 页文件是真相，索引是派生；索引丢了可由页目录重建。
3. 删除页 = 删页目录 + 删索引行 + 清索引；取消某一页不叫"取消碎片"。
4. 标签目录只在 `tag_catalog`；页标签写在文件头部，`page_tags` 只是索引。
5. 改标题/标签/状态必须重写索引行与索引行投影。
6. 搜索/标签命中用"日期 + 页 id"定位；CLI/机器人输出带 `pageId/pageTitle`。
7. 旧备份恢复后迁移标记缺失会自动重跑；迁移对新格式是 no-op。
