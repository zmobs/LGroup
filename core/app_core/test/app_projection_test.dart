import 'package:lgroup_app_core/app_core.dart';
import 'package:test/test.dart';

ManagedApp _app({
  required String id,
  AppKind kind = AppKind.smart,
  bool withSessionAction = true,
  bool supportsWindows = true,
}) {
  return ManagedApp(
    id: id,
    name: id.toUpperCase(),
    description: '',
    kind: kind,
    platforms: supportsWindows
        ? <String, AppPlatformSpec>{
            AppPlatforms.win64: const AppPlatformSpec(detectPaths: <String>[]),
          }
        : const <String, AppPlatformSpec>{},
    invokes: <AppInvokeSpec>[
      AppInvokeSpec(
        id: '$id.run',
        argvTemplate: const <String>['run', '{instruction}'],
        label: '执行 $id 任务',
        description: 'desc',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'instruction': <String, dynamic>{'type': 'string'},
          },
          'required': <String>['instruction'],
        },
        remoteSession: withSessionAction,
        supportsSessionResume: withSessionAction,
        supportsProjectDirectory: withSessionAction,
      ),
    ],
  );
}

void main() {
  test('状态判定顺序：unsupportedPlatform → notInstalled → notSmart → disabledByAccount → noSessionAction → ready', () {
    final report = buildAppCapabilityReportFromStatuses(
      catalog: <ManagedApp>[
        _app(id: 'unsupported', supportsWindows: false),
        _app(id: 'missing'),
        _app(id: 'ordinary', kind: AppKind.ordinary),
        _app(id: 'disabled'),
        _app(id: 'noaction', withSessionAction: false),
        _app(id: 'ready'),
      ],
      platform: 'windows',
      disabledAppIds: const <String>{'disabled'},
      installStatuses: <String, AppInstallStatus>{
        'missing': const AppInstallStatus(installed: false),
        'ready': const AppInstallStatus(installed: true, location: 'D:/wb.exe'),
      },
      now: DateTime.fromMillisecondsSinceEpoch(1234),
    );

    expect(report.reportedAt, 1234);
    expect(
      report.appById('unsupported')!.status,
      AppReportStatus.unsupportedPlatform,
    );
    expect(report.appById('missing')!.status, AppReportStatus.notInstalled);
    expect(report.appById('ordinary')!.status, AppReportStatus.notSmart);
    expect(
      report.appById('disabled')!.status,
      AppReportStatus.disabledByAccount,
    );
    expect(report.appById('noaction')!.status, AppReportStatus.noSessionAction);
    expect(report.appById('noaction')!.detail, contains('remoteSession'));
    expect(report.appById('ready')!.status, AppReportStatus.ready);
    expect(report.appById('ready')!.installedPath, 'D:/wb.exe');
    // 状态不对不影响动作照实上报。
    expect(report.appById('missing')!.actions.single.id, 'missing.run');
    expect(report.hasReadySessionApp, isTrue);
  });

  test('关闭默认对话时 fallbackEngine 不出现，动作与参数枚举也不含 dialog', () {
    final report = buildAppCapabilityReportFromStatuses(
      catalog: <ManagedApp>[_app(id: 'workbuddy')],
      platform: 'windows',
      dialogEnabled: false,
    );
    expect(report.fallbackEngine, isNull);
    expect(
      report.flatActions.map((action) => action.id),
      isNot(contains('dialog.dispatch')),
    );
    final parameters = buildAppInvokeParameters(report);
    final properties = parameters['properties'] as Map<String, dynamic>;
    expect(
      (properties['app'] as Map<String, dynamic>)['enum'],
      isNot(contains('dialog')),
    );
    expect(
      (properties['action'] as Map<String, dynamic>)['enum'],
      isNot(contains('dialog.dispatch')),
    );
  });

  test('默认对话兜底引擎独立于 apps，允许派发 dialog.dispatch', () {
    final report = buildAppCapabilityReportFromStatuses(
      catalog: <ManagedApp>[_app(id: 'workbuddy')],
      platform: 'windows',
    );
    expect(report.fallbackEngine?.actionId, 'dialog.dispatch');
    expect(report.apps.map((app) => app.appId), isNot(contains('dialog')));
    expect(report.flatActions.first.id, 'dialog.dispatch');
    expect(report.allowsDispatch('dialog', 'dialog.dispatch'), isTrue);
    expect(report.allowsDispatch('workbuddy', 'workbuddy.run'), isTrue);
  });

  test('禁用的应用不允许派发远程会话动作', () {
    final report = buildAppCapabilityReportFromStatuses(
      catalog: <ManagedApp>[_app(id: 'workbuddy')],
      platform: 'windows',
      disabledAppIds: const <String>{'workbuddy'},
    );
    expect(report.allowsDispatch('workbuddy', 'workbuddy.run'), isFalse);
  });
}
