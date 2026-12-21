import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../composition/app_scope.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../data/diary_attachment_markdown.dart';
import '../data/diary_repository.dart';
import '../data/diary_segment_markdown.dart';
import '../data/diary_topic_repository.dart';
import '../data/diary_topic_variables.dart';
import '../models/diary_tag_catalog.dart';
import 'diary_tag_editor.dart';
import 'diary_segment_attachments.dart';
import 'diary_segment_docs.dart';
import 'diary_segment_status_button.dart';

/// 以右侧半屏面板的形式打开 Segment 详情。
///
/// 保留与 `showDialog` 一致的返回值语义（保存/删除/还原通过
/// [DiarySegmentEditResult] 回传，取消或点遮罩返回 null），但把内容贴在窗口
/// 右侧、占据约一半宽度，并从右向左滑入。窄窗口下会保证最小宽度，避免
/// 标签与话题区被挤坏。
Future<T?> showDiarySegmentEditor<T>({
  required BuildContext context,
  required DiarySegmentEditDialog dialog,
}) {
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭碎片详情',
    barrierColor: Colors.black54,
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (context, animation, secondaryAnimation) {
      final width = MediaQuery.sizeOf(context).width;
      return Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          width: (width / 2).clamp(420.0, width).toDouble(),
          height: double.infinity,
          child: dialog,
        ),
      );
    },
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      return SlideTransition(
        position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero)
            .animate(
              CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
            ),
        child: FadeTransition(opacity: animation, child: child),
      );
    },
  );
}

/// Segment 编辑弹窗的返回值：保存返回修改后的块，删除返回删除标记，
/// 「取消 Segment」返回还原标记（由调用方把内容写回正文）。
///
/// [tagNames] 是弹窗里编辑后的标签名列表，由调用方负责写入 taggings。
class DiarySegmentEditResult {
  const DiarySegmentEditResult.save(this.segment, {this.tagNames = const []})
    : deleted = false,
      restoreToBody = false;

  const DiarySegmentEditResult.delete(this.segment, {this.tagNames = const []})
    : deleted = true,
      restoreToBody = false;

  const DiarySegmentEditResult.restore(this.segment, {this.tagNames = const []})
    : deleted = false,
      restoreToBody = true;

  final DiarySegmentBlock segment;
  final List<String> tagNames;
  final bool deleted;

  /// 取消 Segment：块不再存在，标题与正文降级成日记正文。
  final bool restoreToBody;
}

/// Segment 详情弹窗：正文是唯一的内容输入，置顶且默认更高更醒目。
///
/// Segment 不再内嵌多条进展；归属哪个主题、对主题变量贡献多少增量，作为
/// 低频元数据放在正文下方的卡片里编辑。标签、可见范围同在那张卡片里。
/// 「重命名」「取消 Segment」「删除」等低频操作收进右上角菜单，具体后果在
/// 确认框里说明；底部只保留取消与保存。编辑在本地副本上进行，只有点击
/// "保存"才通过 [DiarySegmentEditResult] 返回新块；点击"取消"或关闭弹窗
/// 不会修改任何内容。
class DiarySegmentEditDialog extends StatefulWidget {
  const DiarySegmentEditDialog({
    super.key,
    required this.segment,
    this.initialTags = const [],
    this.availableTags = const [],
    this.availableTopics = const [],
    this.variablesByTopic = const {},
    this.loadTopicTotals,
    this.asPanel = false,
    this.repository,
    this.isNew = false,
  });

  final DiarySegmentBlock segment;
  final List<String> initialTags;
  final List<DiaryTagCatalogItem> availableTags;

  /// 可选的主题列表，供「归属主题」选择器展示。空列表时仍可手动清空归属。
  final List<DiaryTopic> availableTopics;

  /// 每个主题已声明的变量（主题 id → 变量定义）。碎片只能对这些变量记数。
  final Map<String, List<TopicVariable>> variablesByTopic;

