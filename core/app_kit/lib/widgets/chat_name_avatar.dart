import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import 'chat_avatar_presets.dart';

/// 头像圆圈：像素资源 > 名字首字。
///
/// 聊天成员抽屉、消息气泡与账号资料共用，避免各处各画一套头像。
class NameAvatar extends StatelessWidget {
  const NameAvatar({
    super.key,
    required this.name,
    this.avatar = '',
    this.radius = 16,
  });

  final String name;

  /// 预设头像 id，空串表示用名字首字。
  final String avatar;

  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final asset = chatAvatarAsset(avatar);
    if (asset != null) {
      // 32x32 源图按整数倍放大/缩小：36px 这种 1.125x 会让像素边缘不均匀，
      // 统一吸附到 32 的倍数（32 / 64），配合 nearest 采样保持锐利。
      // 小尺寸（侧栏 24px 这类）允许直接缩到目标尺寸，大尺寸才吸附到 32 的倍数。
      final target = radius * 2;
      final size = target < 32
          ? target
          : ((target / 32).round().clamp(1, 3) * 32).toDouble();
      final label = chatAvatarLabel(avatar);
      return Semantics(
        image: true,
        label: label.isEmpty ? name : label,
        child: ClipOval(
          child: ColoredBox(
            color: scheme.surfaceContainerHighest,
            child: Image.asset(
              asset,
              width: size,
              height: size,
              fit: BoxFit.cover,
              // 像素画不能线性插值，否则 32x32 放大后会糊。
              filterQuality: FilterQuality.none,
              gaplessPlayback: true,
              errorBuilder: (context, error, stackTrace) =>
                  _initialAvatar(context),
            ),
          ),
        ),
      );
    }
    return _initialAvatar(context);
  }

  Widget _initialAvatar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = <Color>[
      scheme.primaryContainer,
      scheme.secondaryContainer,
      scheme.tertiaryContainer,
      scheme.surfaceContainerHighest,
    ];
    final key = name.trim();
    final color = palette[stableChatHash(key) % palette.length];
    final initial = key.isEmpty ? '?' : String.fromCharCode(key.runes.first);
    return CircleAvatar(
      radius: radius,
      backgroundColor: color,
      child: Text(
        initial,
        style: TextStyle(fontSize: AppTextSizes.body, color: scheme.onSurface),
      ),
    );
  }
}
