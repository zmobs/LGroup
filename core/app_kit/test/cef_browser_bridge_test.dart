import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/components/browser_runtime_service.dart';
import 'package:lgroup_app_kit/services/components/browser_window_service.dart';
import 'package:lgroup_app_kit/services/components/cef_browser_bridge.dart';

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
}
