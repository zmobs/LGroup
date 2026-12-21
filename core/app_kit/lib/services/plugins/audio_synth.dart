import 'keyboard_music_service.dart';

/// 通用合成音频端口；测试可注入假实现。
abstract interface class SynthAudioPort {
  Future<bool> start({double? volume, String? instrument});

  Future<void> stop();

  Future<void> noteOn({required int vk, int scan = 0, double? volume});

  Future<void> noteOff({required int vk});

  Future<void> setVolume(double volume);

  Future<void> setInstrument(String instrument);
}

/// 生产实现：复用现有键盘音乐原生音频线程。
final class SystemSynthAudioPort implements SynthAudioPort {
  SystemSynthAudioPort({KeyboardMusicService? service})
    : _service = service ?? KeyboardMusicService.instance;

  final KeyboardMusicService _service;

  @override
  Future<bool> start({double? volume, String? instrument}) async {
    if (volume != null) {
      await _service.setVolume(volume);
    }
    if (instrument != null) {
      await _service.setStyle(_styleFor(instrument));
    }
    return _service.startAudioSession();
  }

  @override
  Future<void> stop() => _service.stopAudioSession();

  @override
  Future<void> noteOn({required int vk, int scan = 0, double? volume}) async {
    if (volume != null) {
      await _service.setVolume(volume);
    }
    await _service.playNote(vk: vk, scan: scan);
  }

  @override
  Future<void> noteOff({required int vk}) async {
    // 当前原生音源是一次性采样，没有 sustain/noteOff；保留接口给以后的可持音色。
  }

  @override
  Future<void> setVolume(double volume) => _service.setVolume(volume);

  @override
  Future<void> setInstrument(String instrument) =>
      _service.setStyle(_styleFor(instrument));
}

KeyboardMusicStyle _styleFor(String instrument) {
  final id = instrument.trim().toLowerCase();
  for (final style in KeyboardMusicStyle.values) {
    if (style.id == id) {
      return style;
    }
  }
  throw ArgumentError(
    '未知音色「$instrument」，可用：'
    '${KeyboardMusicStyle.values.map((style) => style.id).join(' / ')}',
  );
}
