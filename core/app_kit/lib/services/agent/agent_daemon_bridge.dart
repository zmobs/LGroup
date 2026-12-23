import 'dart:async';
import 'dart:io';

// 只借控制面客户端：agent 包也有同名的 AgentTaskRecord（无头侧模型），
// UI 用的是 lib/models/agent_task_record.dart，这里显式 show 避免撞名。
import 'package:lgroup_agent_protocol/lgroup_agent_protocol.dart'
    show
        AgentControlClient,
        AgentControlSubscription,
        defaultConfigDirectory,
        defaultControlMarkerPath,
        kConfigDirEnvVar,
        kControlProtocolVersion,
        kInstanceEnvVar,
        resolveAgentInstance;

import '../../core/app_logger.dart';
import '../../models/agent_task_record.dart';

/// 控制面订阅句柄的别名：UI 侧只认这个名字，不必到处 import agent 包。
typedef AgentDaemonSubscription = AgentControlSubscription;

/// 探测的三种结果：起来了 / 没启动 / 起了但连不上。
///
/// 分身后端是 daemon 硬依赖：界面要能明确告诉用户是「没装没启动」还是
/// 「启动了但控制面握手失败（权限、令牌、实例目录不匹配）」，不能都含糊成
/// 一句「未检测到 daemon」。
enum AgentDaemonProbeStatus { running, notRunning, unreachable }

/// 一次控制面探测的结果（UI 的错误码、诊断信息与重试都基于它）。
class AgentDaemonProbe {
  const AgentDaemonProbe._(
    this.status, {
    this.bridge,
    this.endpoint,
    this.detail,
    this.candidates = const <String>[],
  });

  const AgentDaemonProbe.running(
    AgentDaemonBridge bridge, {
    String? endpoint,
    List<String> candidates = const <String>[],
  }) : this._(
         AgentDaemonProbeStatus.running,
         bridge: bridge,
         endpoint: endpoint,
         candidates: candidates,
       );

  const AgentDaemonProbe.notRunning({
    List<String> candidates = const <String>[],
  }) : this._(AgentDaemonProbeStatus.notRunning, candidates: candidates);

  const AgentDaemonProbe.unreachable({
    required String endpoint,
    required String detail,
    List<String> candidates = const <String>[],
  }) : this._(
         AgentDaemonProbeStatus.unreachable,
         endpoint: endpoint,
         detail: detail,
         candidates: candidates,
       );

  final AgentDaemonProbeStatus status;
  final AgentDaemonBridge? bridge;

  /// 最后一个尝试失败的控制面地址（`unreachable` 时有值）。
  final String? endpoint;

  /// 最后一次握手失败的原因（`unreachable` 时有值）。
  final String? detail;

  /// 依次尝试过的候选地址，用于界面诊断与日志。
  final List<String> candidates;

  bool get isRunning => status == AgentDaemonProbeStatus.running;

  /// 稳定错误码：界面展示、日志与用户报障都引用这一个串，不要临时拼中文。
  String? get code => switch (status) {
    AgentDaemonProbeStatus.running => null,
    AgentDaemonProbeStatus.notRunning => 'AGENT_DAEMON_NOT_RUNNING',
    AgentDaemonProbeStatus.unreachable => 'AGENT_DAEMON_UNREACHABLE',
  };

  String get message => switch (status) {
    AgentDaemonProbeStatus.running => '本机 daemon 控制面可用',
    AgentDaemonProbeStatus.notRunning => '本机没有运行中的 dobuilder-agent daemon',
    AgentDaemonProbeStatus.unreachable =>
      '检测到 daemon 控制面地址，但握手失败：${detail ?? '原因未知'}',
  };
}

/// 本机 `dobuilder-agent` daemon 的控制面客户端（P3 UI 收敛用）。
///
/// 存在这个 bridge 就代表「本机已经有 daemon 在执行任务」：分身 Flutter 进程
/// 不能再自己连 `role=agent`，否则同一台机器会有两条 role=agent 连接抢任务。
/// 这里只做只读控制台：状态、任务、日志、事件推送；执行仍归 daemon。
///
/// 协议实现复用 `package:dobuilder_agent` 的 [AgentControlClient]——同一份代码
/// 在 agent 包里有控制面测试覆盖，Flutter 侧只负责把 JSON 映射成界面用的模型，
/// 避免两套协议实现漂移。传输由 agent 包按平台解析：Unix 走 `worker.sock`，
/// Windows 走 `worker.port`（回环 TCP），这里只负责找出候选路径。
class AgentDaemonBridge {
  AgentDaemonBridge({
    required this.socketPath,
    this.timeout = const Duration(seconds: 3),
  });

