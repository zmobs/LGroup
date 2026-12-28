import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/design_tokens.dart';
import '../services/chat/bot_capability_catalog.dart';
import '../services/chat/bot_capability_settings.dart';

/// 打开「本机能力范围」设置。
///
/// 开关只作用于当前这台设备：关闭的能力不会随 agent 上报给服务端，模型也
/// 拿不到对应工具；写操作即使开启也仍会逐次在本机确认。
Future<void> showBotCapabilityDialog(
  BuildContext context, {
  BotCapabilitySettings? settings,
}) {
  final store = settings ?? BotCapabilitySettings.instance;
  return showDialog<void>(
    context: context,
    builder: (_) => _BotCapabilityDialog(settings: store),
  );
}

class _BotCapabilityDialog extends StatelessWidget {
  const _BotCapabilityDialog({required this.settings});

  final BotCapabilitySettings settings;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('本机能力范围'),
      content: SizedBox(
        width: 560,
        child: ListenableBuilder(
          listenable: settings,
          builder: (context, _) {
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '这些能力只在这台设备上生效。关闭后不再上报给服务端，'
                    '模型也拿不到对应工具；标为「隐私」的默认关闭，'
                    '标为「写操作」的每次执行都会在本机弹窗确认。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.6,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  for (final domain in BotCapabilityDomain.values)
                    _group(context, domain: domain),
                  Text(
                    '修改会立即保存，并在几秒内重新注册到聊天室。',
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
          onPressed: () => unawaited(settings.resetToDefaults()),
          child: const Text('恢复默认'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget _group(BuildContext context, {required BotCapabilityDomain domain}) {
    final items = botCapabilitiesByDomain(domain);
    if (items.isEmpty) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          domain.label,
          style: TextStyle(
            fontSize: AppTextSizes.title,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          domain.description,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            height: 1.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
        for (final info in items)
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    info.label,
                    style: TextStyle(fontSize: AppTextSizes.body),
                  ),
                ),
                if (info.risk != BotCapabilityRisk.standard)
                  _riskBadge(context, info.risk),
              ],
            ),
            subtitle: Text(
              info.description,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.45,
                color: scheme.onSurfaceVariant,
              ),
            ),
            value: settings.isEnabled(info.id),
            onChanged: (value) =>
                unawaited(settings.setEnabled(info.id, value)),
          ),
        const Divider(height: AppSpacing.xl),
      ],
    );
  }

  Widget _riskBadge(BuildContext context, BotCapabilityRisk risk) {
    final scheme = Theme.of(context).colorScheme;
    final sensitive = risk == BotCapabilityRisk.sensitive;
    final color = sensitive
        ? AppColors.warning(scheme)
        : scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(left: AppSpacing.xs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (sensitive) ...[
            Icon(Icons.shield_outlined, size: 13, color: color),
            const SizedBox(width: AppSpacing.xxs),
          ],
          Text(
            sensitive ? '隐私' : '写操作',
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
