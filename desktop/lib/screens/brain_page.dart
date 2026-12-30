import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/vault_key_guard.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/models/llm_agent.dart';
import 'package:lgroup_app_kit/models/llm_config.dart';
import 'package:lgroup_app_kit/models/llm_source.dart';
import 'package:lgroup_app_kit/services/llm/llm_provider_catalog.dart';
import 'package:lgroup_app_kit/widgets/llm_source_dialog.dart';
import 'package:lgroup_app_kit/widgets/pane_chrome.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';

import 'llm_trace_page.dart';

/// 智能代理：上面是槽位（内置 agent：聊天理解 / 命令审核），下面是代理源。
///
/// 槽位是固定的「用途位」：每个槽位要么绑定一个代理源，要么回退到旧的
/// per-agent 配置。源是可复用的接入配置（地址 + 模型 + Key），可以建多份、
/// 删除、改名；同一份源可以被多个槽位共用。把源列表里的一行拖到槽位卡上
/// 即完成绑定；源行内的删除按钮会先解除所有槽位绑定再删除（有确认弹窗）。
class BrainPage extends StatefulWidget {
  const BrainPage({super.key, required this.onRequestUnlock});

  /// 修改 Key / 代理源需要保险箱解锁时回调；返回 true 表示已解锁。
  final Future<bool> Function() onRequestUnlock;

  @override
  State<BrainPage> createState() => _BrainPageState();
}

class _BrainPageState extends State<BrainPage> {
  bool _loading = true;
  bool _busy = false;
  String _error = '';
  Map<LlmAgentId, LlmConfig?> _configs = const {};
  Map<String, LlmSource> _sources = const {};
  Map<LlmAgentId, String> _bindings = const {};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// 读取槽位 / 代理源 / 绑定；失败也必须结束加载态，不能一直转圈。
  Future<void> _load() async {
    unawaited(LlmProviderCatalog.instance.refresh());
    try {
      final config = AppConfig.instance;
      final slots = await config.readLlmAgentConfigs();
      final sources = await config.readLlmSources();
      if (!mounted) {
        return;
      }
      setState(() {
        _configs = slots;
        _sources = sources;
        _bindings = config.llmSlotBindings.value;
        _error = '';
        _loading = false;
      });
    } catch (error) {
      AppLogger.instance.error('Llm', '读取智能代理配置失败', error: error);
      if (!mounted) {
        return;
      }
      setState(() {
        _error = '读取智能代理配置失败：$error';
        _loading = false;
      });
    }
  }

