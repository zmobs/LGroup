import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/models/llm_agent.dart';
import 'package:lgroup_app_kit/models/llm_usage.dart';
import 'package:lgroup_app_kit/services/llm/llm_trace.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';

/// 「大模型请求」页：左边是每一次请求，右边是这次请求的 prompt 与模型返回。
///
/// 排查机器人回答异常（没调工具、答非所问、报错）时不用再猜模型看到了什么，
/// 这里能直接看到实发的 system / 用户指令 / 工具定义 / 原始返回。
///
/// [filterAgent] 非空时只显示这个 agent 的记录（设置页每张卡各开一个入口）。
class LlmTracePage extends StatefulWidget {
  const LlmTracePage({super.key, required this.onBack, this.filterAgent});

  /// 只看某个内置 agent 的请求；为空时显示全部。
  final LlmAgentId? filterAgent;

  final VoidCallback onBack;

  @override
  State<LlmTracePage> createState() => _LlmTracePageState();
}

class _LlmTracePageState extends State<LlmTracePage> {
  String? _selectedId;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(scheme),
          const SizedBox(height: AppSpacing.lg),
          Expanded(
            child: ListenableBuilder(
              listenable: LlmTraceStore.instance,
              builder: (context, _) {
                final all = LlmTraceStore.instance.entries;
                final filter = widget.filterAgent;
                final entries = filter == null
                    ? all
                    : all
                          .where((entry) => entry.agent == filter)
                          .toList(growable: false);
                if (entries.isEmpty) {
                  return _buildEmpty();
                }
                final selected = _selectedEntry(entries);
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: 340,
                      child: _buildList(scheme, entries, selected),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(child: _buildDetail(scheme, selected)),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(ColorScheme scheme) {
    final path = LlmTraceStore.instance.filePath;
    return Row(
      children: [
        IconButton(
          onPressed: widget.onBack,
          icon: const Icon(Icons.arrow_back_rounded, size: 20),
          style: IconButton.styleFrom(
            backgroundColor: scheme.surfaceContainerHigh,
            foregroundColor: scheme.onSurfaceVariant,
          ),
          tooltip: '返回',
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.filterAgent == null
                    ? '大模型请求'
                    : '大模型请求 · ${widget.filterAgent!.label}',
                style: TextStyle(
                  fontSize: AppTextSizes.headline,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                path == null
                    ? '记录每次请求的消息、工具、token 与返回，最多保留 ${LlmTraceStore.maxEntries} 条'
                    : '记录每次请求的消息、工具、token 与返回，落盘于 $path',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
        ),
        TextButton.icon(
          onPressed: () => unawaited(_clear()),
          icon: const Icon(Icons.delete_sweep_rounded, size: 17),
          label: const Text('清空'),
        ),
      ],
    );
  }

  Widget _buildEmpty() {
    final agent = widget.filterAgent;
    return EmptyState(
      icon: Icons.manage_search_rounded,
      title: agent == null ? '还没有请求记录' : '「${agent.label}」还没有请求记录',
      message: agent == null
          ? '在聊天室 @ 机器人、派发任务或触发自动审批后，'
                '这里会按时间倒序显示每次请求的 prompt 与模型返回。'
          : '这个 agent 被调用后，每次请求的 prompt 与模型返回都会出现在这里；'
                '另一张卡可以查看它自己的记录。',
    );
  }

  Widget _buildList(
    ColorScheme scheme,
    List<LlmTraceEntry> entries,
    LlmTraceEntry selected,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _TraceStatsBar(entries: entries),
          Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.3),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
              itemCount: entries.length,
              itemBuilder: (context, index) {
                final entry = entries[index];
                return _TraceListItem(
                  entry: entry,
                  selected: entry.id == selected.id,
                  onTap: () => setState(() => _selectedId = entry.id),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDetail(ColorScheme scheme, LlmTraceEntry entry) {
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.md,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${entry.source} · ${_formatTime(entry.startedAt)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.title,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => unawaited(_copyEntry(entry)),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('复制记录'),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.35),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                _buildOverview(scheme, entry),
                if (entry.error != null) ...[
                  const SizedBox(height: AppSpacing.lg),
                  _buildError(scheme, entry),
                ],
                const SizedBox(height: AppSpacing.lg),
                _Section(
                  title: '发给模型的消息（${entry.messages.length}）',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final message in entry.messages) ...[
                        _MessageCard(message: message),
                        const SizedBox(height: AppSpacing.sm),
                      ],
                    ],
                  ),
                ),
                if (entry.tools.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.lg),
                  _Section(
                    title: '可用工具（${entry.tools.length}）',
                    child: _JsonBlock(
                      json: _pretty(entry.tools),
                      maxHeight: 320,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.lg),
                _Section(
                  title: '模型返回',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if ((entry.content ?? '').trim().isEmpty)
                        Text(
                          entry.toolCalls.isEmpty
                              ? '（本轮没有文本内容）'
                              : '（本轮只发起了工具调用，没有文本回复）',
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.8,
                            ),
                          ),
                        )
                      else
                        SelectableText(
                          entry.content!.trim(),
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            height: 1.6,
                            color: scheme.onSurface,
                          ),
                        ),
                      for (final call in entry.toolCalls) ...[
                        const SizedBox(height: AppSpacing.md),
                        _ToolCallCard(call: call),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                _Section(
                  title: '原始 JSON',
                  child: _JsonBlock(
                    json: _pretty(entry.toJson()),
                    maxHeight: 420,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOverview(ColorScheme scheme, LlmTraceEntry entry) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Column(
        children: [
          _InfoRow(label: '模型', value: entry.model),
          _InfoRow(label: '接口', value: entry.endpoint),
          _InfoRow(
            label: '状态',
            value: entry.failed
                ? '失败${entry.statusCode == null ? '' : '（HTTP ${entry.statusCode}）'}'
                : '成功${entry.statusCode == null ? '' : '（HTTP ${entry.statusCode}）'}',
            valueColor: entry.failed ? AppColors.danger(scheme) : null,
          ),
          _InfoRow(label: '耗时', value: '${entry.durationMs} ms'),
          _InfoRow(
            label: 'Prompt',
            value: '${entry.promptChars} 字符 · ${entry.messages.length} 条消息',
          ),
          _InfoRow(label: 'Token', value: _usageText(entry.usage)),
        ],
      ),
    );
  }

  /// Token 行的完整说明：输入 / 输出 / 合计 / 缓存 / 推理，估算时明确标注。
  static String _usageText(LlmUsage? usage) {
    if (usage == null) {
      return '—';
    }
    final parts = <String>[];
    if (usage.inputTokens != null) {
      parts.add('输入 ${_formatTokens(usage.inputTokens)}');
    }
    if (usage.outputTokens != null) {
      parts.add('输出 ${_formatTokens(usage.outputTokens)}');
    }
    final total = usage.combinedTotal;
    if (total != null) {
      parts.add('合计 ${_formatTokens(total)}');
    }
    if (usage.cachedInputTokens != null) {
      parts.add('缓存命中 ${_formatTokens(usage.cachedInputTokens)}');
    }
    if (usage.reasoningTokens != null) {
      parts.add('推理 ${_formatTokens(usage.reasoningTokens)}');
    }
    if (parts.isEmpty) {
      return '—';
    }
    return '${parts.join(' · ')}${usage.estimated ? '（估算）' : ''}';
  }

  /// 大数字缩写成 1.2k / 3.4m，避免表格里一串数字看不过来。
  static String _formatTokens(int? value) {
    if (value == null) {
      return '—';
    }
    if (value >= 1000000) {
      return '${(value / 1000000).toStringAsFixed(1)}m';
    }
    if (value >= 1000) {
      return '${(value / 1000).toStringAsFixed(1)}k';
    }
    return '$value';
  }

  Widget _buildError(ColorScheme scheme, LlmTraceEntry entry) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.danger(scheme).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(
          color: AppColors.danger(scheme).withValues(alpha: 0.35),
        ),
      ),
      child: SelectableText(
        entry.error!,
        style: TextStyle(
          fontSize: AppTextSizes.body,
          height: 1.55,
          color: AppColors.danger(scheme),
        ),
      ),
    );
  }

  LlmTraceEntry _selectedEntry(List<LlmTraceEntry> entries) {
    final id = _selectedId;
    if (id != null) {
      for (final entry in entries) {
        if (entry.id == id) {
          return entry;
        }
      }
    }
    return entries.first;
  }

  Future<void> _clear() async {
    final count = LlmTraceStore.instance.entries.length;
    if (count == 0) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '清空请求记录？',
      message: '会删除本地保存的 $count 条大模型请求记录，删除后无法恢复。',
      actionLabel: '清空',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await LlmTraceStore.instance.clear();
    if (!mounted) {
      return;
    }
    setState(() => _selectedId = null);
    context.showAppMessage('请求记录已清空');
  }

  Future<void> _copyEntry(LlmTraceEntry entry) async {
    await Clipboard.setData(ClipboardData(text: _pretty(entry.toJson())));
    if (!mounted) {
      return;
    }
    context.showAppMessage('已复制这次请求的完整记录');
  }

  static String _pretty(Object? value) {
    try {
      return const JsonEncoder.withIndent('  ').convert(value);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'LlmTrace',
        '格式化请求记录失败，回退为字符串',
        error: error,
        stackTrace: stackTrace,
      );
      return '$value';
    }
  }

