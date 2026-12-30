import 'dart:async';

import 'package:lgroup_capability_core/capability_core.dart';
import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';

import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/widgets/capability_doc_dialog.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';

/// 以整页路由打开能力手册：入口在终端页头（分身端在设置页「本机能力」）。
Future<void> showCapabilityDocsPage(
  BuildContext context, {
  required Future<List<Map<String, dynamic>>> Function() loadCatalog,
  String emptyMessage = '还没有终端上报能力目录。先让分身或 daemon 连上这台设备。',
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (routeContext) => Scaffold(
        body: CapabilityDocsPage(
          loadCatalog: loadCatalog,
          emptyMessage: emptyMessage,
          onBack: () => Navigator.of(routeContext).pop(),
        ),
      ),
    ),
  );
}

/// 能力手册：按 cube 目录搜索、筛选并查看参数与可用性。
///
/// 页面只读 [catalog]（与 `capabilities.catalog` 同构），不执行能力；
/// 文档导出复用 [showCapabilityDocDialog]，保证界面与 `cap docs` 同一份渲染器。
class CapabilityDocsPage extends StatefulWidget {
  const CapabilityDocsPage({
    super.key,
    required this.loadCatalog,
    this.title = '能力手册',
    this.subtitle =
        '主终端与分身的 cube 能力目录：按分类、适用端与平台检索；'
        '参数与示例来自能力描述符。',
    this.emptyMessage = '还没有终端上报能力目录。先让分身或 daemon 连上这台设备。',
    this.onBack,
  });

  final Future<List<Map<String, dynamic>>> Function() loadCatalog;
  final String title;
  final String subtitle;
  final String emptyMessage;

  /// 整页打开时由入口注入返回回调；为空时不显示返回按钮。
  final VoidCallback? onBack;

  @override
  State<CapabilityDocsPage> createState() => _CapabilityDocsPageState();
}

class _CapabilityDocsPageState extends State<CapabilityDocsPage> {
  List<Map<String, dynamic>> _raw = const <Map<String, dynamic>>[];
  List<_CapabilityEntry> _entries = const <_CapabilityEntry>[];
  bool _loading = true;
  String _error = '';
  String _query = '';
  CapabilityTier? _tier;
  String _namespace = '';
  bool _onlyAvailable = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final raw = await widget.loadCatalog();
      if (!mounted) {
        return;
      }
      final entries =
          <_CapabilityEntry>[
            for (final item in raw) ?_CapabilityEntry.tryParse(item),
          ]..sort((a, b) {
            final namespace = a.spec.namespace.index.compareTo(
              b.spec.namespace.index,
            );
            return namespace != 0 ? namespace : a.spec.id.compareTo(b.spec.id);
          });
      setState(() {
        _raw = raw;
        _entries = entries;
        _loading = false;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'CapabilityDocs',
        '加载能力手册失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  List<_CapabilityEntry> get _visible {
    final query = _query.trim().toLowerCase();
    return <_CapabilityEntry>[
      for (final entry in _entries)
        if ((_tier == null || entry.spec.tier == _tier) &&
            (_namespace.isEmpty || entry.spec.namespace.wire == _namespace) &&
            (!_onlyAvailable || entry.availability.available) &&
            (query.isEmpty ||
                '${entry.spec.id} ${entry.spec.title} ${entry.spec.summary} '
                        '${entry.spec.description}'
                    .toLowerCase()
                    .contains(query)))
          entry,
    ];
  }

  Future<void> _openDocs() async {
    if (_raw.isEmpty) {
      return;
    }
    await showCapabilityDocDialog(context, catalog: _raw);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PageHeader(
            leading: widget.onBack == null
                ? null
                : IconButton(
                    onPressed: widget.onBack,
                    icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    style: IconButton.styleFrom(
                      backgroundColor: scheme.surfaceContainerHigh,
                      foregroundColor: scheme.onSurfaceVariant,
                    ),
                    tooltip: '返回',
                  ),
            title: widget.title,
            subtitle: widget.subtitle,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                IconButton(
                  tooltip: '刷新',
                  onPressed: _loading ? null : _reload,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                ),
                IconButton(
                  tooltip: '导出文档（含 HTML）',
                  onPressed: _raw.isEmpty ? null : _openDocs,
                  icon: const Icon(Icons.description_outlined, size: 18),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          _buildToolbar(scheme),
          const SizedBox(height: AppSpacing.sm),
          Expanded(child: _buildBody(scheme)),
        ],
      ),
    );
  }

