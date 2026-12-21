import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import 'chat_avatar_presets.dart';
import 'chat_name_avatar.dart';

/// 预设头像选择面板。
///
/// 列出 [kChatAvatarAssets] 里的像素头像，第一项是「默认」——
/// 用名字首字生成头像，也就是不选预设。
class ChatAvatarPicker extends StatelessWidget {
  const ChatAvatarPicker({
    super.key,
    required this.name,
    required this.current,
    required this.onSelected,
  });

  /// 本机当前显示名，用来预览「默认」头像长什么样。
  final String name;

  /// 当前选中的头像 id，空串表示默认头像。
  final String current;

  /// 选中某个头像时回调，传空串表示恢复默认头像。
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '选择头像',
                style: TextStyle(
                  fontSize: AppTextSizes.titleLarge,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '像素头像内置在客户端资源里，不联网、不占上传空间。',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.outline,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                '像素头像',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              GridView.count(
                crossAxisCount: 5,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: AppSpacing.sm,
                crossAxisSpacing: AppSpacing.sm,
                children: [
                  _AvatarOption(
                    label: '默认',
                    selected: current.trim().isEmpty,
                    onTap: () => onSelected(''),
                    child: NameAvatar(name: name, radius: 18),
                  ),
                  for (final preset in kChatAvatarAssets.entries)
                    Tooltip(
                      message: chatAvatarLabel(preset.key),
                      child: _AvatarOption(
                        label: '',
                        selected: preset.key == current.trim(),
                        onTap: () => onSelected(preset.key),
                        child: NameAvatar(
                          name: name,
                          avatar: preset.key,
                          radius: 18,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 选择面板里的一个头像格子。
class _AvatarOption extends StatelessWidget {
  const _AvatarOption({
    required this.label,
    required this.selected,
    required this.onTap,
    required this.child,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadii.md),
      child: Container(
        decoration: BoxDecoration(
          color: selected
              ? scheme.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadii.md),
          border: Border.all(
            color: selected
                ? scheme.primary
                : scheme.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            child,
            if (label.isNotEmpty)
              Text(
                label,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
