import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_app_kit/services/components/browser_action_handlers.dart';
import 'package:lgroup_app_kit/services/components/browser_cef_action_handlers.dart';
import 'package:lgroup_app_kit/services/components/browser_runtime_service.dart';
import 'package:lgroup_app_kit/services/components/browser_window_service.dart';
import 'package:lgroup_app_kit/services/components/cef_browser_bridge.dart';
import 'package:lgroup_app_kit/services/components/host_component_service.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

final class _FakeCefBridge implements CefBrowserBridge {
  final List<String> calls = <String>[];
  final List<Map<String, Object?>> openCalls = <Map<String, Object?>>[];
  final Map<String, Object?> lastCookieArgs = <String, Object?>{};
  String currentUrlValue = 'https://example.com/';
  String userAgentValue = 'CEF UA';
  List<BrowserCookie> cookies = <BrowserCookie>[];
  List<BrowserNetworkEntry> network = <BrowserNetworkEntry>[];
  CefProbeResult probeResult = const CefProbeResult(
    available: true,
    version: '158.0.3',
  );
  BrowserRect? lastRect;
  String? lastSelector;

  @override
  Future<CefProbeResult> probe({required String componentRoot}) async {
    calls.add('probe');
    return probeResult;
  }

  @override
  Future<void> open({
    required String pluginId,
    required Uri url,
    required String title,
    required String profileDirectory,
    String? userAgent,
    required List<BrowserCookie> initialCookies,
  }) async {
    calls.add('open');
    openCalls.add(<String, Object?>{
      'pluginId': pluginId,
      'url': url.toString(),
      'title': title,
      'profileDirectory': profileDirectory,
      'userAgent': userAgent,
      'initialCookies': initialCookies,
    });
  }

  @override
  Future<void> close(String pluginId) async {
    calls.add('close:$pluginId');
  }

  @override
  Future<Object?> evaluateScript(String pluginId, String source) async {
    calls.add('evaluateScript');
    return 'eval:$source';
  }

  @override
  Future<String?> currentUrl(String pluginId) async {
    calls.add('currentUrl');
    return currentUrlValue;
  }

  @override
  Future<void> navigate(String pluginId, Uri url) async {
    calls.add('navigate:${url.toString()}');
  }

  @override
  Future<void> goBack(String pluginId) async {
    calls.add('goBack');
  }

  @override
  Future<void> goForward(String pluginId) async {
    calls.add('goForward');
  }

  @override
  Future<void> reload(String pluginId) async {
    calls.add('reload');
  }

  @override
  Future<String?> getUserAgent(String pluginId) async {
    calls.add('getUserAgent');
    return userAgentValue;
  }

  @override
  Future<void> setUserAgent(String pluginId, String userAgent) async {
    calls.add('setUserAgent:$userAgent');
    userAgentValue = userAgent;
  }

  @override
  Future<List<BrowserCookie>> getCookies(String pluginId, Uri url) async {
    calls.add('getCookies:${url.toString()}');
    return cookies;
  }

  @override
  Future<bool> setCookie(
    String pluginId, {
    required Uri url,
    required String name,
    required String value,
    String path = '/',
    String? domain,
  }) async {
    calls.add('setCookie:$name');
    lastCookieArgs['url'] = url.toString();
    lastCookieArgs['name'] = name;
    lastCookieArgs['value'] = value;
    lastCookieArgs['path'] = path;
    lastCookieArgs['domain'] = domain;
    return true;
  }

  @override
  Future<bool> deleteCookie(
    String pluginId, {
    required Uri url,
    required String name,
    String path = '/',
    String? domain,
  }) async {
    calls.add('deleteCookie:$name');
    return true;
  }

  @override
  Future<bool> clearCookies(String pluginId, Uri url) async {
    calls.add('clearCookies:${url.toString()}');
    return true;
  }

  @override
  Future<BrowserScreenshot?> captureRect(
    String pluginId,
    BrowserRect rect,
  ) async {
    calls.add('captureRect');
    lastRect = rect;
    return BrowserScreenshot(
      bytes: Uint8List.fromList(<int>[1, 2, 3]),
      mimeType: 'image/png',
    );
  }

  @override
  Future<BrowserScreenshot?> captureElement(
    String pluginId,
    String selector,
  ) async {
    calls.add('captureElement:$selector');
    lastSelector = selector;
    return BrowserScreenshot(
      bytes: Uint8List.fromList(<int>[4, 5]),
      mimeType: 'image/png',
    );
  }

