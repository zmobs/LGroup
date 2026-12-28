import 'dart:async';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import '../commands/command_dedupe.dart';
import '../hub_paths.dart';
import '../hub_version.dart';
import '../storage/hub_database.dart';
import '../storage/schema.dart';
import 'control_endpoint.dart';
import 'control_server.dart';
import 'hub_logger.dart';
import 'single_instance_lock.dart';

/// 同数据目录已有存活 Hub daemon 时抛出。
class HubAlreadyRunningException implements Exception {
  const HubAlreadyRunningException(this.message, {this.existingPid});

  final String message;
  final int? existingPid;

  @override
  String toString() => 'HubAlreadyRunningException: $message';
}

/// 扩展控制命令（P0 骨架留出扩展点；同步执行、单写者事务由 [HubDatabase] 保证）。
typedef HubDaemonCommand = Map<String, dynamic> Function(
  Map<String, dynamic> args,
  HubControlInvoke invoke,
);

/// 主终端 Hub daemon 骨架（P0）：
///
/// - 单实例文件锁（`hub.lock`，进程退出自动释放）
/// - 打开 `hub.db` 并应用 schema 迁移，初始化 Hub 身份
/// - 启动回环控制端点（`hub.endpoint.json`，0600，每进程 token）
/// - 日志轮转（`logs/hub.log`，2 MB 一轮）
/// - 内置命令：`hub.ping` / `hub.status` / `hub.shutdown`，其余由 [commands] 注入
///
/// P1+ 在此之上挂载 Room/Storage、Roster、Task Engine、LLM Orchestrator、Link 等模块。
class HubDaemon {
  HubDaemon({
    required this.paths,
    DateTime Function()? clock,
    this.logMaxBytes = 2 * 1024 * 1024,
    this.migrations = kHubMigrations,
    this.commands = const <String, HubDaemonCommand>{},
  }) : _clock = clock ?? DateTime.now;

  final HubPaths paths;
  final int logMaxBytes;
  final List<HubMigration> migrations;
  final Map<String, HubDaemonCommand> commands;
  final DateTime Function() _clock;

  SingleInstanceLock? _lock;
  HubDatabase? _db;
  HubControlServer? _server;
  HubLogger? _logger;
  HubIdentity? _identity;
  DateTime? _startedAt;
  HubControlEndpoint? _endpoint;
  Completer<void> _done = Completer<void>();
  Future<void>? _stopFuture;
  bool _starting = false;

  bool get isRunning => _server != null;

  HubControlEndpoint? get endpoint => _endpoint;

  HubDatabase? get database => _db;

  HubIdentity? get identity => _identity;

  HubPaths get hubPaths => paths;

  /// 运行实例停止后完成；可用于 `serve` 进程等待退出。
  Future<void> get done => _done.future;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  Future<HubControlEndpoint> start({
    String? primaryTerminalId,
    bool verbose = false,
  }) async {
    if (_server != null || _starting) {
      throw StateError('HubDaemon 已在运行');
    }
    _starting = true;
    paths.ensureCreated();
    final lock = SingleInstanceLock(paths.lockFile);
    if (!lock.tryAcquire()) {
      _starting = false;
      final existing = await HubControlEndpoint.read(paths.endpointFile);
      throw HubAlreadyRunningException(
        '主终端服务已在运行（pid=${existing?.pid ?? '未知'}）',
        existingPid: existing?.pid,
      );
    }
    HubDatabase? db;
    HubControlServer? server;
    HubLogger? logger;
    try {
      db = HubDatabase.open(paths.databaseFile, migrations: migrations);
      final identity = db.ensureIdentity(
        primaryTerminalId: primaryTerminalId,
        nowMs: _nowMs(),
      );
      logger = HubLogger(
        file: paths.logFile,
        console: verbose,
        maxBytes: logMaxBytes,
        clock: _clock,
      );
      logger.info(
        'Hub',
        '启动 hubId=${identity.hubId} pid=$pid schema=${db.schemaVersion} '
            'dataDir=${paths.dataDirectory.path}',
      );
      server = HubControlServer(
        paths: paths,
        hubId: identity.hubId,
        schemaVersion: db.schemaVersion,
        version: kHubCoreVersion,
        clock: _clock,
        onInvoke: _handleInvoke,
        onStatus: status,
        onShutdownRequested: () => stop(),
        log: (String level, String tag, String message) {
          switch (level) {
            case 'DEBUG':
              logger?.debug(tag, message);
            case 'WARN':
              logger?.warn(tag, message);
            case 'ERROR':
              logger?.error(tag, message);
            default:
              logger?.info(tag, message);
          }
        },
      );
      // 先挂上字段再监听端点：端点文件一出现，外部请求就必须能访问到已打开的数据库。
      _lock = lock;
      _db = db;
      _server = server;
      _logger = logger;
      _identity = identity;
      _startedAt = _clock();
      _done = Completer<void>();
      final endpoint = await server.start();
      _endpoint = endpoint;
      _starting = false;
      logger.info(
        'Hub',
        '就绪控制端点 127.0.0.1:${endpoint.port}（protocol=$kHubProtocolMajor）',
      );
      return endpoint;
    } on Object {
      _starting = false;
      _lock = null;
      _db = null;
      _server = null;
      _logger = null;
      _identity = null;
      _startedAt = null;
      _endpoint = null;
      try {
        await server?.stop();
      } on Object {
        // 清理失败优先保留原始异常。
      }
      try {
        db?.close();
      } on Object {
        // 同上。
      }
      logger?.close();
      lock.release();
      rethrow;
    }
  }

