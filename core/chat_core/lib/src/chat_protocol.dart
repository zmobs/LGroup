/// 聊天室帧协议：出站帧构造与帧类型常量。
///
/// 纯函数、无状态：Flutter 宿主与无头 daemon 共用同一份线上格式，
/// 由 `chat_protocol_test.dart` 的金样本固定每个字段。
/// 服务端实现见 `server/src/room.ts`。
library;

import 'chat_client_info.dart';

/// 帧类型名（线上字符串）。改名等于改协议，必须同时改服务端与金样本。
abstract final class ChatFrame {
  // ---- 出站 ----
  static const String auth = 'auth';
  static const String ping = 'ping';
  static const String message = 'message';
  static const String messageAck = 'message_ack';
  static const String history = 'history';
  static const String recall = 'recall';
  static const String read = 'read';
  static const String readStatus = 'readStatus';
  static const String rename = 'rename';
  static const String avatar = 'avatar';
  static const String projectsReport = 'projects_report';
  static const String topicCreate = 'topic_create';
  static const String topicUpdate = 'topic_update';
  static const String topicRename = 'topic_rename';
  static const String topicList = 'topic_list';
  static const String topicMessages = 'topic_messages';
  static const String topicHandoffList = 'topic_handoff_list';
  static const String topicHandoffCreate = 'topic_handoff_create';
  static const String taskOutput = 'task_output';
  static const String botResponse = 'bot_response';
  static const String botTaskStatus = 'bot_task_status';
  static const String botTaskDispatch = 'bot_task_dispatch';
  static const String botTaskCancel = 'bot_task_cancel';
  static const String botTaskInput = 'bot_task_input';
  static const String botTaskQuery = 'bot_task_query';
  static const String botParseResult = 'bot_parse_result';
  static const String botAgentStep = 'bot_agent_step';
  static const String botAgentStepReport = 'bot_agent_step_report';
  static const String directTicketRequest = 'direct_ticket_request';
  static const String botAgentFinish = 'bot_agent_finish';
  static const String botAgentCancel = 'bot_agent_cancel';
  static const String botPlanSubmit = 'bot_plan_submit';
  static const String botPlanFinish = 'bot_plan_finish';
  static const String botPreflight = 'bot_preflight';
  static const String botConfirmRequest = 'bot_confirm_request';
  static const String botConfirmResponse = 'bot_confirm_response';
  static const String controlReclaim = 'control.reclaim';
  static const String controlRevoke = 'control.revoke';
  static const String controlTakeover = 'control.takeover';
  static const String controlRelease = 'control.release';
  static const String controlHandoff = 'control.handoff';
  static const String primaryFollow = 'primary.follow';

  // ---- 入站 ----
  static const String ready = 'ready';
  static const String members = 'members';
  static const String recalled = 'recalled';
  static const String messageUpdate = 'message_update';
  static const String topicsUpdated = 'topics_updated';
  static const String projectsUpdated = 'projects_updated';
  static const String topicCreated = 'topic_created';
  static const String topicRenamed = 'topic_renamed';
  static const String topicHandoffCreated = 'topic_handoff_created';
  static const String topicHandoffUpdated = 'topic_handoff_updated';
  static const String botsUpdated = 'bots_updated';
  static const String deviceStatus = 'device_status';
  static const String botTask = 'bot_task';
  static const String botTaskAccepted = 'bot_task_accepted';
  static const String botTaskProgress = 'bot_task_progress';
  static const String botTaskList = 'bot_task_list';
  static const String botTaskResult = 'bot_task_result';
  static const String botTaskInputResult = 'bot_task_input_result';
  static const String botConfirmResult = 'bot_confirm_result';
  static const String botParse = 'bot_parse';
  static const String botAgentStepResult = 'bot_agent_step_result';
  static const String botPlanParse = 'bot_plan_parse';
  static const String botPlanAccepted = 'bot_plan_accepted';
  static const String botPlanComplete = 'bot_plan_complete';
  static const String directTicket = 'direct_ticket';
  static const String botPreflightResult = 'bot_preflight_result';
  static const String serverError = 'error';
  static const String pong = 'pong';
  static const String controlAvailable = 'control.available';
  static const String controlRevoked = 'control.revoked';
  static const String controlLost = 'control.lost';
  static const String controlState = 'control.state';
  static const String primaryState = 'primary.state';

