import 'package:lgroup_app_kit/models/task/task_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TaskStatus.bucket', () {
    test('maps every status into exactly one bucket', () {
      const expected = <TaskStatus, TaskBucket>{
        // 历史状态 pending 不再产生；若出现在旧数据里归「进行中」（未结束）。
        TaskStatus.pending: TaskBucket.active,
        TaskStatus.starting: TaskBucket.active,
        TaskStatus.running: TaskBucket.active,
        TaskStatus.stopping: TaskBucket.active,
        TaskStatus.succeeded: TaskBucket.finished,
        TaskStatus.failed: TaskBucket.finished,
        TaskStatus.cancelled: TaskBucket.finished,
        TaskStatus.skipped: TaskBucket.finished,
        TaskStatus.timeout: TaskBucket.finished,
      };
      for (final status in TaskStatus.values) {
        expect(status.bucket, expected[status], reason: status.name);
      }
    });

    test('buckets are mutually exclusive and cover all statuses', () {
      final counts = {
        for (final bucket in TaskBucket.values)
          bucket: TaskStatus.values.where(bucket.contains).length,
      };
      expect(counts[TaskBucket.active], 4);
      expect(counts[TaskBucket.finished], 5);
      expect(
        counts.values.reduce((a, b) => a + b),
        TaskStatus.values.length,
        reason: '两桶合计应恰好覆盖全部状态，无重叠也无遗漏',
      );
    });

    test('exposes the UI labels', () {
      expect(TaskBucket.active.label, '进行中');
      expect(TaskBucket.finished.label, '已完成');
      expect(TaskBucket.values.map((bucket) => bucket.label), ['进行中', '已完成']);
    });
  });
}
