import 'capability_catalog.dart';
import 'capability_sessions.dart';
import 'capability_spec.dart';
import 'capability_types.dart';

typedef CapabilityHandler = Future<CapabilityResult> Function(
  CapabilityContext context,
  Map<String, dynamic> args,
);

/// 运行期能力：纯数据 spec + 执行器，有状态能力另带会话钩子。
class CapabilityDescriptor {
  const CapabilityDescriptor({
    required this.spec,
    required this.run,
    this.session,
    this.execution = CapabilityExecution.local,
  });

  final CapabilitySpec spec;
  final CapabilityHandler run;

  /// `spec.stateful` 为真时由宿主调用；为空表示该能力没有实现会话控制。
  final CapabilitySessionHandler? session;

  /// 执行位置：本机 / 运行时 / 主终端代理。
  final CapabilityExecution execution;
}

/// 终端专属能力包：一台/一类终端额外提供的能力。
///
/// `id` 是稳定标识（例如 `macos_media`），必须能安全地拼进能力 id：
/// `terminal.<pack.id>.<action>`。禁止使用 terminalId / hostname 等运行期值。
class TerminalCapabilityPack {
  TerminalCapabilityPack({
    required this.id,
    required this.title,
    required this.capabilities,
    this.version = '1.0.0',
    this.trust = CapabilityTrust.firstParty,
    this.platforms = const <String>{},
    this.terminalKinds = const <String>{},
  });

  final String id;
  final String title;
  final String version;
  final CapabilityTrust trust;

  /// 空集表示所有平台；否则只在这些平台声明。
  final Set<String> platforms;

  /// 空集表示所有终端形态；否则只在这些形态声明（desktop / nas / mobile ...）。
  final Set<String> terminalKinds;
  final List<CapabilityDescriptor> capabilities;

  static final RegExp _idPattern = RegExp(r'^[a-z][a-z0-9_]*$');

  /// 校验包本身与包内能力 id；返回问题列表。
  List<String> validate() {
    final issues = <String>[];
    if (!_idPattern.hasMatch(id)) {
      issues.add('能力包 id 必须是 [a-z][a-z0-9_]*：$id');
    }
    if (title.trim().isEmpty) {
      issues.add('能力包标题不能为空：$id');
    }
    if (capabilities.isEmpty) {
      issues.add('能力包至少声明一条能力：$id');
    }
    final prefix = 'terminal.$id.';
    for (final descriptor in capabilities) {
      final capabilityId = descriptor.spec.id;
      if (!capabilityId.startsWith(prefix)) {
        issues.add('$capabilityId 必须以 $prefix 开头');
      }
      if (descriptor.spec.namespace != CapabilityNamespace.terminal) {
        issues.add('$capabilityId 的命名空间必须是 terminal');
      }
      if (descriptor.execution != CapabilityExecution.local) {
        issues.add('$capabilityId 只能是 local 执行');
      }
    }
    return issues;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'version': version,
    'trust': trust.wire,
    if (platforms.isNotEmpty) 'platforms': platforms.toList()..sort(),
    if (terminalKinds.isNotEmpty)
      'terminalKinds': terminalKinds.toList()..sort(),
    'capabilities': <String>[
      for (final descriptor in capabilities) descriptor.spec.id,
    ],
  };
}

/// 能力注册表：canonical id、别名与 toolName 的唯一真源。
///
/// 每个进程一个实例；不跨进程共享。
class CapabilityRegistry {
  CapabilityRegistry({this.validate = true});

  /// 注册时是否执行 [CapabilitySpec.validate]。
  final bool validate;

  final Map<String, CapabilityDescriptor> _byId =
      <String, CapabilityDescriptor>{};
  final Map<String, String> _aliasToId = <String, String>{};
  final Map<String, String> _toolNameToId = <String, String>{};
  final Map<String, TerminalCapabilityPack> _terminalPacks =
      <String, TerminalCapabilityPack>{};