  @override
  Future<List<BrowserNetworkEntry>> networkEntries(String pluginId) async {
    calls.add('networkEntries');
    return network;
  }

  @override
  Future<void> clearNetworkEntries(String pluginId) async {
    calls.add('clearNetworkEntries');
  }

  @override
  bool get networkCaptureSupported => true;
}

final class _FakeCefHostTransport implements CefHostTransport {
  final List<String> startedExecutables = <String>[];
  final List<List<String>> startedArguments = <List<String>>[];
  final List<MethodCall> calls = <MethodCall>[];
  final StreamController<String> _sessionClosed =
      StreamController<String>.broadcast();
  final StreamController<CefBrowserEvent> _browserEvents =
      StreamController<CefBrowserEvent>.broadcast();
  bool started = false;

  @override
  bool get isStarted => started;

  @override
  Stream<String> get sessionClosed => _sessionClosed.stream;

  @override
  Stream<CefBrowserEvent> get browserEvents => _browserEvents.stream;

  void emitSessionClosed(String pluginId) {
    _sessionClosed.add(pluginId);
  }

  void emitBrowserState(
    String pluginId, {
    required String url,
    String title = '',
    bool isLoading = false,
    bool canGoBack = false,
    bool canGoForward = false,
  }) {
    _browserEvents.add(
      CefBrowserStateEvent(
        pluginId: pluginId,
        state: BrowserSessionState(
          opened: true,
          url: url,
          title: title,
          isLoading: isLoading,
          canGoBack: canGoBack,
          canGoForward: canGoForward,
        ),
      ),
    );
  }

  void emitBrowserError(
    String pluginId, {
    required String url,
    required String errorText,
    int errorCode = -3,
  }) {
    _browserEvents.add(
      CefBrowserErrorEvent(
        pluginId: pluginId,
        url: url,
        errorCode: errorCode,
        errorText: errorText,
      ),
    );
  }

  @override
  Future<void> start({
    required String executable,
    required List<String> arguments,
  }) async {
    started = true;
    startedExecutables.add(executable);
    startedArguments.add(arguments);
  }

  @override
  Future<Object?> send(String method, Map<String, Object?> params) async {
    calls.add(MethodCall(method, params));
    switch (method) {
      case 'probe':
        return <String, Object?>{
          'available': true,
          'version': '158.0.3',
          'message': 'CEF 宿主进程就绪',
        };
      case 'evaluateScript':
        return <String, Object?>{'answer': 42};
      case 'currentUrl':
        return 'https://example.com/page';
      case 'getCookies':
        return <Object?>[
          <String, Object?>{
            'name': 'sid',
            'value': 'abc',
            'domain': 'example.com',
            'path': '/',
          },
        ];
      case 'captureRect':
        return base64Encode(<int>[1, 2, 3]);
      case 'networkEntries':
        return <Object?>[
          <String, Object?>{
            'url': 'https://example.com/api',
            'method': 'post',
            'headers': <String, Object?>{'accept': 'application/json'},
            'requestBody': '{"a":1}',
            'statusCode': 200,
            'responseBody': '',
            'timestampMs': 123,
            'source': 'windowsRequest',
          },
        ];
      case 'setCookie':
      case 'deleteCookie':
      case 'clearCookies':
        return true;
    }
    return null;
  }

  @override
  Future<void> dispose() async {
    started = false;
  }
}

final class _SystemLauncher implements BrowserWindowLauncher {
  final List<BrowserSessionSpec> opened = <BrowserSessionSpec>[];

  @override
  Future<void> open(BrowserSessionSpec spec) async {
    opened.add(spec);
  }

  @override
  BrowserSessionHandle? sessionOf(String pluginId) => null;

  @override
  Future<bool> close(String pluginId) async => false;
}

final class _FakeCefLocator extends BrowserCefComponentLocator {
  const _FakeCefLocator(this.result);

  final HostComponentStatus? result;

  @override
  HostComponentStatus? status() => result;
}

