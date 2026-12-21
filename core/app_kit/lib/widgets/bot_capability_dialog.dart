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
                    '模型也拿不到对应工具；写操作仍会逐次在本机确认。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.6,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _group(
                    context,
                    risk: BotCapabilityRisk.standard,
                    title: '基础能力',
                    subtitle: '设备事实与应用只读数据，默认开启。',
                  ),
                  _group(
                    context,
                    risk: BotCapabilityRisk.sensitive,
                    title: '隐私能力',
                    subtitle:
                        '会读取本机进程、网络或软件清单，默认关闭。'
                        '开启前请确认你信任能 @ 这台设备的人。',
                    warning: true,
                  ),
                  _group(
                    context,
                    risk: BotCapabilityRisk.write,
                    title: '写操作',
                    subtitle: '会改动本机状态，每次执行都必须在本机弹窗确认。',
                  ),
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

  Widget _group(
    BuildContext context, {
    required BotCapabilityRisk risk,
    required String title,
    required String subtitle,
    bool warning = false,
  }) {
    final items = botCapabilitiesByRisk(risk);
    if (items.isEmpty) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final accent = warning
        ? AppColors.warning(scheme)
        : scheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (warning) ...[
              Icon(Icons.shield_outlined, size: 15, color: accent),
              const SizedBox(width: AppSpacing.xs),
            ],
            Text(
              title,
              style: TextStyle(
                fontSize: AppTextSizes.title,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            height: 1.5,
            color: warning ? accent : scheme.onSurfaceVariant,
          ),
        ),
        for (final info in items)
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              info.label,
              style: TextStyle(fontSize: AppTextSizes.body),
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
}
