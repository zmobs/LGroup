import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:dobuilder_app_kit/services/chat/bot_capabilities.dart';
import 'package:dobuilder_app_kit/services/chat/bot_capability_settings.dart';
import 'package:dobuilder_app_kit/services/device_task_registry.dart';
import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:dobuilder_runtime_core/dobuilder_runtime_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 主终端 → `runtime_core` 的能力注册护栏。
///
/// 桌面主终端不再自己拼一份 spec：`BotCapabilities.toRuntimeCapabilities` 投影成
/// `AgentCapability` 后由内核统一上报与分发。这里守住两件事：
/// 1. 上报的 spec 与 `capability_core` 的共享定义（daemon 同一份）逐字段一致；
/// 2. 分发确实经过内核的双重白名单，执行器仍是本机实现。
/// 两端都有执行器的共享能力（见 `shared_capability_specs.dart` 顶部分组说明）。
const Set<String> _bothSidesIds = <String>{
  'device.info',
  'logs.tail',
  'system.power',
  'system.open_url',
  'system.metrics',
  'device.runtime.status',
  'project.list',
  'git.status',
  'tasks.list',
  'reminder.create',
};

void main() {
  late Directory dataDirectory;
  late TaskCenterService taskCenter;
  late BotCapabilities capabilities;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_runtime_');
    taskCenter = TaskCenterService(storageDirectory: dataDirectory);
    await taskCenter.load();
    // 共享能力里 system.power / system.open_url / reminder.create 这类写操作默认
    // 关闭（要用户显式打开）；parity 比的是「打开后报的 spec」，所以先全部启用。
    final settings = BotCapabilitySettings();
    for (final id in kSharedCapabilitySpecs.keys) {
      await settings.setEnabled(id, true);
    }
    capabilities = BotCapabilities(
      dataDirectory: dataDirectory,
      capabilitySettings: settings,
      taskCenter: taskCenter,
      taskRegistry: DeviceTaskRegistry(taskCenter: taskCenter),
      notifier: (_) {},
    );
  });

  tearDown(() async {
    await taskCenter.idle;
    await dataDirectory.delete(recursive: true);
  });

  AgentCapabilities runtime() => AgentCapabilities(
    feed: AgentTaskFeed(),
    capabilities: capabilities.toRuntimeCapabilities(),
  );

  test('主终端上报的共享能力 spec 与 daemon 用同一份定义', () {
    final reported = <String, Map<String, dynamic>>{
      for (final spec in runtime().specs) '${spec['id']}': spec,
    };
    for (final entry in kSharedCapabilitySpecs.entries) {
      final shared = entry.value;
      // 只比「两端都接」的子集：`system.clipboard.*` / `system.input` 只有 daemon
      // 有执行器；`notify` 是已知语义分叉（系统通知 vs 应用内通知）。
      if (!_bothSidesIds.contains(shared.id)) {
        continue;
      }
      final spec = reported[shared.id];
      expect(spec, isNotNull, reason: '主终端没有上报 ${shared.id}');
      expect(spec!['description'], shared.description, reason: shared.id);
      expect(spec['parameters'], shared.parameters, reason: shared.id);
      expect(spec['write'], shared.write, reason: shared.id);
      expect(
        spec['risk'],
        shared.sensitive ? 'sensitive' : 'standard',
        reason: shared.id,
      );
      expect(
        spec['platforms'],
        shared.platforms.toList()..sort(),
        reason: shared.id,
      );
    }
  });

  test('内核投影与设备档案上报的 id 集合一致', () {
    final runtimeCaps = runtime();
    expect(runtimeCaps.actionIds.toSet(), capabilities.actionIds.toSet());
    expect(
      runtimeCaps.writeActionIds.toSet(),
      capabilities.writeActionIds.toSet(),
    );
  });

  test('分发走内核白名单，执行器仍是本机实现', () async {
    final runtimeCaps = runtime();

    await expectLater(
      runtimeCaps.execute(
        'tasks.list',
        allowedCapabilities: const <String>{'device.info'},
      ),
      throwsA(
        isA<CapabilityException>().having(
          (error) => error.message,
          'message',
          contains('没有开放能力'),
        ),
      ),
    );

    final text = await runtimeCaps.execute(
      'tasks.list',
      args: const <String, dynamic>{'limit': 5},
      allowedCapabilities: const <String>{'tasks.list'},
    );
    final decoded = jsonDecode(text) as Map<String, dynamic>;
    expect(decoded['counts'], isA<Map<String, dynamic>>());
  });
}
