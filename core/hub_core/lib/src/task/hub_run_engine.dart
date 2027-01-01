import 'dart:async';

import '../daemon/hub_event_bus.dart';
import '../room/hub_run_store.dart';
import 'hub_task_engine.dart';
import 'hub_task_policy.dart';
import 'hub_task_projection.dart';
import 'hub_task_store.dart';

/// 多步 run 中某一步的执行上下文（由调用方按 bot 名册解析）。
class HubRunBotContext {
  const HubRunBotContext({
    required this.botId,
    this.botName = '',
    required this.ownerTerminalId,
    required this.capabilities,
    required this.writeCapabilities,
    this.approvalMode = HubTaskApprovalMode.trust,
    this.allowWriteAuto = false,
    this.allowMediumAuto = false,
  });

  final String botId;
  final String botName;
  final String ownerTerminalId;
  final Set<String> capabilities;
  final Set<String> writeCapabilities;
  final HubTaskApprovalMode approvalMode;
  final bool allowWriteAuto;
  final bool allowMediumAuto;
}

typedef HubRunBotResolver = HubRunBotContext Function(String botId, HubRun run);

/// 多步 run 的一步定义：可指定不同 bot/终端，实现单 Hub 内多 bot 推进。
class HubRunStepSpec {
  const HubRunStepSpec({
    required this.actionId,
    this.instruction = '',
    this.args = const <String, dynamic>{},
    this.botId = '',
    this.botName = '',
    this.ownerTerminalId = '',
    this.capabilities,
    this.writeCapabilities,
    this.approvalMode,
    this.allowWriteAuto,
    this.allowMediumAuto,
    this.script = '',
    this.appSessionId = '',
    this.appId = '',
  });

  final String actionId;
  final String instruction;
  final Map<String, dynamic> args;
  final String botId;
  final String botName;
  final String ownerTerminalId;
  final Set<String>? capabilities;
  final Set<String>? writeCapabilities;
  final HubTaskApprovalMode? approvalMode;
  final bool? allowWriteAuto;
  final bool? allowMediumAuto;
  final String script;
  final String appSessionId;
  final String appId;
}

class HubRunSweepResult {
  const HubRunSweepResult({required this.timedOutRuns});

  final int timedOutRuns;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'timedOutRuns': timedOutRuns,
  };
}

/// 任务群多步 run 编排器（纯 Dart，单 Hub 内 controller 骨架）：
/// - 创建 run + 步骤并投影进度卡消息（`runs.card_message_id`）；
/// - 按 seq 逐步把步骤派发成 Hub 任务（支持不同 bot/终端）；
/// - 任务终态自动推进下一步或收敛 run 终态（终态保留）；
/// - 支持取消、超时扫描与重启后中断投影恢复。
class HubRunEngine {
  HubRunEngine({
    required this.runs,
    required this.taskEngine,
    HubRunProgressProjector? projector,
    HubEventBus? events,
    HubRunBotResolver? botResolver,
    Duration runTtl = const Duration(hours: 24),
    DateTime Function()? clock,
  }) : tasks = taskEngine.store,
       _projector = projector,
       _events = events,
       _botResolver = botResolver,
       _runTtl = runTtl,
       _clock = clock ?? DateTime.now {
    taskEngine.addTerminalListener(_handleTaskTerminal);
  }

  final HubRunStore runs;
  final HubTaskEngine taskEngine;
  final HubTaskStore tasks;
  final HubRunProgressProjector? _projector;
  final HubEventBus? _events;
  final HubRunBotResolver? _botResolver;
  final Duration _runTtl;
  final DateTime Function() _clock;

  final Map<String, Map<String, HubRunStepSpec>> _stepSpecs =
      <String, Map<String, HubRunStepSpec>>{};
  final Set<String> _advancing = <String>{};
  final Set<Future<void>> _pending = <Future<void>>{};

  int _nowMs() => _clock().millisecondsSinceEpoch;

  void _emit(String type, Map<String, dynamic> payload) {
    _events?.emit(type, payload);
  }

  /// 等待所有在途推进结束（测试用）。
  Future<void> get idle async {
    while (_pending.isNotEmpty) {
      final pending = List<Future<void>>.of(_pending);
      await Future.wait<void>(
        pending.map((future) => future.catchError((Object _) {})),
      );
    }
  }

  Future<T> _track<T>(Future<T> future) {
    late final Future<void> tracked;
    tracked = future.then<void>((_) {}).whenComplete(() {
      _pending.remove(tracked);
    });
    _pending.add(tracked);
    return future;
  }