  /// 停止 daemon：关闭控制端点、删除端点文件、关闭数据库并释放单实例锁。可重复调用。
  Future<void> stop() {
    final pending = _stopFuture;
    if (pending != null) {
      return pending;
    }
    final completer = Completer<void>();
    _stopFuture = completer.future;
    unawaited(() async {
      try {
        await _doStop();
      } finally {
        completer.complete();
        _stopFuture = null;
      }
    }());
    return completer.future;
  }

  Future<void> _doStop() async {
    final server = _server;
    final db = _db;
    final lock = _lock;
    final logger = _logger;
    if (server == null && db == null && lock == null) {
      if (!_done.isCompleted) {
        _done.complete();
      }
      return;
    }
    _server = null;
    _endpoint = null;
    _identity = null;
    _startedAt = null;
    try {
      if (server != null) {
        await server.stop();
      }
    } on Object catch (error) {
      logger?.warn('Hub', '停止控制端点失败：$error');
    }
    try {
      db?.close();
    } on Object catch (error) {
      logger?.warn('Hub', '关闭数据库失败：$error');
    }
    logger?.info('Hub', '停止 pid=$pid');
    logger?.close();
    lock?.release();
    _db = null;
    _lock = null;
    _logger = null;
    if (!_done.isCompleted) {
      _done.complete();
    }
  }

  /// 运行快照：与 `doc/primary-hub-design.md` §10 的诊断口径对齐（P0 只有骨架字段）。
  Map<String, dynamic> status() {
    final now = _clock();
    final startedAt = _startedAt;
    final db = _db;
    final identity = _identity;
    final endpoint = _endpoint;
    return <String, dynamic>{
      'service': kHubControlService,
      'protocol': kHubProtocolMajor,
      'version': kHubCoreVersion,
      'alive': _server != null,
      'hubId': identity?.hubId ?? '',
      'primaryTerminalId': identity?.primaryTerminalId ?? '',
      'epoch': identity?.epoch ?? 1,
      'pid': pid,
      'schemaVersion': db?.schemaVersion ?? 0,
      'dataDirectory': paths.dataDirectory.path,
      'dbPath': paths.databaseFile.path,
      'startedAt': startedAt?.toUtc().toIso8601String(),
      'uptimeMs': startedAt == null
          ? 0
          : now.difference(startedAt).inMilliseconds,
      'controlPort': endpoint?.port,
      'peers': <Map<String, dynamic>>[],
      'relay': <String, dynamic>{'connected': false},
      'blobs': <String, dynamic>{
        'localCount': 0,
        'localBytes': 0,
        'stagingPending': 0,
      },
      'backup': <String, dynamic>{
        'enabled': false,
        'cloudReachable': false,
        'outboxPending': 0,
        'lastAckAt': null,
      },
    };
  }

  Map<String, dynamic> _handleInvoke(HubControlInvoke invoke) {
    final db = _db;
    if (db == null || _server == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    switch (invoke.command) {
      case 'hub.ping':
        return <String, dynamic>{'pong': true, 'now': _nowMs()};
      case 'hub.status':
        return status();
      case 'hub.shutdown':
        return <String, dynamic>{'stopping': true};
    }
    final handler = commands[invoke.command];
    if (handler == null) {
      throw HubControlException(
        'unknown_command',
        '未知命令：${invoke.command}',
        statusCode: 404,
      );
    }
    final reqId = invoke.reqId;
    if (reqId == null || reqId.isEmpty) {
      return handler(invoke.args, invoke);
    }
    // 带 reqId 的扩展命令走幂等缓存：重试返回首次结果，不重复产生副作用。
    final outcome = CommandDedupe(db, clock: _clock).execute(
      principalId: invoke.principalId,
      reqId: reqId,
      action: () => handler(invoke.args, invoke),
    );
    return outcome.result;
  }
}
