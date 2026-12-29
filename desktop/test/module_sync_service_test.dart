import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/modules/dashboard/application/dashboard_service.dart';
import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_panel.dart';
import 'package:lgroup_app_kit/modules/task/scheduler/task_scheduler.dart';
import 'package:lgroup_app_kit/services/module_sync/module_sync_service.dart';
import 'package:lgroup_module_core/lgroup_module_core.dart'
    show DashboardPanelPrefs, DashboardPanelStore, ModuleSyncClient;
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart' as core;
import 'package:flutter/material.dart' show Icons;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('module_sync_');
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  Directory rootFor(String accountId) =>
      core.moduleDataRoot(dataDirectory, accountId: accountId);

  ModuleSyncService buildService(
    http.Client client, {
    String? accountId = 'usr_1',
    DashboardService? dashboard,
  }) {
    return ModuleSyncService(
      dataDirectory: dataDirectory,
      clock: () => DateTime(2026, 12, 19, 8),
      client: ModuleSyncClient(client: client),
      dashboard: dashboard,
      authProvider: () async => accountId == null
          ? null
          : ModuleSyncAuth(
              serverUrl: 'https://example.test',
              accessToken: 'token',
              accountId: accountId,
              deviceId: 'dev_local',
            ),
    );
  }

  core.Reminder reminder(String id, String title) => core.Reminder(
    id: id,
    title: title,
    kind: core.ReminderKind.timer,
    source: 'manual',
    severity: core.ReminderSeverity.info,
    scheduledAt: DateTime(2026, 12, 20, 9),
    createdAt: DateTime(2026, 12, 19, 8),
  );

  core.Reminder conditionReminder(String id) => core.Reminder(
    id: id,
    title: '条件提醒：disk.free',
    kind: core.ReminderKind.condition,
    source: 'condition',
    severity: core.ReminderSeverity.info,
    scheduledAt: DateTime(2026, 12, 19, 8),
    createdAt: DateTime(2026, 12, 19, 8),
    condition: const core.ReminderCondition(
      panelId: 'disk',
      metricId: 'disk.free',
      comparator: core.ReminderComparator.lt,
      threshold: 10,
    ),
  );

  http.Response jsonResponse(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );

  test('定时拉取注册到任务模块调度器，20 分钟一次，dispose 注销', () async {
    final scheduler = TaskScheduler(clock: () => DateTime(2026, 12, 19, 8));
    final service = ModuleSyncService(
      dataDirectory: dataDirectory,
      authProvider: () async => null,
      scheduler: scheduler,
    );
    service.start();
    final job = scheduler.jobs.single;
    expect(job.id, 'module_sync:pull');
    expect(job.owner, 'module_sync');
    expect(job.schedule.interval, const Duration(minutes: 20));
    expect(job.record, isFalse);
    service.dispose();
    expect(scheduler.jobs, isEmpty);
    scheduler.dispose();
  });

  test('未登录不发任何同步请求', () async {
    var calls = 0;
    final service = buildService(
      MockClient((request) async {
        calls++;
        return jsonResponse({'revision': 1, 'records': []});
      }),
      accountId: null,
    );
    await service.syncNow();
    expect(calls, 0);
    service.dispose();
  });

  test('首次同步：本地提醒与规则推给服务端，账本落盘，重复同步不产生请求', () async {
    final root = rootFor('usr_1');
    await core.ReminderStore(
      File(p.join(root.path, 'reminders', 'reminders.json')),
    ).mutate(
      (items) => items
        ..add(reminder('r1', '写日记'))
        ..add(conditionReminder('a1')),
    );

    final pushed = <String, List<Map<String, dynamic>>>{};
    final service = buildService(
      MockClient((request) async {
        final module = request.url.pathSegments[2];
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        pushed[module] = [
          for (final item in body['changes'] as List)
            Map<String, dynamic>.from(item as Map),
        ];
        return jsonResponse({
          'module': module,
          'revision': 1,
          'records': body['changes'],
        });
      }),
    );

    await service.syncNow();
    expect(pushed.keys, containsAll(['reminders', 'dashboard_panels']));
    expect(pushed.keys, isNot(contains('attention_rules')));
    final pushedReminders = <String, Map<String, dynamic>>{
      for (final item in pushed['reminders']!) item['id'] as String: item,
    };
    expect(pushedReminders.keys, containsAll(['r1', 'a1']));
    expect(pushedReminders['r1']!['deleted'], false);
    expect(
      (pushedReminders['a1']!['data'] as Map<String, dynamic>)['kind'],
      'condition',
    );

    final ledgerFile = File(p.join(root.path, 'sync', 'reminders.json'));
    expect(await ledgerFile.exists(), isTrue);
    final ledger = core.moduleDataRoot(
      dataDirectory,
      accountId: 'usr_1',
    ); // 仅用于确认目录存在
    expect(await ledger.exists(), isTrue);

    // 没有本地变更时，非 pull 同步直接返回，不再发请求。
    final second = buildService(
      MockClient((request) async {
        throw StateError('不应发出请求：${request.url}');
      }),
    );
    await second.syncNow(pull: false);
    service.dispose();
    second.dispose();
  });

  test('拉取远端：新增提醒与规则写入本地文件', () async {
    final service = buildService(
      MockClient((request) async {
        final module = request.url.pathSegments[2];
        if (module == 'reminders') {
          return jsonResponse({
            'module': module,
            'revision': 7,
            'records': [
              {
                'id': 'r_remote',
                'updatedAt': 500,
                'deviceId': 'dev_other',
                'deleted': false,
                'data': reminder('r_remote', '远端提醒').toJson(),
                'rev': 4,
              },
              {
                'id': 'a_remote',
                'updatedAt': 600,
                'deviceId': 'dev_other',
                'deleted': false,
                'data': conditionReminder('a_remote').toJson(),
                'rev': 7,
              },
            ],
          });
        }
        return jsonResponse({'module': module, 'revision': 1, 'records': []});
      }),
    );

    await service.syncNow();
    final root = rootFor('usr_1');
    final reminders = await core.ReminderStore(
      File(p.join(root.path, 'reminders', 'reminders.json')),
    ).load();
    expect(
      reminders.map((item) => item.id),
      containsAll(['r_remote', 'a_remote']),
    );
    final condition = reminders.firstWhere((item) => item.id == 'a_remote');
    expect(condition.kind, core.ReminderKind.condition);
    expect(condition.condition?.metricId, 'disk.free');
    service.dispose();
  });

  test('本地删除提醒：以墓碑形式推送', () async {
    final root = rootFor('usr_1');
    final reminderFile = File(p.join(root.path, 'reminders', 'reminders.json'));
    await core.ReminderStore(reminderFile)
        .mutate((items) => items.add(reminder('r1', '写日记')));

    final pushedChanges = <Map<String, dynamic>>[];
    final service = buildService(
      MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final module = request.url.pathSegments[2];
        if (module == 'reminders') {
          pushedChanges.addAll([
            for (final item in body['changes'] as List)
              Map<String, dynamic>.from(item as Map),
          ]);
        }
        return jsonResponse({
          'module': module,
          'revision': 1,
          'records': body['changes'],
        });
      }),
    );
    await service.syncNow();

    await core.ReminderStore(reminderFile).mutate((items) => items.clear());
    await service.syncNow(pull: false);
    final tombstone = pushedChanges.lastWhere((item) => item['id'] == 'r1');
    expect(tombstone['deleted'], true);

    final reminders = await core.ReminderStore(reminderFile).load();
    expect(reminders, isEmpty);
    service.dispose();
  });

  test('面板配置：本地顶部选择推送为 home_panels 记录', () async {
    final root = rootFor('usr_1');
    await DashboardPanelStore(root)
        .save(const DashboardPanelPrefs(homePanelIds: ['disk', 'tasks']));
    final pushedPanels = <Map<String, dynamic>>[];
    final service = buildService(
      MockClient((request) async {
        final module = request.url.pathSegments[2];
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (module == 'dashboard_panels') {
          pushedPanels.addAll([
            for (final item in body['changes'] as List)
              Map<String, dynamic>.from(item as Map),
          ]);
        }
        return jsonResponse({
          'module': module,
          'revision': 1,
          'records': body['changes'],
        });
      }),
    );

    await service.syncNow();
    expect(pushedPanels.single['id'], 'home_panels');
    expect((pushedPanels.single['data'] as Map)['homePanelIds'], [
      'disk',
      'tasks',
    ]);
    service.dispose();
  });

  test('面板配置：拉取远端选择写盘后通知大盘服务刷新', () async {
    final root = rootFor('usr_1');
    final dashboard = DashboardService(
      config: AppConfig(rootDirectory: dataDirectory),
      panelStore: DashboardPanelStore(root),
      panels: [
        DashboardPanel(
          id: 'a',
          title: 'a',
          description: 'a',
          icon: Icons.circle_outlined,
        ),
        DashboardPanel(
          id: 'b',
          title: 'b',
          description: 'b',
          icon: Icons.circle_outlined,
        ),
      ],
      scheduler: TaskScheduler(),
    );
    await dashboard.load();
    expect(dashboard.homePanelIds, ['a', 'b']);

    final service = buildService(
      MockClient((request) async {
        final module = request.url.pathSegments[2];
        return jsonResponse({
          'module': module,
          'revision': module == 'dashboard_panels' ? 3 : 0,
          'records': module == 'dashboard_panels'
              ? [
                  {
                    'id': 'home_panels',
                    'updatedAt': 9000,
                    'deviceId': 'dev_other',
                    'deleted': false,
                    'data': {
                      'homePanelIds': ['remote_only', 'b'],
                    },
                    'rev': 3,
                  },
                ]
              : const [],
        });
      }),
      dashboard: dashboard,
    );

    await service.syncNow();
    expect((await DashboardPanelStore(root).load())?.homePanelIds, [
      'remote_only',
      'b',
    ]);
    expect(dashboard.homePanelIds, ['b']);
    service.dispose();
  });
}
