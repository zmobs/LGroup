import 'dart:async';
import 'dart:io';

import '../../core/app_logger.dart';
import '../../models/library_item.dart';
import '../audio_playback_service.dart';
import '../library_service.dart';
import 'library_actions.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

const String kAudioPlaybackPermission = 'audio.output';
const String kAudioPlaybackEventSourceId = 'audio.playback';
const int kAudioPlaybackMaxQueue = 200;

/// 插件播放队列里的一项：来源是资料库条目，但播放器只需要路径与展示字段。
final class PluginAudioTrackSpec {
  const PluginAudioTrackSpec({
    required this.itemId,
    required this.filePath,
    required this.title,
    required this.fileSize,
    required this.addedAt,
    this.durationMs = 0,
  });

  final String itemId;
  final String filePath;
  final String title;
  final int fileSize;
  final int addedAt;
  final int durationMs;
}

/// 音频播放端口：生产实现走 `AudioPlaybackService`，测试可注入假实现。
abstract interface class PluginAudioPlaybackEngine {
  bool get initialized;

  bool get playing;

  double get volume;

  Duration get position;

  Duration get duration;

  String? get currentFilePath;

  /// 播放模式名：sequence / loopAll / loopOne / shuffle。
  String get playMode;

  Future<void> initialize();

  Future<void> playQueue(
    List<PluginAudioTrackSpec> tracks, {
    required int startIndex,
  });

  Future<void> toggle();

  Future<void> stop();

  Future<void> seek(int positionMs);

  Future<void> setVolume(double volume);

  Future<void> nextTrack();

  Future<void> previousTrack();

  Future<void> cyclePlayMode();

  void addListener(void Function() listener);

  void removeListener(void Function() listener);
}

final class _AudioPlaybackServiceEngine implements PluginAudioPlaybackEngine {
  _AudioPlaybackServiceEngine(this.dataDirectory);

  final Directory dataDirectory;

  AudioPlaybackService get _player => AudioPlaybackService.instance;

  @override
  bool get initialized => _player.initialized;

  @override
  bool get playing => _player.playing;

  @override
  double get volume => _player.volume;

  @override
  Duration get position =>
      _player.initialized ? _player.player.position : Duration.zero;

  @override
  Duration get duration {
    if (!_player.initialized) {
      return Duration.zero;
    }
    final duration = _player.player.duration;
    if (duration != null) {
      return duration;
    }
    return Duration(milliseconds: _player.currentTrack?.durationMs ?? 0);
  }

  @override
  String? get currentFilePath => _player.currentTrack?.filePath;

  @override
  String get playMode => _player.playMode.name;

  @override
  Future<void> initialize() async {
    await _player.initialize(dataDirectory);
  }

  @override
  Future<void> playQueue(
    List<PluginAudioTrackSpec> tracks, {
    required int startIndex,
  }) async {
    await _player.playQueue(<AudioPlaybackTrack>[
      for (final track in tracks)
        AudioPlaybackTrack(
          itemId: track.itemId,
          filePath: track.filePath,
          title: track.title,
          durationMs: track.durationMs,
        ),
    ], startIndex: startIndex);
  }

  @override
  Future<void> toggle() => _player.playPause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(int positionMs) =>
      _player.seek(Duration(milliseconds: positionMs));

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> nextTrack() => _player.seekToNext();

  @override
  Future<void> previousTrack() => _player.seekToPrevious();

  @override
  Future<void> cyclePlayMode() => _player.cyclePlayMode();

  @override
  void addListener(void Function() listener) => _player.addListener(listener);

  @override
  void removeListener(void Function() listener) =>
      _player.removeListener(listener);
}

/// 当前播放队列的条目映射：路径 → 资料库条目 id，用于把播放状态翻译成不透明 id。
final class _PlaybackQueueState {
  final Map<String, String> itemIdByPath = <String, String>{};
  final List<String> itemIds = <String>[];
  String ownerPluginId = '';

  void clear() {
    itemIdByPath.clear();
    itemIds.clear();
    ownerPluginId = '';
  }
}

final _PlaybackQueueState _queueState = _PlaybackQueueState();
Timer? _progressTimer;
PluginEventBus? _progressTimerBus;

void _stopProgressTimer() {
  _progressTimer?.cancel();
  _progressTimer = null;
  _progressTimerBus = null;
}