  static String _formatTime(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    final now = DateTime.now();
    final sameDay =
        now.year == time.year && now.month == time.month && now.day == time.day;
    final clock = '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
    if (sameDay) {
      return clock;
    }
    return '${two(time.month)}-${two(time.day)} $clock';
  }
}

class _TraceListItem extends StatelessWidget {
  const _TraceListItem({
    required this.entry,
    required this.selected,
    required this.onTap,
  });

  final LlmTraceEntry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final statusColor = entry.failed
        ? AppColors.danger(scheme)
        : AppColors.success(scheme);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: 2,
      ),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.1)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadii.sm),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.sm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: statusColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Text(
                      _LlmTracePageState._formatTime(entry.startedAt),
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${entry.durationMs} ms',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  entry.source,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: entry.failed
                        ? AppColors.danger(scheme)
                        : scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _subtitle(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _subtitle() {
    final usage = entry.usage;
    final tokens = usage == null || usage.isEmpty
        ? null
        : '↑${_LlmTracePageState._formatTokens(usage.inputTokens)}'
              ' ↓${_LlmTracePageState._formatTokens(usage.outputTokens)}'
              '${usage.estimated ? '（估算）' : ''}';
    final parts = <String>[
      if (entry.model.isNotEmpty) entry.model,
      ?tokens,
      '${entry.tools.length} 个工具',
    ];
    return parts.join(' · ');
  }
}

/// 列表顶部的汇总条：当前保留的记录一共吃了多少 token。
class _TraceStatsBar extends StatelessWidget {
  const _TraceStatsBar({required this.entries});

  final List<LlmTraceEntry> entries;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    var input = 0;
    var output = 0;
    var estimated = 0;
    var tracked = 0;
    for (final entry in entries) {
      final usage = entry.usage;
      if (usage == null) {
        continue;
      }
      tracked++;
      input += usage.inputTokens ?? 0;
      output += usage.outputTokens ?? 0;
      if (usage.estimated) {
        estimated++;
      }
    }
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.8);
    final summary = tracked == 0
        ? '${entries.length} 次请求 · 暂无 token 记录'
        : '${entries.length} 次请求 · 输入 '
              '${_LlmTracePageState._formatTokens(input)} · 输出 '
              '${_LlmTracePageState._formatTokens(output)}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            summary,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
          if (estimated > 0) ...[
            const SizedBox(height: 2),
            Text(
              '其中 $estimated 次服务端未返回 usage，按字符估算',
              style: TextStyle(fontSize: AppTextSizes.caption, color: muted),
            ),
          ],
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: AppTextSizes.title,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        child,
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value, this.valueColor});

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value.isEmpty ? '—' : value,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: valueColor ?? scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MessageCard extends StatelessWidget {
  const _MessageCard({required this.message});

  final Map<String, dynamic> message;

  static const Map<String, String> _roleLabels = <String, String>{
    'system': '系统提示',
    'user': '用户指令',
    'assistant': '模型回复',
    'tool': '工具结果',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final role = '${message['role'] ?? ''}';
    final text = '${message['content'] ?? ''}';
    final toolCallId = '${message['tool_call_id'] ?? ''}';
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: 1,
                ),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                ),
                child: Text(
                  _roleLabels[role] ?? (role.isEmpty ? '未知角色' : role),
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    fontWeight: FontWeight.w600,
                    color: scheme.primary,
                  ),
                ),
              ),
              if (toolCallId.isNotEmpty) ...[
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    toolCallId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          SelectableText(
            text.isEmpty ? '（空）' : text,
            style: TextStyle(
              fontSize: AppTextSizes.body,
              height: 1.55,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

class _ToolCallCard extends StatelessWidget {
  const _ToolCallCard({required this.call});

  final Map<String, dynamic> call;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = '${call['name'] ?? ''}';
    final arguments = call['arguments'];
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.extension_rounded,
                size: 15,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                name.isEmpty ? '工具调用' : name,
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          SelectableText(
            arguments is String && arguments.trim().isNotEmpty
                ? arguments
                : '（无参数）',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              height: 1.5,
              fontFamily: 'Consolas',
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _JsonBlock extends StatelessWidget {
  const _JsonBlock({required this.json, required this.maxHeight});

  final String json;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.3)),
      ),
      child: SingleChildScrollView(
        child: SelectableText(
          json,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            height: 1.5,
            fontFamily: 'Consolas',
            color: scheme.onSurface,
          ),
        ),
      ),
    );
  }
}
