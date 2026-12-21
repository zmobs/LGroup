import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dobuilder_app_kit/models/agent_task_record.dart';
import 'package:dobuilder_app_kit/models/task_record.dart';

/// 主终端状态机必须真的用 `../core/task_core` 的契约。
///
/// 无头 worker 那一半（`AgentTaskFeed` 行字段）已迁到 dobuilder-agent-worker
/// 的 `test/task_contract_parity_test.dart`，契约本体仍是同一个 `task_core`。
void main() {
  test('主终端状态机与契约状态一一对应，展示文案同源', () {
    for (final status in TaskStatus.values) {
      expect(status.taskState.label, status.label);
      expect(status.taskState.id, isNotEmpty);
    }
    expect(
      TaskStatus.values.map((status) => status.taskState).toSet(),
      hasLength(TaskStatus.values.length),
      reason: '两个 TaskStatus 不能映射到同一个契约状态',
    );
    // 契约里的 timeout 目前只有无头端产生，主终端状态机没有对应取值。
    expect(
      TaskState.values.map((state) => state.id).toSet(),
      contains('timeout'),
    );
  });

  test('分身控制台：state id 优先，旧中文 status 仍可解析', () {
    final current = AgentTaskRecord.fromControlPlane(<String, dynamic>{
      'id': 'tsk_1',
      'kind': 'record',
      'state': 'timeout',
      'stateLabel': '超时',
      'sourceId': 'runtime.run',
      'detail': '超时了',
      'startedAt': '2026-12-14T10:00:00.000Z',
    });
    expect(current.status, AgentTaskStatus.timeout);
    expect(current.actionId, 'runtime.run');
    expect(current.note, '超时了');

    // 旧 daemon 只发中文标签时退回标签解析，不会把状态读成「排队中」。
    final legacy = AgentTaskRecord.fromControlPlane(<String, dynamic>{
      'id': 'tsk_2',
      'status': '已取消',
    });
    expect(legacy.status, AgentTaskStatus.canceled);
  });
}
