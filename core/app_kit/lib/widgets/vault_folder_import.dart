import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../models/vault_folder.dart';
import '../services/vault/vault_folder_service.dart';
import 'vault_name_dialog.dart';

/// 导入一个托管文件夹的完整流程：选目录 → 起名 → 导入。
///
/// 「起名」这一步是刻意加的：显示名是给人看的别名，与它托管的目录没有必然
/// 关系，用户可以起一个与目录名完全不同的名字。目录名只是默认建议值。
///
/// 导入成功返回新建的文件夹凭据，取消或失败返回 null（失败时已在界面上提示）。
Future<VaultFolder?> pickAndImportVaultFolder(
  BuildContext context,
  VaultFolderService service,
) async {
  String? picked;
  try {
    picked = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择要托管的文件夹',
    );
  } catch (error, stackTrace) {
    AppLogger.instance.error(
      'Vault',
      '打开托管文件夹选择器失败',
      error: error,
      stackTrace: stackTrace,
    );
    if (context.mounted) {
      context.showAppError('打开目录选择器失败：$error');
    }
    return null;
  }
  if (!context.mounted || picked == null || picked.trim().isEmpty) {
    return null;
  }

  final suggested = _suggestedName(picked);
  final name = await VaultNameDialog.show(
    context,
    title: '为文件夹凭据起名',
    initialName: suggested,
    helper: '名称是显示用的别名，与文件夹目录名无关，之后可以随时改。',
    confirmLabel: '导入',
  );
  if (!context.mounted || name == null) {
    return null;
  }
  final trimmed = name.trim();

  try {
    final folder = await service.importDirectory(picked, name: trimmed);
    if (context.mounted) {
      context.showAppMessage('已导入文件夹凭据（保持加密，需要时再进入明文阶段）');
    }
    return folder;
  } catch (error, stackTrace) {
    AppLogger.instance.error(
      'Vault',
      '导入文件夹凭据失败',
      error: error,
      stackTrace: stackTrace,
    );
    if (context.mounted) {
      context.showAppError('导入文件夹凭据失败：$error');
    }
    return null;
  }
}

/// 用目录名做默认建议值。取不到就退回通用名字。
String _suggestedName(String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) {
    return '托管文件夹';
  }
  final normalized = trimmed.replaceAll('\\', '/');
  final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) {
    return '托管文件夹';
  }
  return segments.last;
}
