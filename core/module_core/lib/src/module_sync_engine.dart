import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'config_sync.dart';
import 'module_sync_client.dart';
import 'module_sync_ledger_store.dart';

/// 同步所需的最小会话信息；未登录 / 凭据未就绪时提供方返回 null。
///
/// [rootDirectory] 是本地模块根目录：主终端按账号隔离为
/// `<data>/modules/<accountId>`；没有账号会话的 worker 直接用实例目录。
class ModuleSyncSession {
  const ModuleSyncSession({
    required this.serverUrl,
    this.accessToken,
    this.terminalId,
    this.terminalToken,
    required this.deviceId,
    required this.rootDirectory,
  });

  final String serverUrl;
  final String? accessToken;
  final String? terminalId;
  final String? terminalToken;
  final String deviceId;
  final Directory rootDirectory;

  bool get isUsable {
    if (serverUrl.trim().isEmpty || deviceId.trim().isEmpty) {
      return false;
    }
    final hasAccount = (accessToken ?? '').trim().isNotEmpty;
    final hasTerminal =
        (terminalId ?? '').trim().isNotEmpty &&
        (terminalToken ?? '').trim().isNotEmpty;
    return hasAccount || hasTerminal;
  }
}

typedef ModuleSyncSessionProvider = Future<ModuleSyncSession?> Function();

/// 参与账号级配置同步的一个模块：如何读出本地记录、如何把合并结果写回。
class ModuleSyncAdapter {
  const ModuleSyncAdapter({
    required this.module,
    required this.load,
    required this.apply,
  });

  final String module;

  /// 读取当前本地记录（id → JSON 对象）。
  final Future<Map<String, Map<String, Object?>>> Function(Directory root) load;

  /// 把服务端合并后的记录集合落回本地文件并通知各自的服务刷新。
  final Future<void> Function(
    Directory root,
    Map<String, Map<String, Object?>> records,
  )
  apply;
}

/// 可选日志出口：内核不依赖 AppLogger / AgentLogger，由前端注入。
class ModuleSyncLogger {
  const ModuleSyncLogger({this.debug, this.warn});

  final void Function(String message)? debug;
  final void Function(String message, {Object? error, StackTrace? stackTrace})?
  warn;
}

/// 账号级模块配置同步的通用循环（提醒 / 条件规则等由 [adapters] 注入）。
///
/// 口径见 `doc/builtin-module-sync-plan.md`：
/// - 本地文件仍是唯一权威：每次同步读取本地记录 → [prepareSync] 对比账本
///   得出新增 / 修改 / 墓碑 → 推给服务端 → 服务端按记录 LWW 合并 → 把需要
///   更新的记录落回本地并通知前端刷新；
/// - 未登录 / 离线 / 服务端未升级（404）时静默跳过，不阻塞本地使用；
/// - 请求在途期间本地又改了，不覆盖新改动，尽快补一轮；
/// - 引擎不自带定时器：定时拉取由宿主注册到任务模块的周期调度器，
///   本地变更后的即时推送直接调用 [syncNow]，两者共用同一条串行队列。
class ModuleSyncEngine {
  ModuleSyncEngine({
    required this.sessionProvider,
    required this.adapters,
    DateTime Function()? clock,
    ModuleSyncClient? client,
    this.ledgerStore = const ModuleSyncLedgerStore(),
    this.logger = const ModuleSyncLogger(),
  }) : clock = clock ?? DateTime.now,
       _client = client ?? ModuleSyncClient();

  final ModuleSyncSessionProvider sessionProvider;
  final List<ModuleSyncAdapter> adapters;
  final DateTime Function() clock;
  final ModuleSyncLedgerStore ledgerStore;
  final ModuleSyncLogger logger;
  final ModuleSyncClient _client;

  Future<void> _queue = Future<void>.value();
  Timer? _retryTimer;
  bool _disposed = false;