void _ensureProgressTimer(
  PluginEventBus bus,
  PluginAudioPlaybackEngine engine,
) {
  if (!engine.playing) {
    return;
  }
  if (_progressTimer != null && identical(_progressTimerBus, bus)) {
    return;
  }
  _stopProgressTimer();
  _progressTimerBus = bus;
  _progressTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
    final playing = engine.playing;
    if (!playing) {
      _stopProgressTimer();
    }
    bus.publish(
      kAudioPlaybackEventSourceId,
      name: 'status',
      channel: _queueState.ownerPluginId.isEmpty
          ? null
          : _queueState.ownerPluginId,
      payload: _playbackStatusPayload(engine),
    );
  });
}

void _publishPlaybackStatus(
  PluginEventBus? events,
  PluginAudioPlaybackEngine engine,
) {
  final bus = events ?? PluginEventBus.instance;
  bus.publish(
    kAudioPlaybackEventSourceId,
    name: 'status',
    channel: _queueState.ownerPluginId.isEmpty
        ? null
        : _queueState.ownerPluginId,
    payload: _playbackStatusPayload(engine),
  );
  if (engine.playing) {
    _ensureProgressTimer(bus, engine);
  } else {
    _stopProgressTimer();
  }
}

Map<String, Object?> _playbackStatusPayload(PluginAudioPlaybackEngine engine) {
  final currentPath = engine.currentFilePath;
  final currentItemId = currentPath == null
      ? null
      : _queueState.itemIdByPath[currentPath];
  return <String, Object?>{
    'initialized': engine.initialized,
    'playing': engine.playing,
    'volume': engine.volume,
    'positionMs': engine.position.inMilliseconds,
    'durationMs': engine.duration.inMilliseconds,
    'currentItemId': currentItemId ?? '',
    'currentUri': currentItemId == null
        ? ''
        : '$kLibraryUriPrefix$currentItemId',
    'playMode': engine.playMode,
    'queueUris': <Object?>[
      for (final id in _queueState.itemIds) '$kLibraryUriPrefix$id',
    ],
    'queueLength': _queueState.itemIds.length,
  };
}

final class _AudioPlaybackException implements Exception {
  const _AudioPlaybackException(this.code, this.message);

  final String code;
  final String message;
}

String? _itemIdFromRef(Object? raw) {
  if (raw is! String) {
    return null;
  }
  final value = raw.trim();
  if (value.isEmpty) {
    return null;
  }
  if (value.startsWith(kLibraryUriPrefix)) {
    final id = value.substring(kLibraryUriPrefix.length).trim();
    return id.isEmpty ? null : id;
  }
  return value;
}

bool _ownedByOtherPlugin(LibraryItem item, String pluginId) =>
    item.isPrivate && !item.ownedByPlugin(pluginId);

bool _ownedByPlugin(LibraryItem item, String pluginId) =>
    item.ownedByPlugin(pluginId);

abstract class _AudioPlaybackHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  const _AudioPlaybackHandler({this.engineFactory});

  final PluginAudioPlaybackEngine Function(PluginInvocationContext)?
  engineFactory;

  @override
  Set<String> get requiredPermissions => const <String>{
    kAudioPlaybackPermission,
  };

  @override
  String get id;

  PluginAudioPlaybackEngine _engine(PluginInvocationContext context) =>
      engineFactory?.call(context) ??
      _AudioPlaybackServiceEngine(context.dataDirectory);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final pluginId = context.pluginId.trim();
    if (pluginId.isEmpty) {
      return const PluginActionResult.failure('缺少调用插件身份', code: 'forbidden');
    }
    try {
      return await run(context, params, pluginId);
    } on _AudioPlaybackException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'AudioPlayback',
        '插件 $pluginId 调用 $id 失败',
        error: error,
        stackTrace: stackTrace,
      );
      return PluginActionResult.failure('音频播放操作失败：$error');
    }
  }

  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  );

  /// 播放控制类动作只能操作自己装载的队列；队列为空（内置播放器在用）时放行。
  void _requireQueueOwner(String pluginId) {
    final owner = _queueState.ownerPluginId;
    if (owner.isNotEmpty && owner != pluginId) {
      throw const _AudioPlaybackException('forbidden', '当前播放队列由其他插件控制');
    }
  }
}

