import 'dart:async';
import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/audio_synth.dart';
import 'package:dobuilder_app_kit/services/plugins/input_audio_actions.dart';
import 'package:dobuilder_app_kit/services/plugins/input_keyboard_capture.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_state_channel.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:flutter_test/flutter_test.dart';

final class _FakeCapturePort implements KeyboardCapturePort {
  final StreamController<KeyboardCaptureEvent> controller =
      StreamController<KeyboardCaptureEvent>.broadcast();
  bool started = false;
  String? stopReason;

  @override
  Stream<KeyboardCaptureEvent> get events => controller.stream;

  @override
  Future<bool> start() async {
    started = true;
    return true;
  }

  @override
  Future<void> stop({String reason = ''}) async {
    stopReason = reason;
  }

  @override
  Future<Map<String, Object?>?> diagnostics() async {
    return <String, Object?>{'running': true, 'hookEvents': 3};
  }
}

final class _FakeSynthPort implements SynthAudioPort {
  double? lastVolume;
  String? lastInstrument;
  int? lastVk;
  int? lastScan;
  bool started = false;
  bool stopped = false;

  @override
  Future<bool> start({double? volume, String? instrument}) async {
    lastVolume = volume;
    lastInstrument = instrument;
    started = true;
    return true;
  }

  @override
  Future<void> stop() async {
    stopped = true;
  }

  @override
  Future<void> noteOn({required int vk, int scan = 0, double? volume}) async {
    lastVk = vk;
    lastScan = scan;
    lastVolume = volume;
  }

  @override
  Future<void> noteOff({required int vk}) async {}

  @override
  Future<void> setVolume(double volume) async {
    lastVolume = volume;
  }

  @override
  Future<void> setInstrument(String instrument) async {
    lastInstrument = instrument;
  }
}

void main() {
  test('键盘捕获会话把按键事件推给 keyGrid 状态通道', () async {
    final port = _FakeCapturePort();
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        InputKeyboardStartHandler(port: port),
        InputKeyboardStopHandler(),
        InputKeyboardDiagnosticsHandler(),
      ],
    );
    final dispatcher = registry.dispatcherFor(
      pluginId: 'com.dobuilder.demo',
      dataDirectory: Directory.systemTemp,
      permissions: const <String>{'input.keyboard', 'audio.output'},
    );

    final started = await dispatcher.dispatch(
      'input.keyboard.start',
      const <String, Object?>{},
    );
    expect(started.ok, isTrue, reason: started.message);
    expect(port.started, isTrue);
    final sessionId = started.state['sessionId'] as String;

    final provider = dispatcher as PluginStateChannelProvider;
    final channel = provider.channelFor(
      pluginId: 'com.dobuilder.demo',
      sessionId: sessionId,
      field: 'pressed',
    );
    expect(channel, isNotNull);

    port.controller.add(const KeyboardCaptureEvent(vk: 65, down: true));
    await Future<void>.delayed(Duration.zero);
    expect(channel!.value.value, contains('65'));

    port.controller.add(const KeyboardCaptureEvent(vk: 65, down: false));
    await Future<void>.delayed(Duration.zero);
    expect(channel.value.value, isEmpty);

    final diagnostics = await dispatcher.dispatch(
      'input.keyboard.diagnostics',
      const <String, Object?>{},
    );
    expect(diagnostics.ok, isTrue);
    expect((diagnostics.state['diagnostics'] as Map)['hookEvents'], 3);

    final stopped = await dispatcher.dispatch(
      'input.keyboard.stop',
      const <String, Object?>{},
    );
    expect(stopped.ok, isTrue);
    expect(port.stopReason, isNotNull);
    await port.controller.close();
  });

  test('通用音频动作转发到合成端口', () async {
    final port = _FakeSynthPort();
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        AudioSynthStartHandler(port: port),
        AudioSynthStopHandler(port: port),
        AudioSynthNoteOnHandler(port: port),
        AudioSynthNoteOffHandler(port: port),
        AudioSynthSetInstrumentHandler(port: port),
        AudioSynthSetVolumeHandler(port: port),
      ],
    );
    final dispatcher = registry.dispatcherFor(
      pluginId: 'com.dobuilder.demo',
      dataDirectory: Directory.systemTemp,
      permissions: const <String>{'audio.output'},
    );

    final start = await dispatcher.dispatch('audio.synth.start', {
      'volume': 80,
      'instrument': 'chip',
    });
    expect(start.ok, isTrue, reason: start.message);
    expect(port.started, isTrue);
    expect(port.lastVolume, closeTo(0.8, 0.001));
    expect(port.lastInstrument, 'chip');

    final note = await dispatcher.dispatch('audio.synth.note_on', {
      'vk': 65,
      'scan': 30,
      'volume': 50,
    });
    expect(note.ok, isTrue, reason: note.message);
    expect(port.lastVk, 65);
    expect(port.lastScan, 30);
    expect(port.lastVolume, closeTo(0.5, 0.001));

    final instrument = await dispatcher.dispatch(
      'audio.synth.set_instrument',
      <String, Object?>{'instrument': 'typewriter'},
    );
    expect(instrument.ok, isTrue);
    expect(port.lastInstrument, 'typewriter');

    final volume = await dispatcher.dispatch(
      'audio.synth.set_volume',
      <String, Object?>{'volume': 25},
    );
    expect(volume.ok, isTrue);
    expect(port.lastVolume, closeTo(0.25, 0.001));

    final stop = await dispatcher.dispatch(
      'audio.synth.stop',
      const <String, Object?>{},
    );
    expect(stop.ok, isTrue);
    expect(port.stopped, isTrue);
  });

  test('缺少权限时捕获与音频动作都被拒绝', () async {
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        InputKeyboardStartHandler(port: _FakeCapturePort()),
        AudioSynthNoteOnHandler(port: _FakeSynthPort()),
      ],
    );
    final dispatcher = registry.dispatcherFor(
      pluginId: 'com.dobuilder.demo',
      dataDirectory: Directory.systemTemp,
    );
    final capture = await dispatcher.dispatch(
      'input.keyboard.start',
      const <String, Object?>{},
    );
    expect(capture.ok, isFalse);
    expect(capture.code, 'permission_missing');

    final note = await dispatcher.dispatch(
      'audio.synth.note_on',
      <String, Object?>{'vk': 65},
    );
    expect(note.ok, isFalse);
    expect(note.code, 'permission_missing');
  });
}