  void register(CapabilityDescriptor descriptor) {
    final spec = descriptor.spec;
    if (validate) {
      final issues = spec.validate();
      if (issues.isNotEmpty) {
        throw StateError('能力 ${spec.id} 描述不合法：${issues.join('；')}');
      }
    }
    if (_byId.containsKey(spec.id)) {
      throw StateError('能力重复注册：${spec.id}');
    }
    // canonical id 撞上已有别名时，`find()` 会按 id 命中新 spec，而
    // `canonicalIdOfAlias()` 仍指向旧 spec —— 同一个字符串两种答案，直接拒绝。
    final shadowedAlias = _aliasToId[spec.id];
    if (shadowedAlias != null) {
      throw StateError('能力 id 与已有别名冲突：${spec.id} 已是 $shadowedAlias 的别名');
    }
    final takenToolName = _toolNameToId[spec.toolName];
    if (takenToolName != null && takenToolName != spec.id) {
      throw StateError('toolName 冲突：${spec.toolName} 已被 $takenToolName 使用');
    }
    for (final alias in spec.aliases) {
      if (alias == spec.id) {
        continue;
      }
      final existing = _byId.containsKey(alias) ? alias : _aliasToId[alias];
      if (existing != null && existing != spec.id) {
        throw StateError('能力别名冲突：$alias 已被 $existing 使用');
      }
    }
    _byId[spec.id] = descriptor;
    _toolNameToId[spec.toolName] = spec.id;
    for (final alias in spec.aliases) {
      if (alias != spec.id) {
        _aliasToId[alias] = spec.id;
      }
    }
  }

  /// 注册多条能力；任一失败会抛出 [StateError]。
  void registerAll(Iterable<CapabilityDescriptor> descriptors) {
    for (final descriptor in descriptors) {
      register(descriptor);
    }
  }

  /// 注册一个终端专属能力包；包内能力与普通能力共用同一张表。
  ///
  /// 冲突规则：包 id 不能重复，包内能力不能覆盖任何已存在的 canonical id。
  void registerTerminalPack(TerminalCapabilityPack pack) {
    final issues = pack.validate();
    if (issues.isNotEmpty) {
      throw StateError('终端能力包 ${pack.id} 描述不合法：${issues.join('；')}');
    }
    if (_terminalPacks.containsKey(pack.id)) {
      throw StateError('终端能力包重复注册：${pack.id}');
    }
    for (final descriptor in pack.capabilities) {
      if (_byId.containsKey(descriptor.spec.id) ||
          _aliasToId.containsKey(descriptor.spec.id)) {
        throw StateError('终端能力包 ${pack.id} 覆盖了已有能力：${descriptor.spec.id}');
      }
    }
    for (final descriptor in pack.capabilities) {
      register(descriptor);
    }
    _terminalPacks[pack.id] = pack;
  }

  Iterable<TerminalCapabilityPack> get terminalPacks => _terminalPacks.values;

  Iterable<CapabilityDescriptor> get descriptors => _byId.values;

  int get length => _byId.length;

  /// 按 canonical id 或别名查找。
  CapabilityDescriptor? find(String id) {
    final direct = _byId[id];
    if (direct != null) {
      return direct;
    }
    final canonical = _aliasToId[id];
    return canonical == null ? null : _byId[canonical];
  }

  /// 别名对应的 canonical id；不是别名时返回 null。
  String? canonicalIdOfAlias(String id) => _aliasToId[id];

  /// 稳定排序：先按命名空间，再按 id。
  List<CapabilityDescriptor> sorted() {
    final list = _byId.values.toList();
    list.sort((a, b) {
      final namespace = a.spec.namespace.index.compareTo(
        b.spec.namespace.index,
      );
      if (namespace != 0) {
        return namespace;
      }
      return a.spec.id.compareTo(b.spec.id);
    });
    return list;
  }

  List<String> validateAllForDocs() {
    final issues = <String>[];
    for (final descriptor in sorted()) {
      for (final issue in descriptor.spec.validateForDocs()) {
        issues.add('${descriptor.spec.id}: $issue');
      }
    }
    return issues;
  }
}

/// 一条「spec + 运行期可用性」，能力列表 / 文档 / 控制面共用。
class CapabilityCatalogEntry {
  const CapabilityCatalogEntry({
    required this.spec,
    required this.availability,
    this.execution = CapabilityExecution.local,
  });

  final CapabilitySpec spec;
  final CapabilityAvailability availability;
  final CapabilityExecution execution;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'spec': spec.toJson(),
    'availability': availability.toJson(),
    'execution': execution.wire,
  };
}

