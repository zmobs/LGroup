import 'dart:async';

import 'package:dobuilder_chat_core/dobuilder_chat_core.dart'
    show DataQueryErrorCodes;

/// 只读查询的纯约定（领域名单、参数透传、错误码）已下沉到 `packages/chat_core`：
/// 无头 daemon 与主终端要用同一套帧语义。这里 re-export 保持既有调用点不变，
/// 本文件只保留主工程侧的注册表与执行器契约。
export 'package:dobuilder_chat_core/dobuilder_chat_core.dart'
    show
        DataQueryErrorCodes,
        dataQueryArgsFromFrame,
        kPrimaryDataQueryDomains,
        primaryDataQueryDomain;

/// 主终端侧一个只读领域执行器的契约。
///
/// 实现者只做「在授权范围内读本机数据」：不写、不解密越权内容、不返回本地
/// 绝对路径。授权（票据 TTL / 发起方终端绑定）由执行器自己校验，因为票据
/// 明文从不上服务器，worker 无从校验。
abstract interface class DataQueryExecutor {
  /// 领域标识，与能力 id 前缀一致（如 `diary`）。
  String get domain;

  /// 本执行器支持的操作（如 `list` / `get` / `search`）。
  Set<String> get ops;

  /// 执行一条查询。
  ///
  /// [requesterTerminalId] 由 worker 注入，可信；不得采信 args 里自填的
  /// 终端 id。返回 `{'ok': true, ...}` 或 `{'ok': false, 'code': ...}`。
  Future<Map<String, Object?>> query({
    required String op,
    required String requesterTerminalId,
    Map<String, dynamic> args = const <String, dynamic>{},
  });
}

/// 把一个闭包适配成 [DataQueryExecutor]，用于复用既有保险箱执行器，
/// 也让测试可以用纯函数挂接任意领域。
class DelegatedDataQueryExecutor implements DataQueryExecutor {
  const DelegatedDataQueryExecutor({
    required this.domain,
    required this.ops,
    required this.handler,
  });

  @override
  final String domain;

  @override
  final Set<String> ops;

  final Future<Map<String, Object?>> Function(
    String op,
    String requesterTerminalId,
    Map<String, dynamic> args,
  )
  handler;

  @override
  Future<Map<String, Object?>> query({
    required String op,
    required String requesterTerminalId,
    Map<String, dynamic> args = const <String, dynamic>{},
  }) => handler(op, requesterTerminalId, args);
}

/// 主终端只读查询执行器注册表。
///
/// 由组合根装配：`ChatService` 只拿这张表，不 import 任何具体数据服务。
/// 未注册领域、未声明操作、执行异常统一收敛成稳定错误码，绝不回显异常
/// 细节或本地路径。
class DataQueryRegistry {
  DataQueryRegistry();

  final Map<String, DataQueryExecutor> _executors =
      <String, DataQueryExecutor>{};

  void register(DataQueryExecutor executor) {
    _executors[executor.domain] = executor;
  }

  DataQueryExecutor? byDomain(String domain) => _executors[domain];

  Set<String> domains() => Set<String>.from(_executors.keys);

  /// 执行一条查询并返回 `*.query.result` 的 payload。
  Future<Map<String, Object?>> execute({
    required String domain,
    required String op,
    required String requesterTerminalId,
    Map<String, dynamic> args = const <String, dynamic>{},
  }) async {
    final executor = _executors[domain];
    if (executor == null) {
      return _failure(DataQueryErrorCodes.unavailable);
    }
    if (!executor.ops.contains(op)) {
      return _failure(DataQueryErrorCodes.invalidOp);
    }
    try {
      return await executor.query(
        op: op,
        requesterTerminalId: requesterTerminalId,
        args: args,
      );
    } catch (_) {
      return _failure(DataQueryErrorCodes.unavailable);
    }
  }

  Map<String, Object?> _failure(String code) => <String, Object?>{
    'ok': false,
    'code': code,
  };
}
