import '../core/formatters.dart';
import 'task/task_status.dart';

export 'task/task_status.dart';

/// 任务记录的来源。
///
/// 用字符串 id 而不是固定枚举：新模块只要声明自己的来源常量即可接入任务中心，
/// 不必再改模型、反序列化和任务页的 switch。写盘格式沿用原来的 id 字符串，
/// 因此旧版 task_records.json 可以直接读取。
class TaskRecordSource {
  const TaskRecordSource(this.id, this.label);

  static const TaskRecordSource quickTool = TaskRecordSource(
    'quickTool',
    '快捷入口',
  );
  static const TaskRecordSource reminder = TaskRecordSource('reminder', '提醒');
  static const TaskRecordSource appBuild = TaskRecordSource('appBuild', '工程构建');
  static const TaskRecordSource push = TaskRecordSource('push', '推送');
  static const TaskRecordSource dashboardRefresh = TaskRecordSource(
    'dashboardRefresh',
    '实时刷新',
  );
  static const TaskRecordSource backup = TaskRecordSource('backup', '备份');
  static const TaskRecordSource autoBackup = TaskRecordSource(
    'autoBackup',
    '定时备份',
  );
  static const TaskRecordSource automation = TaskRecordSource(
    'automation',
    '自动化',
  );

  /// 插件引擎提供的长任务/服务（如音频序列播放）。
  static const TaskRecordSource plugin = TaskRecordSource('plugin', '插件');

  /// 主终端聊天里把任务派发给某台分身（发起方视角）。
  static const TaskRecordSource chatDispatch = TaskRecordSource(
    'chatDispatch',
    '派发',
  );

  /// 分身收到并执行主终端下发的任务（执行方视角）。
  static const TaskRecordSource chatExecution = TaskRecordSource(
    'chatExecution',
    '执行',
  );

  /// 持久化用的标识，与旧版枚举的 name 保持一致。
  final String id;

  /// 任务页来源标签展示文案。
  final String label;

  /// 未知 id 原样保留，避免新版本写入的记录在旧版本里丢失来源信息。
  static TaskRecordSource fromId(Object? value) {
    if (value is! String || value.isEmpty) {
      return quickTool;
    }
    return switch (value) {
      'reminder' => reminder,
      'appBuild' => appBuild,
      'push' => push,
      'dashboardRefresh' => dashboardRefresh,
      'backup' => backup,
      'autoBackup' => autoBackup,
      'automation' => automation,
      'plugin' => plugin,
      'chatDispatch' => chatDispatch,
      'chatExecution' => chatExecution,
      _ => TaskRecordSource(value, value),
    };
  }

  @override
  bool operator ==(Object other) => other is TaskRecordSource && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'TaskRecordSource($id)';
}

/// 工程构建 / 发布任务的源码依据。
///
/// 由 [ProjectCapabilityService] 在启动脚本前采样；落到任务记录后，排查时可以
/// 回答「这次构建对应哪份源码」，而不是只看产物文件的时间。
class TaskAudit {
  const TaskAudit({
    this.fingerprint = '',
    this.commit = '',
    this.dirty = false,
  });

  final String fingerprint;
  final String commit;
  final bool dirty;
}

/// 任务中心的一条记录。
///
/// 长时间执行的任务（如快捷入口提供的打包脚本）和触发的提醒都会在这里
/// 留下一条记录，任务页据此展示每次执行的状态（进行中/成功/失败/已取消）。
class TaskRecord {
  const TaskRecord({
    required this.id,
    required this.source,
    required this.label,
    required this.status,
    this.detail = '',
    required this.startedAt,
    this.finishedAt,
    this.runId,
    this.artifactPath,
    this.logPath,
    this.fingerprint,
    this.commit,
    this.dirty,
    this.progressCompleted,
    this.progressTotal,
    this.initiatorId,
    this.initiatorName,
    this.targetTerminalId,
    this.targetName,
    this.appId,
    this.remoteTaskId,
    this.resultPreview,
    this.topicId,
    this.topicName,
  });

  final String id;
  final TaskRecordSource source;
  final String label;
  final TaskStatus status;
  final String detail;
  final DateTime startedAt;

  /// 结束时间；任务尚未结束时为 null。
  final DateTime? finishedAt;

  /// 对应的运行实例 id；来自运行实例的台账都带它，纯系统动作可以为空。
  final String? runId;

  /// 本次任务产出的可打开文件（脚本成功后由入口的产物通配符解析得到）。
  ///
  /// 为空表示这次任务没有产物，或产物已经找不到了。
  final String? artifactPath;

  /// 本次任务完整输出的日志文件（快捷入口脚本的 stdout/stderr）。
  ///
  /// 后台运行的打包脚本执行完就看不到输出了，失败原因只能靠这个文件回看。
  final String? logPath;

  /// 工程构建任务执行时的源码依据：指纹、HEAD 短 hash、工作区是否脏。
  ///
  /// 只对「工程构建 / 发布」这类由 [TaskRecordSource.appBuild] 发起的任务记录；
  /// 排查时能回答「这次构建对应哪份源码」，而不是只看产物文件的时间。
  final String? fingerprint;
  final String? commit;
  final bool? dirty;