/// `terminal.<pack>.<action>` → `<pack>`；不是终端专属 id 时返回 null。
String? terminalPackIdOf(String id) {
  const prefix = 'terminal.';
  if (!id.startsWith(prefix)) {
    return null;
  }
  final rest = id.substring(prefix.length);
  final dot = rest.indexOf('.');
  if (dot <= 0) {
    return null;
  }
  return rest.substring(0, dot);
}

typedef CapabilityAvailabilityResolver = CapabilityAvailability Function(
  CapabilitySpec spec,
  CapabilityEnvironment environment,
);

/// 默认可用性：平台、本机开关、桌面会话、权限与有状态能力。
CapabilityAvailability resolveDefaultAvailability(
  CapabilitySpec spec,
  CapabilityEnvironment environment,
) {
  if (!environment.policy.isEnabled(spec.id)) {
    return const CapabilityAvailability.unavailable(
      CapabilityErrorCodes.disabledByPolicy,
      hint: '在设置里重新开启该能力',
    );
  }
  if (spec.platforms.isNotEmpty &&
      environment.platform != 'any' &&
      !spec.platforms.contains(environment.platform)) {
    return CapabilityAvailability.unavailable(
      CapabilityErrorCodes.unsupportedPlatform,
      hint: '仅支持：${spec.platforms.join(' / ')}',
    );
  }
  if (spec.requiresDesktopSession && !environment.desktopSession) {
    return const CapabilityAvailability.unavailable(
      CapabilityErrorCodes.noDesktopSession,
      hint: '需要在本机登录的桌面会话中运行',
    );
  }
  final missing = spec.permissions.difference(environment.permissions);
  // catalog 模式是静态目录：不声明本机权限，也不因为本机没授权就把能力标灰。
  if (environment.mode != 'catalog' && missing.isNotEmpty) {
    return CapabilityAvailability.unavailable(
      CapabilityErrorCodes.permissionMissing,
      hint: '在系统设置里授予权限：${missing.map(_permissionLabel).join(' / ')}',
    );
  }
  if (spec.stateful && !environment.daemonPresent) {
    return const CapabilityAvailability.unavailable(
      CapabilityErrorCodes.daemonRequired,
      hint: '有状态能力需要 daemon 在场',
    );
  }
  return const CapabilityAvailability.available();
}

/// 权限名的中文说明：可用性提示会直接展示给用户，不能只丢英文 key。
String _permissionLabel(String permission) {
  switch (permission) {
    case 'screen-recording':
      return '屏幕录制（macOS：隐私与安全性 → 屏幕录制）';
    case 'accessibility':
      return '辅助功能';
    case 'notifications':
      return '通知';
    default:
      return permission;
  }
}

/// 能力宿主：注册表 + 环境 + 策略，负责可用性判定、调用分发与会话记账。
class CapabilityHost {
  CapabilityHost({
    required this.registry,
    this.environment = const CapabilityEnvironment(),
    CapabilityAvailabilityResolver? availabilityResolver,
    CapabilitySessions? sessions,
  }) : _availabilityResolver =
           availabilityResolver ?? resolveDefaultAvailability,
       sessions = sessions ?? CapabilitySessions();

  final CapabilityRegistry registry;
  final CapabilityEnvironment environment;
  final CapabilityAvailabilityResolver _availabilityResolver;

  /// 有状态能力的会话账本：每个宿主进程一份；CLI 本地模式不持有会话。
  final CapabilitySessions sessions;

  /// 当前目录版本；终端与设备用它对齐内置字典。
  String get catalogVersion => capabilityCatalogVersion(
    registry.descriptors.map((descriptor) => descriptor.spec),
  );

