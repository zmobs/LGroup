import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/chat_models.dart';
import 'chat_name_avatar.dart';

/// 聊天室成员抽屉：只负责「谁在这个房间里」和「我的资料」。
///
/// 设备与机器人（名额、配对码、能力、审批模式、派发）在聊天页顶栏的
/// 「终端与机器人」里，两个入口不交叉：这里不列机器人，也不提供设备操作。
class ChatMemberSheet extends StatelessWidget {
  const ChatMemberSheet({
    super.key,
    required this.selfId,
    required this.selfName,
    required this.selfAvatar,
    required this.members,
    required this.onRename,
    required this.onPickAvatar,
    this.nameManagedBySlot = false,
    this.canRename = true,
  });

  /// 本机终端 id，用来标出列表里的「我」。
  final String selfId;

  /// 本机当前在聊天中的显示名。
  final String selfName;

  /// 本机当前在聊天中的头像 id。
  final String selfAvatar;

  /// 房间里的成员（含自己）。
  final List<ChatMember> members;

  /// 点「修改」时的回调。
  final VoidCallback onRename;

  /// 点自己的头像时的回调。
  final VoidCallback onPickAvatar;

  /// 名称是否由设备名额决定：是的话提示来源，并说明修改会打开名额编辑器。
  final bool nameManagedBySlot;

  /// 能不能在这里改名：旧服务端（没有名额）时才允许，名额化的名字由主终端管。
  final bool canRename;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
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
            _SelfNameCard(
              name: selfName,
              avatar: selfAvatar,
              managedBySlot: nameManagedBySlot,
              canRename: canRename,
              onRename: onRename,
              onPickAvatar: onPickAvatar,
            ),
            const SizedBox(height: AppSpacing.lg),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '在线终端',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    if (members.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.md,
                        ),
                        child: Text(
                          '暂无在线终端',
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    else
                      for (final member in members)
                        _MemberRow(
                          name: member.name,
                          avatar: member.avatar,
                          isSelf: member.id == selfId,
                        ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 抽屉顶部的「我的显示名称」卡片。
class _SelfNameCard extends StatelessWidget {
  const _SelfNameCard({
    required this.name,
    required this.avatar,
    required this.managedBySlot,
    required this.canRename,
    required this.onRename,
    required this.onPickAvatar,
  });

  final String name;
  final String avatar;
  final bool managedBySlot;
  final bool canRename;
  final VoidCallback onRename;
  final VoidCallback onPickAvatar;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          _AvatarButton(name: name, avatar: avatar, onTap: onPickAvatar),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '我的终端名称',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.title,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                if (managedBySlot)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '名称由设备实例决定',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.outline,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          if (canRename)
            OutlinedButton(onPressed: onRename, child: const Text('修改')),
        ],
      ),
    );
  }
}

/// 成员列表里的一行。
class _MemberRow extends StatelessWidget {
  const _MemberRow({
    required this.name,
    required this.avatar,
    required this.isSelf,
  });

  final String name;
  final String avatar;
  final bool isSelf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Row(
        children: [
          NameAvatar(name: name, avatar: avatar),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              name,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.bodyLarge,
                color: scheme.onSurface,
              ),
            ),
          ),
          if (isSelf)
            Text(
              '（我）',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

/// 头像圆圈：选了预设头像就画图标，没选就用名字首字。
///
/// 见 [NameAvatar]（`chat_name_avatar.dart`）。
class _AvatarButton extends StatelessWidget {
  const _AvatarButton({
    required this.name,
    required this.avatar,
    required this.onTap,
  });

  final String name;
  final String avatar;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: '更换头像',
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            NameAvatar(name: name, avatar: avatar, radius: 22),
            Positioned(
              right: -3,
              bottom: -3,
              child: Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: scheme.primary,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.edit_rounded,
                  size: 10,
                  color: scheme.onPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
