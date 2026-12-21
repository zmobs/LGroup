import 'package:dobuilder_app_kit/models/task_record.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TaskRecord buildRecord({
    TaskStatus status = TaskStatus.failed,
    DateTime? finishedAt,
    String detail = '',
    String? runId,
    String? logPath,
    String? artifactPath,
    String? fingerprint,
    String? commit,
    bool? dirty,
    int? progressCompleted,
    int? progressTotal,
  }) {
    return TaskRecord(
      id: 'rec_1',
      source: TaskRecordSource.quickTool,
      label: '打包客户端',
      status: status,
      detail: detail,
      startedAt: DateTime(2026, 12, 8, 10, 30),
      finishedAt: finishedAt,
      runId: runId,
      logPath: logPath,
      artifactPath: artifactPath,
      fingerprint: fingerprint,
      commit: commit,
      dirty: dirty,
      progressCompleted: progressCompleted,
      progressTotal: progressTotal,
    );
  }

  test('复制文本包含排查需要的来源、状态与时间', () {
    final text = buildRecord(
      finishedAt: DateTime(2026, 12, 8, 10, 32, 15),
      detail: '退出码 1',
      runId: 'run_9',
      logPath: r'D:\logs\task.log',
      artifactPath: r'D:\dist\app.exe',
      fingerprint: 'fp-abc',
      commit: 'abc1234',
      dirty: true,
      progressCompleted: 3,
      progressTotal: 5,
    ).toClipboardText();

    expect(text, contains('任务：打包客户端'));
    expect(text, contains('来源：快捷入口'));
    expect(text, contains('状态：失败'));
    expect(text, contains('开始：2026-12-08 10:30'));
    expect(text, contains('结束：2026-12-08 10:32'));
    expect(text, contains('耗时：2 分 15 秒'));
    expect(text, contains('详情：退出码 1'));
    expect(text, contains('进度：3 / 5'));
    expect(text, contains('记录ID：rec_1'));
    expect(text, contains('运行ID：run_9'));
    expect(text, contains(r'日志：D:\logs\task.log'));
    expect(text, contains(r'产物：D:\dist\app.exe'));
    expect(text, contains('源码：commit abc1234 · 含未提交改动'));
    expect(text.endsWith('\n'), isFalse);
  });

  test('运行中的记录不写结束/耗时，空的可选字段直接省略', () {
    final text = buildRecord(status: TaskStatus.running).toClipboardText();

    expect(text, contains('状态：运行中'));
    expect(text, isNot(contains('结束：')));
    expect(text, isNot(contains('耗时：')));
    expect(text, isNot(contains('详情：')));
    expect(text, isNot(contains('进度：')));
    expect(text, isNot(contains('日志：')));
    expect(text, isNot(contains('产物：')));
    expect(text, isNot(contains('源码：')));
  });

  group('高频后台记录的折叠判定', () {
    TaskRecord recordWith(TaskRecordSource source, TaskStatus status) {
      return TaskRecord(
        id: 'rec_bg',
        source: source,
        label: '后台任务',
        status: status,
        startedAt: DateTime(2026, 12, 13, 10),
      );
    }

    test('只有实时刷新与定时备份属于后台来源', () {
      expect(
        recordWith(
          TaskRecordSource.dashboardRefresh,
          TaskStatus.succeeded,
        ).isBackgroundSource,
        isTrue,
      );
      expect(
        recordWith(
          TaskRecordSource.autoBackup,
          TaskStatus.succeeded,
        ).isBackgroundSource,
        isTrue,
      );
      expect(
        recordWith(
          TaskRecordSource.quickTool,
          TaskStatus.succeeded,
        ).isBackgroundSource,
        isFalse,
      );
      expect(
        recordWith(
          TaskRecordSource.reminder,
          TaskStatus.succeeded,
        ).isBackgroundSource,
        isFalse,
      );
    });

    test('只有后台来源的成功记录可折叠', () {
      final foldable = recordWith(
        TaskRecordSource.dashboardRefresh,
        TaskStatus.succeeded,
      );
      expect(foldable.isFoldableBackground, isTrue);

      for (final source in <TaskRecordSource>[
        TaskRecordSource.dashboardRefresh,
        TaskRecordSource.autoBackup,
      ]) {
        for (final status in <TaskStatus>[
          TaskStatus.failed,
          TaskStatus.cancelled,
          TaskStatus.skipped,
          TaskStatus.running,
        ]) {
          expect(
            recordWith(source, status).isFoldableBackground,
            isFalse,
            reason: '${source.id}/${status.name} 必须留在主列表冒头',
          );
        }
      }
    });
  });
}
