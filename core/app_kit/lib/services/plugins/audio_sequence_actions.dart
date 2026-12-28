import '../../modules/task/records/task_center_service.dart';
import 'audio_sequence_service.dart';
import 'audio_synth.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// 播放一段音频序列，并自动在任务中心登记执行记录。
final class AudioSequencePlayHandler
    implements
        PluginActionHandler,
        PluginActionPermissionAware,
        PluginActionTimeoutAware {
  AudioSequencePlayHandler({
    this.audioPort,
    this.taskCenter,
    this.service,
    this.tick,
  });

  final SynthAudioPort? audioPort;
  final TaskCenterService? taskCenter;
  final AudioSequenceService? service;
  final Duration? tick;

  @override
  String get id => 'audio.sequence.play';

  @override
  Set<String> get requiredPermissions => const <String>{'audio.output'};

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final notes = _parseNotes(params['notes']);
    if (notes == null) {
      return const PluginActionResult.failure(
        'notes 必须是非空数组，每项包含 0~255 的 vk 与正数 beats',
        code: 'bad_params',
      );
    }
    final bpm = _bpm(params['bpm']);
    final instrument = _text(params['instrument']) ?? 'marimba';
    final volume = _volume(params['volume']) ?? 0.75;
    final label = _text(params['label']) ?? '插件音频播放';
    final handle = await (service ?? AudioSequenceService.instance).start(
      pluginId: context.pluginId,
      request: AudioSequenceRequest(
        label: label,
        notes: notes,
        bpm: bpm,
        instrument: instrument,
        volume: volume,
      ),
      audio: audioPort,
      taskCenter: taskCenter,
      tick: tick ?? const Duration(milliseconds: 50),
    );
    if (handle == null) {
      return const PluginActionResult.failure(
        '音频序列未能启动：请检查音符或音频设备',
        code: 'audio_sequence_failed',
      );
    }
    return PluginActionResult(
      state: <String, Object?>{
        'runId': handle.runId,
        'taskId': handle.taskId,
        'noteCount': handle.noteCount,
        'durationMs': handle.durationMs,
      },
      toast: '开始播放',
    );
  }
}

/// 停止当前插件或指定 runId 的音频序列。
final class AudioSequenceStopHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  AudioSequenceStopHandler({this.service});

  final AudioSequenceService? service;

  @override
  String get id => 'audio.sequence.stop';

  @override
  Set<String> get requiredPermissions => const <String>{'audio.output'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final target = service ?? AudioSequenceService.instance;
    final runId = _text(params['runId']);
    if (runId != null) {
      final stopped = await target.stop(runId);
      if (!stopped) {
        return const PluginActionResult(
          ok: false,
          code: 'not_found',
          message: '音频序列不存在或已经结束',
        );
      }
      return const PluginActionResult(toast: '已停止播放');
    }
    final count = await target.stopForPlugin(context.pluginId);
    return PluginActionResult(
      state: <String, Object?>{'stoppedCount': count},
      toast: count == 0 ? '没有正在播放的音频' : '已停止播放',
    );
  }
}

/// 查询当前插件的音频序列进度。
final class AudioSequenceStatusHandler implements PluginActionHandler {
  AudioSequenceStatusHandler({this.service});

  final AudioSequenceService? service;

  @override
  String get id => 'audio.sequence.status';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final runs = (service ?? AudioSequenceService.instance).statusForPlugin(
      context.pluginId,
    );
    return PluginActionResult(
      state: <String, Object?>{'runs': runs, 'count': runs.length},
    );
  }
}

List<AudioSequenceNote>? _parseNotes(Object? raw) {
  if (raw is! List || raw.isEmpty || raw.length > 512) {
    return null;
  }
  final result = <AudioSequenceNote>[];
  for (final item in raw) {
    if (item is! Map) {
      return null;
    }
    final vk = item['vk'];
    if (vk is! int || vk < 0 || vk > 255) {
      return null;
    }
    final scan = item['scan'];
    final beats = item['beats'];
    final beatValue = beats is num ? beats.toDouble() : 1.0;
    if (beatValue <= 0 || beatValue > 8) {
      return null;
    }
    result.add(
      AudioSequenceNote(vk: vk, scan: scan is int ? scan : 0, beats: beatValue),
    );
  }
  return result;
}

double _bpm(Object? raw) {
  if (raw is! num) {
    return 120;
  }
  return raw.toDouble().clamp(20, 400);
}

double? _volume(Object? raw) {
  if (raw is! num) {
    return null;
  }
  return (raw.toDouble() / 100).clamp(0.0, 1.0);
}

String? _text(Object? raw) {
  final text = raw is String ? raw.trim() : '';
  return text.isEmpty ? null : text;
}
