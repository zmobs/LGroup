import 'package:flutter/material.dart';

import '../models/backup_models.dart';
import 'backup_widgets.dart';
import 'help_tip.dart';
import '../core/design_tokens.dart';

class BackupTwoColumns extends StatelessWidget {
  const BackupTwoColumns({
    super.key,
    required this.first,
    required this.second,
  });

  final Widget first;
  final Widget second;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 680) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [first, const SizedBox(height: 16), second],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: first),
            const SizedBox(width: 16),
            Expanded(child: second),
          ],
        );
      },
    );
  }
}

/// 备份页「备份说明」完整条目，供页头 ? 弹窗使用。
const backupHelpNotes = [
  HelpNote(
    icon: Icons.tune_rounded,
    text: '百度网盘和本地目录是并列的备份位置，可以全部启用，也可以只启用其中一个。每次「立即备份」会依次写入所有已启用且可用的位置，某个位置失败不会影响其他位置。',
  ),
  HelpNote(
    icon: Icons.folder_rounded,
    text: '本地目录适合放在另一块硬盘或移动硬盘上：它保存的是与云端相同的加密备份，可以直接抵御单块硬盘损坏，但不能抵御整机丢失或勒索软件，建议同时保留异地副本。',
  ),
  HelpNote(
    icon: Icons.lock_rounded,
    text: '写入任何位置前，日记和日记附件都会先在本地加密：密钥由主密码和日期共同派生（PBKDF2 + HKDF + AES-256-GCM），备份目录中没有明文，也不会保存主密码。',
  ),
  HelpNote(
    icon: Icons.password_rounded,
    text: '密码库本身就是 SQLCipher 加密文件，原样写入各个备份位置；备份配置和授权令牌不会写入其中。',
  ),
  HelpNote(
    icon: Icons.sync_rounded,
    text: '备份是手动触发的镜像同步：只写入变化的文件，本地删除的文件会移动到对应位置的回收站。',
  ),
  HelpNote(
    icon: Icons.restore_from_trash_rounded,
    text: '每个备份位置都有自己的回收站，保留最近删除的 30 个文件，密码库单独保留 2 份，可以在「备份」页顶部的「回收站」中恢复或彻底删除。',
  ),
  HelpNote(
    icon: Icons.folder_off_outlined,
    text: '工程目录中的文件、最近工程记录、网络 IP 记录和应用设置都不会写入备份位置；网址收藏已单独存放在数据目录并纳入备份。',
  ),
  HelpNote(
    icon: Icons.restore_page_rounded,
    text: '本地数据目录为空时，可以在启动页选择「从云端恢复」或「从本地备份目录恢复」，使用主密码把整份数据下载并解密到新目录。',
  ),
];

class BackupBaiduDetailsCard extends StatelessWidget {
  const BackupBaiduDetailsCard({
    super.key,
    required this.config,
    required this.hasBuiltInProvider,
    required this.remoteDisplayPath,
    required this.appKeyController,
    required this.appSecretController,
    required this.appNameController,
    required this.obscureSecret,
    required this.busy,
    required this.saving,
    required this.onToggleSecret,
    required this.onSave,
  });

  final BackupConfig config;
  final bool hasBuiltInProvider;
  final String remoteDisplayPath;
  final TextEditingController appKeyController;
  final TextEditingController appSecretController;
  final TextEditingController appNameController;
  final bool obscureSecret;
  final bool busy;
  final bool saving;
  final VoidCallback onToggleSecret;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasBuiltInProvider) ...[
            BackupInfoRow(
              icon: Icons.apps_rounded,
              label: '应用名',
              value: config.appName,
            ),
            const SizedBox(height: 11),
            BackupInfoRow(
              icon: Icons.folder_outlined,
              label: '远端目录',
              value: remoteDisplayPath,
            ),
            const SizedBox(height: 14),
            const BackupNoteLine(
              icon: Icons.description_outlined,
              text: '应用信息来自安装目录下的 config/backup_providers.json，无需手动填写。',
            ),
          ] else ...[
            BackupTwoColumns(
              first: BackupLabeledField(
                label: 'AppKey',
                child: TextField(
                  controller: appKeyController,
                  enabled: !busy,
                  style: const TextStyle(fontSize: AppTextSizes.bodyLarge),
                  decoration: const InputDecoration(
                    hintText: '百度应用 AppKey',
                    prefixIcon: Icon(Icons.vpn_key_outlined, size: 18),
                  ),
                ),
              ),
              second: BackupLabeledField(
                label: 'SecretKey',
                child: TextField(
                  controller: appSecretController,
                  enabled: !busy,
                  obscureText: obscureSecret,
                  enableSuggestions: false,
                  autocorrect: false,
                  style: const TextStyle(fontSize: AppTextSizes.bodyLarge),
                  decoration: InputDecoration(
                    hintText: '百度应用 SecretKey',
                    prefixIcon: const Icon(
                      Icons.lock_outline_rounded,
                      size: 18,
                    ),
                    suffixIcon: IconButton(
                      tooltip: obscureSecret ? '显示密钥' : '隐藏密钥',
                      onPressed: onToggleSecret,
                      icon: Icon(
                        obscureSecret
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            BackupLabeledField(
              label: '应用名',
              child: TextField(
                controller: appNameController,
                enabled: !busy,
                style: const TextStyle(fontSize: AppTextSizes.bodyLarge),
                decoration: const InputDecoration(
                  hintText: '与百度控制台中的应用名称一致',
                  prefixIcon: Icon(Icons.apps_rounded, size: 18),
                ),
              ),
            ),
            const SizedBox(height: 14),
            const BackupNoteLine(
              icon: Icons.info_outline_rounded,
              text: '使用百度 OOB 授权，无需配置回调地址或公网服务器。',
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                if (config.isBaiduConnected)
                  Expanded(
                    child: Text(
                      '修改应用信息会断开当前授权，需要重新连接。',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  )
                else
                  const Spacer(),
                HelpTip(
                  tooltip: '查看授权与应用名说明',
                  onTap: () => showHelpNotesDialog(
                    context,
                    title: '百度网盘授权说明',
                    titleIcon: Icons.info_outline_rounded,
                    notes: const [
                      HelpNote(
                        icon: Icons.login_rounded,
                        text: '连接时会打开百度授权页，授权后把页面显示的授权码粘贴回应用，不需要配置回调地址或公网服务器。',
                      ),
                      HelpNote(
                        icon: Icons.apps_rounded,
                        text: '应用名会作为网盘目录名，修改应用名后需要重新同步。',
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: busy ? null : onSave,
                  child: Text(saving ? '保存中…' : '保存配置'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
