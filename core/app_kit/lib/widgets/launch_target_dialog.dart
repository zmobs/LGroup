import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../services/chat/launch_targets.dart';

/// 打开「可启动程序」管理：远程助手只能启动这里列出的程序。
///
/// 路径与启动参数由本机 owner 决定，模型只能按 id / 名称选择，不能传路径或
/// 命令行；这份清单同时是 `app.launch` 的白名单。
Future<void> showLaunchTargetDialog(
  BuildContext context, {
  LaunchTargetStore? store,
}) {
  final targets = store ?? LaunchTargetStore.instance;
  return showDialog<void>(
    context: context,
    builder: (_) => _LaunchTargetDialog(store: targets),
  );
}

class _LaunchTargetDialog extends StatefulWidget {
  const _LaunchTargetDialog({required this.store});

  final LaunchTargetStore store;

  @override
  State<_LaunchTargetDialog> createState() => _LaunchTargetDialogState();
}

class _LaunchTargetDialogState extends State<_LaunchTargetDialog> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('可启动程序'),
      content: SizedBox(
        width: 580,
        child: ListenableBuilder(
          listenable: widget.store,
          builder: (context, _) {
            final targets = widget.store.forPlatform();
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '被 @ 时，助手只能启动下面列出的程序；路径和启动参数由你在这里决定，'
                  '模型不能传路径或命令行。每次启动前仍会在聊天室弹确认卡片。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    height: 1.6,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                if (targets.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.md,
                    ),
                    child: Text(
                      '还没有添加任何程序。点「添加程序」选择一个可执行文件'
                      '（macOS 也可以选 .app）。',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        height: 1.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: ListView(
                      shrinkWrap: true,
                      children: <Widget>[
                        for (final target in targets)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(target.name),
                            subtitle: Text(
                              target.path,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: AppTextSizes.caption,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            trailing: IconButton(
                              tooltip: '移除',
                              icon: const Icon(Icons.delete_outline, size: 18),
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(
                                      widget.store.remove(target.id),
                                    ),
                            ),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : () => unawaited(_add()),
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('添加程序'),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    if (_busy)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
                if (widget.store.forPlatform().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: Text(
                      '模型可用的 id：'
                      '${widget.store.forPlatform().map((target) => target.id).join('、')}',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Future<void> _add() async {
    if (!widget.store.isReady) {
      _notify('数据目录还没就绪，请稍后再试');
      return;
    }
    String? picked;
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: '选择要允许启动的程序',
        allowMultiple: false,
        type: FileType.any,
      );
      picked = result?.files.single.path;
    } catch (error) {
      _notify('打开文件选择器失败：$error');
      return;
    }
    if (picked == null || picked.trim().isEmpty || !mounted) {
      return;
    }
    final defaultName = p.basenameWithoutExtension(picked);
    final name = await _askName(defaultName);
    if (name == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.store.add(name: name, path: picked);
    } on ArgumentError catch (error) {
      _notify('${error.message}');
    } catch (error) {
      _notify('添加失败：$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<String?> _askName(String initial) async {
    final controller = TextEditingController(text: initial);
    try {
      return await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('程序名称'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: LaunchTargetStore.maxNameLength,
            decoration: const InputDecoration(
              labelText: '名称',
              helperText: '助手会按这个名称或生成的 id 找到程序',
            ),
            onSubmitted: (value) =>
                Navigator.of(dialogContext).pop(value.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(controller.text.trim()),
              child: const Text('添加'),
            ),
          ],
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  void _notify(String message) {
    if (!mounted) {
      return;
    }
    context.showAppMessage(message);
  }
}
