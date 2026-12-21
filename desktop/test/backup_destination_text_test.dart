import 'package:dobuilder_app_kit/core/backup_destination_text.dart';
import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:flutter_test/flutter_test.dart';

BackupDestinationSnapshot _snapshot({
  BackupDestinationKind kind = BackupDestinationKind.local,
  bool enabled = true,
  bool configured = true,
  bool connected = true,
  BackupPhase phase = BackupPhase.idle,
  int pending = 0,
  DateTime? lastSyncAt,
  String? message,
}) {
  return BackupDestinationSnapshot(
    id: 'local-1',
    kind: kind,
    name: '本地目录',
    enabled: enabled,
    configured: configured,
    connected: connected,
    phase: phase,
    pending: pending,
    lastSyncAt: lastSyncAt,
    message: message,
  );
}

void main() {
  test('labels disabled and unconfigured destinations', () {
    expect(backupDestinationStatusLabel(_snapshot(enabled: false)), '已停用');
    expect(backupDestinationStatusLabel(_snapshot(configured: false)), '未配置');
  });

  test('labels successful destinations by pending count', () {
    expect(
      backupDestinationStatusLabel(_snapshot(phase: BackupPhase.success)),
      '已是最新',
    );
    expect(
      backupDestinationStatusLabel(
        _snapshot(phase: BackupPhase.success, pending: 2),
      ),
      '待备份',
    );
  });

  test('describes syncing and successful destinations', () {
    expect(
      backupDestinationDescription(
        _snapshot(phase: BackupPhase.syncing, message: '正在上传'),
      ),
      '正在上传',
    );
    expect(
      backupDestinationDescription(
        _snapshot(
          phase: BackupPhase.success,
          lastSyncAt: DateTime(2026, 1, 2, 3, 4),
        ),
      ),
      contains('已与本地一致'),
    );
  });

  test('describes disabled cloud destinations', () {
    expect(
      backupDestinationDescription(
        _snapshot(kind: BackupDestinationKind.baidu, enabled: false),
      ),
      '已停用：不会上传到云端，本地数据不受影响。',
    );
  });
}
