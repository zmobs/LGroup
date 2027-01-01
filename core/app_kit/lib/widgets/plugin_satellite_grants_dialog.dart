import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

import '../core/design_tokens.dart';
import '../services/plugins/plugin_satellite_grants.dart';

/// 查看并撤销某插件在各分身上的运行授权。
Future<void> showPluginSatelliteGrantsDialog(
  BuildContext context, {
  required PluginManifest manifest,
  required Directory dataDirectory,
  PluginSatelliteGrantStore? store,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => PluginSatelliteGrantsDialog(
      manifest: manifest,
      store: store ?? PluginSatelliteGrantStore(dataDirectory),
    ),
  );
}

class PluginSatelliteGrantsDialog extends StatefulWidget {
  const PluginSatelliteGrantsDialog({
    super.key,
    required this.manifest,
    required this.store,
  });

  final PluginManifest manifest;
  final PluginSatelliteGrantStore store;

  @override
  State<PluginSatelliteGrantsDialog> createState() =>
      _PluginSatelliteGrantsDialogState();
}

class _PluginSatelliteGrantsDialogState
    extends State<PluginSatelliteGrantsDialog> {
  List<PluginSatelliteGrant> _grants = const <PluginSatelliteGrant>[];
  bool _loading = true;
  String? _busyTerminalId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final grants = await widget.store.grantsFor(widget.manifest.id);
    if (!mounted) {
      return;
    }
    setState(() {
      _grants = grants;
      _loading = false;
    });
  }

  Future<void> _revoke(PluginSatelliteGrant grant) async {
    setState(() => _busyTerminalId = grant.terminalId);
    await widget.store.revoke(
      pluginId: widget.manifest.id,
      terminalId: grant.terminalId,
    );
    if (!mounted) {
      return;
    }
    setState(() => _busyTerminalId = null);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('「${widget.manifest.name}」分身授权'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(AppSpacing.lg),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_grants.isEmpty)
                Text(
                  '尚未授权任何分身运行。可在安装或更新该插件时逐台确认。',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else ...<Widget>[
                const Text(
                  '以下分身已获授权运行该插件的能力模块，撤销后立即失效：',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: AppSpacing.xs),
                for (final grant in _grants)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      grant.requiresRoot
                          ? Icons.warning_amber_rounded
                          : Icons.devices_other_outlined,
                      size: 18,
                      color: grant.requiresRoot ? scheme.error : scheme.primary,
                    ),
                    title: Text(grant.terminalId),
                    subtitle: Text(
                      '${grant.platform}'
                      '${grant.requiresRoot ? ' · root' : ' · user'}'
                      ' · 能力：${grant.capabilities.join('、')}',
                      style: TextStyle(fontSize: AppTextSizes.small),
                    ),
                    trailing: IconButton(
                      tooltip: '撤销该分身授权',
                      onPressed: _busyTerminalId == grant.terminalId
                          ? null
                          : () => _revoke(grant),
                      icon: const Icon(Icons.link_off_rounded, size: 18),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
