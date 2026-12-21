import 'dart:async';

import '../../core/app_logger.dart';
import '../../models/task_record.dart';
import '../../modules/task/records/task_center_service.dart';
import 'audio_synth.dart';

/// 一个待播放音符；`beats` 是相对上一音符的时值。
final class AudioSequenceNote {
  const AudioSequenceNote({required this.vk, this.scan = 0, this.beats = 1});

  final int vk;
  final int scan;
  final double beats;
}

/// 一次音频序列请求。
final class AudioSequenceRequest {
  const AudioSequenceRequest({
    required this.label,
    required this.notes,
    this.bpm = 120,
    this.instrument = 'marimba',
    this.volume = 0.75,
  });

  final String label;
  final List<AudioSequenceNote> notes;
  final double bpm;
  final String instrument;
  final double volume;
}

/// 启动成功后的句柄。
final class AudioSequenceHandle {
  const AudioSequenceHandle({
    required this.runId,
    required this.taskId,
    required this.noteCount,
    required this.durationMs,
  });

  final String runId;
  final String taskId;
  final int noteCount;
  final int durationMs;
}

/// 宿主 Dart 音频序列服务：播放音符、更新任务中心、支持取消。
///
/// 插件只发起 `audio.sequence.play` / `stop`；任务记录由宿主统一写，
/// 页面/CLI/机器人从任务中心看到同一份进度。
final class AudioSequenceService {
  AudioSequenceService._();

  static final AudioSequenceService instance = AudioSequenceService._();

  final Map<String, _AudioSequenceRun> _runs = <String, _AudioSequenceRun>{};
  int _sequence = 0;

  Future<AudioSequenceHandle?> start({
    required String pluginId,
    required AudioSequenceRequest request,
    SynthAudioPort? audio,
    TaskCenterService? taskCenter,
    Duration tick = const Duration(milliseconds: 50),
  }) async {
    if (request.notes.isEmpty) {
      return null;
    }
    final port = audio ?? SystemSynthAudioPort();
    final tasks = taskCenter ?? TaskCenterService.instance;
    final record = tasks.begin(
      source: TaskRecordSource.plugin,
      label: request.label,
      detail: '${request.notes.length} 个音符',
      initiatorId: pluginId,
      initiatorName: pluginId,
    );
    final opened = await port.start(
      volume: request.volume,
      instrument: request.instrument,
    );
    if (!opened) {
      tasks.completeFailed(record, detail: '音频设备打开失败');
      return null;
    }

    final runId =
        'audio_${DateTime.now().microsecondsSinceEpoch}_${_sequence++}';
    final starts = <int>[];
    var elapsed = 0.0;
    final beatMs = 60000 / request.bpm;
    for (final note in request.notes) {
      starts.add(elapsed.round());
      elapsed += note.beats * beatMs;
    }
    final durationMs = elapsed.round();
    final run = _AudioSequenceRun(
      runId: runId,
      pluginId: pluginId,
      record: record,
      notes: request.notes,
      starts: starts,
      durationMs: durationMs,
      audio: port,
      taskCenter: tasks,
      stopwatch: Stopwatch()..start(),
    );
    _runs[runId] = run;
    run.timer = Timer.periodic(tick, (_) => _tick(run));
    tasks.updateProgress(
      record,
      completed: 0,
      total: request.notes.length,
      detail: '播放中',
    );
    return AudioSequenceHandle(
      runId: runId,
      taskId: record.id,
      noteCount: request.notes.length,
      durationMs: durationMs,
    );
  }

  /// 停止某个插件当前所有序列；返回停止数量。
  Future<int> stopForPlugin(String pluginId) async {
    final targets = _runs.values
        .where((run) => run.pluginId == pluginId)
        .toList(growable: false);
    for (final run in targets) {
      await _finish(run, cancelled: true);
    }
    return targets.length;
  }

  /// 按 runId 停止；不存在返回 false。
  Future<bool> stop(String runId) async {
    final run = _runs[runId];
    if (run == null) {
      return false;
    }
    await _finish(run, cancelled: true);
    return true;
  }

  List<Map<String, Object?>> statusForPlugin(String pluginId) {
    return <Map<String, Object?>>[
      for (final run in _runs.values)
        if (run.pluginId == pluginId)
          <String, Object?>{
            'runId': run.runId,
            'taskId': run.record.id,
            'noteCount': run.notes.length,
            'played': run.played,
            'durationMs': run.durationMs,
            'elapsedMs': run.stopwatch.elapsedMilliseconds,
          },
    ];
  }

  Future<void> _tick(_AudioSequenceRun run) async {
    if (!_runs.containsKey(run.runId) || run.ticking) {
      return;
    }
    run.ticking = true;
    try {
      final elapsed = run.stopwatch.elapsedMilliseconds;
      while (run.played < run.notes.length &&
          run.starts[run.played] <= elapsed) {
        final note = run.notes[run.played];
        try {
          await run.audio.noteOn(vk: note.vk, scan: note.scan);
        } catch (error) {
          AppLogger.instance.warn('AudioSequence', '播放音符失败：$error');
        }
        run.played += 1;
        run.taskCenter.updateProgress(
          run.record,
          completed: run.played,
          total: run.notes.length,
        );
      }
      if (run.played >= run.notes.length && elapsed >= run.durationMs) {
        await _finish(run, cancelled: false);
      }
    } finally {
      run.ticking = false;
    }
  }

  Future<void> _finish(_AudioSequenceRun run, {required bool cancelled}) async {
    final removed = _runs.remove(run.runId);
    if (removed == null) {
      return;
    }
    run.timer?.cancel();
    run.stopwatch.stop();
    try {
      await run.audio.stop();
    } catch (error) {
      AppLogger.instance.warn('AudioSequence', '关闭音频失败：$error');
    }
    if (cancelled) {
      run.taskCenter.completeCancelled(run.record, detail: '已停止');
    } else {
      run.taskCenter.completeSuccess(
        run.record,
        detail: '播放完成（${run.notes.length} 个音符）',
      );
    }
  }
}

final class _AudioSequenceRun {
  _AudioSequenceRun({
    required this.runId,
    required this.pluginId,
    required this.record,
    required this.notes,
    required this.starts,
    required this.durationMs,
    required this.audio,
    required this.taskCenter,
    required this.stopwatch,
  });

  final String runId;
  final String pluginId;
  final TaskRecord record;
  final List<AudioSequenceNote> notes;
  final List<int> starts;
  final int durationMs;
  final SynthAudioPort audio;
  final TaskCenterService taskCenter;
  final Stopwatch stopwatch;
  Timer? timer;
  int played = 0;
  bool ticking = false;
}
