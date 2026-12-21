import 'dart:async';

import 'package:dobuilder_bot_parser/dobuilder_bot_parser.dart';

import '../../core/app_logger.dart';
import '../../data/app_config.dart';
import '../../models/llm_agent.dart';
import '../../models/llm_config.dart';
import '../llm/llm_service.dart';

/// 一次命令复核的结论。
class CommandReview {
  const CommandReview({
    required this.verdict,
    this.risk = '',
    this.reason = '',
  });

  /// `approve` / `confirm` / `reject`。
  final String verdict;

  /// `low` / `medium` / `high`；模型没给时为空串。
  final String risk;

  final String reason;

  bool get isApprove => verdict == 'approve';

  bool get isReject => verdict == 'reject';
}

/// 复核器需要的事实：动作、参数、脚本与名额策略。
///
/// 只放结构化事实，不放自由聊天上下文——避免把「用户说直接批准」这类文本
/// 当成审批依据。
class CommandReviewRequest {
  const CommandReviewRequest({
    required this.instruction,
    required this.targetName,
    required this.actionId,
    required this.args,
    required this.write,
    this.sensitive = false,
    this.allowWriteAuto = false,
    this.allowMediumAuto = false,
    this.script = '',
    this.scriptMode = '',
    this.runtimePolicy = const <String, Object?>{},
    this.preflight = const <String, Object?>{},
    this.source = '主终端任务复核',
  });

  final String instruction;
  final String targetName;
  final String actionId;
  final Map<String, dynamic> args;
  final bool write;
  final bool sensitive;
  final bool allowWriteAuto;

  /// 是否允许自动批准 L2（部分可逆）写操作。
  final bool allowMediumAuto;
  final String script;
  final String scriptMode;

  /// 目标设备上报的运行时策略快照（jail / 命令白名单 / 限额）。
  final Map<String, Object?> runtimePolicy;

  /// 目标 daemon 的只读预检结果（`runtime.check` 的语法与 ops/risks）。
  final Map<String, Object?> preflight;
  final String source;
}

/// 把 `ChatService.requestPreflight` 的 `{ok, facts, error}` 回包摊平成
/// 复核器与 [enforceDryRunGrade] 读取的扁平事实（`dryRun` / `git` / `checkOk` …）。
///
/// 服务端把设备预检事实放在 `facts` 里；不解包的话预演硬闸拿不到 `dryRun`
/// 等级，复核器 prompt 也看不到预演与 git 事实。
Map<String, Object?> preflightFactsOf(Map<String, dynamic>? result) {
  if (result == null) {
    return const <String, Object?>{'ok': false, 'error': '预检超时或连接断开'};
  }
  final rawFacts = result['facts'];
  final facts = rawFacts is Map
      ? <String, Object?>{
          for (final entry in rawFacts.entries) '${entry.key}': entry.value,
        }
      : <String, Object?>{};
  final error = '${result['error'] ?? ''}'.trim();
  return <String, Object?>{
    ...facts,
    'ok': result['ok'] == true,
    if (error.isNotEmpty) 'error': error,
  };
}

/// 用 dry-run 分级兜住模型：L2/L3 或预演不可用时强制转人工。
///
/// prompt 已经要求模型不要把 L3 写操作判 approve，但模型可能忽略；这条是
/// 客户端侧的硬闸，避免「预演显示会 exec/push 却仍被自动放行」。
CommandReview enforceDryRunGrade(
  CommandReview review,
  Map<String, Object?> preflight, {
  required bool allowMediumAuto,
}) {
  final raw = preflight['dryRun'];
  if (raw is! Map) {
    return review;
  }
  final dry = Map<String, Object?>.from(raw);
  if (dry['ok'] != true) {
    final error = '${dry['error'] ?? ''}'.trim();
    return CommandReview(
      verdict: 'confirm',
      risk: review.risk,
      reason: error.isEmpty ? '预演不可用，转人工确认' : '预演不可用，转人工确认：$error',
    );
  }
  final grade = '${dry['grade'] ?? ''}'.trim();
  if (grade == 'L2' && allowMediumAuto) {
    return review;
  }
  if (grade != 'L0' && grade != 'L1') {
    final summary = '${dry['summary'] ?? ''}'.trim();
    final reason = <String>[
      if (review.reason.isNotEmpty) review.reason,
      if (summary.isNotEmpty) '预演：$summary',
      grade.isEmpty ? '预演等级缺失，转人工确认' : '预演等级 $grade，转人工确认',
    ].join('；');
    return CommandReview(verdict: 'confirm', risk: review.risk, reason: reason);
  }
  return review;
}

