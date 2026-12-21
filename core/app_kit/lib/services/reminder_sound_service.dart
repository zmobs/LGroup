import 'dart:io';

import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';

import '../core/app_logger.dart';

/// 提醒提示音播放器。
///
/// 与 [MusicPlayerService] 分开持有 AudioPlayer，避免提醒打断用户正在听的
/// 音乐。Windows / Linux 下同样需要先注册 media kit 实现。
class ReminderSoundService {
  ReminderSoundService._();

  static final ReminderSoundService instance = ReminderSoundService._();

  AudioPlayer? _player;

  /// 播放一次提示音。路径为空或文件不存在时静默跳过，不让提醒因为音频
  /// 配置失效而丢失。
  Future<void> play(String? path, double volume) async {
    if (path == null || path.trim().isEmpty) {
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      AppLogger.instance.warn('Reminder', '提示音文件不存在：$path');
      return;
    }
    try {
      JustAudioMediaKit.ensureInitialized();
      final player = _player ??= AudioPlayer();
      await player.stop();
      await player.setFilePath(path);
      await player.setVolume(volume.clamp(0.0, 1.0));
      await player.play();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Reminder',
        '播放提示音失败：$path',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> stop() async {
    await _player?.stop();
  }

  Future<void> dispose() async {
    await _player?.dispose();
    _player = null;
  }
}
