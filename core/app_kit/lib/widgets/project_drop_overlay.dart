import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../core/workspace_layout.dart';
import '../services/project_file_service.dart';
import 'workspace_scope.dart';

/// 白名单外的文件探测结果。
enum UnknownFileOpenResult {
  /// 内容像文本，用户同意以文本打开（可能还记住了该扩展名）。
  openAsText,

  /// 内容不像文本，调用方应保留原有的"问大模型"兜底。
  notText,

  /// 内容像文本但用户取消，调用方无需再提示。
  cancelled,
}

/// 扩展名未知时询问用户是否以文本打开。
///
/// 先读取文件头判断内容是否像文本，只对文本弹出询问，避免把二进制文件
/// 当文本打开产生乱码。用户勾选"默认"后扩展名会被记住，以后同类文件
/// 直接以文本打开；没勾选时只放行当前这个文件，因为工作区标签是按扩展名
/// 判断能否编辑的，不记下这次确认，标签会立刻退回"不是支持的文本格式"。
Future<UnknownFileOpenResult> promptOpenUnknownAsText(
  BuildContext context,
  String path,
) async {
  final extension = p.extension(path).toLowerCase();
  if (!await ProjectFileService.looksLikeText(path)) {
    return UnknownFileOpenResult.notText;
  }
  if (!context.mounted) {
    return UnknownFileOpenResult.cancelled;
  }

  var remember = false;
  final accepted = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: const Text('无法识别的文件类型'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${p.basename(path)}（$extension）不在已知文件类型列表中，'
              '但内容看起来是文本。\n\n是否以文本方式打开？',
            ),
            const SizedBox(height: 8),
            StatefulBuilder(
              builder: (context, setState) {
                return CheckboxListTile(
                  value: remember,
                  onChanged: (value) =>
                      setState(() => remember = value ?? false),
                  title: Text('默认以文本打开此类文件（$extension）'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                );
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('以文本打开'),
          ),
        ],
      );
    },
  );
  if (accepted != true) {
    return UnknownFileOpenResult.cancelled;
  }
  // 无论是否勾选"默认"，都要让本次打开真正生效；勾选时再额外记住扩展名。
  ProjectFileService.acceptTextFile(path);
  if (remember) {
    await ProjectFileService.addCustomTextExtension(extension);
  }
  return UnknownFileOpenResult.openAsText;
}

/// 打开文件对话框：输入路径或浏览选择，随后在工作区里开一个标签。
///
/// 返回真正打开的文件路径；取消或失败返回 null，供调用方决定是否跳转分区。
Future<String?> openFileViewer(
  BuildContext context, {
  WorkspaceController? controller,
}) async {
  final workspace = controller ?? WorkspaceScope.maybeOf(context);
  final textController = TextEditingController();
  String? selectedPath;
  try {
    final path = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: const Text('打开文件'),
              content: SizedBox(
                width: 480,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '输入文件路径，支持文本与图片文件；其他文件会探测内容，'
                      '像文本时询问是否以文本打开。\n'
                      '文本：${ProjectFileService.supportedTextExtensions.take(12).join(' ')} …\n'
                      '图片：${ProjectFileService.supportedImageExtensions.join(' ')}',
                      style: const TextStyle(fontSize: AppTextSizes.body),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: textController,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: '文件路径',
                        hintText: r'C:\path\to\file.txt',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (value) {
                        Navigator.of(dialogContext).pop(value.trim());
                      },
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () async {
                          try {
                            final result = await FilePicker.platform.pickFiles(
                              dialogTitle: '选择文件',
                            );
                            final picked = result?.files.single.path;
                            if (picked != null) {
                              textController.text = picked;
                              setState(() {});
                            }
                          } catch (error, stackTrace) {
                            AppLogger.instance.error(
                              'Projects',
                              '打开文件选择器失败',
                              error: error,
                              stackTrace: stackTrace,
                            );
                            if (context.mounted) {
                              context.showAppError('打开文件选择器失败：$error');
                            }
                          }
                        },
                        icon: const Icon(Icons.folder_open_outlined, size: 16),
                        label: const Text('浏览...'),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () =>
                      Navigator.of(dialogContext)
                          .pop(textController.text.trim()),
                  child: const Text('打开'),
                ),
              ],
            );
          },
        );
      },
    );
    selectedPath = path;
  } finally {
    textController.dispose();
  }

  if (selectedPath == null || selectedPath.isEmpty || !context.mounted) {
    return null;
  }

  return openFileAtPath(context, selectedPath, controller: workspace);
}

/// 把文件在工作区里开成标签，返回打开的路径（失败返回 null）。
Future<String?> openFileAtPath(
  BuildContext context,
  String path, {
  WorkspaceController? controller,
}) async {
  final workspace = controller ?? WorkspaceScope.maybeOf(context);
  final trimmed = path.trim();
  if (trimmed.isEmpty) {
    if (context.mounted) {
      context.showAppError('未选中文件路径');
    }
    return null;
  }
  if (!File(trimmed).existsSync()) {
    if (context.mounted) {
      context.showAppError('文件不存在：$trimmed');
    }
    return null;
  }
  if (!ProjectFileService.isSupportedFile(trimmed)) {
    final result = await promptOpenUnknownAsText(context, trimmed);
    if (!context.mounted) {
      return null;
    }
    if (result != UnknownFileOpenResult.openAsText) {
      if (result == UnknownFileOpenResult.notText) {
        context.showAppError('该文件格式暂不支持打开');
      }
      return null;
    }
  }
  if (workspace == null) {
    if (context.mounted) {
      context.showAppError('当前页面无法打开文件');
    }
    return null;
  }
  workspace.openFile(trimmed);
  return trimmed;
}

class ProjectDropOverlay extends StatelessWidget {
  const ProjectDropOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: Container(
        color: scheme.primary.withValues(alpha: 0.08),
        alignment: Alignment.center,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 26),
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: scheme.primary.withValues(alpha: 0.45),
              width: 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: scheme.shadow.withValues(alpha: 0.12),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.file_open_outlined, size: 34, color: scheme.primary),
              const SizedBox(height: 12),
              Text(
                '松开以打开文件',
                style: TextStyle(
                  fontSize: AppTextSizes.titleLarge,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '文本文件直接打开，未知类型会询问是否以文本打开或问大模型',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
