# 日记标签

> **已被 `diary-page-model.md` 取代（2026-12-15）**：日记的原子统一为「页」，标签目标只剩页；
> 提醒不再打标签，也不再出现在标签工作区与搜索里。下文保留历史细节，目标类型以新文档为准。

日记里的标签是一套统一模型（历史）：**Segment（含全局 Segment）和提醒**共用同一张标签目录（`tag_catalog`）和同一张多态关联表（`taggings`）。正文里不再写 `[#...]` 内联标记；**标签只能打给 Segment 和提醒，正文文字不再支持文本范围标注**。话题已升级为全局 Segment，不再是标签的可选目标。

## 数据存在哪

| 内容 | 位置 |
|---|---|
| 标签目录（名字、颜色、时间戳） | `diary_annotations.db` → `tag_catalog` |
| 标签关联（打在哪个目标上） | `diary_annotations.db` → `taggings`（`target_type` 仅 `segment` / `reminder`） |
| 提醒（独立功能，不属于 Segment） | `diary_annotations.db` → `reminders` |
| 日记正文 | `<数据目录>/diary/YYYY-MM-DD/YYYY-MM-DD.md`（旧布局 `diary/YYYY-MM-DD.md` 兼容读取） |
| Segment 文件 | `<数据目录>/diary/YYYY-MM-DD/seg_xxx.md`，头部 `tags="a,b"` 是标签名的**镜像**（全局 Segment 同此格式，仅多 `global="1"`） |
| Segment 派生索引 | `diary_annotations.db` → `segment_index` / `segment_tags`（含 `is_global`，可随时重建） |
| 遗留话题容器 | `diary_annotations.db` → `topics`，仅作历史迁移的空壳，新代码不读写 |

**密码库 `do_builder.db` 是 SQLCipher 加密的密码条目库（只有 `password_entries` 表），不要把日记表放进去。** 日记元数据全部在 `diary_annotations.db`，schema 版本 v10。数据目录由 `AppConfig.readDataDirectory()` 决定，默认 `%APPDATA%\DoBuilder\data`。

### 表结构

```sql
CREATE TABLE tag_catalog (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL UNIQUE COLLATE NOCASE, -- 重名忽略大小写
  color INTEGER NOT NULL,                   -- ARGB32
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

CREATE TABLE taggings (
  tag_id TEXT NOT NULL,
  target_type TEXT NOT NULL,  -- segment | reminder（旧值 topic / text_range / todo 由迁移兜底清理）
  target_id TEXT NOT NULL,    -- Segment id / 提醒 id
  date_key TEXT,              -- 提醒用于跳回日期；全局 Segment 不绑定日期
  PRIMARY KEY (tag_id, target_type, target_id)
);
```

`diary_annotations.db` 由 `DiaryMetaDatabase` 打开；v3 新增 `taggings`（按标签 id 关联），v4 新增 `reminders` 与 `app_meta`，v7 删掉已下线的 `annotations` / `annotation_tags` 表并清理 `text_range` 关联，v10 给 `segment_index` 加 `is_global`（Segment 全局标记）。

## 目标类型

标签目标只有两类，取值来自 `DiaryTagTargetType`（`segment` / `reminder`），**没有 topic 目标**：

| 类型 | `target_id` | `date_key` | 展示文案来源 |
|---|---|---|---|
| `segment` | Segment id | 本地 Segment 为所属日期；全局 Segment 不绑定日期 | 标题优先读 `segment_index`，缺失时回读 Markdown |
| `reminder` | `reminders.id` | 提醒日期 | `reminders.message` |

Segment 的标签真相在 `seg_xxx.md` 头部（全局 Segment 同此格式），`taggings(segment)` 是遗留镜像、由迁移清理；枚举保留 `segment` 以承载这类关联与搜索。`DiaryTagTargetType.tryFromDb` 会跳过无法识别的目标类型（如旧库残留的 `text_range` / `topic`），`taggingsForTag` 不会因残留数据抛异常。

`DiaryTagRepository` 是唯一入口：`ensureTag`（重名返回已有条目）、`setTargetTags`（整体替换某目标的标签）、`removeTarget`（目标删除时清理关联）、`updateTargetDate`（目标改期时同步日期）、`taggingsForTag`（跨日期搜索）、`usageCounts`（按目标的标签统计）。

## 关键流程

### Segment / 提醒打标签

