import 'package:flutter/material.dart';

import 'package:dobuilder_app_kit/composition/app_scope.dart';
import 'package:dobuilder_app_kit/core/design_tokens.dart';
import 'package:dobuilder_app_kit/core/formatters.dart';
import 'package:dobuilder_task_core/dobuilder_task_core.dart';
import 'package:dobuilder_app_kit/services/automation/task_scheduler.dart';
import 'package:dobuilder_app_kit/widgets/page_header.dart';

/// 分身端的三个只读分区：任务、应用、插件。
///
/// 分身没有编辑入口，也没有交互式运行环境，因此这三页只回答「这台机器上
/// 有什么、开放了哪些动作」，不放新建 / 安装 / 编辑按钮——真正的配置发生在
/// 主力端，分身只执行主终端下发的白名单动作。

/// 任务：分身本机保存的自动化任务与最近/下次触发时间。
class AgentTasksView extends StatelessWidget {
  const AgentTasksView({super.key, required this.scheduler});

  final AutomationTaskScheduler? scheduler;

  @override
  Widget build(BuildContext context) {
    final value = scheduler;
    if (value == null) {
      return const _AgentEmptyView(
        title: '任务',
        subtitle: '分身启动后显示本机保存的任务。',
        icon: Icons.task_alt_outlined,
        message: '分身尚未启动完成。',
      );
    }
    return ListenableBuilder(
      listenable: value,
      builder: (context, _) {
        final records = value.records;
        return Padding(
          padding: AppSpacing.pagePadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              PageHeader(
                title: '任务',
                subtitle:
                    '这些任务保存在分身本机，可被主力端通过 automation.run 触发；'
                    '分身不提供新建与编辑。',
              ),
              const SizedBox(height: AppSpacing.lg),
              Expanded(
                child: records.isEmpty
                    ? const _CenteredHint(
                        icon: Icons.task_alt_outlined,
                        message: '这台分身还没有保存任何任务。',
                      )
                    : ListView.separated(
                        padding: EdgeInsets.zero,
                        itemCount: records.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: AppSpacing.sm),
                        itemBuilder: (context, index) =>
                            _TaskTile(record: records[index]),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TaskTile extends StatelessWidget {
  const _TaskTile({required this.record});

  final AutomationTaskRecord record;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final task = record.task;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(task.name, style: theme.textTheme.titleSmall),
              ),
              if (!task.enabled)
                Text(
                  '已停用',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _describeTrigger(task.trigger),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '上次运行：${record.lastRunAt == null ? '未运行' : formatDateTime(record.lastRunAt!)}'
            '　下次：${task.enabled && record.nextRunAt != null ? formatDateTime(record.nextRunAt!) : '停用'}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (task.capabilities.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                for (final capability in task.capabilities)
                  Chip(
                    label: Text(capability.name),
                    visualDensity: VisualDensity.compact,
                    labelStyle: theme.textTheme.labelSmall,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

String _describeTrigger(AutomationTrigger trigger) {
  return switch (trigger) {
    IntervalTrigger(:final normalizedInterval) =>
      '每 ${normalizedInterval.inMinutes} 分钟',
    DailyTimesTrigger(:final times, :final weekdays) =>
      weekdays.isEmpty
          ? '每天 ${times.join('、')}'
          : '每周 ${weekdays.join('、')} 的 ${times.join('、')}',
  };
}

/// 应用：只显示 daemon 上报的有效调用动作（账号启用 ∩ 平台支持）。
///
/// 这里不再直接读本机应用目录或自己探测安装状态：能力实现只在 daemon 里，
/// UI 只负责渲染 daemon 的结果；未安装的应用仍在清单里，执行时由 daemon 返回
/// `notInstalled`。
class AgentAppsView extends StatefulWidget {
  const AgentAppsView({super.key, required this.loadCapabilities});

  /// 从 daemon 读取能力清单（通常是 `AgentRuntime.capabilities`）。
  final Future<List<Map<String, dynamic>>> Function() loadCapabilities;

  @override
  State<AgentAppsView> createState() => _AgentAppsViewState();
}

class _AgentAppsViewState extends State<AgentAppsView> {
  late Future<List<Map<String, dynamic>>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.loadCapabilities();
  }

  void _reload() {
    setState(() => _future = widget.loadCapabilities());
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }
        if (snapshot.hasError) {
          return _AgentEmptyView(
            title: '应用',
            subtitle: '从 daemon 读取应用能力失败。',
            icon: Icons.inventory_2_outlined,
            message: '${snapshot.error}',
          );
        }
        final groups = _groupInvokeActions(snapshot.data ?? const []);
        return Padding(
          padding: AppSpacing.pagePadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              PageHeader(
                title: '应用',
                subtitle:
                    'daemon 上报的有效动作：账号启用 ∩ 本机安装 ∩ 平台支持；'
                    '执行、安装检测与确认都在 daemon 里。',
                trailing: IconButton(
                  tooltip: '刷新',
                  onPressed: _reload,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Expanded(
                child: groups.isEmpty
                    ? const _AgentEmptyView(
                        title: '应用',
                        subtitle: 'daemon 还没有上报可调用的应用动作。',
                        icon: Icons.inventory_2_outlined,
                        message:
                            '先在主力端「应用」页配置应用；daemon 拉取账号清单后'
                            '会把有效动作显示在这里。',
                      )
                    : ListView.separated(
                        padding: EdgeInsets.zero,
                        itemCount: groups.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: AppSpacing.sm),
                        itemBuilder: (context, index) {
                          final entry = groups.entries.elementAt(index);
                          return _AgentAppTile(
                            appId: entry.key,
                            actions: entry.value,
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 把 `app.invoke.actions` 按应用 id 分组；没有 app.invoke 时返回空。
  Map<String, List<Map<String, dynamic>>> _groupInvokeActions(
    List<Map<String, dynamic>> capabilities,
  ) {
    Map<String, dynamic>? invoke;
    for (final capability in capabilities) {
      if (capability['id'] == 'app.invoke') {
        invoke = capability;
        break;
      }
    }
    final rawActions = invoke?['actions'];
    final groups = <String, List<Map<String, dynamic>>>{};
    if (rawActions is! List) {
      return groups;
    }
    for (final item in rawActions) {
      if (item is! Map) {
        continue;
      }
      final action = Map<String, dynamic>.from(item);
      final id = '${action['id'] ?? ''}';
      final appId = id.split('.').first;
      if (appId.isEmpty) {
        continue;
      }
      groups.putIfAbsent(appId, () => <Map<String, dynamic>>[]).add(action);
    }
    return groups;
  }
}

class _AgentAppTile extends StatelessWidget {
  const _AgentAppTile({required this.appId, required this.actions});

  final String appId;
  final List<Map<String, dynamic>> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 名称与说明只来自应用目录：已订阅应用优先，未订阅时读目录定义。
    final store = AppScope.maybeOf(context)?.appCatalog;
    final app = store?.appById(appId);
    final definition = store?.definitionOf(appId);
    final appName = app?.name ?? definition?.name ?? appId;
    final appDescription =
        app?.description ??
        definition?.description ??
        '应用目录里没有这个 id，可能来自旧 daemon。';
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(child: Text(appName, style: theme.textTheme.titleSmall)),
              Text(
                '${actions.length} 个动作',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            appDescription,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          for (final action in actions)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '${action['id']}：${action['description'] ?? ''}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

/// 插件：只显示 daemon 上报的 `plugin.invoke.actions`。
///
/// 与「应用」页同一口径：UI 不再扫描本机插件注册表，是否可用、哪些动作
/// 开放都由 daemon 决定。
class AgentPluginsView extends StatefulWidget {
  const AgentPluginsView({super.key, required this.loadCapabilities});

  final Future<List<Map<String, dynamic>>> Function() loadCapabilities;

  @override
  State<AgentPluginsView> createState() => _AgentPluginsViewState();
}

class _AgentPluginsViewState extends State<AgentPluginsView> {
  late Future<List<Map<String, dynamic>>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.loadCapabilities();
  }

  void _reload() {
    setState(() => _future = widget.loadCapabilities());
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }
        if (snapshot.hasError) {
          return _AgentEmptyView(
            title: '插件',
            subtitle: '从 daemon 读取插件动作失败。',
            icon: Icons.extension_outlined,
            message: '${snapshot.error}',
          );
        }
        final actions = _pluginActions(snapshot.data ?? const []);
        return Padding(
          padding: AppSpacing.pagePadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              PageHeader(
                title: '插件',
                subtitle: 'daemon 上报的只读插件动作；执行、兼容性与截断都在 daemon 里。',
                trailing: IconButton(
                  tooltip: '刷新',
                  onPressed: _reload,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Expanded(
                child: actions.isEmpty
                    ? const _AgentEmptyView(
                        title: '插件',
                        subtitle: 'daemon 还没有上报插件动作。',
                        icon: Icons.extension_outlined,
                        message: '插件动作由 daemon 注册；启动 serve 后刷新即可看到。',
                      )
                    : ListView.separated(
                        padding: EdgeInsets.zero,
                        itemCount: actions.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: AppSpacing.sm),
                        itemBuilder: (context, index) =>
                            _PluginTile(action: actions[index]),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  List<Map<String, dynamic>> _pluginActions(
    List<Map<String, dynamic>> capabilities,
  ) {
    for (final capability in capabilities) {
      if (capability['id'] != 'plugin.invoke') {
        continue;
      }
      final raw = capability['actions'];
      if (raw is! List) {
        return const <Map<String, dynamic>>[];
      }
      return <Map<String, dynamic>>[
        for (final item in raw)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    }
    return const <Map<String, dynamic>>[];
  }
}

class _PluginTile extends StatelessWidget {
  const _PluginTile({required this.action});

  final Map<String, dynamic> action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final parameters = action['parameters'];
    final properties = parameters is Map ? parameters['properties'] : null;
    final args = properties is Map && properties.isNotEmpty
        ? properties.keys.map((key) => '$key').join('、')
        : '无参数';
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('${action['id'] ?? ''}', style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Text(
            '${action['description'] ?? ''}',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          Text(
            '参数：$args',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentEmptyView extends StatelessWidget {
  const _AgentEmptyView({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.message,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PageHeader(title: title, subtitle: subtitle),
          const SizedBox(height: AppSpacing.lg),
          Expanded(
            child: _CenteredHint(icon: icon, message: message),
          ),
        ],
      ),
    );
  }
}

class _CenteredHint extends StatelessWidget {
  const _CenteredHint({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 32, color: scheme.outline),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
