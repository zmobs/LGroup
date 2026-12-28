import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

void main() {
  test('FakeHub 幂等追加消息并支持增量补拉', () {
    final hub = FakeHub();
    final seq1 = hub.appendMessage(
      id: 'msg_1',
      topicId: 'topic_a',
      senderId: 'ui',
      text: '你好',
    );
    final seqAgain = hub.appendMessage(id: 'msg_1', text: '重复');
    expect(seq1, 1);
    expect(seqAgain, 1);
    expect(hub.localSeq, 1);
    expect(hub.message('msg_1')!['text'], '你好');

    expect(hub.appendMessage(id: 'msg_2'), 2);
    expect(hub.appendMessage(id: 'msg_3'), 3);
    final page = hub.historyAfter(1, limit: 1);
    expect(page, hasLength(1));
    expect(page.first['id'], 'msg_2');
    expect(hub.historyAfter(0).map((m) => m['id']).toList(), <String>[
      'msg_1',
      'msg_2',
      'msg_3',
    ]);
    expect(() => hub.appendMessage(id: ''), throwsArgumentError);
  });

  test('FakePeer 发送消息进入 Hub 并广播/单播给已连接 peer', () {
    final hub = FakeHub();
    final a = hub.connectPeer('peer_a');
    final b = hub.connectPeer('peer_b');
    expect(hub.attachedPeers, <String>['peer_a', 'peer_b']);
    expect(a.isAttached, isTrue);

    a.send(<String, dynamic>{
      'type': 'message',
      'id': 'msg_9',
      'topicId': 'topic_a',
      'text': '来自 A',
    });
    expect(hub.received, hasLength(1));
    expect(hub.localSeq, 1);
    expect(hub.message('msg_9')!['text'], '来自 A');

    final frame = <String, dynamic>{'type': 'message_ack', 'id': 'msg_9'};
    hub.broadcast(frame);
    expect(a.received, hasLength(1));
    expect(b.received, hasLength(1));
    expect(hub.broadcasts, hasLength(1));

    expect(hub.sendTo('peer_a', <String, dynamic>{'type': 'ping'}), isTrue);
    expect(a.received, hasLength(2));
    expect(b.received, hasLength(1));

    b.detach();
    expect(b.isAttached, isFalse);
    expect(hub.attachedPeers, <String>['peer_a']);
    expect(hub.sendTo('peer_b', <String, dynamic>{'type': 'ping'}), isFalse);
    expect(
      () => b.send(<String, dynamic>{'type': 'message', 'id': 'm'}),
      throwsStateError,
    );
  });

  test('FakeHub.close 断开所有 peer 并忽略后续发送', () {
    final hub = FakeHub();
    final peer = hub.connectPeer('peer_a');
    hub.close();
    expect(hub.closed, isTrue);
    expect(peer.isAttached, isFalse);
    expect(hub.attachedPeers, isEmpty);
    expect(hub.sendTo('peer_a', <String, dynamic>{}), isFalse);
    hub.broadcast(<String, dynamic>{'type': 'x'});
    expect(hub.broadcasts, isEmpty);
    expect(() => hub.connectPeer('peer_b'), throwsStateError);
  });
}
