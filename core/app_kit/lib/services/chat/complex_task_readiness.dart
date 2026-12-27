import 'package:lgroup_app_core/app_core.dart';

import '../../models/chat_models.dart';

/// 一台设备能不能承接「远程应用会话」。
///
/// 不是「在线就能跑」：目标设备必须开放 `app.invoke`，并上报一个显式声明了
/// `remoteSession`、`sessionResume`、`projectDirectory` 且 `instruction` 必填的
/// 动作（默认对话子动作 `dialog.dispatch` 或 OpenCode / WorkBuddy 等引擎动作）。
/// 这些标志由执行端随能力上报，主终端与服务端按同一口径判定，不再读本地应用目录猜。
///
/// 分身显式关闭默认对话子动作（`dialog.defaultEngine.enabled=false`）且账号没有
/// 其它可对话引擎时，判定为 [ComplexTaskReadiness.dialogDisabled]，避免和
/// 「无可对话动作」这个旧版能力面问题混在一起。
enum ComplexTaskReadiness {
  /// 在线且条件齐备。
  ready,

  /// 设备不在线。
  offline,

  /// 在线，但执行代理没有上报任何能力（常见于只连了聊天、没连常驻代理）。
  noAgent,

  /// 在线，但没开放 `app.invoke`。旧版无头 Agent 或关掉了「调用应用」的设备是这一档。
  appInvokeOff,

  /// 开放了 `app.invoke`，但没上报动作清单（分身端或服务端版本过旧）。
  actionSpecsMissing,

  /// 分身显式关闭了默认对话子动作，且账号没有启用其它可对话引擎。
  dialogDisabled,

  /// 有动作清单，但没有带 `instruction` 参数的动作。
  instructionMissing,

  /// 有可对话动作，但没有显式声明 `remoteSession`（应用未适配或分身端过旧）。
  remoteSessionMissing,

  /// 声明了远程会话，但动作不支持续接应用会话。
  sessionResumeMissing,

  /// 声明了远程会话，但动作不支持按工程目录执行。
  projectDirectoryMissing,
}

/// 判定结果：状态 + 界面短标签 + 可执行的下一步说明。
class ComplexTaskReadinessInfo {
  const ComplexTaskReadinessInfo(
    this.readiness, {
    this.reportedActionCount = 0,
    this.dialogueActionCount = 0,
    this.hasDialogEngine = true,
  });

  final ComplexTaskReadiness readiness;

  /// 当前账号是否启用了至少一个支持文本输入的智能应用。
  ///
  /// 与 [isReady] 解耦：默认对话子动作总在，所以会话绑定仍然可用；
  /// 只是没有引擎时界面要说「未启用对话引擎 + 一键启用」，而不是把能力藏起来。
  final bool hasDialogEngine;

  /// `app.invoke` 上报的子动作总数；0 表示未上报或未知。
  final int reportedActionCount;

  /// 其中 `parameters.required` 包含 `instruction` 的动作数。
  final int dialogueActionCount;

  /// 没有文本输入参数的动作数。
  int get withoutInstructionCount => reportedActionCount > dialogueActionCount
      ? reportedActionCount - dialogueActionCount
      : 0;

  bool get isReady => readiness == ComplexTaskReadiness.ready;

  /// 实例行上的短标签；只有就绪时才说「可执行远程应用会话」。
  String get label =>
      readiness == ComplexTaskReadiness.ready && !hasDialogEngine
      ? '未启用对话引擎'
      : switch (readiness) {
          ComplexTaskReadiness.ready => '可执行远程应用会话',
          ComplexTaskReadiness.offline => '离线',
          ComplexTaskReadiness.noAgent => '执行代理未接入',
          ComplexTaskReadiness.appInvokeOff => '未开放「调用应用」',
          ComplexTaskReadiness.actionSpecsMissing => '能力清单过旧',
          ComplexTaskReadiness.dialogDisabled => '默认对话已关闭',
          ComplexTaskReadiness.instructionMissing => '无可对话动作',
          ComplexTaskReadiness.remoteSessionMissing => '未适配远程应用会话',
          ComplexTaskReadiness.sessionResumeMissing => '动作不支持会话续接',
          ComplexTaskReadiness.projectDirectoryMissing => '动作不支持工程目录',
        };