  final String socketPath;
  final Duration timeout;

  /// 与 `packages/agent_protocol` 的 `kControlProtocolVersion` 保持一致（worker 仓库同源）。
  static const String controlProtocolVersion = kControlProtocolVersion;

  AgentControlClient get _client =>
      AgentControlClient(socketPath, timeout: timeout);

  /// 探测本机是否有活跃 daemon。
  ///
  /// 顺序：`DOBUILDER_AGENT_CONTROL_ENDPOINT` → 旧变量
  /// `DOBUILDER_AGENT_CONTROL_SOCKET` → 显式指定的实例
  /// （`DOBUILDER_AGENT_CONFIG_DIR` / `DOBUILDER_AGENT_INSTANCE`）→ 用户默认目录 →
  /// Linux 系统目录。只有 `ping` 成功才算可用（残留标记文件会被排除）。
  ///
  /// 返回可判别的三种结果：有存活控制面、完全没有控制面地址、地址存在但握手失败。
  /// 旧调用点可继续用 [detect]（只关心「有没有」）。
  static Future<AgentDaemonProbe> probe({
    Map<String, String>? environment,
  }) async {
    final env = environment ?? Platform.environment;
    final candidates = <String>[
      (env['DOBUILDER_AGENT_CONTROL_ENDPOINT'] ?? '').trim(),
      (env['DOBUILDER_AGENT_CONTROL_SOCKET'] ?? '').trim(),
      _instanceAddress(env),
      defaultControlMarkerPath(defaultConfigDirectory(environment: env)),
      if (!Platform.isWindows) '/var/lib/dobuilder-agent/worker.sock',
    ];
    final tried = <String>[];
    String? lastEndpoint;
    String? lastError;
    for (final candidate in candidates) {
      if (candidate.isEmpty) {
        continue;
      }
      tried.add(candidate);
      final bridge = AgentDaemonBridge(socketPath: candidate);
      try {
        final response = await bridge.send(<String, dynamic>{'cmd': 'ping'});
        if (response['ok'] == true) {
          AppLogger.instance.info('Agent', '发现本机 daemon 控制面：$candidate');
          return AgentDaemonProbe.running(
            bridge,
            endpoint: candidate,
            candidates: tried,
          );
        }
        lastEndpoint = candidate;
        lastError = 'ping 返回 ${response['error'] ?? '未确认'}';
      } catch (error) {
        // 路径不存在/权限不足/对端不是本协议的进程，继续试下一个。
        lastEndpoint = candidate;
        lastError = '$error';
        continue;
      }
    }
    // 有地址文件（socket / port）却全部握手失败：说明 daemon 起过但当前不可用，
    // 这跟「从没启动过」是两种问题，提示与排查方向不同。
    final present = tried.where(_looksPresent).toList(growable: false);
    if (present.isNotEmpty) {
      final endpoint = lastEndpoint ?? present.last;
      AppLogger.instance.warn(
        'Agent',
        '检测到 daemon 控制面地址但握手失败：$endpoint（${lastError ?? '原因未知'}）',
      );
      return AgentDaemonProbe.unreachable(
        endpoint: endpoint,
        detail: lastError ?? '原因未知',
        candidates: tried,
      );
    }
    return AgentDaemonProbe.notRunning(candidates: tried);
  }

  /// 只关心「本机有没有可用的 daemon」时的便捷入口。
  static Future<AgentDaemonBridge?> detect({
    Map<String, String>? environment,
  }) async => (await probe(environment: environment)).bridge;

  /// 控制面标记文件是否存在（Unix 是 socket 文件，Windows 是 `worker.port`）。
  static bool _looksPresent(String candidate) {
    final raw = candidate.replaceFirst(RegExp('^(unix|tcp):'), '');
    if (raw.isEmpty) {
      return false;
    }
    return File(raw).existsSync() || Directory(raw).existsSync();
  }