  bool get disposed => _disposed;

  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    _client.close();
  }

  /// 立即同步一轮（串行排队）。
  ///
  /// [pull] 为 false 时只在账本对比出本地变更才发请求（刚改完时的触发）；
  /// 为 true 时总是拉取一次远端变化（定时 / 启动 / 登录或切账号后）。
  /// [modules] 非空时只同步列出的模块（手动拉取单个模块用）。
  Future<void> syncNow({bool pull = true, Set<String>? modules}) {
    if (_disposed) {
      return Future<void>.value();
    }
    final task = _queue.then((_) => _syncOnce(pull: pull, modules: modules));
    _queue = task.then<void>((_) {}, onError: (Object _) {});
    return task;
  }

  Future<void> _syncOnce({required bool pull, Set<String>? modules}) async {
    if (_disposed) {
      return;
    }
    final ModuleSyncSession? session;
    try {
      session = await sessionProvider();
    } on Object catch (error, stackTrace) {
      logger.warn?.call(
        '读取账号会话失败，跳过本轮同步',
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }
    if (session == null || !session.isUsable) {
      return;
    }
    for (final adapter in adapters) {
      if (_disposed) {
        return;
      }
      if (modules != null && !modules.contains(adapter.module)) {
        continue;
      }
      try {
        final keepPulling = await _syncAdapter(adapter, session, pull: pull);
        if (keepPulling && !_disposed) {
          _scheduleRetry();
        }
      } on ModuleSyncException catch (error) {
        if (!error.unsupported) {
          logger.warn?.call('同步 ${adapter.module} 失败：${error.message}');
        }
      } on Object catch (error, stackTrace) {
        logger.warn?.call(
          '同步 ${adapter.module} 失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  void _scheduleRetry() {
    _retryTimer?.cancel();
    _retryTimer = Timer(const Duration(seconds: 2), () {
      if (!_disposed) {
        unawaited(syncNow());
      }
    });
  }

  /// 返回 true 表示需要尽快再同步一轮。
  Future<bool> _syncAdapter(
    ModuleSyncAdapter adapter,
    ModuleSyncSession session, {
    required bool pull,
  }) async {
    final root = session.rootDirectory;
    final ledger = await ledgerStore.load(root, adapter.module);
    final local = await adapter.load(root);
    final prepared = prepareSync(
      ledger: ledger,
      localRecords: local,
      deviceId: session.deviceId,
      nowMs: clock().millisecondsSinceEpoch,
    );
    if (!pull && !prepared.hasLocalChanges) {
      return false;
    }
    final response = await _client.sync(
      serverUrl: session.serverUrl,
      accessToken: session.accessToken,
      terminalId: session.terminalId,
      terminalToken: session.terminalToken,
      module: adapter.module,
      since: prepared.ledger.revision,
      changes: prepared.changes,
    );
    // 请求在途期间本地可能被改过：不覆盖新改动，也不推进账本，下一轮重推。
    final latest = await adapter.load(root);
    if (!_sameRecords(local, latest)) {
      return true;
    }
    final applied = applySyncResponse(
      ledger: prepared.ledger,
      localRecords: local,
      remoteRecords: response.records,
      revision: response.revision,
    );
    // 账本推进与本地落盘解耦：只有本地文件确实写完才推进账本（revision 与
    // 条目时钟一起推进）。落盘失败时保留旧账本，下一轮从旧 revision 重拉并重放合并，
    // 绝不能只写入远端条目时钟——否则 prepareSync 会把尚未落盘的远端记录
    // 误判为「本地删除」并生成墓碑。
    try {
      if (applied.changedLocal) {
        await adapter.apply(root, applied.records);
      }
      await ledgerStore.save(root, adapter.module, applied.ledger);
    } on Object catch (error, stackTrace) {
      logger.warn?.call(
        '同步 ${adapter.module} 落盘失败，保留旧账本待下轮重拉',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
    return applied.hasPendingLocalChanges;
  }

  bool _sameRecords(
    Map<String, Map<String, Object?>> a,
    Map<String, Map<String, Object?>> b,
  ) {
    if (a.length != b.length) {
      return false;
    }
    for (final entry in a.entries) {
      final other = b[entry.key];
      if (other == null) {
        return false;
      }
      if (jsonEncode(canonicalSyncJson(entry.value)) !=
          jsonEncode(canonicalSyncJson(other))) {
        return false;
      }
    }
    return true;
  }
}
