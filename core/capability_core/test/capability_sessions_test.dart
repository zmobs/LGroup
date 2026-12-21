import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:test/test.dart';

/// 有状态能力的一次可控实现：状态由测试直接改。
class _FakeSession {
  CapabilitySessionState state = CapabilitySessionState.running;
  final List<String> started = <String>[];
  final List<String> stopped = <String>[];
  Object? resultData;

  /// 设成非空时 start 返回这条失败（模拟「已占资源但启动失败」）。
  CapabilityResult? startFailure;

  CapabilityDescriptor descriptor({
    String id = 'native.screen.capture.interactive',
    ApprovalPolicy approval = ApprovalPolicy.local,
    bool stateful = true,
  }) => CapabilityDescriptor(
    spec: CapabilitySpec(
      id: id,
      namespace: CapabilityNamespace.fromId(id)!,
      trust: CapabilityTrust.system,
      title: '交互式截图',
      summary: '测试用有状态能力。',
      description: '测试用有状态能力。',
      parameters: const <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
      errors: const <String>[
        CapabilityErrorCodes.daemonRequired,
        CapabilityErrorCodes.failed,
      ],
      stateful: stateful,
      exposures: const <CapabilityExposure>{
        CapabilityExposure.cli,
        CapabilityExposure.remote,
        CapabilityExposure.ui,
      },
      approval: approval,
      requiresDesktopSession: true,
    ),
    run: (context, args) async => const CapabilityResult.ok(),
    session: CapabilitySessionHandler(
      start: (context, sessionId, args) async {
        started.add(sessionId);
        final failure = startFailure;
        if (failure != null) {
          return failure;
        }
        return CapabilityResult.ok(
          data: <String, Object?>{'state': state.wire, 'hint': '拖动选区'},
        );
      },
      status: (context, sessionId) async => CapabilityResult.ok(
        data: <String, Object?>{
          'state': state.wire,
          if (resultData != null) 'value': resultData,
        },
      ),
      stop: (context, sessionId) async {
        stopped.add(sessionId);
        state = CapabilitySessionState.stopped;
        return const CapabilityResult.ok(
          message: '会话已停止',
          data: <String, Object?>{'state': 'stopped'},
        );
      },
    ),
  );
}

CapabilityHost _host(
  List<CapabilityDescriptor> descriptors, {
  bool daemonPresent = true,
  CapabilityPolicy policy = const CapabilityPolicy(),
}) {
  final registry = CapabilityRegistry();
  registry.registerAll(descriptors);
  return CapabilityHost(
    registry: registry,
    environment: CapabilityEnvironment(
      platform: 'macos',
      permissions: const <String>{'screen-recording'},
      desktopSession: true,
      daemonPresent: daemonPresent,
      policy: policy,
    ),
  );
}

