import 'dart:convert';

import 'package:lgroup_runtime_core/lgroup_runtime_core.dart';
import 'package:lgroup_task_core/lgroup_task_core.dart';
import 'package:test/test.dart';

final DateTime _fixedNow = DateTime.utc(2026, 12, 9, 10, 0, 0);

/// 宿主把构建标签注入进来；内核不再依赖 `AgentBuildInfo`。
const Map<String, Object?> _buildInfo = <String, Object?>{
  'version': '0.1.0+abc1234.20261218',
  'semanticVersion': '0.1.0',
};

AgentCapabilities _capabilities(AgentTaskFeed feed) {
  return AgentCapabilities(
    feed: feed,
    clock: () => _fixedNow,
    statusInfo: () => _buildInfo,
    metricsReader: () async => SystemMetrics(
      sampledAt: _fixedNow,
      cpuPercent: 12.5,
      memoryTotalBytes: 1000,
      memoryFreeBytes: 400,
    ),
  );
}

void main() {
  test('只上报只读能力，写能力为空', () {
    final capabilities = _capabilities(AgentTaskFeed());
    expect(
      capabilities.actionIds,
      containsAll(<String>[
        'device.tasks.list',
        'device.runtime.status',
        'device.metrics',
      ]),
    );
    expect(capabilities.writeActionIds, isEmpty);
    for (final spec in capabilities.specs) {
      expect(spec['write'], isFalse);
      expect(spec['parameters'], isA<Map<String, dynamic>>());
    }
  });

  test('双重白名单：本机支持且机器人声明过', () async {
    final capabilities = _capabilities(AgentTaskFeed());
    expect(
      () => capabilities.execute(
        'app.invoke',
        allowedCapabilities: const <String>{'app.invoke'},
      ),
      throwsA(
        isA<CapabilityException>().having(
          (error) => error.message,
          'message',
          contains('本机不支持'),
        ),
      ),
    );
    expect(
      () => capabilities.execute(
        'tasks.list',
        allowedCapabilities: const <String>{},
      ),
      throwsA(
        isA<CapabilityException>().having(
          (error) => error.message,
          'message',
          contains('没有开放能力'),
        ),
      ),
    );
  });

  test('tasks.list 返回与主力端同构的任务快照', () async {
    final feed = AgentTaskFeed(clock: () => _fixedNow);
    final task = AgentTask(
      taskId: 'tsk_1',
      botId: 'bot_1',
      actionId: 'tasks.list',
      instruction: '',
      requesterId: 'term_main',
      triggerMessageId: 'm_1',
      args: const <String, dynamic>{},
    );
    feed.record(task, state: TaskState.succeeded, note: '完成');
    final decoded = jsonDecode(
      await _capabilities(feed).execute(
        'tasks.list',
        args: const <String, dynamic>{'limit': 1},
        allowedCapabilities: const <String>{'tasks.list'},
      ),
    ) as Map<String, dynamic>;
    final counts = decoded['counts'] as Map<String, dynamic>;
    expect(counts['all'], 1);
    expect(counts['planned'], 0);
    final tasks = decoded['tasks'] as List<dynamic>;
    expect(tasks.length, 1);
    final row = tasks.first as Map<String, dynamic>;
    expect(row['id'], 'tsk_1');
    // CLI/脚本读稳定 id；中文只在 stateLabel，不参与判断。
    expect(row['state'], 'succeeded');
    expect(row['stateLabel'], '成功');
    expect(row['kind'], 'record');
    expect(row.containsKey('status'), isFalse);

    expect(
      () => _capabilities(feed).execute(
        'tasks.list',
        args: const <String, dynamic>{'limit': 'x'},
        allowedCapabilities: const <String>{'tasks.list'},
      ),
      throwsA(isA<CapabilityException>()),
    );
  });

  test('device.runtime.status 诚实报告无调度器', () async {
    final decoded = jsonDecode(
      await _capabilities(AgentTaskFeed()).execute(
        'device.runtime.status',
        allowedCapabilities: const <String>{'device.runtime.status'},
      ),
    ) as Map<String, dynamic>;
    expect(decoded['processRunning'], isTrue);
    expect(decoded['vaultUnlocked'], isFalse);
    final automation = decoded['automation'] as Map<String, dynamic>;
    expect(automation['initialized'], isFalse);
    final agent = decoded['agent'] as Map<String, dynamic>;
    expect(agent['capabilities'], contains('device.metrics'));
    // 版本标签随状态一起回：排查「这台设备是不是旧构建」不用登录设备。
    expect(agent['version'], _buildInfo['version']);
    expect(agent['semanticVersion'], _buildInfo['semanticVersion']);
  });

  test('未注入构建信息时不臆造版本字段', () async {
    final decoded = jsonDecode(
      await AgentCapabilities(
        feed: AgentTaskFeed(),
        clock: () => _fixedNow,
      ).execute(
        'device.runtime.status',
        allowedCapabilities: const <String>{'device.runtime.status'},
      ),
    ) as Map<String, dynamic>;
    final agent = decoded['agent'] as Map<String, dynamic>;
    expect(agent.containsKey('version'), isFalse);
  });

  test('交互过期监听可空注册，上下文默认允许为空', () {
    const context = AgentCapabilityContext();
    expect(context.registerInteractionExpiredListener, isNull);
    final expired = <String>[];
    final withListener = AgentCapabilityContext(
      registerInteractionExpiredListener: (listener) {
        listener('int_1');
      },
    );
    withListener.registerInteractionExpiredListener?.call(expired.add);
    expect(expired, <String>['int_1']);
  });

  test('system.metrics 使用注入的采样结果', () async {
    final decoded = jsonDecode(
      await _capabilities(AgentTaskFeed()).execute(
        'system.metrics',
        allowedCapabilities: const <String>{'system.metrics'},
      ),
    ) as Map<String, dynamic>;
    expect(decoded['cpuPercent'], 12.5);
    expect(decoded['memoryUsedBytes'], 600);
    expect(decoded['memoryPercent'], closeTo(60, 0.01));
    expect(decoded['sampledAt'], _fixedNow.toIso8601String());
  });
}
