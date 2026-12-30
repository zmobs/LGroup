import 'dart:async';

import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/account_service.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';

/// 组团信息：跨用户的组队/拼团公告。
///
/// 发布按「1 积分 = 1 天」扣费、报名扣 1 积分，二者都不退。签到每天 +1 分。
/// 规则见 doc/credits-and-group-posts-adr.md。未登录时显示登录引导，
/// 由主壳打开账号对话框（与用户聊天室同一约定）。
class GroupPostsPage extends StatefulWidget {
  const GroupPostsPage({
    super.key,
    required this.controller,
    this.isActive = true,
    this.onGoToAccount,
    this.embedded = false,
  });

  final AccountController controller;
  final bool isActive;
  final VoidCallback? onGoToAccount;

  /// 嵌入「来组团」页签时隐藏自带页头，发布按钮挪到积分条右侧。
  final bool embedded;

  @override
  State<GroupPostsPage> createState() => _GroupPostsPageState();
}

class _GroupPostsPageState extends State<GroupPostsPage> {
  /// 只读账号数据读模型：积分与组团信息由 AccountDataStore 统一缓存与刷新。
  List<GroupPost> get _posts => widget.controller.data.groupPosts;
  CreditSummary get _credits => widget.controller.data.credits;
  String get _error => widget.controller.data.groupPostsError;
  bool get _loading =>
      !widget.controller.data.groupPostsLoaded &&
      widget.controller.data.groupPostsLoading;

  bool _wasSignedIn = false;

  @override
  void initState() {
    super.initState();
    _wasSignedIn = widget.controller.signedIn;
    widget.controller.addListener(_handleChanged);
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(covariant GroupPostsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleChanged);
      widget.controller.addListener(_handleChanged);
    }
    if (oldWidget.isActive != widget.isActive && widget.isActive) {
      unawaited(_refresh());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.isActive && widget.controller.signedIn) {
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleChanged);
    super.dispose();
  }

  void _handleChanged() {
    if (!mounted) {
      return;
    }
    final signedIn = widget.controller.signedIn;
    if (signedIn && !_wasSignedIn) {
      unawaited(_refresh());
    }
    _wasSignedIn = signedIn;
    setState(() {});
  }

  Future<void> _refresh({bool force = false}) async {
    if (!widget.controller.signedIn) {
      return;
    }
    await widget.controller.data.loadCredits(refresh: true, force: force);
    await widget.controller.data.loadGroupPosts(refresh: true, force: force);
  }

  Future<void> _publish() async {
    final form = await showDialog<_PublishForm>(
      context: context,
      builder: (ctx) => const _PublishDialog(),
    );
    if (form == null || !mounted) return;
    final confirmed = await showAppConfirm(
      context,
      title: '发布组团信息',
      message:
          '发布 ${form.durationDays} 天需消耗 ${form.durationDays} 积分（1 分 = 1 天），发布后不退还。同时只能有一条进行中的信息。',
      actionLabel: '发布',
    );
    if (!confirmed || !mounted) return;
    try {
      await widget.controller.publishGroupPost(
        title: form.title,
        description: form.description,
        targetCount: form.targetCount,
        durationDays: form.durationDays,
      );
      if (mounted) {
        context.showAppMessage('发布成功，已扣除 ${form.durationDays} 积分');
      }
      await _refresh();
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'GroupPosts',
        '发布组团信息失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) context.showAppError(error.message);
    }
  }

  Future<void> _join(GroupPost post) async {
    final confirmed = await showAppConfirm(
      context,
      title: '报名组团',
      message: '报名「${post.title}」将消耗 1 积分，无论是否成团都不退还。确认报名吗？',
      actionLabel: '报名',
    );
    if (!confirmed || !mounted) return;
    try {
      final result = await widget.controller.joinGroupPost(post.id);
      if (!mounted) return;
      if (result.full) {
        context.showAppMessage('报名成功，人数已满，群聊已创建（见来组团聊天室）');
      } else {
        context.showAppMessage('报名成功，等待凑齐人数');
      }
      await _refresh();
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'GroupPosts',
        '报名组团失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) context.showAppError(error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.embedded)
          PageHeader(
            title: '组团信息',
            subtitle: '发布组队 / 拼团信息，凑齐人数后自动建群',
            trailing: widget.controller.signedIn
                ? FilledButton.icon(
                    onPressed: _publish,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('发布'),
                  )
                : null,
          ),
        if (widget.controller.signedIn) _buildCreditsBar(scheme),
        Expanded(child: _buildBody()),
      ],
    );
  }

  Widget _buildCreditsBar(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        children: [
          Icon(Icons.stars_outlined, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Text(
            '我的积分：${_credits.balance}',
            style: TextStyle(
              fontWeight: FontWeight.w500,
              color: scheme.onSurface,
            ),
          ),
          const Spacer(),
          if (!_credits.checkedInToday && widget.onGoToAccount != null)
            TextButton.icon(
              onPressed: widget.onGoToAccount,
              icon: const Icon(Icons.event_available_outlined, size: 16),
              label: const Text('去签到'),
            ),
          if (widget.embedded) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            FilledButton.icon(
              onPressed: _publish,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('发布'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (!widget.controller.signedIn) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.groups_outlined, size: 48),
            const SizedBox(height: 12),
            const Text('登录后才能发布和报名组团信息'),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: widget.onGoToAccount,
              child: const Text('登录账号'),
            ),
          ],
        ),
      );
    }
    if (_loading) {
      return const Center(child: AppLoadingIndicator(size: AppLoadingSize.md));
    }
    if (_error.isNotEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => unawaited(_refresh(force: true)),
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (_posts.isEmpty) {
      return const Center(child: Text('还没有组团信息，点右上角发布第一条'));
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      itemCount: _posts.length,
      itemBuilder: (context, index) => _PostTile(
        post: _posts[index],
        onJoin: () => unawaited(_join(_posts[index])),
      ),
    );
  }
}

