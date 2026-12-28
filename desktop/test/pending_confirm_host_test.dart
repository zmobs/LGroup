import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/chat/pending_confirm_source.dart';
import 'package:lgroup_app_kit/widgets/pending_confirm_host.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';

class _FakeConfirmSource extends ChangeNotifier
    implements PendingConfirmSource {
  List<ChatMessage> confirms = <ChatMessage>[];
  final List<(String, bool)> responses = <(String, bool)>[];
  bool owner = true;
  bool connected = true;

  @override
  List<ChatMessage> get pendingConfirms => confirms;

  @override
  bool get isConnected => connected;

  @override
  bool get isServerOwner => owner;

  @override
  void respondBotConfirm({required String confirmId, required bool approved}) {
    responses.add((confirmId, approved));
  }
}

ChatMessage _confirmMessage(String id, {bool approval = true}) {
  return ChatMessage.tryParse(<String, dynamic>{
    'id': id,
    'room': 'lobby',
    'from': <String, dynamic>{
      'id': 'bot_1',
      'name': '代理',
      'avatar': '',
      'isBot': true,
    },
    'kind': 'confirm',
    'text': '用户 请求重启服务：设备一',
    'createdAt': DateTime.now().millisecondsSinceEpoch,
    'confirm': <String, dynamic>{
      'status': 'pending',
      'actionLabel': '重启服务',
      'target': '设备一',
      'requesterName': '用户',
      'botId': 'bot_1',
      'taskId': 'task_1',
      'expiresAt': DateTime.now()
          .add(const Duration(minutes: 10))
          .millisecondsSinceEpoch,
      if (approval) 'approval': true,
    },
  })!;
}

void main() {
  testWidgets('离线补发的待确认卡弹出阻塞确认框，批准后回传表态', (tester) async {
    final source = _FakeConfirmSource();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PendingConfirmHost(controller: source)),
      ),
    );
    await tester.pump();

    source.confirms = <ChatMessage>[_confirmMessage('cf_1')];
    source.notifyListeners();
    await tester.pumpAndSettle();

    expect(find.text('主终端待确认'), findsOneWidget);
    expect(find.text('用户 请求执行本机操作'), findsOneWidget);
    expect(find.text('重启服务'), findsOneWidget);

    await tester.tap(find.text('批准'));
    await tester.pumpAndSettle();

    expect(source.responses, <(String, bool)>[('cf_1', true)]);
    expect(find.text('主终端待确认'), findsNothing);
  });

  testWidgets('非主终端不弹派发前审批卡', (tester) async {
    final source = _FakeConfirmSource()..owner = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PendingConfirmHost(controller: source)),
      ),
    );
    await tester.pump();

    source.confirms = <ChatMessage>[_confirmMessage('cf_1')];
    source.notifyListeners();
    await tester.pumpAndSettle();

    expect(find.text('主终端待确认'), findsNothing);
    expect(source.responses, isEmpty);
  });
}
