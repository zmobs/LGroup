/// 只读数据查询（diary / music / library）在聊天协议里的共用约定。
///
/// 这些函数原本在主工程 `lib/services/data_query/data_query_executor.dart`，
/// 因为聊天内核要在无头 daemon 里复用同一套帧语义，搬到 core；主工程那份改为
/// re-export，调用点不变。
library;

/// 只读查询领域名单。
///
/// 与 `agent/lib/src/protocol.dart:kDataQueryDomains` 及
/// `server/src/room.ts:DATA_QUERY_OPS` 三处保持一致；新增领域必须同时更新
/// 三处，否则分身能发帧但 worker 不转发或主终端不执行。
const Set<String> kPrimaryDataQueryDomains = <String>{
  'diary',
  'music',
  'library',
};

/// 从 `<domain>.query` 帧类型反解领域；不是查询帧返回空串。
String primaryDataQueryDomain(String type) {
  const suffix = '.query';
  if (!type.endsWith(suffix)) {
    return '';
  }
  final domain = type.substring(0, type.length - suffix.length);
  return kPrimaryDataQueryDomains.contains(domain) ? domain : '';
}

/// 稳定错误码，与 agent `DataQueryErrors` 同语义。
abstract final class DataQueryErrorCodes {
  static const String unavailable = 'unavailable';
  static const String denied = 'denied';
  static const String notFound = 'not_found';
  static const String tooLarge = 'too_large';
  static const String invalidOp = 'invalid_op';
}

/// 从查询帧里提取允许透传给执行器的参数字段。
///
/// 与 worker `DATA_QUERY_PASSTHROUGH_FIELDS` 同口径。授权由主终端执行器按发起方
/// 的终端身份判定，查询帧不再携带保险箱票据。
Map<String, dynamic> dataQueryArgsFromFrame(Map<String, dynamic> frame) =>
    <String, dynamic>{
      for (final key in const <String>['id', 'keyword', 'limit', 'kind'])
        if (frame.containsKey(key)) key: frame[key],
    };
