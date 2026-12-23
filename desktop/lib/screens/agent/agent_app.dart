import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/core/secret_protector.dart';
import 'package:lgroup_app_kit/services/agent/agent_daemon_bridge.dart';
import 'package:lgroup_app_kit/services/agent/agent_runtime.dart';
import 'package:lgroup_app_kit/services/agent/agent_settings.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_catalog.dart';
import 'package:lgroup_app_kit/services/chat/remote_bot_agent.dart';
import 'package:lgroup_app_kit/services/chat/system_power.dart';
import 'package:lgroup_app_kit/services/tray_service.dart';
import 'package:lgroup_app_kit/widgets/agent_capability_dialog.dart';
import 'package:lgroup_app_kit/widgets/app_sidebar.dart';

import '../capability_docs_page.dart';
import '../chat_page.dart';
import 'agent_pairing_view.dart';

/// 分身端的唯一界面：左侧栏只有「分身对话」一个入口。
///
/// 分身是执行节点，不再提供工程 / 插件 / 应用 / 任务中心等浏览型一级导航；
/// 本机运行状态、派发任务、定时任务与能力清单都收在设置页（侧栏底部齿轮）。
/// 配对、收任务和回结果都走分身对话，不能隐藏。
class AgentApp extends StatelessWidget {
  const AgentApp({
    super.key,
    required this.runtime,
    required this.settings,
    this.startupWarning,
  });

  final AgentRuntime runtime;
  final AgentSettings settings;

  /// 启动阶段的可降级问题（例如钥匙串不可用），在界面顶部提示，不阻断运行。
  final String? startupWarning;

  @override
  Widget build(BuildContext context) {
    final theme = ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2563EB)),
      useMaterial3: true,
    );
    return MaterialApp(
      title: 'LGroup 分身',
      theme: theme,
      debugShowCheckedModeBanner: false,
      home: _AgentShell(
        runtime: runtime,
        settings: settings,
        startupWarning: startupWarning,
      ),
    );
  }
}

class _AgentShell extends StatefulWidget {
  const _AgentShell({
    required this.runtime,
    required this.settings,
    this.startupWarning,
  });

  final AgentRuntime runtime;
  final AgentSettings settings;
  final String? startupWarning;

  @override
  State<_AgentShell> createState() => _AgentShellState();
}

class _AgentShellState extends State<_AgentShell> {
  /// 分身端的分区顺序固定，取自分身侧栏的数据源，不另写一份常量。
  static final List<NavSectionId> _order = <NavSectionId>[
    for (final section in kSatelliteNavSections) section.id,
  ];

  NavSectionId _selected = NavSectionId.cloud;

  /// 凭据版本号：配对成功时自增，用来重建云端页。
  ///
  /// [ChatPage] 在 initState 里读凭据决定走「配对」还是「聊天」，凭据在同一
  /// 个页面实例内变化不会触发它重新判断，所以这里换 key 强制重建。
  int _credentialEpoch = 0;

  @override
  void initState() {
    super.initState();
    // daemon 晚启动/中途退出时自动在「错误态 ↔ 控制台」之间切换。
    widget.runtime.daemonAvailability.addListener(_handleDaemonAvailability);
  }

  @override
  void dispose() {
    widget.runtime.daemonAvailability.removeListener(_handleDaemonAvailability);
    super.dispose();
  }

  void _handleDaemonAvailability() {
    if (mounted) {
      setState(() {});
    }
  }

  void _select(NavSectionId id) {
    if (_selected == id) {
      return;
    }
    setState(() => _selected = id);
  }

  /// 手动重探一次 daemon：成功后整窗自动恢复，失败刷新错误码与诊断。
  Future<void> _retryDaemon() async {
    final running = await widget.runtime.refreshDaemonPresence();
    if (!mounted) {
      return;
    }
    setState(() {});
    if (!running) {
      context.showAppError(
        '仍未连接到本机 daemon：'
        '${widget.runtime.daemonProbe.code ?? 'AGENT_DAEMON_NOT_RUNNING'}',
      );
    }
  }