final class AudioPlaybackPlayHandler extends _AudioPlaybackHandler
    implements PluginActionTimeoutAware {
  const AudioPlaybackPlayHandler({super.engineFactory});

  @override
  String get id => 'audio.playback.play';

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final rawItems = params['items'];
    if (rawItems is! List || rawItems.isEmpty) {
      throw const _AudioPlaybackException('bad_params', 'items 必须是非空条目数组');
    }
    if (rawItems.length > kAudioPlaybackMaxQueue) {
      throw const _AudioPlaybackException(
        'bad_params',
        '单次播放队列最多 $kAudioPlaybackMaxQueue 首',
      );
    }
    final rawStart = params['startIndex'];
    final startIndex = rawStart == null
        ? 0
        : rawStart is int
        ? rawStart
        : int.tryParse('$rawStart'.trim());
    if (startIndex == null || startIndex < 0 || startIndex >= rawItems.length) {
      throw const _AudioPlaybackException('bad_params', 'startIndex 超出队列范围');
    }
    final rawPosition = params['positionMs'];
    final startPositionMs = rawPosition == null
        ? 0
        : rawPosition is int
        ? rawPosition
        : int.tryParse('$rawPosition'.trim());
    if (startPositionMs == null || startPositionMs < 0) {
      throw const _AudioPlaybackException('bad_params', 'positionMs 必须是非负整数');
    }

    final library = LibraryService.sharedFor(context.dataDirectory);
    final specs = <PluginAudioTrackSpec>[];
    for (final raw in rawItems) {
      final itemId = _itemIdFromRef(raw);
      if (itemId == null) {
        throw const _AudioPlaybackException('bad_params', 'items 含无效条目地址');
      }
      final item = await library.itemById(itemId);
      if (item == null || _ownedByOtherPlugin(item, pluginId)) {
        throw const _AudioPlaybackException('not_found', '条目不存在');
      }
      if (!_ownedByPlugin(item, pluginId) &&
          !context.hasPermission(kLibrarySharedPermission)) {
        throw const _AudioPlaybackException(
          'permission_missing',
          '播放共享资料库条目需要声明 library.shared 权限',
        );
      }
      if (item.mediaKind != LibraryMediaKind.audio) {
        throw _AudioPlaybackException('bad_params', '条目「${item.fileName}」不是音频');
      }
      final path = library.absolutePathOf(item);
      if (!await File(path).exists()) {
        throw const _AudioPlaybackException('file_missing', '音频文件已不在资料库');
      }
      specs.add(
        PluginAudioTrackSpec(
          itemId: item.id,
          filePath: path,
          title: item.fileName,
          fileSize: item.sizeBytes,
          addedAt: item.importedAt,
          durationMs: item.durationMs,
        ),
      );
    }

    final engine = _engine(context);
    _queueState.clear();
    _queueState.ownerPluginId = pluginId;
    for (final spec in specs) {
      _queueState.itemIdByPath[spec.filePath] = spec.itemId;
      _queueState.itemIds.add(spec.itemId);
    }
    await engine.initialize();
    await engine.playQueue(specs, startIndex: startIndex);
    if (startPositionMs > 0) {
      await engine.seek(startPositionMs);
    }
    _publishPlaybackStatus(context.events, engine);
    return PluginActionResult(state: _playbackStatusPayload(engine));
  }
}

final class AudioPlaybackStatusHandler extends _AudioPlaybackHandler {
  const AudioPlaybackStatusHandler({super.engineFactory});

  @override
  String get id => 'audio.playback.status';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final engine = _engine(context);
    if (engine.playing) {
      _ensureProgressTimer(context.events ?? PluginEventBus.instance, engine);
    }
    return PluginActionResult(state: _playbackStatusPayload(engine));
  }
}

final class AudioPlaybackToggleHandler extends _AudioPlaybackHandler {
  const AudioPlaybackToggleHandler({super.engineFactory});

  @override
  String get id => 'audio.playback.toggle';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    _requireQueueOwner(pluginId);
    final engine = _engine(context);
    if (!engine.initialized) {
      throw const _AudioPlaybackException('not_playing', '当前没有可暂停的播放队列');
    }
    await engine.toggle();
    _publishPlaybackStatus(context.events, engine);
    return PluginActionResult(state: _playbackStatusPayload(engine));
  }
}

final class AudioPlaybackStopHandler extends _AudioPlaybackHandler {
  const AudioPlaybackStopHandler({super.engineFactory});

