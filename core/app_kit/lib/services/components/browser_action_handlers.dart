import 'dart:io';

import 'package:path/path.dart' as p;

import '../plugins/plugin_action.dart';
import '../plugins/plugin_capability_providers.dart';
import '../plugins/plugin_catalog_service.dart';
import 'browser_runtime_service.dart';
import 'browser_url_policy.dart';
import 'browser_window_service.dart';

const String _browserPermission = 'component.browser';
const String _browserOpenActionId = 'browser.open';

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

final PluginCapabilityProviderRegistry _defaultProviderRegistry =
    PluginCapabilityProviderRegistry(
      entries: () => PluginCatalogService.instance.entries,
    );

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
///
/// 先找声明提供 `browser.open` 的插件；没有插件提供者时走内置浏览器。
/// 多个可用提供者（含内置浏览器）时交给 [BrowserProviderChooser] 让用户选择。
final class BrowserOpenHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  BrowserOpenHandler({
    this.runtime = const BrowserRuntimeService(),
    this.launcher,
    this.providerSource,
    this.providerInvoker,
    this.chooser,
  });

  final BrowserRuntimeService runtime;
  final BrowserWindowLauncher? launcher;

  /// 测试或调用方注入的提供者发现函数；缺省读取插件目录。
  final List<PluginCapabilityProvider> Function(
    String actionId,
    String callerPluginId,
  )?
  providerSource;

  /// 测试注入的提供者调用函数；缺省走插件调度器执行提供者脚本动作。
  final Future<PluginActionResult> Function(
    PluginCapabilityProvider provider,
    Map<String, Object?> params,
  )?
  providerInvoker;

  /// 多个提供者时的选择界面；缺省使用桌面入口注册的全局选择器。
  final BrowserProviderChooser? chooser;

  @override
  String get id => _browserOpenActionId;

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
    final rawTitle = params['title'];
    final inputTitle = rawTitle is String ? rawTitle.trim() : '';
    final title = inputTitle.isEmpty ? uri.host : inputTitle;

    final providers =
        providerSource?.call(_browserOpenActionId, context.pluginId) ??
        _defaultProviderRegistry.providersFor(
          _browserOpenActionId,
          excludePluginId: context.pluginId,
        );
    BrowserRuntimeStatus? builtinStatus;
    if (providers.isNotEmpty) {
      builtinStatus = await runtime.detect();
      final pluginOptions = <BrowserProviderOption>[
        for (final provider in providers)
          BrowserProviderOption(
            id: 'plugin:${provider.pluginId}',
            name: provider.name,
            pluginId: provider.pluginId,
            builtin: false,
          ),
      ];
      final options = <BrowserProviderOption>[
        ...pluginOptions,
        if (builtinStatus.available)
          const BrowserProviderOption(
            id: 'builtin',
            name: '内置浏览器',
            pluginId: '',
            builtin: true,
          ),
      ];
      if (options.isNotEmpty) {
        String? selectedId;
        if (options.length == 1) {
          selectedId = options.single.id;
        } else {
          final activeChooser = chooser ?? BrowserProviderChoice.chooser;
          if (activeChooser == null) {
            return const PluginActionResult.failure(
              '有多个浏览器提供者，但选择界面尚未就绪',
              code: 'provider_choice_unavailable',
            );
          }
          selectedId = await activeChooser.choose(
            callerPluginId: context.pluginId,
            providers: options,
          );
          if (selectedId == null) {
            return const PluginActionResult(
              state: <String, Object?>{'opened': false, 'cancelled': true},
            );
          }
        }
        PluginCapabilityProvider? selectedProvider;
        var selectedBuiltin = false;
        for (final option in options) {
          if (option.id != selectedId) {
            continue;
          }
          selectedBuiltin = option.builtin;
          if (!option.builtin) {
            for (final provider in providers) {
              if (provider.pluginId == option.pluginId) {
                selectedProvider = provider;
                break;
              }
            }
          }
          break;
        }
        if (selectedProvider != null) {
          return _invokeProvider(context, selectedProvider, uri, title);
        }
        if (!selectedBuiltin) {
          return const PluginActionResult.failure(
            '选择的浏览器提供者已不可用',
            code: 'provider_unavailable',
          );
        }
      }
    }
    return _openBuiltin(context, uri, title, builtinStatus);
  }

  Future<PluginActionResult> _invokeProvider(
    PluginInvocationContext context,
    PluginCapabilityProvider provider,
    Uri uri,
    String title,
  ) async {
    final actionParams = <String, Object?>{
      'url': uri.toString(),
      'title': title,
    };
    try {
      final invoker = providerInvoker;
      final result = invoker != null
          ? await invoker(provider, actionParams)
          : await _defaultProviderRegistry.invoke(
              provider,
              _browserOpenActionId,
              actionParams,
              dataDirectory: context.dataDirectory,
              reporter: context.reporter,
              events: context.events,
            );
      if (!result.ok) {
        return result;
      }
      final rawEngine = result.state['engine'];
      final engine = rawEngine is String && rawEngine.trim().isNotEmpty
          ? rawEngine.trim()
          : provider.name;
      final rawOpened = result.state['opened'];
      final rawUrl = result.state['url'];
      final rawTitle = result.state['title'];
      return PluginActionResult(
        state: <String, Object?>{
          'opened': rawOpened is bool ? rawOpened : true,
          'url': rawUrl is String && rawUrl.isNotEmpty
              ? rawUrl
              : uri.toString(),
          'title': rawTitle is String && rawTitle.isNotEmpty ? rawTitle : title,
          'engine': engine,
          'provider': provider.pluginId,
        },
      );
    } catch (error) {
      return PluginActionResult.failure('打开浏览器失败：$error', code: 'open_failed');
    }
  }

  Future<PluginActionResult> _openBuiltin(
    PluginInvocationContext context,
    Uri uri,
    String title,
    BrowserRuntimeStatus? detectedStatus,
  ) async {
    final windowLauncher = launcher ?? BrowserWindowLaunch.launcher;
    if (windowLauncher == null) {
      return const PluginActionResult.failure(
        '内置浏览器窗口尚未就绪',
        code: 'browser_unavailable',
      );
    }
    final status = detectedStatus ?? await runtime.detect();
    if (!status.available) {
      return PluginActionResult(
        ok: false,
        code: 'browser_unavailable',
        message: status.message,
        state: status.toState(),
      );
    }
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
