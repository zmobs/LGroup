import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/design_tokens.dart';
import '../models/chat_models.dart';
import '../services/chat/bot_capability_catalog.dart';
import '../services/chat/bot_write_policy.dart';

/// 打开「写操作权限」设置。
///
/// 只影响当前这台设备上的远程写操作；服务端与触发者都无法修改这里的策略。
Future<void> showBotWritePolicyDialog(
  BuildContext context, {
  required List<ChatMember> members,
  required String selfId,
  BotWritePolicy? policy,
}) {
  final store = policy ?? BotWritePolicy.instance;
  return showDialog<void>(
    context: context,
    builder: (_) =>
        _BotWritePolicyDialog(policy: store, members: members, selfId: selfId),
  );
}

class _BotWritePolicyDialog extends StatelessWidget {
  const _BotWritePolicyDialog({
    required this.policy,
    required this.members,
    required this.selfId,
  });

  final BotWritePolicy policy;
  final List<ChatMember> members;
  final String selfId;

  @override
  Widget build(BuildContext context) {
    final others = members.where((m) => m.id != selfId).toList();
    final onlineIds = {for (final m in others) m.id};
    final offlineIds =
        policy.trustedRequesterIds
            .where(
              (id) =>
                  id != BotWritePolicy.allRequestersId &&
                  id != selfId &&
                  !onlineIds.contains(id),
            )
            .toList()
          ..sort();
    final writeActions = botCapabilitiesByRisk(BotCapabilityRisk.write);

    return AlertDialog(
      title: const Text('写操作权限'),
      content: SizedBox(
        width: 560,
        child: ListenableBuilder(
          listenable: policy,
          builder: (context, _) {
            final scheme = Theme.of(context).colorScheme;
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '这些设置只在这台设备上生效。执行自动化任务与推送工程始终需要确认；'
                    '触发者和服务端都无法修改这里。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.6,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _sectionTitle(context, '确认方式'),
                  RadioGroup<BotWriteApprovalMode>(
                    groupValue: policy.mode,
                    onChanged: (value) {
                      if (value != null) {
                        unawaited(policy.setMode(value));
                      }
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final mode in BotWriteApprovalMode.values)
                          RadioListTile<BotWriteApprovalMode>(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              _modeLabel(mode),
                              style: TextStyle(fontSize: AppTextSizes.body),
                            ),
                            subtitle: Text(
                              _modeHint(mode),
                              style: TextStyle(
                                fontSize: AppTextSizes.small,
                                height: 1.45,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            value: mode,
                          ),
                      ],
                    ),
                  ),
                  if (policy.mode != BotWriteApprovalMode.alwaysConfirm) ...[
                    const SizedBox(height: AppSpacing.sm),
                    _sectionTitle(context, '信任的成员'),
                    Text(
                      '这里只控制写操作是否弹确认卡片。任务只能由主终端派发；'
                      '写操作默认仍要本机确认。',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        height: 1.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('所有成员'),
                      subtitle: const Text('含以后加入的终端'),
                      value: policy.trustAllRequesters,
                      onChanged: (value) => unawaited(
                        policy.setTrustedRequester(
                          BotWritePolicy.allRequestersId,
                          value == true,
                        ),
                      ),
                    ),
                    for (final member in others)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(member.name),
                        value:
                            policy.trustAllRequesters ||
                            policy.isTrusted(member.id),
                        onChanged: policy.trustAllRequesters
                            ? null
                            : (value) => unawaited(
                                policy.setTrustedRequester(
                                  member.id,
                                  value == true,
                                ),
                              ),
                      ),
                    for (final id in offlineIds)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text('离线终端 ${_shortId(id)}'),
                        value: true,
                        onChanged: policy.trustAllRequesters
                            ? null
                            : (value) => unawaited(
                                policy.setTrustedRequester(id, value == true),
                              ),
                      ),
                    if (others.isEmpty && offlineIds.isEmpty)
                      Text(
                        '暂无其他在线成员，成员上线后可以再勾选',
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    const SizedBox(height: AppSpacing.sm),
                    _sectionTitle(context, '可免确认的动作'),
                    for (final info in writeActions)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(info.label),
                        subtitle: Text(
                          BotWritePolicy.alwaysConfirmActionIds.contains(
                                info.id,
                              )
                              ? '始终需要确认，不能免确认'
                              : info.description,
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            height: 1.45,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        value:
                            BotWritePolicy.alwaysConfirmActionIds.contains(
                              info.id,
                            )
                            ? false
                            : policy.approvableActionIds.contains(info.id),
                        onChanged:
                            BotWritePolicy.alwaysConfirmActionIds.contains(
                              info.id,
                            )
                            ? null
                            : (value) => unawaited(
                                policy.setApprovableAction(
                                  info.id,
                                  value == true,
                                ),
                              ),
                      ),
                  ],
                  if (policy.mode ==
                      BotWriteApprovalMode.firstConfirmThenGrant) ...[
                    const SizedBox(height: AppSpacing.sm),
                    _sectionTitle(context, '临时授权'),
                    Row(
                      children: [
                        Text(
                          '授权有效期',
                          style: TextStyle(fontSize: AppTextSizes.body),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        DropdownButton<int>(
                          value: policy.grantMinutes,
                          items: <int>[15, 30, 60, 120]
                              .map(
                                (minutes) => DropdownMenuItem<int>(
                                  value: minutes,
                                  child: Text('$minutes 分钟'),
                                ),
                              )
                              .toList(),
                          onChanged: (value) {
                            if (value != null) {
                              unawaited(policy.setGrantMinutes(value));
                            }
                          },
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        Text(
                          '当前有 ${policy.grants.length} 条临时授权',
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: policy.grants.isEmpty
                              ? null
                              : () => _revokeGrants(context),
                          child: const Text('撤销临时授权'),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '修改会立即保存，下次远程任务生效。',
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => unawaited(policy.resetToDefaults()),
          child: const Text('恢复默认'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Future<void> _revokeGrants(BuildContext context) async {
    final confirmed = await showAppConfirm(
      context,
      title: '撤销全部临时授权？',
      message: '撤销后，下一次写操作需要重新确认卡片。已经执行的动作不受影响。',
      actionLabel: '撤销',
    );
    if (confirmed) {
      await policy.clearGrants();
    }
  }

  Widget _sectionTitle(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.title,
          fontWeight: FontWeight.w500,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
    );
  }

  String _shortId(String id) =>
      id.length <= 8 ? id : id.substring(id.length - 8);
}

String _modeLabel(BotWriteApprovalMode mode) => switch (mode) {
  BotWriteApprovalMode.alwaysConfirm => '每次确认',
  BotWriteApprovalMode.firstConfirmThenGrant => '确认一次后限时免确认',
  BotWriteApprovalMode.alwaysAllow => '信任成员免确认',
};

String _modeHint(BotWriteApprovalMode mode) => switch (mode) {
  BotWriteApprovalMode.alwaysConfirm => '每次写操作都弹确认卡片',
  BotWriteApprovalMode.firstConfirmThenGrant => '同一成员同一动作确认一次后，在有效期内不再弹卡片',
  BotWriteApprovalMode.alwaysAllow => '受信任成员触发勾选的动作时直接执行',
};