  void _openSettings() {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AgentSettingsPage(
            runtime: widget.runtime,
            settings: widget.settings,
            startupWarning: widget.startupWarning,
          ),
        ),
      ),
    );
  }

  Widget _buildSectionPage(NavSectionId id) {
    // daemon 是分身的硬依赖：不可用时任何分区都不提供本地降级路径，
    // 聊天、任务、能力全部关掉，只显示错误码、诊断与重试。
    if (widget.runtime.isDaemonUnavailable) {
      return _DaemonUnavailableView(
        runtime: widget.runtime,
        onRetry: _retryDaemon,
      );
    }
    final active = _selected == id;
    return switch (id) {
      NavSectionId.cloud => ChatPage(
        // 配对成功后凭据才出现，靠 epoch 重建本页让它重新读凭据进聊天状态。
        key: ValueKey<int>(_credentialEpoch),
        dataDirectory: widget.runtime.dataDirectory,
        projectRepository: widget.runtime.projectRepository,
        isActive: active,
        // 只有 daemon 在线（或显式打开内嵌执行的逃生路径）才有控制器；
        // 默认形态下没有 daemon 时上面已经整窗拦截，不会走到这里。
        sharedChatService: widget.runtime.chatController,
        // 分身的终端身份由主终端配对下发，不能在这台机器上自行申领。
        autoProvision: false,
        noCredentialsView: AgentPairingView(
          runtime: widget.runtime,
          onPaired: () => setState(() => _credentialEpoch += 1),
        ),
      ),
      _ => const SizedBox.shrink(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppSidebar(
            selectedId: _selected,
            onSelected: _select,
            sections: kSatelliteNavSections,
            onOpenSettings: _openSettings,
            brandLabel: '分身',
          ),
          Expanded(
            child: Container(
              color: scheme.surface,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (widget.startupWarning != null)
                    ValueListenableBuilder<bool>(
                      valueListenable: SecretProtector.masterKeyAvailable,
                      builder: (context, keyReady, _) => keyReady
                          ? const SizedBox.shrink()
                          : Padding(
                              padding: const EdgeInsets.fromLTRB(
                                AppSpacing.page,
                                AppSpacing.lg,
                                AppSpacing.page,
                                0,
                              ),
                              child: _WarningBanner(
                                message: widget.startupWarning!,
                              ),
                            ),
                    ),
                  if (widget.runtime.isDaemonConsole)
                    const Padding(
                      padding: EdgeInsets.fromLTRB(
                        AppSpacing.page,
                        AppSpacing.lg,
                        AppSpacing.page,
                        0,
                      ),
                      child: _WarningBanner(
                        message:
                            '这台机器由 dobuilder-agent 常驻执行任务，本窗口只做前端：'
                            '任务、状态与聊天都来自 daemon，关掉窗口仍会继续在后台收发消息。',
                      ),
                    ),
                  Expanded(
                    child: IndexedStack(
                      index: _order.indexOf(_selected),
                      children: <Widget>[
                        for (final id in _order) _buildSectionPage(id),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 设置页：运行状态、接入配置、大模型与边界说明。
///
/// 从原来的「唯一界面」降级为侧栏齿轮里的一页，内容与逻辑保持不变。
class AgentSettingsPage extends StatefulWidget {
  const AgentSettingsPage({
    super.key,
    required this.runtime,
    required this.settings,
    this.startupWarning,
  });

  final AgentRuntime runtime;
  final AgentSettings settings;
  final String? startupWarning;

  @override
  State<AgentSettingsPage> createState() => _AgentSettingsPageState();
}

class _AgentSettingsPageState extends State<AgentSettingsPage> {
  AgentStatus? _status;
  Timer? _timer;

  /// 控制台模式下的 daemon 日志尾部；本地执行模式恒为空。
  List<String> _daemonLogs = const <String>[];

  /// daemon 的「允许主端键鼠接管」开关；本地执行模式恒为 false。
  bool _deskflowAllow = false;
  bool _deskflowBusy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _timer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_refreshStatus()),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final status = await widget.runtime.status();
    final logs = widget.runtime.isDaemonConsole
        ? await widget.runtime.consoleLogs(limit: 80)
        : const <String>[];
    var deskflowAllow = false;
    if (widget.runtime.isDaemonConsole) {
      final bridge = widget.runtime.daemonProbe.bridge;
      if (bridge != null) {
        try {
          final settings = await bridge.settings();
          deskflowAllow = settings['deskflowAllow'] == true;
        } catch (_) {
          // daemon 暂时不可用时保持关闭；下一次刷新再读。
        }
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _status = status;
      _daemonLogs = logs;
      _deskflowAllow = deskflowAllow;
    });
  }

  Future<void> _toggleDeskflow(bool value) async {
    final bridge = widget.runtime.daemonProbe.bridge;
    if (bridge == null) {
      context.showAppError('daemon 未运行，无法修改键鼠开关。');
      return;
    }
    setState(() {
      _deskflowBusy = true;
      _deskflowAllow = value;
    });
    try {
      await bridge.setDeskflowAllow(value);
    } catch (error) {
      if (mounted) {
        setState(() => _deskflowAllow = !value);
        context.showAppError('保存键鼠开关失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _deskflowBusy = false);
      }
    }
  }

  Future<void> _refreshDaemonLogs() async {
    final logs = await widget.runtime.consoleLogs(limit: 80);
    if (!mounted) {
      return;
    }
    setState(() => _daemonLogs = logs);
  }

  Future<void> _refreshStatus() async {
    final status = await widget.runtime.status();
    if (!mounted) {
      return;
    }
    setState(() => _status = status);
  }

  Future<void> _openLogs() async {
    final directory = AppLogger.instance.directoryPath;
    if (directory == null) {
      return;
    }
    if (Platform.isMacOS) {
      await Process.run('open', <String>[directory]);
    }
  }

  /// 打开 macOS 隐私设置的指定面板（辅助功能 / 输入监控）。
  Future<void> _openPrivacyPane(String pane) async {
    if (!Platform.isMacOS) {
      return;
    }
    await Process.run('open', <String>[
      'x-apple.systempreferences:com.apple.preference.security?$pane',
    ]);
  }

  /// 控制台直接调用 daemon 能力：写操作在弹窗里二次确认后才带 confirmed。
  Future<void> _openCapabilities() async {
    await showAgentCapabilityDialog(
      context,
      load: widget.runtime.capabilities,
      loadCatalog: widget.runtime.capabilityCatalog,
      invoke:
          (
            String id, {
            Map<String, dynamic> args = const <String, dynamic>{},
            bool confirmed = false,
          }) => widget.runtime.invokeCapability(
            id,
            args: args,
            confirmed: confirmed,
          ),
    );
  }

  /// 打开能力手册整页：目录来自本机 daemon 上报的 cube 能力。
  Future<void> _openCapabilityDocs() async {
    await showCapabilityDocsPage(
      context,
      loadCatalog: widget.runtime.capabilityCatalog,
      emptyMessage:
          '本机 daemon 还没有上报能力目录。启动 daemon 后刷新，'
          '或在设置里查看运行状态。',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('LGroup 分身'),
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _StatusChip(connected: _status?.connected ?? false),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: <Widget>[
          if (widget.startupWarning != null)
            ValueListenableBuilder<bool>(
              valueListenable: SecretProtector.masterKeyAvailable,
              builder: (context, keyReady, _) => keyReady
                  ? const SizedBox.shrink()
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _WarningBanner(message: widget.startupWarning!),
                        const SizedBox(height: 16),
                      ],
                    ),
            ),
          if (widget.runtime.isDaemonUnavailable) ...<Widget>[
            _ErrorBanner(
              message:
                  '分身不可用（${widget.runtime.daemonProbe.code}）：'
                  '${widget.runtime.daemonProbe.message}。'
                  '聊天与执行都必须经本机 daemon，启动 dobuilder-agent serve 后'
                  '窗口会自动恢复；本窗口不提供本地降级通道。',
            ),
            const SizedBox(height: 16),
          ],
          _OverviewCard(status: _status),
          const SizedBox(height: 16),
          if (Platform.isMacOS) const _PowerPermissionCard(),
          if (Platform.isMacOS) const SizedBox(height: 16),
          ValueListenableBuilder<List<AgentTaskRecord>>(
            valueListenable: widget.runtime.tasks,
            builder: (context, tasks, _) => _Section(
              title: '任务工作台',
              subtitle:
                  '主力端派发的结构化任务会出现在这里；排队中可以直接取消，'
                  '失败的只读任务可在本机重试（结果只记录在本机）。',
              children: <Widget>[
                if (tasks.isEmpty)
                  Text(
                    '还没有任务。',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  )
                else
                  for (final task in tasks)
                    _TaskTile(
                      record: task,
                      showActions: widget.runtime.canControlTasks,
                      onCancel: () => widget.runtime.cancelTask(task.taskId),
                      onRetry: () => widget.runtime.retryTask(task.taskId),
                    ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          // 本机定时任务从侧栏挪到这里：分身只执行，不提供新建与编辑。
          _Section(
            title: '本机定时任务',
            subtitle:
                '这台分身上保存的定时任务，可被主力端触发；这里只读，'
                '新建与编辑在主力端完成。',
            children: <Widget>[
              if (widget.runtime.scheduler == null)
                Text(
                  '分身尚未启动完成。',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                )
              else
                ListenableBuilder(
                  listenable: widget.runtime.scheduler!,
                  builder: (context, _) {
                    final records = widget.runtime.scheduler!.records;
                    if (records.isEmpty) {
                      return Text(
                        '这台分身还没有保存任何任务。',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        for (final record in records)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(
                              Icons.schedule_outlined,
                              size: 18,
                            ),
                            title: Text(record.task.name),
                            subtitle: Text(
                              '上次：${record.lastRunAt == null ? '未运行' : formatDateTime(record.lastRunAt!)}'
                              '　下次：${record.task.enabled && record.nextRunAt != null ? formatDateTime(record.nextRunAt!) : '停用'}',
                            ),
                            dense: true,
                          ),
                      ],
                    );
                  },
                ),
            ],
          ),
          if (widget.runtime.isDaemonConsole) ...<Widget>[
            const SizedBox(height: 16),
            _Section(
              title: '键鼠共享',
              subtitle:
                  '允许主端在局域网内用它的键盘鼠标接管本机；'
                  '需要主端与分身都安装 Deskflow，且在同一局域网。',
              action: Platform.isMacOS
                  ? TextButton.icon(
                      onPressed: () =>
                          unawaited(_openPrivacyPane('Privacy_Accessibility')),
                      icon: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: const Text('辅助功能设置'),
                    )
                  : null,
              children: <Widget>[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('允许主端键鼠接管本机'),
                  subtitle: const Text('关闭时主端派发的被控启动会被本机拒绝。'),
                  value: _deskflowAllow,
                  onChanged: _deskflowBusy
                      ? null
                      : (value) => unawaited(_toggleDeskflow(value)),
                ),
                if (Platform.isMacOS)
                  Text(
                    '首次使用前，请在「隐私与安全性」给 Deskflow 授予'
                    '辅助功能与输入监控；否则被控能启动但无法注入键鼠。',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            _Section(
              title: '本机能力',
              subtitle:
                  'daemon 实际注册的能力清单；可以直接调用，写操作会先弹一次确认。'
                  '能力实现只在 daemon 里，UI 不再保留自己的执行路径。',
              action: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  TextButton.icon(
                    onPressed: () => unawaited(_openCapabilityDocs()),
                    icon: const Icon(Icons.menu_book_outlined),
                    label: const Text('能力手册'),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  TextButton.icon(
                    onPressed: () => unawaited(_openCapabilities()),
                    icon: const Icon(Icons.tune_rounded),
                    label: const Text('查看能力'),
                  ),
                ],
              ),
              children: const <Widget>[],
            ),
            const SizedBox(height: 16),
            _Section(
              title: 'daemon 日志',
              subtitle:
                  '本机常驻进程最近的日志尾部；完整日志在 daemon 自己的 journald/文件里。'
                  '这里只读，不提供清空/下载。',
              action: TextButton.icon(
                onPressed: () => unawaited(_refreshDaemonLogs()),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('刷新'),
              ),
              children: <Widget>[
                if (_daemonLogs.isEmpty)
                  Text(
                    '还没有日志。',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  )
                else
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: SelectableText(
                      _daemonLogs.join('\n'),
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(fontFamily: 'monospace', height: 1.4),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          const _Section(
            title: '边界',
            subtitle:
                '分身不持有主力端数据：没有日记、相册、密码库，也不参与备份与恢复。'
                '工程页只看 Mac 本机磁盘上的目录，清单与执行记录存在分身自己的目录里。',
            children: <Widget>[],
          ),
          const SizedBox(height: 20),
          Row(
            children: <Widget>[
              TextButton.icon(
                onPressed: _openLogs,
                icon: const Icon(Icons.receipt_long_outlined),
                label: const Text('打开日志目录'),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () => TrayService.instance.exitApp(),
                icon: const Icon(Icons.power_settings_new_rounded),
                label: const Text('退出分身'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.connected});

  final bool connected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = connected ? const Color(0xFF16A34A) : scheme.outline;
    return Chip(
      avatar: Icon(Icons.circle, size: 10, color: color),
      label: Text(connected ? '已连接' : '未连接'),
      visualDensity: VisualDensity.compact,
    );
  }
}

class _OverviewCard extends StatelessWidget {
  const _OverviewCard({required this.status});

  final AgentStatus? status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = status;
    final rows = <(String, String)>[
      (
        '终端 ID',
        value == null || value.terminalId.isEmpty ? '未申领' : value.terminalId,
      ),
      ('设备名', value?.displayName ?? '-'),
      ('本机提醒', '${value?.reminderCount ?? 0} 条'),
    ];
    return Card(
      elevation: 0,
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('运行状态', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SizedBox(width: 76, child: Text(row.$1)),
                    Expanded(child: SelectableText(row.$2)),
                  ],
                ),
              ),
            if (value != null && value.capabilities.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Text('已开放能力', style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  for (final id in value.capabilities)
                    Chip(
                      label: Text(id),
                      visualDensity: VisualDensity.compact,
                      labelStyle: Theme.of(context).textTheme.labelSmall,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.subtitle,
    required this.children,
    this.action,
  });

  final String title;
  final String subtitle;
  final List<Widget> children;

  /// 卡片右上角的操作（例如「刷新」）；不需要就不传。
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(title, style: theme.textTheme.titleMedium),
                ),
                if (action != null) ?action,
              ],
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (children.isNotEmpty) ...<Widget>[
              const SizedBox(height: 16),
              ...children,
            ],
          ],
        ),
      ),
    );
  }
}

/// daemon 不可用：分身整窗进入错误态，不提供任何本地降级路径。
///
/// 只显示稳定错误码、最后一次探测的失败原因/候选地址，以及重新检测入口；
/// 用户按错误码排查（未启动 / 起了但握手失败），不需要猜「为什么只能聊天」。
class _DaemonUnavailableView extends StatefulWidget {
  const _DaemonUnavailableView({required this.runtime, required this.onRetry});

  final AgentRuntime runtime;
  final Future<void> Function() onRetry;

  @override
  State<_DaemonUnavailableView> createState() => _DaemonUnavailableViewState();
}

class _DaemonUnavailableViewState extends State<_DaemonUnavailableView> {
  bool _retrying = false;

  Future<void> _retry() async {
    if (_retrying) {
      return;
    }
    setState(() => _retrying = true);
    try {
      await widget.onRetry();
    } finally {
      if (mounted) {
        setState(() => _retrying = false);
      }
    }
  }

  Future<void> _copyDiagnostics() async {
    await Clipboard.setData(ClipboardData(text: _diagnostics()));
    if (mounted) {
      context.showAppMessage('诊断信息已复制');
    }
  }

  String _diagnostics() {
    final probe = widget.runtime.daemonProbe;
    final buffer = StringBuffer()
      ..writeln('code: ${probe.code}')
      ..writeln('status: ${probe.status.name}')
      ..writeln('message: ${probe.message}');
    if (probe.endpoint != null) {
      buffer.writeln('endpoint: ${probe.endpoint}');
    }
    if (probe.detail != null) {
      buffer.writeln('detail: ${probe.detail}');
    }
    for (final candidate in probe.candidates) {
      buffer.writeln('tried: $candidate');
    }
    return buffer.toString().trimRight();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final probe = widget.runtime.daemonProbe;
    final notRunning = probe.status == AgentDaemonProbeStatus.notRunning;
    final guidance = notRunning
        ? '本机还没有运行中的 dobuilder-agent。启动常驻进程后窗口会自动恢复'
              '（每 20 秒探测一次）：'
        : '控制面地址存在但握手失败，常见原因：daemon 已退出留下残留文件、'
              '实例目录 / 控制面令牌不一致、文件权限不足。检查是否有其它实例占用：';

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.page),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: scheme.errorContainer,
                    ),
                    child: Icon(
                      Icons.cloud_off_rounded,
                      color: scheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '分身不可用：未连接到本机 daemon',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        SelectableText(
                          probe.code ?? 'AGENT_DAEMON_NOT_RUNNING',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                            color: scheme.error,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(probe.message, style: theme.textTheme.bodyMedium),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(AppSpacing.sm),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(guidance, style: theme.textTheme.bodySmall),
                    const SizedBox(height: 6),
                    SelectableText(
                      notRunning
                          ? 'dobuilder-agent serve'
                          : '${probe.endpoint ?? ''}\n'
                                '${probe.endpoint ?? ''}.token',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                      ),
                    ),
                    if (probe.candidates.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        '已尝试：${probe.candidates.join('、')}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (probe.detail != null) ...<Widget>[
                      const SizedBox(height: 4),
                      Text(
                        '失败原因：${probe.detail}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '聊天、任务与能力都只能经本机 daemon 提供，本窗口已关闭本地降级通道。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: <Widget>[
                  FilledButton.icon(
                    onPressed: _retrying ? null : _retry,
                    icon: _retrying
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded),
                    label: Text(_retrying ? '检测中…' : '重新检测'),
                  ),
                  const SizedBox(width: 12),
                  TextButton.icon(
                    onPressed: _copyDiagnostics,
                    icon: const Icon(Icons.copy_all_rounded),
                    label: const Text('复制诊断信息'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 错误提示：能力不可用、需要用户处理，和可继续运行的降级提示区分开。
class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.error_outline, color: scheme.onErrorContainer, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

/// 启动降级提示：能继续跑，但有一项能力不完整。
class _WarningBanner extends StatelessWidget {
  const _WarningBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.info_outline, color: scheme.onTertiaryContainer, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onTertiaryContainer),
            ),
          ),
        ],
      ),
    );
  }
}

/// 工作台里的一行任务：标题、状态、说明与可用操作。
class _TaskTile extends StatelessWidget {
  const _TaskTile({
    required this.record,
    required this.showActions,
    required this.onCancel,
    required this.onRetry,
  });

  final AgentTaskRecord record;

  /// 控制台模式（daemon 执行）下不提供本机取消/重试：任务归 daemon，
  /// 按钮点了也不会生效，不如不显示。
  final bool showActions;
  final VoidCallback onCancel;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = _statusColor(theme, record.status);
    final title = record.actionId.isEmpty
        ? (record.instruction.trim().isEmpty ? '任务' : record.instruction)
        : botCapabilityLabel(record.actionId);
    final detail = <String>[
      _stamp(record.updatedAt),
      if (record.note.isNotEmpty) record.note,
    ].join(' · ');
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(_statusIcon(record.status), size: 16, color: color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _statusLabel(record.status),
                      style: theme.textTheme.labelSmall?.copyWith(color: color),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  detail,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (showActions && !record.isTerminal)
            TextButton(onPressed: onCancel, child: const Text('取消任务'))
          else if (showActions &&
              record.retryable &&
              (record.status == AgentTaskStatus.failed ||
                  record.status == AgentTaskStatus.timeout))
            TextButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }
}

Color _statusColor(ThemeData theme, AgentTaskStatus status) {
  final scheme = theme.colorScheme;
  return switch (status) {
    AgentTaskStatus.queued => scheme.tertiary,
    AgentTaskStatus.running => scheme.primary,
    AgentTaskStatus.success => const Color(0xFF16A34A),
    AgentTaskStatus.failed || AgentTaskStatus.timeout => scheme.error,
    AgentTaskStatus.canceled => scheme.outline,
  };
}

IconData _statusIcon(AgentTaskStatus status) {
  return switch (status) {
    AgentTaskStatus.queued => Icons.schedule_rounded,
    AgentTaskStatus.running => Icons.play_circle_outline_rounded,
    AgentTaskStatus.success => Icons.check_circle_rounded,
    AgentTaskStatus.failed => Icons.error_rounded,
    AgentTaskStatus.timeout => Icons.timer_off_outlined,
    AgentTaskStatus.canceled => Icons.block_rounded,
  };
}

String _statusLabel(AgentTaskStatus status) {
  return switch (status) {
    AgentTaskStatus.queued => '排队中',
    AgentTaskStatus.running => '执行中',
    AgentTaskStatus.success => '已完成',
    AgentTaskStatus.failed => '失败',
    AgentTaskStatus.timeout => '超时',
    AgentTaskStatus.canceled => '已取消',
  };
}

String _stamp(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
}

/// macOS 电源权限引导卡片。
///
/// 远程关机/重启有两条路：装了窄权限 helper 就走 `sudo -n`（免 TCC 授权），
/// 否则回退 AppleScript，需要「自动化 → System Events」授权，无人值守机器上
/// 没人点授权框必然失败。这张卡把「探测 → 一键安装 → 复验」收进 UI：
/// 装机那一刻仍需用户亲手在弹窗里输一次系统密码（macOS 安全模型，App 无法代授权）。
class _PowerPermissionCard extends StatefulWidget {
  const _PowerPermissionCard();

  @override
  State<_PowerPermissionCard> createState() => _PowerPermissionCardState();
}

class _PowerPermissionCardState extends State<_PowerPermissionCard> {
  MacOsPowerPermissionState _state = MacOsPowerPermissionState.helperMissing;
  bool _probing = true;
  bool _installing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_probe());
  }

  Future<void> _probe() async {
    final state = await SystemPowerController(platform: 'macos')
        .probePowerPermission();
    if (!mounted) {
      return;
    }
    setState(() {
      _state = state;
      _probing = false;
    });
  }

  Future<void> _install() async {
    final confirmed = await showAppConfirm(
      context,
      title: '安装电源控制权限',
      message:
          '将安装一个只放行关机/重启的窄权限 helper，并配置 sudoers 白名单。'
          '点「安装」后系统会弹密码框，请输入这台 Mac 的管理员密码。'
          '装好后远程关机/重启不再需要「自动化」授权。',
      actionLabel: '安装',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _installing = true);
    final script = buildMacOsPowerHelperInstallScript();
    final temp = File(
      '${Directory.systemTemp.path}/dobuilder_power_install_'
      '${DateTime.now().microsecondsSinceEpoch}.sh',
    );
    try {
      await temp.writeAsString(script, mode: FileMode.writeOnly, flush: true);
      // 临时脚本只放内置常量，仍收紧到 0600 再交给 root 执行。
      await Process.run('chmod', <String>['600', temp.path]);
      final command = buildMacOsPowerInstallCommand(temp.path);
      final result = await Process.run(
        command.executable,
        command.arguments,
      ).timeout(const Duration(seconds: 180));
      if (!mounted) {
        return;
      }
      if (result.exitCode != 0) {
        final detail = '${result.stderr}'.trim();
        AppLogger.instance.error(
          'PowerPermission',
          'helper 安装失败：${detail.isEmpty ? '退出码 ${result.exitCode}' : detail}',
        );
        context.showAppError('安装未完成：${detail.isEmpty ? '已取消或失败' : detail}');
      } else {
        context.showAppMessage('已安装，正在复验权限');
      }
    } on TimeoutException catch (_) {
      if (mounted) {
        context.showAppError('安装超时，请检查系统密码框是否还在等待输入');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'PowerPermission',
        'helper 安装异常',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('安装出错：$error');
      }
    } finally {
      try {
        await temp.delete();
      } on Object catch (_) {
        // 临时脚本留着也无害（0600），不打扰用户。
      }
      if (mounted) {
        setState(() => _installing = false);
      }
      await _probe();
    }
  }

  Future<void> _openAutomationSettings() async {
    final uri = Uri.parse(
      'x-apple.systempreferences:com.apple.preference.security?Privacy_Automation',
    );
    try {
      await Process.run('open', <String>[uri.toString()]);
    } on Object catch (error) {
      if (mounted) {
        context.showAppError('打不开系统设置：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (_probing) {
      return _Section(
        title: '电源权限',
        subtitle: '正在检测这台 Mac 的远程关机能力…',
        children: const <Widget>[
          SizedBox(width: double.infinity, child: LinearProgressIndicator()),
        ],
      );
    }

    // 就绪态：折叠成一行，不打扰；展开说明仍可见。
    if (_state == MacOsPowerPermissionState.ready) {
      return _Section(
        title: '电源权限',
        subtitle: '已就绪：远程关机/重启走窄权限 helper，无需「自动化」授权。',
        action: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.verified_rounded, size: 18, color: scheme.primary),
            const SizedBox(width: AppSpacing.xs),
            Text('就绪', style: TextStyle(color: scheme.primary)),
            const SizedBox(width: AppSpacing.sm),
            IconButton(
              tooltip: '重新检测',
              icon: const Icon(Icons.refresh_rounded, size: 18),
              onPressed: _installing ? null : () => unawaited(_probe()),
            ),
          ],
        ),
        children: const <Widget>[],
      );
    }

    final isDenied = _state == MacOsPowerPermissionState.sudoDenied;
    final title = isDenied ? '电源权限：helper 未生效' : '电源权限：尚未安装';
    final subtitle = isDenied
        ? '检测到 helper 已安装，但免密链路不通（sudoers 规则缺失或失效）。'
              '重新安装可修复。'
        : '当前远程关机/重启依赖「自动化 → System Events」授权，'
              '无人值守时会失败。安装窄权限 helper 可永久免授权。';

    return _Section(
      title: title,
      subtitle: subtitle,
      action: IconButton(
        tooltip: '重新检测',
        icon: const Icon(Icons.refresh_rounded, size: 18),
        onPressed: _installing ? null : () => unawaited(_probe()),
      ),
      children: <Widget>[
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            FilledButton.icon(
              onPressed: _installing ? null : () => unawaited(_install()),
              icon: _installing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.admin_panel_settings_outlined),
              label: Text(_installing ? '安装中…' : (isDenied ? '重新安装' : '一键安装')),
            ),
            TextButton.icon(
              onPressed: _openAutomationSettings,
              icon: const Icon(Icons.open_in_new_outlined),
              label: const Text('打开自动化设置'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '安装需在这台 Mac 上输入一次管理员密码；App 看不到密码。'
          '之后主力端下发关机前会先确认目标端就绪。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