  HubRun _projectRun(
    HubRun run,
    List<HubRunStep> steps, {
    String? note,
    String? phase,
  }) {
    final projector = _projector;
    if (projector == null) {
      return run;
    }
    final message = projector.projectRun(run, steps, note: note, phase: phase);
    if (message == null) {
      return run;
    }
    if (run.cardMessageId != message.id) {
      return runs.updateRun(run.runId, cardMessageId: message.id) ?? run;
    }
    return run;
  }

  // ---- 创建与推进 ----

  Future<HubRun?> startRun({
    String? runId,
    required String botId,
    String botName = '',
    String ownerTerminalId = '',
    String requesterId = '',
    String topicId = '',
    String triggerMessageId = '',
    String instruction = '',
    String projectId = '',
    List<HubRunStepSpec> steps = const <HubRunStepSpec>[],
    int? expiresAtMs,
    Duration? ttl,
  }) async {
    if (steps.isEmpty) {
      throw const HubTaskException('invalid_args', 'run 至少需要一个步骤');
    }
    for (final step in steps) {
      if (step.actionId.trim().isEmpty) {
        throw const HubTaskException('invalid_args', '步骤 actionId 不能为空');
      }
    }
    final id = (runId == null || runId.trim().isEmpty)
        ? runs.newRunId()
        : runId.trim();
    final existing = runs.getRun(id);
    if (existing != null) {
      return advance(id);
    }
    final now = _nowMs();
    final effectiveExpiresAt =
        expiresAtMs ?? now + (ttl ?? _runTtl).inMilliseconds;
    runs.start(
      runId: id,
      botId: botId.trim(),
      ownerTerminalId: ownerTerminalId.trim(),
      requesterId: requesterId.trim(),
      topicId: topicId.trim(),
      triggerMessageId: triggerMessageId.trim(),
      instruction: instruction.trim(),
      projectId: projectId.trim(),
      expiresAtMs: effectiveExpiresAt,
    );
    final specByStep = <String, HubRunStepSpec>{};
    var seq = 1;
    for (final spec in steps) {
      final action = spec.actionId.trim();
      final summary = spec.instruction.trim().isEmpty
          ? action
          : spec.instruction.trim();
      final step = runs.startStep(
        runId: id,
        seq: seq++,
        actionId: action,
        status: 'pending',
        summary: summary,
      );
      specByStep[step.stepId] = spec;
    }
    _stepSpecs[id] = specByStep;
    final created = runs.getRun(id)!;
    final projected = _projectRun(created, runs.listSteps(id));
    _emit('run.created', <String, dynamic>{
      'run': projected.toJson(),
      'steps': <Map<String, dynamic>>[
        for (final step in runs.listSteps(id)) step.toJson(),
      ],
    });
    await _track(_advance(id));
    return runs.getRun(id);
  }

  Future<HubRun?> advance(String runId) => _track(_advance(runId));

  Future<HubRun?> _advance(String runId) async {
    if (_advancing.contains(runId)) {
      return runs.getRun(runId);
    }
    _advancing.add(runId);
    try {
      while (true) {
        var run = runs.getRun(runId);
        if (run == null || !run.isActive) {
          return run;
        }
        var steps = runs.listSteps(runId);
        HubRunStep? active;
        for (final step in steps) {
          if (step.status == 'running') {
            active = step;
            break;
          }
        }
        if (active != null) {
          final task = active.taskId.trim().isEmpty
              ? null
              : tasks.getTask(active.taskId.trim());
          if (task == null || !task.isTerminal) {
            final projected = _projectRun(run, steps);
            return projected;
          }
          _applyStepTerminal(active, task, null);
          run = runs.getRun(runId);
          if (run == null || !run.isActive) {
            return run;
          }
          steps = runs.listSteps(runId);
        }
        HubRunStep? pending;
        for (final step in steps) {
          if (step.status == 'pending') {
            pending = step;
            break;
          }
        }
        if (pending == null) {
          HubRunStep? failed;
          for (final step in steps) {
            if (step.status != 'succeeded') {
              failed = step;
              break;
            }
          }
          if (failed == null) {
            return _finishRun(run, 'succeeded', note: '全部步骤已完成');
          }
          return _finishRun(
            run,
            _runStatusForStep(failed.status),
            note: failed.summary,
          );
        }
        final spec =
            _stepSpecs[runId]?[pending.stepId] ??
            HubRunStepSpec(
              actionId: pending.actionId,
              instruction: pending.summary,
            );
        final context = _contextFor(run, spec);
        final taskId = tasks.newTaskId();
        final triggerBase = run.triggerMessageId.trim().isEmpty
            ? run.runId
            : run.triggerMessageId.trim();
        final trigger = '$triggerBase:step:${pending.seq}';
        runs.updateStep(
          runId,
          pending.stepId,
          status: 'running',
          taskId: taskId,
        );
        final instruction = spec.instruction.trim().isEmpty
            ? (run.instruction.trim().isEmpty
                  ? '执行 ${pending.actionId}'
                  : run.instruction.trim())
            : spec.instruction.trim();
        final request = HubTaskSubmitRequest(
          taskId: taskId,
          botId: context.botId,
          botName: context.botName,
          ownerTerminalId: context.ownerTerminalId,
          capabilities: context.capabilities,
          writeCapabilities: context.writeCapabilities,
          approvalMode: context.approvalMode,
          allowWriteAuto: context.allowWriteAuto,
          allowMediumAuto: context.allowMediumAuto,
          actionId: pending.actionId,
          args: spec.args,
          script: spec.script,
          instruction: instruction,
          requesterId: run.requesterId,
          triggerMessageId: trigger,
          topicId: run.topicId,
          projectId: run.projectId,
          appSessionId: spec.appSessionId,
          appId: spec.appId,
          review: const HubTaskReview(verdict: 'approve'),
        );
        _projectRun(runs.getRun(runId) ?? run, runs.listSteps(runId));
        await taskEngine.submitTask(request);
      }
    } finally {
      _advancing.remove(runId);
    }
  }

