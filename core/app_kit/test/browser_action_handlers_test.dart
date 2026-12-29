import 'dart:io';
import 'dart:typed_data';

import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/components/browser_action_handlers.dart';
import 'package:lgroup_app_kit/services/components/browser_cef_action_handlers.dart';
import 'package:lgroup_app_kit/services/components/browser_runtime_service.dart';
import 'package:lgroup_app_kit/services/components/browser_url_policy.dart';
import 'package:lgroup_app_kit/services/components/browser_window_service.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

final class _FakeLauncher implements BrowserWindowLauncher {
  final List<BrowserSessionSpec> opened = <BrowserSessionSpec>[];
  String? closedPluginId;
  BrowserSessionHandle? session;

  @override
  Future<void> open(BrowserSessionSpec spec) async {
    opened.add(spec);
  }

  @override
  BrowserSessionHandle? sessionOf(String pluginId) => session;

  @override
  Future<bool> close(String pluginId) async {
    closedPluginId = pluginId;
    return true;
  }
}

final class _FakeSession
    implements BrowserSessionHandle, BrowserSessionStateSource {
  @override
  String get engine => 'WebView2';

  @override
  BrowserSessionState state = const BrowserSessionState(
    opened: true,
    url: 'https://example.com/',
    title: '示例页面',
    canGoBack: true,
  );

  @override
  String get pluginId => 'com.dobuilder.demo';

  final List<String> scripts = <String>[];
  final List<Uri> navigated = <Uri>[];
  final List<String> historyOps = <String>[];
  final List<BrowserCookie> cookies = <BrowserCookie>[];
  String userAgent = 'Original UA';
  BrowserRect? lastRect;
  String? lastSelector;
  final List<BrowserNetworkEntry> network = <BrowserNetworkEntry>[];
  bool networkSupported = true;
  BrowserScreenshot? screenshot = BrowserScreenshot(
    bytes: Uint8List.fromList(<int>[1, 2, 3]),
    mimeType: 'image/png',
  );

  @override
  Future<Object?> evaluateScript(String source) async {
    scripts.add(source);
    if (source.contains('querySelector')) {
      return '{"found":true,"viewX":10,"viewY":20,"pageX":10,"pageY":20,'
          '"width":30,"height":40,"innerWidth":800,"innerHeight":600}';
    }
    return 'ok';
  }

  @override
  Future<String?> currentUrl() async => 'https://example.com/';

  @override
  Future<void> navigate(Uri url) async {
    navigated.add(url);
  }

  @override
  Future<void> goBack() async {
    historyOps.add('back');
  }

  @override
  Future<void> goForward() async {
    historyOps.add('forward');
  }

  @override
  Future<void> reload() async {
    historyOps.add('reload');
  }

  @override
  Future<String?> getUserAgent() async => userAgent;

  @override
  Future<void> setUserAgent(String userAgent) async {
    this.userAgent = userAgent;
  }

  @override
  Future<List<BrowserCookie>> getCookies(Uri url) async =>
      List<BrowserCookie>.of(cookies);

  @override
  Future<bool> setCookie({
    required Uri url,
    required String name,
    required String value,
    String path = '/',
    String? domain,
  }) async {
    cookies.add(
      BrowserCookie(name: name, value: value, domain: domain, path: path),
    );
    return true;
  }

  @override
  Future<bool> deleteCookie({
    required Uri url,
    required String name,
    String path = '/',
    String? domain,
  }) async {
    return cookies.remove(BrowserCookie(name: name, value: '', path: path));
  }

  @override
  Future<bool> clearCookies(Uri url) async {
    cookies.clear();
    return true;
  }

  @override
  Future<BrowserScreenshot?> captureRect(BrowserRect rect) async {
    lastRect = rect;
    return screenshot;
  }

  @override
  Future<BrowserScreenshot?> captureElement(String selector) async {
    lastSelector = selector;
    return screenshot;
  }

  @override
  bool get networkCaptureSupported => networkSupported;

  @override
  Future<List<BrowserNetworkEntry>> networkEntries() async =>
      List<BrowserNetworkEntry>.unmodifiable(network);

  @override
  Future<void> clearNetworkEntries() async {
    network.clear();
  }
}

final class _FakeChooser implements BrowserProviderChooser {
  _FakeChooser(this.selectedId);

  final String? selectedId;
  String? callerPluginId;
  List<BrowserProviderOption> options = const <BrowserProviderOption>[];

