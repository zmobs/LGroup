import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';

import '../core/app_logger.dart';
import '../data/music_database.dart';
import '../models/music_track.dart';

/// 播放模式：顺序播放、列表循环、单曲循环、随机播放。
enum MusicPlayMode {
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

/// 音乐播放内核的单例封装。
///
/// 插件页和首页面板共用同一个播放实例；曲库负责选歌，这里只负责播。
/// Windows 与 Linux 通过 just_audio_media_kit（libmpv）实现，其他平台走
/// just_audio 官方实现。
class MusicPlayerService extends ChangeNotifier {
  MusicPlayerService._();

  static final MusicPlayerService instance = MusicPlayerService._();

  static const String _stateVolume = 'volume';
  static const String _statePlayMode = 'play_mode';

  /// 旧版本分别用这两个键存循环模式和随机开关，仅用于升级时迁移。
  static const String _stateLoopMode = 'loop_mode';
  static const String _stateShuffle = 'shuffle';
  static const String _stateLastTrack = 'last_track_path';
  static const String _stateLastPositionMs = 'last_position_ms';

  AudioPlayer? _player;
  MusicDatabase? _database;
  List<MusicTrack> _queue = const [];
  MusicTrack? _current;
  double _volume = 1;
  MusicPlayMode _playMode = MusicPlayMode.loopAll;
  Duration _restoredPosition = Duration.zero;

  bool get initialized => _player != null;

  AudioPlayer get player {
    final player = _player;
    if (player == null) {
      throw StateError('MusicPlayerService 尚未初始化');
    }
    return player;
  }

  MusicTrack? get currentTrack => _current;

  bool get playing => _player?.playing ?? false;

  double get volume => _volume;

  MusicPlayMode get playMode => _playMode;

  Future<void> initialize(MusicDatabase database) async {
    if (_player != null) {
      return;
    }
    _database = database;
    // Windows/Linux 的实现必须在创建 AudioPlayer 之前注册。
    JustAudioMediaKit.ensureInitialized();
    final player = _player = AudioPlayer();

    player.errorStream.listen((error) {
      AppLogger.instance.error('Music', '播放内核报错', error: error);
    });

    player.currentIndexStream.listen((index) {
      if (index != null && index >= 0 && index < _queue.length) {
        final track = _queue[index];
        if (!identical(track, _current)) {
          _current = track;
          unawaited(_writeLastTrack(track.filePath));
        }
      }
      notifyListeners();
    });
    player.playingStream.listen((_) => notifyListeners());

    // 顺序播放到队尾时停在最后一首，不回到开头；其余模式交给 just_audio。
    player.processingStateStream.listen((state) {
      if (state == ProcessingState.completed &&
          _playMode == MusicPlayMode.sequence) {
        unawaited(player.pause());
      }
    });

    unawaited(_restoreState());
    unawaited(_savePositionPeriodically());
    AppLogger.instance.info('Music', '播放内核已初始化');
  }

  /// 用一组曲目装载播放队列并从 [startIndex] 开始播放。
  Future<void> playQueue(
    List<MusicTrack> tracks, {
    required int startIndex,
  }) async {
    if (tracks.isEmpty) {
      return;
    }
    final clampedIndex = startIndex.clamp(0, tracks.length - 1);
    _queue = List.of(tracks);
    _current = tracks[clampedIndex];
    _restoredPosition = Duration.zero;
    try {
      await player.setAudioSources([
        for (final track in tracks) AudioSource.file(track.filePath),
      ], initialIndex: clampedIndex);
      await player.play();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Music',
        '装载播放队列失败',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
    unawaited(_writeLastTrack(_current!.filePath));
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

  Future<void> seekToNext() => player.seekToNext();

  Future<void> seekToPrevious() => player.seekToPrevious();

  Future<void> seek(Duration position) => player.seek(position);

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0, 1);
    await player.setVolume(_volume);
    unawaited(_database?.writeState(_stateVolume, _volume.toString()));
    notifyListeners();
  }

  /// 点播放模式按钮时按「顺序 → 列表循环 → 单曲循环 → 随机」依次切换。
  void cyclePlayMode() {
    final next = nextPlayMode(_playMode);
    unawaited(_applyPlayMode(next));
    _playMode = next;
    unawaited(_database?.writeState(_statePlayMode, next.name));
    notifyListeners();
  }

