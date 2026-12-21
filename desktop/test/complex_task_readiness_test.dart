import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/services/chat/complex_task_readiness.dart';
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
  }) {
    return ChatDeviceStatus(
      terminalId: 'sat_1',
      botId: 'bot_1',
      name: 'Mac mini',
      kind: ChatDeviceKind.satellite,
      online: online,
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
}
