import 'package:dobuilder_app_core/app_core.dart';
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
}
