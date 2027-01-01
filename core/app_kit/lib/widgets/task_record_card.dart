import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import 'app_loading.dart';
import '../core/formatters.dart';
import '../models/task_record.dart';
import '../services/hot_reload_tool.dart';
import '../services/shell_service.dart';
import 'hot_reload_dialog.dart';
import 'quick_tool_log_dialog.dart';

/// 一条任务执行记录：状态、来源、时间、进度，以及日志/产物入口。
class TaskRecordCard extends StatelessWidget {
  const TaskRecordCard({
    super.key,
    required this.record,
    required this.onDismiss,
    this.onCancel,
  });

  final TaskRecord record;
  final VoidCallback onDismiss;

  /// 当前记录可取消（排队中或运行中且可中断）时的入口；为空不显示按钮。
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final running = record.isRunning;
    final statusColor = switch (record.status) {
      TaskStatus.pending => scheme.onSurfaceVariant,
      TaskStatus.starting ||
      TaskStatus.running ||
      TaskStatus.stopping => scheme.primary,
      TaskStatus.succeeded => scheme.primary,
      TaskStatus.failed || TaskStatus.timeout => scheme.error,
      TaskStatus.cancelled => scheme.onSurfaceVariant,
      TaskStatus.skipped => scheme.onSurfaceVariant,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          running
              ? const AppLoadingIndicator(
                  size: AppLoadingSize.md,
                  strokeWidth: 2,
                )
              : Icon(
                  switch (record.status) {
                    TaskStatus.pending => Icons.schedule_rounded,
                    TaskStatus.succeeded => Icons.check_circle_outline_rounded,
                    TaskStatus.failed ||
                    TaskStatus.timeout => Icons.error_outline_rounded,
                    TaskStatus.skipped => Icons.skip_next_rounded,
                    _ => Icons.cancel_outlined,
                  },
                  size: 20,
                  color: statusColor,
                ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        record.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: AppTextSizes.bodyLarge,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    _SourceChip(record: record),
                    const SizedBox(width: 8),
                    Text(
                      record.statusText,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w600,
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  _subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (running && record.progressFraction != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: AppLinearProgress(
                      value: record.progressFraction,
                      minHeight: 4,
                    ),
                  ),
              ],
            ),
          ),
          if (onCancel != null)
            TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: onCancel,
              icon: Icon(
                record.status == TaskStatus.pending
                    ? Icons.close_rounded
                    : Icons.stop_circle_outlined,
                size: 17,
              ),
              label: Text(record.status == TaskStatus.pending ? '取消排队' : '停止'),
            ),
          IconButton(
            tooltip: '复制记录',
            onPressed: () => unawaited(_copy(context)),
            icon: Icon(
              Icons.copy_rounded,
              size: 17,
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (!running && _logExists)
            IconButton(
              tooltip: '查看日志',
              onPressed: () => unawaited(
                showQuickToolLogDialog(
                  context,
                  path: record.logPath!,
                  title: '${record.label} 运行日志',
                ),
              ),
              icon: Icon(
                Icons.receipt_long_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
            ),
          if (!running && HotReloadTool.supports(record.artifactPath))
            IconButton(
              tooltip: '热重载（Dart 改动 ~3s，不用重新打包）',
              onPressed: () => unawaited(
                showHotReloadDialog(
                  context,
                  artifactPath: record.artifactPath!,
                ),
              ),
              icon: const Icon(Icons.bolt_rounded, size: 18),
            ),
          if (!running && _artifactExists)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () => _openArtifact(context),
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text('打开最新'),
              ),
            ),
          if (!running)
            IconButton(
              tooltip: '删除记录',
              onPressed: onDismiss,
              icon: Icon(
                Icons.close_rounded,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  String get _subtitle {
    final finished = record.finishedAt;
    final time = finished == null
        ? '开始于 ${formatDateTime(record.startedAt)}'
        : '${formatDateTime(record.startedAt)} → ${formatDateTime(finished)}';
    final parts = <String>[time];
    final audit = record.auditText;
    if (audit != null) {
      parts.add(audit);
    }
    final topic = record.topicName;
    if (topic != null && topic.isNotEmpty) {
      parts.add('主题：$topic');
    }
    final flow = _flowText;
    if (flow != null) {
      parts.add(flow);
    }
    if (record.detail.isNotEmpty) {
      parts.add(record.detail);
    }
    final result = record.resultPreview;
    if (result != null && result.isNotEmpty) {
      parts.add('结果：$result');
    }
    return parts.join(' · ');
  }

  /// 跨设备任务显示「发起人 → 目标设备」；本地任务没有这两个字段。
  String? get _flowText {
    final initiator = record.initiatorName ?? record.initiatorId;
    final target = record.targetName ?? record.targetTerminalId;
    if (initiator == null && target == null) {
      return null;
    }
    return '${initiator ?? '本机'} → ${target ?? '本机'}';
  }

  /// 产物是运行时解析出来的绝对路径；文件被删掉（或换了包）就不再显示按钮。
  bool get _artifactExists {
    final path = record.artifactPath;
    if (path == null || path.isEmpty) {
      return false;
    }
    return File(path).existsSync();
  }

  bool get _logExists {
    final path = record.logPath;
    if (path == null || path.isEmpty) {
      return false;
    }
    return File(path).existsSync();
  }

  Future<void> _copy(BuildContext context) async {
    try {
      await Clipboard.setData(ClipboardData(text: record.toClipboardText()));
      if (context.mounted) {
        context.showAppMessage('已复制任务记录');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Tasks',
        '复制任务记录失败：${record.label}',
        error: error,
        stackTrace: stackTrace,
      );
      if (context.mounted) {
        context.showAppError('复制失败：$error');
      }
    }
  }

  Future<void> _openArtifact(BuildContext context) async {
    final path = record.artifactPath;
    if (path == null || path.isEmpty) {
      return;
    }
    String message;
    try {
      await const ShellService().openPath(path);
      message = '已打开 ${p.basename(path)}';
    } on ShellException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Tasks',
        '打开任务产物失败',
        error: error,
        stackTrace: stackTrace,
      );
      message = error.message;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Tasks',
        '打开任务产物失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
      message = '打开失败：$error';
    }
    if (!context.mounted) {
      return;
    }
    context.showAppMessage(message);
  }
}

class _SourceChip extends StatelessWidget {
  const _SourceChip({required this.record});

  final TaskRecord record;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(left: 8),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        record.sourceText,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          color: scheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
