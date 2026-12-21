import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/design_tokens.dart';
import '../core/quick_tool_logs.dart';
import '../services/shell_service.dart';

/// 打开一次快捷入口运行的日志窗口。
Future<void> showQuickToolLogDialog(
  BuildContext context, {
  required String path,
  String title = '运行日志',
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => QuickToolLogDialog(path: path, title: title),
  );
}

class QuickToolLogDialog extends StatefulWidget {
  const QuickToolLogDialog({
    super.key,
    required this.path,
    this.title = '运行日志',
  });

  final String path;
  final String title;

  @override
  State<QuickToolLogDialog> createState() => _QuickToolLogDialogState();
}

class _QuickToolLogDialogState extends State<QuickToolLogDialog> {
  late final Future<String> _content = QuickToolLogs.read(widget.path);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.receipt_long_rounded, size: 22),
          const SizedBox(width: 8),
          Expanded(child: Text(widget.title)),
          IconButton(
            tooltip: '在资源管理器中显示',
            onPressed: () => unawaited(_reveal()),
            icon: const Icon(Icons.folder_open_rounded, size: 18),
          ),
        ],
      ),
      content: SizedBox(
        width: 900,
        height: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: FutureBuilder<String>(
                  future: _content,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      );
                    }
                    final text = snapshot.data ?? '';
                    return SingleChildScrollView(
                      child: SelectableText(
                        text.trim().isEmpty ? '（本次运行没有输出）' : text,
                        style: const TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: AppTextSizes.body,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => unawaited(_copy(context)),
          child: const Text('复制全部'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Future<void> _copy(BuildContext context) async {
    final text = await _content;
    if (!context.mounted) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
  }

  Future<void> _reveal() async {
    try {
      await const ShellService().openDirectory(File(widget.path).parent.path);
    } on ShellException {
      // 日志目录不存在时静默失败，窗口里的文本仍然可读。
    }
  }
}