  /// 为什么不能执行、怎么办；就绪且已启用引擎时为空串。
  String get advice =>
      readiness == ComplexTaskReadiness.ready && !hasDialogEngine
      ? '当前账号尚未启用支持文本输入的智能应用；'
            '在「应用」页订阅一个对话引擎，或点「一键启用对话引擎」后即可对话。'
      : switch (readiness) {
          ComplexTaskReadiness.ready => '',
          ComplexTaskReadiness.offline => '等这台设备连回来后再创建远程应用会话。',
          ComplexTaskReadiness.noAgent =>
            '在线状态来自聊天连接，但常驻执行代理没有上报能力；'
                '请确认这台设备上的分身端（或无头 Agent）已启动。',
          ComplexTaskReadiness.appInvokeOff =>
            '这台设备在线，但运行的进程没有开放「调用应用」。'
                '请升级这台设备上的分身端 / 无头 Agent，并确认应用调用能力已开启。',
          ComplexTaskReadiness.actionSpecsMissing =>
            '分身端或服务端版本过旧，没有转发动作清单；'
                '请把分身端与服务端都升级到支持远程应用会话的版本。',
          ComplexTaskReadiness.dialogDisabled =>
            '这台分身显式关闭了默认对话子动作（dialog.defaultEngine.enabled=false），'
                '账号也没有启用其它可对话引擎；'
                '在分身的 config.json（分身界面则是 chat/bot_capabilities.json）里'
                '把该开关改回 true 后重连即可对话。',
          ComplexTaskReadiness.instructionMissing =>
            reportedActionCount > 0
                ? '这台设备已上报 $reportedActionCount 个动作，其中 $dialogueActionCount 个带'
                      '文本输入（instruction），$withoutInstructionCount 个无文本输入；'
                      '需要在本机装好并对齐一个支持文本输入输出的 CLI 应用。'
                : '这台设备上报的动作里没有可对话的动作；'
                      '需要在本机装好并对齐一个支持文本输入输出的 CLI 应用。',
          ComplexTaskReadiness.remoteSessionMissing =>
            '这台设备上报的动作没有声明适配远程应用会话；'
                '请升级分身端，确认 OpenCode / WorkBuddy 的动作带 remoteSession 标志。',
          ComplexTaskReadiness.sessionResumeMissing =>
            '这台设备上的动作不支持会话续接；'
                '请升级分身端 / 应用适配（OpenCode 需要 --session，WorkBuddy 需要 --resume）。',
          ComplexTaskReadiness.projectDirectoryMissing =>
            '这台设备上的动作不支持按工程目录执行；'
                '远程应用会话只能绑定工程，请改用支持目录的动作或升级分身端。',
        };

  static const ComplexTaskReadinessInfo ready = ComplexTaskReadinessInfo(
    ComplexTaskReadiness.ready,
  );
}

/// 账号已启用的应用里是否有支持文本输入的智能应用（对话引擎）。
///
/// 与设备能力解耦：默认对话子动作总在，这里只影响界面是否提示
/// 「未启用对话引擎 + 一键启用」，不改变就绪判定结果。
bool hasDialogEngineOf(Iterable<ManagedApp> apps) => apps.any(
  (app) =>
      app.kind.supportsSatelliteDialog &&
      app.invokes.any((spec) {
        final required = spec.parameters['required'];
        return required is List && required.contains('instruction');
      }),
);

/// 动作是否满足「远程应用会话」的全部资格。
///
/// 资格只认执行端上报的动作标志：`instruction`（文本进）、显式
/// `remoteSession`（已适配的文本 CLI）、`sessionResume`、`projectDirectory`。
bool isRemoteAppSessionAction(ChatCapabilityAction action) =>
    action.remoteSession &&
    action.sessionResume &&
    action.projectDirectory &&
    action.required.contains('instruction');

/// 承载「可对话动作」的能力 id，按优先级排列。
///
/// 协议 v2 里可对话动作挂在 `app.invoke` 的子动作上。就绪判定、候选动作
/// 列表都从这一份常量取承载面，不再各自硬编码 id；新增承载能力时必须同时
/// 补派发路径（服务端远程应用会话只接受 `app.invoke` 的子动作）。
const List<String> kDialogueCarrierCapabilityIds = <String>['app.invoke'];

/// 设备上报的对话承载能力 spec；没上报时为空。
List<ChatCapabilitySpec> dialogueCarrierSpecsOf(ChatDeviceStatus device) {
  final specs = <ChatCapabilitySpec>[];
  for (final id in kDialogueCarrierCapabilityIds) {
    final spec = device.specFor(id);
    if (spec != null) {
      specs.add(spec);
    }
  }
  return specs;
}

/// 设备上报的应用投影（`app.invoke.apps[]`）；没有投影时为空。
List<ChatCapabilityApp> projectedAppsOf(ChatDeviceStatus device) {
  return <ChatCapabilityApp>[
    for (final spec in dialogueCarrierSpecsOf(device))
      if (spec.hasAppProjection) ...spec.apps,
  ];
}

/// 设备是否携带 v2 应用投影。
bool hasAppProjectionOf(ChatDeviceStatus device) =>
    dialogueCarrierSpecsOf(device).any((spec) => spec.hasAppProjection);

/// 就绪的远程应用会话目标应用（智能、ready、且有合格动作）。
List<ChatCapabilityApp> readySessionAppsOf(ChatDeviceStatus device) {
  return <ChatCapabilityApp>[
    for (final app in projectedAppsOf(device))
      if (app.isSmart && app.sessionActions.isNotEmpty) app,
  ];
}

