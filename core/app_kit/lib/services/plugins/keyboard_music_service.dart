import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/app_logger.dart';

/// 全局键盘捕获的当前状态。
enum KeyboardMusicStatus { idle, starting, running, failed }

/// 音色风格：只影响字母、数字与符号键的音源，鼓组三种风格一致。
///
/// [id] 与原生 `windows/runner/keyboard_music.cpp` 的 `ReadStyle` 一一对应。
enum KeyboardMusicStyle {
  marimba('marimba', '木琴'),
  chip('chip', '8-bit'),
  typewriter('typewriter', '打字机');

  const KeyboardMusicStyle(this.id, this.label);

  final String id;
  final String label;
}

/// 一次物理按键事件，用于插件页的虚拟键盘高亮。
class KeyboardMusicKeyEvent {
  const KeyboardMusicKeyEvent({
    required this.vk,
    required this.down,
    required this.sound,
  });

  /// Windows 虚拟键码。
  final int vk;
  final bool down;

  /// 原生层判定的音色：click / kick / snare / hat / tom / none。
  final String sound;
}

/// 原生层的运行期快照，用来回答「状态显示在捕获，实际还工作吗」。
///
/// 钩子线程每收到一次按键就把 [hookEvents] 加一，所以两次快照之间计数不动
/// 就说明钩子已经收不到键了；[audioWriteFailures] / [audioReopens] 则用来
/// 区分「还在拦截但没声音」这种更隐蔽的失效。
class KeyboardMusicDiagnostics {
  const KeyboardMusicDiagnostics({
    required this.running,
    required this.hookAlive,
    required this.hookEvents,
    required this.injectedEvents,
    required this.msSinceLastHook,
    required this.audioRunning,
    required this.audioState,
    required this.audioWriteFailures,
    required this.audioReopens,
  });

  factory KeyboardMusicDiagnostics.fromMap(Map<dynamic, dynamic> map) {
    int readInt(String key, [int fallback = 0]) {
      final value = map[key];
      return value is int ? value : fallback;
    }

    return KeyboardMusicDiagnostics(
      running: map['running'] == true,
      hookAlive: map['hookAlive'] == true,
      hookEvents: readInt('hookEvents'),
      injectedEvents: readInt('injectedEvents'),
      msSinceLastHook: readInt('msSinceLastHook', -1),
      audioRunning: map['audioRunning'] == true,
      audioState: readInt('audioState'),
      audioWriteFailures: readInt('audioWriteFailures'),
      audioReopens: readInt('audioReopens'),
    );
  }

  final bool running;

  /// 钩子是否还挂在系统上（钩子线程已安装且没被自己卸掉）。
  final bool hookAlive;
  final int hookEvents;

  /// 其中由键盘软件（罗技 Options+ 等）用 SendInput 合成的事件数。
  final int injectedEvents;

  /// 距离上一次钩子收到按键的毫秒数；-1 表示本次捕获还没收到过按键。
  final int msSinceLastHook;
  final bool audioRunning;

  /// 0 未启动、1 运行中、2 失败。
  final int audioState;
  final int audioWriteFailures;
  final int audioReopens;

  /// 钩子在、但已经很久没收到任何按键（收不到键 = 拦截已经失效）。
  bool get hookSilent =>
      running && hookAlive && msSinceLastHook >= 0 && msSinceLastHook > 30000;

  String describe() {
    final hook = hookAlive
        ? '钩子已装，收到按键 $hookEvents 次（最近：${_ago(msSinceLastHook)}）'
        : '钩子不在系统上';
    final injected = injectedEvents == 0 ? '' : '，其中合成 $injectedEvents 次';
    final audio = switch (audioState) {
      1 => '音频运行中',
      2 => '音频已失败',
      _ => '音频未启动',
    };
    final extras = audioWriteFailures == 0 && audioReopens == 0
        ? ''
        : '，写失败 $audioWriteFailures 次，重开设备 $audioReopens 次';
    return '$hook$injected；$audio$extras；原生状态 running=${running ? 1 : 0}';
  }

  static String _ago(int milliseconds) {
    if (milliseconds < 0) {
      return '还没收到按键';
    }
    if (milliseconds < 1000) {
      return '刚刚';
    }
    if (milliseconds < 60000) {
      return '${(milliseconds / 1000).round()} 秒前';
    }
    return '${(milliseconds / 60000).round()} 分钟前';
  }
}

