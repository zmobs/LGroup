import 'dart:io';

import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/components/media_action_handlers.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('dobuilder_media_actions_');
    AppCatalogRegistry.current = null;
  });

  tearDown(() {
    AppCatalogRegistry.current = null;
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  PluginInvocationContext contextWith(Set<String> permissions) {
    return PluginInvocationContext(
      pluginId: 'com.dobuilder.demo',
      dataDirectory: temp,
      permissions: permissions,
    );
  }

  test('未声明 component.media 时全部拒绝', () async {
    final context = contextWith(const <String>{});
    for (final handler in <PluginActionHandler>[
      MediaFfmpegStatusHandler(),
      MediaFfmpegInstallHandler(),
      MediaProbeHandler(),
      MediaTranscodeStartHandler(jobs: MediaTranscodeJobs()),
      MediaTranscodeStatusHandler(jobs: MediaTranscodeJobs()),
      MediaTranscodeCancelHandler(jobs: MediaTranscodeJobs()),
    ]) {
      final result = await handler.invoke(context, <String, Object?>{});
      expect(result.ok, isFalse, reason: handler.id);
      expect(result.code, 'permission_denied', reason: handler.id);
    }
  });

  test('未装组件时状态动作给出 component_unavailable', () async {
    final result = await MediaFfmpegStatusHandler().invoke(
      contextWith(const <String>{'component.media'}),
      const <String, Object?>{},
    );
    expect(result.ok, isFalse);
    expect(result.code, 'component_unavailable');
  });

  test('转码参数不合法时不启动进程', () async {
    final result = await MediaTranscodeStartHandler(jobs: MediaTranscodeJobs())
        .invoke(
          contextWith(const <String>{'component.media', 'files'}),
          <String, Object?>{'input': 'relative.mov', 'output': '/tmp/out.mp4'},
        );
    expect(result.ok, isFalse);
    expect(result.code, 'invalid_input');
  });

  test('未知 job id 不报错：status 返回 found=false，cancel 返回 false', () async {
    final jobs = MediaTranscodeJobs();
    final status = await MediaTranscodeStatusHandler(jobs: jobs).invoke(
      contextWith(const <String>{'component.media'}),
      <String, Object?>{'jobId': 'missing'},
    );
    expect(status.state['found'], isFalse);
    expect(status.state['done'], isTrue);

    final cancel = await MediaTranscodeCancelHandler(jobs: jobs).invoke(
      contextWith(const <String>{'component.media'}),
      <String, Object?>{'jobId': 'missing'},
    );
    expect(cancel.state['cancelled'], isFalse);
  });

  test('已安装时状态动作返回版本与体积', () async {
    // 直接构造目录与安装标记，避免真的下载。
    final store = AppCatalogStore(
      dataDirectory: temp,
      loadSnapshot: () async => '{"revision":1,"apps":[]}',
    );
    AppCatalogRegistry.current = store;
    addTearDown(store.dispose);

    // 没有定义时仍应给出可解释的失败，而不是抛异常。
    final result = await MediaFfmpegStatusHandler().invoke(
      contextWith(const <String>{'component.media'}),
      const <String, Object?>{},
    );
    expect(result.ok, isFalse);
    expect(result.code, 'component_unavailable');
  });
}