- Segment：`DiarySegmentEditDialog`（本地/全局通用）里用 `DiaryTagEditor` 编辑标签，保存时随文件头部 `tags` 写回并整体替换 `setTargetTags(segment, segment.id, names, dateKey: 所属日期)`；删除 Segment 时 `removeTarget`。全局 Segment 同样可打标签，不绑定日期。
- 提醒：`DiaryReminderDialog` 里即时落库。`DiaryReminderService.addReminder` / `updateReminder` 接收 `tagNames` 并写入 `taggings(reminder)`；提醒改期时同步更新关联的 `date_key`；删除提醒时先 `removeTarget` 再删提醒。
- 历史话题的标签已在一次性迁移中转为对应全局 Segment 的标签（见 [diary-segment-model.md](./diary-segment-model.md) 的 Phase 5），话题不再是标签目标。

`DiaryTagEditor` 只维护标签名列表，不直接读写数据库，因此既能用于本地副本式编辑（Segment 弹窗），也能用于即时落库（提醒）。

### 标签工作区（搜索 + 管理）

右上角的「标签」入口打开 `TagWorkspaceDialog`（`screens/diary_tag_dialogs.dart`），左边是标签目录、右边是选中标签的命中记录：

- 左侧支持按名字过滤标签，并就地改名、改色、删除；
- 选中标签后由 `DiaryTagSearchService.search(tagName)` 查一次 `taggings` / `segment_index`，再按目标类型补展示文案：
  - Segment：优先读 `segment_index`，索引缺失时按日期回读 Markdown 取标题；本地 Segment 跳回对应日期，全局 Segment 通过侧栏「全局」入口访问；
  - 提醒：从 `reminders` 批量取 `message`，跳回对应日期。
- 命中结果只有 Segment 与提醒两类，不再有话题命中。

### 统计

- `DiaryReminderRepository.statusCounts()`：按 `pending` / `done` 汇总提醒数量。
- `DiaryTagRepository.usageCounts(targetType)`：按标签汇总某类目标的使用次数。
- `DiaryReminderService.stats()` 合并两者，提醒管理弹窗顶部展示“待提醒 / 已完成”和提醒标签计数。

## 一致性约定

1. 标签定义只在 `tag_catalog`；关联对提醒存 `taggings`，对 Segment 以文件头部 `tags` 为真相、`taggings(segment)` 只是遗留镜像，由迁移清理。不要复制到其它表。
2. `setTargetTags` 是整体替换语义；传入空列表等于清空该目标的标签。
3. 删除目标（Segment、提醒）必须调用 `removeTarget`，否则会留下搜得到、跳不过去的孤儿关联。
4. 目标换日期时必须同步 `taggings.date_key`（提醒通过 `updateTargetDate` 自动处理）；全局 Segment 不绑定日期。
5. 标签名统一 `trim`，重名判断忽略大小写，由 `ensureTag` 保证目录唯一。
6. `do_builder.db` 保持密码库专用，日记迁移不要写入该文件。
7. **标签改名或删除会重写 Segment 文件头部的标签名**（本地与全局 Segment 一并处理）：文件里存的是名字，只改数据库会让文件留着旧名字。改写逐日进行并同步刷新索引；匹配忽略大小写，改名撞上已有标签时自动合并成一条。
8. Segment 编辑弹窗展示的标签是「数据库 ∪ 文件头部」的并集：用户直接改过文件时，不会因为数据库里没有而在保存时被抹掉；移除仍然以弹窗结果为准。
9. 不得新建 `target_type = topic` 的关联；历史话题标签已折叠为全局 Segment 的标签，旧 `topic` 行由迁移清空。

## 排障

- 标签读写失败不会阻断正文保存或提醒 CRUD，但界面会提示“保存标签失败”。
- 搜索不到刚打的标签：确认目标类型对应的 `taggings` 行存在、`date_key` 正确，以及目标本身没有已被删除（搜索会跳过孤儿片段/提醒）。
- 提醒在搜索里显示“提醒”而不是文案：`reminders` 里找不到对应 id（孤儿关联），或搜索服务没有注入 `DiaryReminderRepository`。

## 已知边界

- Segment 标题只存在 Markdown 里，搜索时需要逐日期回读文件；日期很多时有可感知 IO 成本。
  （标签搜索已改为优先读 `segment_index`，索引缺失时才回退逐日回读。）
- 标签删除会移除所有目标上的关联，Segment / 提醒本身保留（含全局 Segment）。
- 标签工作区支持改名、改色；关联按 `tag_id` 保存，改名不会丢失任何目标。
