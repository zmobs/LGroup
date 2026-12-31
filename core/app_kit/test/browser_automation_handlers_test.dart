import 'dart:io';
import 'dart:typed_data';

import 'package:lgroup_app_kit/services/components/browser_automation_handlers.dart';
import 'package:lgroup_app_kit/services/components/browser_window_service.dart';
import 'package:lgroup_app_kit/services/components/cef_browser_bridge.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:test/test.dart';

final class _FakeHeadlessBridge implements CefHeadlessBrowserBridge {
  final List<String> calls = <String>[];
  final List<Uri> navigated = <Uri>[];
  final List<String> scripts = <String>[];
  final Map<String, String> profileDirs = <String, String>{};
  final List<BrowserNetworkEntry> network = <BrowserNetworkEntry>[];
  final List<BrowserCookie> cookies = <BrowserCookie>[];
  String currentUrlValue = 'https://example.com/';
  bool closed = false;
  bool scriptResult = true;

  @override
  Future<CefProbeResult> probe({required String componentRoot}) async {
    return const CefProbeResult(available: true, version: 'test');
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
    calls.add('open:$pluginId');
  }

  @override
  Future<void> openHeadless({
    required String sessionId,
    required Uri url,
    required String title,
    required String profileDirectory,
    required int viewportWidth,
    required int viewportHeight,
    String? userAgent,
    required List<BrowserCookie> initialCookies,
  }) async {
    calls.add('openHeadless:$sessionId:$viewportWidth:$viewportHeight');
    profileDirs[sessionId] = profileDirectory;
    currentUrlValue = url.toString();
  }

  @override
  Future<void> setViewport(String sessionId, int width, int height) async {
    calls.add('setViewport:$sessionId:$width:$height');
  }

  @override
  Future<void> close(String pluginId) async {
    calls.add('close:$pluginId');
    closed = true;
  }

  @override
  Future<Object?> evaluateScript(String pluginId, String source) async {
    scripts.add(source);
    if (source.contains('document.title')) {
      return '示例页面';
    }
    if (source.contains('querySelector') && source.contains('missing')) {
      return false;
    }
    return scriptResult;
  }

  @override
  Future<String?> currentUrl(String pluginId) async => currentUrlValue;

  @override
  Future<void> navigate(String pluginId, Uri url) async {
    navigated.add(url);
    currentUrlValue = url.toString();
  }

  @override
  Future<void> goBack(String pluginId) async {}

  @override
  Future<void> goForward(String pluginId) async {}

  @override
  Future<void> reload(String pluginId) async {}

  @override
  Future<String?> getUserAgent(String pluginId) async => 'TestUA';

  @override
  Future<void> setUserAgent(String pluginId, String userAgent) async {}

  @override
  Future<List<BrowserCookie>> getCookies(String pluginId, Uri url) async {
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
    cookies.add(
      BrowserCookie(name: name, value: value, domain: domain, path: path),
    );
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
    cookies.removeWhere((c) => c.name == name);
    return true;
  }

  @override
  Future<bool> clearCookies(String pluginId, Uri url) async {
    cookies.clear();
    return true;
  }

  @override
  Future<BrowserScreenshot?> captureRect(
    String pluginId,
    BrowserRect rect,
  ) async {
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
    return BrowserScreenshot(
      bytes: Uint8List.fromList(<int>[4, 5, 6]),
      mimeType: 'image/png',
    );
  }

  @override
  Future<List<BrowserNetworkEntry>> networkEntries(String pluginId) async {
    return network;
  }

  @override
  Future<void> clearNetworkEntries(String pluginId) async {
    network.clear();
  }

  @override
  bool get networkCaptureSupported => true;
}

PluginInvocationContext _context(
  Directory temp, {
  String pluginId = 'com.dobuilder.browser_automation',
  Set<String> permissions = const <String>{'component.browser'},
}) {
  return PluginInvocationContext(
    pluginId: pluginId,
    dataDirectory: temp,
    permissions: permissions,
  );
}

