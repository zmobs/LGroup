import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/services/apps/app_entry_state.dart';
import 'package:lgroup_app_kit/widgets/apps/app_icon_tile.dart';
import 'package:flutter/material.dart';

/// 桌面式网格里的一个应用快捷项：图标 + 名称 + 状态。
class AppGridTile extends StatelessWidget {
  const AppGridTile({super.key, required this.entry, required this.onTap});

  final AppEntryState entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final availability = entry.availability;
    final installed = availability == AppEntryAvailability.installed;
    return Tooltip(
      message: '${entry.definition.name} · ${entry.statusLabel}',
      waitDuration: const Duration(milliseconds: 600),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadii.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xs,
            vertical: AppSpacing.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              AppIconTile(
                appId: entry.definition.id,
                name: entry.definition.name,
                iconUrl: entry.definition.icon,
                dimmed: entry.dimmed,
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                entry.definition.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
                  color: entry.dimmed
                      ? scheme.onSurfaceVariant
                      : scheme.onSurface,
                ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                entry.statusLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: installed ? FontWeight.w600 : FontWeight.w400,
                  color: installed ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
