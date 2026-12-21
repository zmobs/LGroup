import 'dart:async';
import 'dart:io';

import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_feedback.dart';
import '../core/atomic_file.dart';
import '../core/design_tokens.dart';
import '../services/agent/capability_doc_export.dart';

/// 能力文档导出弹窗：格式与 `cap docs --format` 一致（Markdown / LLM / MCP / JSON）。
///
/// [catalog] 是控制面 `capabilities.catalog` 的原始 JSON（`spec` + `availability`），
/// 渲染交给 `capability_core`，这里只负责选择、复制与保存。
Future<void> showCapabilityDocDialog(
  BuildContext context, {
  required List<Map<String, dynamic>> catalog,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _CapabilityDocDialog(catalog: catalog),
  );
}

class _CapabilityDocDialog extends StatefulWidget {
  const _CapabilityDocDialog({required this.catalog});

  final List<Map<String, dynamic>> catalog;

  @override
  State<_CapabilityDocDialog> createState() => _CapabilityDocDialogState();
}

class _CapabilityDocDialogState extends State<_CapabilityDocDialog> {
  static const List<CapabilityDocFormat> _formats = <CapabilityDocFormat>[
    CapabilityDocFormat.markdown,
    CapabilityDocFormat.llm,
    CapabilityDocFormat.mcp,
    CapabilityDocFormat.json,
    CapabilityDocFormat.prompt,
    CapabilityDocFormat.html,
  ];

  /// 弹窗打开时固定时间戳，切换格式不会反复变更。
  final DateTime _generatedAt = DateTime.now();

  final Map<CapabilityDocFormat, String> _rendered =
      <CapabilityDocFormat, String>{};
  CapabilityDocFormat _format = CapabilityDocFormat.markdown;
  bool _saving = false;

  String get _current => _rendered.putIfAbsent(
    _format,
    () => renderCapabilityDocs(
      catalog: widget.catalog,
      format: _format,
      generatedAt: _generatedAt,
    ),
  );

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _current));
    if (!mounted) {
      return;
    }
    context.showAppMessage('已复制 ${capabilityDocFormatLabel(_format)} 文档');
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    final path = await FilePicker.platform.saveFile(
      dialogTitle: '保存能力文档',
      fileName: capabilityDocFileName(_format),
      type: FileType.custom,
      allowedExtensions: <String>[capabilityDocExtension(_format)],
    );
    if (path == null || path.isEmpty) {
      return;
    }
    setState(() => _saving = true);
    try {
      await writeStringAtomically(File(path), _current);
      if (!mounted) {
        return;
      }
      context.showAppMessage('能力文档已保存到 $path');
    } catch (error) {
      if (!mounted) {
        return;
      }
      context.showAppError('保存失败：$error');
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('能力文档'),
      content: SizedBox(
        width: 760,
        height: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '由能力描述符生成，与 dobuilder-agent cap docs 同格式；'
              '只包含这台终端上报的能力与可用性。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: <Widget>[
                for (final format in _formats)
                  ChoiceChip(
                    label: Text(capabilityDocFormatLabel(format)),
                    selected: format == _format,
                    onSelected: (_) => setState(() => _format = format),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
                  border: Border.all(color: scheme.outlineVariant),
                  borderRadius: BorderRadius.circular(6),
                ),
                padding: const EdgeInsets.all(AppSpacing.md),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _current,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: AppTextSizes.small,
                      height: 1.45,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton.icon(
          onPressed: () => unawaited(_copy()),
          icon: const Icon(Icons.copy_rounded, size: 16),
          label: const Text('复制'),
        ),
        TextButton.icon(
          onPressed: _saving ? null : () => unawaited(_save()),
          icon: const Icon(Icons.save_alt_rounded, size: 16),
          label: const Text('保存'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
