import 'dart:io';

import 'package:lgroup_app_kit/services/components/browser_action_handlers.dart';
import 'package:lgroup_app_kit/services/components/browser_runtime_service.dart';
import 'package:lgroup_app_kit/services/components/browser_url_policy.dart';
import 'package:lgroup_app_kit/services/components/browser_window_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:test/test.dart';

final class _FakeLauncher implements BrowserWindowLauncher {
  final List<BrowserSessionSpec> opened = <BrowserSessionSpec>[];
  String? closedPluginId;

  @override
  Future<void> open(BrowserSessionSpec spec) async {
    opened.add(spec);
  }

  @override
  Future<bool> close(String pluginId) async {
    closedPluginId = pluginId;
    return true;
  }
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('dobuilder_browser_actions_');
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  PluginInvocationContext contextWith(
    Set<String> permissions, {
    String pluginId = 'com.dobuilder.demo',
  }) {
    return PluginInvocationContext(
      pluginId: pluginId,
      dataDirectory: temp,
      permissions: permissions,
    );
  }

  BrowserRuntimeService windowsRuntime() {
    return BrowserRuntimeService(
      platform: 'windows',
      windowsVersionProbe: () async => '125.0.0',
    );
  }

  group('BrowserUrlPolicy', () {
    test('只接受 http/https 地址', () {
      expect(
        BrowserUrlPolicy.normalize('  https://example.com/a?b=1 ')?.toString(),
        'https://example.com/a?b=1',
      );
      expect(BrowserUrlPolicy.normalize('http://example.com'), isNotNull);
      expect(BrowserUrlPolicy.normalize('file:///C:/secret.txt'), isNull);
      expect(BrowserUrlPolicy.normalize('javascript:alert(1)'), isNull);
      expect(BrowserUrlPolicy.normalize('data:text/html,hi'), isNull);
      expect(
        BrowserUrlPolicy.normalize('https://user:pass@example.com'),
        isNull,
      );
      expect(BrowserUrlPolicy.normalize('not a url'), isNull);
    });

    test('导航只放行 http/https 与 about:blank', () {
      expect(
        BrowserUrlPolicy.allowsNavigation(Uri.parse('https://example.com')),
        isTrue,
      );
      expect(
        BrowserUrlPolicy.allowsNavigation(Uri.parse('about:blank')),
        isTrue,
      );
      expect(
        BrowserUrlPolicy.allowsNavigation(Uri.parse('file:///C:/x')),
        isFalse,
      );
      expect(
        BrowserUrlPolicy.allowsNavigation(Uri.parse('about:srcdoc')),
        isFalse,
      );
      expect(BrowserUrlPolicy.allowsNavigation(null), isFalse);
    });
  });

  group('BrowserRuntimeService', () {
    test('Windows 缺少 WebView2 时不可用', () async {
      final service = BrowserRuntimeService(
        platform: 'windows',
        windowsVersionProbe: () async => null,
      );
      final status = await service.detect();
      expect(status.available, isFalse);
      expect(status.engine, isEmpty);
      expect(status.message, contains('WebView2'));
    });

    test('Windows 探测到 WebView2 版本时可用', () async {
      final service = windowsRuntime();
      final status = await service.detect();
      expect(status.available, isTrue);
      expect(status.engine, 'WebView2');
      expect(status.version, '125.0.0');
    });

    test('macOS 用系统 WKWebView', () async {
      final service = BrowserRuntimeService(
        platform: 'macos',
        macosVersionProbe: () async => '14.5',
      );
      final status = await service.detect();
      expect(status.available, isTrue);
      expect(status.engine, 'WKWebView');
      expect(status.version, '14.5');
    });

    test('其它平台明确不支持', () async {
      final status = await const BrowserRuntimeService(platform: 'linux')
          .detect();
      expect(status.available, isFalse);
      expect(status.message, contains('暂未接入'));
    });
  });