  /// `ChatService._handleFrame` 的 switch 必须与之对齐（42 项）。
  static const List<String> inbound = <String>[
    botParse,
    botPreflightResult,
    botAgentStepResult,
    botPlanParse,
    botPlanAccepted,
    botPlanComplete,
    directTicket,
    primaryState,
    ready,
    message,
    messageAck,
    history,
    recalled,
    read,
    readStatus,
    members,
    botTask,
    botTaskAccepted,
    botTaskCancel,
    botTaskProgress,
    botTaskList,
    botTaskResult,
    taskOutput,
    botConfirmResult,
    messageUpdate,
    topicsUpdated,
    projectsUpdated,
    topicCreated,
    topicRenamed,
    topicList,
    topicMessages,
    topicHandoffList,
    topicHandoffCreated,
    topicHandoffUpdated,
    botsUpdated,
    deviceStatus,
    serverError,
    pong,
    controlAvailable,
    controlRevoked,
    controlLost,
    controlState,
  ];

  /// 数据查询应答（`<domain>.query.result`）：由查询发起方消费，不走
  /// `ChatService` 的 switch，领域名单与 `kPrimaryDataQueryDomains` 一致。
  static const List<String> queryResults = <String>[
    'diary.query.result',
    'music.query.result',
    'library.query.result',
  ];
}

/// 出站帧构造。全部返回可直接 `jsonEncode` 的 map。
abstract final class ChatProtocol {
  /// 认证帧。`role=agent` 时附带设备档案与项目清单。
  static Map<String, dynamic> auth({
    required String terminalId,
    required String token,
    required String room,
    required String role,
    required String displayName,
    required String avatar,
    List<String>? roles,
    Map<String, dynamic>? device,
    List<Map<String, dynamic>>? projects,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.auth,
      'terminalId': terminalId,
      'token': token,
      'room': room,
      'displayName': displayName,
      'avatar': avatar,
      'role': role,
      if (ChatClientInfo.current.version.isNotEmpty)
        'clientVersion': ChatClientInfo.current.version,
      if (roles != null && roles.isNotEmpty) 'roles': roles,
      'device': ?device,
      if (projects != null) 'projects': projects,
    };
  }

  static Map<String, dynamic> ping() => <String, dynamic>{
    'type': ChatFrame.ping,
  };

  /// 文本消息。`topicId` 为空表示发到默认群。
  ///
  /// [attachments] 是随消息一起派发的附件文件描述（`ChatFile.toJson()` 形状），
  /// 远程应用会话把附件与指令一起交给执行端；为空时省略字段，保持旧帧形状。
  static Map<String, dynamic> message({
    required String text,
    required String id,
    String? topicId,
    List<Map<String, dynamic>> attachments = const <Map<String, dynamic>>[],
  }) {
    final groupId = topicId?.trim() ?? '';
    return <String, dynamic>{
      'type': ChatFrame.message,
      'text': text,
      'id': id,
      if (groupId.isNotEmpty) 'topicId': groupId,
      if (attachments.isNotEmpty) 'attachments': attachments,
    };
  }

  /// 机器人回复。`file` / `preview` / `fullText` / `sessionId` 走可选字段。
  ///
  /// `sessionId` 只由复杂任务的应用调用回传：服务端把它写回主题，下一轮续接。
  static Map<String, dynamic> botResponse({
    required String botId,
    required String replyToId,
    required String text,
    String? taskId,
    Map<String, dynamic>? file,
    String? preview,
    String? fullText,
    String? sessionId,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.botResponse,
      'botId': botId,
      'replyToId': replyToId,
      if (taskId != null && taskId.isNotEmpty) 'taskId': taskId,
      'text': text,
      if (file != null) 'file': file,
      if (preview != null && preview.isNotEmpty) 'preview': preview,
      if (fullText != null && fullText.isNotEmpty) 'fullText': fullText,
      if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
    };
  }

  /// 常驻代理回报任务过程态（终态走 [botResponse]）。
  ///
  /// §6.2：`progress` 允许附归一阶段 `phase` 与单调序号 `seq`；旧服务端忽略
  /// 未知字段，旧客户端仍按 `note` 显示。
  static Map<String, dynamic> botTaskStatus({
    required String taskId,
    required String status,
    String? note,
    String? phase,
    int? seq,
  }) {
    final trimmed = note?.trim() ?? '';
    final trimmedPhase = phase?.trim() ?? '';
    return <String, dynamic>{
      'type': ChatFrame.botTaskStatus,
      'taskId': taskId,
      'status': status,
      if (trimmed.isNotEmpty) 'note': trimmed,
      if (trimmedPhase.isNotEmpty) 'phase': trimmedPhase,
      if (seq != null && seq > 0) 'seq': seq,
    };
  }

