import 'native_plugin_supervisor.dart';
import 'plugin_action.dart';

const String nativeCaptureSessionKind = 'native.sidecar';

/// `native.start`：启动/复用插件 sidecar，并把会话句柄写进页面 state。
final class NativeStartHandler
    implements
        PluginActionHandler,
        PluginActionPermissionAware,
        PluginActionTimeoutAware {
  @override
  String get id => 'native.start';

  @override
  Set<String> get requiredPermissions => const <String>{'native'};

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final manifest = context.manifest;
    if (manifest == null || manifest.native == null) {
      return const PluginActionResult.failure(
        '插件没有声明 native sidecar',
        code: 'native_missing',
      );
    }
    try {
      final session = await NativePluginSupervisor.instance.acquire(
        manifest: manifest,
        dataDirectory: context.dataDirectory,
        events: context.events,
      );
      final handle = context.openSession(
        kind: nativeCaptureSessionKind,
        value: session,
        onDispose: () => NativePluginSupervisor.instance.release(session),
      );
      return PluginActionResult(
        state: <String, Object?>{
          'sessionId': handle.id,
          'pid': session.pid,
          'running': session.running,
        },
        toast: '原生插件已启动',
      );
    } on NativeSidecarException catch (error) {
      return PluginActionResult.failure(error.message, code: 'native_failed');
    }
  }
}

/// `native.call`：向当前会话的 sidecar 发命令。
final class NativeCallHandler
    implements
        PluginActionHandler,
        PluginActionPermissionAware,
        PluginActionTimeoutAware {
  @override
  String get id => 'native.call';

  @override
  Set<String> get requiredPermissions => const <String>{'native'};

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final command = _text(params['command']);
    if (command == null) {
      return const PluginActionResult.failure('缺少 command', code: 'bad_params');
    }
    final session = _session(context, params['id']);
    if (session == null) {
      return const PluginActionResult.failure(
        '原生会话不存在，请先启动',
        code: 'not_found',
      );
    }
    final rawParams = params['params'];
    final commandParams = rawParams is Map
        ? <String, Object?>{
            for (final entry in rawParams.entries)
              if (entry.key is String) entry.key as String: entry.value,
          }
        : const <String, Object?>{};
    try {
      final result = await session.call(command, commandParams);
      return PluginActionResult(
        ok: result.ok,
        code: result.code,
        message: result.message,
        state: <String, Object?>{
          'response': result.state,
          'running': session.running,
        },
      );
    } on NativeSidecarException catch (error) {
      return PluginActionResult.failure(error.message, code: 'native_failed');
    }
  }
}

/// `native.stop`：关闭原生会话并停止 sidecar。
final class NativeStopHandler
    implements
        PluginActionHandler,
        PluginActionPermissionAware,
        PluginActionTimeoutAware {
  @override
  String get id => 'native.stop';

  @override
  Set<String> get requiredPermissions => const <String>{'native'};

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params['id']);
    if (session == null) {
      return const PluginActionResult(
        ok: false,
        code: 'not_found',
        message: '当前没有正在运行的原生会话',
      );
    }
    await NativePluginSupervisor.instance.stopForPlugin(
      context.pluginId,
      reason: '插件请求停止',
    );
    return const PluginActionResult(toast: '原生插件已停止');
  }
}

/// `native.status`：读取 sidecar 诊断。
final class NativeStatusHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  @override
  String get id => 'native.status';

  @override
  Set<String> get requiredPermissions => const <String>{'native'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = _session(context, params['id']);
    if (session == null) {
      return const PluginActionResult(
        state: <String, Object?>{'running': false, 'diagnostics': null},
      );
    }
    final diagnostics = await session.diagnostics();
    return PluginActionResult(
      state: <String, Object?>{
        'running': session.running,
        'diagnostics': diagnostics,
      },
    );
  }
}

NativeSidecarSession? _session(PluginInvocationContext context, Object? rawId) {
  final requested = rawId is String ? rawId.trim() : '';
  if (requested.isNotEmpty) {
    return context.sessionValue<NativeSidecarSession>(
      requested,
      kind: nativeCaptureSessionKind,
    );
  }
  final sessions = context.sessions;
  if (sessions == null) {
    return null;
  }
  for (final handle in sessions.handles) {
    if (handle.pluginId == context.pluginId &&
        handle.kind == nativeCaptureSessionKind) {
      final value = handle.value;
      return value is NativeSidecarSession ? value : null;
    }
  }
  return null;
}

String? _text(Object? raw) {
  final text = raw is String ? raw.trim() : '';
  return text.isEmpty ? null : text;
}
