import 'package:flutter/material.dart';

import '../../core/app_confirm.dart';
import '../../services/components/media_provider_service.dart';

/// 默认的媒体提供者选择界面：从根导航器弹出一个列表让用户选择。
final class InAppMediaProviderChooser implements MediaProviderChooser {
  InAppMediaProviderChooser();

  @override
  Future<String?> choose({
    required String actionId,
    required String callerPluginId,
    required List<MediaProviderOption> providers,
  }) async {
    final context = appNavigatorKey.currentContext;
    if (context == null || !context.mounted) {
      return null;
    }
    return showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('选择媒体提供者'),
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
                          ? Icons.movie_filter_outlined
                          : Icons.extension_outlined,
                    ),
                    title: Text(option.name),
                    subtitle: Text(
                      option.builtin
                          ? '宿主可选组件 · ffmpeg'
                          : '插件 · ${option.pluginId}',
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