  /// 读取某主题各变量的累计值（键=变量名，值=固定精度 micros）。
  ///
  /// 有它时变量行会显示「当前累计 → 保存后」的预览；为空时只显示本次增量。
  final Future<Map<String, int>> Function(String topicId)? loadTopicTotals;

  /// true 时以右侧半屏面板呈现（由 [showDiarySegmentEditor] 负责路由与动画）；
  /// false 时保持原来的居中 AlertDialog，兼容既有调用与测试。
  final bool asPanel;

  /// 碎片附件区用它读写碎片自带的文件；为空时从 [AppScope] 里取。
  final DiaryRepository? repository;

  /// 新增模式：这条碎片还没有写进日记，保存后由调用方追加到当天。
  ///
  /// 新增时隐藏只对「已存在的碎片」有意义的操作（重命名、取消碎片、删除），
  /// 归属主题、变量记录、标签、状态照常可填；标题为空时取正文首个非空行，
  /// 避免每一条新增的碎片都叫「未命名碎片」。
  final bool isNew;

  @override
  State<DiarySegmentEditDialog> createState() => _DiarySegmentEditDialogState();
}

class _DiarySegmentEditDialogState extends State<DiarySegmentEditDialog> {
  late final TextEditingController _bodyController;

  /// 当前主题已声明变量的输入控制器；未声明的变量不出现在这里。
  final Map<String, TextEditingController> _deltaControllers = {};

  /// 原文里引用了未声明变量的条目，只读保留，保存时原样带回。
  final List<String> _undefinedDeltas = [];

  /// 当前主题各变量的累计值（micros）。[_totalsLoaded] 区分「还没加载」与「累计为 0」。
  Map<String, int> _topicTotals = const {};
  bool _totalsLoaded = false;

  /// [_topicTotals] 对应的主题 id，用来判断换主题时要不要先清空旧累计。
  String _totalsTopicId = '';

  /// 主题切换时的请求序号，丢弃过期的累计查询结果。
  int _totalsSerial = 0;
  final ScrollController _scrollController = ScrollController();
  late String _title;
  late String _status;
  late String _topic;
  late String _topicName;
  late final List<String> _tags;
  bool _deleted = false;
  bool _restoreToBody = false;

  /// 资料文档增删改的版本号：参考资料区按它重建，重新扫描所有文档。
  int _docsRevision = 0;

  @override
  void initState() {
    super.initState();
    _bodyController = TextEditingController(text: widget.segment.body);
    _title = widget.segment.title;
    _status = widget.segment.status;
    _topic = widget.segment.topic;
    _topicName = widget.segment.topicName;
    _loadDeltas(_topic);
    unawaited(_loadTopicTotals(_topic));
    _tags = [...widget.initialTags];
  }

