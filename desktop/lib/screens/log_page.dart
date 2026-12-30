import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:flutter/services.dart';

import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';

class LogPage extends StatefulWidget {
  const LogPage({super.key, required this.onBack});

  final VoidCallback onBack;

  @override
  State<LogPage> createState() => _LogPageState();
}

class _LogPageState extends State<LogPage> {
  String _text = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final text = await AppLogger.instance.readTail();
    if (!mounted) {
      return;
    }
    setState(() {
      _text = text;
      _loading = false;
    });
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _text));
    _showMessage('日志已复制');
  }

  Future<void> _openFolder() async {
    final directory = AppLogger.instance.directoryPath;
    if (directory == null) {
      _showMessage('日志目录尚未初始化');
      return;
    }
    try {
      await Process.start('explorer.exe', [
        directory,
      ], mode: ProcessStartMode.detached);
    } catch (_) {
      _showMessage('无法打开资源管理器');
    }
  }

  void _showMessage(String message) => context.showAppMessage(message);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final path = AppLogger.instance.filePath ?? '未初始化';

    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                onPressed: widget.onBack,
                icon: const Icon(Icons.arrow_back_rounded, size: 20),
                style: IconButton.styleFrom(
                  backgroundColor: scheme.surfaceContainerHigh,
                  foregroundColor: scheme.onSurfaceVariant,
                ),
                tooltip: '返回',
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '运行日志',
                      style: TextStyle(
                        fontSize: AppTextSizes.headline,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.4,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: _openFolder,
                icon: const Icon(Icons.folder_open_rounded, size: 17),
                label: const Text('打开日志目录'),
              ),
              const SizedBox(width: 4),
              TextButton.icon(
                onPressed: _loading ? null : _copy,
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('复制'),
              ),
              const SizedBox(width: 4),
              IconButton(
                onPressed: _loading ? null : _load,
                icon: const Icon(Icons.refresh_rounded, size: 19),
                tooltip: '刷新',
                style: IconButton.styleFrom(
                  backgroundColor: scheme.surfaceContainerHigh,
                  foregroundColor: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
              child: _loading
                  ? const Center(
                      child: AppLoadingIndicator(
                        size: AppLoadingSize.md,
                        strokeWidth: 2.4,
                      ),
                    )
                  : SingleChildScrollView(
                      child: SelectableText(
                        _text.trim().isEmpty ? '(暂无日志)' : _text,
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          height: 1.55,
                          fontFamily: 'Consolas',
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