  /// 派发一条结构化任务。
  ///
  /// `verdict` / `risk` / `reviewReason` 是主终端复核器的结论：服务端据此决定
  /// 自动审批能否直接派发。缺省表示没有复核，按需要人工确认处理。
  static Map<String, dynamic> botTaskDispatch({
    required String botId,
    required String actionId,
    required String taskId,
    Map<String, dynamic>? args,
    String? instruction,
    String? script,
    String? topicId,
    String? appId,
    String? verdict,
    String? risk,
    String? grade,
    String? reviewReason,
    bool userConfirmed = false,
  }) {
    final trimmedInstruction = instruction?.trim() ?? '';
    final trimmedScript = script?.trim() ?? '';
    final groupId = topicId?.trim() ?? '';
    final trimmedVerdict = verdict?.trim() ?? '';
    final trimmedRisk = risk?.trim() ?? '';
    final trimmedGrade = grade?.trim() ?? '';
    final trimmedReason = reviewReason?.trim() ?? '';
    return <String, dynamic>{
      'type': ChatFrame.botTaskDispatch,
      'botId': botId,
      'actionId': actionId,
      'args': args ?? const <String, dynamic>{},
      if (trimmedScript.isNotEmpty) 'script': trimmedScript,
      if (trimmedInstruction.isNotEmpty) 'instruction': trimmedInstruction,
      'taskId': taskId,
      if (groupId.isNotEmpty) 'topicId': groupId,
      if (appId != null && appId.isNotEmpty) 'appId': appId,
      if (trimmedVerdict.isNotEmpty) 'verdict': trimmedVerdict,
      if (trimmedRisk.isNotEmpty) 'risk': trimmedRisk,
      if (trimmedGrade.isNotEmpty) 'grade': trimmedGrade,
      if (trimmedReason.isNotEmpty) 'reason': trimmedReason,
      if (userConfirmed) 'userConfirmed': true,
    };
  }

  static Map<String, dynamic> botTaskCancel({required String taskId}) {
    return <String, dynamic>{'type': ChatFrame.botTaskCancel, 'taskId': taskId};
  }

  /// 主终端向目标设备要一份只读预检（脚本编译 + ops/risks）。
  ///
  /// 服务端只转发给主终端，目标 daemon 执行 `runtime.check` 后按 `requestId`
  /// 回 `bot_preflight_result`；不落任务、不发聊天消息。
  static Map<String, dynamic> botPreflight({
    required String requestId,
    required String botId,
    required String actionId,
    Map<String, dynamic>? args,
    String script = '',
    String mode = '',
  }) {
    return <String, dynamic>{
      'type': ChatFrame.botPreflight,
      'requestId': requestId,
      'botId': botId,
      'actionId': actionId,
      'args': args ?? const <String, dynamic>{},
      if (script.trim().isNotEmpty) 'script': script,
      if (mode.trim().isNotEmpty) 'mode': mode,
    };
  }

  /// 主终端 Agent 回传解析结果：动作 + 参数，或一条可读错误。
  ///
  /// [accepted] 为 true 时表示这次不一次性给动作，而是主终端接手跑多步循环，
  /// 后续每一步走 [botAgentStep]，最终用 [botAgentFinish] 收尾。
  static Map<String, dynamic> botParseResult({
    required String parseId,
    String actionId = '',
    Map<String, dynamic> args = const <String, dynamic>{},
    String script = '',
    String reason = '',
    String verdict = '',
    String risk = '',
    String grade = '',
    String error = '',
    String reply = '',
    String runId = '',
    bool accepted = false,
  }) {
    final resolved = !accepted && error.isEmpty && reply.isEmpty;
    return <String, dynamic>{
      'type': ChatFrame.botParseResult,
      'parseId': parseId,
      if (accepted && runId.isNotEmpty) 'accepted': true,
      if (accepted && runId.isNotEmpty) 'runId': runId,
      if (error.isNotEmpty) 'error': error,
      if (resolved) 'actionId': actionId,
      if (resolved) 'args': args,
      if (resolved && script.trim().isNotEmpty) 'script': script,
      if (reason.isNotEmpty) 'reason': reason,
      if (verdict.isNotEmpty) 'verdict': verdict,
      if (risk.isNotEmpty) 'risk': risk,
      if (grade.isNotEmpty) 'grade': grade,
      if (reply.isNotEmpty) 'reply': reply,
    };
  }