/// 列出某个设备上报的、可进入远程应用会话的动作。
///
/// v2 投影只认 `status == ready` 的应用里的合格动作；无投影的老形状（测试夹具）
/// 仍按扁平 `actions` 判定，便于单测不重写夹具。
List<ChatCapabilityAction> remoteAppSessionActionsOf(ChatDeviceStatus device) {
  final actions = <ChatCapabilityAction>[];
  for (final spec in dialogueCarrierSpecsOf(device)) {
    if (spec.hasAppProjection) {
      for (final app in spec.apps) {
        if (!app.isSmart || !app.isReady) {
          continue;
        }
        actions.addAll(app.sessionActions);
      }
      continue;
    }
    for (final action in spec.actions) {
      if (isRemoteAppSessionAction(action)) {
        actions.add(action);
      }
    }
  }
  return actions;
}

/// 判定一台设备能否承接远程应用会话；[device] 为空表示房间里没有它的能力快照。
///
/// [requireOnline] 为 false 时只看能力链：新建会话允许先把绑定建好，
/// 等执行分身连上再发消息，所以离线不应把候选动作清空。
ComplexTaskReadinessInfo complexTaskReadinessOf(
  ChatDeviceStatus? device, {
  bool requireOnline = true,
  bool hasDialogEngine = true,
}) {
  if (device == null) {
    return const ComplexTaskReadinessInfo(ComplexTaskReadiness.noAgent);
  }
  if (requireOnline && !device.online) {
    return const ComplexTaskReadinessInfo(ComplexTaskReadiness.offline);
  }
  final carrierSpecs = dialogueCarrierSpecsOf(device);
  if (carrierSpecs.isEmpty) {
    final declared = kDialogueCarrierCapabilityIds.any(
      device.capabilities.contains,
    );
    return ComplexTaskReadinessInfo(
      declared
          ? ComplexTaskReadiness.actionSpecsMissing
          : ComplexTaskReadiness.appInvokeOff,
    );
  }
  final hasProjection = carrierSpecs.any((spec) => spec.hasAppProjection);
  final actions = <ChatCapabilityAction>[
    if (hasProjection)
      for (final spec in carrierSpecs)
        if (spec.hasAppProjection) ...<ChatCapabilityAction>[
          for (final app in spec.apps) ...app.actions,
          if (spec.fallbackEngine != null && spec.fallbackEngine!.enabled)
            spec.fallbackEngine!.action,
        ] else
          ...spec.actions
    else
      for (final spec in carrierSpecs) ...spec.actions,
  ];
  final instructionActions = <ChatCapabilityAction>[
    for (final action in actions)
      if (action.required.contains('instruction')) action,
  ];

  /// 诊断计数随每个判定结果一起返回，供界面展开「无可对话动作」等原因。
  ComplexTaskReadinessInfo buildReadinessInfo(ComplexTaskReadiness readiness) =>
      ComplexTaskReadinessInfo(
        readiness,
        reportedActionCount: actions.length,
        dialogueActionCount: instructionActions.length,
        hasDialogEngine: hasDialogEngine,
      );
  if (hasProjection) {
    final fallbackEnabled = carrierSpecs.any(
      (spec) => spec.fallbackEngine?.enabled == true,
    );
    if (readySessionAppsOf(device).isNotEmpty || fallbackEnabled) {
      return buildReadinessInfo(ComplexTaskReadiness.ready);
    }
  }

  if (actions.isEmpty) {
    return buildReadinessInfo(ComplexTaskReadiness.actionSpecsMissing);
  }
  if (instructionActions.isEmpty) {
    // 显式关闭默认对话子动作时给出专属原因，不要退回笼统的「无可对话动作」。
    return buildReadinessInfo(
      device.dialogDefaultEngineEnabled
          ? ComplexTaskReadiness.instructionMissing
          : ComplexTaskReadiness.dialogDisabled,
    );
  }
  final remoteActions = <ChatCapabilityAction>[
    for (final action in instructionActions)
      if (action.remoteSession) action,
  ];
  if (remoteActions.isEmpty) {
    return buildReadinessInfo(ComplexTaskReadiness.remoteSessionMissing);
  }
  final resumeActions = <ChatCapabilityAction>[
    for (final action in remoteActions)
      if (action.sessionResume) action,
  ];
  if (resumeActions.isEmpty) {
    return buildReadinessInfo(ComplexTaskReadiness.sessionResumeMissing);
  }
  for (final action in resumeActions) {
    if (action.projectDirectory) {
      return buildReadinessInfo(ComplexTaskReadiness.ready);
    }
  }
  return buildReadinessInfo(ComplexTaskReadiness.projectDirectoryMissing);
}
