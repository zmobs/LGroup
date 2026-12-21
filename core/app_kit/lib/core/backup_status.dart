import '../models/backup_models.dart';

/// 备份整体状态的语义分类。
///
/// 页面只需要一份「当前备份是什么状态」的判定与文案，UI 依据本分类
/// 映射图标与颜色，避免判定在多处各写一遍而漂移。
enum BackupStatusKind {
  /// 正在写入某个已启用位置。
  syncing,

  /// 没有任何已启用的备份位置。
  notEnabled,

  /// 至少一个已启用位置报错。
  failed,

  /// 至少一个已启用位置尚未连接或未配置。
  notReady,

  /// 有文件等待备份。
  pending,

  /// 全部已启用位置都与本地一致。
  upToDate,
}

/// 语义色角色。核心层不依赖 BuildContext/ColorScheme，由 UI 解析成具体颜色。
enum BackupStatusTone { error, attention, normal, muted }

/// 一次备份页状态解析的结果。
class BackupDisplayStatus {
  const BackupDisplayStatus({
    required this.kind,
    required this.title,
    required this.detail,
    required this.tone,
    required this.enabledCount,
    required this.canSyncNow,
    this.progress,
  });

  final BackupStatusKind kind;

  /// 一句话状态标题。
  final String title;

  /// 状态补充说明。
  final String detail;

  final BackupStatusTone tone;

  /// 已启用的备份位置数。
  final int enabledCount;

  /// 是否存在「已就绪、可立即备份」的位置（不含忙碌判断）。
  final bool canSyncNow;

  /// 同步进度 0~1；非同步或总数未知时为 null。
  final double? progress;
}

/// 依据待备份数量与备份位置快照，解析出唯一的备份页状态。
BackupDisplayStatus resolveBackupStatus({
  required int pending,
  required List<BackupDestinationSnapshot> destinations,
}) {
  final enabled = destinations.where((item) => item.enabled).toList();
  final enabledCount = enabled.length;
  final syncing = enabled.any((item) => item.phase == BackupPhase.syncing);
  final canSyncNow = enabled.any((item) => item.canSync);
  final failed = enabled
      .where((item) => item.error != null && item.error!.isNotEmpty)
      .toList();
  final awaiting = enabled
      .where(
        (item) =>
            item.phase != BackupPhase.syncing &&
            !(item.configured && item.connected),
      )
      .toList();

  final kind = syncing
      ? BackupStatusKind.syncing
      : enabledCount == 0
      ? BackupStatusKind.notEnabled
      : failed.isNotEmpty
      ? BackupStatusKind.failed
      : awaiting.isNotEmpty
      ? BackupStatusKind.notReady
      : pending > 0
      ? BackupStatusKind.pending
      : BackupStatusKind.upToDate;

  final title = switch (kind) {
    BackupStatusKind.syncing => '正在备份',
    BackupStatusKind.notEnabled => '备份未启用',
    BackupStatusKind.failed => '部分备份位置异常',
    BackupStatusKind.notReady => '部分备份位置尚未就绪',
    BackupStatusKind.pending => '$pending 个文件等待备份',
    BackupStatusKind.upToDate => '所有备份位置都已是最新状态',
  };

  final detail = switch (kind) {
    BackupStatusKind.syncing => '正在依次写入 $enabledCount 个备份位置…',
    BackupStatusKind.notEnabled => '启用百度网盘或添加一个本地目录后，点击「立即备份」才会写入数据。',
    BackupStatusKind.failed => '${failed.first.name}：${failed.first.error}',
    BackupStatusKind.notReady =>
      '${awaiting.first.name} 尚未连接或未配置，本次备份只会写入已就绪的位置。',
    BackupStatusKind.pending => '点击「立即备份」会把本地变化写入所有已启用的备份位置。',
    BackupStatusKind.upToDate => '本地有变化时会重新标记为待备份。',
  };

  final tone = kind == BackupStatusKind.failed
      ? BackupStatusTone.error
      : (syncing || canSyncNow)
      ? (pending > 0 ? BackupStatusTone.attention : BackupStatusTone.normal)
      : BackupStatusTone.muted;

  final progress = syncing
      ? () {
          final uploaded = enabled.fold(0, (sum, item) => sum + item.uploaded);
          final total = enabled.fold(
            0,
            (sum, item) => sum + item.uploaded + item.pendingUploads,
          );
          return total > 0 ? uploaded / total : null;
        }()
      : null;

  return BackupDisplayStatus(
    kind: kind,
    title: title,
    detail: detail,
    tone: tone,
    enabledCount: enabledCount,
    canSyncNow: canSyncNow,
    progress: progress,
  );
}