  /// 显式指定实例时的控制面地址：同机多实例靠它区分（不设环境变量就返回空串）。
  static String _instanceAddress(Map<String, String> env) {
    final explicitDir = (env[kConfigDirEnvVar] ?? '').trim();
    final instance = (env[kInstanceEnvVar] ?? '').trim();
    if (explicitDir.isEmpty && instance.isEmpty) {
      return '';
    }
    try {
      return resolveAgentInstance(environment: env).controlMarkerPath();
    } on FormatException {
      // 实例名写错不该让整个探测崩掉：退回默认目录那几条候选。
      return '';
    }
  }

  /// 发一条请求并读取一行响应。
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) =>
      _client.send(request);

  /// 运行态快照（连接状态、终端、能力、版本）。
  Future<Map<String, dynamic>> status() =>
      _data(<String, dynamic>{'cmd': 'status'});

  /// 任务快照，已映射成工作台记录；`scope` 与 daemon 的 `tasks.list` 一致。
  Future<List<AgentTaskRecord>> tasks({
    String scope = 'all',
    int limit = 20,
  }) async {
    final data = await _data(<String, dynamic>{
      'cmd': 'tasks',
      'scope': scope,
      'limit': limit,
    });
    final raw = data['tasks'];
    if (raw is! List) {
      return const <AgentTaskRecord>[];
    }
    return <AgentTaskRecord>[
      for (final item in raw)
        if (item is Map)
          AgentTaskRecord.fromControlPlane(Map<String, dynamic>.from(item)),
    ];
  }

  /// 日志尾部若干行。
  Future<List<String>> logLines({int limit = 100}) async {
    final data = await _data(<String, dynamic>{
      'cmd': 'logs.tail',
      'limit': limit,
    });
    final raw = data['lines'];
    if (raw is! List) {
      return const <String>[];
    }
    return <String>[for (final line in raw) '$line'];
  }

  /// 本机设置（显示名等）。
  Future<Map<String, dynamic>> settings() async {
    return _data(<String, dynamic>{'cmd': 'settings.get'});
  }

  /// 开关「允许主端键鼠接管本机」。
  Future<Map<String, dynamic>> setDeskflowAllow(bool value) {
    return _data(<String, dynamic>{
      'cmd': 'settings.set',
      'patch': <String, dynamic>{'deskflowAllow': value},
    });
  }

  /// 把配对串转交给 daemon 认领终端，避免 UI 自己造出第二条身份。
  ///
  /// 返回的凭据摘要里 `restartRequired` 为 true：daemon 的运行中连接是在构造时
  /// 绑定凭据的，配对落盘后要重启 daemon 才会换身份。控制台窗口的 `role=chat`
  /// 读的是另一份凭据（`agent/chat/credentials.json`），不会因这次配对自动切换。
  Future<Map<String, dynamic>> claimPairing(String link) async {
    return _data(<String, dynamic>{'cmd': 'pair.claim', 'link': link});
  }

  /// 本机能力清单（id / description / write / risk / parameters）。
  Future<List<Map<String, dynamic>>> capabilities() => _client.capabilities();

  /// canonical 能力目录（完整 spec + 运行期可用性）；旧 daemon 不支持时返回空。
  Future<List<Map<String, dynamic>>> capabilityCatalog() =>
      _client.capabilityCatalog();

  /// 直接执行一个本机能力。
  ///
  /// 写操作必须先由界面确认，再带 [confirmed] 调用；daemon 会拒绝未确认的写。
  Future<Map<String, dynamic>> invokeCapability(
    String id, {
    Map<String, dynamic> args = const <String, dynamic>{},
    bool confirmed = false,
  }) => _client.invokeCapability(id, args: args, confirmed: confirmed);

  /// 订阅 daemon 推送；返回的句柄关闭时断开长连接。
  ///
  /// 注意：只推「变化」帧，初始快照请自己调 [status] / [tasks] 拉一次。
  Future<AgentDaemonSubscription> subscribe() => _client.subscribe();

  Future<Map<String, dynamic>> _data(Map<String, dynamic> request) async {
    final response = await send(request);
    if (response['ok'] != true) {
      throw StateError('控制面错误：${response['error'] ?? '未知错误'}');
    }
    final data = response['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }
}
