import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 表情面板。
///
/// 表情就是普通文本：点了直接插进输入框，服务端照旧按纯文本转发，
/// 不需要额外的协议或消息类型。
class ChatEmojiPanel extends StatelessWidget {
  const ChatEmojiPanel({super.key, required this.onSelected});

  /// 选中某个表情时的回调。
  final ValueChanged<String> onSelected;

  /// 常用表情清单。
  ///
  /// 想加减只改这一处；Windows 上彩色表情的显示效果依赖系统字体，
  /// 若出现方框，把这里的字符换成基础多文种平面内的符号即可。
  static const List<String> kChatEmojis = <String>[
    '😀',
    '😃',
    '😄',
    '😁',
    '😆',
    '😅',
    '🤣',
    '😂',
    '🙂',
    '🙃',
    '😉',
    '😊',
    '😇',
    '🥰',
    '😍',
    '😘',
    '😋',
    '😛',
    '😜',
    '🤪',
    '😝',
    '🤑',
    '🤗',
    '🤨',
    '🤔',
    '🤭',
    '🤫',
    '🤥',
    '😶',
    '😴',
    '😪',
    '🤤',
    '😵',
    '🤯',
    '😱',
    '😰',
    '😡',
    '😭',
    '😩',
    '😤',
    '👍',
    '👎',
    '👌',
    '✌️',
    '🤞',
    '🤟',
    '🤘',
    '👏',
    '🙏',
    '💪',
    '👋',
    '🤝',
    '❤️',
    '💔',
    '💯',
    '🔥',
    '🎉',
    '🎊',
    '🎁',
    '✨',
    '⭐',
    '🌹',
    '🍀',
    '🌈',
  ];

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
            AppSpacing.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '表情',
                style: TextStyle(
                  fontSize: AppTextSizes.titleLarge,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              GridView.count(
                crossAxisCount: 8,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: AppSpacing.xs,
                crossAxisSpacing: AppSpacing.xs,
                children: [
                  for (final emoji in kChatEmojis)
                    InkWell(
                      onTap: () => onSelected(emoji),
                      borderRadius: BorderRadius.circular(AppRadii.md),
                      child: Center(
                        child: Text(
                          emoji,
                          style: const TextStyle(
                            fontSize: AppTextSizes.headline,
                          ),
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
