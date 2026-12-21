import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dobuilder_agent_protocol/dobuilder_agent_protocol.dart'
    show AgentControlClient, AgentControlSubscription, defaultControlMarkerPath;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../models/agent_task_record.dart';

/// 委托执行监督器状态机。
enum DelegatedExecutorState {
  disabled,
  checking,
  starting,
  ready,
  degraded,
  stopping,
}

/// 委托票据续签时机：TTL 12h 时提前 5 分钟；短票据至少留一半余量。
///
/// 返回 null 表示已过期，不需要排期。
Duration? delegationRenewalDelay(int expiresAt, int now) {
  if (expiresAt <= 0 || expiresAt <= now) {
    return null;
  }
  final remaining = expiresAt - now;
  final lead = remaining > 10 * 60 * 1000 ? 5 * 60 * 1000 : remaining ~/ 2;
  return Duration(milliseconds: remaining - lead);
}

/// 主终端签发的一张委托票据。
class DelegationTicket {
  const DelegationTicket({
    required this.delegationId,
    required this.ticket,
    required this.expiresAt,
  });

  final String delegationId;
  final String ticket;
  final int expiresAt;

  bool get isExpired =>
      expiresAt > 0 && expiresAt <= DateTime.now().millisecondsSinceEpoch;
}

/// 监督器向主终端要求的能力/写确认执行器。
class DelegatedHostBinding {
  const DelegatedHostBinding({
    required this.registration,
    required this.invoke,
    required this.confirm,
  });

  /// `host.register` 载荷：capabilities / projects / writePolicy。
  final Future<Map<String, Object?>> Function() registration;

  /// 执行一次宿主能力，返回给 daemon 的文本。
  final Future<String> Function(String actionId, Map<String, dynamic> args)
  invoke;

  /// 写确认：`confirm.request` → 主终端现有确认 UI。
  final Future<bool> Function(
    String actionId,
    Map<String, dynamic> args,
    Map<String, Object?> context,
  )
  confirm;
}

/// 工作目录与进程启动方式，便于测试替换。
typedef DelegatedWorkerSpawner = Future<Process> Function(
  DelegatedWorkerLaunch launch,
);

class DelegatedWorkerLaunch {
  const DelegatedWorkerLaunch({
    required this.executable,
    required this.arguments,
    required this.workingDirectory,
    required this.environment,
  });

  final String executable;
  final List<String> arguments;
  final String workingDirectory;
  final Map<String, String> environment;
}

/// 主终端分身模式的委托执行监督器（P2）。
///
/// 负责：校验内置 worker、申请票据、拉起子进程（stdin 传引导）、等待控制面
/// 就绪、下发宿主能力/工程、处理 host.invoke / confirm.request、退出清理。
class DelegatedExecutorSupervisor {
  DelegatedExecutorSupervisor({
    required this.dataDirectory,
    this.workerDirectory,
    this.spawner,
    this.loggerTag = 'Delegated',
  });

  /// 主终端数据目录；委托实例固定在其下 `delegated-worker/`。
  final Directory dataDirectory;

  /// 显式 worker 目录（debug 可用 `DOBUILDER_WORKER_DIR`）；release 只认内置路径。
  final Directory? workerDirectory;

  final DelegatedWorkerSpawner? spawner;
  final String loggerTag;

  final ValueNotifier<DelegatedExecutorState> state =
      ValueNotifier<DelegatedExecutorState>(DelegatedExecutorState.disabled);
  final ValueNotifier<String> error = ValueNotifier<String>('');
  final ValueNotifier<String> workerVersion = ValueNotifier<String>('');

  /// daemon 控制面的任务快照，控制台直接展示这一份（不读进程内任务表）。
  final ValueNotifier<List<AgentTaskRecord>> tasks =
      ValueNotifier<List<AgentTaskRecord>>(<AgentTaskRecord>[]);

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  StreamSubscription<Map<String, dynamic>>? _eventSub;
  AgentControlSubscription? _subscription;
  AgentControlClient? _control;
  String _delegationId = '';
  bool _stopping = false;

  Timer? _renewalTimer;
  String _renewServerUrl = '';
  String _renewTerminalId = '';
  String _renewTerminalToken = '';
  int _renewExpiresAt = 0;

