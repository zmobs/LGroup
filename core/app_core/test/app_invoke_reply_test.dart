import 'package:lgroup_app_core/app_core.dart';
import 'package:test/test.dart';

void main() {
  test('解析 app.invoke 包装里的可读回复与会话 id', () {
    final parsed = parseAppInvokeReply(
      '{"ok":true,"sessionId":"ses_1","reply":"修好了"}',
    );
    expect(parsed.sessionId, 'ses_1');
    expect(parsed.reply, '修好了');
    expect(parsed.hasReply, isTrue);
  });

  test('缺字段、普通文本或非对象都返回空结果，不抛异常', () {
    expect(parseAppInvokeReply('{"ok":true}').sessionId, '');
    expect(parseAppInvokeReply('{"ok":true}').hasReply, isFalse);
    expect(parseAppInvokeReply('plain text').hasReply, isFalse);
    expect(parseAppInvokeReply('[1,2]').sessionId, '');
    expect(parseAppInvokeReply('{broken').sessionId, '');
  });

  test('解析包装顶层的结构化交接块', () {
    final parsed = parseAppInvokeReply(
      '{"ok":true,"reply":"做完了","handoff":{"summary":"排查结果","to":"Studio"}}',
    );
    expect(parsed.reply, '做完了');
    expect(parsed.handoff?['summary'], '排查结果');
    expect(parsed.handoff?['to'], 'Studio');
  });

  test('解析失败包装里的 ok=false、原因与说明', () {
    final parsed = parseAppInvokeReply(
      '{"ok":false,"reason":"permission_missing","message":"请先授权"}',
    );
    expect(parsed.isFailure, isTrue);
    expect(parsed.reason, 'permission_missing');
    expect(parsed.failureText, '请先授权');
    expect(parseAppInvokeReply('{"ok":true}').isFailure, isFalse);
    expect(parseAppInvokeReply('{"ok":false}').failureText, '应用调用失败');
  });

  test('从回复正文提取 / 剥离 ```handoff 代码块', () {
    const reply = '已定位问题。\n```handoff\n{"summary":"已定位","to":"Studio"}\n```';
    final handoff = extractInlineHandoff(reply);
    expect(handoff?['summary'], '已定位');
    expect(handoff?['to'], 'Studio');
    expect(stripInlineHandoff(reply), '已定位问题。');
    expect(extractInlineHandoff('没有代码块'), isNull);
    expect(extractInlineHandoff('```handoff\nnot-json\n```'), isNull);
    expect(extractInlineHandoff('```handoff\n[1,2]\n```'), isNull);
  });
}