void main() {
  test('会话生命周期：start → status → completed → stop 幂等', () async {
    final fake = _FakeSession();
    final host = _host(<CapabilityDescriptor>[fake.descriptor()]);

    final started = await host.startSession(
      'native.screen.capture.interactive',
      const <String, dynamic>{},
      confirmed: true,
    );
    expect(started.ok, isTrue, reason: started.message);
    final data = started.data! as Map<String, dynamic>;
    final sessionId = data['sessionId'] as String;
    expect(sessionId, startsWith('sess_'));
    expect(data['state'], 'running');

    final running = await host.sessionStatus(sessionId);
    expect(running.ok, isTrue);
    expect((running.data! as Map<String, dynamic>)['state'], 'running');
    expect(host.listSessions().single.active, isTrue);

    // 会话完成：状态与结果写回账本。
    fake.state = CapabilitySessionState.completed;
    fake.resultData = <String, Object?>{'format': 'png', 'width': 20};
    final completed = await host.sessionStatus(sessionId);
    expect((completed.data! as Map<String, dynamic>)['state'], 'completed');
    final recorded = host.listSessions().single;
    expect(recorded.state, CapabilitySessionState.completed);
    expect(recorded.active, isFalse);
    expect((recorded.data! as Map<String, dynamic>)['value'], <String, Object?>{
      'format': 'png',
      'width': 20,
    });

    // 已结束的会话 stop 是幂等的：不改状态，也不调能力的 stop。
    final stopped = await host.stopSession(sessionId);
    expect(stopped.ok, isTrue);
    expect((stopped.data! as Map<String, dynamic>)['state'], 'completed');
    expect(fake.stopped, isEmpty);
  });

  test('运行中的会话 stop 会调用能力钩子并标记 stopped', () async {
    final fake = _FakeSession();
    final host = _host(<CapabilityDescriptor>[fake.descriptor()]);
    final started = await host.startSession(
      'native.screen.capture.interactive',
      const <String, dynamic>{},
      confirmed: true,
    );
    final sessionId =
        (started.data! as Map<String, dynamic>)['sessionId'] as String;

    final stopped = await host.stopSession(sessionId);
    expect(stopped.ok, isTrue);
    expect((stopped.data! as Map<String, dynamic>)['state'], 'stopped');
    expect(fake.stopped, <String>[sessionId]);
    expect(host.listSessions().single.state, CapabilitySessionState.stopped);
    expect(host.sessions.active, isEmpty);
  });

  test('启动失败会调用 stop 回收资源，且不记账', () async {
    final fake = _FakeSession()
      ..startFailure = const CapabilityResult.failure(
        CapabilityErrorCodes.failed,
        message: '选区窗口打不开',
      );
    final host = _host(<CapabilityDescriptor>[fake.descriptor()]);

    final result = await host.startSession(
      'native.screen.capture.interactive',
      const <String, dynamic>{},
      confirmed: true,
    );
    expect(result.ok, isFalse);
    expect(result.code, CapabilityErrorCodes.failed);
    expect(host.listSessions(), isEmpty);
    expect(fake.stopped, <String>[fake.started.single]);
  });

  test('未知会话返回 unknown_session', () async {
    final host = _host(<CapabilityDescriptor>[_FakeSession().descriptor()]);
    expect(
      (await host.sessionStatus('sess_missing')).code,
      CapabilityErrorCodes.unknownSession,
    );
    expect(
      (await host.stopSession('sess_missing')).code,
      CapabilityErrorCodes.unknownSession,
    );
  });

  test('非有状态能力不能走会话入口', () async {
    final fake = _FakeSession();
    final host = _host(<CapabilityDescriptor>[
      fake.descriptor(id: 'os.info', stateful: false),
    ]);
    final result = await host.startSession(
      'os.info',
      const <String, dynamic>{},
      confirmed: true,
    );
    expect(result.ok, isFalse);
    expect(result.code, CapabilityErrorCodes.invalidArguments);
  });

  test('声明有状态但没有会话钩子时返回 not_implemented', () async {
    final descriptor = _FakeSession().descriptor();
    final host = _host(<CapabilityDescriptor>[
      CapabilityDescriptor(spec: descriptor.spec, run: descriptor.run),
    ]);
    final result = await host.startSession(
      'native.screen.capture.interactive',
      const <String, dynamic>{},
      confirmed: true,
    );
    expect(result.code, CapabilityErrorCodes.notImplemented);
  });

  test('CLI 本地（无 daemon）启动有状态能力返回 daemon_required', () async {
    final fake = _FakeSession();
    final host = _host(<CapabilityDescriptor>[
      fake.descriptor(),
    ], daemonPresent: false);
    final result = await host.startSession(
      'native.screen.capture.interactive',
      const <String, dynamic>{},
      confirmed: true,
    );
    expect(result.code, CapabilityErrorCodes.daemonRequired);
    expect(fake.started, isEmpty);
  });

  test('有状态能力直接 invoke 返回 session_required', () async {
    final fake = _FakeSession();
    final host = _host(<CapabilityDescriptor>[fake.descriptor()]);
    final result = await host.invoke(
      'native.screen.capture.interactive',
      const <String, dynamic>{},
      confirmed: true,
    );
    expect(result.code, CapabilityErrorCodes.sessionRequired);
    expect(result.message, contains('cap session start'));
  });

  test('会话入口同样走审批：未确认拒绝，令牌策略缺 token 拒绝', () async {
    final local = _FakeSession();
    final localHost = _host(<CapabilityDescriptor>[local.descriptor()]);
    final denied = await localHost.startSession(
      'native.screen.capture.interactive',
      const <String, dynamic>{},
    );
    expect(denied.code, CapabilityErrorCodes.confirmationRequired);
    expect(local.started, isEmpty);

    final token = _FakeSession();
    final tokenHost = _host(<CapabilityDescriptor>[
      token.descriptor(approval: ApprovalPolicy.token),
    ]);
    final noToken = await tokenHost.startSession(
      'native.screen.capture.interactive',
      const <String, dynamic>{},
    );
    expect(noToken.code, CapabilityErrorCodes.denied);
    final withToken = await tokenHost.startSession(
      'native.screen.capture.interactive',
      const <String, dynamic>{},
      token: 'approved',
    );
    expect(withToken.ok, isTrue);
  });

  test('会话记录按开始时间稳定排序，closeSessions 停掉所有活跃会话', () async {
    final first = _FakeSession();
    final second = _FakeSession();
    final host = _host(<CapabilityDescriptor>[
      first.descriptor(id: 'native.screen.capture.interactive'),
      second.descriptor(id: 'native.screen.capture.other'),
    ]);
    await host.startSession(
      'native.screen.capture.interactive',
      const <String, dynamic>{},
      confirmed: true,
    );
    await host.startSession(
      'native.screen.capture.other',
      const <String, dynamic>{},
      confirmed: true,
    );
    expect(host.listSessions().map((item) => item.capabilityId), <String>[
      'native.screen.capture.interactive',
      'native.screen.capture.other',
    ]);

    await host.closeSessions();
    expect(host.sessions.active, isEmpty);
    expect(first.stopped, hasLength(1));
    expect(second.stopped, hasLength(1));
  });

  test('会话账本保留上限只淘汰已结束的旧会话', () {
    var tick = 0;
    final sessions = CapabilitySessions(
      clock: () => DateTime.utc(2026, 12, 14, 12, 0, tick++),
      maxRetained: 2,
    );
    final first = sessions.create(id: 'a', capabilityId: 'os.demo');
    sessions.update(first.id, state: CapabilitySessionState.completed);
    final second = sessions.create(id: 'b', capabilityId: 'os.demo');
    sessions.update(second.id, state: CapabilitySessionState.completed);
    sessions.create(id: 'c', capabilityId: 'os.demo');

    expect(sessions.length, 2);
    expect(sessions.find('a'), isNull);
    expect(sessions.find('c'), isNotNull);
  });
}
