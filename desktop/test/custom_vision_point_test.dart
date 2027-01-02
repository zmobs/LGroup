import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/custom_vision_point_executor.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/custom_vision_point_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/vision_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/custom_vision_point.dart';
import 'package:lgroup_app_kit/modules/task/runtime/task_manager.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:lgroup_app_kit/services/automation/automation_engine.dart';
import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';

class _FakeEngine implements AutomationEngine {
  _FakeEngine(this.result);

  final AutomationRunResult result;
  bool disposed = false;

  @override
  Future<AutomationRunResult> run(String source, {Duration? timeout}) async {
    return result;
  }

  @override
  void dispose() => disposed = true;
}

CustomVisionPoint _point({String id = 'gold_price'}) {
  return CustomVisionPoint(
    id: id,
    title: '金价',
    description: '抓取金价',
    prompt: '每天抓取金价',
    script: 'return { metrics: { price: 620 } };',
    metrics: const <MetricDescriptor>[
      MetricDescriptor(id: 'price', label: '金价', unit: '元'),
    ],
    schedule: RecurrenceSchedule.interval(const Duration(minutes: 5)),
    allowedHosts: const <String>['api.example.com'],
    timeout: const Duration(seconds: 10),
  );
}

TaskManager _manager(Directory dir) {
  return TaskManager(storageDirectory: dir);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('custom_vision_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('模型返回的 JSON 生成自定义观测点定义', () async {
    final service = CustomVisionPointService(
      llmCompleter: (messages) async {
        expect(messages.first['content'], contains('allowedHosts'));
        return '```json\n${jsonEncode(<String, Object?>{
          'id': 'Stock Price',
          'title': '股票价格',
          'description': '抓取股票最新价',
          'scheduleSeconds': 120,
          'timeoutSeconds': 15,
          'allowedHosts': <String>['https://api.example.com/quote'],
          'metrics': <Object?>[
            <String, Object?>{
              'id': 'price',
              'label': '最新价',
              'kind': 'number',
              'role': 'gauge',
              'unit': '元',
              'polarity': 'neutral',
              'bands': <Object?>[
                <String, Object?>{'at': 100, 'severity': 'warning'},
              ],
            },
          ],
          'script': "const res = await app.http.get('https://api.example.com/quote');\n"
              'const data = JSON.parse(res.body);\n'
              'return { metrics: { price: data.price } };',
        })}\n```';
      },
      scriptChecker: (_) async => null,
    );

    final draft = await service.generate('抓取股票价格');
    final point = draft.point;
    expect(point.id, startsWith('stock_price'));
    expect(point.title, '股票价格');
    expect(point.schedule.interval, const Duration(seconds: 120));
    expect(point.timeout, const Duration(seconds: 15));
    expect(point.allowedHosts, <String>['api.example.com']);
    expect(point.metrics.single.id, 'price');
    expect(point.metrics.single.bands.single.at, 100);
    expect(point.toObservationPoint().id, 'custom.${point.id}');
  });

  test('模型返回非法 JSON 时给出明确错误', () async {
    final service = CustomVisionPointService(
      llmCompleter: (_) async => '没有 JSON',
      scriptChecker: (_) async => null,
    );
    expect(() => service.generate('随便'), throwsA(isA<CustomVisionException>()));
  });

  test('执行器运行脚本把指标转成快照，失败时抛出可展示错误', () async {
    final point = _point();
    final observationPoint = point.toObservationPoint();
    final engine = _FakeEngine(
      const AutomationRunResult(
        text: 'ok',
        value: <String, Object?>{
          'metrics': <String, Object?>{'price': 620},
        },
      ),
    );
    final executor = CustomVisionPointExecutor(
      point,
      engineFactory: (_) => engine,
    );
    final snapshot = await executor.fetch(observationPoint);
    expect(snapshot.pointId, observationPoint.id);
    expect(snapshot.freshness, Freshness.fresh);
    expect(snapshot.metrics['price']?.number, 620);
    expect(engine.disposed, isTrue);

    final failing = CustomVisionPointExecutor(
      point,
      engineFactory: (_) =>
          _FakeEngine(const AutomationRunResult(text: 'boom', isError: true)),
    );
    expect(
      () => failing.fetch(observationPoint),
      throwsA(
        isA<CustomVisionException>().having(
          (error) => error.message,
          'message',
          contains('boom'),
        ),
      ),
    );
  });

  test('保存后写入本地文件并注册进千里眼，删除后注销', () async {
    final taskManager = _manager(tempDir);
    addTearDown(() async {
      taskManager.dispose();
      await taskManager.idle;
    });
    final scheduler = TaskScheduler(taskManager: taskManager);
    addTearDown(scheduler.dispose);
    final vision = VisionService(
      scheduler: scheduler,
      taskManager: taskManager,
      cacheDirectory: tempDir,
    );
    final service = CustomVisionPointService(
      scriptChecker: (_) async => null,
      executorFactory: (point, observationPoint) => CustomVisionPointExecutor(
        point,
        engineFactory: (_) => _FakeEngine(
          const AutomationRunResult(
            text: 'ok',
            value: <String, Object?>{
              'metrics': <String, Object?>{'price': 620},
            },
          ),
        ),
      ),
    );

    await service.attach(vision: vision, dataDirectory: tempDir);
    expect(service.isAttached, isTrue);
    await service.savePoint(_point());
    await vision.waitForIdle();

    expect(vision.pointFor('custom.gold_price'), isNotNull);
    expect(service.points.single.id, 'gold_price');
    expect(service.points.single.script, contains('price'));
    final storeFile = File('${tempDir.path}/vision/custom_points.json');
    expect(await storeFile.exists(), isTrue);

    final reloaded = CustomVisionPointService(
      scriptChecker: (_) async => null,
      executorFactory: (point, observationPoint) => CustomVisionPointExecutor(
        point,
        engineFactory: (_) =>
            _FakeEngine(const AutomationRunResult(text: 'ok')),
      ),
    );
    await reloaded.attach(vision: vision, dataDirectory: tempDir);
    expect(reloaded.points.single.id, 'gold_price');

    await service.deletePoint('gold_price');
    expect(service.points, isEmpty);
    expect(vision.pointFor('custom.gold_price'), isNull);
  });
}
