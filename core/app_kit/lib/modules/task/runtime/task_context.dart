import 'dart:async';

import 'package:lgroup_task_core/lgroup_task_core.dart';

/// 一次托管运行的上下文：驱动通过它上报进度、挂产物/日志，并感知取消。
class TaskExecutionContext {
  TaskExecutionContext({
    required this.runId,
    required this.recordId,
    required this.spec,
    required this.startedAt,
    required this.onReportProgress,
    required this.onAttachArtifact,
    required this.onAttachAudit,
    required this.onAttachLog,
    required this.onSetResultPreview,
    required this.onSetDetail,
    required this.onCancelRequested,
  });

  final String runId;
  final String? recordId;
  final TaskSpec spec;
  final DateTime startedAt;

  final void Function(int completed, int total, String? detail)
  onReportProgress;
  final void Function(String path, String? detail) onAttachArtifact;
  final void Function(String fingerprint, String commit, bool? dirty)
  onAttachAudit;
  final void Function(String path) onAttachLog;
  final void Function(String text) onSetResultPreview;
  final void Function(String detail) onSetDetail;
  final Future<void> Function() onCancelRequested;

  final Completer<void> _cancelled = Completer<void>();
  bool _isCancelled = false;

  bool get isCancelled => _isCancelled;

  /// 取消请求到达时完成；驱动可在长循环里用 `.then` 或轮询 `isCancelled`。
  Future<void> get cancelled => _cancelled.future;

  /// 上报实时进度（替换详情文案，不追加）。
  void reportProgress({
    required int completed,
    required int total,
    String? detail,
  }) {
    if (_isCancelled) {
      return;
    }
    onReportProgress(completed, total, detail);
  }

  /// 挂本次任务的产物文件路径。
  void attachArtifact(String path, {String? detail}) {
    onAttachArtifact(path, detail);
  }

  /// 补源码依据（工程构建等）。
  void attachAudit({String fingerprint = '', String commit = '', bool? dirty}) {
    onAttachAudit(fingerprint, commit, dirty);
  }

  /// 挂完整输出日志路径。
  void attachLog(String path) {
    onAttachLog(path);
  }

  /// 写结果预览（≤200 字）。
  void setResultPreview(String text) {
    onSetResultPreview(text);
  }

  /// 更新详情文案（追加语义由管理器决定）。
  void setDetail(String detail) {
    onSetDetail(detail);
  }

  /// 由管理器在取消/超时时调用：置取消标记、通知驱动停手。
  Future<void> requestCancel() {
    if (_isCancelled) {
      return Future<void>.value();
    }
    _isCancelled = true;
    if (!_cancelled.isCompleted) {
      _cancelled.complete();
    }
    return onCancelRequested();
  }
}