  Widget _buildToolbar(ColorScheme scheme) {
    // 命名空间随分类收窄：切到某个分类时，只列该分类下的命名空间，
    // 并清掉不再适用的旧选择，避免出现「筛选项互相矛盾、结果恒为空」。
    final namespaces = <String>{
      for (final entry in _entries)
        if (_tier == null || entry.spec.tier == _tier)
          entry.spec.namespace.wire,
    }.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            SizedBox(
              width: 320,
              child: TextField(
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search_rounded, size: 18),
                  hintText: '搜索 id / 标题 / 说明',
                  border: OutlineInputBorder(),
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
            const Text('分类：'),
            ChoiceChip(
              label: const Text('全部'),
              selected: _tier == null,
              onSelected: (_) => setState(() => _tier = null),
            ),
            for (final tier in CapabilityTier.values)
              Tooltip(
                message: tier.description,
                child: ChoiceChip(
                  label: Text(tier.label),
                  selected: _tier == tier,
                  onSelected: (_) => setState(() {
                    _tier = _tier == tier ? null : tier;
                    _namespace = '';
                  }),
                ),
              ),
            FilterChip(
              label: const Text('仅可用'),
              selected: _onlyAvailable,
              onSelected: (value) => setState(() => _onlyAvailable = value),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            const Text('命名空间：'),
            ChoiceChip(
              label: const Text('全部'),
              selected: _namespace.isEmpty,
              onSelected: (_) => setState(() => _namespace = ''),
            ),
            for (final namespace in namespaces)
              ChoiceChip(
                label: Text(_namespaceLabel(namespace)),
                selected: _namespace == namespace,
                onSelected: (_) => setState(() => _namespace = namespace),
              ),
            Text(
              '显示 ${_visible.length} / ${_entries.length} 项',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    if (_loading) {
      return const Center(child: AppLoadingIndicator(size: AppLoadingSize.md));
    }
    if (_error.isNotEmpty) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: '读取能力目录失败',
        message: _error,
        action: FilledButton.tonal(onPressed: _reload, child: const Text('重试')),
      );
    }
    if (_entries.isEmpty) {
      return EmptyState(
        icon: Icons.extension_outlined,
        title: '还没有能力目录',
        message: widget.emptyMessage,
      );
    }
    final visible = _visible;
    if (visible.isEmpty) {
      return EmptyState(
        icon: Icons.search_off_rounded,
        title: '没有匹配的能力',
        message: '换一个关键词，或清空命名空间/可用性筛选。',
      );
    }
    final version = capabilityCatalogVersion(<CapabilitySpec>[
      for (final entry in _entries) entry.spec,
    ]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          'catalogVersion：$version',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            color: scheme.onSurfaceVariant,
            fontFamily: 'monospace',
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.zero,
            itemCount: visible.length,
            itemBuilder: (context, index) {
              return _CapabilityCard(entry: visible[index]);
            },
          ),
        ),
      ],
    );
  }
}

class _CapabilityEntry {
  const _CapabilityEntry({
    required this.spec,
    required this.availability,
    required this.execution,
  });

  final CapabilitySpec spec;
  final CapabilityAvailability availability;
  final CapabilityExecution execution;

