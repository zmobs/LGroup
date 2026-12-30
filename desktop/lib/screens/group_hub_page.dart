import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';

import 'group_posts_page.dart';
import 'user_rooms_page.dart';

/// 来组团：用户聊天室与组团信息合并后的统一入口。
///
/// 两个页签共享同一个账号会话与登录门禁：聊天室看已加入 / 可加入的共享房间，
/// 组团信息发布拼团公告，满员后自动建群并回落到聊天室列表。
class GroupHubPage extends StatefulWidget {
  const GroupHubPage({
    super.key,
    required this.controller,
    this.isActive = true,
    this.serverUrl = '',
    this.onGoToAccount,
  });

  final AccountController controller;
  final bool isActive;
  final String serverUrl;
  final VoidCallback? onGoToAccount;

  @override
  State<GroupHubPage> createState() => _GroupHubPageState();
}

enum _GroupHubTab { rooms, posts }

class _GroupHubPageState extends State<GroupHubPage> {
  _GroupHubTab _tab = _GroupHubTab.rooms;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.xxl,
            AppSpacing.page,
            0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              ListenableBuilder(
                listenable: widget.controller.sharedRoom,
                builder: (context, _) {
                  final connection = widget.controller.sharedRoom;
                  final status = !connection.hasActiveRoom
                      ? ''
                      : connection.isConnected
                      ? ' · 聊天室已连接'
                      : ' · 聊天室连接中…';
                  return PageHeader(
                    title: '来组团',
                    subtitle: '共享聊天室与组团信息 · 凑齐人数后自动建群$status',
                  );
                },
              ),
              const SizedBox(height: AppSpacing.md),
              Align(
                alignment: Alignment.centerLeft,
                child: ListenableBuilder(
                  listenable: widget.controller,
                  builder: (context, _) {
                    final unread = widget.controller.data.rooms
                        .where((room) => room.joined)
                        .fold<int>(0, (sum, room) => sum + room.unread);
                    return SegmentedButton<_GroupHubTab>(
                      segments: <ButtonSegment<_GroupHubTab>>[
                        ButtonSegment<_GroupHubTab>(
                          value: _GroupHubTab.rooms,
                          icon: const Icon(Icons.forum_outlined, size: 16),
                          label: Text(unread > 0 ? '聊天室 ($unread)' : '聊天室'),
                        ),
                        const ButtonSegment<_GroupHubTab>(
                          value: _GroupHubTab.posts,
                          icon: Icon(Icons.groups_outlined, size: 16),
                          label: Text('组团信息'),
                        ),
                      ],
                      selected: <_GroupHubTab>{_tab},
                      showSelectedIcon: false,
                      onSelectionChanged: (selection) {
                        if (selection.isNotEmpty) {
                          setState(() => _tab = selection.first);
                        }
                      },
                      style: ButtonStyle(
                        textStyle: WidgetStatePropertyAll(
                          TextStyle(fontSize: AppTextSizes.body),
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: IndexedStack(
            index: _tab.index,
            children: <Widget>[
              UserRoomsPage(
                controller: widget.controller,
                isActive: widget.isActive && _tab == _GroupHubTab.rooms,
                serverUrl: widget.serverUrl,
                onGoToAccount: widget.onGoToAccount,
                embedded: true,
              ),
              GroupPostsPage(
                controller: widget.controller,
                isActive: widget.isActive && _tab == _GroupHubTab.posts,
                onGoToAccount: widget.onGoToAccount,
                embedded: true,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
