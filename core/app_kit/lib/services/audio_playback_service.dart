import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';

/// 通用音频播放模式；名称与 `audio.playback.*` 状态字段保持一致。
enum AudioPlayMode {
  sequence,
  loopAll,
  loopOne,
  shuffle;

  String get label => switch (this) {
    sequence => '顺序播放',
    loopAll => '列表循环',
    loopOne => '单曲循环',
    shuffle => '随机播放',
  };
}

/// 播放队列里的一首音频：宿主只认识文件路径与展示字段，不依赖任何曲库模型。
class AudioPlaybackTrack {
  const AudioPlaybackTrack({
    required this.itemId,
    required this.filePath,
    required this.title,
    this.durationMs = 0,
  });

  final String itemId;
  final String filePath;
  final String title;
  final int durationMs;
}

/// 通用音频播放内核（单例）。
///
/// 只负责按文件路径装载队列并播放；资料库条目解析、队列归属与事件推送都在
/// `audio.playback.*` 宿主动作层完成。状态（音量 / 播放模式）落在
/// `<数据目录>/audio_playback/state.json`，不再依赖任何曲库数据库。
class AudioPlaybackService extends ChangeNotifier {
  AudioPlaybackService._();

  static final AudioPlaybackService instance = AudioPlaybackService._();

  static const String _stateVolume = 'volume';
  static const String _statePlayMode = 'play_mode';

  AudioPlayer? _player;
  Directory? _dataDirectory;
  List<AudioPlaybackTrack> _queue = const [];
  AudioPlaybackTrack? _current;
  double _volume = 1;
  AudioPlayMode _playMode = AudioPlayMode.loopAll;
  Future<void> _writeQueue = Future<void>.value();

  bool get initialized => _player != null;

  AudioPlayer get player {
    final player = _player;
    if (player == null) {
      throw StateError('AudioPlaybackService 尚未初始化');
    }
    return player;
  }

  AudioPlaybackTrack? get currentTrack => _current;

  bool get playing => _player?.playing ?? false;

  double get volume => _volume;

  AudioPlayMode get playMode => _playMode;

  File get _stateFile =>
      File(p.join(_dataDirectory!.path, 'audio_playback', 'state.json'));

  Future<void> initialize(Directory dataDirectory) async {
    if (_player != null) {
      return;
    }
    _dataDirectory = dataDirectory;
    // Windows/Linux 的实现必须在创建 AudioPlayer 之前注册。
    JustAudioMediaKit.ensureInitialized();
    final player = _player = AudioPlayer();

    player.errorStream.listen((error) {
      AppLogger.instance.error('AudioPlayback', '播放内核报错', error: error);
    });

    player.currentIndexStream.listen((index) {
      if (index != null && index >= 0 && index < _queue.length) {
        final track = _queue[index];
        if (!identical(track, _current)) {
          _current = track;
        }
      }
      notifyListeners();
    });
    player.playingStream.listen((_) => notifyListeners());

    // 顺序播放到队尾时停在最后一首，不回到开头；其余模式交给 just_audio。
    player.processingStateStream.listen((state) {
      if (state == ProcessingState.completed &&
          _playMode == AudioPlayMode.sequence) {
        unawaited(player.pause());
      }
    });

    try {
      await _restoreState();
      await _applyPlayMode(_playMode);
      await player.setVolume(_volume);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'AudioPlayback',
        '初始化播放状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    notifyListeners();
    AppLogger.instance.info('AudioPlayback', '播放内核已初始化');
  }

  /// 切换/复制数据目录前释放播放器与旧目录状态，下次 [initialize] 会重建。
  Future<void> reset() async {
    final player = _player;
    _player = null;
    _dataDirectory = null;
    _queue = const [];
    _current = null;
    _volume = 1;
    _playMode = AudioPlayMode.loopAll;
    if (player != null) {
      try {
        await player.stop();
      } catch (_) {}
      await player.dispose();
    }
    notifyListeners();
  }

  /// 用一组音频装载播放队列并从 [startIndex] 开始播放。
  Future<void> playQueue(
    List<AudioPlaybackTrack> tracks, {
    required int startIndex,
  }) async {
    if (tracks.isEmpty) {
      return;
    }
    final clampedIndex = startIndex.clamp(0, tracks.length - 1);
    _queue = List.of(tracks);
    _current = tracks[clampedIndex];
    try {
      await player.setAudioSources([
        for (final track in tracks) AudioSource.file(track.filePath),
      ], initialIndex: clampedIndex);
      await _applyPlayMode(_playMode);
      await player.setVolume(_volume);
      await player.play();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'AudioPlayback',
        '装载播放队列失败',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
    notifyListeners();
  }

  Future<void> playPause() async {
    final player = this.player;
    if (player.playing) {
      await player.pause();
    } else {
      await player.play();
    }
  }

  Future<void> stop() async {
    final player = _player;
    if (player == null) {
      return;
    }
    await player.pause();
    await player.seek(Duration.zero);
  }

  Future<void> seekToNext() => player.seekToNext();

  Future<void> seekToPrevious() => player.seekToPrevious();

  Future<void> seek(Duration position) => player.seek(position);

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0.0, 1.0).toDouble();
    final current = _player;
    if (current != null) {
      await current.setVolume(_volume);
    }
    _persistState();
    notifyListeners();
  }

