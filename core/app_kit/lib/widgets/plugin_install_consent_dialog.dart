import 'package:flutter/material.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

import '../core/design_tokens.dart';

/// 安装 / 更新插件前的权限确认框。
///
/// 明确列出插件声明的权限（含中文说明与敏感标记）；更新时高亮本次新增的
/// 权限、域名与原生能力，用户必须点「同意并安装 / 同意并更新」才会继续。
Future<bool> showPluginInstallConsentDialog(
  BuildContext context, {
  required PluginManifest manifest,
  PluginManifest? previousManifest,
  required bool isUpdate,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      return _PluginInstallConsentDialog(
        manifest: manifest,
        previousManifest: previousManifest,
        isUpdate: isUpdate,
      );
    },
  );
  return confirmed == true;
}

/// 当前 manifest 相对旧版本新增的权限 id（首次安装时为全部声明）。
Set<String> pluginAddedPermissions(
  PluginManifest manifest, {
  PluginManifest? previousManifest,
}) {
  final previous = previousManifest?.permissions.toSet() ?? const <String>{};
  return manifest.permissions
      .where((permission) => !previous.contains(permission))
      .toSet();
}

/// 当前 manifest 相对旧版本新增的网络域名。
List<String> pluginAddedNetworkHosts(
  PluginManifest manifest, {
  PluginManifest? previousManifest,
}) {
  final previous = previousManifest?.networkHosts.toSet() ?? const <String>{};
  return manifest.networkHosts
      .where((host) => !previous.contains(host))
      .toList(growable: false);
}

/// 当前 manifest 相对旧版本新增的原生能力。
List<String> pluginAddedNativeCapabilities(
  PluginManifest manifest, {
  PluginManifest? previousManifest,
}) {
  final current = manifest.native?.capabilities ?? const <String>[];
  final previous =
      previousManifest?.native?.capabilities.toSet() ?? const <String>{};
  return current
      .where((capability) => !previous.contains(capability))
      .toList(growable: false);
}

class _PluginInstallConsentDialog extends StatelessWidget {
  const _PluginInstallConsentDialog({
    required this.manifest,
    required this.previousManifest,
    required this.isUpdate,
  });

  final PluginManifest manifest;
  final PluginManifest? previousManifest;
  final bool isUpdate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final addedPermissions = pluginAddedPermissions(
      manifest,
      previousManifest: previousManifest,
    );
    final addedHosts = pluginAddedNetworkHosts(
      manifest,
      previousManifest: previousManifest,
    );
    final addedNative = pluginAddedNativeCapabilities(
      manifest,
      previousManifest: previousManifest,
    );
    final hasNewGrants =
        isUpdate &&
        (addedPermissions.isNotEmpty ||
            addedHosts.isNotEmpty ||
            addedNative.isNotEmpty);
    return AlertDialog(
      title: Text(isUpdate ? '更新「${manifest.name}」' : '安装「${manifest.name}」'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '版本 ${manifest.version}',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if (hasNewGrants) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                  ),
                  child: Text(
                    _newGrantsText(
                      addedPermissions: addedPermissions,
                      addedHosts: addedHosts,
                      addedNative: addedNative,
                    ),
                    style: TextStyle(color: scheme.onErrorContainer),
                  ),
                ),
              ],
              if (manifest.changelog.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                const Text(
                  '更新日志',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: AppSpacing.xs),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                  ),
                  child: Text(
                    manifest.changelog.trim(),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      height: 1.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              if (manifest.permissions.isEmpty)
                const Text('权限：无（不申请任何权限）')
              else ...<Widget>[
                const Text(
                  '该插件将获得以下权限：',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: AppSpacing.xs),
                for (final permission in manifest.permissions)
                  _PermissionRow(
                    info: pluginPermissionInfo(permission),
                    isNew: isUpdate && addedPermissions.contains(permission),
                  ),
              ],
              if (manifest.networkHosts.isNotEmpty) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                Text(
                  '可访问域名：${manifest.networkHosts.join('、')}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  '脚本网络请求只允许以上域名，本机与内网地址会被拦截。',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
              if (manifest.native != null) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                _NativeNotice(native: manifest.native!, added: addedNative),
              ],
              const SizedBox(height: AppSpacing.md),
              Text(
                '确认后以上权限立即生效。插件只能调用其 manifest 中声明的宿主动作；'
                '可随时在插件管理中停用或卸载。',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(isUpdate ? '同意并更新' : '同意并安装'),
        ),
      ],
    );
  }

  static String _newGrantsText({
    required Set<String> addedPermissions,
    required List<String> addedHosts,
    required List<String> addedNative,
  }) {
    final parts = <String>[];
    if (addedPermissions.isNotEmpty) {
      parts.add(
        '新增权限：${addedPermissions.map((id) => pluginPermissionInfo(id).label).join('、')}',
      );
    }
    if (addedHosts.isNotEmpty) {
      parts.add('新增可访问域名：${addedHosts.join('、')}');
    }
    if (addedNative.isNotEmpty) {
      parts.add('新增原生能力：${addedNative.join('、')}');
    }
    return '本次更新将扩大授权范围，请确认后再继续。\n${parts.join('\n')}';
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({required this.info, required this.isNew});

  final PluginPermissionInfo info;
  final bool isNew;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              info.sensitive
                  ? Icons.warning_amber_rounded
                  : Icons.verified_user_outlined,
              size: 16,
              color: info.sensitive ? scheme.error : scheme.primary,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      info.label,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    if (isNew)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.errorContainer,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '新增',
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            color: scheme.onErrorContainer,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  info.description,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _NativeNotice extends StatelessWidget {
  const _NativeNotice({required this.native, required this.added});

  final PluginNativeSpec native;
  final List<String> added;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final capabilities = native.capabilities.isEmpty
        ? '未声明具体能力'
        : native.capabilities.join('、');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          '原生能力：$capabilities',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        if (native.capabilities.contains('input.keyboard')) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            '注意：该插件会读取你在所有程序中输入的按键（包括密码），只在插件页打开时生效。',
            style: TextStyle(color: scheme.error),
          ),
        ],
        const SizedBox(height: 2),
        Text(
          '原生进程在页面关闭、切换分区或卸载插件时会被停止。',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
