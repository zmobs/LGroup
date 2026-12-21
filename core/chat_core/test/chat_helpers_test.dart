import 'package:dobuilder_chat_core/dobuilder_chat_core.dart';
import 'package:test/test.dart';

/// 从主工程搬进 core 的纯函数：帧领域解析、参数透传、地址采集、日志空实现。
void main() {
  group('primaryDataQueryDomain', () {
    test('只认三个领域名', () {
      expect(primaryDataQueryDomain('diary.query'), 'diary');
      expect(primaryDataQueryDomain('music.query'), 'music');
      expect(primaryDataQueryDomain('library.query'), 'library');
    });

    test('非查询帧与未知领域返回空串', () {
      expect(primaryDataQueryDomain('vault.query'), '');
      expect(primaryDataQueryDomain('diary.read'), '');
      expect(primaryDataQueryDomain('diary.query.result'), '');
      expect(primaryDataQueryDomain('unknown.query'), '');
      expect(primaryDataQueryDomain(''), '');
    });
  });

  test('dataQueryArgsFromFrame 只透传白名单字段', () {
    final args = dataQueryArgsFromFrame(<String, dynamic>{
      'type': 'diary.query',
      'op': 'list',
      'queryId': 'q1',
      'grant': 'g',
      'path': '/x',
      'id': 'i',
      'keyword': 'k',
      'limit': 5,
      'kind': 'note',
      'basis': 'b',
      'evil': 'drop me',
    });
    expect(args.keys.toSet(), <String>{'id', 'keyword', 'limit', 'kind'});
    expect(args.containsKey('grant'), isFalse);
    expect(args.containsKey('path'), isFalse);
    expect(args.containsKey('basis'), isFalse);
    expect(args['limit'], 5);
    expect(args.containsKey('evil'), isFalse);
  });

  test('错误码与 agent 侧同值', () {
    expect(DataQueryErrorCodes.unavailable, 'unavailable');
    expect(DataQueryErrorCodes.denied, 'denied');
    expect(DataQueryErrorCodes.notFound, 'not_found');
    expect(DataQueryErrorCodes.tooLarge, 'too_large');
    expect(DataQueryErrorCodes.invalidOp, 'invalid_op');
  });

  test('localAddressStrings(limit: 0) 不读网卡', () async {
    expect(await localAddressStrings(limit: 0), isEmpty);
  });

  test('NoopChatLogger 四个方法都可调用', () {
    const logger = NoopChatLogger();
    logger.debug('Chat', 'd');
    logger.info('Chat', 'i');
    logger.warn('Chat', 'w', error: StateError('x'));
    logger.error(
      'Chat',
      'e',
      error: StateError('x'),
      stackTrace: StackTrace.current,
    );
  });
}