  /// 主终端 Agent 循环中的一步：下发一条动作给目标设备。
  ///
  /// 与服务端 `bot_parse_result` 的审批口径完全一致（同一份名额审批模式 +
  /// 复核结论），区别只是任务挂在 [runId] 下，结果不回聊天消息、只回
  /// [botAgentStepResult]，由主终端继续下一步。
  static Map<String, dynamic> botAgentStep({
    required String runId,
    required String stepId,
    required String botId,
    required String actionId,
    Map<String, dynamic>? args,
    String script = '',
    String instruction = '',
    String reason = '',
    String verdict = '',
    String risk = '',
    String grade = '',
  }) {
    final args_ = args ?? const <String, dynamic>{};
    return <String, dynamic>{
      'type': ChatFrame.botAgentStep,
      'runId': runId,
      'stepId': stepId,
      'botId': botId,
      'actionId': actionId,
      'args': args_,
      if (script.trim().isNotEmpty) 'script': script,
      if (instruction.trim().isNotEmpty) 'instruction': instruction.trim(),
      if (reason.isNotEmpty) 'reason': reason,
      if (verdict.isNotEmpty) 'verdict': verdict,
      if (risk.isNotEmpty) 'risk': risk,
      if (grade.isNotEmpty) 'grade': grade,
    };
  }

  /// 主终端把局域网直连执行完的一步补报给服务端（维护进度卡簿记）。
  ///
  /// 直连步骤不经服务端派发，服务端没有这条任务的记录；本帧只更新
  /// `bot_agent_step_report` 对应 run 的步骤行，不建任务、不落消息。
  static Map<String, dynamic> botAgentStepReport({
    required String runId,
    required String stepId,
    required String botId,
    required String actionId,
    required String status,
    String summary = '',
    int durationMs = 0,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.botAgentStepReport,
      'runId': runId,
      'stepId': stepId,
      'botId': botId,
      'actionId': actionId,
      'status': status,
      if (summary.trim().isNotEmpty) 'summary': summary.trim(),
      if (durationMs > 0) 'durationMs': durationMs,
    };
  }

  /// 主终端 Agent 循环收尾：把最终结论作为一条机器人消息落进聊天室。
  static Map<String, dynamic> botAgentFinish({
    required String runId,
    required String text,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.botAgentFinish,
      'runId': runId,
      'text': text,
    };
  }

  /// 主终端 Agent 循环中止：进度卡收敛为失败/取消，不再接受新的步骤。
  static Map<String, dynamic> botAgentCancel({
    required String runId,
    String reason = '',
  }) {
    return <String, dynamic>{
      'type': ChatFrame.botAgentCancel,
      'runId': runId,
      if (reason.trim().isNotEmpty) 'reason': reason.trim(),
    };
  }

  /// 主终端提交任务群编排计划：把目标拆成若干子任务分给群内分身。
  static Map<String, dynamic> botPlanSubmit({
    required String planId,
    required List<Map<String, dynamic>> items,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.botPlanSubmit,
      'planId': planId,
      'items': items,
    };
  }

  /// 主终端提交编排总结：所有子任务收敛后落一条汇总消息。
  static Map<String, dynamic> botPlanFinish({
    required String planId,
    required String text,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.botPlanFinish,
      'planId': planId,
      'text': text.trim(),
    };
  }

  static Map<String, dynamic> botConfirmRequest({
    required String confirmId,
    required String botId,
    required String taskId,
    required String actionLabel,
    required String target,
    required String requesterId,
    required String requesterName,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.botConfirmRequest,
      'id': confirmId,
      'botId': botId,
      'taskId': taskId,
      'actionLabel': actionLabel,
      'target': target,
      'requesterId': requesterId,
      'requesterName': requesterName,
    };
  }

  static Map<String, dynamic> botConfirmResponse({
    required String confirmId,
    required bool approved,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.botConfirmResponse,
      'id': confirmId,
      'approved': approved,
    };
  }

