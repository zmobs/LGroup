import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:path/path.dart' as p;

import '../../core/app_lifecycle_tracker.dart';
import '../../core/app_logger.dart';
import '../../models/chat_models.dart';
import '../reminder_sound_service.dart';
import '../tray_service.dart';

/// 聊天消息提醒设置。
///
/// 与「提醒」的投递偏好分开：改提醒音不该连带改聊天提示音。默认开启、
/// 使用内置提示音；[soundPath] 为空表示「用内置音」而不是「不播」——
/// 关声音走 [soundEnabled]，两者不要混。
class ChatNotifyPreferences {
  const ChatNotifyPreferences({
    this.enabled = true,
    this.soundEnabled = true,
    this.trayFlash = true,
    this.soundPath,
    this.soundVolume = 0.7,
  });

  /// 总开关：关掉后消息到达不播声音、不闪托盘。
  final bool enabled;

  final bool soundEnabled;

  /// 桌面托盘图标闪烁；托盘不可用的宿主（分身 UI）自然无效。
  final bool trayFlash;

  /// 自定义提示音文件路径；空表示内置提示音。
  final String? soundPath;

  /// 提示音音量，范围 0..1。
  final double soundVolume;

  static const ChatNotifyPreferences defaults = ChatNotifyPreferences();

  ChatNotifyPreferences copyWith({
    bool? enabled,
    bool? soundEnabled,
    bool? trayFlash,
    Object? soundPath = _unset,
    double? soundVolume,
  }) {
    return ChatNotifyPreferences(
      enabled: enabled ?? this.enabled,
      soundEnabled: soundEnabled ?? this.soundEnabled,
      trayFlash: trayFlash ?? this.trayFlash,
      soundPath: identical(soundPath, _unset)
          ? this.soundPath
          : soundPath as String?,
      soundVolume: soundVolume ?? this.soundVolume,
    );
  }

  static const Object _unset = Object();

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'enabled': enabled,
      'soundEnabled': soundEnabled,
      'trayFlash': trayFlash,
      'soundPath': soundPath,
      'soundVolume': soundVolume,
    };
  }

  static ChatNotifyPreferences fromJson(Object? raw) {
    if (raw is! Map) {
      return defaults;
    }
    final path = raw['soundPath'];
    final volume = raw['soundVolume'];
    return ChatNotifyPreferences(
      enabled: raw['enabled'] != false,
      soundEnabled: raw['soundEnabled'] != false,
      trayFlash: raw['trayFlash'] != false,
      soundPath: path is String && path.trim().isNotEmpty ? path : null,
      soundVolume: volume is num
          ? volume.clamp(0.0, 1.0).toDouble()
          : defaults.soundVolume,
    );
  }
}

/// `chat_notify_preferences.json` 的读写；与提醒偏好同样的「临时文件 + rename」。
class ChatNotifyPreferencesStore {
  ChatNotifyPreferencesStore(this._dataDirectory);

  Directory _dataDirectory;

  Directory get dataDirectory => _dataDirectory;

  File get file =>
      File(p.join(_dataDirectory.path, 'chat_notify_preferences.json'));

  Future<void> setDirectory(Directory directory) async {
    if (p.equals(
      p.normalize(directory.path),
      p.normalize(_dataDirectory.path),
    )) {
      return;
    }
    _dataDirectory = directory;
  }

  Future<ChatNotifyPreferences> load() async {
    try {
      final content = await file.readAsString();
      if (content.trim().isEmpty) {
        return ChatNotifyPreferences.defaults;
      }
      return ChatNotifyPreferences.fromJson(jsonDecode(content));
    } on FileSystemException {
      return ChatNotifyPreferences.defaults;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '聊天提醒偏好文件损坏，按默认设置处理：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return ChatNotifyPreferences.defaults;
    }
  }

  Future<void> save(ChatNotifyPreferences preferences) async {
    await _dataDirectory.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    try {
      await temporary.writeAsString(
        jsonEncode(preferences.toJson()),
        flush: true,
      );
      if (await file.exists()) {
        await file.delete();
      }
      await temporary.rename(file.path);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '保存聊天提醒偏好失败：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    } finally {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {}
      }
    }
  }
}

