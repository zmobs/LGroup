import 'dart:io';

import 'package:dobuilder_app_kit/data/automation_task_storage_store.dart';
import 'package:dobuilder_app_kit/models/task_record.dart';
import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:dobuilder_app_kit/services/automation/automation_engine.dart';
import 'package:dobuilder_app_kit/services/automation/task_api.dart';
import 'package:dobuilder_app_kit/services/automation/task_runner.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/temp_dir.dart';

class _FakeEngine implements AutomationEngine {
  _FakeEngine(this.result, {this.error});

  final AutomationRunResult result;
  final Object? error;
  bool disposed = false;

  @override
  Future<AutomationRunResult> run(String source, {Duration? timeout}) async {
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return result;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

class _WriteStorageEngine implements AutomationEngine {
  _WriteStorageEngine(this.api);

  final TaskApiHost api;
  bool disposed = false;

  @override
  Future<AutomationRunResult> run(String source, {Duration? timeout}) async {
    await api.dispatch(<String, Object?>{
      'op': 'storage.set',
      'args': <String, Object?>{'key': 'last', 'value': '7'},
    });
    return const AutomationRunResult(text: '7');
  }

  @override
  void dispose() {
    disposed = true;
  }
}

class _ReadStorageEngine implements AutomationEngine {
  _ReadStorageEngine(this.api);

  final TaskApiHost api;
  bool disposed = false;

  @override
  Future<AutomationRunResult> run(String source, {Duration? timeout}) async {
    final value = await api.dispatch(<String, Object?>{
      'op': 'storage.get',
      'args': <String, Object?>{'key': 'last'},
    });
    return AutomationRunResult(text: '$value', value: value);
  }

  @override
  void dispose() {
    disposed = true;
  }
}

void main() {
  late Directory tempDirectory;
  late TaskCenterService taskCenter;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('automation_runner_');
    taskCenter = TaskCenterService(storageDirectory: tempDirectory);
    await taskCenter.load();
  });

  tearDown(() async {
    await taskCenter.idle;
    await deleteTempDirectory(tempDirectory);
  });

  AutomationTask task({
    bool notify = false,
    String id = 'check_stock',
    Set<TaskCapability>? capabilities,
  }) {
    return AutomationTask(
      id: id,
      name: '检测库存',
      script: 'return 1;',
      httpHosts: <String>{'example.com'},
      notify: notify,
      capabilities: capabilities,
    );
  }

  AutomationTaskRunner runnerFor(
    _FakeEngine engine,
    void Function(TaskApiHost api) onApi, {
    Future<String> Function(String dateKey)? diaryContentReader,
  }) {
    return AutomationTaskRunner(
      taskCenter: taskCenter,
      httpClient: MockClient((_) async => http.Response('{}', 200)),
      storageStore: AutomationTaskStorageStore(rootDirectory: tempDirectory),
      diaryContentReader: diaryContentReader,
      engineFactory: (api) {
        onApi(api);
        return engine;
      },
    );
  }

  test('成功执行后写一条 automation 来源的成功记录并释放引擎', () async {
    late TaskApiHost captured;
    final engine = _FakeEngine(
      const AutomationRunResult(
        text: '库存 3',
        value: <String, Object?>{'stock': 3},
      ),
    );
    final runner = runnerFor(engine, (api) => captured = api);

    final result = await runner.run(task());

    expect(result.isError, isFalse);
    expect(result.text, '库存 3');
    expect(engine.disposed, isTrue);
    await taskCenter.idle;
    final record = taskCenter.records.single;
    expect(record.source, TaskRecordSource.automation);
    expect(record.status, TaskStatus.succeeded);
    expect(record.label, '检测库存');
    expect(record.detail, '库存 3');
    expect(captured.permissions.allows(TaskCapability.http), isTrue);
    expect(captured.permissions.allows(TaskCapability.storage), isTrue);
    expect(captured.permissions.allows(TaskCapability.notify), isFalse);
  });

  test('notify=true 时授予通知能力', () async {
    late TaskApiHost captured;
    final engine = _FakeEngine(const AutomationRunResult(text: 'ok'));
    final runner = runnerFor(engine, (api) => captured = api);

    await runner.run(task(notify: true));

    expect(captured.permissions.allows(TaskCapability.notify), isTrue);
  });

  test('按任务定义授予 diary 与 tasks 能力', () async {
    late TaskApiHost captured;
    final engine = _FakeEngine(const AutomationRunResult(text: 'ok'));
    final runner = runnerFor(engine, (api) => captured = api);

    await runner.run(
      task(
        capabilities: <TaskCapability>{
          TaskCapability.http,
          TaskCapability.storage,
          TaskCapability.diary,
          TaskCapability.tasks,
        },
      ),
    );

    expect(captured.permissions.allows(TaskCapability.diary), isTrue);
    expect(captured.permissions.allows(TaskCapability.tasks), isTrue);
    expect(captured.permissions.allows(TaskCapability.notify), isFalse);
  });