  CapabilityAvailability availability(String id) {
    final descriptor = registry.find(id);
    if (descriptor == null) {
      return const CapabilityAvailability.unavailable(
        CapabilityErrorCodes.unknownCapability,
        hint: '检查能力 id 或运行 cap list 查看可用能力',
      );
    }
    final execution = descriptor.execution;
    if (execution == CapabilityExecution.owner && !environment.ownerOnline) {
      return const CapabilityAvailability.unavailable(
        CapabilityErrorCodes.ownerOffline,
        hint: '主终端不在线；等主终端连接后再试',
      );
    }
    final packId = terminalPackIdOf(descriptor.spec.id);
    final packs = environment.capabilityPacks;
    // null = 本机宿主不校验（注册了什么包就是什么包）；
    // 非 null 用于「查看另一台终端」时判断它声明了哪些包。
    if (packId != null && packs != null && !packs.contains(packId)) {
      return const CapabilityAvailability.unavailable(
        CapabilityErrorCodes.packMissing,
        hint: '这台终端没有声明该能力包',
      );
    }
    return _availabilityResolver(descriptor.spec, environment);
  }

  /// 全部能力（含不可用），稳定排序。
  List<CapabilityCatalogEntry> catalog() => <CapabilityCatalogEntry>[
    for (final descriptor in registry.sorted())
      CapabilityCatalogEntry(
        spec: descriptor.spec,
        availability: availability(descriptor.spec.id),
        execution: descriptor.execution,
      ),
  ];

  List<CapabilityCatalogEntry> availableCatalog() => <CapabilityCatalogEntry>[
    for (final entry in catalog())
      if (entry.availability.available) entry,
  ];

  /// 暴露面策略；返回非 null 表示当前策略不允许。
  String? exposureBlockReason(
    CapabilitySpec spec,
    CapabilityExposure exposure,
  ) {
    if (!spec.exposures.contains(exposure)) {
      return CapabilityErrorCodes.disabledByPolicy;
    }
    final policy = environment.policy;
    if (spec.namespace == CapabilityNamespace.native &&
        exposure == CapabilityExposure.remote &&
        !policy.allowNativeRemote) {
      return CapabilityErrorCodes.disabledByPolicy;
    }
    if (spec.namespace == CapabilityNamespace.plugin &&
        exposure == CapabilityExposure.script &&
        !policy.allowThirdPartyScript) {
      return CapabilityErrorCodes.disabledByPolicy;
    }
    return null;
  }

  /// 调用一次能力：可用性 → 暴露面 → 审批 → 执行。
  ///
  /// 有状态能力不能这样调用：返回 `session_required`，让调用方改走
  /// [startSession] / [sessionStatus] / [stopSession]。
  ///
  /// 门禁只看本方法的 [confirmed] / [token] 参数，[CapabilityContext] 里的
  /// `confirmed` 不参与判定（避免调用方以为写进 context 就算确认过了）。
  Future<CapabilityResult> invoke(
    String id,
    Map<String, dynamic> args, {
    CapabilityContext? context,
    CapabilityExposure exposure = CapabilityExposure.cli,
    bool confirmed = false,
    String? token,
  }) async {
    final gate = _authorize(
      id,
      exposure: exposure,
      confirmed: confirmed,
      token: token,
      context: context,
    );
    if (gate.failure != null) {
      return gate.failure!;
    }
    final descriptor = gate.descriptor!;
    if (descriptor.spec.stateful) {
      return CapabilityResult.failure(
        CapabilityErrorCodes.sessionRequired,
        message:
            '${descriptor.spec.id} 是有状态能力：'
            '用 cap session start <id> 启动，再 status / stop',
      );
    }
    return _execute(descriptor, gate.context!, args);
  }

  /// 启动一次有状态会话；返回 `data.sessionId` 供后续 status / stop 使用。
  Future<CapabilityResult> startSession(
    String id,
    Map<String, dynamic> args, {
    CapabilityContext? context,
    CapabilityExposure exposure = CapabilityExposure.cli,
    bool confirmed = false,
    String? token,
  }) async {
    final gate = _authorize(
      id,
      exposure: exposure,
      confirmed: confirmed,
      token: token,
      context: context,
    );
    if (gate.failure != null) {
      return gate.failure!;
    }
    final descriptor = gate.descriptor!;
    final spec = descriptor.spec;
    if (!spec.stateful) {
      return CapabilityResult.failure(
        CapabilityErrorCodes.invalidArguments,
        message: '${spec.id} 不是有状态能力，直接 cap invoke 即可',
      );
    }
    final handler = descriptor.session;
    if (handler == null) {
      return CapabilityResult.failure(
        CapabilityErrorCodes.notImplemented,
        message: '${spec.id} 没有实现会话控制',
      );
    }
    final sessionId = sessions.nextId();
    final result = await _guard(
      () => handler.start(
        gate.context!,
        sessionId,
        Map<String, dynamic>.from(args),
      ),
    );
    if (!result.ok) {
      // 启动失败也要让能力自己回收可能已占用的资源：失败不记账，
      // 宿主退出时的 closeSessions() 扫不到它。
      await _guard(() => handler.stop(gate.context!, sessionId));
      return result;
    }
    sessions.create(
      id: sessionId,
      capabilityId: spec.id,
      state: _sessionStateOf(result) ?? CapabilitySessionState.running,
      data: result.data,
    );
    return _withSessionId(result, sessionId);
  }

