import 'dart:io';

import 'package:dobuilder_chat_core/dobuilder_chat_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// 帧清单守卫：`ChatService` 的入站 switch 必须与 `ChatFrame.inbound` 一致。
///
/// 两处都是源码字符串，没法在运行时反射，所以这里直接读源码比对：
/// - `chat_protocol.dart` 的 `static const String name = 'value';` 建成员名 → 线上名；
/// - `chat_service.dart` 的 `case ChatFrame.name:` 收集实际分发项。
///
/// 任一边新增/改名而另一边没跟上，这个测试就红。见 doc/chat-core-ipc-plan.md §5。
void main() {
  test('ChatService 的入站分发与 ChatFrame.inbound 完全一致', () {
    final protocolSource = File('../core/chat_core/lib/src/chat_protocol.dart')
        .readAsStringSync();
    final memberToWire = <String, String>{
      for (final match in RegExp(
        r"static const String (\w+) = '([^']+)';",
      ).allMatches(protocolSource))
        match.group(1)!: match.group(2)!,
    };
    expect(memberToWire, isNotEmpty, reason: '没能从 chat_protocol.dart 解析出帧常量');

    // 分发表已随状态机下沉到 core 的 ChatSession。
    final serviceSource = File('../core/chat_core/lib/src/chat_session.dart')
        .readAsStringSync();
    final dispatched = <String>{
      for (final match in RegExp(
        r'case ChatFrame\.(\w+):',
      ).allMatches(serviceSource))
        memberToWire[match.group(1)!] ?? '未知成员:${match.group(1)}',
    };

    expect(
      dispatched,
      ChatFrame.inbound.toSet(),
      reason: '入站帧清单与 ChatService 的 switch 不同步',
    );
    expect(
      ChatFrame.inbound.toSet(),
      hasLength(ChatFrame.inbound.length),
      reason: '入站帧清单有重复',
    );
  });
}
