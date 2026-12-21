import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:test/test.dart';

void main() {
  late RunRegistry registry;

  setUp(() => registry = RunRegistry());

  test('取消已登记且可中断的运行：调用回调一次，返回 accepted', () async {
    var calls = 0;
    registry.register(
      'run_1',
      recordId: 'task_1',
      definitionId: 'tool_1',
      source: 'quickTool',
      cancel: () async => calls++,
    );

    expect(registry.canCancel('run_1'), isTrue);
    final result = await registry.cancel(runId: 'run_1');
    expect(result.status, RunCancelStatus.accepted);
    expect(result.runId, 'run_1');
    expect(result.recordId, 'task_1');
    expect(calls, 1);

    // 已请求停止：不再重复调用回调，快照也不再显示可取消。
    expect(registry.canCancel('run_1'), isFalse);
    final again = await registry.cancel(runId: 'run_1');
    expect(again.status, RunCancelStatus.accepted);
    expect(calls, 1);
  });

  test('找不到 / 不支持中断的运行分别返回 notFound / notCancelable', () async {
    final missing = await registry.cancel(runId: 'nope');
    expect(missing.status, RunCancelStatus.notFound);
    expect(missing.message, contains('未找到本机可取消的运行'));

    registry.register('run_2', recordId: 'task_2');
    expect(registry.canCancel('run_2'), isFalse);
    final unsupported = await registry.cancel(runId: 'run_2');
    expect(unsupported.status, RunCancelStatus.notCancelable);
    expect(unsupported.message, contains('不支持中断'));
  });

  test('注销后查不到，避免已结束运行还能被取消', () async {
    registry.register('run_1', cancel: () async {});
    registry.unregister('run_1');
    expect(registry.canCancel('run_1'), isFalse);
    expect(
      (await registry.cancel(runId: 'run_1')).status,
      RunCancelStatus.notFound,
    );
  });

  test('按任务定义查找：0 个 notFound，1 个 accepted，多个 ambiguous', () async {
    expect(
      (await registry.cancel(definitionId: 'task_x')).status,
      RunCancelStatus.notFound,
    );

    registry.register('run_1', definitionId: 'task_x', cancel: () async {});
    final single = await registry.cancel(definitionId: 'task_x');
    expect(single.status, RunCancelStatus.accepted);
    expect(single.runId, 'run_1');

    registry.register('run_2', definitionId: 'task_y', cancel: () async {});
    registry.register('run_3', definitionId: 'task_y', cancel: () async {});
    final ambiguous = await registry.cancel(definitionId: 'task_y');
    expect(ambiguous.status, RunCancelStatus.ambiguous);
    expect(ambiguous.message, contains('runId'));
  });

  test('中断回调抛错时不假装成功，允许重试', () async {
    var attempt = 0;
    registry.register(
      'run_1',
      cancel: () async {
        attempt++;
        if (attempt == 1) {
          throw StateError('kill failed');
        }
      },
    );
    final failed = await registry.cancel(runId: 'run_1');
    expect(failed.status, RunCancelStatus.notCancelable);
    expect(failed.message, contains('中断失败'));
    expect(registry.canCancel('run_1'), isTrue);

    final retried = await registry.cancel(runId: 'run_1');
    expect(retried.status, RunCancelStatus.accepted);
    expect(attempt, 2);
  });
}
