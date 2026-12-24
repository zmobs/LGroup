import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/services/chat/chat_message_attention.dart';

ChatMessage _text({
  required String id,
  required String fromId,
  String text = '你好',
  String? topicId,
  ChatMessageKind kind = ChatMessageKind.text,
}) {
  return ChatMessage(
    id: id,
    room: 'lobby',
    from: ChatMember(id: fromId, name: fromId),
    kind: kind,
    text: text,
    createdAt: DateTime.now(),
    topicId: topicId,
  );
}

void main() {
  late List<String> played;
  late List<(int, String)> flashed;
  late int stopped;
  late bool foreground;
  late ChatMessageAttention attention;

  setUp(() {
    played = <String>[];
    flashed = <(int, String)>[];
    stopped = 0;
    foreground = false;
    attention = ChatMessageAttention(
      playSound: (path, volume) async => played.add(path),
      flashTray: (count, preview) => flashed.add((count, preview)),
      stopTrayFlash: () => stopped += 1,
      isForeground: () => foreground,
      initialPreferences: const ChatNotifyPreferences(
        soundPath: 'C:/sounds/chat.wav',
      ),
      coalesceWindow: const Duration(milliseconds: 200),
    );
  });

  Future<void> flush() =>
      Future<void>.delayed(const Duration(milliseconds: 260));

  test('别人发来的消息：合并一次提示音，后台时闪托盘', () async {
    attention.handleIncoming(_text(id: 'm1', fromId: 't2', text: '在吗'), 'self');
    attention.handleIncoming(
      _text(id: 'm2', fromId: 't2', text: '看下这个'),
      'self',
    );
    await flush();

    expect(played, hasLength(1), reason: '窗口内的多条消息只播一次音');
    expect(flashed, hasLength(1));
    expect(flashed.single.$1, 2, reason: '累计条数');
    expect(flashed.single.$2, '看下这个');
  });

  test('自己发的、系统消息都不提醒', () async {
    attention.handleIncoming(_text(id: 'm1', fromId: 'self'), 'self');
    attention.handleIncoming(
      _text(id: 'm2', fromId: 't2', kind: ChatMessageKind.system),
      'self',
    );
    await flush();

    expect(played, isEmpty);
    expect(flashed, isEmpty);
  });

  test('正在看的会话不打扰：窗口前台且停在同一条会话', () async {
    foreground = true;
    attention.registerVisible(key: 'page-a', active: true, topicId: 'topic_1');

    attention.handleIncoming(
      _text(id: 'm1', fromId: 't2', topicId: 'topic_1'),
      'self',
    );
    await flush();
    expect(played, isEmpty);

    // 同一条会话但窗口不在前台：照常提醒（声音 + 托盘）。
    foreground = false;
    attention.handleIncoming(
      _text(id: 'm2', fromId: 't2', topicId: 'topic_1'),
      'self',
    );
    await flush();
    expect(played, hasLength(1));
    expect(flashed, hasLength(1));
  });

  test('前台但看的是别的会话：只播提示音，不闪托盘', () async {
    foreground = true;
    attention.registerVisible(key: 'page-a', active: true, topicId: 'topic_1');

    attention.handleIncoming(
      _text(id: 'm1', fromId: 't2', topicId: 'topic_2'),
      'self',
    );
    await flush();

    expect(played, hasLength(1));
    expect(flashed, isEmpty);
  });

  test('关掉总开关后什么都不做', () async {
    await attention.savePreferences(
      ChatNotifyPreferences.defaults.copyWith(enabled: false),
    );
    attention.handleIncoming(_text(id: 'm1', fromId: 't2'), 'self');
    await flush();

    expect(played, isEmpty);
    expect(flashed, isEmpty);
  });

  test('注册可见会话时清掉托盘提示', () {
    foreground = true;
    attention.registerVisible(key: 'page-a', active: true, topicId: '');
    expect(stopped, 1);
  });
}