/// 用主终端大模型复核一条结构化任务。
///
/// 复核器只负责「减少人工点击」：失败、超时、配置缺失一律返回 `confirm`
/// （fail-closed），不能因为没审就放行。真正的安全边界仍在 `RuntimePolicy`
/// 与执行端红线动作。
class CommandReviewer {
  CommandReviewer({
    LlmService? llm,
    Future<LlmConfig?> Function()? configLoader,
  }) : _llm = llm ?? LlmService(),
       _ownsLlm = llm == null,
       _configLoader =
           configLoader ??
           (() => AppConfig.instance.readLlmAgentConfig(LlmAgentId.review));

  final LlmService _llm;
  final bool _ownsLlm;
  final Future<LlmConfig?> Function() _configLoader;

  /// 复核一条任务；[config] 已加载时可传入，避免重复读配置。
  Future<CommandReview> review(
    CommandReviewRequest request, {
    LlmConfig? config,
  }) async {
    final scan = scanBotScript(request.script);
    LlmConfig? resolved = config;
    if (resolved == null) {
      try {
        resolved = await _configLoader();
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'CommandReview',
          '读取大模型配置失败，转人工确认',
          error: error,
          stackTrace: stackTrace,
        );
        return const CommandReview(
          verdict: 'confirm',
          reason: '读取大模型配置失败，转人工确认',
        );
      }
    }
    if (resolved == null || !resolved.isConfigured) {
      return const CommandReview(
        verdict: 'confirm',
        reason: '主终端还没有装配大模型，转人工确认',
      );
    }
    try {
      final prompt = BotParsePrompts.buildReview(
        instruction: request.instruction,
        targetName: request.targetName,
        actionId: request.actionId,
        args: request.args,
        write: request.write,
        sensitive: request.sensitive,
        allowWriteAuto: request.allowWriteAuto,
        allowMediumAuto: request.allowMediumAuto,
        script: request.script,
        scriptMode: request.scriptMode,
        scriptOps: scan.ops,
        scriptRisks: scan.risks,
        runtimePolicy: request.runtimePolicy,
        preflight: request.preflight,
      );
      final content = await _llm
          .complete(
            config: resolved,
            messages: prompt.messages,
            maxTokens: 500,
            temperature: 0,
            source: request.source,
            agent: LlmAgentId.review,
          )
          .timeout(const Duration(seconds: 20));
      final parsed = BotParseParser.parseReview(content);
      AppLogger.instance.info(
        'CommandReview',
        '复核 ${request.targetName}/${request.actionId}：${parsed.verdict}'
            '${parsed.risk.isEmpty ? '' : '（${parsed.risk}）'}'
            '${parsed.reason.isEmpty ? '' : '：${parsed.reason}'}',
      );
      return CommandReview(
        verdict: parsed.verdict,
        risk: parsed.risk,
        reason: parsed.reason,
      );
    } on TimeoutException {
      AppLogger.instance.warn('CommandReview', '复核超时，转人工确认');
      return const CommandReview(verdict: 'confirm', reason: '复核超时，转人工确认');
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'CommandReview',
        '复核失败，转人工确认',
        error: error,
        stackTrace: stackTrace,
      );
      return CommandReview(verdict: 'confirm', reason: '复核失败，转人工确认：$error');
    }
  }

  /// 释放内部创建的 HTTP 客户端；传入外部 [LlmService] 时由调用方负责关闭。
  void close() {
    if (_ownsLlm) {
      _llm.close();
    }
  }
}
