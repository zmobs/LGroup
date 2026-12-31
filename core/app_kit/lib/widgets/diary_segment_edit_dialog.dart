import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../composition/app_scope.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../data/diary_attachment_markdown.dart';
import '../data/diary_repository.dart';
import '../data/diary_segment_markdown.dart';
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
    this.asPanel = false,
    this.repository,
    this.isNew = false,
  });

  final DiarySegmentBlock segment;
  final List<String> initialTags;
  final List<DiaryTagCatalogItem> availableTags;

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

  final ScrollController _scrollController = ScrollController();
  late String _title;
  late String _status;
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
    _tags = [...widget.initialTags];
  }

  @override
  void dispose() {
    _bodyController.dispose();
    _scrollController.dispose();
    super.dispose();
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

  void _save() {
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
      // 标签、创建时间、旧主题字段不属于这个弹窗的编辑范围，原样带回，
      // 避免旧文件在编辑一次后被静默改写。
      topic: widget.segment.topic,
      topicName: widget.segment.topicName,
      global: widget.segment.global,
      tags: [...widget.segment.tags],
      created: widget.segment.created,
      variables: widget.segment.variables,
      deltas: widget.segment.deltas,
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
        ],
      ),
    );
  }

  /// 归属主题的显示名：优先用列表里的当前名称，其次用文件快照，最后退回原值。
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