  @override
  String get id => 'audio.playback.stop';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    _requireQueueOwner(pluginId);
    final engine = _engine(context);
    await engine.stop();
    _publishPlaybackStatus(context.events, engine);
    return PluginActionResult(state: _playbackStatusPayload(engine));
  }
}

final class AudioPlaybackSeekHandler extends _AudioPlaybackHandler {
  const AudioPlaybackSeekHandler({super.engineFactory});

  @override
  String get id => 'audio.playback.seek';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final raw = params['positionMs'];
    final positionMs = raw is int ? raw : int.tryParse('${raw ?? ''}'.trim());
    if (positionMs == null || positionMs < 0) {
      throw const _AudioPlaybackException('bad_params', 'positionMs 必须是非负整数');
    }
    _requireQueueOwner(pluginId);
    final engine = _engine(context);
    if (!engine.initialized) {
      throw const _AudioPlaybackException('not_playing', '当前没有可定位的播放队列');
    }
    await engine.seek(positionMs);
    _publishPlaybackStatus(context.events, engine);
    return PluginActionResult(state: _playbackStatusPayload(engine));
  }
}

final class AudioPlaybackSetVolumeHandler extends _AudioPlaybackHandler {
  const AudioPlaybackSetVolumeHandler({super.engineFactory});

  @override
  String get id => 'audio.playback.set_volume';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    final raw = params['volume'];
    final volume = raw is num
        ? raw.toDouble()
        : double.tryParse('${raw ?? ''}');
    if (volume == null || volume < 0 || volume > 1) {
      throw const _AudioPlaybackException('bad_params', 'volume 需在 0~1 之间');
    }
    _requireQueueOwner(pluginId);
    final engine = _engine(context);
    if (!engine.initialized) {
      await engine.initialize();
    }
    await engine.setVolume(volume);
    _publishPlaybackStatus(context.events, engine);
    return PluginActionResult(state: _playbackStatusPayload(engine));
  }
}

final class AudioPlaybackNextHandler extends _AudioPlaybackHandler {
  const AudioPlaybackNextHandler({super.engineFactory});

  @override
  String get id => 'audio.playback.next';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    _requireQueueOwner(pluginId);
    final engine = _engine(context);
    if (!engine.initialized) {
      throw const _AudioPlaybackException('not_playing', '当前没有可切换的播放队列');
    }
    await engine.nextTrack();
    _publishPlaybackStatus(context.events, engine);
    return PluginActionResult(state: _playbackStatusPayload(engine));
  }
}

final class AudioPlaybackPreviousHandler extends _AudioPlaybackHandler {
  const AudioPlaybackPreviousHandler({super.engineFactory});

  @override
  String get id => 'audio.playback.previous';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    _requireQueueOwner(pluginId);
    final engine = _engine(context);
    if (!engine.initialized) {
      throw const _AudioPlaybackException('not_playing', '当前没有可切换的播放队列');
    }
    await engine.previousTrack();
    _publishPlaybackStatus(context.events, engine);
    return PluginActionResult(state: _playbackStatusPayload(engine));
  }
}

final class AudioPlaybackCyclePlayModeHandler extends _AudioPlaybackHandler {
  const AudioPlaybackCyclePlayModeHandler({super.engineFactory});

  @override
  String get id => 'audio.playback.cycle_play_mode';

  @override
  Future<PluginActionResult> run(
    PluginInvocationContext context,
    Map<String, Object?> params,
    String pluginId,
  ) async {
    _requireQueueOwner(pluginId);
    final engine = _engine(context);
    if (!engine.initialized) {
      throw const _AudioPlaybackException('not_playing', '当前没有正在使用的播放器');
    }
    await engine.cyclePlayMode();
    _publishPlaybackStatus(context.events, engine);
    return PluginActionResult(state: _playbackStatusPayload(engine));
  }
}

List<PluginActionHandler> audioPlaybackActionHandlers() =>
    const <PluginActionHandler>[
      AudioPlaybackPlayHandler(),
      AudioPlaybackStatusHandler(),
      AudioPlaybackToggleHandler(),
      AudioPlaybackStopHandler(),
      AudioPlaybackSeekHandler(),
      AudioPlaybackSetVolumeHandler(),
      AudioPlaybackNextHandler(),
      AudioPlaybackPreviousHandler(),
      AudioPlaybackCyclePlayModeHandler(),
    ];
