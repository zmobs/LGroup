import 'package:flutter/material.dart';

import '../../core/app_confirm.dart';
import '../../services/components/browser_window_service.dart';

/// 默认的浏览器提供者选择界面：从根导航器弹出一个列表让用户选择。
final class InAppBrowserProviderChooser implements BrowserProviderChooser {
  InAppBrowserProviderChooser();

  @override
  Future<String?> choose({
    required String callerPluginId,
    required List<BrowserProviderOption> providers,
  }) async {
    final context = appNavigatorKey.currentContext;
    if (context == null || !context.mounted) {
      return null;
    }
    return showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('选择浏览器'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final option in providers)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      option.builtin
                          ? Icons.open_in_browser_outlined
                          : Icons.extension_outlined,
                    ),
                    title: Text(option.name),
                    subtitle: Text(
                      option.builtin ? '系统 WebView' : '插件 · ${option.pluginId}',
                    ),
                    onTap: () => Navigator.of(dialogContext).pop(option.id),
                  ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
  }
}
