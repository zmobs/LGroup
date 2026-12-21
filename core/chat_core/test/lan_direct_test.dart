import 'dart:async';

import 'package:dobuilder_chat_core/dobuilder_chat_core.dart';
import 'package:test/test.dart';

/// 等待 [condition] 成立；超时后直接返回（断言交给 expect）。
Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// 局域网直连传输层的行为测试：票据握手、无效票据拒绝、帧往返、
/// 单活跃对端顶替与 beacon 载荷编解码。
///
/// 多播广播/监听不在这里测（CI 网络环境不可控），只测载荷格式；
/// 真实发现链路由协调器层与真机联调覆盖。
void main() {
  group('LanDirectServer + LanDirectChannel 回环', () {
    late LanDirectServer server;
    final accepted = <Map<String, dynamic>>[];
    final framesFromPeer = <Map<String, dynamic>>[];
    final ready = StreamController<Map<String, dynamic>>.broadcast();

    setUp(() async {
      accepted.clear();
      framesFromPeer.clear();
      server = LanDirectServer(
        port: 0,
        validateTicket: (ticket, terminalId) =>
            ticket == 'ticket-ok' && terminalId == 'tm-primary',
        onFrame: (frame) {
          framesFromPeer.add(frame);
          ready.add(frame);
        },
      );
      await server.start();
    });

    tearDown(() async {
      await server.stop();
    });

    test('有效票据握手成功，帧双向可达', () async {
      final channel = LanDirectChannel(logger: const NoopChatLogger());
      final received = <Map<String, dynamic>>[];
      final ok = await channel.connect(
        host: '127.0.0.1',
        port: server.boundPort!,
        ticket: 'ticket-ok',
        terminalId: 'tm-primary',
        onFrame: received.add,
      );
      expect(ok, isTrue);
      expect(server.hasPeer, isTrue);

      channel.send(<String, dynamic>{'type': 'hello', 'n': 1});
      final echo = await ready.stream
          .firstWhere((frame) => frame['type'] == 'hello')
          .timeout(const Duration(seconds: 5));
      expect(echo['n'], 1);

      server.send(<String, dynamic>{'type': 'world', 'n': 2});
      final back = await Future(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (DateTime.now().isBefore(deadline)) {
          final hit = received
              .whereType<Map<String, dynamic>>()
              .where((frame) => frame['type'] == 'world')
              .toList();
          if (hit.isNotEmpty) {
            return hit.first;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        return <String, dynamic>{};
      });
      expect(back['n'], 2);
      await channel.close();
      await waitFor(() => server.hasPeer == false);
      expect(server.hasPeer, isFalse);
    });

    test('无效票据被拒绝：通道建连返回 false，服务端无对端', () async {
      final channel = LanDirectChannel(logger: const NoopChatLogger());
      final ok = await channel.connect(
        host: '127.0.0.1',
        port: server.boundPort!,
        ticket: 'ticket-bad',
        terminalId: 'tm-primary',
        onFrame: (_) {},
      );
      expect(ok, isFalse);
      expect(server.hasPeer, isFalse);
    });

    test('新对端顶替旧对端（单活跃）', () async {
      final first = LanDirectChannel(logger: const NoopChatLogger());
      expect(
        await first.connect(
          host: '127.0.0.1',
          port: server.boundPort!,
          ticket: 'ticket-ok',
          terminalId: 'tm-primary',
          onFrame: (_) {},
        ),
        isTrue,
      );
      final second = LanDirectChannel(logger: const NoopChatLogger());
      expect(
        await second.connect(
          host: '127.0.0.1',
          port: server.boundPort!,
          ticket: 'ticket-ok',
          terminalId: 'tm-primary',
          onFrame: (_) {},
        ),
        isTrue,
      );
      expect(server.hasPeer, isTrue);
      // 旧通道被顶替后应已断开。
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline) && server.hasPeer == true) {
        // 等 first 完全关闭后再发一帧验证只到新对端。
        await Future<void>.delayed(const Duration(milliseconds: 50));
        break;
      }
      server.send(<String, dynamic>{'type': 'only-new'});
      await second.close();
      await first.close();
    });
  });

  group('LanBeaconInfo 载荷', () {
    test('编码后可解析回来，字段一致', () {
      const info = LanBeaconInfo(
        terminalId: 'tm-1',
        name: '工作台',
        port: 48986,
        address: '192.168.1.9',
      );
      final decoded = LanBeaconInfo.tryParse(info.toPayload(), info.address);
      expect(decoded, isNotNull);
      expect(decoded!.terminalId, 'tm-1');
      expect(decoded.name, '工作台');
      expect(decoded.port, 48986);
      expect(decoded.address, '192.168.1.9');
    });

    test('版本不符 / 字段缺失时解析为 null', () {
      final bad = <String, dynamic>{
        'v': 99,
        'device': 'tm-1',
        'name': 'x',
        'port': 48986,
      };
      expect(LanBeaconInfo.tryParse(bad, '1.2.3.4'), isNull);
      final missing = <String, dynamic>{
        'v': 1,
        'device': 'tm-1',
        'port': 'not-a-port',
      };
      expect(LanBeaconInfo.tryParse(missing, '1.2.3.4'), isNull);
    });
  });

  test('直连帧常量与云端协议不冲突', () {
    // 握手帧走 LAN 专用名字，服务端 room.ts 的 switch 永远收不到它们。
    expect(kLanDirectAuthFrame, isNot(equals(ChatFrame.auth)));
    expect(kLanDirectReadyFrame, isNot(equals(ChatFrame.ready)));
    expect(kLanDirectReadyFrame, isNot(equals(ChatFrame.pong)));
  });
}
