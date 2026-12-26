import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../core/app_confirm.dart';
import '../../core/app_feedback.dart';
import '../../core/design_tokens.dart';
import '../../services/components/browser_url_policy.dart';
import '../../services/components/browser_window_service.dart';

/// 内置浏览器窗口的默认启动器：用根导航器压入一个全屏浏览器页面。
final class InAppBrowserWindowLauncher implements BrowserWindowLauncher {
  InAppBrowserWindowLauncher();

  final Map<String, _OpenBrowserWindow> _windows =
      <String, _OpenBrowserWindow>{};

  @override
  Future<void> open(BrowserSessionSpec spec) async {
    final navigator = appNavigatorKey.currentState;
    if (navigator == null) {
      throw StateError('界面尚未就绪，无法打开内置浏览器');
    }
    final previous = _windows.remove(spec.pluginId);
    previous?.close();
    final route = MaterialPageRoute<void>(
      settings: RouteSettings(name: 'browser/${spec.pluginId}'),
      builder: (context) => BrowserWindowPage(spec: spec),
    );
    final handle = _OpenBrowserWindow(
      pluginId: spec.pluginId,
      route: route,
      navigator: navigator,
    );
    _windows[spec.pluginId] = handle;
    unawaited(
      navigator.push(route).whenComplete(() {
        if (identical(_windows[spec.pluginId], handle)) {
          _windows.remove(spec.pluginId);
        }
      }),
    );
  }

  @override
  Future<bool> close(String pluginId) async {
    final handle = _windows.remove(pluginId);
    if (handle == null) {
      return false;
    }
    handle.close();
    return true;
  }
}

final class _OpenBrowserWindow {
  _OpenBrowserWindow({
    required this.pluginId,
    required this.route,
    required this.navigator,
  });

  final String pluginId;
  final MaterialPageRoute<void> route;
  final NavigatorState navigator;

  void close() {
    if (route.isActive) {
      navigator.removeRoute(route);
    }
  }
}

/// 全屏内置浏览器页面：基于系统 WebView（Windows WebView2 / macOS WKWebView）。
class BrowserWindowPage extends StatefulWidget {
  const BrowserWindowPage({super.key, required this.spec});

  final BrowserSessionSpec spec;

  @override
  State<BrowserWindowPage> createState() => _BrowserWindowPageState();
}

class _BrowserWindowPageState extends State<BrowserWindowPage> {
  final TextEditingController _addressController = TextEditingController();

  WebViewEnvironment? _environment;
  InAppWebViewController? _controller;
  String _title = '';
  String _currentUrl = '';
  bool _environmentReady = false;
  String? _environmentError;
  String? _pageError;
  bool _loading = false;
  bool _canGoBack = false;
  bool _canGoForward = false;

  @override
  void initState() {
    super.initState();
    _title = widget.spec.title;
    _currentUrl = widget.spec.url.toString();
    _addressController.text = _currentUrl;
    unawaited(_prepareEnvironment());
  }

  Future<void> _prepareEnvironment() async {
    final runtime = widget.spec.runtime;
    if (!runtime.available) {
      setState(() {
        _environmentError = runtime.message;
      });
      return;
    }
    if (runtime.platform != 'windows' ||
        widget.spec.profileDirectory.trim().isEmpty) {
      setState(() {
        _environmentReady = true;
      });
      return;
    }
    try {
      final environment = await WebViewEnvironment.create(
        settings: WebViewEnvironmentSettings(
          userDataFolder: widget.spec.profileDirectory,
        ),
      );
      if (!mounted) {
        unawaited(environment.dispose());
        return;
      }
      setState(() {
        _environment = environment;
        _environmentReady = true;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _environmentError = '初始化 WebView2 失败：$error';
      });
    }
  }

  @override
  void dispose() {
    _addressController.dispose();
    final environment = _environment;
    if (environment != null) {
      unawaited(environment.dispose());
    }
    super.dispose();
  }

  bool get _isIncognito => widget.spec.runtime.platform == 'macos';

  void _loadAddress(String raw) {
    final uri = BrowserUrlPolicy.normalize(raw);
    if (uri == null) {
      context.showAppError('请输入合法的 http/https 地址');
      return;
    }
    final controller = _controller;
    if (controller == null) {
      return;
    }
    setState(() {
      _pageError = null;
    });
    unawaited(
      controller.loadUrl(urlRequest: URLRequest(url: WebUri(uri.toString()))),
    );
  }

  Future<NavigationActionPolicy?> _shouldOverrideUrlLoading(
    InAppWebViewController controller,
    NavigationAction action,
  ) async {
    if (!BrowserUrlPolicy.allowsNavigation(action.request.url)) {
      return NavigationActionPolicy.CANCEL;
    }
    return NavigationActionPolicy.ALLOW;
  }

  Future<bool?> _onCreateWindow(
    InAppWebViewController controller,
    CreateWindowAction action,
  ) async {
    return false;
  }

