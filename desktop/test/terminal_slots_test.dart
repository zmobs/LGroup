import 'dart:convert';

import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/models/terminal_slot.dart';
import 'package:lgroup/screens/terminal_platforms_page.dart';
import 'package:lgroup_app_kit/services/chat/pairing_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 终端名额是白名单的唯一真源：模型解析错、接口动词错，
/// 都会让「只有名单里的设备能连」这条约束失效。这里把边界钉住。
void main() {
  const credentials = ChatCredentials(
    serverUrl: 'https://chat.test.dev',
    terminalId: 'term_primary',
    token: 'primary-token',
  );

  group('名额模型', () {
    test('解析服务端字段并推导状态', () {
      final slot = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_laptop',
        'room': 'lobby',
        'label': '笔记本',
        'platform': 'windows',
        'isPrimary': false,
        'terminalId': null,
        'online': false,
      });
      expect(slot, isNotNull);
      expect(slot!.id, 'slot_laptop');
      expect(slot.platformLabel, 'Windows');
      expect(slot.claimed, isFalse);
      expect(slot.canPair, isTrue);
    });

    test('已认领或已停用的名额不能再配对', () {
      final claimed = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_a',
        'terminalId': 'term_a',
      });
      expect(claimed!.claimed, isTrue);
      expect(claimed.canPair, isFalse);

      final revoked = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_b',
        'revokedAt': DateTime.now().millisecondsSinceEpoch,
      });
      expect(revoked!.canPair, isFalse);
    });

    test('缺少 id 的条目直接丢弃', () {
      expect(TerminalSlot.tryParse(<String, dynamic>{'label': '无名名额'}), isNull);
    });

    test('allowWriteAuto 缺省关，显式为 true 才开', () {
      final auto = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_auto',
        'approvalMode': 'auto',
        'allowWriteAuto': true,
        'allowMediumAuto': true,
      });
      expect(auto!.approvalMode, 'auto');
      expect(auto.allowWriteAuto, isTrue);
      expect(auto.allowMediumAuto, isTrue);

      final legacy = TerminalSlot.tryParse(<String, dynamic>{'id': 'slot_old'});
      expect(legacy!.allowWriteAuto, isFalse);
      expect(legacy.allowMediumAuto, isFalse);
    });

    test('extra 只收 string→string，缺失与脏数据降级为空', () {
      final slot = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_extra',
        'extra': <String, dynamic>{
          'rustdesk.id': '123456789',
          'app.empty': '',
          'bad.number': 42,
          'bad.null': null,
        },
      });
      expect(slot!.extra.length, 2);
      expect(slot.extraValue('rustdesk.id'), '123456789');
      expect(slot.extraValue('app.empty'), isEmpty);
      expect(slot.extraValue('not.exists'), isEmpty);

      final legacy = TerminalSlot.tryParse(<String, dynamic>{'id': 'slot_old'});
      expect(legacy!.extra, isEmpty);
      expect(legacy.extraValue('rustdesk.id'), isEmpty);

      final dirty = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_dirty',
        'extra': 'not a map',
      });
      expect(dirty!.extra, isEmpty);
    });

    test('解析 SSH 维护通道快照，旧服务端缺省为未知', () {
      final ready = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_ssh',
        'ip': '192.168.1.9',
        'ssh': <String, dynamic>{
          'status': 'ready',
          'user': 'mac',
          'port': 2222,
          'fingerprint': 'SHA256:abc',
          'note': '仅内网',
        },
      });
      expect(ready!.sshKnown, isTrue);
      expect(ready.sshReady, isTrue);
      expect(ready.sshUser, 'mac');
      expect(ready.sshPort, 2222);
      expect(ready.sshTarget, 'mac@192.168.1.9:2222');
      expect(ready.sshFingerprint, 'SHA256:abc');
      expect(ready.sshNote, '仅内网');

      final legacy = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_legacy',
        'ip': '192.168.1.10',
      });
      expect(legacy!.sshKnown, isFalse);
      expect(legacy.sshReady, isFalse);
      expect(legacy.sshPort, 22);
      expect(legacy.sshTarget, '用户未记录@192.168.1.10:22');
    });

    test('有效期内回读配对码，过期或已绑定时不认', () {
      final live = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_mac',
        'status': 'pairing',
        'pairingCode': '428137',
        'codeExpiresAt': DateTime.now()
            .add(const Duration(minutes: 3))
            .millisecondsSinceEpoch,
      });
      expect(live!.hasLiveCode, isTrue);
      expect(live.pairingCode, '428137');

      // 已过期的码不能当有效码展示（服务端也不该返回，双端兜底）。
      final expired = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_old',
        'status': 'pairing',
        'pairingCode': '428137',
        'codeExpiresAt': DateTime.now()
            .subtract(const Duration(seconds: 5))
            .millisecondsSinceEpoch,
      });
      expect(expired!.hasLiveCode, isFalse);

      // 已绑定 / 在线的名额没有码可言。
      final online = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_live',
        'terminalId': 'term_live',
        'status': 'online',
        'pairingCode': '428137',
      });
      expect(online!.hasLiveCode, isFalse);
    });

    test('已绑定但从未上线与「真掉线」区分开', () {
      // 配对时服务端建好了终端、设备却没存下凭据：terminalId 有、lastSeenAt 没有。
      final ghost = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_mac',
        'terminalId': 'term_mac',
        'status': 'offline',
      });
      expect(ghost!.isOffline, isTrue);
      expect(ghost.isBoundButNeverSeen, isTrue);
      // 已绑定就不能再「生成配对码」，只能解绑后重新配对。
      expect(ghost.canPair, isFalse);

      // 曾经上线过、现在掉线：不是幽灵绑定，等它自己连回来。
      final seen = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_box',
        'terminalId': 'term_box',
        'status': 'offline',
        'lastSeenAt': DateTime.now()
            .subtract(const Duration(hours: 2))
            .millisecondsSinceEpoch,
      });
      expect(seen!.isBoundButNeverSeen, isFalse);

      // 未接入的名额没有终端，也谈不上「从未上线」。
      final empty = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_empty',
        'status': 'unclaimed',
      });
      expect(empty!.isBoundButNeverSeen, isFalse);
    });

    test('空平台的主终端名额展示归到主终端平台，但写回值仍是空串', () {
      final slot = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_primary',
        'label': '这台电脑',
        'platform': '',
        'isPrimary': true,
        'terminalId': 'term_primary',
        'status': 'online',
      });
      expect(slot!.platform, isEmpty, reason: '原始值不能被兜底污染，否则改名写回会被服务端拒绝');
      // 展示口径：归组与标签都落到主终端平台，不再显示「未指定平台」。
      expect(slot.groupingPlatform, 'windows');
      expect(slot.groupingPlatformLabel, 'Windows');

      // 非空平台原样返回，空平台的普通分身名额也不冒领主终端平台。
      final satellite = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_mac',
        'platform': 'macos',
      });
      expect(satellite!.groupingPlatform, 'macos');
      final legacy = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_old',
        'platform': '',
      });
      expect(legacy!.groupingPlatform, isEmpty);
      expect(legacy.groupingPlatformLabel, '未指定平台');
    });

    test('用终端 id 认「本机」，不看平台', () {
      final slot = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_primary',
        'terminalId': 'term_primary',
        'status': 'online',
      });
      expect(slot!.boundToTerminal('term_primary'), isTrue);
      expect(slot.boundToTerminal('term_other'), isFalse);
      expect(slot.boundToTerminal(null), isFalse);
      expect(slot.boundToTerminal(''), isFalse);
    });

    test('服务端下发的 status 优先于本地推导', () {
      final slot = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_mac',
        'terminalId': 'term_mac',
        // 旧字段说在线、新状态说离线：以服务端状态为准，避免两套判定打架。
        'online': true,
        'status': 'offline',
      });
      expect(slot!.status, TerminalSlotStatus.offline);
      expect(slot.online, isFalse);
      expect(slot.statusLabel, '离线');
    });

    test('待认领状态带码的过期时间，旧服务端没有 status 时回退推导', () {
      final pairing = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_mac',
        'status': 'pairing',
        'codeExpiresAt': DateTime.now()
            .add(const Duration(seconds: 90))
            .millisecondsSinceEpoch,
      });
      expect(pairing!.isPairing, isTrue);
      expect(pairing.statusLabel, '待配对');
      expect(pairing.codeRemaining.inSeconds, greaterThan(0));
      // 待认领仍然可以重新生成码（旧码会被服务端作废）。
      expect(pairing.canPair, isTrue);

      final legacyOnline = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_old',
        'terminalId': 'term_old',
        'online': true,
      });
      expect(legacyOnline!.status, TerminalSlotStatus.online);

      final legacyEmpty = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_empty',
      });
      expect(legacyEmpty!.status, TerminalSlotStatus.unclaimed);
    });

    test('解析主机名 / IP / 版本，缺字段按「未知」展示', () {
      final slot = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_linux',
        'terminalId': 'term_linux',
        'status': 'online',
        'hostname': 'debian-box',
        'ip': '192.168.1.8',
        'remoteIp': '203.0.113.9',
        'version': '1.2.3',
      });
      expect(slot!.hostnameLabel, 'debian-box');
      expect(slot.addressLabel, '192.168.1.8');
      expect(slot.addressDetail, '本机 192.168.1.8 · 公网 203.0.113.9');
      expect(slot.version, '1.2.3');

      // 老服务端不下发这些字段：不能显示空串，也不能把地址猜成别的。
      final legacy = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_old',
        'terminalId': 'term_old',
        'status': 'online',
      });
      expect(legacy!.hostnameLabel, '主机名未知');
      expect(legacy.addressLabel, 'IP 未知');
      expect(legacy.addressDetail, '未知');

      // 只有服务器观测地址时，标成公网，别让人误以为是内网。
      final remoteOnly = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_remote',
        'terminalId': 'term_remote',
        'status': 'online',
        'remoteIp': '203.0.113.9',
      });
      expect(remoteOnly!.addressLabel, '203.0.113.9');
      expect(remoteOnly.addressDetail, '公网 203.0.113.9');
    });
  });

  group('终端平台实例归组', () {
    TerminalSlot slot(
      String id, {
      required String platform,
      String? terminalId,
      bool online = true,
      String label = '',
      String status = '',
    }) {
      return TerminalSlot.tryParse(<String, dynamic>{
        'id': id,
        'platform': platform,
        'terminalId': terminalId ?? 'term_$id',
        'status': status == '' ? (online ? 'online' : 'offline') : status,
        'label': label.isEmpty ? id : label,
      })!;
    }

    test('未接入 / 已停用的名额也进入平台归组，一台设备都不能从页面上消失', () {
      final grouped = groupInstancesByPlatform(<TerminalSlot>[
        slot('a', platform: 'linux', online: true, label: '云服务器'),
        slot('b', platform: 'linux', online: false, label: '备用机'),
        slot('c', platform: 'macos', online: true, label: 'Mac mini'),
        // 刚装好还没配对的那台：以前被过滤掉，用户只能去聊天室弹窗找它。
        TerminalSlot.tryParse(<String, dynamic>{
          'id': 'fresh',
          'platform': 'macos',
          'label': '新 Mac',
          'status': 'unclaimed',
        })!,
        // 待配对：已经签发码，等设备来认领。
        TerminalSlot.tryParse(<String, dynamic>{
          'id': 'waiting',
          'platform': 'macos',
          'label': '待认领机',
          'status': 'pairing',
          'codeExpiresAt': DateTime.now()
              .add(const Duration(minutes: 3))
              .millisecondsSinceEpoch,
        })!,
        slot('revoked', platform: 'linux', status: 'revoked'),
      ]);

      expect(grouped.keys.toSet(), <String>{'linux', 'macos'});
      // 在线在前，其次待配对 / 未接入，离线再次，已停用垫底。
      expect(grouped['linux']!.map((slot) => slot.label).toList(), <String>[
        '云服务器',
        '备用机',
        'revoked',
      ]);
      expect(grouped['macos']!.map((slot) => slot.label).toList(), <String>[
        'Mac mini',
        '待认领机',
        '新 Mac',
      ]);
    });

    test('目录外的平台单独成组，不能被静默丢掉', () {
      final grouped = groupInstancesByPlatform(<TerminalSlot>[
        slot('legacy', platform: 'freebsd'),
      ]);
      expect(grouped.keys, contains('freebsd'));
      expect(grouped['freebsd']!.single.id, 'legacy');
    });

    test('空平台的主终端归到主终端平台，不再单列「未指定平台」', () {
      final primary = TerminalSlot.tryParse(<String, dynamic>{
        'id': 'slot_primary',
        'label': '这台电脑',
        'platform': '',
        'isPrimary': true,
        'terminalId': 'term_primary',
        'status': 'online',
      })!;
      final grouped = groupInstancesByPlatform(<TerminalSlot>[primary]);
      expect(grouped.keys, <String>{'windows'});
      expect(grouped['windows']!.single.id, 'slot_primary');
      expect(grouped.containsKey(''), isFalse);
    });
  });

  group('名额接口', () {
    test('读取名额列表并带上主终端凭据', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'room': 'lobby',
            'slots': <dynamic>[
              <String, dynamic>{
                'id': 'slot_primary',
                'label': '主终端 PC',
                'isPrimary': true,
                'terminalId': 'term_primary',
                'online': true,
              },
              <String, dynamic>{
                'id': 'slot_debian',
                'label': '云服务器',
                'platform': 'linux',
                'terminalId': null,
                'online': false,
              },
            ],
            'limits': <String, int>{
              'satellites': 3,
              'used': 1,
              'remaining': 2,
              'primaries': 2,
              'primaryUsed': 1,
              'primaryRemaining': 1,
            },
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = PairingService(client: client);

      final page = await service.readSlotsPage(
        credentials: credentials,
        room: 'lobby',
      );
      final slots = page.slots;

      expect(slots.length, 2);
      expect(page.limits?.satellites, 3);
      expect(page.limits?.used, 1);
      expect(page.limits?.remaining, 2);
      expect(page.limits?.primaries, 2);
      expect(page.limits?.primaryUsed, 1);
      expect(page.limits?.primaryRemaining, 1);
      expect(slots.first.isPrimary, isTrue);
      expect(slots.last.canPair, isTrue);
      expect(
        captured.url.toString(),
        'https://chat.test.dev/api/terminals/slots?room=lobby',
      );
      expect(captured.headers['x-terminal-id'], 'term_primary');
      expect(captured.headers['x-terminal-token'], 'primary-token');
    });

    test('主终端不是 owner 时把服务端原因透出', () async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode(<String, String>{'error': '只有主终端能管理终端实例'}),
          403,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      );
      await expectLater(
        PairingService(client: client).readSlots(credentials: credentials),
        throwsA(
          isA<PairingException>().having(
            (error) => error.message,
            'message',
            contains('只有主终端能管理终端实例'),
          ),
        ),
      );
    });

    test('新增实例提交名称、平台与分身实现 extra', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode(<String, String>{
            'ok': 'true',
            'id': 'slot_new',
            'botId': 'bot_new',
          }),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final extra = <String, String>{
        'rustdesk.id': '123456789',
        'impl': 'official',
        'arch': 'x64',
      };
      final slot = await PairingService(client: client).createSlot(
        credentials: credentials,
        label: '云服务器',
        platform: 'linux',
        approvalMode: 'auto',
        allowWriteAuto: true,
        extra: extra,
      );
      expect(slot?.id, 'slot_new');
      expect(slot?.botId, 'bot_new');
      expect(slot?.allowWriteAuto, isTrue);
      expect(slot?.extra, isNot(same(extra)), reason: '返回值应是不可变副本');
      expect(slot?.extra['impl'], 'official');
      expect(slot?.extra['arch'], 'x64');
      expect(slot?.extra['rustdesk.id'], '123456789');
      expect(captured.method, 'POST');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['label'], '云服务器');
      expect(body['platform'], 'linux');
      expect(body['approvalMode'], 'auto');
      expect(body['allowWriteAuto'], isTrue);
      expect(body['extra'], extra);
      // 主终端只能由登录申领；新建实例不再提交 isPrimary。
      expect(body.containsKey('isPrimary'), isFalse);
    });

    test('修改名额时 extra 整体提交，省略时不带该字段', () async {
      final bodies = <Map<String, dynamic>>[];
      final client = MockClient((request) async {
        bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response(
          jsonEncode(<String, dynamic>{'ok': true}),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = PairingService(client: client);
      await service.updateSlot(
        credentials: credentials,
        slotId: 'slot_a',
        label: '笔记本',
        platform: 'windows',
        extra: <String, String>{'rustdesk.id': '987654321', 'app.note': '测试'},
      );
      await service.updateSlot(
        credentials: credentials,
        slotId: 'slot_a',
        label: '笔记本',
        platform: 'windows',
      );

      expect(bodies.first['extra'], <String, String>{
        'rustdesk.id': '987654321',
        'app.note': '测试',
      });
      expect(bodies.last.containsKey('extra'), isFalse);
    });

    test('删除名额用 DELETE，解绑 / 恢复 / 重新签发用 POST', () async {
      final methods = <String>[];
      final paths = <String>[];
      final client = MockClient((request) async {
        methods.add(request.method);
        paths.add(request.url.path);
        return http.Response(
          jsonEncode(<String, dynamic>{'ok': true, 'token': 'reissued-token'}),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = PairingService(client: client);
      await service.deleteSlot(credentials: credentials, slotId: 'slot_a');
      await service.unbindSlot(credentials: credentials, slotId: 'slot_b');
      await service.restoreSlot(credentials: credentials, slotId: 'slot_c');
      final token = await service.rotateSlot(
        credentials: credentials,
        slotId: 'slot_d',
      );
      expect(methods, <String>['DELETE', 'POST', 'POST', 'POST']);
      expect(paths[2], '/api/terminals/slots/slot_c/restore');
      expect(token, 'reissued-token');
    });
  });
}
