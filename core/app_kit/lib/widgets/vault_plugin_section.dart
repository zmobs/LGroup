import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../services/vault/vault_credential_scope.dart';
import '../services/vault/vault_plugin_keys.dart';
import '../services/vault/vault_plugin_store.dart';

/// 「插件存储」管理区。
///
/// 只展示每个插件占用的保险箱条目数（KV 数据与身份依据分开计数）与清空入口，
/// 不展示任何具体值或私钥。清空会同时删除该插件名下的插件存储与身份依据。
class VaultPluginSection extends StatefulWidget {
  const VaultPluginSection({super.key});

  @override
  State<VaultPluginSection> createState() => _VaultPluginSectionState();
}

class _VaultPluginSectionState extends State<VaultPluginSection> {
  List<VaultPluginUsage> _usages = const <VaultPluginUsage>[];
  bool _loading = true;
  String? _clearingPluginId;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final database = VaultCredentialScope.instance.database;
    if (database == null) {
      if (mounted) {
        setState(() {
          _usages = const <VaultPluginUsage>[];
          _loading = false;
        });
      }
      return;
    }
    try {
      final usages = await VaultPluginStoreRepository(database).usages();
      if (!mounted) {
        return;
      }
      setState(() {
        _usages = usages;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _clearPlugin(VaultPluginUsage usage) async {
    if (_clearingPluginId != null) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '清空插件数据',
      message:
          '将删除「${usage.pluginId}」在保险箱里的 ${usage.storeEntries} 条插件数据'
          '与 ${usage.keyEntries} 条身份依据（含私钥，删除后无法恢复）。',
      actionLabel: '清空',
      destructive: true,
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final database = VaultCredentialScope.instance.database;
    if (database == null) {
      return;
    }
    setState(() => _clearingPluginId = usage.pluginId);
    try {
      await VaultPluginStoreRepository(database).clearPlugin(usage.pluginId);
      await VaultPluginKeyRepository(database).deleteAll(usage.pluginId);
    } catch (error) {
      if (mounted) {
        setState(() => _clearingPluginId = null);
        context.showAppError('清空插件数据失败：$error');
      }
      return;
    }
    if (mounted) {
      setState(() => _clearingPluginId = null);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final unlocked = VaultCredentialScope.instance.database != null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '插件存储',
          style: TextStyle(
            fontSize: AppTextSizes.body,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '插件在自己专属的保险箱空间里保存的 key-value 数据与身份依据；'
          '只在保险箱解锁时可读写，随备份一起保存。这里只显示占用条数，不显示具体值。',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            height: 1.5,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
          ),
        ),
        const SizedBox(height: 8),
        if (!unlocked)
          Text(
            '请先解锁保险箱。',
            style: TextStyle(
              fontSize: AppTextSizes.body,
              color: scheme.onSurfaceVariant,
            ),
          )
        else if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (_usages.isEmpty)
          Text(
            '还没有插件写入保险箱数据。',
            style: TextStyle(
              fontSize: AppTextSizes.body,
              color: scheme.onSurfaceVariant,
            ),
          )
        else
          for (final usage in _usages)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(
                    Icons.extension_outlined,
                    size: 16,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          usage.pluginId,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${usage.storeEntries} 条数据 · ${usage.keyEntries} 条身份依据',
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.75,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: _clearingPluginId != null
                        ? null
                        : () => unawaited(_clearPlugin(usage)),
                    child: _clearingPluginId == usage.pluginId
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 1.8),
                          )
                        : const Text('清空'),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}