void main() {
  late Directory temp;
  late _FakeHeadlessBridge bridge;
  late BrowserAutomationManager manager;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('browser_auto_test_');
    bridge = _FakeHeadlessBridge();
    manager = BrowserAutomationManager(resolveBridge: () async => bridge);
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  test('open 返回 sessionId 并创建临时资料目录，close 后清理', () async {
    final opened = await BrowserSessionOpenHandler(manager: manager)
        .invoke(_context(temp), <String, Object?>{
          'url': 'https://example.com/',
          'viewportWidth': 800,
          'viewportHeight': 600,
        });
    expect(opened.ok, isTrue);
    final sessionId = opened.state['sessionId'] as String;
    expect(bridge.calls.first, 'openHeadless:$sessionId:800:600');
    final profile = bridge.profileDirs[sessionId]!;
    expect(await Directory(profile).exists(), isTrue);

    final listed = await BrowserSessionListHandler(manager: manager)
        .invoke(_context(temp), const <String, Object?>{});
    expect(listed.state['count'], 1);

    final closed = await BrowserSessionCloseHandler(manager: manager)
        .invoke(_context(temp), <String, Object?>{'sessionId': sessionId});
    expect(closed.ok, isTrue);
    expect(await Directory(profile).exists(), isFalse);
  });

  test('权限与归属隔离：无权限和跨插件都拒绝', () async {
    final noPermission = await BrowserSessionOpenHandler(manager: manager)
        .invoke(
          _context(temp, permissions: const <String>{}),
          <String, Object?>{'url': 'https://example.com/'},
        );
    expect(noPermission.code, 'permission_denied');

    final opened = await manager.open(_context(temp), <String, Object?>{
      'url': 'https://example.com/',
    });
    final sessionId = opened.state['sessionId'] as String;
    final other = await manager.evaluate(
      _context(temp, pluginId: 'com.dobuilder.other'),
      <String, Object?>{'sessionId': sessionId, 'script': '1+1'},
    );
    expect(other.code, 'session_not_found');
  });

  test('goto / evaluate / content / screenshot / cookies / network', () async {
    final opened = await manager.open(_context(temp), <String, Object?>{
      'url': 'https://example.com/',
      'viewportWidth': 1024,
      'viewportHeight': 768,
    });
    final sessionId = opened.state['sessionId'] as String;

    final goto = await manager.goto(_context(temp), <String, Object?>{
      'sessionId': sessionId,
      'url': 'https://example.org/path',
    });
    expect(goto.ok, isTrue);
    expect(bridge.navigated.single.toString(), 'https://example.org/path');
    expect(goto.state['title'], '示例页面');

    final eval = await manager.evaluate(_context(temp), <String, Object?>{
      'sessionId': sessionId,
      'script': 'document.title',
    });
    expect(eval.state['result'], '示例页面');

    final content = await manager.content(_context(temp), <String, Object?>{
      'sessionId': sessionId,
      'selector': '#main',
    });
    expect(content.state['found'], isTrue);

    final shot = await manager.screenshot(_context(temp), <String, Object?>{
      'sessionId': sessionId,
    });
    expect(shot.ok, isTrue);
    expect(shot.state['mimeType'], 'image/png');
    expect(shot.state['rect'], isNotNull);

    final setCookie = await manager.cookies(_context(temp), <String, Object?>{
      'sessionId': sessionId,
      'op': 'set',
      'name': 'sid',
      'value': 'abc',
    });
    expect(setCookie.state['changed'], isTrue);
    final listCookie = await manager.cookies(_context(temp), <String, Object?>{
      'sessionId': sessionId,
      'op': 'list',
    });
    expect(listCookie.state['count'], 1);

    bridge.network.add(
      const BrowserNetworkEntry(
        url: 'https://example.org/api',
        method: 'POST',
        headers: <String, String>{},
        isForMainFrame: false,
        isRedirect: false,
        timestampMs: 1,
        statusCode: 200,
      ),
    );
    final net = await manager.network(_context(temp), <String, Object?>{
      'sessionId': sessionId,
      'op': 'list',
      'method': 'post',
    });
    expect(net.state['count'], 1);
  });

  test('click / fill / waitFor 未命中元素时返回明确失败', () async {
    final opened = await manager.open(_context(temp), <String, Object?>{
      'url': 'https://example.com/',
    });
    final sessionId = opened.state['sessionId'] as String;

    bridge.scriptResult = false;
    final click = await manager.click(_context(temp), <String, Object?>{
      'sessionId': sessionId,
      'selector': '#missing',
    });
    expect(click.code, 'element_not_found');
    final fill = await manager.fill(_context(temp), <String, Object?>{
      'sessionId': sessionId,
      'selector': '#missing',
      'value': 'x',
    });
    expect(fill.code, 'element_not_found');

    final wait = await manager.waitFor(_context(temp), <String, Object?>{
      'sessionId': sessionId,
      'selector': '#missing',
      'timeoutMs': 1000,
    });
    expect(wait.code, 'timeout');
  });
}
