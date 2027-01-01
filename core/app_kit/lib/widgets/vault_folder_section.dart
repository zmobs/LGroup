import 'dart:async';

import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/vault_basis.dart';
import '../services/vault/vault_folder_service.dart';
import 'vault_folder_import.dart';
import 'vault_folder_tile.dart';

/// 「文件夹凭据」管理区。
///
/// 保险箱页与「数据与安全」弹窗共用这一份实现，行为完全一致：添加、按需
/// 进入明文阶段（倒计时结束自动加密）。
///
/// 不提供手动「立即同步」：改动由轮询自动提交，备份前会自动刷盘，锁定/退出
/// 也会强制提交一次，所以没有需要用户按的同步开关。
/// `AGENTS.md` / `SKILL.md` 由挂载流程自动生成，同样不设手动刷新入口。
class VaultFolderSection extends StatefulWidget {
  const VaultFolderSection({super.key, required this.service});

  final VaultFolderService service;

  @override
  State<VaultFolderSection> createState() => _VaultFolderSectionState();
}

class _VaultFolderSectionState extends State<VaultFolderSection> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_onServiceChanged);
  }

  @override
  void didUpdateWidget(VaultFolderSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service)) {
      oldWidget.service.removeListener(_onServiceChanged);
      widget.service.addListener(_onServiceChanged);
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _addFolder() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await pickAndImportVaultFolder(context, widget.service);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final folders = widget.service.folders;
    final title = vaultBasisDescriptor(VaultBasisKind.folder).title;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: _busy ? null : () => unawaited(_addFolder()),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('添加'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '文件夹凭据默认只以密文保存，保险箱解锁时不会解密出明文。'
          '点「进入明文」后才会生成工作目录并开始倒计时（默认 60 分钟），'
          '倒计时结束、点「立即加密」或锁箱后自动删除明文目录并保留本地密文。'
          '明文阶段「复制路径」给出 by-name 下的稳定入口，可直接交给 agent，重新导入也不用改。',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            height: 1.5,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
          ),
        ),
        const SizedBox(height: 8),
        if (folders.isEmpty)
          Text(
            '还没有文件夹凭据。',
            style: TextStyle(
              fontSize: AppTextSizes.body,
              color: scheme.onSurfaceVariant,
            ),
          )
        else
          for (final folder in folders) ...[
            VaultFolderTile(service: widget.service, folder: folder),
            const SizedBox(height: 8),
          ],
      ],
    );
  }
}