  @override
  Future<String?> choose({
    required String callerPluginId,
    required List<BrowserProviderOption> providers,
  }) async {
    this.callerPluginId = callerPluginId;
    options = providers;
    return selectedId;
  }
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('dobuilder_browser_actions_');
    AppCatalogRegistry.current = null;
  });

  tearDown(() {
    AppCatalogRegistry.current = null;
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

  BrowserRuntimeService unavailableRuntime() {
    return BrowserRuntimeService(
      platform: 'windows',
      windowsVersionProbe: () async => '',
    );
  }

  PluginCapabilityProvider providerOf(
    String id,
    String name, {
    bool enabled = true,
  }) {
    final manifest = parsePluginManifest(<String, Object?>{
      'schemaVersion': 1,
      'apiVersion': 1,
      'id': id,
      'name': name,
      'version': '1.0.0',
      'uses': <Object?>[],
      'kind': 'capability',
      'runtime': <String, Object?>{'entry': 'main.js'},
      'actions': <String>['browser.open'],
      'provides': <String>['browser.open'],
    }).value!;
    final entry = PluginHostEntry(
      manifest: manifest,
      source: PluginEntrySource.installed,
      assets: PluginPackageAssets.directory(temp),
      scriptSource: 'globalThis.pluginActions = {};',
      enabled: enabled,
    );
    return PluginCapabilityProvider(
      pluginId: id,
      name: name,
      actionId: 'browser.open',
      entry: entry,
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
      expect(result.state['cefComponentInstalled'], isFalse);
      expect(result.state['cefComponentSupported'], isFalse);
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
        'userAgent': 'CustomUA/1.0',
        'cookies': <Object?>[
          <String, Object?>{'name': 'sid', 'value': 'abc'},
          <String, Object?>{
            'name': 'theme',
            'value': 'dark',
            'domain': 'example.com',
            'path': '/app',
          },
        ],
      });
      expect(result.ok, isTrue);
      expect(result.state['opened'], isTrue);
      expect(result.state['engine'], 'WebView2');
      expect(launcher.opened, hasLength(1));
      final spec = launcher.opened.single;
      expect(spec.pluginId, 'com.dobuilder.demo');
      expect(spec.url.toString(), 'https://example.com/page');
      expect(spec.title, 'example.com');
      expect(spec.userAgent, 'CustomUA/1.0');
      expect(spec.initialCookies, hasLength(2));
      expect(spec.initialCookies.first.name, 'sid');
      expect(spec.initialCookies.first.path, '/');
      expect(spec.initialCookies.last.domain, 'example.com');
      expect(spec.initialCookies.last.path, '/app');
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

  group('浏览器 API 操作', () {
    test('未打开窗口时返回 browser_not_open', () async {
      final context = contextWith(const <String>{'component.browser'});
      final launcher = _FakeLauncher();
      final handlers = <PluginActionHandler>[
        BrowserEvalHandler(launcher: launcher),
        BrowserNavigateHandler(launcher: launcher),
        BrowserUserAgentHandler(launcher: launcher),
        BrowserCookiesHandler(launcher: launcher),
        BrowserScreenshotHandler(launcher: launcher),
      ];
      for (final handler in handlers) {
        final result = await handler.invoke(context, <String, Object?>{
          'script': '1 + 1',
          'url': 'https://example.com',
          'selector': '#app',
        });
        expect(result.ok, isFalse, reason: handler.id);
        expect(result.code, 'browser_not_open', reason: handler.id);
      }
    });

    test('browser.eval 执行脚本并返回结果', () async {
      final session = _FakeSession();
      final launcher = _FakeLauncher()..session = session;
      final result = await BrowserEvalHandler(launcher: launcher).invoke(
        contextWith(const <String>{'component.browser'}),
        <String, Object?>{'script': 'document.title'},
      );
      expect(result.ok, isTrue);
      expect(result.state['result'], 'ok');
      expect(session.scripts.single, 'document.title');
    });

    test('browser.navigate 校验地址并跳转', () async {
      final session = _FakeSession();
      final launcher = _FakeLauncher()..session = session;
      final handler = BrowserNavigateHandler(launcher: launcher);
      final context = contextWith(const <String>{'component.browser'});
      final invalid = await handler.invoke(context, <String, Object?>{
        'url': 'javascript:alert(1)',
      });
      expect(invalid.code, 'invalid_url');
      final result = await handler.invoke(context, <String, Object?>{
        'url': 'https://example.com/a',
      });
      expect(result.ok, isTrue);
      expect(session.navigated.single.toString(), 'https://example.com/a');
    });

    test('browser.history 支持 back/forward/reload，browser.url 读取地址', () async {
      final session = _FakeSession();
      final launcher = _FakeLauncher()..session = session;
      final context = contextWith(const <String>{'component.browser'});
      final invalid = await BrowserHistoryHandler(launcher: launcher)
          .invoke(context, <String, Object?>{'op': 'stop'});
      expect(invalid.code, 'invalid_params');
      for (final op in <String>['back', 'forward', 'reload']) {
        final result = await BrowserHistoryHandler(launcher: launcher)
            .invoke(context, <String, Object?>{'op': op});
        expect(result.ok, isTrue, reason: op);
        expect(result.state['op'], op);
      }
      expect(session.historyOps, <String>['back', 'forward', 'reload']);
      final url = await BrowserUrlHandler(launcher: launcher)
          .invoke(context, const <String, Object?>{});
      expect(url.ok, isTrue);
      expect(url.state['url'], 'https://example.com/');
    });

    test('browser.state 返回状态快照，未打开时 opened=false', () async {
      final context = contextWith(const <String>{'component.browser'});
      final unopened = await BrowserStateHandler(launcher: _FakeLauncher())
          .invoke(context, const <String, Object?>{});
      expect(unopened.ok, isTrue);
      expect(unopened.state['opened'], isFalse);
      expect(unopened.state['url'], '');

      final session = _FakeSession();
      final launcher = _FakeLauncher()..session = session;
      final opened = await BrowserStateHandler(launcher: launcher)
          .invoke(context, const <String, Object?>{});
      expect(opened.ok, isTrue);
      expect(opened.state['opened'], isTrue);
      expect(opened.state['url'], 'https://example.com/');
      expect(opened.state['title'], '示例页面');
      expect(opened.state['canGoBack'], isTrue);
      expect(opened.state['canGoForward'], isFalse);
    });

    test('browser.ua 读取并设置 User-Agent', () async {
      final session = _FakeSession();
      final launcher = _FakeLauncher()..session = session;
      final handler = BrowserUserAgentHandler(launcher: launcher);
      final context = contextWith(const <String>{'component.browser'});
      final read = await handler.invoke(context, const <String, Object?>{});
      expect(read.state['userAgent'], 'Original UA');
      expect(read.state['updated'], isFalse);
      final set = await handler.invoke(context, <String, Object?>{
        'userAgent': 'Custom/1.0',
      });
      expect(set.state['userAgent'], 'Custom/1.0');
      expect(set.state['updated'], isTrue);
      expect(session.userAgent, 'Custom/1.0');
    });

    test('browser.cookies 支持 list/set/delete', () async {
      final session = _FakeSession();
      final launcher = _FakeLauncher()..session = session;
      final handler = BrowserCookiesHandler(launcher: launcher);
      final context = contextWith(const <String>{'component.browser'});
      final set = await handler.invoke(context, <String, Object?>{
        'op': 'set',
        'url': 'https://example.com',
        'name': 'sid',
        'value': 'abc',
        'path': '/',
      });
      expect(set.ok, isTrue);
      expect(session.cookies.single.name, 'sid');
      final list = await handler.invoke(context, <String, Object?>{
        'url': 'https://example.com',
      });
      expect(list.ok, isTrue);
      final listState = list.state['cookies']! as List<Object?>;
      expect(listState, hasLength(1));
      final delete = await handler.invoke(context, <String, Object?>{
        'op': 'delete',
        'url': 'https://example.com',
        'name': 'sid',
      });
      expect(delete.ok, isTrue);
      final clear = await handler.invoke(context, <String, Object?>{
        'op': 'clear',
        'url': 'https://example.com',
      });
      expect(clear.ok, isTrue);
      expect(clear.state['cleared'], isTrue);
    });

    test('browser.screenshot 支持元素选择器与矩形', () async {
      final session = _FakeSession();
      final launcher = _FakeLauncher()..session = session;
      final handler = BrowserScreenshotHandler(launcher: launcher);
      final context = contextWith(const <String>{'component.browser'});
      final missing = await handler.invoke(context, const <String, Object?>{});
      expect(missing.code, 'invalid_params');
      final bySelector = await handler.invoke(context, <String, Object?>{
        'selector': '#target',
      });
      expect(bySelector.ok, isTrue);
      expect(bySelector.state['imageBase64'], 'AQID');
      expect(bySelector.state['mimeType'], 'image/png');
      expect(session.lastSelector, '#target');
      final byRect = await handler.invoke(context, <String, Object?>{
        'rect': <String, Object?>{'x': 1, 'y': 2, 'width': 3, 'height': 4},
      });
      expect(byRect.ok, isTrue);
      expect(session.lastRect?.width, 3);
    });

    test('browser.cef.status/install 校验权限并在目录未就绪时报错', () async {
      final handlers = <PluginActionHandler>[
        BrowserCefStatusHandler(),
        BrowserCefInstallHandler(),
      ];
      for (final handler in handlers) {
        final denied = await handler.invoke(
          contextWith(const <String>{}),
          const <String, Object?>{},
        );
        expect(denied.ok, isFalse, reason: handler.id);
        expect(denied.code, 'permission_denied', reason: handler.id);
        final unavailable = await handler.invoke(
          contextWith(const <String>{'component.browser'}),
          const <String, Object?>{},
        );
        expect(unavailable.ok, isFalse, reason: handler.id);
        expect(unavailable.code, 'component_unavailable', reason: handler.id);
      }
    });

    test('browser.network 读取与清空请求记录', () async {
      final session = _FakeSession();
      session.network.add(
        BrowserNetworkEntry(
          url: 'https://example.com/api',
          method: 'POST',
          headers: const <String, String>{'accept': 'application/json'},
          isForMainFrame: false,
          isRedirect: false,
          timestampMs: 1,
        ),
      );
      final launcher = _FakeLauncher()..session = session;
      final handler = BrowserNetworkHandler(launcher: launcher);
      final context = contextWith(const <String>{'component.browser'});
      final list = await handler.invoke(context, const <String, Object?>{});
      expect(list.ok, isTrue);
      expect(list.state['supported'], isTrue);
      expect(list.state['count'], 1);
      final entries = list.state['entries']! as List<Object?>;
      final first = entries.single! as Map<String, Object?>;
      expect(first['url'], 'https://example.com/api');
      expect(first['method'], 'POST');
      session.network.add(
        BrowserNetworkEntry(
          url: 'https://example.com/image.png',
          method: 'GET',
          headers: const <String, String>{},
          isForMainFrame: false,
          isRedirect: false,
          timestampMs: 2,
        ),
      );
      final filtered = await handler.invoke(context, <String, Object?>{
        'urlContains': '/API',
        'method': 'post',
      });
      expect(filtered.state['count'], 1);
      expect(filtered.state['totalCount'], 2);
      final filteredEntries = filtered.state['entries']! as List<Object?>;
      expect(
        (filteredEntries.single! as Map<String, Object?>)['url'],
        'https://example.com/api',
      );
      final cleared = await handler.invoke(context, <String, Object?>{
        'op': 'clear',
      });
      expect(cleared.ok, isTrue);
      expect(session.network, isEmpty);
    });
  });

  group('浏览器能力提供者', () {
    test('提供者注册表只挑已启用且实现了同名动作的插件', () {
      final active = providerOf('com.example.browser_a', '浏览器 A');
      final disabled = providerOf(
        'com.example.browser_b',
        '浏览器 B',
        enabled: false,
      );
      final notImplementing = parserProvider('com.example.browser_c', '浏览器 C');
      final registry = PluginCapabilityProviderRegistry(
        entries: () => <PluginHostEntry>[
          active.entry,
          disabled.entry,
          notImplementing.entry,
        ],
      );
      final providers = registry.providersFor(
        'browser.open',
        excludePluginId: 'com.dobuilder.demo',
      );
      expect(providers.map((p) => p.pluginId), <String>[
        'com.example.browser_a',
      ]);
      expect(
        registry.providersFor(
          'browser.open',
          excludePluginId: 'com.example.browser_a',
        ),
        isEmpty,
      );
    });

    test('只有插件提供者可用时自动路由，不打开内置浏览器', () async {
      final provider = providerOf('com.example.browser_a', '浏览器 A');
      final launcher = _FakeLauncher();
      final calls = <Map<String, Object?>>[];
      String? capturedCaller;
      final handler = BrowserOpenHandler(
        runtime: unavailableRuntime(),
        launcher: launcher,
        providerSource: (actionId, callerId) {
          capturedCaller = callerId;
          return actionId == 'browser.open'
              ? <PluginCapabilityProvider>[provider]
              : const <PluginCapabilityProvider>[];
        },
        providerInvoker: (selected, params) async {
          calls.add(params);
          return const PluginActionResult(
            state: <String, Object?>{'engine': 'External'},
          );
        },
      );
      final result = await handler.invoke(
        contextWith(const <String>{'component.browser'}),
        <String, Object?>{'url': 'https://example.com/page', 'title': '示例'},
      );
      expect(capturedCaller, 'com.dobuilder.demo');
      expect(result.ok, isTrue);
      expect(result.state['opened'], isTrue);
      expect(result.state['engine'], 'External');
      expect(result.state['provider'], 'com.example.browser_a');
      expect(result.state['url'], 'https://example.com/page');
      expect(result.state['title'], '示例');
      expect(calls.single, <String, Object?>{
        'url': 'https://example.com/page',
        'title': '示例',
      });
      expect(launcher.opened, isEmpty);
    });

    test('多个提供者时让用户选择，取消则不开任何浏览器', () async {
      final a = providerOf('com.example.browser_a', '浏览器 A');
      final b = providerOf('com.example.browser_b', '浏览器 B');
      final launcher = _FakeLauncher();
      final chooser = _FakeChooser('plugin:com.example.browser_b');
      String? invokedProvider;
      final handler = BrowserOpenHandler(
        runtime: windowsRuntime(),
        launcher: launcher,
        chooser: chooser,
        providerSource: (actionId, callerId) => <PluginCapabilityProvider>[
          a,
          b,
        ],
        providerInvoker: (selected, params) async {
          invokedProvider = selected.pluginId;
          return const PluginActionResult(state: <String, Object?>{});
        },
      );
      final result = await handler.invoke(
        contextWith(const <String>{'component.browser'}),
        <String, Object?>{'url': 'https://example.com'},
      );
      expect(result.ok, isTrue);
      expect(invokedProvider, 'com.example.browser_b');
      expect(result.state['engine'], '浏览器 B');
      expect(chooser.callerPluginId, 'com.dobuilder.demo');
      expect(chooser.options.map((o) => o.id), <String>[
        'plugin:com.example.browser_a',
        'plugin:com.example.browser_b',
        'builtin',
      ]);
      expect(launcher.opened, isEmpty);

      final cancelHandler = BrowserOpenHandler(
        runtime: windowsRuntime(),
        launcher: launcher,
        chooser: _FakeChooser(null),
        providerSource: (actionId, callerId) => <PluginCapabilityProvider>[
          a,
          b,
        ],
        providerInvoker: (selected, params) async => fail('取消选择后不应调用提供者'),
      );
      final cancelled = await cancelHandler.invoke(
        contextWith(const <String>{'component.browser'}),
        <String, Object?>{'url': 'https://example.com'},
      );
      expect(cancelled.ok, isTrue);
      expect(cancelled.state['opened'], isFalse);
      expect(cancelled.state['cancelled'], isTrue);
      expect(launcher.opened, isEmpty);
    });

    test('多提供者时选择内置浏览器走内置窗口', () async {
      final provider = providerOf('com.example.browser_a', '浏览器 A');
      final launcher = _FakeLauncher();
      final handler = BrowserOpenHandler(
        runtime: windowsRuntime(),
        launcher: launcher,
        chooser: _FakeChooser('builtin'),
        providerSource: (actionId, callerId) => <PluginCapabilityProvider>[
          provider,
        ],
        providerInvoker: (selected, params) async => fail('选择内置浏览器后不应调用提供者'),
      );
      final result = await handler.invoke(
        contextWith(const <String>{'component.browser'}),
        <String, Object?>{'url': 'https://example.com'},
      );
      expect(result.ok, isTrue);
      expect(result.state['engine'], 'WebView2');
      expect(launcher.opened, hasLength(1));
    });

    test('提供者失败时把失败结果原样返回', () async {
      final provider = providerOf('com.example.browser_a', '浏览器 A');
      final handler = BrowserOpenHandler(
        runtime: unavailableRuntime(),
        launcher: _FakeLauncher(),
        providerSource: (actionId, callerId) => <PluginCapabilityProvider>[
          provider,
        ],
        providerInvoker: (selected, params) async =>
            const PluginActionResult.failure('打不开', code: 'provider_error'),
      );
      final result = await handler.invoke(
        contextWith(const <String>{'component.browser'}),
        <String, Object?>{'url': 'https://example.com'},
      );
      expect(result.ok, isFalse);
      expect(result.code, 'provider_error');
      expect(result.message, '打不开');
    });
  });
}

PluginCapabilityProvider parserProvider(String id, String name) {
  final manifest = parsePluginManifest(<String, Object?>{
    'schemaVersion': 1,
    'apiVersion': 1,
    'id': id,
    'name': name,
    'version': '1.0.0',
    'uses': <Object?>[],
    'kind': 'capability',
    'runtime': <String, Object?>{'entry': 'main.js'},
    'actions': <String>['other.action'],
    'provides': <String>[],
  }).value!;
  final entry = PluginHostEntry(
    manifest: manifest,
    source: PluginEntrySource.installed,
    assets: PluginPackageAssets.directory(Directory.systemTemp),
    scriptSource: 'globalThis.pluginActions = {};',
  );
  return PluginCapabilityProvider(
    pluginId: id,
    name: name,
    actionId: 'browser.open',
    entry: entry,
  );
}
