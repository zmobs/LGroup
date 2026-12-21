import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../models/startup_item.dart';
import '../core/design_tokens.dart';

Future<StartupItemDraft?> showStartupItemDialog(BuildContext context) {
  return showDialog<StartupItemDraft>(
    context: context,
    builder: (_) => const StartupItemDialog(),
  );
}

class StartupItemDialog extends StatefulWidget {
  const StartupItemDialog({super.key});

  @override
  State<StartupItemDialog> createState() => _StartupItemDialogState();
}

class _StartupItemDialogState extends State<StartupItemDialog> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _commandController = TextEditingController();
  StartupItemScope _scope = StartupItemScope.currentUser;
  String? _error;
  bool _picking = false;

  @override
  void dispose() {
    _nameController.dispose();
    _commandController.dispose();
    super.dispose();
  }

  Future<void> _pickCommand() async {
    if (_picking) {
      return;
    }
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: '选择要开机启动的程序',
        allowMultiple: false,
        type: FileType.any,
      );
      final path = result?.files.single.path;
      if (path == null || path.isEmpty || !mounted) {
        return;
      }
      _commandController.text = '"$path"';
      if (_nameController.text.trim().isEmpty) {
        _nameController.text = p.basenameWithoutExtension(path);
      }
    } finally {
      if (mounted) {
        setState(() => _picking = false);
      }
    }
  }

  void _submit() {
    final name = _nameController.text.trim();
    final command = _commandController.text.trim();

    if (name.isEmpty) {
      setState(() => _error = '请填写启动项名称');
      return;
    }
    if (name.startsWith('PS') ||
        name.contains(r'\') ||
        name.contains('\n') ||
        name.contains('\r')) {
      setState(() => _error = '名称不能以 PS 开头，也不能包含反斜杠或换行');
      return;
    }
    if (command.isEmpty) {
      setState(() => _error = '请填写要启动的程序或命令');
      return;
    }

    Navigator.of(context)
        .pop(StartupItemDraft(name: name, command: command, scope: _scope));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.72);

    return AlertDialog(
      title: const Text('新增启动项'),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _nameController,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '名称',
                  hintText: '例如：MyTool',
                ),
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _commandController,
                      decoration: const InputDecoration(
                        labelText: '启动命令',
                        hintText: r'C:\Program Files\App\app.exe',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    onPressed: _picking
                        ? null
                        : () => unawaited(_pickCommand()),
                    icon: _picking
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.folder_open_rounded, size: 20),
                    tooltip: '选择程序文件',
                    style: IconButton.styleFrom(
                      backgroundColor: scheme.surfaceContainerHigh,
                      foregroundColor: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Text(
                '作用范围',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              SegmentedButton<StartupItemScope>(
                segments: const [
                  ButtonSegment<StartupItemScope>(
                    value: StartupItemScope.currentUser,
                    icon: Icon(Icons.person_outline_rounded, size: 16),
                    label: Text('当前用户'),
                  ),
                  ButtonSegment<StartupItemScope>(
                    value: StartupItemScope.allUsers,
                    icon: Icon(Icons.groups_outlined, size: 16),
                    label: Text('所有用户'),
                  ),
                ],
                selected: {_scope},
                showSelectedIcon: false,
                onSelectionChanged: (selection) {
                  setState(() => _scope = selection.first);
                },
              ),
              const SizedBox(height: 12),
              Text(
                _scope == StartupItemScope.currentUser
                    ? '新启动项会写入当前用户的注册表 Run，登录后随用户启动。'
                    : '新启动项会写入所有用户的注册表 Run，保存时会弹出管理员授权窗口。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.6,
                  color: muted,
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      color: scheme.onErrorContainer,
                    ),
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
        FilledButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('添加'),
        ),
      ],
    );
  }
}
