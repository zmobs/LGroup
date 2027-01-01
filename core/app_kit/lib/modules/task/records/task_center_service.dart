import '../../../data/task_record_database.dart';
import '../runtime/task_manager.dart';

export '../runtime/task_manager.dart';
export '../runtime/task_submission.dart';
export '../runtime/task_context.dart';

/// 兼容垫片：任务中心已收拢为 [TaskManager]，这里保留旧类名给既有测试
/// 与仍在迁移中的调用方构造独立实例。
class TaskCenterService extends TaskManager {
  TaskCenterService({super.config, super.storageDirectory, super.queueConfig});

  static final TaskCenterService instance = TaskCenterService();

  static const String fileName = TaskRecordDatabase.fileName;
  static const String legacyFileName = TaskRecordDatabase.legacyFileName;
  static const int schemaVersion = TaskRecordDatabase.schemaVersion;
}
