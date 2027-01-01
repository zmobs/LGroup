import 'package:flutter/material.dart';

import '../services/file_open_registry.dart';

/// 展示该文件可用的打开实现器，让用户选择非默认方式；取消返回 null。
Future<FileOpenHandler?> showFileOpenHandlerPicker(
  BuildContext context,
  List<FileOpenHandler> handlers,
) {
  return showDialog<FileOpenHandler>(
    context: context,
    builder: (dialogContext) => SimpleDialog(
      title: const Text('选择打开方式'),
      children: [
        for (final handler in handlers)
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialogContext).pop(handler),
            child: Row(
              children: [
                Icon(switch (handler.origin) {
                  FileOpenOrigin.builtIn => Icons.description_outlined,
                  FileOpenOrigin.plugin => Icons.extension_outlined,
                  FileOpenOrigin.system => Icons.launch_outlined,
                }, size: 18),
                const SizedBox(width: 8),
                Expanded(child: Text(handler.label)),
              ],
            ),
          ),
      ],
    ),
  );
}
