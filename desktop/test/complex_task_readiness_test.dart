import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/services/chat/complex_task_readiness.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  ChatCapabilityAction action({
    bool remoteSession = true,
    bool sessionResume = true,
    bool projectDirectory = true,
    bool instruction = true,
  }) {
    return ChatCapabilityAction(
      id: 'opencode.run',
      parameters: <String, dynamic>{
        'type': 'object',
        if (instruction)
          'properties': <String, dynamic>{
            'instruction': <String, dynamic>{'type': 'string'},
          },
        if (instruction) 'required': <String>['instruction'],
      },
      remoteSession: remoteSession,
      sessionResume: sessionResume,
      projectDirectory: projectDirectory,
    );
  }

  ChatDeviceStatus device(
    ChatCapabilityAction action, {
    bool online = true,
    bool includeSpec = true,
    bool appInvoke = true,
    bool dialogDefaultEngineEnabled = true,
  }) {
    return ChatDeviceStatus(
      terminalId: 'sat_1',
      botId: 'bot_1',
      name: 'Mac mini',
      kind: ChatDeviceKind.satellite,
      online: online,
      dialogDefaultEngineEnabled: dialogDefaultEngineEnabled,
      capabilities: <String>[if (appInvoke) 'app.invoke'],
      capabilitySpecs: <ChatCapabilitySpec>[
        if (includeSpec)
          ChatCapabilitySpec(
            id: 'app.invoke',
            write: true,
            parameters: <String, dynamic>{'type': 'object'},
            actions: <ChatCapabilityAction>[action],
          ),
      ],
    );
  }

  test('动作满足 instruction/remoteSession/sessionResume/projectDirectory 才就绪', () {
    final readyAction = action();
    final ready = device(readyAction);
    expect(complexTaskReadinessOf(ready).isReady, isTrue);
    expect(isRemoteAppSessionAction(readyAction), isTrue);
    expect(remoteAppSessionActionsOf(ready), <ChatCapabilityAction>[
      readyAction,
    ]);
  });

  test('逐层报告缺少的能力，不用笼统的没有终端', () {
    expect(
      complexTaskReadinessOf(device(action(instruction: false))).readiness,
      ComplexTaskReadiness.instructionMissing,
    );
    expect(
      complexTaskReadinessOf(device(action(remoteSession: false))).readiness,
      ComplexTaskReadiness.remoteSessionMissing,
    );
    expect(
      complexTaskReadinessOf(device(action(sessionResume: false))).readiness,
      ComplexTaskReadiness.sessionResumeMissing,
    );
    expect(
      complexTaskReadinessOf(device(action(projectDirectory: false))).readiness,
      ComplexTaskReadiness.projectDirectoryMissing,
    );
    expect(
      complexTaskReadinessOf(
        device(action(), includeSpec: false, appInvoke: false),
      ).readiness,
      ComplexTaskReadiness.appInvokeOff,
    );
    expect(
      complexTaskReadinessOf(device(action(), includeSpec: false)).readiness,
      ComplexTaskReadiness.actionSpecsMissing,
    );
    expect(
      complexTaskReadinessOf(device(action(), online: false)).readiness,
      ComplexTaskReadiness.offline,
    );
    expect(
      complexTaskReadinessOf(
        device(action(), online: false),
        requireOnline: false,
      ).isReady,
      isTrue,
    );
    expect(
      remoteAppSessionActionsOf(device(action(sessionResume: false))),
      isEmpty,
    );
  });

  test('无可对话动作时给出已上报动作数与文本输入诊断', () {
    final withoutInstruction = action(instruction: false);
    final twoActions = ChatDeviceStatus(
      terminalId: 'sat_1',
      botId: 'bot_1',
      name: 'Mac mini',
      kind: ChatDeviceKind.satellite,
      online: true,
      capabilities: <String>['app.invoke'],
      capabilitySpecs: <ChatCapabilitySpec>[
        ChatCapabilitySpec(
          id: 'app.invoke',
          write: true,
          parameters: <String, dynamic>{'type': 'object'},
          actions: <ChatCapabilityAction>[
            withoutInstruction,
            ChatCapabilityAction(
              id: 'rustdesk.connect',
              parameters: <String, dynamic>{
                'type': 'object',
                'required': <String>['peerId'],
              },
            ),
          ],
        ),
      ],
    );
    final info = complexTaskReadinessOf(twoActions);
    expect(info.readiness, ComplexTaskReadiness.instructionMissing);
    expect(info.reportedActionCount, 2);
    expect(info.dialogueActionCount, 0);
    expect(info.withoutInstructionCount, 2);
    expect(info.advice, contains('已上报 2 个动作'));
    expect(info.advice, contains('0 个带文本输入'));
    expect(info.advice, contains('2 个无文本输入'));

    final ready = complexTaskReadinessOf(device(action()));
    expect(ready.reportedActionCount, 1);
    expect(ready.dialogueActionCount, 1);
    expect(ready.withoutInstructionCount, 0);
  });

  test('关闭默认对话子动作且没有其它可对话动作时给出专属原因', () {
    final info = complexTaskReadinessOf(
      device(action(instruction: false), dialogDefaultEngineEnabled: false),
    );
    expect(info.readiness, ComplexTaskReadiness.dialogDisabled);
    expect(info.label, '默认对话已关闭');
    expect(info.advice, contains('dialog.defaultEngine.enabled'));
    // 旧分身/旧服务端不上报该字段时仍按「无可对话动作」处理，不会误报。
    final legacy = complexTaskReadinessOf(device(action(instruction: false)));
    expect(legacy.readiness, ComplexTaskReadiness.instructionMissing);
  });

  test('关闭默认对话但有其它可对话引擎时仍就绪', () {
    final info = complexTaskReadinessOf(
      device(action(), dialogDefaultEngineEnabled: false),
    );
    expect(info.isReady, isTrue);
  });

  test('默认对话动作 dialog.dispatch 单独即可满足就绪判定', () {
    final defaultDialog = ChatCapabilityAction(
      id: 'dialog.dispatch',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      remoteSession: true,
      sessionResume: true,
      projectDirectory: true,
    );
    final info = complexTaskReadinessOf(device(defaultDialog));
    expect(info.isReady, isTrue);
    expect(info.reportedActionCount, 1);
    expect(info.dialogueActionCount, 1);
    expect(
      remoteAppSessionActionsOf(device(defaultDialog)),
      <ChatCapabilityAction>[defaultDialog],
    );
  });

  test('未启用对话引擎时仍保留默认会话能力，但展示未启用提示与一键启用', () {
    final info = complexTaskReadinessOf(
      device(action()),
      hasDialogEngine: false,
    );
    expect(info.isReady, isTrue);
    expect(info.label, '未启用对话引擎');
    expect(info.advice, contains('一键启用对话引擎'));
    expect(complexTaskReadinessOf(device(action())).label, '可执行远程应用会话');
  });

  test('hasDialogEngineOf 只认已启用且带文本输入的智能应用', () {
    final smartWithInstruction = ManagedApp(
      id: 'opencode',
      name: 'OpenCode',
      description: '智能应用',
      platforms: const <String, AppPlatformSpec>{},
      kind: AppKind.smart,
      invokes: <AppInvokeSpec>[
        AppInvokeSpec(
          id: 'opencode.run',
          label: '执行任务',
          description: '执行自然语言任务',
          parameters: <String, dynamic>{
            'type': 'object',
            'required': <String>['instruction'],
          },
          argvTemplate: const <String>['run', '{instruction}'],
        ),
      ],
    );
    final ordinaryWithInstruction = ManagedApp(
      id: 'ordinary',
      name: '普通应用',
      description: '普通应用',
      platforms: const <String, AppPlatformSpec>{},
      invokes: smartWithInstruction.invokes,
    );
    final smartWithoutInstruction = ManagedApp(
      id: 'workbuddy',
      name: 'WorkBuddy',
      description: '智能应用',
      platforms: const <String, AppPlatformSpec>{},
      kind: AppKind.smart,
      invokes: <AppInvokeSpec>[
        AppInvokeSpec(
          id: 'workbuddy.status',
          label: '状态',
          description: '查看状态',
          parameters: <String, dynamic>{'type': 'object'},
          argvTemplate: const <String>['status'],
        ),
      ],
    );

    expect(hasDialogEngineOf(const <ManagedApp>[]), isFalse);
    expect(hasDialogEngineOf(<ManagedApp>[ordinaryWithInstruction]), isFalse);
    expect(hasDialogEngineOf(<ManagedApp>[smartWithoutInstruction]), isFalse);
    expect(hasDialogEngineOf(<ManagedApp>[smartWithInstruction]), isTrue);
  });
}