  /// 回答应用交互卡（§3.4）：先答者生效，服务端按 interactionId 幂等。
  static Map<String, dynamic> botTaskInput({
    required String taskId,
    required String interactionId,
    required String answer,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.botTaskInput,
      'taskId': taskId,
      'interactionId': interactionId,
      'answer': answer,
    };
  }

  static Map<String, dynamic> recall({required String id}) {
    return <String, dynamic>{'type': ChatFrame.recall, 'id': id};
  }

  /// 主终端请求接管控制权（两台主终端同时在线时也可强制交接）。
  static Map<String, dynamic> controlTakeover({int? epoch}) {
    return <String, dynamic>{
      'type': ChatFrame.controlTakeover,
      if (epoch != null) 'epoch': epoch,
    };
  }

  /// 持权主终端主动让出控制权（旧协议兼容；服务端按固定顺序交给在线继任）。
  static Map<String, dynamic> controlRelease() {
    return <String, dynamic>{'type': ChatFrame.controlRelease};
  }

  /// 持权主终端把控制权移交给指定的在线继任主终端。
  static Map<String, dynamic> controlHandoff({
    required String targetTerminalId,
    int? epoch,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.controlHandoff,
      'targetTerminalId': targetTerminalId,
      if (epoch != null) 'epoch': epoch,
    };
  }

  /// 主终端收回替身的控制权（只有 owner 的 `role=chat` 连接能发）。
  static Map<String, dynamic> controlReclaim() {
    return controlTakeover();
  }

  /// 替身主动结束接管（历史帧，服务端按让出控制权处理）。
  static Map<String, dynamic> controlRevoke() {
    return controlRelease();
  }

  /// 查询当前控制权归属；服务端回 `control.state`。
  static Map<String, dynamic> controlStateRequest() {
    return <String, dynamic>{'type': ChatFrame.controlState};
  }

  /// 桌面主终端回应「是否进入分身模式」（服务端回 `primary.state`）。
  static Map<String, dynamic> primaryFollow({required bool accepted}) {
    return <String, dynamic>{
      'type': ChatFrame.primaryFollow,
      'accepted': accepted,
    };
  }

  static Map<String, dynamic> history({required int before}) {
    return <String, dynamic>{'type': ChatFrame.history, 'before': before};
  }

  static Map<String, dynamic> read({required int lastSeq}) {
    return <String, dynamic>{'type': ChatFrame.read, 'lastSeq': lastSeq};
  }

  static Map<String, dynamic> readStatus({required int seq}) {
    return <String, dynamic>{'type': ChatFrame.readStatus, 'seq': seq};
  }

  static Map<String, dynamic> rename({required String displayName}) {
    return <String, dynamic>{
      'type': ChatFrame.rename,
      'displayName': displayName,
    };
  }

  static Map<String, dynamic> avatar({required String avatar}) {
    return <String, dynamic>{'type': ChatFrame.avatar, 'avatar': avatar};
  }

  static Map<String, dynamic> projectsReport({
    required List<Map<String, dynamic>> projects,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.projectsReport,
      'projects': projects,
    };
  }

  /// 新建会话：`kind` 区分任务群与复杂任务（见 `ChatTopicKind`）。
  ///
  /// 复杂任务由服务端强制校验：终端恰一个、`appId` + `actionId` + `projectId`
  /// 都不能为空；任务群沿用「至少一个参与终端」。
  static Map<String, dynamic> topicCreate({
    required String name,
    String kind = 'group',
    String appId = '',
    String actionId = '',
    String projectId = '',
    String scopeType = '',
    String scopeId = '',
    List<String> participants = const <String>[],
    Map<String, dynamic> invokeArgs = const <String, dynamic>{},
  }) {
    return <String, dynamic>{
      'type': ChatFrame.topicCreate,
      'name': name.trim(),
      'kind': kind,
      'appId': appId.trim(),
      'actionId': actionId.trim(),
      'projectId': projectId.trim(),
      if (scopeType.isNotEmpty) 'scopeType': scopeType.trim(),
      if (scopeId.isNotEmpty) 'scopeId': scopeId.trim(),
      'participants': participants,
      if (invokeArgs.isNotEmpty) 'invokeArgs': invokeArgs,
    };
  }

