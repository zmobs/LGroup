import 'dart:async';

import 'package:lgroup_task_core/lgroup_task_core.dart';

import '../../core/app_logger.dart';
import '../../modules/task/runtime/task_context.dart';
import '../../modules/task/runtime/task_manager.dart';
import '../../modules/task/runtime/task_submission.dart';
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

/// 宿主 Dart 音频序列服务：播放音符、经 TaskManager 托管、支持取消。
///
/// 插件只发起 `audio.sequence.play` / `stop`；任务记录与生命周期由
/// [TaskManager] 统一管理，页面/CLI/机器人从任务中心看到同一份进度。
final class AudioSequenceService {
  AudioSequenceService._();

  static final AudioSequenceService instance = AudioSequenceService._();

  final Map<String, _AudioSequenceRun> _runs = <String, _AudioSequenceRun>{};

  Future<AudioSequenceHandle?> start({
    required String pluginId,
    required AudioSequenceRequest request,
    SynthAudioPort? audio,
    TaskManager? taskCenter,
    Duration tick = const Duration(milliseconds: 50),
  }) async {
    if (request.notes.isEmpty) {
      return null;
    }
    final port = audio ?? SystemSynthAudioPort();
    final manager = taskCenter ?? TaskManager.instance;
    final starts = <int>[];
    var elapsed = 0.0;
    final beatMs = 60000 / request.bpm;
    for (final note in request.notes) {
      starts.add(elapsed.round());
      elapsed += note.beats * beatMs;
    }
    final durationMs = elapsed.round();
    final opened = Completer<bool>();
    _AudioSequenceRun? currentRun;
    final definitionId = 'plugin:$pluginId:audio.sequence';

    final handle = await manager.submit(
      TaskSubmission(
        spec: TaskSpec(
          label: request.label,
          sourceId: 'plugin',
          sourceLabel: '插件',
          definitionId: definitionId,
          detail: '${request.notes.length} 个音符',
          priority: TaskPriority.normal,
          lane: 'device',
          timeout: Duration(milliseconds: durationMs + 10000),
          cancelable: true,
          queuePolicy: TaskQueuePolicy.replace,
          initiatorId: pluginId,
          initiatorName: pluginId,
        ),
        onCancel: () async {
          final run = currentRun;
          if (run != null) {
            await _finish(run, cancelled: true);
          }
        },
        work: (context) async {
          final started = await port.start(
            volume: request.volume,
            instrument: request.instrument,
          );
          if (!started) {
            if (!opened.isCompleted) {
              opened.complete(false);
            }
            return const TaskOutcome.failed(detail: '音频设备打开失败');
          }
          if (context.isCancelled) {
            try {
              await port.stop();
            } catch (_) {}
            if (!opened.isCompleted) {
              opened.complete(false);
            }
            return const TaskOutcome.cancelled(detail: '已停止');
          }
          if (!opened.isCompleted) {
            opened.complete(true);
          }
          final run = _AudioSequenceRun(
            runId: context.runId,
            taskId: context.recordId ?? '',
            pluginId: pluginId,
            context: context,
            notes: request.notes,
            starts: starts,
            durationMs: durationMs,
            audio: port,
            manager: manager,
            stopwatch: Stopwatch()..start(),
          );
          currentRun = run;
          _runs[run.runId] = run;
          context.reportProgress(
            completed: 0,
            total: request.notes.length,
            detail: '播放中',
          );
          run.timer = Timer.periodic(tick, (_) => _tick(run));
          return run.completer.future;
        },
      ),
    );
    unawaited(
      handle.done.then((_) {
        if (!opened.isCompleted) {
          opened.complete(false);
        }
      }),
    );
    final ok = await opened.future;
    if (!ok) {
      return null;
    }
    return AudioSequenceHandle(
      runId: handle.runId,
      taskId: handle.recordId ?? '',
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
      await run.manager.cancel(runId: run.runId);
    }
    return targets.length;
  }

  /// 按 runId 停止；不存在返回 false。
  Future<bool> stop(String runId) async {
    final run = _runs[runId];
    if (run == null) {
      return false;
    }
    final result = await run.manager.cancel(runId: runId);
    return result.accepted;
  }

  List<Map<String, Object?>> statusForPlugin(String pluginId) {
    return <Map<String, Object?>>[
      for (final run in _runs.values)
        if (run.pluginId == pluginId)
          <String, Object?>{
            'runId': run.runId,
            'taskId': run.taskId,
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
        run.context.reportProgress(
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
    if (!run.completer.isCompleted) {
      run.completer.complete(
        cancelled
            ? const TaskOutcome.cancelled(detail: '已停止')
            : TaskOutcome.succeeded(detail: '播放完成（${run.notes.length} 个音符）'),
      );
    }
  }
}

final class _AudioSequenceRun {
  _AudioSequenceRun({
    required this.runId,
    required this.taskId,
    required this.pluginId,
    required this.context,
    required this.notes,
    required this.starts,
    required this.durationMs,
    required this.audio,
    required this.manager,
    required this.stopwatch,
  });

  final String runId;
  final String taskId;
  final String pluginId;
  final TaskExecutionContext context;
  final List<AudioSequenceNote> notes;
  final List<int> starts;
  final int durationMs;
  final SynthAudioPort audio;
  final TaskManager manager;
  final Stopwatch stopwatch;
  final Completer<TaskOutcome> completer = Completer<TaskOutcome>();
  Timer? timer;
  int played = 0;
  bool ticking = false;
}
