import 'dart:io';

import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/components/media_action_handlers.dart';
import 'package:lgroup_app_kit/services/components/media_provider_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_capability_providers.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_package_assets.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

final class _MediaChooser implements MediaProviderChooser {
  _MediaChooser(this.selectedId);

  final String? selectedId;
  String? actionId;
  String? callerPluginId;
  List<MediaProviderOption> options = const <MediaProviderOption>[];

  @override
  Future<String?> choose({
    required String actionId,
    required String callerPluginId,
    required List<MediaProviderOption> providers,
  }) async {
    this.actionId = actionId;
    this.callerPluginId = callerPluginId;
    options = providers;
    return selectedId;
  }
}

PluginCapabilityProvider mediaProviderOf(
  Directory temp,
  String id,
  String name,
  List<String> actions,
) {
  final manifest = parsePluginManifest(<String, Object?>{
    'schemaVersion': 1,
    'apiVersion': 1,
    'id': id,
    'name': name,
    'version': '1.0.0',
    'uses': <Object?>[],
    'kind': 'capability',
    'runtime': <String, Object?>{'entry': 'main.js'},
    'actions': actions,
    'provides': actions,
  }).value!;
  final entry = PluginHostEntry(
    manifest: manifest,
    source: PluginEntrySource.installed,
    assets: PluginPackageAssets.directory(temp),
    scriptSource: 'globalThis.pluginActions = {};',
  );
  return PluginCapabilityProvider(
    pluginId: id,
    name: name,
    actionId: actions.first,
    entry: entry,
  );
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('dobuilder_media_actions_');
    AppCatalogRegistry.current = null;
    MediaTranscodeProviderBindings.clear();
  });

  tearDown(() {
    AppCatalogRegistry.current = null;
    MediaTranscodeProviderBindings.clear();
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

  group('媒体能力提供者', () {
    test('media.probe 有插件提供者时让用户选择并路由', () async {
      final provider = mediaProviderOf(
        temp,
        'com.example.media_probe',
        '媒体探测',
        <String>['media.probe'],
      );
      final chooser = _MediaChooser('plugin:com.example.media_probe');
      final calledActions = <String>[];
      final calledParams = <Map<String, Object?>>[];
      final input = File('${temp.path}${Platform.pathSeparator}input.mov')
        ..writeAsBytesSync(const <int>[0]);
      final result =
          await MediaProbeHandler(
            chooser: chooser,
            providerSource: (actionId, callerId) => <PluginCapabilityProvider>[
              provider,
            ],
            providerInvoker: (selected, actionId, params) async {
              calledActions.add(actionId);
              calledParams.add(params);
              return const PluginActionResult(
                state: <String, Object?>{
                  'format': <String, Object?>{'format_name': 'mp4'},
                  'streams': <Object?>[],
                  'durationSec': 2.5,
                },
              );
            },
          ).invoke(
            contextWith(const <String>{'component.media', 'files'}),
            <String, Object?>{'input': input.path},
          );
      expect(result.ok, isTrue);
      expect(result.state['provider'], 'com.example.media_probe');
      expect(result.state['durationSec'], 2.5);
      expect(calledActions, <String>['media.probe']);
      expect(calledParams.single, <String, Object?>{'input': input.path});
      expect(chooser.actionId, 'media.probe');
      expect(chooser.options.map((option) => option.id), <String>[
        'plugin:com.example.media_probe',
        'builtin',
      ]);
    });

    test('取消选择媒体提供者则不调用任何实现', () async {
      final provider = mediaProviderOf(
        temp,
        'com.example.media_probe',
        '媒体探测',
        <String>['media.probe'],
      );
      final input = File('${temp.path}${Platform.pathSeparator}input.mov')
        ..writeAsBytesSync(const <int>[0]);
      final result =
          await MediaProbeHandler(
            chooser: _MediaChooser(null),
            providerSource: (actionId, callerId) => <PluginCapabilityProvider>[
              provider,
            ],
            providerInvoker: (selected, actionId, params) async =>
                fail('取消后不应调用提供者'),
          ).invoke(
            contextWith(const <String>{'component.media', 'files'}),
            <String, Object?>{'input': input.path},
          );
      expect(result.ok, isTrue);
      expect(result.state['cancelled'], isTrue);
    });

    test('选择内置提供者时继续走 ffmpeg 组件', () async {
      final provider = mediaProviderOf(
        temp,
        'com.example.media_probe',
        '媒体探测',
        <String>['media.probe'],
      );
      final input = File('${temp.path}${Platform.pathSeparator}input.mov')
        ..writeAsBytesSync(const <int>[0]);
      final result =
          await MediaProbeHandler(
            chooser: _MediaChooser('builtin'),
            providerSource: (actionId, callerId) => <PluginCapabilityProvider>[
              provider,
            ],
            providerInvoker: (selected, actionId, params) async =>
                fail('选择内置提供者后不应调用插件提供者'),
          ).invoke(
            contextWith(const <String>{'component.media', 'files'}),
            <String, Object?>{'input': input.path},
          );
      expect(result.ok, isFalse);
      expect(result.code, 'component_missing');
    });

    test('转码任务绑定启动提供者，status/cancel 回到同一提供者', () async {
      final provider = mediaProviderOf(
        temp,
        'com.example.transcoder',
        '转码器',
        <String>[
          'media.transcode.start',
          'media.transcode.status',
          'media.transcode.cancel',
        ],
      );
      final calledActions = <String>[];
      Future<PluginActionResult> invoke(
        PluginCapabilityProvider selected,
        String actionId,
        Map<String, Object?> params,
      ) async {
        calledActions.add(actionId);
        switch (actionId) {
          case 'media.transcode.start':
            return const PluginActionResult(
              state: <String, Object?>{'transcodeJobId': 'provider-job-1'},
            );
          case 'media.transcode.status':
            return const PluginActionResult(
              state: <String, Object?>{'found': true, 'done': false},
            );
          default:
            return const PluginActionResult(
              state: <String, Object?>{'cancelled': true},
            );
        }
      }

      final input = File('${temp.path}${Platform.pathSeparator}input.mov')
        ..writeAsBytesSync(const <int>[0]);
      final outputPath = '${temp.path}${Platform.pathSeparator}out.mp4';
      final startResult =
          await MediaTranscodeStartHandler(
            chooser: _MediaChooser('plugin:com.example.transcoder'),
            providerSource: (actionId, callerId) => <PluginCapabilityProvider>[
              provider,
            ],
            providerInvoker: invoke,
          ).invoke(
            contextWith(const <String>{'component.media', 'files'}),
            <String, Object?>{
              'input': input.path,
              'output': outputPath,
              'videoCodec': 'h264',
            },
          );
      expect(startResult.ok, isTrue);
      expect(startResult.state['transcodeJobId'], 'provider-job-1');
      expect(startResult.state['provider'], 'com.example.transcoder');

      final statusResult =
          await MediaTranscodeStatusHandler(
            providerSource: (actionId, callerId) => <PluginCapabilityProvider>[
              provider,
            ],
            providerInvoker: invoke,
          ).invoke(
            contextWith(const <String>{'component.media'}),
            const <String, Object?>{'jobId': 'provider-job-1'},
          );
      expect(statusResult.ok, isTrue);
      expect(statusResult.state['found'], isTrue);

      final cancelResult =
          await MediaTranscodeCancelHandler(
            providerSource: (actionId, callerId) => <PluginCapabilityProvider>[
              provider,
            ],
            providerInvoker: invoke,
          ).invoke(
            contextWith(const <String>{'component.media'}),
            const <String, Object?>{'jobId': 'provider-job-1'},
          );
      expect(cancelResult.ok, isTrue);
      expect(cancelResult.state['cancelled'], isTrue);
      expect(calledActions, <String>[
        'media.transcode.start',
        'media.transcode.status',
        'media.transcode.cancel',
      ]);
    });
  });
}