  Directory get instanceDirectory =>
      Directory(p.join(dataDirectory.path, 'delegated-worker'));

  bool get isReady => state.value == DelegatedExecutorState.ready;

  /// 解析内置 worker 目录。
  ///
  /// 优先级：显式构造参数 → debug 下 `DOBUILDER_WORKER_DIR` → 可执行文件旁
  /// `worker/windows`（Windows 首发）。
  Directory resolveWorkerDirectory() {
    final explicit = workerDirectory;
    if (explicit != null) {
      return explicit;
    }
    if (kDebugMode) {
      final env = Platform.environment['DOBUILDER_WORKER_DIR']?.trim() ?? '';
      if (env.isNotEmpty) {
        return Directory(env);
      }
    }
    final executable = File(Platform.resolvedExecutable);
    return Directory(
      p.join(executable.parent.path, 'worker', _platformWorkerDir()),
    );
  }

  static String _platformWorkerDir() {
    if (Platform.isWindows) {
      return 'windows';
    }
    if (Platform.isMacOS) {
      return 'macos';
    }
    return 'linux';
  }

  /// 校验 worker 三件套（Windows：agent/runtime/dll）与 manifest。
  ///
  /// 返回错误码；null 表示通过。缺失或哈希不匹配都拒绝启动。
  Future<String?> validateWorker() async {
    final dir = resolveWorkerDirectory();
    final agent = File(
      p.join(
        dir.path,
        Platform.isWindows ? 'dobuilder-agent.exe' : 'dobuilder-agent',
      ),
    );
    if (!await agent.exists()) {
      return 'worker_missing:${agent.path}';
    }
    final manifest = File(p.join(dir.path, 'manifest.json'));
    if (!await manifest.exists()) {
      // 开发期允许显式目录不带 manifest；release 必须带。
      if (kDebugMode && workerDirectory != null) {
        return null;
      }
      return 'worker_manifest_missing:${manifest.path}';
    }
    try {
      final decoded = jsonDecode(await manifest.readAsString());
      if (decoded is! Map) {
        return 'worker_manifest_invalid';
      }
      final files = decoded['files'];
      if (files is Map) {
        for (final entry in files.entries) {
          final file = File(p.join(dir.path, '${entry.key}'));
          if (!await file.exists()) {
            return 'worker_file_missing:${entry.key}';
          }
          final expected = '${entry.value}'.toLowerCase();
          if (expected.length == 64) {
            final digest = crypto.sha256
                .convert(await file.readAsBytes())
                .toString();
            if (digest != expected) {
              return 'worker_hash_mismatch:${entry.key}';
            }
          }
        }
      }
      final version = decoded['version'] ?? decoded['label'];
      if (version is String && version.trim().isNotEmpty) {
        workerVersion.value = version.trim();
      }
    } catch (error) {
      return 'worker_manifest_invalid:$error';
    }
    return null;
  }

