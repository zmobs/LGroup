import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/models/task/task_status.dart';
import 'package:lgroup_app_kit/modules/task/models/task_run.dart';

class _TestRun extends TaskRun {
  _TestRun(TaskStatus initialStatus)
    : super(
        id: 'run',
        label: '测试运行',
        startedAt: DateTime(2026, 1, 1),
        initialStatus: initialStatus,
      );

  bool transition(TaskStatus next, {String? detail}) =>
      setStatus(next, detail: detail);

  @override
  Future<void> stop() async {}
}

void main() {
  test('活跃状态均可进入 timeout，stopping 可进入 timeout', () {
    for (final status in <TaskStatus>[
      TaskStatus.pending,
      TaskStatus.starting,
      TaskStatus.running,
      TaskStatus.stopping,
    ]) {
      final run = _TestRun(status);
      expect(run.canTransitionTo(TaskStatus.timeout), isTrue);
      expect(run.transition(TaskStatus.timeout), isTrue);
      expect(run.status, TaskStatus.timeout);
      expect(run.isFinished, isTrue);
      expect(run.finishedAt, isNotNull);
    }
  });

  test('pending/starting/running 可进入 stopping', () {
    for (final status in <TaskStatus>[
      TaskStatus.pending,
      TaskStatus.starting,
      TaskStatus.running,
    ]) {
      final run = _TestRun(status);
      expect(run.canTransitionTo(TaskStatus.stopping), isTrue);
      expect(run.transition(TaskStatus.stopping), isTrue);
      expect(run.status, TaskStatus.stopping);
    }
  });

  test('保留原有迁移路径', () {
    expect(_TestRun(TaskStatus.pending).transition(TaskStatus.running), isTrue);
    expect(_TestRun(TaskStatus.pending).transition(TaskStatus.skipped), isTrue);
    expect(
      _TestRun(TaskStatus.starting).transition(TaskStatus.running),
      isTrue,
    );
    expect(
      _TestRun(TaskStatus.running).transition(TaskStatus.stopping),
      isTrue,
    );
    expect(
      _TestRun(TaskStatus.running).transition(TaskStatus.succeeded),
      isTrue,
    );
    expect(
      _TestRun(TaskStatus.stopping).transition(TaskStatus.cancelled),
      isTrue,
    );
  });

  test('终态不可再迁移，非法迁移返回 false', () {
    for (final terminal in <TaskStatus>[
      TaskStatus.succeeded,
      TaskStatus.failed,
      TaskStatus.cancelled,
      TaskStatus.skipped,
      TaskStatus.timeout,
    ]) {
      final run = _TestRun(terminal);
      for (final next in TaskStatus.values) {
        expect(run.canTransitionTo(next), isFalse);
        expect(run.transition(next), isFalse);
      }
      expect(run.status, terminal);
    }

    final starting = _TestRun(TaskStatus.starting);
    expect(starting.transition(TaskStatus.pending), isFalse);
    expect(starting.transition(TaskStatus.skipped), isFalse);
    expect(starting.status, TaskStatus.starting);

    final stopping = _TestRun(TaskStatus.stopping);
    expect(stopping.transition(TaskStatus.running), isFalse);
    expect(stopping.transition(TaskStatus.stopping), isFalse);
    expect(stopping.status, TaskStatus.stopping);
  });
}