  HubRunBotContext _contextFor(HubRun run, HubRunStepSpec spec) {
    final botId = spec.botId.trim().isEmpty
        ? run.botId.trim()
        : spec.botId.trim();
    if (botId.isEmpty) {
      throw const HubTaskException('invalid_args', 'run 步骤缺少执行分身 botId');
    }
    HubRunBotContext? base;
    final resolver = _botResolver;
    if (resolver != null) {
      base = resolver(botId, run);
    }
    base ??= HubRunBotContext(
      botId: botId,
      botName: botId,
      ownerTerminalId: spec.ownerTerminalId.trim().isEmpty
          ? run.ownerTerminalId.trim()
          : spec.ownerTerminalId.trim(),
      capabilities: <String>{spec.actionId.trim()},
      writeCapabilities: const <String>{},
      approvalMode: spec.approvalMode ?? HubTaskApprovalMode.trust,
      allowWriteAuto: spec.allowWriteAuto ?? false,
      allowMediumAuto: spec.allowMediumAuto ?? false,
    );
    final ownerTerminalId = spec.ownerTerminalId.trim().isEmpty
        ? base.ownerTerminalId
        : spec.ownerTerminalId.trim();
    final botName = spec.botName.trim().isEmpty
        ? base.botName
        : spec.botName.trim();
    return HubRunBotContext(
      botId: botId,
      botName: botName,
      ownerTerminalId: ownerTerminalId,
      capabilities: spec.capabilities ?? base.capabilities,
      writeCapabilities: spec.writeCapabilities ?? base.writeCapabilities,
      approvalMode: spec.approvalMode ?? base.approvalMode,
      allowWriteAuto: spec.allowWriteAuto ?? base.allowWriteAuto,
      allowMediumAuto: spec.allowMediumAuto ?? base.allowMediumAuto,
    );
  }

  void _handleTaskTerminal(HubTask task, HubTaskEvent? event) {
    final step = runs.findStepByTask(task.id);
    if (step == null) {
      return;
    }
    final run = runs.getRun(step.runId);
    if (run == null || !run.isActive) {
      return;
    }
    if (step.isTerminal) {
      if (!_advancing.contains(run.runId)) {
        unawaited(advance(run.runId));
      }
      return;
    }
    _applyStepTerminal(step, task, event);
  }

  void _applyStepTerminal(HubRunStep step, HubTask task, HubTaskEvent? event) {
    final run = runs.getRun(step.runId);
    if (run == null || !run.isActive || step.isTerminal) {
      return;
    }
    final stepStatus = _stepStatusForTask(task);
    final summary = _summaryForTask(step, task, event);
    runs.updateStep(
      step.runId,
      step.stepId,
      status: stepStatus,
      summary: summary,
    );
    if (stepStatus != 'succeeded') {
      _finishRun(
        run,
        _runStatusForStep(stepStatus),
        note: summary,
        preservedStepId: step.stepId,
      );
      return;
    }
    final steps = runs.listSteps(run.runId);
    var allDone = true;
    for (final item in steps) {
      if (!item.isTerminal) {
        allDone = false;
        break;
      }
    }
    if (allDone) {
      _finishRun(run, 'succeeded', note: summary);
      return;
    }
    if (!_advancing.contains(run.runId)) {
      unawaited(advance(run.runId));
    }
  }