  /// 任务卡 / 复制文本里的一行源码依据；没有记录时返回 null。
  String? get auditText {
    final shortCommit = commit?.trim() ?? '';
    if (shortCommit.isEmpty) {
      return null;
    }
    final dirtyLabel = dirty == true ? ' · 含未提交改动' : '';
    return 'commit $shortCommit$dirtyLabel';
  }

  /// 长任务的通用进度（已完成数 / 总数）。都为 null 时不展示进度条。
  final int? progressCompleted;
  final int? progressTotal;

  /// 跨设备派发时的发起人（终端 id / 显示名）；本地任务为空。
  final String? initiatorId;
  final String? initiatorName;

  /// 跨设备派发时的目标终端（id / 显示名）；本地任务为空。
  final String? targetTerminalId;
  final String? targetName;

  /// 派发使用的应用或动作标识；非跨设备任务为空。
  final String? appId;

  /// 与对端任务的关联键（发起方存服务端 taskId，执行方存同一 taskId）。
  final String? remoteTaskId;

  /// 结果预览（≤200 字），避免任务卡只显示「已完成」看不到内容。
  final String? resultPreview;

  /// 协作主题 id 与名称快照；主题改名不影响历史记录。
  final String? topicId;
  final String? topicName;

  /// 是否仍在过程中（启动中 / 运行中 / 正在退出）。
  bool get isRunning => status.isActive;

  /// 0~1 的进度比例；没有可用进度时返回 null。
  double? get progressFraction {
    final total = progressTotal;
    final completed = progressCompleted;
    if (total == null || total <= 0 || completed == null || completed < 0) {
      return null;
    }
    return (completed / total).clamp(0.0, 1.0);
  }

  bool get succeeded => status.isSucceeded;

  /// 是否为高频、低价值的系统后台来源。
  ///
  /// 这两类由系统自动、按固定间隔写入（实时刷新默认 5 分钟一次），成功的
  /// 记录对用户没有回看价值。任务页据此把它们折叠起来，避免刷屏；失败记录
  /// 仍然冒头，不能因为来源就藏起来。判定集中在这里，别在各处按 source 散写。
  bool get isBackgroundSource =>
      source == TaskRecordSource.dashboardRefresh ||
      source == TaskRecordSource.autoBackup;

  /// 是否可收进「系统后台」折叠区。
  ///
  /// 只有成功记录折叠；失败、取消、跳过都要留在主列表让用户看见。
  bool get isFoldableBackground => isBackgroundSource && succeeded;

  String get statusText => status.label;

  String get sourceText => source.label;

  /// 复制到剪贴板的纯文本记录，方便贴到别处排查问题。
  ///
  /// 字段顺序固定、一行一项，缺失的可选信息直接省略，粘贴后不需要再清理。
  String toClipboardText() {
    final buffer = StringBuffer()
      ..writeln('任务：$label')
      ..writeln('来源：$sourceText')
      ..writeln('状态：$statusText')
      ..writeln('开始：${formatDateTime(startedAt)}');
    final from = initiatorName ?? initiatorId;
    final to = targetName ?? targetTerminalId;
    if (from != null || to != null) {
      buffer.writeln('发起：${from ?? '本机'} → ${to ?? '本机'}');
    }
    final result = resultPreview;
    if (result != null) {
      buffer.writeln('结果：$result');
    }
    final finished = finishedAt;
    if (finished != null) {
      buffer
        ..writeln('结束：${formatDateTime(finished)}')
        ..writeln('耗时：${_formatDuration(finished.difference(startedAt))}');
    }
    if (detail.trim().isNotEmpty) {
      buffer.writeln('详情：$detail');
    }
    final completed = progressCompleted;
    final total = progressTotal;
    if (completed != null && total != null && total > 0) {
      buffer.writeln('进度：$completed / $total');
    }
    final id = this.id.trim();
    if (id.isNotEmpty) {
      buffer.writeln('记录ID：$id');
    }
    final running = runId?.trim() ?? '';
    if (running.isNotEmpty) {
      buffer.writeln('运行ID：$running');
    }
    final log = logPath?.trim() ?? '';
    if (log.isNotEmpty) {
      buffer.writeln('日志：$log');
    }
    final artifact = artifactPath?.trim() ?? '';
    if (artifact.isNotEmpty) {
      buffer.writeln('产物：$artifact');
    }
    final audit = auditText;
    if (audit != null) {
      buffer.writeln('源码：$audit');
    }
    return buffer.toString().trimRight();
  }

  String _formatDuration(Duration duration) {
    final totalSeconds = duration.inSeconds;
    if (totalSeconds < 0) {
      return '未知';
    }
    if (totalSeconds < 60) {
      return '$totalSeconds 秒';
    }
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    if (minutes < 60) {
      return seconds == 0 ? '$minutes 分' : '$minutes 分 $seconds 秒';
    }
    final hours = minutes ~/ 60;
    final remainingMinutes = minutes % 60;
    return remainingMinutes == 0
        ? '$hours 小时'
        : '$hours 小时 $remainingMinutes 分';
  }