  static _CapabilityEntry? tryParse(Map<String, dynamic> item) {
    final rawSpec = item['spec'];
    if (rawSpec is! Map) {
      return null;
    }
    final spec = CapabilitySpec.fromJson(<String, dynamic>{
      for (final entry in rawSpec.entries) '${entry.key}': entry.value,
    });
    if (spec.id.trim().isEmpty) {
      return null;
    }
    final rawAvailability = item['availability'];
    final availability = rawAvailability is Map
        ? CapabilityAvailability.fromJson(<String, dynamic>{
            for (final entry in rawAvailability.entries)
              '${entry.key}': entry.value,
          })
        : const CapabilityAvailability.available();
    final execution =
        CapabilityExecution.tryParse('${item['execution'] ?? ''}') ??
        CapabilityExecution.local;
    return _CapabilityEntry(
      spec: spec,
      availability: availability,
      execution: execution,
    );
  }
}

class _CapabilityCard extends StatelessWidget {
  const _CapabilityCard({required this.entry});

  final _CapabilityEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final spec = entry.spec;
    final available = entry.availability.available;
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      elevation: 0,
      color: scheme.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.sm),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xxs,
        ),
        childrenPadding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          0,
          AppSpacing.md,
          AppSpacing.md,
        ),
        leading: Icon(
          _namespaceIcon(spec.namespace),
          size: 20,
          color: available ? scheme.primary : scheme.outline,
        ),
        title: Wrap(
          spacing: AppSpacing.xs,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            Text(
              spec.id,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            _Pill(label: spec.tier.label, scheme: scheme, emphasized: true),
            _Pill(label: _namespaceLabel(spec.namespace.wire), scheme: scheme),
            _Pill(
              label: spec.write ? '写操作' : '只读',
              scheme: scheme,
              emphasized: spec.write,
            ),
            _Pill(
              label: available ? '可用' : '不可用',
              scheme: scheme,
              warning: !available,
            ),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            spec.summary.trim().isEmpty ? spec.description : spec.summary,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        children: <Widget>[
          if (!available)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Text(
                  '不可用：${entry.availability.reason}'
                  '${entry.availability.hint == null ? '' : ' —— ${entry.availability.hint}'}',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.error,
                  ),
                ),
              ),
            ),
          _facts(scheme, spec, entry.execution),
          if (spec.parameters['properties'] is Map &&
              (spec.parameters['properties'] as Map).isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            _parameters(scheme, spec.parameters),
          ],
          if (spec.examples.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            for (final example in spec.examples) _example(scheme, example),
          ],
          if (spec.errors.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            SelectableText(
              '错误码：${spec.errors.join('、')}',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _facts(
    ColorScheme scheme,
    CapabilitySpec spec,
    CapabilityExecution execution,
  ) {
    final facts = <String>[
      '执行：${_executionLabel(execution)}',
      '审批：${_approvalLabel(spec.approval)}',
      '风险：${spec.risk.wire}',
      '版本：${spec.version}',
      _hostLabel(spec.hostRoles),
      _platformLabel(spec.platforms),
      if (spec.exposures.isNotEmpty)
        '暴露：${spec.exposures.map((item) => item.wire).join(' / ')}',
      if (spec.scriptPath.isNotEmpty) '脚本：app.${spec.scriptPath.join('.')}',
      if (spec.aliases.isNotEmpty) '别名：${spec.aliases.join(' / ')}',
      if (spec.stateful) '有状态：需 daemon 会话',
    ];
    return Align(
      alignment: Alignment.centerLeft,
      child: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.xxs,
        children: <Widget>[
          for (final fact in facts)
            Text(
              fact,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  Widget _parameters(ColorScheme scheme, Map<String, dynamic> schema) {
    final properties = schema['properties'] as Map;
    final required = <String>{
      if (schema['required'] is List)
        for (final item in schema['required'] as List)
          if (item is String) item,
    };
    final rows = <MapEntry<String, Map>>[
      for (final property in properties.entries)
        if (property.value is Map)
          MapEntry('${property.key}', property.value as Map),
    ]..sort((a, b) => a.key.compareTo(b.key));
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(6),
      ),
      padding: const EdgeInsets.all(AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '${row.key}（${row.value['type'] ?? 'any'}'
                '${required.contains(row.key) ? '，必填' : ''}）：'
                '${row.value['description'] ?? '—'}',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _example(ColorScheme scheme, CapabilityExample example) {
    final text = example.cli ?? example.script;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            example.title,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
          if (text != null)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(6),
              ),
              child: SelectableText(
                text,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurface,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.scheme,
    this.emphasized = false,
    this.warning = false,
  });

  final String label;
  final ColorScheme scheme;
  final bool emphasized;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final color = warning
        ? scheme.error
        : emphasized
        ? scheme.tertiary
        : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: AppTextSizes.small, color: color),
      ),
    );
  }
}

String _namespaceLabel(String namespace) {
  return switch (namespace) {
    'os' => '系统',
    'builtin' => '内置',
    'app' => '应用',
    'plugin' => '插件',
    'native' => '原生',
    'sandbox' => '沙盒',
    'data' => '数据',
    'runtime' => '运行时',
    'device' => '设备',
    'terminal' => '终端专属',
    _ => namespace,
  };
}

IconData _namespaceIcon(CapabilityNamespace namespace) {
  switch (namespace) {
    case CapabilityNamespace.os:
      return Icons.computer_rounded;
    case CapabilityNamespace.builtin:
      return Icons.widgets_outlined;
    case CapabilityNamespace.app:
      return Icons.inventory_2_outlined;
    case CapabilityNamespace.plugin:
      return Icons.extension_outlined;
    case CapabilityNamespace.native:
      return Icons.desktop_windows_outlined;
    case CapabilityNamespace.sandbox:
      return Icons.folder_copy_outlined;
    case CapabilityNamespace.data:
      return Icons.storage_rounded;
    case CapabilityNamespace.runtime:
      return Icons.terminal_rounded;
    case CapabilityNamespace.device:
      return Icons.devices_other_rounded;
    case CapabilityNamespace.terminal:
      return Icons.memory_rounded;
  }
}

/// 平台兼容性第一维：适用的终端角色；空集表示两端通用。
String _hostLabel(Set<CapabilityHostRole> roles) {
  if (roles.isEmpty) {
    return '适用端：主终端 / 分身';
  }
  final labels = <String>[
    for (final role in CapabilityHostRole.values)
      if (roles.contains(role)) role.label,
  ]..sort();
  return '适用端：${labels.join(' / ')}';
}

/// 平台兼容性第二维：具体终端平台；空集表示全部平台。
String _platformLabel(Set<String> platforms) {
  if (platforms.isEmpty) {
    return '平台：全部';
  }
  final labels = platforms.map(_platformName).toList()..sort();
  return '平台：${labels.join(' / ')}';
}

String _platformName(String wire) {
  return switch (wire.toLowerCase()) {
    'windows' => 'Windows',
    'macos' => 'macOS',
    'linux' => 'Linux',
    'android' => 'Android',
    'ios' => 'iOS',
    'harmonyos' => 'HarmonyOS',
    'web' => 'Web',
    _ => wire,
  };
}

String _executionLabel(CapabilityExecution execution) {
  switch (execution) {
    case CapabilityExecution.local:
      return '本机';
    case CapabilityExecution.runtime:
      return '运行时';
    case CapabilityExecution.owner:
      return '主终端';
  }
}

String _approvalLabel(ApprovalPolicy policy) {
  switch (policy) {
    case ApprovalPolicy.none:
      return '无需确认';
    case ApprovalPolicy.local:
      return '本机确认';
    case ApprovalPolicy.server:
      return '服务端确认';
    case ApprovalPolicy.token:
      return '审批令牌';
    case ApprovalPolicy.localOrServer:
      return '本机或服务端确认';
  }
}
