import 'audio_synth.dart';
import 'input_keyboard_capture.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// 启动全局键盘捕获，并把会话交给 keyGrid 的状态通道。
final class InputKeyboardStartHandler
    implements
        PluginActionHandler,
        PluginActionPermissionAware,
        PluginActionTimeoutAware {
  InputKeyboardStartHandler({this.port});

  final KeyboardCapturePort? port;

  @override
  String get id => 'input.keyboard.start';

  @override
  Set<String> get requiredPermissions => const <String>{
    'input.keyboard',
    'audio.output',
  };

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final session = KeyboardCaptureSession(
      pluginId: context.pluginId,
      port: port,
    );
    final started = await session.start();
    if (!started) {
      return const PluginActionResult.failure(
        '键盘捕获启动失败：请检查原生权限或音频设备',
        code: 'capture_failed',
      );
    }
    try {
      final handle = context.openSession(
        kind: 'input.keyboard',
        value: session,
        onDispose: session.dispose,
      );
      return PluginActionResult(
        state: <String, Object?>{
          'sessionId': handle.id,
          'captureSession': handle.id,
          'pressedCount': 0,
        },
        toast: '键盘捕获已开启',
      );
    } on PluginSessionException catch (error) {
      await session.dispose(reason: '无法建立会话');
      return PluginActionResult.failure(error.message, code: 'session_failed');
    }
  }
}

/// 停止全局键盘捕获；不传 id 时关闭当前插件的捕获会话。
final class InputKeyboardStopHandler
    implements
        PluginActionHandler,
        PluginActionPermissionAware,
        PluginActionTimeoutAware {
  @override
  String get id => 'input.keyboard.stop';

  @override
  Set<String> get requiredPermissions => const <String>{'input.keyboard'};

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final id = _sessionId(context, params['id']);
    if (id == null) {
      return const PluginActionResult(
        ok: false,
        code: 'not_found',
        message: '当前没有正在运行的键盘捕获',
      );
    }
    final closed = await context.closeSession(id);
    if (!closed) {
      return const PluginActionResult(
        ok: false,
        code: 'not_found',
        message: '键盘捕获会话不存在或不属于当前插件',
      );
    }
    return const PluginActionResult(
      state: <String, Object?>{'pressedCount': 0},
      toast: '键盘已归还系统',
    );
  }
}

/// 读取捕获会话的原生快照。
final class InputKeyboardDiagnosticsHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  @override
  String get id => 'input.keyboard.diagnostics';

  @override
  Set<String> get requiredPermissions => const <String>{'input.keyboard'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final id = _sessionId(context, params['id']);
    if (id == null) {
      return const PluginActionResult(
        state: <String, Object?>{'diagnostics': null},
      );
    }
    final value = context.sessionValue<KeyboardCaptureSession>(
      id,
      kind: 'input.keyboard',
    );
    final snapshot = await value?.diagnostics();
    return PluginActionResult(
      state: <String, Object?>{'diagnostics': snapshot},
    );
  }
}

/// 打开通用合成音频设备。
final class AudioSynthStartHandler
    implements
        PluginActionHandler,
        PluginActionPermissionAware,
        PluginActionTimeoutAware {
  AudioSynthStartHandler({this.port});

  final SynthAudioPort? port;

  @override
  String get id => 'audio.synth.start';

  @override
  Set<String> get requiredPermissions => const <String>{'audio.output'};

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final audio = port ?? SystemSynthAudioPort();
    try {
      final started = await audio.start(
        volume: _optionalVolume(params['volume']),
        instrument: _optionalText(params['instrument']),
      );
      if (!started) {
        return const PluginActionResult.failure(
          '音频设备打开失败',
          code: 'audio_failed',
        );
      }
      return const PluginActionResult(toast: '音频已就绪');
    } on ArgumentError catch (error) {
      return PluginActionResult.failure(
        error.message?.toString() ?? '音色不合法',
        code: 'invalid_instrument',
      );
    } catch (error) {
      return PluginActionResult.failure(
        '音频设备打开失败：$error',
        code: 'audio_failed',
      );
    }
  }
}