  /// 纯函数，抽出来便于单测。
  static MusicPlayMode nextPlayMode(MusicPlayMode mode) => switch (mode) {
    MusicPlayMode.sequence => MusicPlayMode.loopAll,
    MusicPlayMode.loopAll => MusicPlayMode.loopOne,
    MusicPlayMode.loopOne => MusicPlayMode.shuffle,
    MusicPlayMode.shuffle => MusicPlayMode.sequence,
  };

  /// 把项目内的播放模式翻译成 just_audio 的循环与随机开关。
  Future<void> _applyPlayMode(MusicPlayMode mode) async {
    await player.setLoopMode(switch (mode) {
      MusicPlayMode.loopOne => LoopMode.one,
      MusicPlayMode.loopAll => LoopMode.all,
      MusicPlayMode.shuffle => LoopMode.all,
      MusicPlayMode.sequence => LoopMode.off,
    });
    await player.setShuffleModeEnabled(mode == MusicPlayMode.shuffle);
  }

  static MusicPlayMode? _playModeFromName(String? name) => switch (name) {
    'sequence' => MusicPlayMode.sequence,
    'loopAll' => MusicPlayMode.loopAll,
    'loopOne' => MusicPlayMode.loopOne,
    'shuffle' => MusicPlayMode.shuffle,
    _ => null,
  };

  Future<void> _restoreState() async {
    final database = _database;
    if (database == null) {
      return;
    }
    try {
      final volume = await database.readState(_stateVolume);
      final parsedVolume = volume == null ? null : double.tryParse(volume);
      if (parsedVolume != null && parsedVolume >= 0 && parsedVolume <= 1) {
        _volume = parsedVolume;
        await player.setVolume(_volume);
      }

      var restoredMode = _playModeFromName(
        await database.readState(_statePlayMode),
      );
      if (restoredMode == null) {
        // 旧数据没有 play_mode，用原来的两个键推导一次。
        final shuffle = await database.readState(_stateShuffle);
        if (shuffle == '1') {
          restoredMode = MusicPlayMode.shuffle;
        } else {
          restoredMode = switch (await database.readState(_stateLoopMode)) {
            'off' => MusicPlayMode.sequence,
            'one' => MusicPlayMode.loopOne,
            'all' => MusicPlayMode.loopAll,
            _ => null,
          };
        }
      }
      if (restoredMode != null) {
        _playMode = restoredMode;
        await _applyPlayMode(restoredMode);
      }

      // 恢复上次播放的曲目：装载但不播放，进度条可停在原位等待用户点播放。
      final lastTrackPath = await database.readState(_stateLastTrack);
      final positionMs = int.tryParse(
        await database.readState(_stateLastPositionMs) ?? '',
      );
      if (lastTrackPath != null && await File(lastTrackPath).exists()) {
        final track = await database.trackByPath(lastTrackPath);
        if (track != null) {
          _current = track;
          _queue = [track];
          _restoredPosition = Duration(
            milliseconds: (positionMs ?? 0).clamp(0, 1 << 31),
          );
          await player.setAudioSources(
            [AudioSource.file(lastTrackPath)],
            preload: false,
            initialPosition: _restoredPosition,
          );
        }
      }
      notifyListeners();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Music',
        '恢复播放状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _writeLastTrack(String filePath) async {
    final database = _database;
    if (database == null) {
      return;
    }
    await database.writeState(_stateLastTrack, filePath);
  }

  /// 每 5 秒保存一次播放进度，应用异常退出最多丢这几秒。
  Future<void> _savePositionPeriodically() async {
    var lastSaved = Duration.zero;
    await for (final position in player.createPositionStream(
      steps: 60,
      minPeriod: const Duration(milliseconds: 200),
      maxPeriod: const Duration(milliseconds: 200),
    )) {
      if ((position - lastSaved).abs() < const Duration(seconds: 5)) {
        continue;
      }
      lastSaved = position;
      if (_current != null && _player!.playing) {
        await _database?.writeState(
          _stateLastPositionMs,
          position.inMilliseconds.toString(),
        );
      }
    }
  }
}
