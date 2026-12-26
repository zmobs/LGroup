import 'dart:io';

import 'package:path/path.dart' as p;

import '../plugins/plugin_action.dart';
import 'browser_runtime_service.dart';
import 'browser_url_policy.dart';
import 'browser_window_service.dart';

const String _browserPermission = 'component.browser';

PluginActionResult _permissionDenied() {
  return const PluginActionResult.failure(
    '插件没有声明 component.browser 权限',
    code: 'permission_denied',
  );
}

String _profileSegment(String pluginId) {
  final trimmed = pluginId.trim();
  if (trimmed.isEmpty) {
    return 'unknown';
  }
  return trimmed.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
}

/// `browser.status`
final class BrowserStatusHandler implements PluginActionHandler {
  BrowserStatusHandler({this.runtime = const BrowserRuntimeService()});

  final BrowserRuntimeService runtime;

  @override
  String get id => 'browser.status';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final status = await runtime.detect();
    return PluginActionResult(state: status.toState());
  }
}

/// `browser.open`
final class BrowserOpenHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserOpenHandler({
    this.runtime = const BrowserRuntimeService(),
    this.launcher,
  });

  final BrowserRuntimeService runtime;
  final BrowserWindowLauncher? launcher;

  @override
  String get id => 'browser.open';

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final rawUrl = params['url'];
    final uri = BrowserUrlPolicy.normalize(rawUrl is String ? rawUrl : '');
    if (uri == null) {
      return const PluginActionResult.failure(
        '请输入合法的 http/https 地址',
        code: 'invalid_url',
      );
    }
    final windowLauncher = launcher ?? BrowserWindowLaunch.launcher;
    if (windowLauncher == null) {
      return const PluginActionResult.failure(
        '内置浏览器窗口尚未就绪',
        code: 'browser_unavailable',
      );
    }
    final status = await runtime.detect();
    if (!status.available) {
      return PluginActionResult(
        ok: false,
        code: 'browser_unavailable',
        message: status.message,
        state: status.toState(),
      );
    }
    final rawTitle = params['title'];
    final inputTitle = rawTitle is String ? rawTitle.trim() : '';
    final title = inputTitle.isEmpty ? uri.host : inputTitle;
    final profileDirectory = p.join(
      context.dataDirectory.path,
      'browser-profiles',
      _profileSegment(context.pluginId),
    );
    try {
      await Directory(profileDirectory).create(recursive: true);
      await windowLauncher.open(
        BrowserSessionSpec(
          pluginId: context.pluginId,
          url: uri,
          title: title,
          profileDirectory: profileDirectory,
          runtime: status,
        ),
      );
    } catch (error) {
      return PluginActionResult.failure(
        '打开内置浏览器失败：$error',
        code: 'open_failed',
      );
    }
    return PluginActionResult(
      state: <String, Object?>{
        'opened': true,
        'url': uri.toString(),
        'title': title,
        'engine': status.engine,
      },
    );
  }
}

/// `browser.close`
final class BrowserCloseHandler implements PluginActionHandler {
  BrowserCloseHandler({this.launcher});

  final BrowserWindowLauncher? launcher;
  @override
  String get id => 'browser.close';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_browserPermission)) {
      return _permissionDenied();
    }
    final windowLauncher = launcher ?? BrowserWindowLaunch.launcher;
    if (windowLauncher == null) {
      return const PluginActionResult(
        state: <String, Object?>{'closed': false},
      );
    }
    try {
      final closed = await windowLauncher.close(context.pluginId);
      return PluginActionResult(state: <String, Object?>{'closed': closed});
    } catch (error) {
      return PluginActionResult.failure(
        '关闭内置浏览器失败：$error',
        code: 'close_failed',
      );
    }
  }
}