  /// 修改主题绑定：只传需要改的字段。
  static Map<String, dynamic> topicUpdate({
    required String topicId,
    String? appId,
    String? actionId,
    String? projectId,
    String? scopeType,
    String? scopeId,
    List<String>? participants,
    Map<String, dynamic>? invokeArgs,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.topicUpdate,
      'topicId': topicId,
      if (appId != null) 'appId': appId.trim(),
      if (actionId != null) 'actionId': actionId.trim(),
      if (projectId != null) 'projectId': projectId.trim(),
      if (scopeType != null) 'scopeType': scopeType.trim(),
      if (scopeId != null) 'scopeId': scopeId.trim(),
      'participants': ?participants,
      if (invokeArgs != null) 'invokeArgs': invokeArgs,
    };
  }

  static Map<String, dynamic> topicArchive({required String topicId}) {
    return <String, dynamic>{
      'type': ChatFrame.topicUpdate,
      'topicId': topicId,
      'status': 'archived',
    };
  }

  static Map<String, dynamic> topicRename({
    required String topicId,
    required String name,
    required bool byUser,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.topicRename,
      'topicId': topicId,
      'name': name.trim(),
      'byUser': byUser,
    };
  }

  static Map<String, dynamic> topicList({required bool includeArchived}) {
    return <String, dynamic>{
      'type': ChatFrame.topicList,
      'includeArchived': includeArchived,
    };
  }

  static Map<String, dynamic> topicMessages({
    required String topicId,
    int? before,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.topicMessages,
      'topicId': topicId,
      if (before != null) 'before': before,
    };
  }

  /// 查询某个群的交接记录。
  static Map<String, dynamic> topicHandoffList({required String topicId}) {
    return <String, dynamic>{
      'type': ChatFrame.topicHandoffList,
      'topicId': topicId,
    };
  }

  /// 把群内上一条任务结果交给另一个参与分身继续执行。
  static Map<String, dynamic> topicHandoffCreate({
    required String topicId,
    required String toTerminalId,
    String? summary,
    String? fromTaskId,
    List<String>? artifacts,
  }) {
    final target = toTerminalId.trim();
    final note = summary?.trim() ?? '';
    final task = fromTaskId?.trim() ?? '';
    return <String, dynamic>{
      'type': ChatFrame.topicHandoffCreate,
      'topicId': topicId,
      'toTerminalId': target,
      if (note.isNotEmpty) 'summary': note,
      if (task.isNotEmpty) 'fromTaskId': task,
      if (artifacts != null && artifacts.isNotEmpty) 'artifacts': artifacts,
    };
  }

  /// 按区间读取任务输出全文；offset 负值归零，limit 夹在 1..32KiB。
  static Map<String, dynamic> taskOutput({
    required String taskId,
    int offset = 0,
    int limit = 4096,
  }) {
    return <String, dynamic>{
      'type': ChatFrame.taskOutput,
      'taskId': taskId,
      'offset': offset < 0 ? 0 : offset,
      'limit': limit.clamp(1, 32 * 1024),
    };
  }

  /// 查询某台设备最近的任务进度（主终端用于恢复分身应用页的安装进度）。
  static Map<String, dynamic> botTaskQuery({String? botId, String? taskId}) {
    final bot = botId?.trim() ?? '';
    final task = taskId?.trim() ?? '';
    return <String, dynamic>{
      'type': ChatFrame.botTaskQuery,
      if (bot.isNotEmpty) 'botId': bot,
      if (task.isNotEmpty) 'taskId': task,
    };
  }

  /// 数据查询应答：统一的 `<domain>.query.result` 形状，始终带 `domain`。
  static Map<String, dynamic> dataQueryResult({
    required String domain,
    String? queryId,
    Map<String, Object?> payload = const <String, Object?>{},
  }) {
    final reply = <String, Object?>{
      'type': '$domain.query.result',
      'domain': domain,
      if (queryId != null) 'queryId': queryId,
    };
    return <String, dynamic>{...reply, ...payload};
  }

  static Map<String, dynamic> dataQueryError({
    required String domain,
    String? queryId,
    required String code,
  }) {
    final reply = <String, Object?>{
      'type': '$domain.query.result',
      'domain': domain,
      if (queryId != null) 'queryId': queryId,
    };
    return <String, dynamic>{...reply, 'ok': false, 'code': code};
  }
}