/// 关闭通用合成音频设备。
final class AudioSynthStopHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  AudioSynthStopHandler({this.port});

  final SynthAudioPort? port;

  @override
  String get id => 'audio.synth.stop';

  @override
  Set<String> get requiredPermissions => const <String>{'audio.output'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    await (port ?? SystemSynthAudioPort()).stop();
    return const PluginActionResult(toast: '音频已关闭');
  }
}

/// 播放一个音符。
final class AudioSynthNoteOnHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  AudioSynthNoteOnHandler({this.port});

  final SynthAudioPort? port;

  @override
  String get id => 'audio.synth.note_on';

  @override
  Set<String> get requiredPermissions => const <String>{'audio.output'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final vk = params['vk'];
    if (vk is! int || vk < 0 || vk > 255) {
      return const PluginActionResult.failure(
        'vk 必须是 0~255 的虚拟键码',
        code: 'bad_params',
      );
    }
    final scan = params['scan'];
    final audio = port ?? SystemSynthAudioPort();
    try {
      await audio.noteOn(
        vk: vk,
        scan: scan is int ? scan : 0,
        volume: _optionalVolume(params['volume']),
      );
      return const PluginActionResult();
    } catch (error) {
      return PluginActionResult.failure('播放音符失败：$error', code: 'audio_failed');
    }
  }
}

/// 停止一个音符；当前原生音源为一次性采样，调用是空操作。
final class AudioSynthNoteOffHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  AudioSynthNoteOffHandler({this.port});

  final SynthAudioPort? port;

  @override
  String get id => 'audio.synth.note_off';

  @override
  Set<String> get requiredPermissions => const <String>{'audio.output'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final vk = params['vk'];
    if (vk is! int) {
      return const PluginActionResult.failure('缺少 vk', code: 'bad_params');
    }
    await (port ?? SystemSynthAudioPort()).noteOff(vk: vk);
    return const PluginActionResult();
  }
}

/// 切换合成音色。
final class AudioSynthSetInstrumentHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  AudioSynthSetInstrumentHandler({this.port});

  final SynthAudioPort? port;

  @override
  String get id => 'audio.synth.set_instrument';

  @override
  Set<String> get requiredPermissions => const <String>{'audio.output'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final instrument = _optionalText(params['instrument']);
    if (instrument == null) {
      return const PluginActionResult.failure(
        '缺少 instrument',
        code: 'bad_params',
      );
    }
    try {
      await (port ?? SystemSynthAudioPort()).setInstrument(instrument);
      return PluginActionResult(
        state: <String, Object?>{'instrument': instrument},
      );
    } on ArgumentError catch (error) {
      return PluginActionResult.failure(
        error.message?.toString() ?? '音色不合法',
        code: 'invalid_instrument',
      );
    }
  }
}

/// 设置合成音量（入参 0~100，原生使用 0~1）。
final class AudioSynthSetVolumeHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  AudioSynthSetVolumeHandler({this.port});

  final SynthAudioPort? port;

  @override
  String get id => 'audio.synth.set_volume';

  @override
  Set<String> get requiredPermissions => const <String>{'audio.output'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final volume = _optionalVolume(params['volume']);
    if (volume == null) {
      return const PluginActionResult.failure(
        '缺少 volume（0~100）',
        code: 'bad_params',
      );
    }
    await (port ?? SystemSynthAudioPort()).setVolume(volume);
    return PluginActionResult(state: <String, Object?>{'volume': volume});
  }
}

String? _sessionId(PluginInvocationContext context, Object? raw) {
  final requested = raw is String ? raw.trim() : '';
  if (requested.isNotEmpty) {
    return context.findSession(requested) == null ? null : requested;
  }
  final sessions = context.sessions;
  if (sessions == null) {
    return null;
  }
  for (final handle in sessions.handles) {
    if (handle.pluginId == context.pluginId &&
        handle.kind == 'input.keyboard') {
      return handle.id;
    }
  }
  return null;
}

double? _optionalVolume(Object? raw) {
  if (raw is! num) {
    return null;
  }
  final value = raw.toDouble();
  if (value < 0 || value > 100) {
    return null;
  }
  return (value / 100).clamp(0.0, 1.0);
}

String? _optionalText(Object? raw) {
  final text = raw is String ? raw.trim() : '';
  return text.isEmpty ? null : text;
}