/// 聊天消息到达提醒：声音 + 桌面托盘闪烁。
///
/// 触发点是 `ChatSession.onIncomingMessage`（App 级常驻连接），不是聊天页：
/// 页面只在打开分区时存在，页面级监听会漏掉后台消息。规则：
/// - 只提醒别人发的：自己发送的（含 pending 回显）不算，系统消息不算；
/// - 正在看的会话不打扰：窗口前台且两个聊天页里有一页正停在同一条会话；
/// - 声音总是播（除非关掉），托盘闪烁只在窗口不在前台时做（QQ 的做法）；
/// - 多条消息合并成一个窗口，只播一次音、只更新一次托盘文案。
class ChatMessageAttention {
  ChatMessageAttention({
    Future<void> Function(String path, double volume)? playSound,
    void Function(int count, String preview)? flashTray,
    void Function()? stopTrayFlash,
    bool Function()? isForeground,
    ChatNotifyPreferencesStore? store,
    ChatNotifyPreferences initialPreferences = ChatNotifyPreferences.defaults,
    this.coalesceWindow = const Duration(milliseconds: 900),
  }) : _playSound = playSound ?? ReminderSoundService.instance.play,
       _flashTray =
           flashTray ??
           ((count, preview) =>
               TrayService.instance.flashChatAttention(count, preview)),
       _stopTrayFlash = stopTrayFlash ?? TrayService.instance.stopChatAttention,
       _isForeground = isForeground ?? _defaultForeground,
       // ignore: prefer_initializing_formals
       _store = store,
       _preferences = initialPreferences;

  /// 主终端唯一实例；`main.dart` 在组合根装配，聊天页只读写偏好。
  static final ChatMessageAttention instance = ChatMessageAttention();

  static const String defaultSoundAsset = 'assets/sounds/chat_message.wav';

  final Future<void> Function(String path, double volume) _playSound;
  final void Function(int count, String preview) _flashTray;
  final void Function() _stopTrayFlash;
  final bool Function() _isForeground;
  final ChatNotifyPreferencesStore? _store;

  /// 合并窗口：窗口内的多条消息只提醒一次，文案按累计条数。
  final Duration coalesceWindow;

  ChatNotifyPreferences _preferences;
  String? _defaultSoundPath;

  /// 可见的聊天页：key → 当前会话 id（大厅为空串），`active` 是页面是否在前台可见。
  final Map<String, ({bool active, String topicId})> _visiblePages =
      <String, ({bool active, String topicId})>{};

  Timer? _coalesceTimer;
  int _pendingCount = 0;
  String _pendingPreview = '';

  ChatNotifyPreferences get preferences => _preferences;

  /// 内置提示音的落盘路径；还没准备好时为 null（声音会静默跳过）。
  String? get defaultSoundPath => _defaultSoundPath;

  /// 当前实际使用的提示音：用户自定义优先，其次内置音。
  String? get effectiveSoundPath {
    final custom = _preferences.soundPath;
    if (custom != null && custom.trim().isNotEmpty) {
      return custom;
    }
    return _defaultSoundPath;
  }

  /// 托盘是否可用（Windows / macOS）；设置页据此决定是否展示闪烁开关。
  bool get traySupported => TrayService.instance.isSupported;

  /// 组合根启动时调用：绑定数据目录、加载偏好、释放内置提示音到磁盘。
  Future<void> bind(Directory dataDirectory) async {
    final store = _store ?? ChatNotifyPreferencesStore(dataDirectory);
    await store.setDirectory(dataDirectory);
    _preferences = await store.load();
    _defaultSoundPath = await _extractDefaultSound(store.dataDirectory);
  }

  /// 切换数据目录（设置里改路径后由组合根调用）。
  Future<void> setDirectory(Directory dataDirectory) async {
    final store = _store;
    if (store == null) {
      return;
    }
    await store.setDirectory(dataDirectory);
    _preferences = await store.load();
    _defaultSoundPath = await _extractDefaultSound(store.dataDirectory);
  }

  Future<void> savePreferences(ChatNotifyPreferences preferences) async {
    _preferences = preferences;
    await _store?.save(preferences);
  }

  /// 试听：设置页用；不传参数时按当前已保存的设置播一次。
  Future<void> previewSound({String? path, double? volume}) async {
    final target = path != null && path.trim().isNotEmpty
        ? path
        : effectiveSoundPath;
    if (target == null || target.isEmpty) {
      return;
    }
    final level = (volume ?? _preferences.soundVolume).clamp(0.0, 1.0);
    await _playSound(target, level);
  }

