import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../models/project_record.dart';

/// 选择一个目标分组；返回分组名（空串表示未分组），取消返回 null。
Future<String?> showMoveToGroupDialog(
  BuildContext context, {
  required String projectName,
  required List<String> groups,
  required String currentGroup,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _MoveToGroupDialog(
      projectName: projectName,
      groups: groups,
      currentGroup: currentGroup.trim(),
    ),
  );
}

/// 输入分组名；用于新建或重命名。取消或空白输入返回 null。
Future<String?> showGroupNameDialog(
  BuildContext context, {
  required String title,
  String initial = '',
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _GroupNameDialog(title: title, initial: initial),
  );
}

/// 删除分组确认。
Future<bool> showDeleteGroupConfirm(
  BuildContext context, {
  required String group,
  required int count,
}) {
  return showAppConfirm(
    context,
    title: '删除分组？',
    message: count == 0
        ? '「$group」会从分组列表移除。'
        : '「$group」会从分组列表移除，其中 $count 个工程会回到「未分组」，工程本身不会被删除。',
    actionLabel: '删除',
    destructive: true,
  );
}

class _MoveToGroupDialog extends StatefulWidget {
  const _MoveToGroupDialog({
    required this.projectName,
    required this.groups,
    required this.currentGroup,
  });

  final String projectName;
  final List<String> groups;
  final String currentGroup;

  @override
  State<_MoveToGroupDialog> createState() => _MoveToGroupDialogState();
}

class _MoveToGroupDialogState extends State<_MoveToGroupDialog> {
  late String _choice = widget.currentGroup;
  bool _creating = false;
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _confirm() {
    if (_creating) {
      final name = _controller.text.trim();
      if (name.isEmpty) {
        return;
      }
      Navigator.of(context).pop(name);
      return;
    }
    Navigator.of(context).pop(_choice);
  }

  @override
  Widget build(BuildContext context) {
    final canCreate = _controller.text.trim().isNotEmpty;
    return AlertDialog(
      title: Text('移动「${widget.projectName}」到分组'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final group in widget.groups)
              _GroupOptionTile(
                label: group,
                selected: !_creating && _choice == group,
                onTap: () => setState(() {
                  _creating = false;
                  _choice = group;
                }),
              ),
            _GroupOptionTile(
              label: '未分组',
              selected: !_creating && _choice.isEmpty,
              onTap: () => setState(() {
                _creating = false;
                _choice = kUngroupedProjects;
              }),
            ),
            _GroupOptionTile(
              label: '新建分组…',
              selected: _creating,
              onTap: () => setState(() => _creating = true),
            ),
            if (_creating) ...[
              const SizedBox(height: 8),
              TextField(
                controller: _controller,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '分组名',
                  hintText: '例如：DoStory',
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _confirm(),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _creating && !canCreate ? null : _confirm,
          child: const Text('确定'),
        ),
      ],
    );
  }
}

/// 分组单选项；用 ListTile + 圆形图标自绘，避开 RadioListTile 的弃用 API。
class _GroupOptionTile extends StatelessWidget {
  const _GroupOptionTile({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
        size: 20,
        color: selected ? scheme.primary : scheme.onSurfaceVariant,
      ),
      title: Text(label),
      onTap: onTap,
    );
  }
}

class _GroupNameDialog extends StatefulWidget {
  const _GroupNameDialog({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<_GroupNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _confirm() {
    final name = _controller.text.trim();
    if (name.isEmpty) {
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(labelText: '分组名'),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _confirm(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _controller.text.trim().isEmpty ? null : _confirm,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