/// 「音乐键盘」插件的 Dart 侧入口。
///
/// 真正的全局钩子和音频都在 `windows/runner/keyboard_music*.cpp` 里：
/// 这里只负责启停、接收按键事件给界面高亮，以及在窗口隐藏时兜底关闭捕获，
/// 避免用户把窗口收进托盘后键盘一直被拦截。
class KeyboardMusicService with WindowListener {
  KeyboardMusicService._() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static final KeyboardMusicService instance = KeyboardMusicService._();

  static const MethodChannel _channel = MethodChannel(
    'dobuilder/keyboard_music',
  );

  final ValueNotifier<KeyboardMusicStatus> status = ValueNotifier(
    KeyboardMusicStatus.idle,
  );

  /// 开启失败时的说明文案；成功或未开启时为 null。
  final ValueNotifier<String?> failure = ValueNotifier(null);

  /// 非用户主动停止时的原因提示（目前只有紧急快捷键）。
  /// 重新开始捕获或手动停止后清空。
  final ValueNotifier<String?> stopNotice = ValueNotifier(null);

  /// 最近一次原生快照；只在捕获期间有值，界面用它显示钩子心跳。
  final ValueNotifier<KeyboardMusicDiagnostics?> diagnostics = ValueNotifier(
    null,
  );

  /// 心跳周期。2 秒足够让界面在失效后很快反映出来，又不会压到通道。
  static const Duration _heartbeatInterval = Duration(seconds: 2);
  static const int _heartbeatLogEveryTicks = 15; // 约 30 秒落一条诊断日志

  /// 两次心跳的墙钟间隔超过它，说明进程这段时间被冻住了（睡眠/锁屏）。
  /// 正常间隔是 2 秒，取 10 秒留够界面卡顿的余量。
  static const Duration _heartbeatGapThreshold = Duration(seconds: 10);
  Timer? _heartbeat;
  int _heartbeatTicks = 0;
  DateTime? _lastBeatAt;

  final StreamController<KeyboardMusicKeyEvent> _events =
      StreamController<KeyboardMusicKeyEvent>.broadcast();

  Stream<KeyboardMusicKeyEvent> get events => _events.stream;

  double _volume = 0.75;
  double get volume => _volume;

  KeyboardMusicStyle _style = KeyboardMusicStyle.marimba;
  KeyboardMusicStyle get style => _style;

  bool _watchingWindow = false;