  Future<void> _addSource() async {
    if (_busy) {
      return;
    }
    if (!await _ensureUnlockedForEdit()) {
      return;
    }
    if (!mounted) {
      return;
    }
    final source = await showLlmSourceDialog(
      context,
      initial: LlmSource(id: _newSourceId()),
    );
    if (source == null) {
      return;
    }
    setState(() => _busy = true);
    try {
      await AppConfig.instance.writeLlmSource(source);
      await _load();
      if (mounted) {
        context.showAppMessage('已添加代理源${_sourceName(source)}');
      }
    } catch (error) {
      if (mounted) {
        context.showAppError('保存代理源失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _editSource(LlmSource source) async {
    if (_busy) {
      return;
    }
    if (source.keyLocked && !await _ensureUnlockedForEdit()) {
      return;
    }
    if (!mounted) {
      return;
    }
    final updated = await showLlmSourceDialog(context, initial: source);
    if (updated == null) {
      return;
    }
    setState(() => _busy = true);
    try {
      await AppConfig.instance.writeLlmSource(updated);
      await _load();
      if (mounted) {
        context.showAppMessage('已保存代理源${_sourceName(updated)}');
      }
    } catch (error) {
      if (mounted) {
        context.showAppError('保存代理源失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _deleteSource(LlmSource source) async {
    if (_busy) {
      return;
    }
    final boundTo = <LlmAgentId>[
      for (final entry in _bindings.entries)
        if (entry.value == source.id) entry.key,
    ];
    final label = _sourceName(source);
    final confirmed = await showAppConfirm(
      context,
      title: '删除代理源',
      message: boundTo.isEmpty
          ? '确定删除「$label」吗？删除后不可恢复。'
          : '「$label」已绑定到 ${boundTo.map((agent) => agent.label).join('、')}，'
                '删除后这些槽位会回到未绑定状态。确定删除吗？',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    setState(() => _busy = true);
    try {
      await AppConfig.instance.deleteLlmSource(source.id);
      await _load();
      if (mounted) {
        context.showAppMessage('已删除代理源「$label」');
      }
    } catch (error) {
      if (mounted) {
        context.showAppError('删除代理源失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _bindSlot(LlmAgentId agent, String? sourceId) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await AppConfig.instance.bindLlmSlot(agent, sourceId);
      await _load();
      if (mounted) {
        final name = sourceId == null ? null : _sourceName(_sources[sourceId]);
        context.showAppMessage(
          sourceId == null ? '${agent.label}已解除绑定' : '${agent.label}已绑定到$name',
        );
      }
    } catch (error) {
      if (mounted) {
        context.showAppError('更新槽位绑定失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<bool> _ensureUnlockedForEdit() async {
    if (VaultKeyGuard.isUnlocked) {
      return true;
    }
    final unlocked = await widget.onRequestUnlock();
    if (unlocked) {
      await _load();
    }
    return unlocked;
  }

  String _sourceName(LlmSource? source) {
    if (source == null) {
      return '';
    }
    final name = source.name.trim();
    if (name.isNotEmpty) {
      return '「$name」';
    }
    final keys = _sources.keys.toList(growable: false);
    final index = keys.indexOf(source.id);
    return '「源 ${index < 0 ? '?' : index + 1}」';
  }

  static String _newSourceId() {
    final stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    return 'src-$stamp-${Random().nextInt(0x10000).toRadixString(36)}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final metrics = PaneViewport.metricsOf(context);
    final compact = metrics.isCompact;
    return Scaffold(
      backgroundColor: scheme.surface,
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: EdgeInsets.all(compact ? AppSpacing.md : AppSpacing.xl),
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '智能代理',
                        style: TextStyle(
                          fontSize: AppTextSizes.titleLarge,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '上面是内置槽位（聊天理解 / 命令审核），下面是可复用的代理源；'
                        '把代理源拖到槽位卡上完成绑定。Key 由保险箱加密。',
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          height: 1.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const PaneHostActionButtons(),
                const SizedBox(width: AppSpacing.xs),
                FilledButton.icon(
                  onPressed: _busy ? null : () => unawaited(_addSource()),
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('新增代理源'),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xl),
            if (_error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.md),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 16,
                      color: scheme.error,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        _error,
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: scheme.error,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => unawaited(_load()),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
                child: Center(
                  child: AppLoadingIndicator(size: AppLoadingSize.md),
                ),
              )
            else ...[
              _SectionHeader(
                scheme: scheme,
                icon: Icons.dashboard_customize_outlined,
                title: '槽位',
                description: '每个槽位绑定一个代理源；未绑定时回退到旧的 agent 配置。',
              ),
              const SizedBox(height: AppSpacing.md),
              LayoutBuilder(
                builder: (context, constraints) {
                  const gap = AppSpacing.md;
                  final targetWidth = compact ? 240.0 : 380.0;
                  var columns = (constraints.maxWidth / targetWidth).floor();
                  if (columns < 1) columns = 1;
                  if (columns > LlmAgentId.values.length) {
                    columns = LlmAgentId.values.length;
                  }
                  final cardWidth =
                      (constraints.maxWidth - gap * (columns - 1)) / columns;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final agent in LlmAgentId.values)
                        SizedBox(
                          width: cardWidth,
                          child: _SlotCard(
                            scheme: scheme,
                            agent: agent,
                            config: _configs[agent],
                            boundSource: _bindings[agent] == null
                                ? null
                                : _sources[_bindings[agent]!],
                            busy: _busy,
                            onDrop: (sourceId) =>
                                unawaited(_bindSlot(agent, sourceId)),
                            onUnbind: () => unawaited(_bindSlot(agent, null)),
                            onOpenTrace: () => unawaited(_openTrace(agent)),
                          ),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: AppSpacing.xl),
              _SectionHeader(
                scheme: scheme,
                icon: Icons.dns_outlined,
                title: '代理源',
                description: '可复用的接入配置，拖到上方槽位即可绑定；删除会先解除槽位绑定。',
              ),
              const SizedBox(height: AppSpacing.md),
              if (_sources.isEmpty)
                _EmptySourcesCard(scheme: scheme)
              else
                _SourceList(
                  scheme: scheme,
                  sources: _sources,
                  busy: _busy,
                  boundCountOf: _boundCount,
                  sourceNameOf: _sourceName,
                  onEdit: (source) => unawaited(_editSource(source)),
                  onDelete: (source) => unawaited(_deleteSource(source)),
                ),
              const SizedBox(height: AppSpacing.xl),
              _SlotDropTargetsInfo(scheme: scheme),
            ],
          ],
        ),
      ),
    );
  }

  int _boundCount(String sourceId) {
    var count = 0;
    for (final bound in _bindings.values) {
      if (bound == sourceId) {
        count++;
      }
    }
    return count;
  }

  Future<void> _openTrace(LlmAgentId agent) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LlmTracePage(
          onBack: () => Navigator.of(context).pop(),
          filterAgent: agent,
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.scheme,
    required this.icon,
    required this.title,
    required this.description,
  });

  final ColorScheme scheme;
  final IconData icon;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: scheme.primary),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: AppTextSizes.bodyLarge,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                description,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SlotCard extends StatelessWidget {
  const _SlotCard({
    required this.scheme,
    required this.agent,
    required this.config,
    required this.boundSource,
    required this.busy,
    required this.onDrop,
    required this.onUnbind,
    required this.onOpenTrace,
  });

  final ColorScheme scheme;
  final LlmAgentId agent;
  final LlmConfig? config;
  final LlmSource? boundSource;
  final bool busy;

  /// 拖入一张源卡（data = 源 id）时触发。
  final ValueChanged<String> onDrop;
  final VoidCallback onUnbind;
  final VoidCallback onOpenTrace;

  @override
  Widget build(BuildContext context) {
    final bound = boundSource != null;
    return DragTarget<String>(
      onAcceptWithDetails: (details) {
        if (!busy) {
          onDrop(details.data);
        }
      },
      builder: (context, candidate, rejected) {
        final highlighted = candidate.isNotEmpty && !busy;
        return Card(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: highlighted
                ? BorderSide(color: scheme.primary, width: 2)
                : BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.4),
                  ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      agent == LlmAgentId.chat
                          ? Icons.forum_outlined
                          : Icons.fact_check_outlined,
                      size: 18,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        agent.label,
                        style: TextStyle(
                          fontSize: AppTextSizes.bodyLarge,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: onOpenTrace,
                      child: const Text('请求记录'),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                if (bound) ...[
                  _BindingChip(
                    scheme: scheme,
                    label: boundSource!.name.trim().isEmpty
                        ? '已绑定代理源'
                        : '已绑定「${boundSource!.name.trim()}」',
                    onRemove: busy ? null : onUnbind,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '${boundSource!.baseUrl} · ${boundSource!.model}',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ] else ...[
                  Text(
                    config == null
                        ? '未配置（需 API 地址与模型名）'
                        : config!.keyLocked
                        ? '使用旧版 agent 配置（Key 已锁定，解锁保险箱后可用）'
                        : '使用旧版 agent 配置：${config!.baseUrl} · ${config!.model}',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      height: 1.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '把下面的代理源拖到这里完成绑定。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.outline,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _BindingChip extends StatelessWidget {
  const _BindingChip({
    required this.scheme,
    required this.label,
    required this.onRemove,
  });

  final ColorScheme scheme;
  final String label;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurface,
              ),
            ),
          ),
          if (onRemove != null) ...[
            const SizedBox(width: 4),
            InkWell(
              onTap: onRemove,
              customBorder: const CircleBorder(),
              child: Icon(
                Icons.close_rounded,
                size: 14,
                color: scheme.onSurface,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 代理源列表：一张容器卡里的紧凑行，每行独立可拖动（拖到槽位卡完成绑定）。
///
/// 槽位数量固定、要展示绑定详情，用大卡；源是可增长的配置项，用紧凑行收进
/// 一张卡里，避免两种东西同尺寸同形态混在一起显得乱。
class _SourceList extends StatelessWidget {
  const _SourceList({
    required this.scheme,
    required this.sources,
    required this.busy,
    required this.boundCountOf,
    required this.sourceNameOf,
    required this.onEdit,
    required this.onDelete,
  });

  final ColorScheme scheme;
  final Map<String, LlmSource> sources;
  final bool busy;
  final int Function(String sourceId) boundCountOf;
  final String Function(LlmSource? source) sourceNameOf;
  final ValueChanged<LlmSource> onEdit;
  final ValueChanged<LlmSource> onDelete;

  @override
  Widget build(BuildContext context) {
    final ids = sources.keys.toList(growable: false);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < ids.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _buildRow(sources[ids[i]]!, i + 1),
          ],
        ],
      ),
    );
  }

  Widget _buildRow(LlmSource source, int index) {
    return Draggable<String>(
      data: source.id,
      feedback: _DragCardFeedback(scheme: scheme, label: sourceNameOf(source)),
      childWhenDragging: Opacity(
        opacity: 0.4,
        child: _SourceTile(
          scheme: scheme,
          source: source,
          index: index,
          boundCount: boundCountOf(source.id),
          busy: true,
          onEdit: () {},
          onDelete: () {},
        ),
      ),
      child: _SourceTile(
        scheme: scheme,
        source: source,
        index: index,
        boundCount: boundCountOf(source.id),
        busy: busy,
        onEdit: () => onEdit(source),
        onDelete: () => onDelete(source),
      ),
    );
  }
}

/// 代理源的一行：拖拽把手 + 名称/状态 + 地址·模型 + 绑定数 + 编辑/删除。
class _SourceTile extends StatelessWidget {
  const _SourceTile({
    required this.scheme,
    required this.source,
    required this.index,
    required this.boundCount,
    required this.busy,
    required this.onEdit,
    required this.onDelete,
  });

  final ColorScheme scheme;
  final LlmSource source;
  final int index;
  final int boundCount;
  final bool busy;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final title = source.name.trim().isEmpty ? '源 $index' : source.name.trim();
    final stateText = source.keyLocked
        ? 'Key 已锁定'
        : source.isConfigured
        ? (source.hasKey ? '已配置' : '已配置（本地模型）')
        : '未配置';
    final stateColor = source.keyLocked
        ? scheme.outline
        : source.isConfigured
        ? scheme.primary
        : scheme.error;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          Icon(Icons.drag_indicator_rounded, size: 16, color: scheme.outline),
          const SizedBox(width: AppSpacing.sm),
          Icon(Icons.dns_outlined, size: 16, color: scheme.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: AppTextSizes.body,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Text(
                      stateText,
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: stateColor,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${source.baseUrl.isEmpty ? '未填地址' : source.baseUrl} · '
                  '${source.model.isEmpty ? '未选模型' : source.model}',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (boundCount > 0) ...[
            const SizedBox(width: AppSpacing.sm),
            Text(
              '已绑 $boundCount 个槽位',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.primary,
              ),
            ),
          ],
          const SizedBox(width: AppSpacing.sm),
          IconButton(
            tooltip: '编辑代理源',
            onPressed: busy ? null : onEdit,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.edit_outlined, size: 18),
          ),
          IconButton(
            tooltip: '删除代理源',
            onPressed: busy ? null : onDelete,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
          ),
        ],
      ),
    );
  }
}

class _EmptySourcesCard extends StatelessWidget {
  const _EmptySourcesCard({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Row(
          children: [
            Icon(Icons.inbox_outlined, size: 20, color: scheme.outline),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                '还没有代理源：点右上角「新增代理源」创建第一份接入配置。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DragCardFeedback extends StatelessWidget {
  const _DragCardFeedback({required this.scheme, required this.label});

  final ColorScheme scheme;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.drag_indicator_rounded, size: 16, color: scheme.primary),
            const SizedBox(width: 6),
            Text(label, style: TextStyle(fontSize: AppTextSizes.small)),
          ],
        ),
      ),
    );
  }
}

class _SlotDropTargetsInfo extends StatelessWidget {
  const _SlotDropTargetsInfo({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(Icons.info_outline_rounded, size: 16, color: scheme.outline),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            '把代理源拖到槽位卡完成绑定；点槽位上的 ✕ 解除绑定，行内按钮编辑或删除。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}
