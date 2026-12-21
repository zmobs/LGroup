import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../services/hot_reload_tool.dart';

/// 打开「热重载打包产物」窗口。
///
/// 首次打开会起会话（包里的 exe + 常驻 flutter attach，约 10-20s），之后
/// 每次「热重载」约 3s；窗口关掉不会停会话，需要时用「结束会话」释放 exe。
Future<void> showHotReloadDialog(
  BuildContext context, {
  required String artifactPath,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => HotReloadDialog(artifactPath: artifactPath),
  );
}

class HotReloadDialog extends StatefulWidget {
  const HotReloadDialog({super.key, required this.artifactPath});

  final String artifactPath;

  @override
  State<HotReloadDialog> createState() => _HotReloadDialogState();
}

class _HotReloadDialogState extends State<HotReloadDialog> {
  static const HotReloadTool _tool = HotReloadTool();

  final List<String> _lines = <String>[];
  bool _busy = false;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      _run('启动会话', () => _tool.start(widget.artifactPath), ready: true),
    );
  }

  Future<void> _run(
    String action,
    Future<ProcessResult> Function() action_, {
    bool ready = false,
  }) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _lines.add('> $action …');
    });
    String text;
    try {
      final result = await action_();
      text = HotReloadTool.describe(result, action: action);
      if (ready && result.exitCode == 0) {
        _ready = true;
      }
    } on HotReloadException catch (error, stackTrace) {
      AppLogger.instance.error(
        'HotReload',
        '$action 失败',
        error: error,
        stackTrace: stackTrace,
      );
      text = '$action 失败：${error.message}';
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'HotReload',
        '$action 失败',
        error: error,
        stackTrace: stackTrace,
      );
      text = '$action 失败：$error';
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _lines.add(text);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.bolt_rounded, size: 22),
          const SizedBox(width: 8),
          Expanded(child: Text(_ready ? '热重载（已连接）' : '热重载（连接中）')),
          if (_busy)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
        ],
      ),
      content: SizedBox(
        width: 860,
        height: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.artifactPath,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '只热更 Dart 代码；native / pubspec / 种子资源改动仍需重新打包。'
              '磁盘上的包不会变，热重载只作用于正在运行的进程。',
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
                child: SingleChildScrollView(
                  child: SelectableText(
                    _lines.isEmpty ? '准备中…' : _lines.join('\n\n'),
                    style: const TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: AppTextSizes.body,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: _busy
              ? null
              : () => unawaited(
                  _run('热重载', () => _tool.reload(widget.artifactPath)),
                ),
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('热重载'),
        ),
        TextButton.icon(
          onPressed: _busy
              ? null
              : () => unawaited(
                  _run('热重启', () => _tool.restart(widget.artifactPath)),
                ),
          icon: const Icon(Icons.restart_alt_rounded, size: 18),
          label: const Text('热重启'),
        ),
        TextButton.icon(
          onPressed: _busy
              ? null
              : () => unawaited(
                  _run('结束会话', () => _tool.stop(widget.artifactPath)),
                ),
          icon: const Icon(Icons.stop_circle_outlined, size: 18),
          label: const Text('结束会话'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
