import 'dart:async';

import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/vault_basis.dart';
import '../services/vault/vault_folder_service.dart';
import 'vault_folder_import.dart';
import 'vault_folder_tile.dart';

/// 「文件夹凭据」管理区。
///
/// 保险箱页与「数据与安全」弹窗共用这一份实现，行为完全一致：添加、打开工作
/// 目录、复制稳定路径；「恢复上一版」与「移除」属于低频/破坏性操作，收进右侧
/// 「更多」菜单，避免与常用按钮抢位置。恢复项只在确有上一版时出现。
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
          '解锁期间这些文件夹会以明文出现在工作目录，供外部软件直接读写；'
          '锁定后自动删除工作目录并保留本地密文。'
          '「复制路径」给出 by-name 下的稳定入口，可直接交给 agent，重新导入也不用改。',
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