  group('浏览器宿主动作', () {
    test('未声明 component.browser 时全部拒绝', () async {
      final context = contextWith(const <String>{});
      for (final handler in <PluginActionHandler>[
        BrowserStatusHandler(runtime: windowsRuntime()),
        BrowserOpenHandler(
          runtime: windowsRuntime(),
          launcher: _FakeLauncher(),
        ),
        BrowserCloseHandler(launcher: _FakeLauncher()),
      ]) {
        final result = await handler.invoke(context, <String, Object?>{});
        expect(result.ok, isFalse, reason: handler.id);
        expect(result.code, 'permission_denied', reason: handler.id);
      }
    });

    test('browser.status 返回运行时状态', () async {
      final result = await BrowserStatusHandler(runtime: windowsRuntime())
          .invoke(
            contextWith(const <String>{'component.browser'}),
            const <String, Object?>{},
          );
      expect(result.ok, isTrue);
      expect(result.state['supported'], isTrue);
      expect(result.state['engine'], 'WebView2');
    });

    test('browser.open 校验地址并打开窗口', () async {
      final launcher = _FakeLauncher();
      final handler = BrowserOpenHandler(
        runtime: windowsRuntime(),
        launcher: launcher,
      );
      final context = contextWith(const <String>{'component.browser'});

      final invalid = await handler.invoke(context, <String, Object?>{
        'url': 'file:///C:/secret.txt',
      });
      expect(invalid.ok, isFalse);
      expect(invalid.code, 'invalid_url');
      expect(launcher.opened, isEmpty);

      final result = await handler.invoke(context, <String, Object?>{
        'url': 'https://example.com/page',
      });
      expect(result.ok, isTrue);
      expect(result.state['opened'], isTrue);
      expect(result.state['engine'], 'WebView2');
      expect(launcher.opened, hasLength(1));
      final spec = launcher.opened.single;
      expect(spec.pluginId, 'com.dobuilder.demo');
      expect(spec.url.toString(), 'https://example.com/page');
      expect(spec.title, 'example.com');
      expect(
        spec.profileDirectory,
        '${temp.path}${Platform.pathSeparator}browser-profiles'
        '${Platform.pathSeparator}com_dobuilder_demo',
      );
      expect(Directory(spec.profileDirectory).existsSync(), isTrue);
    });

    test('browser.open 在运行时不支持时返回 browser_unavailable', () async {
      final launcher = _FakeLauncher();
      final result =
          await BrowserOpenHandler(
            runtime: BrowserRuntimeService(
              platform: 'windows',
              windowsVersionProbe: () async => '',
            ),
            launcher: launcher,
          ).invoke(
            contextWith(const <String>{'component.browser'}),
            <String, Object?>{'url': 'https://example.com'},
          );
      expect(result.ok, isFalse);
      expect(result.code, 'browser_unavailable');
      expect(launcher.opened, isEmpty);
    });

    test('browser.open 按插件 id 过滤资料目录名', () async {
      final launcher = _FakeLauncher();
      final result =
          await BrowserOpenHandler(
            runtime: windowsRuntime(),
            launcher: launcher,
          ).invoke(
            contextWith(const <String>{
              'component.browser',
            }, pluginId: '../evil'),
            <String, Object?>{'url': 'https://example.com'},
          );
      expect(result.ok, isTrue);
      final profileDir = launcher.opened.single.profileDirectory;
      expect(profileDir, contains('browser-profiles'));
      expect(profileDir, isNot(contains('..')));
    });

    test('browser.close 关闭当前插件窗口', () async {
      final launcher = _FakeLauncher();
      final result = await BrowserCloseHandler(launcher: launcher).invoke(
        contextWith(const <String>{'component.browser'}),
        const <String, Object?>{},
      );
      expect(result.ok, isTrue);
      expect(result.state['closed'], isTrue);
      expect(launcher.closedPluginId, 'com.dobuilder.demo');
    });
  });
}
