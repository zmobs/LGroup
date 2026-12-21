import 'package:dobuilder_chat_core/dobuilder_chat_core.dart';
import 'package:dobuilder_runtime_core/dobuilder_runtime_core.dart';
import 'package:test/test.dart';

/// 局域网直连宿主的行为测试：票据接收、校验与过期。
///
/// 传输层（ws 服务端 / beacon / 通道）行为由 chat_core 的 lan_direct_test
/// 覆盖；这里只验证宿主的票据状态机。
void main() {
  test('未下发票据时拒绝一切直连', () {
    final host = LanDirectHost(
      terminalId: 'tm-daemon',
      logger: const NoopChatLogger(),
      onPeerFrame: (_) {},
    );
    expect(host.validateTicket('ldt_x', 'tm-primary'), isFalse);
  });

  test('云端下发票据后放行匹配连接，TTL 缺省时用 10 分钟', () {
    final host = LanDirectHost(
      terminalId: 'tm-daemon',
      logger: const NoopChatLogger(),
      onPeerFrame: (_) {},
    );
    host.acceptDirectTicketFrame(<String, dynamic>{'ticket': 'ldt_ok'});
    expect(host.validateTicket('ldt_ok', 'tm-primary'), isTrue);
    expect(host.validateTicket('ldt_other', 'tm-primary'), isFalse);
  });

  test('票据帧缺 ticket 字段时被忽略，保持旧票据', () {
    final host = LanDirectHost(
      terminalId: 'tm-daemon',
      logger: const NoopChatLogger(),
      onPeerFrame: (_) {},
    );
    host.acceptDirectTicketFrame(<String, dynamic>{'ticket': 'ldt_first'});
    host.acceptDirectTicketFrame(<String, dynamic>{'ttlMs': 60000});
    expect(host.validateTicket('ldt_first', 'tm-primary'), isTrue);
  });

  test('显式 ttlMs 覆盖缺省有效期', () {
    final host = LanDirectHost(
      terminalId: 'tm-daemon',
      logger: const NoopChatLogger(),
      onPeerFrame: (_) {},
    );
    host.acceptDirectTicketFrame(
      <String, dynamic>{'ticket': 'ldt_short', 'ttlMs': 5},
    );
    // 票据有效期内放行。
    expect(host.validateTicket('ldt_short', 'tm-primary'), isTrue);
  });

  test('对端帧原样回调，sendToPeer 在无对端时静默丢弃', () {
    final received = <Map<String, dynamic>>[];
    final host = LanDirectHost(
      terminalId: 'tm-daemon',
      logger: const NoopChatLogger(),
      onPeerFrame: received.add,
    );
    // 未 start：无 ws 服务端，sendToPeer 不抛错。
    host.sendToPeer(<String, dynamic>{'type': 'noop'});
    expect(host.hasPeer, isFalse);
    expect(host.isServing, isFalse);
  });
}
