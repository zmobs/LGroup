import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('automation_store_');
  });

  tearDown(() async {
    await tempDirectory.delete(recursive: true);
  });

  AutomationTask task({String id = 'check', bool enabled = true}) {
    return AutomationTask(
      id: id,
      name: '检测 $id',
      script: 'return 1;',
      httpHosts: <String>{'example.com'},
      notify: true,
      interval: const Duration(minutes: 15),
      enabled: enabled,
    );
  }

  test('保存后能读回任务定义与调度状态', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    final now = DateTime(2026, 1, 1, 10);
    await store.save(<AutomationTaskRecord>[
      AutomationTaskRecord(
        task: task(),
        lastRunAt: now,
        nextRunAt: now.add(const Duration(minutes: 15)),
      ),
      AutomationTaskRecord(task: task(id: 'off', enabled: false)),
    ]);

    expect(await store.file.exists(), isTrue);
    final loaded = await store.load();

    expect(loaded, hasLength(2));
    expect(loaded.first.task.id, 'check');
    expect(loaded.first.task.httpHosts, <String>{'example.com'});
    expect(loaded.first.task.notify, isTrue);
    expect(loaded.first.task.enabled, isTrue);
    expect(loaded.first.lastRunAt, now);
    expect(loaded.first.nextRunAt, now.add(const Duration(minutes: 15)));
    expect(loaded.last.task.enabled, isFalse);
    expect(loaded.last.nextRunAt, isNull);
  });

  test('文件损坏时按空列表处理', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    await store.file.parent.create(recursive: true);
    await store.file.writeAsString('{not json');

    expect(await store.load(), isEmpty);
  });

  test('跳过无效、重复和没有脚本的记录', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    await store.file.parent.create(recursive: true);
    await store.file.writeAsString(
      jsonEncode(<String, Object?>{
        'version': 1,
        'tasks': <Object?>[
          task().toJson(),
          task().toJson(),
          <String, Object?>{'id': 'empty', 'name': '无脚本', 'script': '  '},
          'not a map',
        ],
      }),
    );

    final loaded = await store.load();

    expect(loaded, hasLength(1));
    expect(loaded.single.task.id, 'check');
  });

  test('trigger 与 capabilities 落盘后往返一致', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    await store.save(<AutomationTaskRecord>[
      AutomationTaskRecord(
        task: AutomationTask(
          id: 'daily',
          name: '日记回顾',
          script: 'return 1;',
          trigger: DailyTimesTrigger(
            times: ['08:00', '20:00'],
            weekdays: [1, 5],
          ),
          capabilities: <TaskCapability>{
            TaskCapability.http,
            TaskCapability.storage,
            TaskCapability.tasks,
          },
        ),
      ),
    ]);

    final loaded = await store.load();

    expect(
      loaded.single.task.trigger,
      DailyTimesTrigger(times: ['08:00', '20:00'], weekdays: [1, 5]),
    );
    expect(loaded.single.task.capabilities, <TaskCapability>{
      TaskCapability.http,
      TaskCapability.storage,
      TaskCapability.tasks,
    });
    expect(loaded.single.task.notify, isFalse);
  });

  test('旧格式文件按旧语义读取', () async {
    final store = AutomationTaskStore(rootDirectory: tempDirectory);
    await store.file.parent.create(recursive: true);
    await store.file.writeAsString(
      jsonEncode(<String, Object?>{
        'version': 1,
        'tasks': <Object?>[
          <String, Object?>{
            'id': 'old',
            'name': '旧任务',
            'script': 'return 1;',
            'httpHosts': <String>['example.com'],
            'notify': true,
            'intervalMinutes': 45,
            'enabled': true,
          },
        ],
      }),
    );

    final loaded = await store.load();

    expect(
      loaded.single.task.trigger,
      const IntervalTrigger(Duration(minutes: 45)),
    );
    expect(loaded.single.task.notify, isTrue);
    expect(loaded.single.task.capabilities, <TaskCapability>{
      TaskCapability.http,
      TaskCapability.storage,
      TaskCapability.notify,
    });
  });

  test('新文件仍写旧字段供降级读取', () {
    expect(task().toJson()['intervalMinutes'], 15);
    expect(task().toJson()['notify'], isTrue);
    final daily = AutomationTask(
      id: 'd',
      name: '每天',
      script: 'return 1;',
      trigger: DailyTimesTrigger(times: ['08:00']),
    );
    expect(daily.toJson()['intervalMinutes'], 1440);
  });
}