  /// 查询一次会话；只有会话所属能力实现了钩子才能查。
  Future<CapabilityResult> sessionStatus(
    String sessionId, {
    CapabilityContext? context,
  }) async {
    final lookup = _findSession(sessionId);
    if (lookup.failure != null) {
      return lookup.failure!;
    }
    final result = await _guard(
      () => lookup.handler!.status(
        context ?? _defaultSessionContext(lookup.descriptor!),
        sessionId,
      ),
    );
    if (result.ok) {
      final state = _sessionStateOf(result);
      sessions.update(
        sessionId,
        state: state,
        message: result.message.isEmpty ? null : result.message,
        data: result.data,
      );
    } else if (result.code == CapabilityErrorCodes.unknownSession) {
      sessions.remove(sessionId);
    }
    return _withSessionId(result, sessionId);
  }

  /// 停止一次会话；已结束的会话直接回当前状态（幂等）。
  Future<CapabilityResult> stopSession(
    String sessionId, {
    CapabilityContext? context,
  }) async {
    final lookup = _findSession(sessionId);
    if (lookup.failure != null) {
      return lookup.failure!;
    }
    final session = sessions.find(sessionId)!;
    if (!session.active) {
      return CapabilityResult.ok(
        message: '会话已结束',
        data: <String, Object?>{
          'sessionId': sessionId,
          'state': session.state.wire,
        },
      );
    }
    final result = await _guard(
      () => lookup.handler!.stop(
        context ?? _defaultSessionContext(lookup.descriptor!),
        sessionId,
      ),
    );
    if (result.ok) {
      sessions.update(
        sessionId,
        state: _sessionStateOf(result) ?? CapabilitySessionState.stopped,
        message: result.message.isEmpty ? null : result.message,
        data: result.data,
      );
    } else if (result.code == CapabilityErrorCodes.unknownSession) {
      sessions.remove(sessionId);
    }
    return _withSessionId(result, sessionId);
  }

  /// 列出本宿主持有的会话（含已结束的，稳定排序）。
  List<CapabilitySession> listSessions() => sessions.list();

  /// 宿主退出前停掉所有还在跑的会话，避免遗留子进程/临时文件。
  Future<void> closeSessions() async {
    for (final session in sessions.active.toList()) {
      await stopSession(session.id);
    }
  }

  Future<CapabilityResult> _execute(
    CapabilityDescriptor descriptor,
    CapabilityContext context,
    Map<String, dynamic> args,
  ) => _guard(() => descriptor.run(context, Map<String, dynamic>.from(args)));

  Future<CapabilityResult> _guard(
    Future<CapabilityResult> Function() action,
  ) async {
    try {
      return await action();
    } catch (error) {
      return CapabilityResult.failure(
        CapabilityErrorCodes.failed,
        message: '$error',
      );
    }
  }

