import 'package:flutter/material.dart';

import 'package:dobuilder_app_kit/core/design_tokens.dart';
import 'package:dobuilder_app_kit/core/formatters.dart';
import 'package:dobuilder_app_kit/widgets/empty_state.dart';
import 'package:dobuilder_app_kit/data/diary_topic_records.dart';
import 'package:dobuilder_app_kit/data/diary_topic_repository.dart';
import 'package:dobuilder_app_kit/data/diary_topic_variables.dart';

/// 新建主题时的名称输入，返回去空白后的名称。
class TopicNameDialog extends StatefulWidget {
  const TopicNameDialog({super.key, this.initialName = ''});

  final String initialName;

  @override
  State<TopicNameDialog> createState() => _TopicNameDialogState();
}

class _TopicNameDialogState extends State<TopicNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isEmpty) {
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建主题'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: '名称',
          hintText: '如：长期关注、读书笔记',
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        FilledButton(onPressed: _submit, child: const Text('创建')),
      ],
    );
  }
}

/// 搜索并选择一个主题，返回主题记录。
class TopicPickerDialog extends StatefulWidget {
  const TopicPickerDialog({
    super.key,
    required this.topics,
    this.initialQuery = '',
  });

  final List<DiaryTopic> topics;
  final String initialQuery;

  @override
  State<TopicPickerDialog> createState() => _TopicPickerDialogState();
}