HostComponentStatus _installedCefStatus(String installDir) {
  final definition = AppDefinition(
    id: 'cef',
    version: '158.0.3',
    name: 'CEF',
    description: '',
    source: AppSource.builtin,
    artifacts: <AppArtifact>[
      const AppArtifact(
        platform: AppArtifactTargets.windows,
        arch: AppArtifactTargets.x64,
        sha256:
            'a5659888cca36e3b7fde841c05c67f923065c3bb2d62609ba379c7f79986a02b',
        size: 180772981,
        format: ArtifactFormat.tarBz2,
        unpackRoot: 'cef',
        executable: 'Release/libcef.dll',
      ),
    ],
  );
  final sep = Platform.pathSeparator;
  final marker = File('$installDir${sep}Release${sep}libcef.dll')
    ..createSync(recursive: true);
  Directory('$installDir${sep}Resources${sep}locales')
      .createSync(recursive: true);
  return HostComponentStatus(
    definition: definition,
    artifact: definition.artifacts.single,
    state: InstallState(
      appId: 'cef',
      version: '158.0.3',
      installDir: installDir,
    ),
    executable: marker,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('MethodChannelCefBrowserBridge 在缺少原生插件时回退为不可用', () async {
    final bridge = MethodChannelCefBrowserBridge(
      channel: const MethodChannel('lgroup/browser_cef_missing_for_test'),
    );
    final probe = await bridge.probe(componentRoot: '/tmp/cef');
    expect(probe.available, isFalse);
    expect(probe.message, contains('CEF'));
  });

  test('CefBrowserWindowLauncher 打开/操作/关闭会话', () async {
    final bridge = _FakeCefBridge();
    final launcher = CefBrowserWindowLauncher(bridge: bridge);
    final spec = BrowserSessionSpec(
      pluginId: 'com.dobuilder.demo',
      url: Uri.parse('https://example.com/page'),
      title: '示例',
      profileDirectory: '/tmp/profile',
      runtime: const BrowserRuntimeStatus(
        available: true,
        platform: 'windows',
        engine: 'CEF',
        version: '158.0.3',
        message: '',
      ),
      userAgent: 'CustomUA/1.0',
      initialCookies: const <BrowserCookie>[
        BrowserCookie(name: 'sid', value: 'abc'),
      ],
    );
    await launcher.open(spec);
    expect(bridge.openCalls.single['pluginId'], 'com.dobuilder.demo');
    expect(bridge.openCalls.single['userAgent'], 'CustomUA/1.0');
    final openedCookies =
        bridge.openCalls.single['initialCookies']! as List<BrowserCookie>;
    expect(openedCookies.single.name, 'sid');

    final session = launcher.sessionOf('com.dobuilder.demo');
    expect(session, isNotNull);
    expect(session!.engine, 'CEF');
    expect(await session.evaluateScript('1+1'), 'eval:1+1');
    expect(await session.currentUrl(), 'https://example.com/');
    await session.navigate(Uri.parse('https://example.com/next'));
    expect(await session.getUserAgent(), 'CEF UA');
    await session.setUserAgent('NewUA');
    expect(await session.getUserAgent(), 'NewUA');
    final cookie = await session.setCookie(
      url: Uri.parse('https://example.com/'),
      name: 'theme',
      value: 'dark',
      path: '/app',
      domain: 'example.com',
    );
    expect(cookie, isTrue);
    expect(bridge.lastCookieArgs['name'], 'theme');
    final rectShot = await session.captureRect(
      const BrowserRect(x: 1, y: 2, width: 3, height: 4),
    );
    expect(rectShot?.bytes, <int>[1, 2, 3]);
    final elementShot = await session.captureElement('#app');
    expect(elementShot?.bytes, <int>[4, 5]);
    expect(bridge.lastSelector, '#app');
    expect(session.networkCaptureSupported, isTrue);

    expect(await launcher.close('com.dobuilder.demo'), isTrue);
    expect(launcher.sessionOf('com.dobuilder.demo'), isNull);
    expect(await launcher.close('com.dobuilder.demo'), isFalse);
    expect(
      bridge.calls,
      containsAll(<String>[
        'open',
        'evaluateScript',
        'currentUrl',
        'navigate:https://example.com/next',
        'getUserAgent',
        'setUserAgent:NewUA',
        'setCookie:theme',
        'captureRect',
        'captureElement:#app',
        'close:com.dobuilder.demo',
      ]),
    );
  });

  test('MethodChannelCefBrowserBridge 序列化与解析调用参数', () async {
    const channel = MethodChannel('lgroup/browser_cef_test_serialize');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'probe':
              return <String, Object?>{
                'available': true,
                'version': '158.0.3',
                'message': 'ok',
              };
            case 'getCookies':
              return <Object?>[
                <String, Object?>{
                  'name': 'sid',
                  'value': 'abc',
                  'domain': 'example.com',
                  'path': '/',
                },
              ];
            case 'captureRect':
              return base64Encode(<int>[1, 2, 3]);
            case 'networkEntries':
              return <Object?>[
                <String, Object?>{
                  'url': 'https://example.com/api',
                  'method': 'post',
                  'headers': <String, Object?>{'accept': 'application/json'},
                  'requestBody': '{"a":1}',
                  'statusCode': 200,
                  'responseBody': '{"ok":true}',
                  'timestampMs': 123,
                  'source': 'fetch',
                },
              ];
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    final bridge = MethodChannelCefBrowserBridge(channel: channel);
    final probe = await bridge.probe(componentRoot: '/tmp/cef');
    expect(probe.available, isTrue);
    expect(probe.version, '158.0.3');
    final probeArgs = calls.last.arguments as Map<Object?, Object?>;
    expect(probeArgs['componentRoot'], '/tmp/cef');

    final cookies = await bridge.getCookies(
      'com.dobuilder.demo',
      Uri.parse('https://example.com'),
    );
    expect(cookies.single.name, 'sid');
    expect(cookies.single.domain, 'example.com');

    final shot = await bridge.captureRect(
      'com.dobuilder.demo',
      const BrowserRect(x: 1, y: 2, width: 3, height: 4),
    );
    expect(shot?.bytes, <int>[1, 2, 3]);
    final captureArgs = calls.last.arguments as Map<Object?, Object?>;
    final rectArg = captureArgs['rect']! as Map<Object?, Object?>;
    expect(rectArg['width'], 3);

    final entries = await bridge.networkEntries('com.dobuilder.demo');
    expect(entries.single.url, 'https://example.com/api');
    expect(entries.single.method, 'POST');
    expect(entries.single.statusCode, 200);
    expect(entries.single.headers['accept'], 'application/json');
  });

  test('CefComponentLayout 按平台解析运行目录与关键文件', () {
    final temp = Directory.systemTemp.createTempSync('cef_layout_test_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final winLayout = CefComponentLayout(
      rootPath: temp.path,
      platform: 'windows',
    );
    expect(winLayout.runtimeDir, 'Release');
    expect(winLayout.libraryPath, 'Release/libcef.dll');
    expect(winLayout.resourcesDir, 'Resources');
    expect(winLayout.isComplete(), isFalse);
    expect(winLayout.missingPaths(), <String>[
      'Release/libcef.dll',
      'Resources',
    ]);

    File(winLayout.libraryFilePath).createSync(recursive: true);
    expect(winLayout.isComplete(), isFalse);
    expect(winLayout.missingPaths(), <String>['Resources']);
    Directory(winLayout.resourcesDirPath).createSync(recursive: true);
    expect(winLayout.isComplete(), isTrue);
    expect(winLayout.missingPaths(), isEmpty);

    final macLayout = CefComponentLayout(
      rootPath: temp.path,
      platform: 'macos',
    );
    expect(
      macLayout.runtimeDir,
      'Release/Chromium Embedded Framework.framework',
    );
    expect(
      macLayout.libraryPath,
      'Release/Chromium Embedded Framework.framework/Chromium Embedded Framework',
    );
    expect(
      macLayout.resourcesDir,
      'Release/Chromium Embedded Framework.framework/Resources',
    );

    final linuxLayout = CefComponentLayout(
      rootPath: temp.path,
      platform: 'linux',
    );
    expect(linuxLayout.runtimeDir, 'Release');
    expect(linuxLayout.libraryPath, 'Release/libcef.so');
  });

  test('browser.status 在 CEF 可用时汇报 CEF 引擎（Linux 也可用）', () async {
    final temp = Directory.systemTemp.createTempSync('cef_status_test_');
    addTearDown(() {
      BrowserCefLaunch.bridge = null;
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final bridge = _FakeCefBridge();
    BrowserCefLaunch.bridge = bridge;
    final context = PluginInvocationContext(
      pluginId: 'com.dobuilder.demo',
      dataDirectory: temp,
      permissions: const <String>{'component.browser'},
    );
    final result = await BrowserStatusHandler(
      runtime: const BrowserRuntimeService(platform: 'linux'),
      cefBridge: bridge,
      cefLocator: _FakeCefLocator(
        _installedCefStatus('${temp.path}${Platform.pathSeparator}cef'),
      ),
    ).invoke(context, const <String, Object?>{});
    expect(result.ok, isTrue);
    expect(result.state['supported'], isTrue);
    expect(result.state['engine'], 'CEF');
    expect(result.state['version'], '158.0.3');
    expect(result.state['cefAvailable'], isTrue);
  });

  test('CEF 组件已安装且桥接可用时 browser.open 优先走 CEF', () async {
    final temp = Directory.systemTemp.createTempSync('cef_launch_test_');
    addTearDown(() {
      BrowserCefLaunch.bridge = null;
      BrowserCefLaunch.launcher = null;
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final bridge = _FakeCefBridge();
    final cefLauncher = CefBrowserWindowLauncher(bridge: bridge);
    BrowserCefLaunch.bridge = bridge;
    BrowserCefLaunch.launcher = cefLauncher;
    final systemLauncher = _SystemLauncher();
    final cefRoot = '${temp.path}${Platform.pathSeparator}cef';
    final handler = BrowserOpenHandler(
      runtime: BrowserRuntimeService(
        platform: 'windows',
        windowsVersionProbe: () async => '125.0.0',
      ),
      launcher: systemLauncher,
      cefBridge: bridge,
      cefLauncher: cefLauncher,
      cefLocator: _FakeCefLocator(_installedCefStatus(cefRoot)),
    );
    final context = PluginInvocationContext(
      pluginId: 'com.dobuilder.demo',
      dataDirectory: Directory('${temp.path}${Platform.pathSeparator}data')
        ..createSync(recursive: true),
      permissions: const <String>{'component.browser'},
    );
    final result = await handler.invoke(context, <String, Object?>{
      'url': 'https://example.com/page',
      'userAgent': 'CEFUA/1.0',
    });
    expect(result.ok, isTrue);
    expect(result.state['engine'], 'CEF');
    expect(systemLauncher.opened, isEmpty);
    expect(bridge.openCalls.single['pluginId'], 'com.dobuilder.demo');
    expect(
      bridge.openCalls.single['profileDirectory'],
      contains('browser-profiles'),
    );
    expect(bridge.openCalls.single['userAgent'], 'CEFUA/1.0');

    final eval = await BrowserEvalHandler(launcher: systemLauncher)
        .invoke(context, <String, Object?>{'script': '1 + 1'});
    expect(eval.ok, isTrue);
    expect(eval.state['result'], 'eval:1 + 1');

    final close = await BrowserCloseHandler(launcher: systemLauncher)
        .invoke(context, const <String, Object?>{});
    expect(close.ok, isTrue);
    expect(close.state['closed'], isTrue);
    expect(bridge.calls, contains('close:com.dobuilder.demo'));
  });

  test('browser.open 支持 engine=system 与强制 engine=cef', () async {
    final temp = Directory.systemTemp.createTempSync('cef_engine_test_');
    addTearDown(() {
      BrowserCefLaunch.bridge = null;
      BrowserCefLaunch.launcher = null;
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final bridge = _FakeCefBridge();
    final cefLauncher = CefBrowserWindowLauncher(bridge: bridge);
    BrowserCefLaunch.bridge = bridge;
    BrowserCefLaunch.launcher = cefLauncher;
    final systemLauncher = _SystemLauncher();
    final context = PluginInvocationContext(
      pluginId: 'com.dobuilder.demo',
      dataDirectory: Directory('${temp.path}${Platform.pathSeparator}data')
        ..createSync(recursive: true),
      permissions: const <String>{'component.browser'},
    );
    BrowserOpenHandler makeHandler() => BrowserOpenHandler(
      runtime: BrowserRuntimeService(
        platform: 'windows',
        windowsVersionProbe: () async => '125.0.0',
      ),
      launcher: systemLauncher,
      cefBridge: bridge,
      cefLauncher: cefLauncher,
      cefLocator: _FakeCefLocator(
        _installedCefStatus('${temp.path}${Platform.pathSeparator}cef'),
      ),
    );

    final forcedSystem = await makeHandler().invoke(context, <String, Object?>{
      'url': 'https://example.com/system',
      'engine': 'system',
    });
    expect(forcedSystem.ok, isTrue);
    expect(forcedSystem.state['engine'], 'WebView2');
    expect(systemLauncher.opened, hasLength(1));
    expect(bridge.openCalls, isEmpty);

    bridge.probeResult = const CefProbeResult(
      available: false,
      message: '原生桥接不可用',
    );
    final forcedCef = await makeHandler().invoke(context, <String, Object?>{
      'url': 'https://example.com/cef',
      'engine': 'cef',
    });
    expect(forcedCef.ok, isFalse);
    expect(forcedCef.code, 'cef_unavailable');
  });

  test('CEF 探测不可用或组件未安装时回退系统 WebView', () async {
    final temp = Directory.systemTemp.createTempSync('cef_fallback_test_');
    addTearDown(() {
      BrowserCefLaunch.bridge = null;
      BrowserCefLaunch.launcher = null;
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final bridge = _FakeCefBridge()
      ..probeResult = const CefProbeResult(
        available: false,
        message: '原生桥接不可用',
      );
    final cefLauncher = CefBrowserWindowLauncher(bridge: bridge);
    BrowserCefLaunch.bridge = bridge;
    BrowserCefLaunch.launcher = cefLauncher;
    final systemLauncher = _SystemLauncher();
    final handler = BrowserOpenHandler(
      runtime: BrowserRuntimeService(
        platform: 'windows',
        windowsVersionProbe: () async => '125.0.0',
      ),
      launcher: systemLauncher,
      cefBridge: bridge,
      cefLauncher: cefLauncher,
      cefLocator: _FakeCefLocator(
        _installedCefStatus('${temp.path}${Platform.pathSeparator}cef'),
      ),
    );
    final context = PluginInvocationContext(
      pluginId: 'com.dobuilder.demo',
      dataDirectory: Directory('${temp.path}${Platform.pathSeparator}data')
        ..createSync(recursive: true),
      permissions: const <String>{'component.browser'},
    );
    final result = await handler.invoke(context, <String, Object?>{
      'url': 'https://example.com/page',
    });
    expect(result.ok, isTrue);
    expect(result.state['engine'], 'WebView2');
    expect(systemLauncher.opened, hasLength(1));
    expect(bridge.openCalls, isEmpty);
  });

  test('ProcessCefBrowserBridge 走宿主进程协议并处理会话事件', () async {
    final temp = Directory.systemTemp.createTempSync('process_cef_test_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final transport = _FakeCefHostTransport();
    final bridge = ProcessCefBrowserBridge(
      transportFactory: () => transport,
      hostExecutablePath: '/fake/lgroup_cef_host.exe',
    );
    final probe = await bridge.probe(componentRoot: temp.path);
    expect(probe.available, isTrue);
    expect(probe.version, '158.0.3');
    expect(transport.startedExecutables.single, '/fake/lgroup_cef_host.exe');
    expect(transport.startedArguments.single, <String>[
      '--component-root=${temp.path}',
    ]);

    final bus = PluginEventBus();
    final launchEvents = <PluginEvent>[];
    final subscription = bus.subscribe(
      pluginId: 'com.dobuilder.demo',
      sourceId: PluginEventBus.browserSessionSourceId,
      channel: 'com.dobuilder.demo',
    )!;
    subscription.events.listen(launchEvents.add);
    addTearDown(subscription.cancel);
    final launcher = CefBrowserWindowLauncher(bridge: bridge, events: bus);
    await launcher.open(
      BrowserSessionSpec(
        pluginId: 'com.dobuilder.demo',
        url: Uri.parse('https://example.com/page'),
        title: '示例',
        profileDirectory: '/tmp/profile',
        runtime: const BrowserRuntimeStatus(
          available: true,
          platform: 'windows',
          engine: 'CEF',
          version: '158.0.3',
          message: '',
        ),
        userAgent: 'CustomUA/1.0',
        initialCookies: const <BrowserCookie>[
          BrowserCookie(name: 'sid', value: 'abc'),
        ],
      ),
    );
    final openCall = transport.calls.firstWhere((c) => c.method == 'open');
    final openArgs = (openCall.arguments as Map).cast<String, Object?>();
    expect(openArgs['pluginId'], 'com.dobuilder.demo');
    expect(openArgs['url'], 'https://example.com/page');
    expect(openArgs['userAgent'], 'CustomUA/1.0');
    expect((openArgs['initialCookies']! as List).single, isA<Map>());

    final session = launcher.sessionOf('com.dobuilder.demo');
    expect(session, isNotNull);
    expect(session!.engine, 'CEF');

    transport.emitBrowserState(
      'com.dobuilder.demo',
      url: 'https://example.com/after',
      title: '新标题',
      isLoading: false,
      canGoBack: true,
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      (launcher.sessionOf('com.dobuilder.demo')! as BrowserSessionStateSource)
          .state
          .url,
      'https://example.com/after',
    );
    expect(launchEvents.single.name, 'state');
    expect(launchEvents.single.payload['url'], 'https://example.com/after');
    expect(launchEvents.single.payload['canGoBack'], isTrue);
    transport.emitBrowserError(
      'com.dobuilder.demo',
      url: 'https://example.com/bad',
      errorText: 'ERR_FAILED',
    );
    await Future<void>.delayed(Duration.zero);
    expect(launchEvents.last.name, 'error');
    expect(launchEvents.last.payload['errorText'], 'ERR_FAILED');

    final eval = await session.evaluateScript('({answer: 42})');
    expect(eval, <String, Object?>{'answer': 42});
    expect(await session.currentUrl(), 'https://example.com/page');
    await session.setUserAgent('NewUA');
    expect(
      transport.calls
          .lastWhere((c) => c.method == 'setUserAgent')
          .arguments
          .toString(),
      contains('NewUA'),
    );
    final cookies = await session.getCookies(
      Uri.parse('https://example.com/page'),
    );
    expect(cookies.single.name, 'sid');
    expect(
      await session.setCookie(
        url: Uri.parse('https://example.com/page'),
        name: 'theme',
        value: 'dark',
      ),
      isTrue,
    );
    final shot = await session.captureRect(
      const BrowserRect(x: 1, y: 2, width: 3, height: 4),
    );
    expect(shot?.bytes, <int>[1, 2, 3]);
    final entries = await session.networkEntries();
    expect(entries.single.url, 'https://example.com/api');
    expect(entries.single.source, 'windowsRequest');
    expect(session.networkCaptureSupported, isTrue);

    // 宿主上报窗口被用户关闭时，启动器清理本地会话。
    transport.emitSessionClosed('com.dobuilder.demo');
    await Future<void>.delayed(Duration.zero);
    expect(launcher.sessionOf('com.dobuilder.demo'), isNull);
    expect(await launcher.close('com.dobuilder.demo'), isFalse);
  });

  test('deployCefHostIntoComponent 把宿主复制进组件 Release 并回报 hostReady', () {
    final temp = Directory.systemTemp.createTempSync('cef_host_deploy_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final sep = Platform.pathSeparator;
    final source = File('${temp.path}${sep}app${sep}lgroup_cef_host.exe')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final installDir = '${temp.path}${sep}cef';

    final deployed = deployCefHostIntoComponent(
      installDir: installDir,
      platform: 'windows',
      hostSource: source.path,
    );
    final expected = '$installDir${sep}Release${sep}lgroup_cef_host.exe';
    expect(deployed, expected);
    expect(File(expected).existsSync(), isTrue);
    expect(File(expected).readAsBytesSync(), <int>[1, 2, 3]);

    final layout = CefComponentLayout(
      rootPath: installDir,
      platform: 'windows',
    );
    expect(layout.hasHostExecutable(), isTrue);
    expect(layout.hostExecutablePath, 'Release/lgroup_cef_host.exe');

    // 再次调用保持幂等；非 Windows 平台暂不部署。
    expect(
      deployCefHostIntoComponent(
        installDir: installDir,
        platform: 'windows',
        hostSource: source.path,
      ),
      expected,
    );
    expect(
      deployCefHostIntoComponent(
        installDir: installDir,
        platform: 'macos',
        hostSource: source.path,
      ),
      isNull,
    );
  });

  test('ProcessCefBrowserBridge 缺少宿主程序时回退为不可用', () async {
    final temp = Directory.systemTemp.createTempSync('process_cef_missing_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final transport = _FakeCefHostTransport();
    final bridge = ProcessCefBrowserBridge(transportFactory: () => transport);
    final probe = await bridge.probe(componentRoot: temp.path);
    expect(probe.available, isFalse);
    expect(probe.message, contains('lgroup_cef_host'));
    expect(transport.started, isFalse);
  });
}