  HubRun _finishRun(
    HubRun run,
    String status, {
    String? note,
    String? preservedStepId,
  }) {
    final steps = runs.listSteps(run.runId);
    for (final step in steps) {
      if (step.isTerminal || step.stepId == preservedStepId) {
        continue;
      }
      runs.updateStep(
        run.runId,
        step.stepId,
        status: 'canceled',
        summary: '运行已终止',
      );
    }
    runs.finish(run.runId, status: status);
    final updated = runs.getRun(run.runId)!;
    final finalSteps = runs.listSteps(run.runId);
    final projected = _projectRun(updated, finalSteps, note: note);
    _emit('run.finished', <String, dynamic>{
      'run': projected.toJson(),
      'steps': <Map<String, dynamic>>[
        for (final step in finalSteps) step.toJson(),
      ],
      if (note != null && note.isNotEmpty) 'note': note,
    });
    return projected;
  }

  // ---- 取消 / 超时 / 恢复 ----

  Future<HubRun?> cancelRun(String runId, {String byId = ''}) async {
    final run = runs.getRun(runId);
    if (run == null || !run.isActive) {
      return run;
    }
    HubRunStep? active;
    for (final step in runs.listSteps(runId)) {
      if (step.status == 'running' && step.taskId.trim().isNotEmpty) {
        active = step;
        break;
      }
    }
    if (active != null) {
      final task = tasks.getTask(active.taskId.trim());
      if (task != null && !task.isTerminal) {
        await taskEngine.cancelTask(task.id, byId: byId);
        final after = runs.getRun(runId);
        if (after != null && !after.isActive) {
          return after;
        }
      }
    }
    final current = runs.getRun(runId);
    if (current == null || !current.isActive) {
      return current;
    }
    for (final step in runs.listSteps(runId)) {
      if (!step.isTerminal) {
        runs.updateStep(runId, step.stepId, status: 'canceled', summary: '已取消');
      }
    }
    return _finishRun(current, 'canceled', note: '已取消');
  }

  HubRunSweepResult sweepExpired() {
    final now = _nowMs();
    var timedOutRuns = 0;
    for (final run in runs.listActiveRuns()) {
      final expiresAt = run.expiresAtMs;
      if (expiresAt == null || expiresAt > now) {
        continue;
      }
      HubRunStep? active;
      for (final step in runs.listSteps(run.runId)) {
        if (step.status == 'running') {
          active = step;
          break;
        }
      }
      if (active != null && active.taskId.trim().isNotEmpty) {
        final task = tasks.getTask(active.taskId.trim());
        if (task != null && !task.isTerminal) {
          taskEngine.expireTask(task.id, error: '任务超时');
        }
      }
      final current = runs.getRun(run.runId);
      if (current != null && current.isActive) {
        for (final step in runs.listSteps(run.runId)) {
          if (!step.isTerminal) {
            runs.updateStep(
              run.runId,
              step.stepId,
              status: 'timeout',
              summary: '运行超时',
            );
          }
        }
        _finishRun(
          current,
          'timeout',
          note: '运行超时',
          preservedStepId: active?.stepId,
        );
      }
      timedOutRuns++;
    }
    return HubRunSweepResult(timedOutRuns: timedOutRuns);
  }

  /// 启动时把上一进程残留的 interrupted run 进度卡投影回终态（可从历史恢复）。
  int projectInterruptedRuns({int limit = 50}) {
    if (_projector == null) {
      return 0;
    }
    var count = 0;
    for (final run in runs.listRuns(limit: limit)) {
      if (run.status != 'interrupted') {
        continue;
      }
      _projectRun(run, runs.listSteps(run.runId), note: '主终端重启，运行已中断');
      count++;
    }
    return count;
  }

  static String _stepStatusForTask(HubTask task) => switch (task.status) {
    'success' => 'succeeded',
    'timeout' || 'expired' => 'timeout',
    'canceled' => 'canceled',
    _ => 'failed',
  };

  static String _runStatusForStep(String stepStatus) => switch (stepStatus) {
    'succeeded' => 'succeeded',
    'timeout' => 'timeout',
    'canceled' => 'canceled',
    _ => 'failed',
  };

  static String _summaryForTask(
    HubRunStep step,
    HubTask task,
    HubTaskEvent? event,
  ) {
    if (task.status == 'success') {
      final preview = event?.payload['preview'];
      if (preview is String && preview.trim().isNotEmpty) {
        return preview.trim();
      }
      if (task.progress.trim().isNotEmpty) {
        return task.progress.trim();
      }
      return step.summary;
    }
    final error = task.error?.trim() ?? '';
    if (error.isNotEmpty) {
      return error;
    }
    if (task.progress.trim().isNotEmpty) {
      return task.progress.trim();
    }
    return step.summary;
  }
}
