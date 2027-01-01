import 'package:flutter/material.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

import '../core/design_tokens.dart';

/// 可选的一台分身：来自主终端已配对/接入的终端席位。
class PluginSatelliteTarget {
  const PluginSatelliteTarget({
    required this.terminalId,
    required this.label,
    required this.platform,
    this.online = false,
  });

  final String terminalId;
  final String label;

  /// 平台 id：linux / macos / windows（或主终端平台 id，由调用方归一）。
  final String platform;
  final bool online;

  String get normalizedPlatform => platform.trim().toLowerCase();
}

/// 用户确认后选中的分身授权结果。
class PluginSatelliteSelection {
  const PluginSatelliteSelection({
    required this.terminalId,
    required this.platform,
  });

  final String terminalId;
  final String platform;
}

/// 在指定平台的分身上安装插件能力前，让用户按分身逐台明确同意。
///
/// 只列出平台命中 `manifest.satellite.platforms` 的分身；必须至少勾选一台
/// 才能继续。返回 null 表示用户取消；返回非空列表表示已同意在这些分身上
/// 安装/运行该插件。
Future<List<PluginSatelliteSelection>?> showPluginSatelliteGrantDialog(
  BuildContext context, {
  required PluginManifest manifest,
  required List<PluginSatelliteTarget> targets,
}) {
  final spec = manifest.satellite;
  if (spec == null) {
    return Future<List<PluginSatelliteSelection>?>.value(
      const <PluginSatelliteSelection>[],
    );
  }
  return showDialog<List<PluginSatelliteSelection>>(
    context: context,
    builder: (_) => _PluginSatelliteGrantDialog(
      manifest: manifest,
      spec: spec,
      targets: targets,
    ),
  );
}

/// 过滤出平台在插件声明范围内的分身。
List<PluginSatelliteTarget> eligibleSatelliteTargets({
  required PluginSatelliteSpec spec,
  required List<PluginSatelliteTarget> targets,
}) {
  return <PluginSatelliteTarget>[
    for (final target in targets)
      if (spec.platforms.contains(target.normalizedPlatform)) target,
  ];
}

String _satellitePlatformLabel(String id) {
  switch (id) {
    case 'linux':
      return 'Linux';
    case 'macos':
      return 'macOS';
    case 'windows':
      return 'Windows';
    default:
      return id;
  }
}

class _PluginSatelliteGrantDialog extends StatefulWidget {
  const _PluginSatelliteGrantDialog({
    required this.manifest,
    required this.spec,
    required this.targets,
  });

  final PluginManifest manifest;
  final PluginSatelliteSpec spec;
  final List<PluginSatelliteTarget> targets;

  @override
  State<_PluginSatelliteGrantDialog> createState() =>
      _PluginSatelliteGrantDialogState();
}

class _PluginSatelliteGrantDialogState
    extends State<_PluginSatelliteGrantDialog> {
  final Set<String> _selected = <String>{};

  List<PluginSatelliteTarget> get _eligible => eligibleSatelliteTargets(
    spec: widget.spec,
    targets: widget.targets,
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final eligible = _eligible;
    return AlertDialog(
      title: Text('在分身上运行「${widget.manifest.name}」'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '目标平台：${widget.spec.platforms.map(_satellitePlatformLabel).join('、')}',
              ),
              const SizedBox(height: 2),
              Text(
                widget.spec.requiresRoot
                    ? '运行身份：root（以管理员权限在分身所在设备执行）'
                    : '运行身份：普通用户（user）',
                style: widget.spec.requiresRoot
                    ? TextStyle(color: scheme.error, fontWeight: FontWeight.w600)
                    : null,
              ),
              Text('所需能力：${widget.spec.capabilities.join('、')}'),
              if (widget.spec.reason.isNotEmpty) ...<Widget>[
                const SizedBox(height: 2),
                Text(widget.spec.reason),
              ],
              const SizedBox(height: AppSpacing.md),
              if (eligible.isEmpty)
                Container(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                  ),
                  child: const Text('当前没有匹配该平台的分身。请先在分身页安装并配对对应平台的分身。'),
                )
              else ...<Widget>[
                const Text(
                  '选择要授权安装的分身（每台需单独同意）：',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: AppSpacing.xs),
                for (final target in eligible)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _selected.contains(target.terminalId),
                    title: Text(target.label),
                    subtitle: Text(
                      '${_satellitePlatformLabel(target.normalizedPlatform)}'
                      '${target.online ? ' · 在线' : ' · 离线（上线后安装）'}',
                    ),
                    onChanged: (checked) {
                      setState(() {
                        if (checked == true) {
                          _selected.add(target.terminalId);
                        } else {
                          _selected.remove(target.terminalId);
                        }
                      });
                    },
                  ),
              ],
              const SizedBox(height: AppSpacing.sm),
              Text(
                '未勾选的分身不会安装该插件的能力模块；可稍后在分身授权管理中追加或撤销。',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.of(context).pop(<PluginSatelliteSelection>[
                  for (final target in eligible)
                    if (_selected.contains(target.terminalId))
                      PluginSatelliteSelection(
                        terminalId: target.terminalId,
                        platform: target.normalizedPlatform,
                      ),
                ]),
          child: const Text('同意并授权'),
        ),
      ],
    );
  }
}