  Future<bool> start() async {
    if (status.value == KeyboardMusicStatus.running) {
      return true;
    }
    status.value = KeyboardMusicStatus.starting;
    failure.value = null;
    stopNotice.value = null;
    try {
      final raw = await _channel.invokeMethod<dynamic>('start', {
        'volume': _volume,
        'style': _style.id,
      });
      final started = raw is Map && raw['ok'] == true;
      if (!started) {
        final reason = raw is Map ? raw['error'] : null;
        status.value = KeyboardMusicStatus.failed;
        failure.value = reason == 'hook'
            ? '全局键盘钩子安装失败，键盘没有被拦截。'
            : '音频输出不可用，键盘捕获没有开启。';
        AppLogger.instance.warn('KeyboardMusic', '开启失败：${reason ?? '未知原因'}');
        return false;
      }
      status.value = KeyboardMusicStatus.running;
      await _attachWindowListener();
      _startHeartbeat();
      AppLogger.instance.info('KeyboardMusic', '全局键盘捕获已开启');
      return true;
    } on PlatformException catch (error, stackTrace) {
      status.value = KeyboardMusicStatus.failed;
      failure.value = '开启失败：${error.message ?? error.code}';
      AppLogger.instance.error(
        'KeyboardMusic',
        '开启全局键盘捕获失败',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  /// 停止捕获。[reason] 会写进日志：同一条「已停止」背后可能是用户点停止、
  /// 离开页面、切分区、最小化到托盘，不看原因就永远分不清偶发中断是谁干的。
  Future<void> stop({String reason = '未说明原因'}) async {
    _detachWindowListener();
    _stopHeartbeat();
    stopNotice.value = null;
    if (status.value == KeyboardMusicStatus.idle) {
      return;
    }
    // 先抓一份快照再停：停完计数就清零了，看不出这次捕获期间钩子到底有没有工作。
    final snapshot = await _readDiagnostics();
    status.value = KeyboardMusicStatus.idle;
    diagnostics.value = null;
    try {
      await _channel.invokeMethod<void>('stop');
      final suffix = snapshot == null ? '' : '；运行期快照：${snapshot.describe()}';
      AppLogger.instance.info('KeyboardMusic', '全局键盘捕获已停止（原因：$reason）$suffix');
    } on PlatformException catch (error, stackTrace) {
      AppLogger.instance.error(
        'KeyboardMusic',
        '停止全局键盘捕获失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<KeyboardMusicDiagnostics?> _readDiagnostics() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('diagnostics');
      if (raw is Map) {
        return KeyboardMusicDiagnostics.fromMap(raw);
      }
    } catch (_) {
      // 原生层没实现或已经销毁（例如测试环境）：读不到就算了，不能影响停止。
    }
    return null;
  }

  void _startHeartbeat() {
    _heartbeat?.cancel();
    _heartbeatTicks = 0;
    _lastBeatAt = null;
    diagnostics.value = null;
    _heartbeat = Timer.periodic(_heartbeatInterval, (_) => unawaited(_beat()));
    unawaited(_beat());
  }

  void _stopHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = null;
    _heartbeatTicks = 0;
    _lastBeatAt = null;
  }

  Future<void> _beat() async {
    if (status.value != KeyboardMusicStatus.running) {
      return;
    }
    final now = DateTime.now();
    final previous = _lastBeatAt;
    _lastBeatAt = now;
    final gap = previous == null ? Duration.zero : now.difference(previous);
    final snapshot = await _readDiagnostics();
    // 等待期间可能已经被用户停掉了：别把过期快照写回界面。
    if (snapshot == null || status.value != KeyboardMusicStatus.running) {
      return;
    }
    // 原生层收不到电源通知时的兜底：睡眠期间 Dart 定时器不跑，恢复后第一次
    // 心跳会看到一段异常长的墙钟间隔，至少要在日志里留下证据。
    if (gap > _heartbeatGapThreshold) {
      AppLogger.instance.warn(
        'KeyboardMusic',
        '心跳间歇 ${gap.inSeconds} 秒（疑似系统睡眠/锁屏，未收到原生电源通知）；'
            '${snapshot.describe()}',
      );
    }
    diagnostics.value = snapshot;
    _heartbeatTicks += 1;
    if (_heartbeatTicks % _heartbeatLogEveryTicks == 0) {
      AppLogger.instance.debug('KeyboardMusic', '心跳：${snapshot.describe()}');
    }
    if (!snapshot.running) {
      _markLost('原生层报告捕获已停止', snapshot);
    }
  }

  /// 捕获在运行中失效：恢复界面状态并留下 warn 日志。
  void _markLost(String detail, KeyboardMusicDiagnostics? snapshot) {
    if (status.value != KeyboardMusicStatus.running) {
      return;
    }
    _stopHeartbeat();
    _detachWindowListener();
    status.value = KeyboardMusicStatus.idle;
    diagnostics.value = null;
    stopNotice.value = '$detail，键盘已归还系统；请重新开始捕获。';
    final suffix = snapshot == null ? '' : '；快照：${snapshot.describe()}';
    AppLogger.instance.warn('KeyboardMusic', '捕获中途失效：$detail$suffix');
  }

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0.0, 1.0);
    try {
      await _channel.invokeMethod<void>('setVolume', {'volume': _volume});
    } on PlatformException catch (error, stackTrace) {
      AppLogger.instance.error(
        'KeyboardMusic',
        '设置音量失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 切换音色风格。未开始捕获时只记住选择，下次 start 一并下发。
  Future<void> setStyle(KeyboardMusicStyle value) async {
    if (_style == value) {
      return;
    }
    _style = value;
    try {
      await _channel.invokeMethod<void>('setStyle', {'style': value.id});
    } on PlatformException catch (error, stackTrace) {
      AppLogger.instance.error(
        'KeyboardMusic',
        '切换音色失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 播放模式：打开（或复用）音频设备，与捕获共用同一套音源与音色。
  Future<bool> startAudioSession() async {
    try {
      final started = await _channel.invokeMethod<bool>('startAudio', {
        'volume': _volume,
        'style': _style.id,
      });
      return started ?? false;
    } on PlatformException catch (error, stackTrace) {
      AppLogger.instance.error(
        'KeyboardMusic',
        '打开播放音频失败',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 播放结束或离开页面时归还音频设备；捕获期间原生层会忽略这次调用。
  Future<void> stopAudioSession() async {
    try {
      await _channel.invokeMethod<void>('stopAudio');
    } on PlatformException catch (error, stackTrace) {
      AppLogger.instance.error(
        'KeyboardMusic',
        '关闭播放音频失败',
        error: error,
        stackTrace: stackTrace,
      );
    } on MissingPluginException {
      // 没有原生实现时无需归还。
    }
  }

  /// 播放模式发一个音：不经过钩子，也不改变捕获状态。
  Future<void> playNote({required int vk, required int scan}) async {
    try {
      await _channel.invokeMethod<void>('playNote', {'vk': vk, 'scan': scan});
    } on PlatformException catch (error) {
      // 单个音没响不该打断整首曲子，留一条 debug 即可。
      AppLogger.instance.debug('KeyboardMusic', '播放音符失败：${error.code}');
    } on MissingPluginException {
      // 测试环境或没有原生实现时静默跳过。
    }
  }

  Future<void> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'keys':
        final arguments = call.arguments;
        if (arguments is List) {
          for (final item in arguments) {
            if (item is! Map) {
              continue;
            }
            final vk = item['vk'];
            final down = item['down'];
            final sound = item['sound'];
            if (vk is int && down is bool) {
              _events.add(
                KeyboardMusicKeyEvent(
                  vk: vk,
                  down: down,
                  sound: sound is String ? sound : 'none',
                ),
              );
            }
          }
        }
        return;
      case 'power':
        _handlePowerEvent(call.arguments);
        return;
      case 'stopped':
        // 原生层已经把钩子和音频收掉了，这里只同步状态并说明原因。
        _stopHeartbeat();
        _detachWindowListener();
        status.value = KeyboardMusicStatus.idle;
        diagnostics.value = null;
        final reason = call.arguments is String ? call.arguments as String : '';
        final (String notice, bool isWarning) = switch (reason) {
          'emergency' => ('捕获已由紧急快捷键 Ctrl+Alt+Q 停止。', false),
          'hookexit' => ('键盘钩子已失效（钩子线程退出），捕获已中断；请重新开始捕获。', true),
          'audiolost' => ('音频输出已中断（输出设备被切换或移除），捕获已自动停止；请重新开始捕获。', true),
          'systemSleep' => ('系统进入睡眠，捕获已自动停止；唤醒后键盘已归还系统，需要时请重新开始捕获。', false),
          _ => ('捕获已被系统中断；请重新开始捕获。', true),
        };
        stopNotice.value = notice;
        if (isWarning) {
          AppLogger.instance.warn(
            'KeyboardMusic',
            '捕获被原生层中断：${reason.isEmpty ? 'unknown' : reason}',
          );
        } else if (reason == 'systemSleep') {
          AppLogger.instance.info('KeyboardMusic', '系统进入睡眠，捕获已自动停止');
        } else {
          AppLogger.instance.info('KeyboardMusic', '捕获已由紧急快捷键停止');
        }
    }
  }

  /// 原生层经 `WM_POWERBROADCAST` 上报的睡眠/唤醒；只落日志。
  /// 捕获在挂起时已经被原生侧停掉，界面状态交给随后的 `stopped`。
  void _handlePowerEvent(Object? arguments) {
    final event = arguments is Map ? arguments['event'] : null;
    final seconds = arguments is Map && arguments['seconds'] is int
        ? arguments['seconds'] as int
        : 0;
    if (event == 'suspend') {
      AppLogger.instance.info('KeyboardMusic', '系统进入睡眠，正在归还键盘');
      return;
    }
    if (event == 'resume') {
      AppLogger.instance.info(
        'KeyboardMusic',
        seconds > 0 ? '系统已从睡眠恢复（睡眠 $seconds 秒）' : '系统已从睡眠恢复',
      );
      return;
    }
    AppLogger.instance.debug('KeyboardMusic', '未识别的电源事件：$event');
  }

  Future<void> _attachWindowListener() async {
    if (_watchingWindow) {
      return;
    }
    try {
      await windowManager.ensureInitialized();
      windowManager.addListener(this);
      _watchingWindow = true;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'KeyboardMusic',
        '监听窗口状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _detachWindowListener() {
    if (!_watchingWindow) {
      return;
    }
    _watchingWindow = false;
    try {
      windowManager.removeListener(this);
    } catch (_) {
      // 窗口管理器已销毁时忽略：进程退出本来就会收掉钩子。
    }
  }

  @override
  void onWindowMinimize() {
    // 最小化会被托盘拦下并隐藏窗口，此时必须恢复键盘，否则用户无键可用。
    unawaited(stop(reason: '窗口最小化到托盘'));
  }

  @override
  void onWindowClose() {
    unawaited(stop(reason: '窗口关闭到托盘'));
  }
}
