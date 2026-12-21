import '../models/backup_models.dart';
import 'formatters.dart';

String backupDestinationStatusLabel(BackupDestinationSnapshot destination) {
  if (!destination.enabled) {
    return '已停用';
  }
  if (!destination.configured) {
    return '未配置';
  }
  return switch (destination.phase) {
    BackupPhase.unconfigured => '未配置',
    BackupPhase.disconnected => '未连接',
    BackupPhase.idle => '待备份',
    BackupPhase.syncing => '备份中',
    BackupPhase.success => destination.pending > 0 ? '待备份' : '已是最新',
    BackupPhase.error => '异常',
  };
}

String backupDestinationDescription(BackupDestinationSnapshot destination) {
  final isLocal = destination.kind == BackupDestinationKind.local;
  if (!destination.enabled) {
    return isLocal
        ? '已停用：本地数据变化不会写入这个目录，目录中已有的备份不会删除。'
        : '已停用：不会上传到云端，本地数据不受影响。';
  }
  if (!destination.configured) {
    return isLocal ? '请先选择一个可写入的目录。' : '填写应用信息后才能启用百度网盘备份。';
  }
  final lastSyncAt = destination.lastSyncAt;
  final timeText = lastSyncAt == null
      ? '还没有完成过备份'
      : '上次备份 ${formatDateTime(lastSyncAt)}';
  if (!destination.connected) {
    return '已填写应用信息，完成授权后即可开始备份。';
  }
  return switch (destination.phase) {
    BackupPhase.syncing => destination.message ?? '正在写入备份文件…',
    BackupPhase.error => '上次备份没有完成，$timeText。',
    BackupPhase.success =>
      destination.pending > 0
          ? '$timeText，有 ${destination.pending} 个文件等待备份。'
          : '$timeText，已与本地一致。',
    _ =>
      destination.pending > 0 ? '有 ${destination.pending} 个文件等待备份。' : timeText,
  };
}
