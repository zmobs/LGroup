import 'package:flutter/material.dart';

import 'app_loading.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../data/library_type_rules.dart';
import '../models/library_bucket.dart';
import '../services/library_service.dart';

/// 「文件类型」规则对话框：一张全局后缀 → 分类表。
///
/// 一个后缀只能属于一个分类；图片、视频行锁定。改一条规则会把该后缀的
/// 现有文件整体搬到新分类（只改元数据），所以先显示受影响数量。
Future<void> showLibraryTypeRulesDialog(
  BuildContext context, {
  required LibraryService service,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _TypeRulesDialog(service: service),
  );
}

class _TypeRulesDialog extends StatefulWidget {
  const _TypeRulesDialog({required this.service});

  final LibraryService service;

  @override
  State<_TypeRulesDialog> createState() => _TypeRulesDialogState();
}

class _TypeRulesDialogState extends State<_TypeRulesDialog> {
  final TextEditingController _extensionController = TextEditingController();
  LibraryTypeRules? _rules;
  LibraryBucket _newBucket = LibraryBucket.attachment;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _addError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _extensionController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final rules = await widget.service.typeRules();
      if (!mounted) {
        return;
      }
      setState(() {
        _rules = rules;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _change(LibraryTypeRule rule, LibraryBucket bucket) async {
    if (bucket == rule.bucket || _busy) {
      return;
    }
    final count = await widget.service.countItemsForExtension(rule.extension);
    if (!mounted) {
      return;
    }
    if (count > 0) {
      final confirmed = await showAppConfirm(
        context,
        title: '把 .${rule.extension} 改到${bucket.label}？',
        message: '现有 $count 个 .${rule.extension} 文件会一起移过去。只改分类，不会移动或删除文件。',
        actionLabel: '移动',
      );
      if (!confirmed || !mounted) {
        return;
      }
    }
    setState(() => _busy = true);
    try {
      final moved = await widget.service.setTypeRule(rule.extension, bucket);
      if (!mounted) {
        return;
      }
      await _load();
      if (!mounted) {
        return;
      }
      context.showAppMessage(
        moved > 0
            ? '已把 .${rule.extension} 改到${bucket.label}，移动 $moved 个文件'
            : '已把 .${rule.extension} 改到${bucket.label}',
      );
    } on LibraryException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _reset(LibraryTypeRule rule) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final moved = await widget.service.resetTypeRule(rule.extension);
      if (!mounted) {
        return;
      }
      await _load();
      if (!mounted) {
        return;
      }
      context.showAppMessage(moved > 0 ? '已恢复默认归类，移动 $moved 个文件' : '已恢复默认归类');
    } on LibraryException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete(LibraryTypeRule rule) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除 .${rule.extension} 的规则？',
      message: '删除后，这个后缀的文件会归入「其他附件」。文件本身不受影响。',
      actionLabel: '删除规则',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final moved = await widget.service.deleteTypeRule(rule.extension);
      if (!mounted) {
        return;
      }
      await _load();
      if (!mounted) {
        return;
      }
      context.showAppMessage(moved > 0 ? '已删除规则，$moved 个文件移到其他附件' : '已删除规则');
    } on LibraryException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _add() async {
    final normalized = LibraryTypeRules.normalizeExtension(
      _extensionController.text,
    );
    if (!LibraryTypeRules.isValidExtensionFormat(normalized)) {
      setState(() => _addError = '后缀只能包含 1–10 位字母或数字');
      return;
    }
    if (LibraryTypeRules.isBuiltinExtension(normalized) ||
        _rules?.ruleFor(normalized) != null) {
      setState(() => _addError = '.$normalized 已经有规则了，直接在列表里修改');
      return;
    }
    setState(() {
      _addError = null;
      _busy = true;
    });
    try {
      final count = await widget.service.countItemsForExtension(normalized);
      if (!mounted) {
        return;
      }
      if (count > 0) {
        final confirmed = await showAppConfirm(
          context,
          title: '把 .$normalized 归到${_newBucket.label}？',
          message: '现有 $count 个 .$normalized 文件会一起归过去。只改分类，不会移动或删除文件。',
          actionLabel: '归入',
        );
        if (!confirmed || !mounted) {
          return;
        }
      }
      await widget.service.setTypeRule(normalized, _newBucket);
      if (!mounted) {
        return;
      }
      _extensionController.clear();
      await _load();
      if (!mounted) {
        return;
      }
      context.showAppMessage('已新增规则：.$normalized → ${_newBucket.label}');
    } on LibraryException catch (error) {
      if (mounted) {
        setState(() => _addError = error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('文件类型'),
      content: SizedBox(
        width: 620,
        height: 560,
        child: _loading
            ? const Center(child: AppLoadingIndicator(size: AppLoadingSize.md))
            : _error != null
            ? Center(child: Text('读取规则失败：$_error'))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '一个后缀只属于一个分类，所有同后缀文件一起归类。图片和视频固定不可改。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Expanded(
                    child: ListView.separated(
                      itemCount: _rules?.all.length ?? 0,
                      separatorBuilder: (context, index) => Divider(
                        height: 1,
                        color: scheme.outlineVariant.withValues(alpha: 0.35),
                      ),
                      itemBuilder: (context, index) =>
                          _buildRuleRow(_rules!.all[index], scheme),
                    ),
                  ),
                  const Divider(height: 1),
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: [
                      const Text('.'),
                      SizedBox(
                        width: 110,
                        child: TextField(
                          controller: _extensionController,
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: 'epub',
                            border: OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => _add(),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      DropdownButton<LibraryBucket>(
                        value: _newBucket,
                        items: [
                          for (final bucket in LibraryBucket.values)
                            DropdownMenuItem(
                              value: bucket,
                              child: Text(bucket.label),
                            ),
                        ],
                        onChanged: (value) {
                          if (value != null) {
                            setState(() => _newBucket = value);
                          }
                        },
                      ),
                      const Spacer(),
                      FilledButton(
                        onPressed: _busy ? null : _add,
                        child: const Text('新增后缀'),
                      ),
                    ],
                  ),
                  if (_addError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.xs),
                      child: Text(
                        _addError!,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.error,
                        ),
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

  Widget _buildRuleRow(LibraryTypeRule rule, ColorScheme scheme) {
    final builtin = LibraryTypeRules.isBuiltinExtension(rule.extension);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 110,
            child: Text(
              '.${rule.extension}',
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
          ),
          SizedBox(
            width: 120,
            child: DropdownButton<LibraryBucket>(
              value: rule.bucket,
              isDense: true,
              underline: const SizedBox.shrink(),
              items: [
                for (final bucket in LibraryBucket.values)
                  DropdownMenuItem(value: bucket, child: Text(bucket.label)),
              ],
              onChanged: rule.locked || _busy
                  ? null
                  : (value) {
                      if (value != null) {
                        _change(rule, value);
                      }
                    },
            ),
          ),
          if (rule.locked)
            Tooltip(
              message: '图片/视频的归类固定',
              child: Icon(
                Icons.lock_outline_rounded,
                size: 15,
                color: scheme.onSurfaceVariant,
              ),
            )
          else
            IconButton(
              tooltip: '恢复默认',
              onPressed: _busy ? null : () => _reset(rule),
              icon: const Icon(Icons.restart_alt_rounded, size: 16),
              visualDensity: VisualDensity.compact,
            ),
          const Spacer(),
          if (builtin)
            Text(
              '内置',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            )
          else
            IconButton(
              tooltip: '删除规则',
              onPressed: _busy ? null : () => _delete(rule),
              icon: const Icon(Icons.delete_outline, size: 16),
              visualDensity: VisualDensity.compact,
            ),
        ],
      ),
    );
  }
}
