import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late HubDatabase db;
  late HubEventBus events;
  late HubDeviceStore store;
  var now = 1000;

  setUp(() {
    now = 1000;
    temp = Directory.systemTemp.createTempSync('hub_devices_');
    db = HubDatabase.open(HubPaths(temp.path).databaseFile);
    events = HubEventBus();
    store = HubDeviceStore(
      db,
      events: events,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
    );
  });

  tearDown(() async {
    await events.close();
    db.close();
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('设备名册增查改删与运行态投影（在线由 Link 派生，不写库）', () async {
    final emitted = <String>[];
    final sub = events.stream.listen((e) => emitted.add('${e['type']}'));
    addTearDown(sub.cancel);

    final device = store.upsertDevice(
      botId: 'bot_dev',
      terminalId: 'dev_1',
      name: '书房分身',
      slotId: 'slot_1',
      platform: 'linux',
      kind: 'satellite',
      version: '0.1.0',
      capabilities: const <String>['diary.list', 'reminder.create'],
      writeCapabilities: const <String>['reminder.create'],
      approvalMode: 'auto',
      allowWriteAuto: true,
      allowMediumAuto: true,
      runtimePolicy: <String, dynamic>{'jail': '/tmp/work'},
      dialogDefaultEngine: 'true',
      lastSeenAtMs: 900,
    );
    expect(device.botId, 'bot_dev');
    expect(device.terminalId, 'dev_1');
    expect(device.name, '书房分身');
    expect(device.capabilities, <String>['diary.list', 'reminder.create']);
    expect(device.writeCapabilities, <String>['reminder.create']);
    expect(device.approvalMode, 'auto');
    expect(device.allowWriteAuto, isTrue);
    expect(device.allowMediumAuto, isTrue);
    expect(device.runtimePolicy['jail'], '/tmp/work');
    expect(store.findByTerminalId('dev_1')!.botId, 'bot_dev');
    expect(store.listDevices(), hasLength(1));

    final offline = device.toStatusJson(
      online: false,
      transports: const <String>[],
    );
    expect(offline['online'], isFalse);
    expect(offline['ready'], isFalse);
    expect(offline['reasons'], contains('未连接主终端'));
    expect(offline['dialogDefaultEngineEnabled'], isTrue);
    final online = device.toStatusJson(
      online: true,
      transports: const <String>['lan'],
    );
    expect(online['online'], isTrue);
    expect(online['ready'], isTrue);
    expect(online['reasons'], isEmpty);
    expect(online['transports'], <String>['lan']);

    // 同 bot 更新字段保留 created_at；不存 online。
    now = 2000;
    final updated = store.upsertDevice(
      botId: 'bot_dev',
      terminalId: 'dev_1',
      name: '书房分身',
      capabilities: const <String>['diary.list'],
      approvalMode: 'bogus',
    );
    expect(updated.createdAtMs, 1000);
    expect(updated.capabilities, <String>['diary.list']);
    expect(updated.approvalMode, 'confirm');
    expect(updated.lastSeenAtMs, isNull);

    // 同名不同设备自动加后缀避免 UNIQUE 冲突。
    final second = store.upsertDevice(
      botId: 'bot_dev2',
      terminalId: 'dev_2',
      name: '书房分身',
    );
    expect(second.name, '书房分身 (dev_2)');

    store.touchLastSeen('bot_dev', atMs: 3000);
    expect(store.findByBotId('bot_dev')!.lastSeenAtMs, 3000);

    expect(store.removeDevice('bot_dev'), isTrue);
    expect(store.removeDevice('bot_dev'), isFalse);
    expect(store.listDevices().single.botId, 'bot_dev2');
    expect(
      emitted.where((type) => type == 'devices.updated').length,
      greaterThanOrEqualTo(4),
    );
  });

  test('syncFromPeer 用握手档案同步名册；非法参数拒绝', () async {
    final synced = store.syncFromPeer(
      peerId: 'dev_9',
      name: '客厅分身',
      platform: 'macos',
      kind: 'satellite',
      profile: <String, dynamic>{
        'botId': 'bot_living',
        'version': '0.2.0',
        'capabilities': <String>['diary.list', 'app.open'],
        'writeCapabilities': <String>['app.open'],
        'capabilitySpecs': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'diary.list', 'write': false},
        ],
        'apps': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'wechat', 'installed': true},
        ],
        'approvalMode': 'trust',
        'allowWriteAuto': true,
        'allowMediumAuto': false,
        'dialogDefaultEngine': '0',
        'runtimePolicy': <String, dynamic>{'maxConcurrent': 8},
      },
    );
    expect(synced, isNotNull);
    expect(synced!.botId, 'bot_living');
    expect(synced.terminalId, 'dev_9');
    expect(synced.name, '客厅分身');
    expect(synced.platform, 'macos');
    expect(synced.version, '0.2.0');
    expect(synced.capabilities, <String>['diary.list', 'app.open']);
    expect(synced.writeCapabilities, <String>['app.open']);
    expect(synced.capabilitySpecs, hasLength(1));
    expect(synced.apps, hasLength(1));
    expect(synced.approvalMode, 'trust');
    expect(synced.allowWriteAuto, isTrue);
    expect(synced.dialogDefaultEngine, '0');
    expect(synced.lastSeenAtMs, 1000);
    expect(
      synced.toStatusJson(
        online: true,
        transports: const <String>['lan'],
      )['dialogDefaultEngineEnabled'],
      isFalse,
    );

    expect(
      () => store.upsertDevice(botId: 'b', terminalId: '', name: 'x'),
      throwsArgumentError,
    );
    expect(
      store.syncFromPeer(
        peerId: ' ',
        name: '',
        platform: '',
        kind: '',
        profile: const <String, dynamic>{},
      ),
      isNull,
    );
  });
}