  test('tasks.list 从任务中心读取精简快照', () async {
    late TaskApiHost captured;
    final engine = _FakeEngine(const AutomationRunResult(text: 'ok'));
    final runner = runnerFor(engine, (api) => captured = api);
    final record = taskCenter.begin(
      source: TaskRecordSource.quickTool,
      label: '打包',
    );
    taskCenter.completeSuccess(record, detail: '产物 a.exe');

    await runner.run(
      task(
        capabilities: <TaskCapability>{
          TaskCapability.http,
          TaskCapability.storage,
          TaskCapability.tasks,
        },
      ),
    );

    final result = await captured.dispatch(<String, Object?>{
      'op': 'tasks.list',
      'args': <String, Object?>{'limit': 10},
    });
    final list = result as List<Object?>;
    // 新→旧：本次 automation 记录在前，测试预置的 quickTool 记录在后。
    expect(list.length, 2);
    final first = list.first as Map<String, Object?>;
    expect(first['label'], '检测库存');
    // 脚本判断读稳定 state；中文 status 只为兼容旧脚本保留。
    expect(first['state'], 'succeeded');
    expect(first['status'], '成功');
    final second = list.last as Map<String, Object?>;
    expect(second['label'], '打包');
    expect(second['detail'], '产物 a.exe');
    expect(second.containsKey('artifactPath'), isFalse);
  });

  test('diary.read 走注入的日记数据源', () async {
    late TaskApiHost captured;
    final engine = _FakeEngine(const AutomationRunResult(text: 'ok'));
    final runner = runnerFor(
      engine,
      (api) => captured = api,
      diaryContentReader: (dateKey) async => 'day:$dateKey',
    );

    await runner.run(
      task(
        capabilities: <TaskCapability>{
          TaskCapability.http,
          TaskCapability.storage,
          TaskCapability.diary,
        },
      ),
    );

    final result = await captured.dispatch(<String, Object?>{
      'op': 'diary.read',
      'args': <String, Object?>{'from': '2026-01-01', 'to': '2026-01-01'},
    });
    final map = result as Map<String, Object?>;
    expect(map['days'], <Map<String, Object?>>[
      <String, Object?>{'date': '2026-01-01', 'content': 'day:2026-01-01'},
    ]);
  });

  test('不同任务默认使用独立的 storage 命名空间', () async {
    final apis = <TaskApiHost>[];
    final runner = AutomationTaskRunner(
      taskCenter: taskCenter,
      httpClient: MockClient((_) async => http.Response('{}', 200)),
      storageStore: AutomationTaskStorageStore(rootDirectory: tempDirectory),
      engineFactory: (api) {
        apis.add(api);
        return _FakeEngine(const AutomationRunResult(text: 'ok'));
      },
    );

    await runner.run(task(id: 'first'));
    await runner.run(task(id: 'second'));
    await apis[0].dispatch(<String, Object?>{
      'op': 'storage.set',
      'args': <String, Object?>{'key': 'last', 'value': 'first'},
    });
    await apis[1].dispatch(<String, Object?>{
      'op': 'storage.set',
      'args': <String, Object?>{'key': 'last', 'value': 'second'},
    });

    expect(apis[0].storage['last'], 'first');
    expect(apis[1].storage['last'], 'second');
  });

  test('app.storage 跨执行持久化到任务文件', () async {
    final store = AutomationTaskStorageStore(rootDirectory: tempDirectory);
    final writer = AutomationTaskRunner(
      taskCenter: taskCenter,
      httpClient: MockClient((_) async => http.Response('{}', 200)),
      storageStore: store,
      engineFactory: _WriteStorageEngine.new,
    );
    await writer.run(task());
    await store.idle;
    expect(await store.fileFor('check_stock').exists(), isTrue);

    final reader = AutomationTaskRunner(
      taskCenter: taskCenter,
      httpClient: MockClient((_) async => http.Response('{}', 200)),
      storageStore: store,
      engineFactory: _ReadStorageEngine.new,
    );
    final result = await reader.run(task());

    expect(result.text, '7');
    expect(result.value, '7');
  });

  test('脚本返回错误结果时记录失败', () async {
    final engine = _FakeEngine(
      const AutomationRunResult(text: 'SyntaxError: bad', isError: true),
    );
    final runner = runnerFor(engine, (_) {});

    final result = await runner.run(task());

    expect(result.isError, isTrue);
    await taskCenter.idle;
    final record = taskCenter.records.single;
    expect(record.status, TaskStatus.failed);
    expect(record.detail, 'SyntaxError: bad');
  });

  test('引擎抛异常时记录失败并重新抛出', () async {
    final engine = _FakeEngine(
      const AutomationRunResult(text: 'unused'),
      error: StateError('boom'),
    );
    final runner = runnerFor(engine, (_) {});

    await expectLater(runner.run(task()), throwsStateError);
    expect(engine.disposed, isTrue);
    await taskCenter.idle;
    final record = taskCenter.records.single;
    expect(record.status, TaskStatus.failed);
    expect(record.detail, contains('boom'));
  });
}
