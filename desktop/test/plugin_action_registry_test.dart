import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_action.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';

class _EchoHandler implements PluginActionHandler {
  @override
  String get id => 'test.echo';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    return PluginActionResult(state: <String, Object?>{'echo': params['x']});
  }
}

class _PermissionHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  @override
  String get id => 'test.files';

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    return const PluginActionResult(state: <String, Object?>{'ok': true});
  }
}

class _SlowHandler
    implements
        PluginActionHandler,
        PluginActionPolicyAware,
        PluginActionTimeoutAware {
  @override
  String get id => 'test.slow';

  @override
  PluginActionAccess get access => kOfficialPluginActionAccess;

  @override
  Duration get timeout => const Duration(minutes: 2);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    return const PluginActionResult();
  }
}

void main() {
  test('已注册动作按 id 执行', () async {
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[_EchoHandler()],
    );
    final dispatcher = registry.dispatcherFor(
      pluginId: 'p',
      dataDirectory: Directory.systemTemp,
    );
    final result = await dispatcher.dispatch('test.echo', <String, Object?>{
      'x': 42,
    });
    expect(result.ok, isTrue);
    expect(result.state['echo'], 42);
  });

  test('未注册动作返回失败而不是抛异常', () async {
    final registry = PluginUiActionRegistry();
    final dispatcher = registry.dispatcherFor(
      pluginId: 'p',
      dataDirectory: Directory.systemTemp,
    );
    final result = await dispatcher.dispatch('missing.action', const {});
    expect(result.ok, isFalse);
    expect(result.code, 'action_unknown');
  });

  test('ui.close / ui.cancel 由页面宿主内建，注册表识别它们', () {
    final registry = PluginUiActionRegistry();
    expect(registry.supports('ui.close'), isTrue);
    expect(registry.supports('ui.cancel'), isTrue);
    expect(registry.supports('plugin.reload'), isTrue);
    expect(registry.supports('motto.load'), isFalse);
  });

  test('qr.generate 生成 PNG data URL 并校验文本长度', () async {
    final registry = PluginUiActionRegistry.builtin();
    final dispatcher = registry.dispatcherFor(
      pluginId: 'com.dobuilder.qr_code',
      dataDirectory: Directory.systemTemp,
    );
    final result = await dispatcher.dispatch('qr.generate', <String, Object?>{
      'text': 'https://example.com',
    });
    expect(result.ok, isTrue, reason: result.message);
    final image = result.state['qrImage'] as String;
    expect(image, startsWith('data:image/png;base64,'));
    expect(base64Decode(image.split(',').last), isNotEmpty);
    expect(result.state['qrText'], 'https://example.com');

    final empty = await dispatcher.dispatch('qr.generate', <String, Object?>{
      'text': '   ',
    });
    expect(empty.ok, isFalse);
    expect(empty.code, 'empty_text');

    final tooLong = await dispatcher.dispatch('qr.generate', <String, Object?>{
      'text': 'a' * 257,
    });
    expect(tooLong.ok, isFalse);
    expect(tooLong.code, 'text_too_long');
  });

  test('ui.pick_file 校验 files 权限并返回用户选中的路径', () async {
    final requests = <PluginFilePickRequest>[];
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        UiPickFileHandler(
          picker: (request) async {
            requests.add(request);
            return <String>[r'C:\data\demo.db', r'C:\data\other.db'];
          },
        ),
      ],
    );
    expect(registry.timeoutFor('ui.pick_file'), const Duration(minutes: 10));
    final denied = await registry
        .dispatcherFor(pluginId: 'p', dataDirectory: Directory.systemTemp)
        .dispatch('ui.pick_file', const <String, Object?>{});
    expect(denied.ok, isFalse);
    expect(denied.code, 'permission_missing');

    final allowed = await registry
        .dispatcherFor(
          pluginId: 'p',
          dataDirectory: Directory.systemTemp,
          permissions: const <String>{'files'},
        )
        .dispatch('ui.pick_file', <String, Object?>{
          'title': '选择数据库',
          'extensions': <String>['.DB', 'sqlite', 'bad-ext'],
          'multiple': true,
        });
    expect(allowed.ok, isTrue, reason: allowed.message);
    final request = requests.single;
    expect(request.title, '选择数据库');
    expect(request.extensions, <String>['db', 'sqlite']);
    expect(request.multiple, isTrue);
    expect(request.directory, isFalse);
    expect(allowed.state['pickedCancelled'], isFalse);
    expect(allowed.state['pickedPath'], r'C:\data\demo.db');
    expect(allowed.state['pickedPaths'], <String>[
      r'C:\data\demo.db',
      r'C:\data\other.db',
    ]);
    expect(allowed.state['pickedName'], 'demo.db');
    expect(allowed.state['pickedCount'], 2);
  });

  test('ui.pick_file 取消与目录选择', () async {
    final requests = <PluginFilePickRequest>[];
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        UiPickFileHandler(
          picker: (request) async {
            requests.add(request);
            return request.directory
                ? <String>[r'C:\folder']
                : const <String>[];
          },
        ),
      ],
    );
    final dispatcher = registry.dispatcherFor(
      pluginId: 'p',
      dataDirectory: Directory.systemTemp,
      permissions: const <String>{'files'},
    );
    final cancelled = await dispatcher.dispatch('ui.pick_file', const {});
    expect(cancelled.state['pickedCancelled'], isTrue);
    expect(cancelled.state['pickedPath'], '');
    expect(cancelled.state['pickedCount'], 0);

    final directory = await dispatcher.dispatch(
      'ui.pick_file',
      <String, Object?>{'directory': true},
    );
    expect(requests.last.directory, isTrue);
    expect(requests.last.title, '选择文件夹');
    expect(directory.state['pickedPath'], r'C:\folder');
    expect(directory.state['pickedName'], 'folder');
  });

  test('ui.save_file 校验权限并返回目标路径', () async {
    final requests = <PluginFilePickRequest>[];
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        UiSaveFileHandler(
          saver: (request) async {
            requests.add(request);
            return request.suggestedName == 'cancel' ? null : r'C:\out\a.txt';
          },
        ),
      ],
    );
    final dispatcher = registry.dispatcherFor(
      pluginId: 'p',
      dataDirectory: Directory.systemTemp,
      permissions: const <String>{'files'},
    );
    final saved = await dispatcher.dispatch('ui.save_file', <String, Object?>{
      'fileName': 'a.txt',
      'extensions': <String>['txt'],
    });
    expect(saved.ok, isTrue);
    expect(saved.state['pickedPath'], r'C:\out\a.txt');
    expect(saved.state['pickedName'], 'a.txt');
    expect(requests.single.suggestedName, 'a.txt');

    final cancelled = await dispatcher.dispatch(
      'ui.save_file',
      <String, Object?>{'fileName': 'cancel'},
    );
    expect(cancelled.state['pickedCancelled'], isTrue);
  });

  test('宿主动作声明的权限会在调度前统一校验', () async {
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[_PermissionHandler()],
    );
    expect(registry.permissionsFor('test.files'), <String>{'files'});
    final denied = await registry
        .dispatcherFor(pluginId: 'p', dataDirectory: Directory.systemTemp)
        .dispatch('test.files', const <String, Object?>{});
    expect(denied.ok, isFalse);
    expect(denied.code, 'permission_missing');

    final allowed = await registry
        .dispatcherFor(
          pluginId: 'p',
          dataDirectory: Directory.systemTemp,
          permissions: const <String>{'files'},
        )
        .dispatch('test.files', const <String, Object?>{});
    expect(allowed.ok, isTrue);
  });

  test('系统级动作只允许官方插件调用，并暴露自定义超时', () async {
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[_SlowHandler()],
    );
    expect(registry.timeoutFor('test.slow'), const Duration(minutes: 2));
    final unregistered = registry.dispatcherFor(
      pluginId: 'com.example.thirdparty',
      dataDirectory: Directory.systemTemp,
    );
    final denied = await unregistered.dispatch('test.slow', const {});
    expect(denied.ok, isFalse);
    expect(denied.code, 'forbidden');

    final official = registry.dispatcherFor(
      pluginId: 'com.dobuilder.opencode',
      dataDirectory: Directory.systemTemp,
    );
    final allowed = await official.dispatch('test.slow', const {});
    expect(allowed.ok, isTrue);
  });
}