class _TopicPickerDialogState extends State<TopicPickerDialog> {
  late final TextEditingController _queryController = TextEditingController(
    text: widget.initialQuery,
  );

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  List<DiaryTopic> get _filtered {
    final query = _queryController.text.trim().toLowerCase();
    if (query.isEmpty) {
      return widget.topics;
    }
    return [
      for (final topic in widget.topics)
        if (topic.name.toLowerCase().contains(query)) topic,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final filtered = _filtered;
    return AlertDialog(
      title: const Text('主题'),
      content: SizedBox(
        width: 460,
        height: 420,
        child: Column(
          children: [
            TextField(
              controller: _queryController,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '搜索主题',
                prefixIcon: Icon(Icons.search_rounded),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: filtered.isEmpty
                  ? const EmptyState(
                      icon: Icons.public_rounded,
                      title: '没有匹配的主题',
                      message: '',
                      compact: true,
                    )
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final topic = filtered[index];
                        return ListTile(
                          leading: Icon(
                            Icons.public_rounded,
                            size: 18,
                            color: scheme.primary,
                          ),
                          title: Text(topic.name),
                          subtitle: Text(formatTopicDate(topic.createdAt)),
                          onTap: () => Navigator.of(context).pop(topic),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// 主题列表弹窗：由功能面板的「主题」入口打开。
class TopicListDialog extends StatefulWidget {
  const TopicListDialog({
    super.key,
    required this.topics,
    required this.archivedTopics,
    required this.onOpenTopic,
    required this.onCreateTopic,
    required this.onSearch,
  });

  final List<DiaryTopic> topics;
  final List<DiaryTopic> archivedTopics;
  final ValueChanged<DiaryTopic> onOpenTopic;
  final VoidCallback onCreateTopic;
  final VoidCallback onSearch;

  @override
  State<TopicListDialog> createState() => _TopicListDialogState();
}

class _TopicListDialogState extends State<TopicListDialog> {
  bool _showArchived = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final navigator = Navigator.of(context);
    final topics = _showArchived ? widget.archivedTopics : widget.topics;
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            _showArchived ? Icons.archive_outlined : Icons.public_rounded,
            size: 18,
            color: _showArchived ? scheme.onSurfaceVariant : scheme.primary,
          ),
          const SizedBox(width: 8),
          Text(_showArchived ? '已归档的主题' : '主题'),
          const SizedBox(width: 8),
          Text(
            '${topics.length}',
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w700,
              color: _showArchived ? scheme.onSurfaceVariant : scheme.primary,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        height: 420,
        child: topics.isEmpty
            ? EmptyState(
                icon: _showArchived
                    ? Icons.archive_outlined
                    : Icons.public_rounded,
                title: _showArchived ? '没有归档的主题' : '还没有主题',
                message: _showArchived ? '归档会保留全部进展，可随时恢复。' : '',
                compact: true,
              )
            : GridView.builder(
                key: ValueKey(
                  _showArchived
                      ? 'diary-topic-list-archived'
                      : 'diary-topic-list-active',
                ),
                padding: EdgeInsets.zero,
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 180,
                  mainAxisExtent: 52,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                ),
                itemCount: topics.length,
                itemBuilder: (context, index) => _buildTile(
                  topics[index],
                  scheme,
                  navigator,
                  archived: _showArchived,
                ),
              ),
      ),
      actions: [
        if (widget.archivedTopics.isNotEmpty)
          TextButton.icon(
            onPressed: () => setState(() => _showArchived = !_showArchived),
            icon: Icon(
              _showArchived ? Icons.inbox_rounded : Icons.archive_outlined,
              size: 16,
            ),
            label: Text(_showArchived ? '显示在用' : '已归档'),
          ),
        TextButton.icon(
          onPressed: () {
            navigator.pop();
            widget.onSearch();
          },
          icon: const Icon(Icons.search_rounded, size: 16),
          label: const Text('搜索'),
        ),
        TextButton.icon(
          onPressed: () {
            navigator.pop();
            widget.onCreateTopic();
          },
          icon: const Icon(Icons.add_rounded, size: 16),
          label: const Text('新建'),
        ),
        TextButton(onPressed: () => navigator.pop(), child: const Text('关闭')),
      ],
    );
  }

  Widget _buildTile(
    DiaryTopic topic,
    ColorScheme scheme,
    NavigatorState navigator, {
    required bool archived,
  }) {
    final subtitle = archived
        ? '${formatTopicShortDate(topic.createdAt)} · 已归档'
        : formatTopicShortDate(topic.createdAt);
    return Tooltip(
      message: '创建于 ${formatTopicDate(topic.createdAt)}',
      child: Material(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            navigator.pop();
            widget.onOpenTopic(topic);
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 7, 10, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  topic.name.trim().isEmpty ? '未命名' : topic.name.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w600,
                    color: archived
                        ? scheme.onSurfaceVariant
                        : scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 列表项里的短日期（月-日）；完整日期用于 tooltip 与详情。
String formatTopicShortDate(DateTime date) {
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$month-$day';
}

/// 完整日期（年-月-日），用于主题的创建时间展示。
String formatTopicDate(DateTime date) {
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '${date.year}-$month-$day';
}

String formatDateKeyFromString(String dateKey) {
  final date = DateTime.tryParse(dateKey);
  return date == null ? dateKey : formatDateKey(date);
}

/// 主题详情：顶部是各变量的累计值，下方是按日期倒序的记录列表。
///
/// 数据由调用方备好并传入：变量定义来自 `topic_variables`，累计值与记录都来自
/// `topic_records` / `topic_record_values`。对话框本身无 IO，便于测试。
class TopicDetailDialog extends StatelessWidget {
  const TopicDetailDialog({
    super.key,
    required this.topicTitle,
    required this.variables,
    required this.totals,
    required this.records,
    this.description = '',
    this.archived = false,
    this.onEditTopic,
    this.onArchive,
    this.onRestore,
    this.onDelete,
    this.onCreateRecord,
    this.onEditRecord,
    this.onDeleteRecord,
  });

  final String topicTitle;
  final String description;
  final bool archived;
  final List<TopicVariable> variables;

  /// 变量 id → 累计 micros。
  final Map<String, int> totals;

  /// 按日期倒序的主题记录。
  final List<DiaryTopicRecord> records;

  final VoidCallback? onEditTopic;
  final VoidCallback? onArchive;
  final VoidCallback? onRestore;
  final VoidCallback? onDelete;
  final VoidCallback? onCreateRecord;
  final ValueChanged<DiaryTopicRecord>? onEditRecord;
  final ValueChanged<DiaryTopicRecord>? onDeleteRecord;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final trimmedDescription = description.trim();
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
      title: Row(
        children: [
          Icon(
            archived ? Icons.archive_outlined : Icons.bookmark_rounded,
            size: 18,
            color: archived ? scheme.onSurfaceVariant : scheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(topicTitle.isEmpty ? '未命名主题' : topicTitle)),
          if (archived)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '已归档',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
      content: SizedBox(
        width: 460,
        height: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (variables.isNotEmpty) _buildTotals(scheme),
            if (trimmedDescription.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                trimmedDescription,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Text(
                  '记录 · ${records.length} 条',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                if (onCreateRecord != null)
                  TextButton.icon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      onCreateRecord!();
                    },
                    icon: const Icon(Icons.add_rounded, size: 16),
                    label: const Text('新增记录'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Expanded(
              child: records.isEmpty
                  ? EmptyState(
                      icon: Icons.trending_up_rounded,
                      title: '还没有记录',
                      message: onCreateRecord == null
                          ? '归档主题的记录不可编辑。'
                          : '点「新增记录」记一笔；主题只做变量统计，不写进日记正文。',
                      compact: true,
                    )
                  : ListView.builder(
                      itemCount: records.length,
                      itemBuilder: (context, index) =>
                          _buildRecordTile(context, records[index], scheme),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        if (archived)
          TextButton.icon(
            onPressed: onRestore == null
                ? null
                : () {
                    Navigator.of(context).pop();
                    onRestore!();
                  },
            icon: const Icon(Icons.unarchive_rounded, size: 16),
            label: const Text('恢复'),
          )
        else ...<Widget>[
          if (onEditTopic != null)
            TextButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                onEditTopic!();
              },
              icon: const Icon(Icons.edit_rounded, size: 16),
              label: const Text('编辑主题'),
            ),
          if (onArchive != null)
            TextButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                onArchive!();
              },
              icon: const Icon(Icons.archive_outlined, size: 16),
              label: const Text('归档'),
            ),
        ],
        if (onDelete != null)
          TextButton.icon(
            onPressed: () {
              Navigator.of(context).pop();
              onDelete!();
            },
            icon: const Icon(Icons.delete_outline_rounded, size: 16),
            label: const Text('删除'),
            style: TextButton.styleFrom(foregroundColor: scheme.error),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget _buildTotals(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        children: [
          for (final variable in variables)
            _TotalTile(
              label: variable.name,
              value: TopicVariables.formatMicros(
                totals[variable.id] ?? 0,
                variable.scale,
                unit: variable.unit,
              ),
              scheme: scheme,
            ),
        ],
      ),
    );
  }

  Widget _buildRecordTile(
    BuildContext context,
    DiaryTopicRecord record,
    ColorScheme scheme,
  ) {
    final values = <String>[
      for (final variable in variables)
        if (record.values[variable.id] != null &&
            record.values[variable.id] != 0)
          '${variable.name} '
              '${TopicVariables.formatMicros(record.values[variable.id]!, variable.scale, unit: variable.unit)}',
    ];
    final subtitle = <String>[
      formatDateKeyFromString(record.dateKey),
      if (values.isNotEmpty) values.join(' · '),
    ].join(' · ');

    return ListTile(
      dense: true,
      leading: Icon(
        Icons.notes_rounded,
        size: 18,
        color: scheme.onSurfaceVariant,
      ),
      title: Text(
        record.note.trim().isEmpty ? '未命名记录' : record.note.trim(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: onEditRecord == null
          ? null
          : () {
              Navigator.of(context).pop();
              onEditRecord!(record);
            },
      trailing: onDeleteRecord == null
          ? null
          : IconButton(
              tooltip: '删除记录',
              icon: Icon(
                Icons.delete_outline_rounded,
                size: 17,
                color: scheme.error,
              ),
              onPressed: () {
                Navigator.of(context).pop();
                onDeleteRecord!(record);
              },
            ),
    );
  }
}

/// 一条主题记录的编辑结果；数值统一是 micros（真实值 × 10^4）。
class TopicRecordEditResult {
  const TopicRecordEditResult({
    required this.dateKey,
    required this.note,
    required this.values,
  });

  final String dateKey;
  final String note;
  final Map<String, int> values;
}

/// 新增 / 编辑主题记录：日期 + 备注 + 各变量数值，只写数据库。
class TopicRecordDialog extends StatefulWidget {
  const TopicRecordDialog({
    super.key,
    this.record,
    required this.variables,
    required this.todayKey,
  });

  final DiaryTopicRecord? record;
  final List<TopicVariable> variables;
  final String todayKey;

  @override
  State<TopicRecordDialog> createState() => _TopicRecordDialogState();
}

class _TopicRecordDialogState extends State<TopicRecordDialog> {
  late final TextEditingController _dateController;
  late final TextEditingController _noteController;
  late final Map<String, TextEditingController> _valueControllers;
  String? _error;

  @override
  void initState() {
    super.initState();
    final record = widget.record;
    _dateController = TextEditingController(
      text: record?.dateKey ?? widget.todayKey,
    );
    _noteController = TextEditingController(text: record?.note ?? '');
    _valueControllers = {
      for (final variable in widget.variables)
        variable.id: TextEditingController(
          text: record == null
              ? ''
              : (record.values[variable.id] == null ||
                    record.values[variable.id] == 0)
              ? ''
              : TopicVariables.formatMicros(
                  record.values[variable.id]!,
                  variable.scale,
                ),
        ),
    };
  }

  @override
  void dispose() {
    _dateController.dispose();
    _noteController.dispose();
    for (final controller in _valueControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _save() {
    final rawDate = _dateController.text.trim();
    final parsed = DateTime.tryParse(rawDate);
    if (parsed == null) {
      setState(() => _error = '日期格式应为 YYYY-MM-DD');
      return;
    }
    final values = <String, int>{};
    for (final variable in widget.variables) {
      final text = _valueControllers[variable.id]?.text.trim() ?? '';
      if (text.isEmpty) {
        continue;
      }
      final micros = TopicVariables.parseToMicros(text);
      if (micros == null) {
        setState(() => _error = '变量「${variable.name}」的数值不合法');
        return;
      }
      values[variable.id] = micros;
    }
    Navigator.of(context).pop(
      TopicRecordEditResult(
        dateKey: formatDateKey(parsed),
        note: _noteController.text.trim(),
        values: values,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.record == null ? '新增记录' : '编辑记录'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _dateController,
                decoration: const InputDecoration(
                  labelText: '日期',
                  hintText: 'YYYY-MM-DD',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _noteController,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: '备注',
                  hintText: '这条记录说明了什么',
                  isDense: true,
                ),
              ),
              for (final variable in widget.variables) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _valueControllers[variable.id],
                  decoration: InputDecoration(
                    labelText: variable.unit.isEmpty
                        ? variable.name
                        : '${variable.name}（${variable.unit}）',
                    hintText: '留空表示不记',
                    isDense: true,
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: AppTextSizes.caption,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}

class _TotalTile extends StatelessWidget {
  const _TotalTile({
    required this.label,
    required this.value,
    required this.scheme,
  });

  final String label;
  final String value;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 96),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: AppTextSizes.titleLarge,
              fontWeight: FontWeight.w600,
              color: scheme.primary,
            ),
          ),
        ],
      ),
    );
  }
}