  Future<PermissionResponse?> _onPermissionRequest(
    InAppWebViewController controller,
    PermissionRequest request,
  ) async {
    return PermissionResponse(action: PermissionResponseAction.DENY);
  }

  void _syncAddress(String? url) {
    final text = url ?? _currentUrl;
    _currentUrl = text;
    if (_addressController.text != text) {
      _addressController.text = text;
    }
  }

  Future<void> _syncNavigation() async {
    final controller = _controller;
    if (controller == null) {
      return;
    }
    final canBack = await controller.canGoBack();
    final canForward = await controller.canGoForward();
    if (!mounted) {
      return;
    }
    setState(() {
      _canGoBack = canBack;
      _canGoForward = canForward;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        titleSpacing: AppSpacing.sm,
        title: Text(
          _title.isEmpty ? widget.spec.url.host : _title,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[
          IconButton(
            tooltip: '关闭浏览器',
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          _buildToolbar(scheme),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(child: _buildContent(scheme)),
        ],
      ),
    );
  }

  Widget _buildToolbar(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        border: Border(
          bottom: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
      ),
      child: Row(
        children: <Widget>[
          IconButton(
            tooltip: '后退',
            visualDensity: VisualDensity.compact,
            onPressed: _canGoBack
                ? () => unawaited(_controller?.goBack())
                : null,
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
          ),
          IconButton(
            tooltip: '前进',
            visualDensity: VisualDensity.compact,
            onPressed: _canGoForward
                ? () => unawaited(_controller?.goForward())
                : null,
            icon: const Icon(Icons.arrow_forward_rounded, size: 18),
          ),
          IconButton(
            tooltip: '刷新',
            visualDensity: VisualDensity.compact,
            onPressed: _controller != null
                ? () => unawaited(_controller?.reload())
                : null,
            icon: const Icon(Icons.refresh_rounded, size: 18),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: TextField(
              controller: _addressController,
              textInputAction: TextInputAction.go,
              style: TextStyle(fontSize: AppTextSizes.small),
              decoration: InputDecoration(
                isDense: true,
                hintText: '输入 http/https 地址',
                filled: true,
                fillColor: scheme.surface,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                  borderSide: BorderSide(color: scheme.outlineVariant),
                ),
              ),
              onSubmitted: _loadAddress,
            ),
          ),
          IconButton(
            tooltip: '前往',
            visualDensity: VisualDensity.compact,
            onPressed: () => _loadAddress(_addressController.text),
            icon: const Icon(Icons.arrow_circle_right_outlined, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _buildContent(ColorScheme scheme) {
    final environmentError = _environmentError;
    if (environmentError != null) {
      return _buildErrorView(scheme, environmentError);
    }
    if (!_environmentReady) {
      return const Center(child: CircularProgressIndicator());
    }
    final pageError = _pageError;
    if (pageError != null && pageError.trim().isNotEmpty) {
      return _buildErrorView(scheme, pageError);
    }
    return InAppWebView(
      webViewEnvironment: _environment,
      initialUrlRequest: URLRequest(url: WebUri(widget.spec.url.toString())),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        javaScriptCanOpenWindowsAutomatically: false,
        useShouldOverrideUrlLoading: true,
        allowFileAccess: false,
        allowContentAccess: false,
        allowFileAccessFromFileURLs: false,
        supportZoom: true,
        horizontalScrollBarEnabled: false,
        incognito: _isIncognito,
      ),
      shouldOverrideUrlLoading: _shouldOverrideUrlLoading,
      onCreateWindow: _onCreateWindow,
      onPermissionRequest: _onPermissionRequest,
      onWebViewCreated: (controller) {
        _controller = controller;
      },
      onTitleChanged: (controller, title) {
        final next = title?.trim() ?? '';
        if (next.isEmpty || next == _title || !mounted) {
          return;
        }
        setState(() {
          _title = next;
        });
      },
      onLoadStart: (controller, url) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loading = true;
          _pageError = null;
          _syncAddress(url?.toString());
        });
      },
      onLoadStop: (controller, url) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loading = false;
          _syncAddress(url?.toString());
        });
        unawaited(_syncNavigation());
      },
      onUpdateVisitedHistory: (controller, url, isReload) {
        if (!mounted) {
          return;
        }
        setState(() {
          _syncAddress(url?.toString());
        });
        unawaited(_syncNavigation());
      },
      onReceivedError: (controller, request, error) {
        if (request.isForMainFrame != true || !mounted) {
          return;
        }
        setState(() {
          _loading = false;
          _pageError = error.description;
        });
      },
    );
  }

  Widget _buildErrorView(ColorScheme scheme, String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.warning_amber_rounded, size: 36, color: scheme.error),
            const SizedBox(height: AppSpacing.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            FilledButton.tonal(
              onPressed: () {
                setState(() {
                  _pageError = null;
                });
                final controller = _controller;
                if (controller != null) {
                  unawaited(controller.reload());
                } else {
                  _loadAddress(_addressController.text);
                }
              },
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}
