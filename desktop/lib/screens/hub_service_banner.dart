import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart'
    show ChatConnectionState;
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';

/// Hub 模式下主界面顶部的启动引导条。
///
/// 主终端服务未运行 / 未安装时展示明确原因、安装或启动提示与重试入口；
/// 不静默回退云端 Room。连接正常后自动收起。
class HubServiceBanner extends StatelessWidget {
  const HubServiceBanner({
    super.key,
    required this.controller,
    this.onOpenTerminal,
  });

  final HubChatController controller;
  final VoidCallback? onOpenTerminal;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (controller.isConnected) {
          return const SizedBox.shrink();
        }
        final scheme = Theme.of(context).colorScheme;
        final connecting =
            controller.state == ChatConnectionState.connecting &&
            (controller.lastError ?? '').trim().isEmpty;
        final needsInstall = controller.hubNeedsInstall;
        final title = connecting
            ? '正在连接主终端服务'
            : needsInstall
            ? '主终端服务未安装'
            : '主终端服务未运行';
        final message = connecting
            ? '正在查找并启动本机主终端 Hub 服务，请稍候。'
            : (controller.lastError?.trim().isNotEmpty == true
                  ? controller.lastError!.trim()
                  : needsInstall
                  ? '未找到 lgroup-hub 可执行文件：请先构建并安装主终端服务。'
                  : '请启动主终端服务（登录自启或运行部署脚本），然后重试连接。');
        return Container(
          key: const ValueKey('hub-service-banner'),
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: AppSpacing.sm),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: scheme.errorContainer.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(color: scheme.error.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Icon(
                connecting
                    ? Icons.sync_rounded
                    : needsInstall
                    ? Icons.download_outlined
                    : Icons.dns_outlined,
                size: 18,
                color: scheme.error,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: AppTextStyles.bodyStrong(scheme)
                          .copyWith(color: scheme.onErrorContainer),
                    ),
                    const AppGap.xxs(),
                    Text(
                      message,
                      style: AppTextStyles.small(scheme)
                          .copyWith(color: scheme.onErrorContainer),
                    ),
                  ],
                ),
              ),
              if (!connecting) ...[
                const SizedBox(width: AppSpacing.sm),
                if (onOpenTerminal != null)
                  TextButton(
                    onPressed: onOpenTerminal,
                    child: const Text('终端管理'),
                  ),
                FilledButton(
                  onPressed: () => unawaited(controller.connect()),
                  child: Text(needsInstall ? '重新检测' : '启动 / 重试'),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