  /// 统一前置校验：未知能力 → 可用性 → 暴露面 → 有状态宿主 → 审批。
  _InvocationGate _authorize(
    String id, {
    required CapabilityExposure exposure,
    required bool confirmed,
    String? token,
    CapabilityContext? context,
  }) {
    final descriptor = registry.find(id);
    if (descriptor == null) {
      return _InvocationGate.rejected(
        CapabilityResult.failure(
          CapabilityErrorCodes.unknownCapability,
          message: '未知能力：$id',
        ),
      );
    }
    final spec = descriptor.spec;
    final availability = this.availability(spec.id);
    if (!availability.available) {
      return _InvocationGate.rejected(
        CapabilityResult.failure(
          availability.reason,
          message: availability.hint ?? '能力当前不可用：${spec.id}',
        ),
      );
    }
    final blocked = exposureBlockReason(spec, exposure);
    if (blocked != null) {
      return _InvocationGate.rejected(
        CapabilityResult.failure(
          blocked,
          message: '当前策略不允许通过 ${exposure.wire} 调用 ${spec.id}',
        ),
      );
    }
    if (spec.stateful &&
        exposure == CapabilityExposure.cli &&
        !environment.daemonPresent) {
      return _InvocationGate.rejected(
        const CapabilityResult.failure(
          CapabilityErrorCodes.daemonRequired,
          message: '有状态能力需要 daemon，CLI 本地模式不可用',
        ),
      );
    }
    switch (spec.approval) {
      case ApprovalPolicy.none:
        break;
      case ApprovalPolicy.token:
        // 这里只校验「有没有令牌」；令牌内容由签发方核对
        // （例如 RuntimeEngine 用它比对本次任务的 writeOps 白名单）。
        if ((token ?? '').isEmpty) {
          return _InvocationGate.rejected(
            const CapabilityResult.failure(
              CapabilityErrorCodes.denied,
              message: '该能力需要审批令牌',
            ),
          );
        }
        break;
      case ApprovalPolicy.local:
      case ApprovalPolicy.server:
      case ApprovalPolicy.localOrServer:
        if (!confirmed) {
          return _InvocationGate.rejected(
            const CapabilityResult.failure(
              CapabilityErrorCodes.confirmationRequired,
              message: '该能力需要先确认',
            ),
          );
        }
    }
    return _InvocationGate.ready(
      descriptor,
      context ??
          CapabilityContext(
            platform: environment.platform,
            mode: spec.write ? 'write' : 'read',
            exposure: exposure,
            confirmed: confirmed,
          ),
    );
  }

  /// 会话查询/停止的定位：会话存在，且所属能力仍然实现了会话钩子。
  ({
    CapabilityDescriptor? descriptor,
    CapabilitySessionHandler? handler,
    CapabilityResult? failure,
  })
  _findSession(String sessionId) {
    final session = sessions.find(sessionId);
    if (session == null) {
      return (
        descriptor: null,
        handler: null,
        failure: CapabilityResult.failure(
          CapabilityErrorCodes.unknownSession,
          message: '未知会话：$sessionId',
        ),
      );
    }
    final descriptor = registry.find(session.capabilityId);
    final handler = descriptor?.session;
    if (descriptor == null || handler == null) {
      return (
        descriptor: null,
        handler: null,
        failure: CapabilityResult.failure(
          CapabilityErrorCodes.notImplemented,
          message: '${session.capabilityId} 没有实现会话控制',
        ),
      );
    }
    return (descriptor: descriptor, handler: handler, failure: null);
  }

  CapabilityContext _defaultSessionContext(CapabilityDescriptor descriptor) =>
      CapabilityContext(
        platform: environment.platform,
        mode: descriptor.spec.write ? 'write' : 'read',
        exposure: CapabilityExposure.cli,
      );

  CapabilitySessionState? _sessionStateOf(CapabilityResult result) {
    final data = result.data;
    if (data is Map) {
      return CapabilitySessionState.tryParse(data['state']);
    }
    return null;
  }

  CapabilityResult _withSessionId(CapabilityResult result, String sessionId) {
    final data = result.data;
    final merged = data is Map
        ? <String, dynamic>{
            'sessionId': sessionId,
            ...Map<String, dynamic>.from(data),
          }
        : <String, dynamic>{
            'sessionId': sessionId,
            if (data != null) 'value': data,
          };
    return CapabilityResult(
      ok: result.ok,
      code: result.code,
      message: result.message,
      data: merged,
      meta: result.meta,
    );
  }
}

/// [_authorize] 的结果：要么拿到可执行描述符 + 上下文，要么带着统一失败。
class _InvocationGate {
  const _InvocationGate.ready(this.descriptor, this.context) : failure = null;

  const _InvocationGate.rejected(this.failure)
    : descriptor = null,
      context = null;

  final CapabilityDescriptor? descriptor;
  final CapabilityContext? context;
  final CapabilityResult? failure;
}