  @override
  void dispose() {
    _bodyController.dispose();
    for (final controller in _deltaControllers.values) {
      controller.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  /// 打开主题选择器；返回选中的主题（null 表示取消）。
  Future<DiaryTopic?> _pickTopic() {
    if (widget.availableTopics.isEmpty) {
      return showDialog<DiaryTopic>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('归属主题'),
          content: const Text('还没有主题。请先在侧栏「主题」里新建一个。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    }
    return showDialog<DiaryTopic>(
      context: context,
      builder: (dialogContext) {
        final queryController = TextEditingController();
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final query = queryController.text.trim().toLowerCase();
            final options = [
              for (final topic in widget.availableTopics)
                if (query.isEmpty || topic.name.toLowerCase().contains(query))
                  topic,
            ];
            return AlertDialog(
              title: const Text('归属主题'),
              content: SizedBox(
                width: 320,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: queryController,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: '搜索主题',
                        prefixIcon: Icon(Icons.search_rounded),
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 300),
                      child: options.isEmpty
                          ? const Text('没有匹配的主题')
                          : ListView.builder(
                              shrinkWrap: true,
                              itemCount: options.length,
                              itemBuilder: (context, index) => ListTile(
                                title: Text(options[index].name),
                                onTap: () =>
                                    Navigator.of(dialogContext)
                                        .pop(options[index]),
                              ),
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('取消'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _renameSegment() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _RenameSegmentDialog(initialTitle: _title),
    );
    if (name == null || !mounted) {
      return;
    }
    setState(() => _title = name);
  }

  Future<void> _deleteSegment() async {
    // 资料条目可能还有额外文档：这些文件跟着碎片目录一起删，确认框要说清楚。
    var extraDocs = 0;
    final repository =
        widget.repository ?? AppScope.maybeOf(context)?.diaryRepository;
    if (repository != null) {
      final dateKey = await repository.dateKeyForSegment(widget.segment.id);
      if (dateKey != null) {
        final docs = await repository.segmentDocs(dateKey, widget.segment.id);
        extraDocs = docs.where((doc) => !doc.isPrimary).length;
      }
    }
    if (!mounted) {
      return;
    }
    final docLine = extraDocs > 0 ? '额外 $extraDocs 份文档会一起移除，' : '';
    final confirmed = await showAppConfirm(
      context,
      title: '删除碎片？',
      message:
          '删除后无法恢复，$docLine正文、变量记录与这个碎片自带的附件都会移除。'
          '确定删除这个碎片吗？',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    _deleted = true;
    Navigator.of(context).pop(_buildResult());
  }

  /// 取消 Segment：不丢文字，但状态、标签、主题归属与变量增量这些属性会随块
  /// 一起消失，所以先确认一次，避免和「删除」混淆。
  Future<void> _cancelSegment() async {
    // 多文档的资料条目不能直接取消：主文档能还原进正文，额外文档会丢。
    final repository =
        widget.repository ?? AppScope.maybeOf(context)?.diaryRepository;
    if (repository != null) {
      final dateKey = await repository.dateKeyForSegment(widget.segment.id);
      if (!mounted) {
        return;
      }
      if (dateKey != null &&
          await repository.segmentHasExtraDocs(dateKey, widget.segment.id)) {
        if (mounted) {
          context.showAppError('这条资料还有额外文档：先在「资料文档」里删除或合并，再取消碎片。');
        }
        return;
      }
    }
    if (!mounted) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '取消碎片？',
      message:
          '标题与正文会还原到日记正文中；状态、标签、主题归属、变量记录等属性会被移除。'
          '碎片自带的附件会降级成当天的附件，不会被删除。'
          '确定取消这个碎片吗？',
      actionLabel: '还原为正文',
    );
    if (!confirmed || !mounted) {
      return;
    }
    _restoreToBody = true;
    Navigator.of(context).pop(_buildResult());
  }

  List<TopicVariable> get _currentVariables {
    final id = _topic.trim();
    if (id.isEmpty) {
      return const <TopicVariable>[];
    }
    return widget.variablesByTopic[id] ?? const <TopicVariable>[];
  }

  /// 按当前主题重建输入框。换了主题就清空旧数值，不把别的主题的增量带过去。
  void _loadDeltas(String topicId) {
    for (final controller in _deltaControllers.values) {
      controller.dispose();
    }
    _deltaControllers.clear();
    _undefinedDeltas.clear();

    final sameTopic = topicId.trim() == widget.segment.topic.trim();
    final raw = <String, String>{};
    if (sameTopic) {
      for (final part in widget.segment.deltas.split(',')) {
        final pieces = part.split(':');
        if (pieces.length != 2) {
          continue;
        }
        final name = pieces[0].trim();
        if (name.isNotEmpty) {
          raw[name] = pieces[1].trim();
        }
      }
    }
    for (final variable in _currentVariables) {
      final controller = TextEditingController(
        text: raw.remove(variable.name) ?? '',
      );
      // 数值一变就重建预览（当前累计 → 保存后）。
      controller.addListener(_handleDeltaChanged);
      _deltaControllers[variable.name] = controller;
    }
    for (final entry in raw.entries) {
      _undefinedDeltas.add('${entry.key}:${entry.value}');
    }
  }

  void _handleDeltaChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  /// 拉取主题累计值；换主题时用序号丢弃过期结果。
  Future<void> _loadTopicTotals(String topicId) async {
    final loader = widget.loadTopicTotals;
    final id = topicId.trim();
    final serial = ++_totalsSerial;
    if (loader == null || id.isEmpty) {
      if (mounted) {
        setState(() {
          _topicTotals = const {};
          _totalsLoaded = false;
          _totalsTopicId = '';
        });
      }
      return;
    }
    // 换主题时先丢掉上一个主题的累计，避免加载期间预览拿错数字。
    if (_totalsTopicId != id) {
      setState(() {
        _topicTotals = const {};
        _totalsLoaded = false;
      });
    }
    try {
      final totals = await loader(id);
      if (!mounted || serial != _totalsSerial) {
        return;
      }
      setState(() {
        _topicTotals = totals;
        _totalsLoaded = true;
        _totalsTopicId = id;
      });
    } catch (error, stackTrace) {
      if (!mounted || serial != _totalsSerial) {
        return;
      }
      AppLogger.instance.warn(
        'Diary',
        '读取主题变量累计失败：$id',
        error: error,
        stackTrace: stackTrace,
      );
      setState(() {
        _topicTotals = const {};
        _totalsLoaded = false;
        _totalsTopicId = '';
      });
    }
  }

  /// 按变量自己的整数单位步进：scale=0 走 1，scale=2 走 1.00。
  void _nudgeDelta(TopicVariable variable, int direction) {
    final controller = _deltaControllers[variable.name];
    if (controller == null) {
      return;
    }
    final current =
        TopicVariables.parseValue(controller.text, variable.scale) ?? 0;
    final text = TopicVariables.format(
      current + direction * _unitFor(variable.scale),
      variable.scale,
    );
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  static int _unitFor(int scale) {
    var unit = 1;
    for (var i = 0; i < scale; i++) {
      unit *= 10;
    }
    return unit;
  }

  /// 碎片原文里已记录的增量（micros），只在主题没被切换时用作回滚基数。
  Map<String, int> get _savedDeltaMicros {
    if (_topic.trim() != widget.segment.topic.trim()) {
      return const {};
    }
    final result = <String, int>{};
    for (final part in widget.segment.deltas.split(',')) {
      final pieces = part.split(':');
      if (pieces.length != 2) {
        continue;
      }
      final name = pieces[0].trim();
      final micros = TopicVariables.parseToMicros(pieces[1].trim());
      if (name.isNotEmpty && micros != null) {
        result[name] = micros;
      }
    }
    return result;
  }

  /// 变量行的预览：能拿到累计时给「当前累计 → 保存后」，否则只给本次增量。
  ({String text, bool failed})? _deltaPreview(TopicVariable variable) {
    final controller = _deltaControllers[variable.name];
    if (controller == null) {
      return null;
    }
    final text = controller.text.trim();
    if (text.isNotEmpty &&
        TopicVariables.parseValue(text, variable.scale) == null) {
      return (text: '只能填数字，最多 ${variable.scale} 位小数', failed: true);
    }
    final inputMicros = text.isEmpty
        ? 0
        : (TopicVariables.parseToMicros(text) ?? 0);
    if (!_totalsLoaded) {
      if (text.isEmpty) {
        return null;
      }
      return (
        text: '本次 ${_signedMicros(inputMicros, variable)}',
        failed: false,
      );
    }
    final currentMicros = _topicTotals[variable.name] ?? 0;
    final afterMicros =
        currentMicros - (_savedDeltaMicros[variable.name] ?? 0) + inputMicros;
    final currentText = TopicVariables.formatMicros(
      currentMicros,
      variable.scale,
      unit: variable.unit,
    );
    final afterText = TopicVariables.formatMicros(
      afterMicros,
      variable.scale,
      unit: variable.unit,
    );
    final diffMicros = afterMicros - currentMicros;
    if (diffMicros == 0) {
      return (text: '当前累计 $currentText → 保存后 $afterText', failed: false);
    }
    return (
      text:
          '当前累计 $currentText → 保存后 $afterText'
          '（${_signedMicros(diffMicros, variable)}）',
      failed: false,
    );
  }

  /// 带符号的显示串：正数补 `+`，负数沿用 `format` 自带的 `-`。
  static String _signedMicros(int micros, TopicVariable variable) {
    final text = TopicVariables.formatMicros(
      micros,
      variable.scale,
      unit: variable.unit,
    );
    return micros > 0 ? '+$text' : text;
  }

  /// 把各输入框拼回 `deltas` 原文；空输入视为不记该变量。
  String get _deltasText {
    final entries = <String>[];
    for (final variable in _currentVariables) {
      final text = _deltaControllers[variable.name]?.text.trim() ?? '';
      if (text.isNotEmpty) {
        entries.add('${variable.name}:$text');
      }
    }
    entries.addAll(_undefinedDeltas);
    return entries.join(',');
  }

  String? _validateDeltas() {
    for (final variable in _currentVariables) {
      final text = _deltaControllers[variable.name]?.text.trim() ?? '';
      if (text.isEmpty) {
        continue;
      }
      if (TopicVariables.parseValue(text, variable.scale) == null) {
        return '变量「${variable.name}」的数值不合法：最多 ${variable.scale} 位小数';
      }
    }
    return null;
  }

  void _save() {
    final error = _validateDeltas();
    if (error != null) {
      context.showAppError(error);
      return;
    }
    // 新增模式不许落一条空碎片：没有标题也没有正文就没什么可记的。
    if (widget.isNew &&
        _title.trim().isEmpty &&
        _bodyController.text.trim().isEmpty) {
      context.showAppError('先写点内容再保存');
      return;
    }
    Navigator.of(context).pop(_buildResult());
  }

  DiarySegmentEditResult _buildResult() {
    final body = _bodyController.text;
    final segment = DiarySegmentBlock(
      id: widget.segment.id,
      // 新增时没有选区可借，标题默认取正文首个非空行，避免每条都叫「未命名碎片」；
      // 保存之后仍可在碎片详情里重命名。
      title: _title.trim().isEmpty && widget.isNew
          ? DiarySegmentMarkdown.titleFromBody(body)
          : _title.trim(),
      status: _status,
      collapsed: widget.segment.collapsed,
      body: body,
      // 标签、创建时间、变量定义不属于这个弹窗的编辑范围，原样带回。
      // 归属主题与变量增量由弹窗编辑；旧 logs 原样带回（迁移后一般为空，
      // 但避免漏迁的历史文件在编辑时被抹掉内容）。
      topic: _topic.trim(),
      topicName: _topic.trim().isEmpty ? '' : _topicName.trim(),
      // 可见范围与主题变量定义已不属于碎片：`global` / `vars` 只保留解析兜底，
      // 保存时原样带回，避免旧文件在编辑一次后被静默改写。
      global: widget.segment.global,
      tags: [...widget.segment.tags],
      created: widget.segment.created,
      variables: widget.segment.variables,
      deltas: _deltasText,
      logs: widget.segment.logs,
    );
    return _restoreToBody
        ? DiarySegmentEditResult.restore(segment, tagNames: _tags)
        : _deleted
        ? DiarySegmentEditResult.delete(segment, tagNames: _tags)
        : DiarySegmentEditResult.save(segment, tagNames: _tags);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (widget.asPanel) {
      return _buildPanel(scheme);
    }
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      title: _buildHeader(scheme),
      content: SizedBox(
        width: 720,
        child: SingleChildScrollView(
          controller: _scrollController,
          child: _buildContentColumn(scheme),
        ),
      ),
      actions: _buildActions(scheme),
    );
  }

  /// 右侧半屏面板：顶部带关闭按钮的标题栏，中间可滚动内容，底部操作栏。
  Widget _buildPanel(ColorScheme scheme) {
    return Material(
      color: scheme.surface,
      elevation: 8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildPanelHeader(scheme),
          Expanded(
            child: SingleChildScrollView(
              controller: _scrollController,
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              child: _buildContentColumn(scheme),
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              border: Border(
                top: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: _buildActions(scheme),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPanelHeader(ColorScheme scheme) {
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: '关闭',
            icon: const Icon(Icons.close_rounded, size: 20),
            color: scheme.onSurfaceVariant,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            onPressed: () => Navigator.of(context).pop(),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(child: _buildHeader(scheme)),
        ],
      ),
    );
  }

  /// 两种呈现方式共用的内容区：正文 + 元数据卡片（标签/主题/增量/可见范围）。
  Widget _buildContentColumn(ColorScheme scheme) {
    final repository =
        widget.repository ?? AppScope.maybeOf(context)?.diaryRepository;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 正文是唯一的内容输入：Segment 不再内嵌多条进展。
        _buildEntryRow(
          scheme: scheme,
          time: widget.segment.createdAt,
          hintText: '记录内容…',
          controller: _bodyController,
          autofocus: true,
        ),
        // 碎片自带一套文件：附件住在碎片自己的目录里。
        // 还没落盘时附件区自己会提示「保存后即可添加」，这里不特殊处理。
        if (repository != null) ...[
          const SizedBox(height: AppSpacing.md),
          // 资料条目可以有多份 Markdown 文档：主文档 + 同目录的额外文档。
          DiarySegmentDocs(
            segmentId: widget.segment.id,
            repository: repository,
            onChanged: () => setState(() => _docsRevision++),
          ),
          const SizedBox(height: AppSpacing.md),
          DiarySegmentAttachments(
            key: ValueKey<String>('segment-attachments-$_docsRevision'),
            segmentId: widget.segment.id,
            repository: repository,
            onAddReference: _appendReferenceLine,
            onRemoveLibraryReference: _removeLibraryAttachmentReference,
          ),
        ],
        // 低频元数据放到文本区下方，不抢主要输入焦点。
        const SizedBox(height: AppSpacing.md),
        _buildMetadataCard(scheme),
      ],
    );
  }

  /// 把新的资料库引用行追加到碎片正文末尾。
  Future<void> _appendReferenceLine(String referenceLine) async {
    final current = _bodyController.text.trimRight();
    final next = current.isEmpty ? referenceLine : '$current\n\n$referenceLine';
    _bodyController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  void _removeLibraryAttachmentReference(String target) {
    final body = DiaryAttachmentMarkdown.removeTargetReferences(
      _bodyController.text,
      target,
    );
    _bodyController.value = TextEditingValue(
      text: body,
      selection: TextSelection.collapsed(offset: body.length),
    );
  }

  List<Widget> _buildActions(ColorScheme scheme) {
    return [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      const SizedBox(width: AppSpacing.sm),
      FilledButton(onPressed: _save, child: const Text('保存')),
    ];
  }

  /// 标签、主题归属、变量增量、可见范围的低频元数据卡片，放在文本区下方。
  Widget _buildMetadataCard(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DiaryTagEditor(
            tags: _tags,
            availableTags: widget.availableTags,
            onChanged: (tags) => setState(() {
              _tags
                ..clear()
                ..addAll(tags);
            }),
          ),
          // 碎片只负责归属主题并记增量；主题本身的名称/变量在主题编辑里维护。
          const SizedBox(height: AppSpacing.md),
          _buildTopicRow(scheme),
          const SizedBox(height: AppSpacing.md),
          _buildDeltasRow(scheme),
        ],
      ),
    );
  }

  /// 归属主题的显示名：优先用列表里的当前名称，其次用文件快照，最后退回原值。
  String get _topicLabel {
    final raw = _topic.trim();
    if (raw.isEmpty) {
      return '';
    }
    for (final topic in widget.availableTopics) {
      if (topic.id == raw) {
        return topic.name;
      }
    }
    final snapshot = _topicName.trim();
    return snapshot.isEmpty ? raw : snapshot;
  }

  /// 归属主题：chip + 选择/清空入口。
  Widget _buildTopicRow(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '归属主题',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            fontWeight: FontWeight.w600,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            if (_topic.trim().isNotEmpty)
              InputChip(
                avatar: const Icon(Icons.bookmark_rounded, size: 15),
                label: Text(_topicLabel),
                visualDensity: VisualDensity.compact,
                onDeleted: () => setState(() {
                  _topic = '';
                  _topicName = '';
                  _loadDeltas('');
                }),
              )
            else
              Text(
                '未归属',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: () async {
                final picked = await _pickTopic();
                if (picked != null && mounted) {
                  setState(() {
                    _topic = picked.id;
                    _topicName = picked.name;
                    _loadDeltas(picked.id);
                  });
                }
              },
              icon: const Icon(Icons.bookmark_add_rounded, size: 15),
              label: Text(_topic.isEmpty ? '选择主题' : '更换'),
            ),
          ],
        ),
      ],
    );
  }

  /// 变量记录：只按当前主题已声明的变量逐项输入；主题没有变量时不显示。
  ///
  /// 每行是「− [数值] ＋」步进器加累计预览：数值仍可直接键入（正负、小数均可），
  /// 留空表示本次不记这个变量。原文里引用未声明变量的条目只读保留，避免升级或
  /// 手改文件后静默丢数据。
  Widget _buildDeltasRow(ColorScheme scheme) {
    final variables = _currentVariables;
    if (variables.isEmpty && _undefinedDeltas.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '变量记录',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            fontWeight: FontWeight.w600,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '记的是本次增量，可正可负；留空表示这次不记。',
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
          ),
        ),
        const SizedBox(height: 6),
        for (final variable in variables) _buildDeltaRow(variable, scheme),
        if (_undefinedDeltas.isNotEmpty)
          Text(
            '未声明的变量（原文保留，不参与汇总）：${_undefinedDeltas.join('，')}',
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  /// 一行变量：名称（单位）+ 步进按钮 + 数值框，下面跟累计预览。
  Widget _buildDeltaRow(TopicVariable variable, ColorScheme scheme) {
    final controller = _deltaControllers[variable.name];
    final label = variable.unit.isEmpty
        ? variable.name
        : '${variable.name}（${variable.unit}）';
    final preview = _deltaPreview(variable);
    final stepLabel = variable.unit.isEmpty ? '1' : '1 ${variable.unit}';
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                tooltip: '减 $stepLabel',
                onPressed: controller == null
                    ? null
                    : () => _nudgeDelta(variable, -1),
                icon: const Icon(Icons.remove_rounded, size: 17),
                visualDensity: VisualDensity.compact,
              ),
              SizedBox(
                width: 96,
                child: TextField(
                  key: ValueKey('delta_${variable.id}_${variable.name}'),
                  controller: controller,
                  textAlign: TextAlign.center,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: InputDecoration(
                    hintText: '不记',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: '加 $stepLabel',
                onPressed: controller == null
                    ? null
                    : () => _nudgeDelta(variable, 1),
                icon: const Icon(Icons.add_rounded, size: 17),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          if (preview != null)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 2),
              child: Text(
                preview.text,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: preview.failed
                      ? scheme.error
                      : scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 标题栏：左侧状态、中间居中标题、右侧操作菜单。
  ///
  /// 左右各占固定宽度，标题始终居中且不再被两侧控件挤压。
  Widget _buildHeader(ColorScheme scheme) {
    final title = _title.trim();
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          SizedBox(
            width: 120,
            child: _status.isEmpty
                ? TextButton.icon(
                    onPressed: () =>
                        setState(() => _status = DiarySegmentStatus.todo),
                    icon: const Icon(
                      Icons.radio_button_unchecked_rounded,
                      size: 16,
                    ),
                    label: const Text('设为未完成'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                    ),
                  )
                : DiarySegmentStatusButton(
                    status: _status,
                    onChanged: (value) => setState(() => _status = value),
                  ),
          ),
          Expanded(
            child: Text(
              title.isEmpty ? '未命名碎片' : title,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.titleLarge,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
          SizedBox(
            width: 120,
            child: Align(
              alignment: Alignment.centerRight,
              child: _buildMoreMenu(scheme),
            ),
          ),
        ],
      ),
    );
  }

  /// 低频操作收进这里，避免底部操作栏与内容列表争夺空间。
  Widget _buildMoreMenu(ColorScheme scheme) {
    if (widget.isNew) {
      // 新增模式还没有能重命名/还原/删除的碎片，菜单整块留白。
      return const SizedBox.shrink();
    }
    return PopupMenuButton<String>(
      tooltip: '更多操作',
      icon: const Icon(Icons.more_horiz_rounded),
      iconSize: 20,
      padding: EdgeInsets.zero,
      onSelected: (value) {
        if (value == 'rename') {
          unawaited(_renameSegment());
        } else if (value == 'cancel') {
          unawaited(_cancelSegment());
        } else if (value == 'delete') {
          unawaited(_deleteSegment());
        }
      },
      itemBuilder: (context) => [
        const PopupMenuItem<String>(
          value: 'rename',
          height: 36,
          child: Row(
            children: [
              Icon(Icons.drive_file_rename_outline_rounded, size: 17),
              SizedBox(width: AppSpacing.sm),
              Text('重命名碎片'),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'cancel',
          height: 36,
          child: Row(
            children: [
              Icon(Icons.undo_rounded, size: 17, color: scheme.primary),
              const SizedBox(width: AppSpacing.sm),
              Text('取消碎片', style: TextStyle(color: scheme.primary)),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          height: 36,
          child: Row(
            children: [
              Icon(Icons.delete_outline_rounded, size: 17, color: scheme.error),
              SizedBox(width: AppSpacing.sm),
              Text('删除碎片', style: TextStyle(color: scheme.error)),
            ],
          ),
        ),
      ],
    );
  }

  /// 正文输入：带创建时间标签的多行文本框。
  Widget _buildEntryRow({
    required ColorScheme scheme,
    required DateTime? time,
    required String hintText,
    required TextEditingController controller,
    bool autofocus = false,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outline.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.schedule_rounded,
                size: 12,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  time == null ? '未记录时间' : formatDateTime(time),
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                  ),
                ),
              ),
            ],
          ),
          TextField(
            controller: controller,
            autofocus: autofocus,
            scrollPhysics: const NeverScrollableScrollPhysics(),
            expands: false,
            maxLines: null,
            minLines: 5,
            textAlignVertical: TextAlignVertical.top,
            keyboardType: TextInputType.multiline,
            style: TextStyle(fontSize: AppTextSizes.bodyLarge, height: 1.6),
            decoration: InputDecoration(
              hintText: hintText,
              filled: false,
              contentPadding: EdgeInsets.zero,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              isDense: true,
            ),
          ),
        ],
      ),
    );
  }
}

class _RenameSegmentDialog extends StatefulWidget {
  const _RenameSegmentDialog({required this.initialTitle});

  final String initialTitle;

  @override
  State<_RenameSegmentDialog> createState() => _RenameSegmentDialogState();
}

class _RenameSegmentDialogState extends State<_RenameSegmentDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('重命名碎片'),
      content: SizedBox(
        width: 360,
        child: TextField(
          controller: _controller,
          autofocus: true,
          maxLength: 200,
          decoration: const InputDecoration(
            labelText: '标题',
            border: OutlineInputBorder(),
            isDense: true,
          ),
          onSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('确定')),
      ],
    );
  }
}