  /// 播一次提示音（尊重聊天提醒总开关与提示音开关）。
  ///
  /// 用于权限确认等需要用户注意的场景；没有可用声音时静默跳过。
  Future<void> playAlert() async {
    final preferences = _preferences;
    if (!preferences.enabled || !preferences.soundEnabled) {
      return;
    }
    final path = effectiveSoundPath;
    if (path == null || path.isEmpty) {
      return;
    }
    await _playSound(path, preferences.soundVolume);
  }

  /// 聊天页报告自己当前停在哪个会话；页面销毁时必须 [unregisterVisible]。
  void registerVisible({
    required String key,
    required bool active,
    required String topicId,
  }) {
    _visiblePages[key] = (active: active, topicId: topicId);
    if (active && _isForeground()) {
      // 用户已经在这个会话里了：托盘提示没意义，顺手清掉。
      _stopTrayFlash();
    }
  }

  void unregisterVisible(String key) {
    _visiblePages.remove(key);
  }

  /// 连接层回调：一条服务端广播的新消息。
  void handleIncoming(ChatMessage message, String selfId) {
    final preferences = _preferences;
    if (!preferences.enabled) {
      return;
    }
    if (message.kind == ChatMessageKind.system) {
      return;
    }
    if (selfId.isNotEmpty && message.from.id == selfId) {
      return;
    }
    if (_isConversationVisible(message.topicId ?? '')) {
      return;
    }
    _pendingCount += 1;
    _pendingPreview = _previewOf(message);
    _coalesceTimer ??= Timer(coalesceWindow, _flush);
  }

  bool _isConversationVisible(String topicId) {
    if (!_isForeground()) {
      return false;
    }
    for (final page in _visiblePages.values) {
      if (page.active && page.topicId == topicId) {
        return true;
      }
    }
    return false;
  }

  void _flush() {
    _coalesceTimer = null;
    final count = _pendingCount;
    if (count == 0) {
      return;
    }
    _pendingCount = 0;
    final preview = _pendingPreview;
    _pendingPreview = '';
    final preferences = _preferences;
    final path = effectiveSoundPath;
    if (preferences.soundEnabled && path != null && path.isNotEmpty) {
      unawaited(_playSound(path, preferences.soundVolume));
    }
    // 闪烁只在看不见窗口时做：前台时声音已经足够，不额外打扰。
    if (preferences.trayFlash && !_isForeground()) {
      _flashTray(count, preview);
    }
  }

  static String _previewOf(ChatMessage message) {
    final text = message.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (text.isNotEmpty) {
      return text.length > 60 ? '${text.substring(0, 60)}…' : text;
    }
    return switch (message.kind) {
      ChatMessageKind.file => '[文件]',
      ChatMessageKind.confirm => '[操作确认]',
      ChatMessageKind.interaction => '[交互请求]',
      ChatMessageKind.bot => '[助手回复]',
      _ => '',
    };
  }

  static bool _defaultForeground() {
    if (TrayService.instance.isWindowHidden) {
      return false;
    }
    // 窗口可见但被别的程序抢走焦点也算「看不见」：与 QQ 一致，只在用户
    // 正在用本应用时才算前台。没有托盘的宿主只看应用生命周期。
    if (TrayService.instance.isSupported &&
        !TrayService.instance.isWindowFocused) {
      return false;
    }
    return AppLifecycleTracker.instance.state == AppLifecycleState.resumed;
  }

  /// 把内置提示音释放到 `<数据目录>/sounds/` 再交给文件播放器。
  ///
  /// `just_audio_media_kit` 的桌面实现只吃文件路径，直接塞 asset 不可靠；
  /// 文件大小一致就复用，避免每次启动都重写。
  Future<String?> _extractDefaultSound(Directory dataDirectory) async {
    final target = File(
      p.join(dataDirectory.path, 'sounds', 'chat_message.wav'),
    );
    try {
      final data = await rootBundle.load(defaultSoundAsset);
      final bytes = Uint8List.sublistView(
        data,
        data.offsetInBytes,
        data.offsetInBytes + data.lengthInBytes,
      );
      if (await target.exists() && await target.length() == bytes.length) {
        return target.path;
      }
      await target.parent.create(recursive: true);
      await target.writeAsBytes(bytes, flush: true);
      return target.path;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Chat',
        '内置聊天提示音不可用，消息提醒将静音',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }
}