class _PostTile extends StatelessWidget {
  const _PostTile({required this.post, required this.onJoin});

  final GroupPost post;
  final VoidCallback onJoin;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final statusLabel = switch (post.status) {
      'success' => '已成团',
      'failed' => '已结束',
      _ => '招募中',
    };
    final statusColor = switch (post.status) {
      'success' => scheme.primary,
      'failed' => scheme.outline,
      _ => scheme.tertiary,
    };
    final canJoin = post.status == 'open' && !post.joined && !post.isAuthor;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    post.title,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    statusLabel,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      color: statusColor,
                    ),
                  ),
                ),
              ],
            ),
            if (post.description.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                post.description,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(
                  Icons.group_outlined,
                  size: 15,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(
                  '${post.signups + (post.isAuthor ? 1 : 0)}/${post.targetCount} 人',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Icon(
                  Icons.schedule_outlined,
                  size: 15,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(
                  '${post.durationDays} 天',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                if (post.joined)
                  Text(
                    '已报名',
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      color: scheme.primary,
                    ),
                  )
                else if (post.isAuthor)
                  Text(
                    '我发布的',
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      color: scheme.outline,
                    ),
                  )
                else if (canJoin)
                  FilledButton.tonal(
                    onPressed: onJoin,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    child: const Text('报名 · 1 分'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PublishForm {
  const _PublishForm({
    required this.title,
    required this.description,
    required this.targetCount,
    required this.durationDays,
  });

  final String title;
  final String description;
  final int targetCount;
  final int durationDays;
}

class _PublishDialog extends StatefulWidget {
  const _PublishDialog();

  @override
  State<_PublishDialog> createState() => _PublishDialogState();
}

class _PublishDialogState extends State<_PublishDialog> {
  final _title = TextEditingController();
  final _description = TextEditingController();
  int _targetCount = 3;
  int _durationDays = 1;

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('发布组团信息'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _title,
              maxLength: 24,
              decoration: const InputDecoration(
                labelText: '标题',
                hintText: '例如：Open Code 拼团',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _description,
              maxLength: 500,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: '说明（选填）',
                hintText: '补充组团要求、方式等',
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '目标人数（含你自己）',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            Row(
              children: [
                for (final n in const <int>[2, 3, 5, 10])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text('$n 人'),
                      selected: _targetCount == n,
                      onSelected: (_) => setState(() => _targetCount = n),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '有效期（1 分 = 1 天）',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            Row(
              children: [
                for (final d in const <int>[1, 3, 7])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text('$d 天'),
                      selected: _durationDays == d,
                      onSelected: (_) => setState(() => _durationDays = d),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '发布扣除 $_durationDays 积分，不退还；同时只能有一条进行中的信息。',
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final title = _title.text.trim();
            if (title.isEmpty) {
              context.showAppError('请填写标题');
              return;
            }
            Navigator.of(context).pop(
              _PublishForm(
                title: title,
                description: _description.text.trim(),
                targetCount: _targetCount,
                durationDays: _durationDays,
              ),
            );
          },
          child: const Text('下一步'),
        ),
      ],
    );
  }
}