  TaskRecord copyWith({
    String? id,
    TaskRecordSource? source,
    String? label,
    TaskStatus? status,
    String? detail,
    DateTime? startedAt,
    DateTime? finishedAt,
    String? runId,
    String? artifactPath,
    String? logPath,
    String? fingerprint,
    String? commit,
    bool? dirty,
    int? progressCompleted,
    int? progressTotal,
    String? initiatorId,
    String? initiatorName,
    String? targetTerminalId,
    String? targetName,
    String? appId,
    String? remoteTaskId,
    String? resultPreview,
    String? topicId,
    String? topicName,
  }) {
    return TaskRecord(
      id: id ?? this.id,
      source: source ?? this.source,
      label: label ?? this.label,
      status: status ?? this.status,
      detail: detail ?? this.detail,
      startedAt: startedAt ?? this.startedAt,
      finishedAt: finishedAt ?? this.finishedAt,
      runId: runId ?? this.runId,
      artifactPath: artifactPath ?? this.artifactPath,
      logPath: logPath ?? this.logPath,
      fingerprint: fingerprint ?? this.fingerprint,
      commit: commit ?? this.commit,
      dirty: dirty ?? this.dirty,
      progressCompleted: progressCompleted ?? this.progressCompleted,
      progressTotal: progressTotal ?? this.progressTotal,
      initiatorId: initiatorId ?? this.initiatorId,
      initiatorName: initiatorName ?? this.initiatorName,
      targetTerminalId: targetTerminalId ?? this.targetTerminalId,
      targetName: targetName ?? this.targetName,
      appId: appId ?? this.appId,
      remoteTaskId: remoteTaskId ?? this.remoteTaskId,
      resultPreview: resultPreview ?? this.resultPreview,
      topicId: topicId ?? this.topicId,
      topicName: topicName ?? this.topicName,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'source': source.id,
      'label': label,
      'status': status.storageName,
      'detail': detail,
      'startedAt': startedAt.millisecondsSinceEpoch,
      'finishedAt': finishedAt?.millisecondsSinceEpoch,
      'runId': runId,
      'artifactPath': artifactPath,
      'logPath': logPath,
      'fingerprint': fingerprint,
      'commit': commit,
      'dirty': dirty,
      'progressCompleted': progressCompleted,
      'progressTotal': progressTotal,
      'initiatorId': initiatorId,
      'initiatorName': initiatorName,
      'targetTerminalId': targetTerminalId,
      'targetName': targetName,
      'appId': appId,
      'remoteTaskId': remoteTaskId,
      'resultPreview': resultPreview,
      'topicId': topicId,
      'topicName': topicName,
    };
  }

  factory TaskRecord.fromJson(Map<String, dynamic> json) {
    final rawId = json['id'];
    final rawStarted = json['startedAt'];
    final rawFinished = json['finishedAt'];
    return TaskRecord(
      id: rawId is String && rawId.trim().isNotEmpty
          ? rawId
          : DateTime.now().microsecondsSinceEpoch.toString(),
      source: TaskRecordSource.fromId(json['source']),
      label: json['label'] is String ? json['label'] as String : '',
      status: TaskStatusX.fromStorage(json['status']),
      detail: json['detail'] is String ? json['detail'] as String : '',
      startedAt: rawStarted is int
          ? DateTime.fromMillisecondsSinceEpoch(rawStarted)
          : DateTime.now(),
      finishedAt: rawFinished is int
          ? DateTime.fromMillisecondsSinceEpoch(rawFinished)
          : null,
      runId: switch (json['runId']) {
        final String id when id.trim().isNotEmpty => id.trim(),
        _ => null,
      },
      artifactPath: switch (json['artifactPath']) {
        final String path when path.trim().isNotEmpty => path.trim(),
        _ => null,
      },
      logPath: switch (json['logPath']) {
        final String path when path.trim().isNotEmpty => path.trim(),
        _ => null,
      },
      fingerprint: _optionalString(json['fingerprint']),
      commit: _optionalString(json['commit']),
      dirty: json['dirty'] is bool ? json['dirty'] as bool : null,
      progressCompleted: json['progressCompleted'] is int
          ? json['progressCompleted'] as int
          : null,
      progressTotal: json['progressTotal'] is int
          ? json['progressTotal'] as int
          : null,
      initiatorId: _optionalString(json['initiatorId']),
      initiatorName: _optionalString(json['initiatorName']),
      targetTerminalId: _optionalString(json['targetTerminalId']),
      targetName: _optionalString(json['targetName']),
      appId: _optionalString(json['appId']),
      remoteTaskId: _optionalString(json['remoteTaskId']),
      resultPreview: _optionalString(json['resultPreview']),
      topicId: _optionalString(json['topicId']),
      topicName: _optionalString(json['topicName']),
    );
  }

  static String? _optionalString(Object? value) {
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