  /// 点播放模式按钮时按「顺序 → 列表循环 → 单曲循环 → 随机」依次切换。
  Future<void> cyclePlayMode() async {
    final next = nextPlayMode(_playMode);
    _playMode = next;
    await _applyPlayMode(next);
    _persistState();
    notifyListeners();
  }

  /// 纯函数，抽出来便于单测。
  static AudioPlayMode nextPlayMode(AudioPlayMode mode) => switch (mode) {
    AudioPlayMode.sequence => AudioPlayMode.loopAll,
    AudioPlayMode.loopAll => AudioPlayMode.loopOne,
    AudioPlayMode.loopOne => AudioPlayMode.shuffle,
    AudioPlayMode.shuffle => AudioPlayMode.sequence,
  };

  /// 把项目内的播放模式翻译成 just_audio 的循环与随机开关。
  Future<void> _applyPlayMode(AudioPlayMode mode) async {
    await player.setLoopMode(switch (mode) {
      AudioPlayMode.loopOne => LoopMode.one,
      AudioPlayMode.loopAll => LoopMode.all,
      AudioPlayMode.shuffle => LoopMode.all,
      AudioPlayMode.sequence => LoopMode.off,
    });
    await player.setShuffleModeEnabled(mode == AudioPlayMode.shuffle);
  }

  static AudioPlayMode? _playModeFromName(String? name) => switch (name) {
    'sequence' => AudioPlayMode.sequence,
    'loopAll' => AudioPlayMode.loopAll,
    'loopOne' => AudioPlayMode.loopOne,
    'shuffle' => AudioPlayMode.shuffle,
    _ => null,
  };

  Future<Map<String, Object?>> _readState() async {
    if (_dataDirectory == null) {
      return const <String, Object?>{};
    }
    try {
      final file = _stateFile;
      if (!await file.exists()) {
        return const <String, Object?>{};
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        return <String, Object?>{
          for (final entry in decoded.entries)
            if (entry.key is String) entry.key as String: entry.value,
        };
      }
    } catch (error) {
      AppLogger.instance.debug('AudioPlayback', '读取播放状态失败：$error');
    }
    return const <String, Object?>{};
  }

  Future<void> _restoreState() async {
    final state = await _readState();
    try {
      final rawVolume = state[_stateVolume];
      final parsedVolume = rawVolume is num
          ? rawVolume.toDouble()
          : double.tryParse('${rawVolume ?? ''}');
      if (parsedVolume != null && parsedVolume >= 0 && parsedVolume <= 1) {
        _volume = parsedVolume;
        await player.setVolume(_volume);
      }
      final restoredMode = _playModeFromName(
        state[_statePlayMode] is String
            ? state[_statePlayMode] as String
            : null,
      );
      if (restoredMode != null) {
        _playMode = restoredMode;
        await _applyPlayMode(restoredMode);
      }
      notifyListeners();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'AudioPlayback',
        '恢复播放状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _persistState() {
    if (_dataDirectory == null) {
      return;
    }
    final file = _stateFile;
    final encoded = jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      _stateVolume: _volume,
      _statePlayMode: _playMode.name,
    });
    _writeQueue = _writeQueue.then<void>((_) async {
      try {
        await writeStringAtomically(file, encoded);
      } catch (error) {
        AppLogger.instance.warn('AudioPlayback', '保存播放状态失败：$error');
      }
    });
  }
}