  /// 申请委托票据（终端鉴权 REST）。
  static Future<DelegationTicket> requestTicket({
    required String serverUrl,
    required String terminalId,
    required String terminalToken,
    http.Client? client,
  }) async {
    final uri = Uri.parse(
      '${serverUrl.replaceFirst(RegExp(r'/$'), '')}/api/terminals/self/delegation',
    );
    final response = await (client ?? http.Client())
        .post(
          uri,
          headers: <String, String>{
            'x-terminal-id': terminalId,
            'x-terminal-token': terminalToken,
          },
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw StateError('申请委托票据失败：HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) {
      throw const FormatException('委托票据响应不是对象');
    }
    final id = '${decoded['delegationId'] ?? ''}'.trim();
    final ticket = '${decoded['ticket'] ?? ''}'.trim();
    final expiresAt = decoded['expiresAt'] is num
        ? (decoded['expiresAt'] as num).toInt()
        : 0;
    if (id.isEmpty || ticket.isEmpty) {
      throw const FormatException('委托票据响应缺少 delegationId / ticket');
    }
    return DelegationTicket(
      delegationId: id,
      ticket: ticket,
      expiresAt: expiresAt,
    );
  }

  static Future<void> revokeTicket({
    required String serverUrl,
    required String terminalId,
    required String terminalToken,
    required String delegationId,
    http.Client? client,
  }) async {
    if (delegationId.isEmpty) {
      return;
    }
    final uri = Uri.parse(
      '${serverUrl.replaceFirst(RegExp(r'/$'), '')}'
      '/api/terminals/self/delegation/$delegationId',
    );
    try {
      await (client ?? http.Client())
          .delete(
            uri,
            headers: <String, String>{
              'x-terminal-id': terminalId,
              'x-terminal-token': terminalToken,
            },
          )
          .timeout(const Duration(seconds: 10));
    } catch (error) {
      AppLogger.instance.warn('Delegated', '吊销委托票据失败：$error');
    }
  }

  /// 启动委托 worker 并等待控制面就绪。
  Future<bool> start({
    required String serverUrl,
    required String terminalId,
    required String terminalToken,
    required String room,
    required String displayName,
    required DelegatedHostBinding host,
    DelegationTicket? preIssuedTicket,
    Duration readyTimeout = const Duration(seconds: 20),
  }) async {
    if (state.value == DelegatedExecutorState.ready ||
        state.value == DelegatedExecutorState.starting) {
      return isReady;
    }
    _stopping = false;
    error.value = '';
    state.value = DelegatedExecutorState.checking;
    final workerError = await validateWorker();
    if (workerError != null) {
      error.value = workerError;
      state.value = DelegatedExecutorState.degraded;
      AppLogger.instance.error(loggerTag, 'worker 校验失败：$workerError');
      return false;
    }
    state.value = DelegatedExecutorState.starting;
    try {
      final ticket =
          preIssuedTicket ??
          await requestTicket(
            serverUrl: serverUrl,
            terminalId: terminalId,
            terminalToken: terminalToken,
          );
      _delegationId = ticket.delegationId;
      _renewServerUrl = serverUrl;
      _renewTerminalId = terminalId;
      _renewTerminalToken = terminalToken;
      _renewExpiresAt = ticket.expiresAt;
      final instance = instanceDirectory;
      await instance.create(recursive: true);
      final dir = resolveWorkerDirectory();
      final executable = p.join(
        dir.path,
        Platform.isWindows ? 'dobuilder-agent.exe' : 'dobuilder-agent',
      );
      final launch = DelegatedWorkerLaunch(
        executable: executable,
        arguments: <String>[
          'serve',
          '--delegated',
          '--config-dir',
          instance.path,
        ],
        workingDirectory: instance.path,
        environment: <String, String>{
          ...Platform.environment,
          'DOBUILDER_AGENT_CONFIG_DIR': instance.path,
        },
      );
      final process = await (spawner ?? _defaultSpawner)(launch);
      _process = process;
      // 父子生命周期：保持 stdin 打开，宽 Ec 失败时主终端还能看到退出原因。
      _stdoutSub = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) => AppLogger.instance.debug(loggerTag, 'worker: $line'),
          );
      _stderrSub = process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) => AppLogger.instance.warn(loggerTag, 'worker: $line'),
          );
      unawaited(
        process.exitCode.then((code) {
          if (_stopping) {
            return;
          }
          AppLogger.instance.error(loggerTag, '委托 worker 已退出：code=$code');
          error.value = 'worker_exited:$code';
          state.value = DelegatedExecutorState.degraded;
          _process = null;
        }),
      );
      // 引导信息只走 stdin 一行 JSON，不进命令行/磁盘/日志。
      process.stdin.writeln(
        jsonEncode(<String, Object?>{
          'serverUrl': serverUrl,
          'terminalId': terminalId,
          'room': room,
          'displayName': displayName,
          'delegationId': ticket.delegationId,
          'ticket': ticket.ticket,
          'expiresAt': ticket.expiresAt,
          'parentPid': pid,
          'protocolVersion': 1,
        }),
      );
      await process.stdin.flush();

      final marker = defaultControlMarkerPath(instance);
      final ok = await _waitControlReady(marker, readyTimeout);
      if (!ok) {
        error.value = 'control_plane_unavailable';
        await stop(skipRevoke: true);
        state.value = DelegatedExecutorState.degraded;
        return false;
      }
      await _control!.send(<String, dynamic>{
        'cmd': 'host.register',
        ...await host.registration(),
      });
      _subscription = await _control!.subscribe();
      _eventSub = _subscription!.events.listen(
        (event) => unawaited(_handleEvent(event, host)),
      );
      final status = await _control!.send(<String, dynamic>{'cmd': 'status'});
      final statusData = status['data'];
      final reportedVersion = statusData is Map ? statusData['version'] : null;
      workerVersion.value =
          reportedVersion is String && reportedVersion.isNotEmpty
          ? reportedVersion
          : workerVersion.value;
      await _refreshTasks();
      state.value = DelegatedExecutorState.ready;
      _scheduleRenewal(ticket.expiresAt);
      AppLogger.instance.info(
        loggerTag,
        '委托执行已就绪：instance=${instance.path} worker=${workerVersion.value}',
      );
      return true;
    } catch (e, stackTrace) {
      error.value = '$e';
      AppLogger.instance.error(
        loggerTag,
        '启动委托执行失败',
        error: e,
        stackTrace: stackTrace,
      );
      await stop(skipRevoke: true);
      state.value = DelegatedExecutorState.degraded;
      return false;
    }
  }

  Future<Process> _defaultSpawner(DelegatedWorkerLaunch launch) {
    return Process.start(
      launch.executable,
      launch.arguments,
      workingDirectory: launch.workingDirectory,
      environment: launch.environment,
      runInShell: false,
    );
  }

  Future<bool> _waitControlReady(String marker, Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      try {
        final client = AgentControlClient(
          marker,
          timeout: const Duration(seconds: 2),
        );
        final pong = await client.send(<String, dynamic>{'cmd': 'ping'});
        if (pong['ok'] == true) {
          _control = client;
          return true;
        }
      } catch (_) {
        // 控制面还没起来：继续等。
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return false;
  }

  Future<void> _handleEvent(
    Map<String, dynamic> event,
    DelegatedHostBinding host,
  ) async {
    final type = '${event['event'] ?? ''}';
    final data = event['data'] is Map
        ? Map<String, dynamic>.from(event['data'] as Map)
        : <String, dynamic>{};
    final control = _control;
    if (control == null) {
      return;
    }
    if (type == 'task') {
      final rawTask = data['task'];
      if (rawTask is Map) {
        _upsertTask(Map<String, dynamic>.from(rawTask));
      }
      return;
    }
    if (type == 'host.invoke') {
      final requestId = '${data['requestId'] ?? ''}';
      final actionId = '${data['actionId'] ?? ''}';
      final args = data['args'] is Map
          ? Map<String, dynamic>.from(data['args'] as Map)
          : <String, dynamic>{};
      try {
        final text = await host.invoke(actionId, args);
        await control.send(<String, dynamic>{
          'cmd': 'host.respond',
          'response': <String, Object?>{
            'requestId': requestId,
            'ok': true,
            'text': text,
          },
        });
      } catch (e) {
        await control.send(<String, dynamic>{
          'cmd': 'host.respond',
          'response': <String, Object?>{
            'requestId': requestId,
            'ok': false,
            'code': 'host_failed',
            'error': '$e',
          },
        });
      }
      return;
    }
    if (type == 'confirm.request') {
      final requestId = '${data['requestId'] ?? ''}';
      final actionId = '${data['actionId'] ?? ''}';
      final args = data['args'] is Map
          ? Map<String, dynamic>.from(data['args'] as Map)
          : <String, dynamic>{};
      var approved = false;
      try {
        approved = await host.confirm(actionId, args, data);
      } catch (e) {
        AppLogger.instance.warn(loggerTag, '写确认失败（fail-closed）：$e');
      }
      await control.send(<String, dynamic>{
        'cmd': 'confirm.respond',
        'response': <String, Object?>{
          'requestId': requestId,
          'approved': approved,
        },
      });
    }
  }

  /// 在票据过期前向主终端续签，并通过控制面让 daemon 换票重连。
  void _scheduleRenewal(int expiresAt) {
    _renewalTimer?.cancel();
    _renewalTimer = null;
    if (expiresAt <= 0 || _stopping) {
      return;
    }
    final delay = delegationRenewalDelay(
      expiresAt,
      DateTime.now().millisecondsSinceEpoch,
    );
    if (delay == null) {
      return;
    }
    _renewalTimer = Timer(delay, () => unawaited(_renewDelegation()));
  }

  Future<void> _renewDelegation() async {
    if (_stopping) {
      return;
    }
    final control = _control;
    if (control == null) {
      return;
    }
    try {
      final ticket = await requestTicket(
        serverUrl: _renewServerUrl,
        terminalId: _renewTerminalId,
        terminalToken: _renewTerminalToken,
      );
      await control.send(<String, dynamic>{
        'cmd': 'delegation.update',
        'ticket': ticket.ticket,
        'delegationId': ticket.delegationId,
      });
      _delegationId = ticket.delegationId;
      _renewExpiresAt = ticket.expiresAt;
      _scheduleRenewal(ticket.expiresAt);
      AppLogger.instance.info(
        loggerTag,
        '委托票据已续签：expiresAt=${ticket.expiresAt}',
      );
    } catch (error) {
      AppLogger.instance.warn(loggerTag, '续签委托票据失败，稍后重试：$error');
      final retryIn =
          DateTime.now().millisecondsSinceEpoch + 60000 < _renewExpiresAt
          ? const Duration(minutes: 1)
          : const Duration(seconds: 10);
      _renewalTimer?.cancel();
      _renewalTimer = Timer(retryIn, () => unawaited(_renewDelegation()));
    }
  }

  Future<void> _refreshTasks() async {
    final control = _control;
    if (control == null) {
      return;
    }
    try {
      final response = await control.send(<String, dynamic>{
        'cmd': 'tasks',
        'limit': 50,
      });
      final responseData = response['data'];
      final raw = responseData is Map ? responseData['tasks'] : null;
      if (raw is List) {
        final next = <AgentTaskRecord>[
          for (final item in raw)
            if (item is Map)
              AgentTaskRecord.fromControlPlane(Map<String, dynamic>.from(item)),
        ];
        tasks.value = next;
      }
    } catch (error) {
      AppLogger.instance.warn(loggerTag, '读取 daemon 任务快照失败：$error');
    }
  }

  void _upsertTask(Map<String, dynamic> json) {
    final record = AgentTaskRecord.fromControlPlane(json);
    final next = <AgentTaskRecord>[
      for (final item in tasks.value)
        if (item.taskId != record.taskId) item,
      record,
    ];
    next.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    tasks.value = next;
  }

  /// 停掉委托 worker：控制面 shutdown → 关 stdin → 超时强杀。
  Future<void> stop({bool skipRevoke = false}) async {
    _stopping = true;
    _renewalTimer?.cancel();
    _renewalTimer = null;
    state.value = DelegatedExecutorState.stopping;
    await _eventSub?.cancel();
    _eventSub = null;
    await _subscription?.close();
    _subscription = null;
    final control = _control;
    _control = null;
    if (control != null) {
      try {
        await control.send(<String, dynamic>{'cmd': 'shutdown'});
      } catch (_) {
        // 进程可能已退出。
      }
    }
    final process = _process;
    _process = null;
    if (process != null) {
      try {
        await process.stdin.close();
      } catch (_) {
        // 已关闭。
      }
      try {
        await process.exitCode.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        process.kill(ProcessSignal.sigkill);
      }
    }
    await _stdoutSub?.cancel();
    _stdoutSub = null;
    await _stderrSub?.cancel();
    _stderrSub = null;
    state.value = DelegatedExecutorState.disabled;
  }

  /// 退出分身模式：吊销票据（不阻塞主线程流程）。
  Future<void> revoke({
    required String serverUrl,
    required String terminalId,
    required String terminalToken,
  }) async {
    final id = _delegationId;
    _delegationId = '';
    await revokeTicket(
      serverUrl: serverUrl,
      terminalId: terminalId,
      terminalToken: terminalToken,
      delegationId: id,
    );
  }

  Future<void> dispose() async {
    await stop();
    state.dispose();
    error.dispose();
    workerVersion.dispose();
    tasks.dispose();
  }
}
