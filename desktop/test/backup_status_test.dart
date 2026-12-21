import 'package:dobuilder_app_kit/core/backup_status.dart';
import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:flutter_test/flutter_test.dart';

BackupDestinationSnapshot _snap({
  required String name,
  BackupDestinationKind kind = BackupDestinationKind.local,
  bool enabled = true,
  bool configured = true,
  bool connected = true,
  BackupPhase phase = BackupPhase.success,
  String? error,
  int uploaded = 0,
  int pendingUploads = 0,
}) {
  return BackupDestinationSnapshot(
    id: name,
    kind: kind,
    name: name,
    enabled: enabled,
    configured: configured,
    connected: connected,
    phase: phase,
    error: error,
    uploaded: uploaded,
    pendingUploads: pendingUploads,
  );
}

void main() {
  group('resolveBackupStatus', () {
    test('没有任何启用位置时为「未启用」，不可立即备份', () {
      final status = resolveBackupStatus(pending: 0, destinations: const []);
      expect(status.kind, BackupStatusKind.notEnabled);
      expect(status.title, '备份未启用');
      expect(status.canSyncNow, isFalse);
      expect(status.tone, BackupStatusTone.muted);
      expect(status.enabledCount, 0);
      expect(status.progress, isNull);
    });

    test('全部已同步且无待备份时为「已是最新」', () {
      final status = resolveBackupStatus(
        pending: 0,
        destinations: [_snap(name: '本地目录')],
      );
      expect(status.kind, BackupStatusKind.upToDate);
      expect(status.title, '所有备份位置都已是最新状态');
      expect(status.canSyncNow, isTrue);
      expect(status.tone, BackupStatusTone.normal);
    });

    test('有文件待备份时为「等待备份」，语义色转为提醒', () {
      final status = resolveBackupStatus(
        pending: 4,
        destinations: [_snap(name: '本地目录')],
      );
      expect(status.kind, BackupStatusKind.pending);
      expect(status.title, '4 个文件等待备份');
      expect(status.canSyncNow, isTrue);
      expect(status.tone, BackupStatusTone.attention);
    });

    test('位置报错时优先判定为「异常」，说明带上位置名与错误', () {
      final status = resolveBackupStatus(
        pending: 2,
        destinations: [
          _snap(name: '百度网盘', kind: BackupDestinationKind.baidu),
          _snap(name: '移动硬盘', error: '磁盘已满'),
        ],
      );
      expect(status.kind, BackupStatusKind.failed);
      expect(status.title, '部分备份位置异常');
      expect(status.detail, contains('移动硬盘'));
      expect(status.detail, contains('磁盘已满'));
      expect(status.tone, BackupStatusTone.error);
    });

    test('有启用但未连接的位置时判定为「尚未就绪」', () {
      final status = resolveBackupStatus(
        pending: 1,
        destinations: [
          _snap(name: '本地目录'),
          _snap(
            name: '百度网盘',
            kind: BackupDestinationKind.baidu,
            connected: false,
            phase: BackupPhase.disconnected,
          ),
        ],
      );
      expect(status.kind, BackupStatusKind.notReady);
      expect(status.title, '部分备份位置尚未就绪');
      expect(status.detail, contains('百度网盘'));
    });

    test('同步中优先于其它状态，并给出聚合进度', () {
      final status = resolveBackupStatus(
        pending: 9,
        destinations: [
          _snap(
            name: '本地目录',
            phase: BackupPhase.syncing,
            uploaded: 3,
            pendingUploads: 1,
          ),
        ],
      );
      expect(status.kind, BackupStatusKind.syncing);
      expect(status.title, '正在备份');
      expect(status.detail, '正在依次写入 1 个备份位置…');
      expect(status.canSyncNow, isFalse);
      expect(status.progress, 0.75);
    });

    test('反向验证：仅待备份数量不同会区分 pending 与 upToDate', () {
      final withPending = resolveBackupStatus(
        pending: 1,
        destinations: [_snap(name: '本地目录')],
      );
      final clean = resolveBackupStatus(
        pending: 0,
        destinations: [_snap(name: '本地目录')],
      );
      expect(withPending.kind, BackupStatusKind.pending);
      expect(clean.kind, BackupStatusKind.upToDate);
    });

    test('反向验证：停用全部位置后状态回落为「未启用」', () {
      final status = resolveBackupStatus(
        pending: 5,
        destinations: [_snap(name: '本地目录', enabled: false)],
      );
      expect(status.enabledCount, 0);
      expect(status.kind, BackupStatusKind.notEnabled);
    });
  });
}
