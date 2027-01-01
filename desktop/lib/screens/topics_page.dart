import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_app_kit/composition/app_scope.dart';
import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:lgroup_app_kit/services/chat/chat_controller.dart';
import 'package:lgroup_app_kit/services/chat/complex_task_readiness.dart';
import 'package:lgroup_app_kit/services/chat/local_terminal.dart';
import 'package:lgroup_app_kit/widgets/apps/app_param_form.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/pane_viewport.dart';

/// 群组（协作主题）：左侧群列表 + 群管理。
///
/// 「群」是云端聊天室的会话单位：默认群「大厅」承载所有终端，任务群是手工
/// 建的主题，指定参与终端，任务与消息都归到群里。内部仍是协作主题
/// （`ChatTopic`），不新建房间、不切换 WebSocket。
///
/// 本组件以 [TopicsPage.navigation] 形态嵌在聊天室左侧；紧凑/整页形态保留给
/// 需要「列表 + 时间线」的旧调用方。
///
/// 与日记的「主题」是两个完全独立的数据域，这里只展示聊天侧的群。
class TopicsPage extends StatefulWidget {
  const TopicsPage({
    super.key,
    required this.service,
    this.isActive = true,
    this.compact = false,
    this.onClose,
    this.loadProjectOptions,
    this.loadGroupOptions,
    this.navigation = false,
    this.satelliteDialog = false,
    this.satelliteTargetBar = false,
    this.selectedTopicId,
    this.onSelect,
    this.onOpenApps,
  });

  final ChatController service;
  final bool isActive;

  /// 紧凑形态：标题只占一行，列表与时间线用卡片行。
  final bool compact;
  final VoidCallback? onClose;

  /// 本机项目选项来源（名称 + 是否配置了远程仓库 + 匹配到的注册表 id）。
  ///
  /// 为空时项目下拉不可用。
  final Future<List<TopicProjectOption>> Function()? loadProjectOptions;

  /// 账号工程分组选项来源。
  final Future<List<TopicGroupOption>> Function()? loadGroupOptions;

  /// 导航形态：聊天室左侧的群组列表，点击只切换当前群，不显示时间线。
  final bool navigation;

  /// 分身任务形态：按「分身 → 智能应用 → 任务」三级展示。
  ///
  /// 仅在 [navigation] 为 true 时生效；false 时导航里只有大厅与任务群。
  final bool satelliteDialog;

  /// 分身任务的顶部执行目标条：设备横排 + 智能应用胶囊 + 任务胶囊。
  ///
  /// 必须与 [navigation] 和 [satelliteDialog] 同时为 true。
  final bool satelliteTargetBar;

  /// 当前选中的群；null 表示默认群「大厅」。
  final String? selectedTopicId;

  /// 切换群；参数为 null 表示切回默认群。
  final ValueChanged<String?>? onSelect;

  /// 跳到「应用」页：灰掉的会话入口在这里解释原因，并给一键前往启用的入口。
  ///
  /// 为空时（分身端 / 测试）只展示原因，不做跳转。
  final VoidCallback? onOpenApps;

  @override
  State<TopicsPage> createState() => _TopicsPageState();
}

class _TopicsPageState extends State<TopicsPage> {
  String? _openTopicId;
  String _filter = 'all';

  /// 分身任务顶部执行目标条：当前选中的设备与应用（空串表示自动跟随当前任务）。
  String _targetSlotId = '';
  String _targetAppId = '';
  String _targetDeviceFilter = 'all';

  /// 窄栏（副屏 compact）下执行目标条默认折叠为一行摘要。
  bool _compactTargetExpanded = false;

  /// 分身对话：分身节点的展开状态（缺省按在线展开、离线折叠）。
  final Map<String, bool> _instanceToggle = <String, bool>{};

  /// 分身对话：已展开的「分身 × 应用」节点，key 为 `slotId::appId`。
  final Set<String> _expandedApps = <String>{};

  /// 分身对话排障：每台设备最近一次记录的名册签名，避免重建时重复刷日志。
  final Map<String, String> _rosterDiagLogged = <String, String>{};

  /// 账号工程分组（含空分组）：群列表与表单显示分组名用。
  List<TopicGroupOption> _groupOptions = const <TopicGroupOption>[];

  static const List<(String, String)> _filters = <(String, String)>[
    ('all', '全部'),
    ('open', '进行中'),
    ('sleeping', '已休眠'),
    ('archived', '已归档'),
  ];

  /// 已经自动展开过其所在节点的选中会话 id。
  ///
  /// 只在选中/新建会话变化（或名册里首次出现该会话）时展开一次；之后用户
  /// 仍可手动折叠对应节点，不会被后续刷新强行弹开。
  String? _revealedTopicId;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_onChanged);
    _revealSelectedTopic();
    if (widget.isActive && widget.service.isConnected) {
      widget.service.requestTopics();
    }
    unawaited(_refreshGroupOptions());
  }

  @override
  void didUpdateWidget(covariant TopicsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_onChanged);
      widget.service.addListener(_onChanged);
      _revealedTopicId = null;
    }
    _revealSelectedTopic();
    if (widget.isActive && !oldWidget.isActive && widget.service.isConnected) {
      widget.service.requestTopics();
      unawaited(_refreshGroupOptions());
    }
  }

  /// 自动展开当前选中会话所在的「分身 × 应用」节点。
  ///
  /// 「分身对话」左栏把远程应用会话挂在三级树里，应用节点默认折叠；新建会话
  /// 后控制器会把当前会话切到新会话，节点不展开则左栏看不到任何变化，用户
  /// 只会觉得「点了创建没反应」。因此选中项变化或会话首次进入名册时展开它。
  void _revealSelectedTopic() {
    final id = widget.selectedTopicId ?? '';
    if (id.isEmpty) {
      _revealedTopicId = null;
      return;
    }
    if (id == _revealedTopicId) {
      return;
    }
    ChatTopic? topic;
    for (final item in widget.service.allTopics) {
      if (item.id == id) {
        topic = item;
        break;
      }
    }
    if (topic == null) {
      return;
    }
    _revealedTopicId = id;
    if (!topic.isComplex || topic.instanceId.isEmpty) {
      return;
    }
    _instanceToggle['i:${topic.instanceId}'] = true;
    _expandedApps.add('${topic.instanceId}::${topic.appId}');
  }

  /// 读账号工程分组，只用于列表里显示分组名；失败不打扰用户。
  Future<void> _refreshGroupOptions() async {
    final loader = widget.loadGroupOptions;
    if (loader == null) {
      return;
    }
    try {
      final groups = await loader();
      if (!mounted) {
        return;
      }
      setState(() => _groupOptions = groups);
    } catch (_) {
      // 清单读失败时列表回落到「分组已移除」，不打断当前会话。
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) {
      return;
    }
    setState(_revealSelectedTopic);
  }

  List<ChatTopic> get _visible {
    final topics = widget.service.allTopics;
    if (_filter == 'all') {
      return topics;
    }
    return topics.where((topic) => topic.status == _filter).toList();
  }

  ChatTopic? get _openTopic {
    final id = _openTopicId;
    if (id == null) {
      return null;
    }
    for (final item in widget.service.allTopics) {
      if (item.id == id) {
        return item;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.navigation) {
      if (widget.satelliteDialog && widget.satelliteTargetBar) {
        return _buildSatelliteTargetBar(context);
      }
      return _buildNavigation(context);
    }
    final topic = _openTopic;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.compact)
          _buildCompactHeader(context, topic)
        else
          _buildFullHeader(context, topic),
        if (topic == null) _buildFilters(context),
        Expanded(
          child: topic == null
              ? (widget.compact
                    ? _buildCompactList(context)
                    : _buildList(context))
              : (widget.compact
                    ? _buildCompactTimeline(context, topic)
                    : _buildTimeline(context, topic)),
        ),
      ],
    );
  }

  /// 导航形态：智能对话左侧的列表（satellite-dialog-design §2 v2）。
  ///
  /// 只保留大厅；任务群与分身会话都在独立模块「分身对话」里：群组是根级
  /// 分组，分身会话按「分身 → 智能应用 → 会话」三级展示。
  Widget _buildNavigation(BuildContext context) {
    if (widget.satelliteDialog) {
      return _buildSatelliteNavigation(context);
    }
    final scheme = Theme.of(context).colorScheme;
    final selected = widget.selectedTopicId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.sm,
            AppSpacing.xs,
            AppSpacing.xs,
          ),
          child: Row(
            children: [
              Icon(Icons.forum_outlined, size: 16, color: scheme.primary),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  '会话',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.title,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (widget.onClose != null)
                _CompactIconButton(
                  icon: Icons.close_rounded,
                  tooltip: '关闭会话',
                  onPressed: widget.onClose!,
                ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm,
              AppSpacing.xs,
              AppSpacing.sm,
              AppSpacing.sm,
            ),
            children: [
              _GroupTile(
                icon: Icons.forum_rounded,
                name: '大厅',
                subtitle: '纯文本 / 文件 · 服务端不解析任何指令',
                selected: selected == null,
                badge: '默认',
                onTap: () => widget.onSelect?.call(null),
              ),
              const SizedBox(height: AppSpacing.md),
              const _GroupHint(text: '任务群与分身任务已拆分：群组在智能对话，分身任务在「分身任务」按执行目标展示。'),
            ],
          ),
        ),
      ],
    );
  }

  /// 某台设备可承接分身任务的智能应用信息：候选 appId、已安装、可新建任务。
  ({List<String> appIds, Set<String> installed, Set<String> sessionApps})
  _satelliteAppInfo(ChatDeviceStatus device, List<ManagedApp> smartApps) {
    final catalog = <String, ManagedApp>{
      for (final app in smartApps) app.id: app,
    };
    final sessionApps = <String>{
      for (final action in remoteAppSessionActionsOf(device))
        if (action.id.split('.').first.isNotEmpty) action.id.split('.').first,
    };
    final installed = <String>{
      for (final app in device.apps)
        if (app.installed &&
            app.appId.isNotEmpty &&
            (catalog.containsKey(app.appId) || sessionApps.contains(app.appId)))
          app.appId,
      ...sessionApps,
    };
    final appIds =
        <String>{
          for (final app in smartApps)
            if (_supportsPlatform(app, device.platform)) app.id,
          ...sessionApps,
        }.toList()..sort((a, b) {
          final an = catalog[a]?.name ?? a;
          final bn = catalog[b]?.name ?? b;
          return an.compareTo(bn);
        });
    return (appIds: appIds, installed: installed, sessionApps: sessionApps);
  }

  Color _satelliteRunColor(ColorScheme scheme, String state) {
    return switch (state) {
      'done' => const Color(0xFF2E7D32),
      'failed' => const Color(0xFFB3261E),
      'waiting_input' => const Color(0xFF1565C0),
      'waiting_approval' => const Color(0xFF6B4E9B),
      'thinking' => const Color(0xFFA65D00),
      'tool_call' || 'working' => const Color(0xFF0F766E),
      'queued' => scheme.onSurfaceVariant,
      _ => scheme.outline,
    };
  }

  String _satelliteTargetDeviceLabel(ChatDeviceStatus device, bool isLocal) {
    if (isLocal) {
      return device.platform.isEmpty ? '本机' : '本机 · ${device.platform}';
    }
    final name = device.name.trim();
    return name.isEmpty ? device.slotId : name;
  }

  /// 分身任务顶部执行目标条（上下结构的上半部分）：
  /// 设备横排卡片 → 当前设备的智能应用胶囊 → 该应用下的任务胶囊。
  Widget _buildSatelliteTargetBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final compact = PaneViewport.metricsOf(context).isCompact;
    final service = widget.service;
    final local = service.localPrimaryDevice;
    final devices = <ChatDeviceStatus>[
      for (final device in service.devices)
        if (device.isSatellite) device,
    ];
    final online =
        <ChatDeviceStatus>[
          for (final device in devices)
            if (device.online) device,
        ]..sort((a, b) {
          final bySeen = b.lastSeenAt.compareTo(a.lastSeenAt);
          return bySeen != 0 ? bySeen : a.name.compareTo(b.name);
        });
    final offline = <ChatDeviceStatus>[
      for (final device in devices)
        if (!device.online) device,
    ]..sort((a, b) => a.name.compareTo(b.name));
    final allDevices = <ChatDeviceStatus>[?local, ...online, ...offline];
    final visibleDevices = switch (_targetDeviceFilter) {
      'online' => <ChatDeviceStatus>[
        if (local != null && local.online) local,
        ...online,
      ],
      'offline' => <ChatDeviceStatus>[
        if (local != null && !local.online) local,
        ...offline,
      ],
      _ => allDevices,
    };
    final smartApps = _smartApps(context);
    final catalog = <String, ManagedApp>{
      for (final app in smartApps) app.id: app,
    };
    ChatTopic? active;
    for (final item in service.allTopics) {
      if (item.id == widget.selectedTopicId) {
        active = item;
        break;
      }
    }
    ChatDeviceStatus? findDevice(String slotId) {
      for (final device in allDevices) {
        if (device.slotId == slotId) {
          return device;
        }
      }
      return null;
    }

    var selectedDevice = _targetSlotId.isEmpty
        ? null
        : findDevice(_targetSlotId);
    if (selectedDevice == null &&
        active != null &&
        active.isComplex &&
        active.instanceId.isNotEmpty) {
      selectedDevice = findDevice(active.instanceId);
    }
    selectedDevice ??= local ?? (online.isEmpty ? null : online.first);
    selectedDevice ??= offline.isEmpty ? null : offline.first;

    final byInstanceApp = <String, Map<String, List<ChatTopic>>>{};
    for (final topic in service.topics) {
      if (!topic.isComplex || topic.instanceId.isEmpty) {
        continue;
      }
      byInstanceApp
          .putIfAbsent(topic.instanceId, () => <String, List<ChatTopic>>{})
          .putIfAbsent(topic.appId, () => <ChatTopic>[])
          .add(topic);
    }

    var selectedAppId = '';
    var appInfo = (
      appIds: const <String>[],
      installed: const <String>{},
      sessionApps: const <String>{},
    );
    if (selectedDevice != null) {
      appInfo = _satelliteAppInfo(selectedDevice, smartApps);
      if (appInfo.appIds.contains(_targetAppId)) {
        selectedAppId = _targetAppId;
      }
      if (selectedAppId.isEmpty &&
          active != null &&
          active.isComplex &&
          active.instanceId == selectedDevice.slotId &&
          appInfo.appIds.contains(active.appId)) {
        selectedAppId = active.appId;
      }
      if (selectedAppId.isEmpty) {
        for (final id in appInfo.appIds) {
          if (appInfo.installed.contains(id)) {
            selectedAppId = id;
            break;
          }
        }
      }
      if (selectedAppId.isEmpty && appInfo.appIds.isNotEmpty) {
        selectedAppId = appInfo.appIds.first;
      }
    }
    final selectedDeviceLocal =
        selectedDevice != null && service.isLocalPrimaryDevice(selectedDevice);
    final appTopics = selectedDevice == null || selectedAppId.isEmpty
        ? const <ChatTopic>[]
        : (byInstanceApp[selectedDevice.slotId]?[selectedAppId] ??
              const <ChatTopic>[]);
    final selectedAppName =
        catalog[selectedAppId]?.name ?? _appLabel(selectedAppId);
    final groups = <ChatTopic>[
      for (final topic in service.topics)
        if (!topic.isAuto && !topic.isComplex) topic,
    ];
    final canCreateSelected =
        selectedDevice != null &&
        selectedDevice.online &&
        selectedAppId.isNotEmpty &&
        appInfo.sessionApps.contains(selectedAppId);
    final selectedDeviceLabel = selectedDevice == null
        ? '无可用设备'
        : _satelliteTargetDeviceLabel(selectedDevice, selectedDeviceLocal);
    final compactSummary = <String>[
      selectedDeviceLabel,
      selectedAppName.isEmpty ? '未选应用' : selectedAppName,
      active?.name ?? '未选择任务',
    ].join(' · ');

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (compact)
            Row(
              children: <Widget>[
                Icon(
                  Icons.devices_other_outlined,
                  size: 16,
                  color: scheme.primary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: InkWell(
                    key: const ValueKey('satellite-target-summary'),
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                    onTap: () => setState(
                      () => _compactTargetExpanded = !_compactTargetExpanded,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Text(
                                '执行目标',
                                style: TextStyle(
                                  fontSize: AppTextSizes.title,
                                  fontWeight: FontWeight.w700,
                                  color: scheme.onSurface,
                                ),
                              ),
                              const SizedBox(width: AppSpacing.xs),
                              _targetCountPill(
                                scheme,
                                '${online.length} 在线',
                                const Color(0xFF2E7D32),
                              ),
                              const Spacer(),
                              Icon(
                                _compactTargetExpanded
                                    ? Icons.expand_less_rounded
                                    : Icons.expand_more_rounded,
                                size: 18,
                                color: scheme.onSurfaceVariant,
                              ),
                            ],
                          ),
                          const SizedBox(height: AppSpacing.xxs),
                          Text(
                            compactSummary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.captionFaint(scheme),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                _CreateTopicButton(onCreate: _showCreateDialog),
              ],
            )
          else
            Row(
              children: <Widget>[
                Icon(
                  Icons.devices_other_outlined,
                  size: 16,
                  color: scheme.primary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  '执行目标',
                  style: TextStyle(
                    fontSize: AppTextSizes.title,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                _targetCountPill(
                  scheme,
                  '${online.length} 在线',
                  const Color(0xFF2E7D32),
                ),
                if (offline.isNotEmpty) ...[
                  const SizedBox(width: AppSpacing.xs),
                  _targetCountPill(
                    scheme,
                    '${offline.length} 离线',
                    scheme.outline,
                  ),
                ],
                const Spacer(),
                for (final (value, label) in const <(String, String)>[
                  ('all', '全部'),
                  ('online', '在线'),
                  ('offline', '离线'),
                ])
                  _buildTargetFilterPill(scheme, value, label),
                const SizedBox(width: AppSpacing.xs),
                _CreateTopicButton(onCreate: _showCreateDialog),
              ],
            ),
          if (!compact || _compactTargetExpanded) ...<Widget>[
            if (compact) ...[
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: <Widget>[
                  for (final (value, label) in const <(String, String)>[
                    ('all', '全部'),
                    ('online', '在线'),
                    ('offline', '离线'),
                  ])
                    _buildTargetFilterPill(scheme, value, label),
                ],
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  for (final device in visibleDevices)
                    Padding(
                      padding: const EdgeInsets.only(right: AppSpacing.sm),
                      child: _buildSatelliteTargetDevice(
                        context,
                        device,
                        smartApps,
                        active: selectedDevice?.slotId == device.slotId,
                        isLocal: service.isLocalPrimaryDevice(device),
                      ),
                    ),
                ],
              ),
            ),
            if (visibleDevices.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                child: Text(
                  '没有符合条件的设备。',
                  style: AppTextStyles.captionFaint(scheme),
                ),
              ),
            if (selectedDevice != null) ...<Widget>[
              const SizedBox(height: AppSpacing.sm),
              Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    '${selectedDeviceLocal ? '本机' : '该分身'}的智能应用',
                    style: AppTextStyles.captionFaint(scheme),
                  ),
                  if (appInfo.appIds.isEmpty)
                    Text(
                      '没有可承接任务的智能应用',
                      style: AppTextStyles.captionFaint(scheme),
                    ),
                  for (final appId in appInfo.appIds)
                    _buildSatelliteTargetAppChip(
                      context,
                      selectedDevice,
                      appId,
                      catalog[appId]?.name ?? _appLabel(appId),
                      installed: appInfo.installed.contains(appId),
                      selected: appId == selectedAppId,
                      taskCount:
                          byInstanceApp[selectedDevice.slotId]?[appId]
                              ?.length ??
                          0,
                      isLocal: selectedDeviceLocal,
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text('任务', style: AppTextStyles.captionFaint(scheme)),
                  if (selectedAppId.isEmpty)
                    Text(
                      '先选择已安装的智能应用',
                      style: AppTextStyles.captionFaint(scheme),
                    )
                  else if (appTopics.isEmpty)
                    Text(
                      '「$selectedAppName」还没有任务，点右侧新建。',
                      style: AppTextStyles.captionFaint(scheme),
                    ),
                  for (final topic in appTopics)
                    _buildSatelliteTargetTaskChip(
                      context,
                      topic,
                      selected: topic.id == widget.selectedTopicId,
                    ),
                  if (canCreateSelected)
                    InkWell(
                      borderRadius: BorderRadius.circular(AppRadii.pill),
                      onTap: () => unawaited(
                        _createSatelliteTopic(selectedDevice!, selectedAppId),
                      ),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          borderRadius: BorderRadius.circular(AppRadii.pill),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.add_rounded,
                              size: 14,
                              color: scheme.onPrimary,
                            ),
                            const SizedBox(width: AppSpacing.xxs),
                            Text(
                              '新建任务',
                              style: TextStyle(
                                fontSize: AppTextSizes.caption,
                                fontWeight: FontWeight.w700,
                                color: scheme.onPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (selectedDevice.online &&
                      selectedAppId.isNotEmpty &&
                      appInfo.installed.contains(selectedAppId))
                    Tooltip(
                      message: '「$selectedAppName」尚未上报可执行的远程会话动作，暂不能新建任务',
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(
                            alpha: 0.5,
                          ),
                          borderRadius: BorderRadius.circular(AppRadii.pill),
                          border: Border.all(
                            color: scheme.outlineVariant.withValues(alpha: 0.5),
                          ),
                        ),
                        child: Text(
                          '暂不能新建任务',
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.7,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
            if (groups.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text('任务群', style: AppTextStyles.captionFaint(scheme)),
                  for (final topic in groups)
                    _buildSatelliteTargetTaskChip(
                      context,
                      topic,
                      selected: topic.id == widget.selectedTopicId,
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildTargetFilterPill(
    ColorScheme scheme,
    String value,
    String label,
  ) {
    final selected = _targetDeviceFilter == value;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadii.pill),
      onTap: () => setState(() => _targetDeviceFilter = value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: selected ? scheme.primaryContainer : scheme.surface,
          borderRadius: BorderRadius.circular(AppRadii.pill),
          border: Border.all(
            color: selected
                ? scheme.primary.withValues(alpha: 0.35)
                : scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            color: selected
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _targetCountPill(ColorScheme scheme, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Widget _buildSatelliteTargetDevice(
    BuildContext context,
    ChatDeviceStatus device,
    List<ManagedApp> smartApps, {
    required bool active,
    required bool isLocal,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final info = _satelliteAppInfo(device, smartApps);
    final catalog = <String, ManagedApp>{
      for (final app in smartApps) app.id: app,
    };
    final installedSmartCount = info.appIds
        .where((id) => info.installed.contains(id) && catalog.containsKey(id))
        .length;
    final meta = <String>[
      if (device.platform.isNotEmpty) device.platform,
      if (device.online) '已装 $installedSmartCount 个智能应用' else '离线 · 仅可查看历史任务',
    ].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadii.md),
      onTap: () => setState(() {
        _targetSlotId = device.slotId;
        _targetAppId = '';
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        decoration: BoxDecoration(
          color: active
              ? scheme.surface
              : scheme.surface.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(AppRadii.md),
          border: Border.all(
            color: active
                ? scheme.primary.withValues(alpha: 0.65)
                : scheme.outlineVariant.withValues(alpha: 0.5),
            width: active ? 1.2 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              isLocal ? Icons.computer_rounded : Icons.devices_other_rounded,
              size: 17,
              color: device.online
                  ? scheme.primary
                  : scheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(width: 7),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      _satelliteTargetDeviceLabel(device, isLocal),
                      style: TextStyle(
                        fontSize: AppTextSizes.body,
                        fontWeight: FontWeight.w600,
                        color: device.online
                            ? scheme.onSurface
                            : scheme.onSurfaceVariant.withValues(alpha: 0.65),
                      ),
                    ),
                    if (isLocal) ...[
                      const SizedBox(width: AppSpacing.xs),
                      const _GroupBadge(label: '本机'),
                    ],
                  ],
                ),
                const SizedBox(height: 1),
                Text(
                  meta.isEmpty ? '—' : meta,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSatelliteTargetAppChip(
    BuildContext context,
    ChatDeviceStatus device,
    String appId,
    String name, {
    required bool installed,
    required bool selected,
    required int taskCount,
    required bool isLocal,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadii.pill),
      onTap: () {
        if (!installed) {
          context.showAppMessage('${isLocal ? '本机' : '该分身'}未安装「$name」');
          return;
        }
        setState(() => _targetAppId = appId);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primaryContainer
              : installed
              ? scheme.surface
              : scheme.surface.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(AppRadii.pill),
          border: Border.all(
            color: selected
                ? scheme.primary.withValues(alpha: 0.45)
                : scheme.outlineVariant.withValues(alpha: 0.55),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              installed ? Icons.smart_toy_outlined : Icons.block_rounded,
              size: 14,
              color: installed
                  ? scheme.primary
                  : scheme.onSurfaceVariant.withValues(alpha: 0.45),
            ),
            const SizedBox(width: 5),
            Text(
              installed ? name : '$name · 未安装',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                color: installed
                    ? (selected ? scheme.onPrimaryContainer : scheme.onSurface)
                    : scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
            if (taskCount > 0) ...[
              const SizedBox(width: 5),
              Text(
                '$taskCount',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSatelliteTargetTaskChip(
    BuildContext context,
    ChatTopic topic, {
    required bool selected,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final state = topic.run?.state ?? '';
    final label = chatRunStateLabel(state);
    final color = _satelliteRunColor(scheme, state);
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadii.pill),
      onTap: () {
        widget.onSelect?.call(topic.id);
        if (_compactTargetExpanded) {
          setState(() => _compactTargetExpanded = false);
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? scheme.primaryContainer : scheme.surface,
          borderRadius: BorderRadius.circular(AppRadii.pill),
          border: Border.all(
            color: selected
                ? scheme.primary.withValues(alpha: 0.5)
                : scheme.outlineVariant.withValues(alpha: 0.55),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (label.isNotEmpty) ...[
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
              const SizedBox(width: 5),
            ],
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Text(
                topic.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                  color: selected
                      ? scheme.onPrimaryContainer
                      : scheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 分身对话左侧三级树：本机 / 在线分身 / 离线分身 → 智能应用 → 会话。
  ///
  /// 本机是主终端自己的实例，可承接 remote_agent 会话；它不和分身混排，
  /// 单独一组并带「本机」徽标，避免把「数据在哪台机器」读错。
  /// 已安装应用彩色可点，未安装灰色；离线实例折叠置灰，但历史会话可进入只读。
  Widget _buildSatelliteNavigation(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final local = widget.service.localPrimaryDevice;
    final devices = <ChatDeviceStatus>[
      for (final device in widget.service.devices)
        if (device.isSatellite) device,
    ];
    final online =
        <ChatDeviceStatus>[
          for (final device in devices)
            if (device.online) device,
        ]..sort((a, b) {
          final bySeen = b.lastSeenAt.compareTo(a.lastSeenAt);
          return bySeen != 0 ? bySeen : a.name.compareTo(b.name);
        });
    final offline = <ChatDeviceStatus>[
      for (final device in devices)
        if (!device.online) device,
    ]..sort((a, b) => a.name.compareTo(b.name));
    final smartApps = _smartApps(context);
    final groups = widget.service.topics
        .where((topic) => !topic.isAuto && !topic.isComplex)
        .toList(growable: false);
    final byInstanceApp = <String, Map<String, List<ChatTopic>>>{};
    for (final topic in widget.service.topics) {
      if (!topic.isComplex || topic.instanceId.isEmpty) {
        continue;
      }
      byInstanceApp
          .putIfAbsent(topic.instanceId, () => <String, List<ChatTopic>>{})
          .putIfAbsent(topic.appId, () => <ChatTopic>[])
          .add(topic);
    }
    final selected = widget.selectedTopicId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.sm,
            AppSpacing.xs,
            AppSpacing.xs,
          ),
          child: Row(
            children: [
              Icon(
                Icons.devices_other_outlined,
                size: 16,
                color: scheme.primary,
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        '分身',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.title,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    if (online.isNotEmpty) ...[
                      const SizedBox(width: AppSpacing.xs),
                      _CountBadge(count: online.length),
                    ],
                  ],
                ),
              ),
              _CreateTopicButton(onCreate: _showCreateDialog),
              if (widget.onClose != null)
                _CompactIconButton(
                  icon: Icons.close_rounded,
                  tooltip: '关闭会话',
                  onPressed: widget.onClose!,
                ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm,
              AppSpacing.xs,
              AppSpacing.sm,
              AppSpacing.sm,
            ),
            children: [
              _SectionLabel(label: '群组', count: groups.length),
              if (groups.isEmpty)
                const _GroupHint(text: '还没有任务群：点右上角 + 新建，选择智能应用与参与分身。')
              else
                for (final topic in groups)
                  _buildGroupTile(context, topic, selected),
              const SizedBox(height: AppSpacing.md),
              if (local != null) ...[
                const _SectionLabel(label: '本机'),
                _buildSatelliteDevice(
                  context,
                  local,
                  smartApps,
                  byInstanceApp,
                  selected,
                  isLocal: true,
                ),
                const SizedBox(height: AppSpacing.md),
              ],
              _SectionLabel(label: '在线分身', count: online.length),
              if (online.isEmpty)
                const _GroupHint(text: '没有在线分身：请先在终端页配对或启动分身。')
              else
                for (final device in online)
                  _buildSatelliteDevice(
                    context,
                    device,
                    smartApps,
                    byInstanceApp,
                    selected,
                  ),
              const SizedBox(height: AppSpacing.md),
              _SectionLabel(label: '离线分身', count: offline.length),
              if (offline.isEmpty)
                const _GroupHint(text: '没有离线分身。')
              else
                for (final device in offline)
                  _buildSatelliteDevice(
                    context,
                    device,
                    smartApps,
                    byInstanceApp,
                    selected,
                  ),
            ],
          ),
        ),
      ],
    );
  }

  /// 应用目录里的全部智能应用（按 id 去重取最新版）。
  List<ManagedApp> _smartApps(BuildContext context) {
    final store = AppScope.maybeOf(context)?.appCatalog;
    if (store == null) {
      return const <ManagedApp>[];
    }
    final latest = <String, ManagedApp>{};
    for (final definition in store.libraryLatest) {
      if (definition.kind != AppKind.smart) {
        continue;
      }
      latest[definition.id] = managedAppView(definition);
    }
    final apps = latest.values.toList();
    apps.sort((a, b) => a.name.compareTo(b.name));
    return apps;
  }

  bool _instanceExpanded(ChatDeviceStatus device) {
    return _instanceToggle['i:${device.slotId}'] ?? device.online;
  }

  void _toggleInstance(ChatDeviceStatus device) {
    setState(() {
      _instanceToggle['i:${device.slotId}'] = !_instanceExpanded(device);
    });
  }

  bool _appExpanded(ChatDeviceStatus device, String appId) {
    return _expandedApps.contains('${device.slotId}::$appId');
  }

  void _toggleApp(ChatDeviceStatus device, String appId) {
    setState(() {
      final key = '${device.slotId}::$appId';
      if (!_expandedApps.remove(key)) {
        _expandedApps.add(key);
      }
    });
  }

  /// 一个分身节点：名称 + 平台/安装数，展开后是该分身的智能应用。
  Widget _buildSatelliteDevice(
    BuildContext context,
    ChatDeviceStatus device,
    List<ManagedApp> smartApps,
    Map<String, Map<String, List<ChatTopic>>> byInstanceApp,
    String? selected, {
    bool isLocal = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final expanded = _instanceExpanded(device);
    final catalog = <String, ManagedApp>{
      for (final app in smartApps) app.id: app,
    };
    final projected = <String, ChatCapabilityApp>{
      for (final app in projectedAppsOf(device)) app.appId: app,
    };
    final hasProjection = hasAppProjectionOf(device);
    bool projectionInstalled(String appId) {
      final app = projected[appId];
      if (app == null) {
        return false;
      }
      return app.status != 'notInstalled' &&
          app.status != 'unsupportedPlatform';
    }

    // 可新建远程应用会话的智能应用：v2 投影直接看 status == ready。
    final sessionApps = <String>{
      if (hasProjection)
        for (final app in projected.values)
          if (app.isSmart && app.status == 'ready')
            app.appId
          else
            for (final action in remoteAppSessionActionsOf(device))
              if (action.id.split('.').first.isNotEmpty)
                action.id.split('.').first,
    };
    // 只展示能承接分身对话的智能应用；普通应用（Git、FFmpeg、微信、
    // Deskflow 等）虽然也随设备名册上报了安装态，但不属于这里的第二级。
    final installed = <String>{
      for (final app in device.apps)
        if (app.appId.isNotEmpty &&
            (catalog.containsKey(app.appId) || sessionApps.contains(app.appId)))
          if (hasProjection && projected.containsKey(app.appId)
              ? projectionInstalled(app.appId)
              : app.installed)
            app.appId,
      for (final app in projected.values)
        if (app.isSmart && projectionInstalled(app.appId)) app.appId,
      ...sessionApps,
    };
    final appIds =
        <String>{
          for (final app in smartApps)
            if (_supportsPlatform(app, device.platform)) app.id,
          ...sessionApps,
          for (final app in projected.values)
            if (app.isSmart) app.appId,
        }.toList()..sort((a, b) {
          final an = catalog[a]?.name ?? a;
          final bn = catalog[b]?.name ?? b;
          return an.compareTo(bn);
        });
    final appTopics =
        byInstanceApp[device.slotId] ?? const <String, List<ChatTopic>>{};
    final installedSmartCount = appIds
        .where((id) => installed.contains(id) && catalog.containsKey(id))
        .length;
    _logSatDialogRoster(
      device,
      catalog: catalog,
      sessionApps: sessionApps,
      installed: installed,
      appIds: appIds,
      isLocal: isLocal,
    );
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.xs),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => _toggleInstance(device),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs,
              ),
              child: Row(
                children: [
                  Icon(
                    isLocal
                        ? Icons.computer_rounded
                        : Icons.devices_other_rounded,
                    size: 18,
                    color: device.online
                        ? scheme.primary
                        : scheme.onSurfaceVariant.withValues(alpha: 0.5),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                device.name.isEmpty
                                    ? device.slotId
                                    : device.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: AppTextSizes.body,
                                  fontWeight: FontWeight.w600,
                                  color: device.online
                                      ? scheme.onSurface
                                      : scheme.onSurfaceVariant.withValues(
                                          alpha: 0.6,
                                        ),
                                ),
                              ),
                            ),
                            if (isLocal) ...[
                              const SizedBox(width: AppSpacing.xs),
                              const _GroupBadge(label: '本机'),
                            ],
                          ],
                        ),
                        const SizedBox(height: 1),
                        Text(
                          [
                            if (device.platform.isNotEmpty) device.platform,
                            if (device.online)
                              '已装 $installedSmartCount 个智能应用'
                            else
                              '离线 · 仅可查看历史',
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (expanded)
            for (final appId in appIds)
              _buildSatelliteApp(
                context,
                device,
                appId,
                catalog[appId],
                installed.contains(appId),
                sessionApps.contains(appId),
                appTopics[appId] ?? const <ChatTopic>[],
                selected,
                reportApp: projected[appId],
              ),
        ],
      ),
    );
  }

  bool _supportsPlatform(ManagedApp app, String platform) {
    if (platform.isEmpty) {
      return true;
    }
    final supported = app.supportedPlatforms;
    return supported.isEmpty || supported.contains(platform);
  }

  Widget _buildSatelliteApp(
    BuildContext context,
    ChatDeviceStatus device,
    String appId,
    ManagedApp? app,
    bool installed,
    bool canCreateSession,
    List<ChatTopic> topics,
    String? selected, {
    ChatCapabilityApp? reportApp,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final expanded = installed && _appExpanded(device, appId);
    final name = app?.name ?? _appLabel(appId);
    final dimmed = !installed;
    final isLocal = widget.service.isLocalPrimaryDevice(device);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () {
            if (!installed) {
              context.showAppMessage('${isLocal ? '本机' : '该分身'}未安装「$name」');
              return;
            }
            _toggleApp(device, appId);
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.xs,
              AppSpacing.xs,
              AppSpacing.xs,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.smart_toy_outlined,
                  size: 15,
                  color: dimmed
                      ? scheme.onSurfaceVariant.withValues(alpha: 0.45)
                      : scheme.primary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: dimmed
                          ? scheme.onSurfaceVariant.withValues(alpha: 0.5)
                          : scheme.onSurface,
                    ),
                  ),
                ),
                if (topics.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(right: 2),
                    child: _CountBadge(count: topics.length),
                  ),
                if (installed && device.online && canCreateSession)
                  _CompactIconButton(
                    icon: Icons.add_rounded,
                    tooltip: '新建「$name」会话',
                    onPressed: () => _createSatelliteTopic(device, appId),
                  )
                else if (installed && device.online)
                  _CompactIconButton(
                    icon: Icons.add_rounded,
                    tooltip: '「$name」尚未上报可执行的远程会话动作，暂不能新建会话',
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                    onPressed: () => _showSessionUnavailable(
                      context,
                      device,
                      appId,
                      name,
                      reportApp,
                    ),
                  ),
                if (installed)
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  )
                else
                  Icon(
                    Icons.block_rounded,
                    size: 14,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                  ),
              ],
            ),
          ),
        ),
        if (expanded) ...[
          if (topics.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.xl,
                0,
                AppSpacing.sm,
                AppSpacing.xs,
              ),
              child: _GroupHint(text: '还没有会话，点 + 新建。'),
            )
          else
            for (final topic in topics)
              Padding(
                padding: const EdgeInsets.only(left: AppSpacing.lg),
                child: _buildGroupTile(
                  context,
                  topic,
                  selected,
                  runBadge: chatRunStateLabel(topic.run?.state ?? ''),
                  runActive: topic.run?.isActive ?? false,
                ),
              ),
        ],
      ],
    );
  }

  /// 记录分身对话对某台设备的资格判定依据（同一签名只记一次）。
  ///
  /// 用于定位「尚未上报可执行的远程会话动作」：把设备名册里该实例上报的
  /// `app.invoke` 子动作及其会话标志、安装态快照与界面据此推出的候选集合
  /// 一并写进运行日志，对照即可判断是上报端没带动作还是界面解析漏掉。
  void _logSatDialogRoster(
    ChatDeviceStatus device, {
    required Map<String, ManagedApp> catalog,
    required Set<String> sessionApps,
    required Set<String> installed,
    required List<String> appIds,
    required bool isLocal,
  }) {
    final actionParts = <String>[];
    for (final spec in dialogueCarrierSpecsOf(device)) {
      for (final action in spec.actions) {
        actionParts.add(
          '${action.id}'
          '[instruction=${action.required.contains('instruction')}'
          ',remoteSession=${action.remoteSession}'
          ',sessionResume=${action.sessionResume}'
          ',projectDirectory=${action.projectDirectory}]',
        );
      }
    }
    final appParts = <String>[
      for (final app in device.apps)
        '${app.appId}(installed=${app.installed}'
            ',unsupported=${app.unsupported})',
    ];
    final signature = <String>[
      device.slotId,
      device.terminalId,
      device.kind.name,
      device.online ? 'online' : 'offline',
      isLocal ? 'local' : 'remote',
      device.platform,
      'dialogDefault=${device.dialogDefaultEngineEnabled}',
      'caps=${device.capabilities.join(',')}',
      'actions=${actionParts.join(';')}',
      'sessionApps=${sessionApps.join(',')}',
      'installed=${installed.join(',')}',
      'apps=${appParts.join(';')}',
      'candidates=${appIds.join(',')}',
    ].join('|');
    if (_rosterDiagLogged[device.slotId] == signature) {
      return;
    }
    _rosterDiagLogged[device.slotId] = signature;
    AppLogger.instance.info(
      'SatDialog',
      '设备名册资格${isLocal ? '（本机）' : ''} '
          'name=${device.name} slot=${device.slotId} terminal=${device.terminalId} '
          'kind=${device.kind.name} online=${device.online} '
          'platform=${device.platform} '
          'dialogDefaultEngine=${device.dialogDefaultEngineEnabled} '
          'capabilities=${device.capabilities} '
          'appInvokeActions=[${actionParts.join('; ')}] '
          'apps=[${appParts.join('; ')}] '
          '→ sessionApps=${sessionApps.toList()} '
          'installed=${installed.toList()} '
          'candidates=${appIds.where((id) => catalog.containsKey(id)).toList()}',
    );
  }

  Future<void> _createSatelliteTopic(
    ChatDeviceStatus device,
    String appId,
  ) async {
    if (!device.online) {
      context.showAppMessage(
        '${widget.service.isLocalPrimaryDevice(device) ? '本机' : '分身'}离线，仅可查看历史',
      );
      return;
    }
    await _showTopicDialog(
      kind: ChatTopicKind.complex,
      initialTerminalId: device.terminalId,
      initialAppId: appId,
    );
  }

  Widget _buildGroupTile(
    BuildContext context,
    ChatTopic topic,
    String? selected, {
    String runBadge = '',
    bool runActive = false,
  }) {
    return _GroupTile(
      icon: topic.isComplex
          ? Icons.task_alt_outlined
          : topic.isAuto
          ? Icons.auto_awesome_outlined
          : Icons.forum_outlined,
      name: topic.name,
      subtitle: topic.isComplex
          ? <String>[
              _topicDeviceLabel(topic),
              _appLabel(topic.appId),
              _scopeLabel(topic),
              '最近活动 ${formatDateTime(topic.lastActive)}',
            ].where((part) => part.isNotEmpty).join(' · ')
          : '${_appLabel(topic.appId)} · '
                '${_scopeLabel(topic)} · '
                '${topic.participants.length} 个分身 · 最近活动 '
                '${formatDateTime(topic.lastActive)}',
      badge: runBadge.isNotEmpty ? runBadge : null,
      badgeActive: runActive,
      selected: topic.id == selected,
      onTap: () => widget.onSelect?.call(topic.id),
      menu: PopupMenuButton<String>(
        tooltip: '群操作',
        iconSize: 18,
        padding: EdgeInsets.zero,
        icon: const Icon(Icons.more_horiz_rounded, size: 18),
        onSelected: (value) {
          if (value == 'edit') {
            _showTopicDialog(topic: topic);
          } else if (value == 'archive') {
            _archiveTopic(topic);
          }
        },
        itemBuilder: (context) => <PopupMenuEntry<String>>[
          PopupMenuItem<String>(
            value: 'edit',
            child: Text(
              topic.isComplex ? '编辑（终端 / 应用 / 范围）' : '编辑群（应用 / 动作 / 范围 / 成员）',
            ),
          ),
          const PopupMenuItem<String>(value: 'archive', child: Text('归档（只读）')),
        ],
      ),
    );
  }

  /// 工作范围显示名：工程 / 分组 / 未绑定。
  String _scopeLabel(ChatTopic topic) {
    if (topic.scopeType == 'group') {
      return '分组 ${_groupLabel(topic.scopeId)}';
    }
    if (topic.scopeType == 'project' || topic.projectId.isNotEmpty) {
      return _projectLabel(topic.projectId);
    }
    return '未绑定工作范围';
  }

  String _groupLabel(String groupId) {
    if (groupId.isEmpty) {
      return '未绑定分组';
    }
    for (final group in _groupOptions) {
      if (group.id == groupId) {
        return group.name;
      }
    }
    return '分组已移除';
  }

  /// 会话行上的分身身份：`本机` 或设备名；找不到设备时为空，不占位。
  String _topicDeviceLabel(ChatTopic topic) {
    final slotId = topic.instanceId;
    if (slotId.isEmpty) {
      return '';
    }
    for (final device in widget.service.devices) {
      if (device.slotId != slotId) {
        continue;
      }
      if (widget.service.isLocalPrimaryDevice(device)) {
        return '本机';
      }
      return device.name.trim().isEmpty ? device.slotId : device.name.trim();
    }
    return '';
  }

  /// 灰掉的「+」点开后的说明：先区分「账号没启用」与「分身没上报动作」，
  /// 前者给一键跳转应用页的入口，别让用户只能盯着灰按钮猜。
  Future<void> _showSessionUnavailable(
    BuildContext context,
    ChatDeviceStatus device,
    String appId,
    String name,
    ChatCapabilityApp? reportApp,
  ) async {
    final store = AppScope.maybeOf(context)?.appCatalog;
    final signedIn = store?.signedIn ?? false;
    final isLocal = widget.service.isLocalPrimaryDevice(device);
    final deviceLabel = isLocal
        ? '本机'
        : (device.name.trim().isEmpty ? device.slotId : device.name.trim());
    final status = reportApp?.status ?? '';
    final detail = reportApp?.detail ?? '';
    final String message;
    final bool canJumpToApps;
    switch (status) {
      case 'disabledByAccount':
        message =
            '「$name」已在账号里停用，$deviceLabel 不会上报它的可执行会话动作。\n\n'
            '请到「应用」页启用「$name」；启用后会同步到账号，'
            '分身重新拉取清单后即可新建会话。';
        canJumpToApps = true;
      case 'notInstalled':
        message =
            '没有检测到「$name」已安装。\n\n'
            '请在「应用」页确认安装路径或配置可执行文件；'
            '检测不到安装时不会上报可执行会话动作。';
        canJumpToApps = true;
      case 'unsupportedPlatform':
        message = '当前设备平台不支持「$name」，无法在本机执行远程应用会话。';
        canJumpToApps = false;
      case 'noSessionAction':
        message =
            '「$name」已安装并启用，但上报的动作没有满足远程应用会话资格'
            '${detail.isEmpty ? '' : '（$detail）'}。\n\n'
            '需要动作同时支持 instruction、remoteSession、sessionResume 与 '
            'projectDirectory；请升级分身端或检查应用适配。';
        canJumpToApps = false;
      case 'notSmart':
        message = '「$name」是普通应用，不能用于分身对话；请改用智能应用。';
        canJumpToApps = false;
      default:
        // 投影尚未到达（无 v2 apps 字段）时的兜底：仍按订阅状态给提示。
        final subscribed = store?.isSubscribed(appId) ?? false;
        final notEnabled = store != null && signedIn && !subscribed;
        message = notEnabled
            ? '「$name」还没有在账号里启用，$deviceLabel 不会上报它的可执行会话动作。\n\n'
                  '请到「应用」页为「$name」配置并启用（或订阅）；启用后会同步到账号，'
                  '分身重新拉取清单后即可新建会话。'
            : '「$name」已安装，但${isLocal ? '本机' : '$deviceLabel 分身'}上报的'
                  '能力清单里没有可执行的远程会话动作。\n\n'
                  '可能是分身版本较旧，或能力清单尚未刷新；请稍后重试，'
                  '并确认「$name」已在「应用」页启用。';
        canJumpToApps = notEnabled;
    }
    final onOpenApps = widget.onOpenApps;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('暂不能新建「$name」会话'),
        content: SizedBox(width: 420, child: SelectableText(message)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('知道了'),
          ),
          if (canJumpToApps && onOpenApps != null)
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                onOpenApps();
              },
              child: const Text('去应用页启用'),
            ),
        ],
      ),
    );
  }

  /// 应用显示名：已订阅应用里有就用中文名，没有就回落到 id。
  String _appLabel(String appId) {
    if (appId.isEmpty) {
      return '未绑定应用';
    }
    if (appId == 'dialog') {
      return '默认对话';
    }
    for (final app in _subscribedApps) {
      if (app.id == appId) {
        return app.name;
      }
    }
    return appId;
  }

  Iterable<ManagedApp> get _subscribedApps {
    final store = AppScope.maybeOf(context)?.appCatalog;
    if (store != null) {
      return store.subscribedApps;
    }
    // 测试宿主或尚未接入组合根时没有目录；应用名回落到 id。
    return const <ManagedApp>[];
  }

  /// 项目显示名：只拿到 projectId，名字从服务端下发的项目注册表里取。
  String _projectLabel(String projectId) {
    if (projectId.isEmpty) {
      return '未绑定项目';
    }
    for (final project in widget.service.projects) {
      if (project.id == projectId) {
        return project.name;
      }
    }
    return '项目已移除';
  }

  Future<void> _archiveTopic(ChatTopic topic) async {
    final confirmed = await showAppConfirm(
      context,
      title: '归档任务群「${topic.name}」',
      message: '归档后群变只读，不能再发消息或派发任务；30 天后历史会被清理。',
      actionLabel: '归档',
    );
    if (!confirmed) {
      return;
    }
    widget.service.archiveTopic(topic.id);
  }

  Widget _buildFullHeader(BuildContext context, ChatTopic? topic) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: PageHeader(
        title: topic == null ? '群组' : topic.name,
        subtitle: topic == null
            ? '默认群「大厅」+ 任务群（多终端）+ 远程应用会话（单分身持续对话）'
            : topic.isComplex
            ? '远程应用会话 · ${_appLabel(topic.appId)} · ${_projectLabel(topic.projectId)} · '
                  '${_statusLabel(topic.status)}'
            : '${topic.origin == 'auto' ? '自动主题' : '任务群'} · '
                  '${_statusLabel(topic.status)} · 最近活动 '
                  '${formatDateTime(topic.lastActive)}',
        trailing: topic == null
            ? _CreateTopicButton(onCreate: _showCreateDialog)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (topic.isAuto && !topic.nameLocked && !topic.isArchived)
                    IconButton(
                      tooltip: '固定当前名字（之后模型不能改）',
                      icon: const Icon(Icons.lock_outlined),
                      onPressed: () {
                        final id = topic.id;
                        final name = topic.name;
                        widget.service.renameTopic(id, name, byUser: true);
                      },
                    ),
                  if (!topic.isArchived)
                    IconButton(
                      tooltip: '编辑应用 / 项目 / 参与终端',
                      icon: const Icon(Icons.tune),
                      onPressed: () => _showTopicDialog(topic: topic),
                    ),
                  if (!topic.isArchived)
                    IconButton(
                      tooltip: '归档（只读）',
                      icon: const Icon(Icons.archive_outlined),
                      onPressed: () {
                        widget.service.archiveTopic(topic.id);
                        setState(() => _openTopicId = null);
                      },
                    ),
                  IconButton(
                    tooltip: '返回列表',
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () => setState(() => _openTopicId = null),
                  ),
                ],
              ),
      ),
    );
  }

  /// 侧栏里的紧凑标题：一行放下标题、计数与操作，操作收进图标按钮。
  Widget _buildCompactHeader(BuildContext context, ChatTopic? topic) {
    final scheme = Theme.of(context).colorScheme;
    final count = widget.service.allTopics.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.xs,
      ),
      child: Row(
        children: [
          Icon(
            topic == null ? Icons.topic_outlined : Icons.forum_outlined,
            size: 16,
            color: scheme.primary,
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    topic?.name ?? '群组',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.title,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                if (topic == null && count > 0) ...[
                  const SizedBox(width: AppSpacing.xs),
                  _CountBadge(count: count),
                ],
              ],
            ),
          ),
          if (topic == null)
            _CreateTopicButton(onCreate: _showCreateDialog)
          else ...[
            _CompactIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: '返回列表',
              onPressed: () => setState(() => _openTopicId = null),
            ),
            PopupMenuButton<String>(
              tooltip: '群操作',
              iconSize: 18,
              padding: EdgeInsets.zero,
              icon: const Icon(Icons.more_vert_rounded, size: 18),
              onSelected: (value) {
                if (value == 'lock') {
                  widget.service.renameTopic(
                    topic.id,
                    topic.name,
                    byUser: true,
                  );
                } else if (value == 'edit') {
                  _showTopicDialog(topic: topic);
                } else if (value == 'archive') {
                  widget.service.archiveTopic(topic.id);
                  setState(() => _openTopicId = null);
                }
              },
              itemBuilder: (context) => <PopupMenuEntry<String>>[
                if (topic.isAuto && !topic.nameLocked && !topic.isArchived)
                  const PopupMenuItem<String>(
                    value: 'lock',
                    child: Text('固定当前名字'),
                  ),
                if (!topic.isArchived)
                  const PopupMenuItem<String>(
                    value: 'edit',
                    child: Text('编辑应用 / 项目 / 参与终端'),
                  ),
                if (!topic.isArchived)
                  const PopupMenuItem<String>(
                    value: 'archive',
                    child: Text('归档（只读）'),
                  ),
              ],
            ),
          ],
          if (widget.onClose != null)
            _CompactIconButton(
              icon: Icons.close_rounded,
              tooltip: '关闭群组',
              onPressed: widget.onClose!,
            ),
        ],
      ),
    );
  }

  Widget _buildFilters(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!widget.compact) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        child: Wrap(
          spacing: AppSpacing.sm,
          children: [
            for (final (id, label) in _filters)
              ChoiceChip(
                label: Text(label),
                selected: _filter == id,
                onSelected: (_) => setState(() => _filter = id),
              ),
          ],
        ),
      );
    }
    // 侧栏窄：横向滚动放一行，避免四个 chip 换行把列表压到底部。
    return SizedBox(
      height: 32,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        itemCount: _filters.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.xs),
        itemBuilder: (context, index) {
          final (id, label) = _filters[index];
          final selected = _filter == id;
          return ChoiceChip(
            label: Text(label),
            selected: selected,
            onSelected: (_) => setState(() => _filter = id),
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
            labelStyle: TextStyle(
              fontSize: AppTextSizes.small,
              color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          );
        },
      ),
    );
  }

  Widget _buildList(BuildContext context) {
    final topics = _visible;
    if (topics.isEmpty) {
      return const Center(child: Text('还没有会话；点右上角新建任务群或远程应用会话'));
    }
    return ListView.separated(
      padding: const EdgeInsets.all(AppSpacing.lg),
      itemCount: topics.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.xs),
      itemBuilder: (context, index) {
        final topic = topics[index];
        return ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.md),
          ),
          leading: Icon(
            topic.isAuto ? Icons.auto_awesome_outlined : Icons.topic_outlined,
          ),
          title: Text(topic.name),
          subtitle: Text(
            '${_statusLabel(topic.status)} · ${topic.appId.isEmpty ? '未绑定应用' : topic.appId} · '
            '${formatDateTime(topic.lastActive)}',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            setState(() => _openTopicId = topic.id);
            widget.service.loadTopicMessages(topic.id);
          },
        );
      },
    );
  }

  /// 侧栏列表：每行是一张卡片，名称一行，状态与时间一行。
  Widget _buildCompactList(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final topics = _visible;
    if (topics.isEmpty) {
      return EmptyState(
        icon: Icons.topic_outlined,
        title: _filter == 'all' ? '还没有任务群' : '这个筛选下没有群',
        message: _filter == 'all'
            ? '派发任务时会自动创建，也可以点标题右侧的新建。'
            : '换一个筛选看看，归档前群会一直保留。',
        compact: true,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.sm,
      ),
      itemCount: topics.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.xs),
      itemBuilder: (context, index) {
        final topic = topics[index];
        return Material(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(AppRadii.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadii.md),
            onTap: () {
              setState(() => _openTopicId = topic.id);
              widget.service.loadTopicMessages(topic.id);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadii.md),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(
                        topic.isAuto
                            ? Icons.auto_awesome_outlined
                            : Icons.topic_outlined,
                        size: 14,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          topic.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodyStrong(scheme),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      _StatusPill(status: topic.status),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      '最近活动 ${formatDateTime(topic.lastActive)}',
                      if (topic.appId.isNotEmpty) topic.appId,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.small(scheme),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTimeline(BuildContext context, ChatTopic topic) {
    final messages = widget.service.topicMessages;
    if (messages.isEmpty) {
      return const Center(child: Text('这个群还没有消息'));
    }
    return Column(
      children: [
        if (widget.service.hasMoreTopicMessages)
          TextButton.icon(
            onPressed: () =>
                widget.service.loadTopicMessages(topic.id, older: true),
            icon: const Icon(Icons.expand_more),
            label: const Text('加载更早的消息'),
          ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            itemCount: messages.length,
            itemBuilder: (context, index) {
              final message = messages[index];
              return ListTile(
                dense: true,
                title: Text('${message.from.name}：${message.text}'),
                subtitle: Text(formatDateTime(message.createdAt)),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 侧栏时间线：发送者与时间一行，正文另起一行，读起来像聊天而不是表格。
  Widget _buildCompactTimeline(BuildContext context, ChatTopic topic) {
    final scheme = Theme.of(context).colorScheme;
    final messages = widget.service.topicMessages;
    if (messages.isEmpty) {
      return EmptyState(
        icon: Icons.forum_outlined,
        title: '这个群还没有消息',
        message: '派发到这个群的任务与结果会出现在这里。',
        compact: true,
      );
    }
    return Column(
      children: [
        if (widget.service.hasMoreTopicMessages)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: TextButton.icon(
              onPressed: () =>
                  widget.service.loadTopicMessages(topic.id, older: true),
              icon: const Icon(Icons.expand_more, size: 16),
              label: const Text('加载更早的消息'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                textStyle: TextStyle(fontSize: AppTextSizes.small),
              ),
            ),
          ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm,
              AppSpacing.xs,
              AppSpacing.sm,
              AppSpacing.sm,
            ),
            itemCount: messages.length,
            itemBuilder: (context, index) {
              final message = messages[index];
              return Container(
                margin: const EdgeInsets.only(bottom: AppSpacing.xs),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(AppRadii.md),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            message.from.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.small,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Text(
                          formatDateTime(message.createdAt),
                          style: AppTextStyles.captionFaint(scheme),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      message.text,
                      style: TextStyle(
                        fontSize: AppTextSizes.bodyLarge,
                        color: scheme.onSurface,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Future<void> _showCreateDialog(String kind) => _showTopicDialog(kind: kind);

  /// 新建 / 编辑：任务群（多终端）或远程应用会话（单终端 + 应用 + 项目）。
  ///
  /// 工程选项在弹窗打开之后才去读：读清单要打网络和 Git，等它回来再弹窗，
  /// 「点新建」就会像卡住好几秒。弹窗里用「正在读取工程…」占位。
  ///
  /// [initialTerminalId] / [initialAppId] 只在新建时使用：分身对话里点某个
  /// 已安装应用的 +，表单直接落到该分身与该应用，不让用户再选一遍。
  Future<void> _showTopicDialog({
    ChatTopic? topic,
    String? kind,
    String? initialTerminalId,
    String? initialAppId,
  }) async {
    final formKind = topic?.kind ?? kind ?? ChatTopicKind.group;
    final result = await showDialog<_TopicFormResult>(
      context: context,
      builder: (context) => _TopicFormDialog(
        service: widget.service,
        options: const <TopicProjectOption>[],
        optionsLoader: widget.loadProjectOptions,
        groupsLoader: widget.loadGroupOptions,
        kind: formKind,
        existing: topic,
        initialTerminalId: initialTerminalId,
        initialAppId: initialAppId,
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    if (topic == null) {
      widget.service.createTopic(
        name: result.name,
        kind: result.kind,
        appId: result.appId,
        actionId: result.actionId,
        projectId: result.projectId,
        scopeType: result.scopeType,
        scopeId: result.scopeId,
        participants: result.participants,
        invokeArgs: result.invokeArgs,
      );
    } else {
      widget.service.updateTopic(
        topic.id,
        appId: result.appId,
        actionId: result.actionId,
        projectId: result.projectId,
        scopeType: result.scopeType,
        scopeId: result.scopeId,
        participants: result.participants,
        invokeArgs: result.kind == ChatTopicKind.complex
            ? result.invokeArgs
            : null,
      );
    }
  }

  static String _statusLabel(String status) => switch (status) {
    'sleeping' => '已休眠',
    'archived' => '已归档',
    _ => '进行中',
  };
}

/// 群列表标题旁的数量角标。
class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Text('$count', style: AppTextStyles.caption(scheme)),
    );
  }
}

/// 群状态小药丸：进行中 / 已休眠 / 已归档。
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (label, color) = switch (status) {
      'archived' => ('已归档', scheme.outline),
      'sleeping' => ('已休眠', scheme.tertiary),
      _ => ('进行中', scheme.primary),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: AppTextSizes.caption, color: color),
      ),
    );
  }
}

/// 侧栏标题上的小图标按钮：比默认 IconButton 更紧凑。
class _CompactIconButton extends StatelessWidget {
  const _CompactIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 18, color: color),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
    );
  }
}

/// 「新建」入口：先选会话类型，再开对应表单。
///
/// 任务群与远程应用会话的字段完全不同，一个表单塞两套规则会互相干扰；用一步
/// 选择把两种形态分开，也让新用户看得见「远程应用会话」这个入口。
class _CreateTopicButton extends StatelessWidget {
  const _CreateTopicButton({required this.onCreate});

  final ValueChanged<String> onCreate;

  Future<void> _pick(BuildContext context) async {
    final kind = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('新建会话'),
        children: <Widget>[
          SimpleDialogOption(
            key: const ValueKey<String>('create-group'),
            onPressed: () => Navigator.pop(context, ChatTopicKind.group),
            child: const ListTile(
              leading: Icon(Icons.groups_2_outlined),
              title: Text('任务群'),
              subtitle: Text('多台分身 + 一个智能应用 + 工程/分组，全员并行对话'),
            ),
          ),
          SimpleDialogOption(
            key: const ValueKey<String>('create-complex'),
            onPressed: () => Navigator.pop(context, ChatTopicKind.complex),
            child: const ListTile(
              leading: Icon(Icons.task_alt_outlined),
              title: Text('分身任务'),
              subtitle: Text('一台分身 + 一个智能应用 + 工程/分组，消息直达应用'),
            ),
          ),
        ],
      ),
    );
    if (kind != null) {
      onCreate(kind);
    }
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: '新建会话',
      onPressed: () => _pick(context),
      icon: const Icon(Icons.add_comment_outlined, size: 18),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
    );
  }
}

/// 左侧群列表里的一行：图标 + 名称 + 副标题 + 可选角标与操作菜单。
///
/// 默认群没有 [menu]，因此没有任何删除/归档入口。
class _GroupTile extends StatelessWidget {
  const _GroupTile({
    required this.icon,
    required this.name,
    required this.subtitle,
    required this.selected,
    required this.onTap,
    this.badge,
    this.badgeActive = false,
    this.menu,
  });

  final IconData icon;
  final String name;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;
  final Widget? menu;

  /// §6.3：轮次状态徽标；true 时用主色高亮（在途）。
  final bool badgeActive;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppRadii.md);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Material(
        color: selected
            ? scheme.primaryContainer.withValues(alpha: 0.5)
            : scheme.surface,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.sm,
            ),
            decoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(
                color: selected
                    ? scheme.primary.withValues(alpha: 0.55)
                    : scheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.bodyStrong(scheme),
                            ),
                          ),
                          if (badge != null) ...[
                            const SizedBox(width: AppSpacing.xs),
                            _GroupBadge(label: badge!, active: badgeActive),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.small(scheme),
                      ),
                    ],
                  ),
                ),
                ?menu,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 群列表的分区标题：任务群。
class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.label, this.count});

  final String label;

  /// 分组条目数；只有一个固定条目（如「本机」）时不传，避免显示无意义的 1。
  final int? count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xs,
        AppSpacing.xs,
        AppSpacing.xs,
        0,
      ),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          if (count != null)
            Text('$count', style: AppTextStyles.captionFaint(scheme)),
        ],
      ),
    );
  }
}

/// 群列表的空状态提示。
class _GroupHint extends StatelessWidget {
  const _GroupHint({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xs,
        AppSpacing.xs,
        AppSpacing.xs,
        0,
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          height: 1.4,
          color: scheme.outline,
        ),
      ),
    );
  }
}

/// 群名旁的小角标（目前只有「默认」）。
class _GroupBadge extends StatelessWidget {
  const _GroupBadge({required this.label, this.active = false});

  final String label;

  /// true 时用主色高亮（轮次在途）；默认用次要容器色。
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: active
            ? scheme.primary.withValues(alpha: 0.14)
            : scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: active ? FontWeight.w600 : null,
          color: active ? scheme.primary : scheme.onSecondaryContainer,
        ),
      ),
    );
  }
}

/// 本机项目在「新建 / 编辑任务群」里的选项。
///
/// [disabledReason] 非空表示不可选（例如没有配置远程仓库）。
/// [fromCloud] 表示这条来自账号目录（`/api/me/inventory`），此时
/// [presentTerminals] 是哪些设备已经下载了它；远程应用会话只允许选当前执行分身
/// 已下载的工程，未下载的在提示里单独列出，而不是伪装成「不存在」。
class TopicProjectOption {
  const TopicProjectOption({
    required this.name,
    this.remoteUrl = '',
    this.projectId = '',
    this.groupId = '',
    this.disabledReason = '',
    this.presentTerminals = const <String>{},
    this.fromCloud = false,
  });

  final String name;
  final String remoteUrl;

  /// 匹配到的服务端注册表 id；空串表示还没上报到云端。
  final String projectId;

  /// 所属账号工程分组 id；空串表示未分组或旧服务端没有分组。
  final String groupId;

  final String disabledReason;

  /// 已下载该工程的终端 id（仅 [fromCloud] 时可信）。
  final Set<String> presentTerminals;

  /// 是否来自账号目录；旧服务端没有清单接口时为 false。
  final bool fromCloud;

  bool get selectable => disabledReason.isEmpty && projectId.isNotEmpty;

  bool isPresentOn(String terminalId) =>
      terminalId.isNotEmpty && presentTerminals.contains(terminalId);
}

/// 账号工程分组选项；旧服务端没有稳定 id 时不可选。
class TopicGroupOption {
  const TopicGroupOption({
    required this.id,
    required this.name,
    this.projectIds = const <String>[],
  });

  final String id;
  final String name;
  final List<String> projectIds;

  bool get selectable => id.isNotEmpty;
}

class _TopicFormResult {
  const _TopicFormResult({
    required this.name,
    required this.kind,
    required this.appId,
    required this.actionId,
    required this.projectId,
    required this.scopeType,
    required this.scopeId,
    required this.participants,
    this.invokeArgs = const <String, dynamic>{},
  });

  final String name;
  final String kind;
  final String appId;
  final String actionId;
  final String projectId;
  final String scopeType;
  final String scopeId;
  final List<String> participants;
  final Map<String, dynamic> invokeArgs;
}

/// 会话表单：任务群（多终端）或远程应用会话（唯一执行终端 + 应用动作 + 项目）。
///
/// 项目按铁规则过滤：没有远程 Git 地址的项目置灰并提示先设置远程仓库。
/// 远程应用会话的动作只从「目标分身已上报、且带 instruction 参数」的清单里选：
/// 每条消息原样作为指令下发，没有 instruction 的动作没法对话。
class _TopicFormDialog extends StatefulWidget {
  const _TopicFormDialog({
    required this.service,
    required this.options,
    required this.kind,
    this.existing,
    this.optionsLoader,
    this.groupsLoader,
    this.initialTerminalId,
    this.initialAppId,
  });

  final ChatController service;
  final List<TopicProjectOption> options;
  final String kind;
  final ChatTopic? existing;

  /// 新建时的预选执行终端（分身对话里从某个应用节点进入）。
  final String? initialTerminalId;

  /// 新建时的预选应用。
  final String? initialAppId;

  /// 工程选项的异步来源：给了就在弹窗打开后后台读，不阻塞弹窗出现。
  final Future<List<TopicProjectOption>> Function()? optionsLoader;
  final Future<List<TopicGroupOption>> Function()? groupsLoader;

  @override
  State<_TopicFormDialog> createState() => _TopicFormDialogState();
}

class _TopicFormDialogState extends State<_TopicFormDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late String _appId = widget.existing?.appId ?? widget.initialAppId ?? '';
  late String _actionId = widget.existing?.actionId ?? '';
  late String _projectId = widget.existing?.projectId ?? '';
  late String _scopeType =
      widget.existing?.scopeType == 'group' ||
          widget.existing?.scopeType == 'project'
      ? widget.existing!.scopeType
      : 'project';
  late String _scopeId = widget.existing?.scopeId.isNotEmpty == true
      ? widget.existing!.scopeId
      : (widget.existing?.projectId ?? '');
  late String _groupId = _scopeType == 'group' ? _scopeId : '';
  static const String _ungroupedKey = '__ungrouped__';
  String _groupKey = _ungroupedKey;
  bool _groupChosenByUser = false;
  late String _terminalId =
      widget.existing?.isComplex == true &&
          widget.existing!.participants.isNotEmpty
      ? widget.existing!.participants.first
      : (widget.initialTerminalId ?? '');
  late final Set<String> _participants = <String>{
    ...?widget.existing?.participants,
    // 任务群新建时默认勾上自己：至少要有一个参与终端。
    if (widget.existing == null && !_isComplex && widget.service.self != null)
      widget.service.self!.id,
  };
  String _error = '';

  /// 任务级运行参数（`topic.invokeArgs` 形状：只存与默认值的差异）。
  late Map<String, dynamic> _invokeArgs = <String, dynamic>{
    ...?widget.existing?.invokeArgs,
  };

  /// 当前 `_invokeArgs` 对应的动作 id；切换动作时清空旧参数。
  late String _argsActionId = widget.existing?.actionId ?? '';

  /// 从具体应用节点点「+」进入时的预选值：在能力清单到位前 / 暂时不可用时
  /// 必须守住，绝不能被 _normalizeComplex 悄悄改写成默认对话（dialog）。
  late String? _pinnedTerminalId = widget.existing == null
      ? widget.initialTerminalId
      : null;
  late String? _pinnedAppId = widget.existing == null
      ? widget.initialAppId
      : null;

  /// 工程选项：先空着，后台读回来再填。
  late List<TopicProjectOption> _options = widget.options;
  late List<TopicGroupOption> _groups = const <TopicGroupOption>[];

  /// 工程选项还在读（要打网络和 Git）。
  bool _loadingOptions = false;

  /// 工程选项读失败：给出原因，别让下拉框空着像「没有工程」。
  bool _optionsFailed = false;

  /// 可选内容指纹，用来判断控制器变化是否影响这个表单。
  late String _serviceSignature;

  bool get _isCreate => widget.existing == null;

  bool get _isComplex => widget.kind == ChatTopicKind.complex;

  @override
  void initState() {
    super.initState();
    _groupKey = _selectedGroupKey;
    // 设备名册会后到：分身上线后候选动作才出现，不监听就一直停在空态。
    widget.service.addListener(_handleServiceChanged);
    _serviceSignature = _currentServiceSignature();
    final loader = widget.optionsLoader;
    if (loader != null) {
      _loadingOptions = true;
      unawaited(_loadOptions(loader));
    }
    final groupsLoader = widget.groupsLoader;
    if (groupsLoader != null) {
      unawaited(_loadGroups(groupsLoader));
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_handleServiceChanged);
    _name.dispose();
    super.dispose();
  }

  /// 控制器变了就重建：候选执行终端、动作清单都来自它。
  ///
  /// 只在「可选内容真的变了」时重建：控制器每次收到消息都会通知，
  /// 无差别 setState 会让这个弹窗跟着聊天消息一起抖。
  void _handleServiceChanged() {
    if (!mounted) {
      return;
    }
    final signature = _currentServiceSignature();
    if (signature == _serviceSignature) {
      return;
    }
    _serviceSignature = signature;
    setState(() {});
  }

  /// 可选内容的指纹：候选动作 + 可选终端。
  String _currentServiceSignature() {
    final buffer = StringBuffer();
    for (final option in _complexOptions) {
      buffer.write('${option.terminalId}:${option.appId}:${option.actionId};');
    }
    for (final device in widget.service.devices) {
      buffer.write('d${device.terminalId};');
    }
    for (final member in widget.service.members) {
      buffer.write('m${member.id};');
    }
    return buffer.toString();
  }

  /// 后台读工程选项；失败只提示，不让整个弹窗打不开。
  Future<void> _loadOptions(
    Future<List<TopicProjectOption>> Function() loader,
  ) async {
    try {
      final options = await loader();
      if (!mounted) {
        return;
      }
      setState(() {
        _options = options;
        _loadingOptions = false;
        _normalizeGroup();
        _syncGroupKeyFromSelection();
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '读取工程选项失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingOptions = false;
        _optionsFailed = true;
      });
    }
  }

  Future<void> _loadGroups(
    Future<List<TopicGroupOption>> Function() loader,
  ) async {
    try {
      final groups = await loader();
      if (mounted) {
        setState(() {
          _groups = groups;
          _normalizeGroup();
          _syncGroupKeyFromSelection();
        });
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Chat',
        '读取工程分组选项失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isComplex) {
      _normalizeComplex();
    }
    final title = _isComplex
        ? (_isCreate ? '新建分身任务' : '编辑分身任务')
        : (_isCreate ? '新建任务群' : '编辑任务群');
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_isComplex) ..._buildComplexFields(context),
              if (!_isComplex) ..._buildGroupFields(context),
              if (_error.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                SelectableText(
                  _error,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _canSubmit ? _submit : null,
          child: Text(_isCreate ? '创建' : '保存'),
        ),
      ],
    );
  }

  /// 远程应用会话一个候选执行终端都没有时根本建不出来：按钮置灰。
  ///
  /// 置灰比「点了创建再报『必须选择执行终端、应用和动作』」好——那句话在
  /// 没有任何可选项时等于无解，用户只会觉得界面坏了。
  ///
  /// 编辑旧任务不置灰：老绑定还在，只是执行分身这会儿不在线，用户仍要能保存。
  bool get _canSubmit => !(_isComplex && _isCreate && _complexOptions.isEmpty);

  /// 远程应用会话可选项：目标终端已上报且满足全部资格的应用动作。
  ///
  /// 候选是「分身」+「本机主终端」：本机本身也是 executor，可以跑 remote_agent
  /// 会话；移动主终端等其它 primary 实例仍不进来（那不是「本机」）。
  /// 「在线」不等于「能执行」：判定统一走 [isRemoteAppSessionAction]，
  /// 终端页展示的也是同一份结论，避免两处各说各话。
  List<_ComplexActionOption> get _complexOptions {
    final options = <_ComplexActionOption>[];
    for (final device in widget.service.devices) {
      if (!device.isSatellite && !widget.service.isLocalPrimaryDevice(device)) {
        continue;
      }
      // 离线只影响「现在能不能执行」，不影响能不能先把绑定建起来：
      // 这里只看能力链，执行时服务端仍会按在线状态拦截。
      if (!complexTaskReadinessOf(device, requireOnline: false).isReady) {
        continue;
      }
      for (final action in remoteAppSessionActionsOf(device)) {
        final appId = action.id.split('.').first;
        if (appId.isEmpty) {
          continue;
        }
        options.add(
          _ComplexActionOption(
            terminalId: device.terminalId,
            terminalName: device.name,
            appId: appId,
            actionId: action.id,
            action: action,
          ),
        );
      }
    }
    return options;
  }

  /// 空态文案：把「哪台设备在线、卡在哪一层、下一步做什么」一次说清。
  ///
  /// 最常见的误判是「终端显示这台 Mac mini 在线，为什么建不了远程应用会话」：
  /// 在线只代表有连接，无头 Agent 没有 `app.invoke` 就不能跑远程应用会话。
  /// 这里直接点名设备与本机版本，不再只给一句笼统的「没有可用的执行终端」。
  /// 候选包含本机主终端，所以文案不再假设「一定是分身」。
  String _complexEmptyHint() {
    final candidates = <ChatDeviceStatus>[
      for (final device in widget.service.devices)
        if (device.isSatellite || widget.service.isLocalPrimaryDevice(device))
          device,
    ];
    bool isLocal(ChatDeviceStatus device) =>
        widget.service.isLocalPrimaryDevice(device);
    if (candidates.isEmpty) {
      return '没有可用的执行终端：房间里还没有分身接入。远程应用会话由分身或本机执行，'
          '请先在「终端」配对一台分身，或确认本机已登录并接入聊天室。';
    }
    final online = <ChatDeviceStatus>[
      for (final device in candidates)
        if (device.online) device,
    ];
    if (online.isEmpty) {
      return '没有可用的执行终端：${candidates.length} 台终端当前都不在线，'
          '等它们连上聊天室后再试。';
    }
    final entries = <(ChatDeviceStatus, ComplexTaskReadinessInfo)>[
      for (final device in online)
        (
          device,
          complexTaskReadinessOf(device, hasDialogEngine: _hasDialogEngine),
        ),
    ];
    final blocked = <(ChatDeviceStatus, ComplexTaskReadinessInfo)>[
      for (final entry in entries)
        if (!entry.$2.isReady) entry,
    ];
    if (blocked.isEmpty) {
      // 所有在线终端都就绪时一定有候选动作；走到这里说明清单刚好在刷新。
      return '没有可用的执行终端：在线终端的动作清单暂时不可用，请稍后再试。';
    }
    final names = <String>[
      for (final entry in blocked)
        '${isLocal(entry.$1) ? '本机' : entry.$1.name}（${entry.$2.label}'
            '${entry.$1.version.trim().isEmpty ? '' : ' · v${entry.$1.version.trim()}'}）',
    ];
    final advice = <String>[];
    for (final entry in blocked) {
      final text = entry.$2.advice;
      if (text.isNotEmpty && !advice.contains(text)) {
        advice.add(text);
      }
    }
    return '没有可用的执行终端：${online.length} 台终端在线，但没有一台能执行远程应用会话'
        '——${names.join('；')}。${advice.join(' ')}';
  }

  /// 一键复制空态里的失败原因。
  ///
  /// 空态点名了设备、版本与卡在哪一层，用户常要把这段话贴出去求助；
  /// 弹窗里的普通文本选不中，所以给一个显式复制入口，免去手抄长句。
  Future<void> _copyComplexEmptyHint() async {
    final title = _isCreate ? '现在还不能创建远程应用会话' : '暂时改不了这个远程应用会话';
    await Clipboard.setData(
      ClipboardData(text: '$title\n${_complexEmptyHint()}'),
    );
    if (!mounted) {
      return;
    }
    context.showAppMessage('已复制失败原因');
  }

  /// 当前可选的工程。
  ///
  /// 远程应用会话列出账号里全部可选工程：分身还没下载的也显示，首次执行时由
  /// 执行端自动克隆并准备好工作环境，不再因为未下载把工程藏起来。
  /// 任务群看全部参与分身：账号目录里有 presence 信息时，只列每台都已下载的
  /// 工程。旧服务端（没有清单）退回旧行为。
  List<TopicProjectOption> get _projectOptionsForTerminal {
    final selectable = _options.where((option) => option.selectable);
    if (_isComplex) {
      return selectable.toList(growable: false);
    }
    if (_participants.isEmpty) {
      return selectable.toList(growable: false);
    }
    return selectable
        .where(
          (option) =>
              !option.fromCloud ||
              _participants.every(
                (terminalId) => option.isPresentOn(terminalId),
              ),
        )
        .toList(growable: false);
  }

  /// 账号里有、但执行目标没下载齐的工程。
  List<TopicProjectOption> get _missingProjectOptions {
    if (_isComplex) {
      return _options
          .where(
            (option) =>
                option.selectable &&
                option.fromCloud &&
                !option.isPresentOn(_terminalId),
          )
          .toList(growable: false);
    }
    if (_participants.isEmpty) {
      return const <TopicProjectOption>[];
    }
    return _options
        .where(
          (option) =>
              option.selectable &&
              option.fromCloud &&
              !_participants.every(
                (terminalId) => option.isPresentOn(terminalId),
              ),
        )
        .toList(growable: false);
  }

  /// 应用顺序：真实智能应用在前，默认对话兜底在后。
  ///
  /// `dialog.dispatch` 由执行端无条件排在最前，如果直接按上报顺序取第一项，
  /// 新建会话会默认落到「默认对话」而不是用户装好的智能应用。
  List<String> _orderedAppIds(Iterable<String> ids) {
    final ordered = <String>[];
    var hasDialog = false;
    for (final id in ids) {
      if (id == 'dialog') {
        hasDialog = true;
      } else {
        ordered.add(id);
      }
    }
    if (hasDialog) {
      ordered.add('dialog');
    }
    return ordered;
  }

  /// 让「终端 → 应用 → 动作 → 工程」始终落在有效值上。
  ///
  /// 预选的终端 / 应用尚未出现在当前候选清单里时保持原值（等能力清单到位），
  /// 不回落到第一项，更不回落到默认对话。
  void _normalizeComplex() {
    final options = _complexOptions;
    final terminals = <String, String>{
      for (final option in options) option.terminalId: option.terminalName,
    };
    if (!terminals.containsKey(_terminalId)) {
      _terminalId = _pinnedTerminalId != null && _pinnedTerminalId!.isNotEmpty
          ? _pinnedTerminalId!
          : (terminals.keys.isEmpty ? '' : terminals.keys.first);
    }
    final apps = _orderedAppIds(<String>{
      for (final option in options)
        if (option.terminalId == _terminalId) option.appId,
    });
    if (!apps.contains(_appId)) {
      _appId = _pinnedAppId != null && _pinnedAppId!.isNotEmpty
          ? _pinnedAppId!
          : (apps.isEmpty ? '' : apps.first);
    }
    final actions = <String>[
      for (final option in options)
        if (option.terminalId == _terminalId && option.appId == _appId)
          option.actionId,
    ];
    // 分身任务不再让用户选动作：默认绑定该应用的对话动作（带 instruction 且
    // 支持远程会话），没有可对话动作时保留空值让就绪检查给出原因。
    if (!actions.contains(_actionId)) {
      _actionId = actions.isEmpty ? '' : actions.first;
    }
    if (_actionId != _argsActionId) {
      _argsActionId = _actionId;
      _invokeArgs = <String, dynamic>{};
    }
    // 新建时自动落到第一个可选工程（未下载的也可以，执行时自动克隆）；
    // 编辑时保留原值，交给提交时校验，避免「打开编辑就悄悄换了工程」。
    if (_isCreate) {
      final projects = _projectOptionsForTerminal;
      if (!projects.any((option) => option.projectId == _projectId)) {
        _projectId = projects.isEmpty ? '' : projects.first.projectId;
      }
    }
    _syncGroupKeyFromSelection();
  }

  List<Widget> _buildComplexFields(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final options = _complexOptions;
    if (options.isEmpty) {
      // 一个候选都没有：别摆一张只剩名称输入框的表单，名字留空也没法生成。
      // 直接说清卡在哪一层、怎么才能建。
      return <Widget>[
        EmptyState(
          icon: Icons.rocket_launch_outlined,
          title: _isCreate ? '现在还不能创建分身任务' : '暂时改不了这个分身任务',
          message: _complexEmptyHint(),
          compact: true,
          action: TextButton.icon(
            onPressed: _copyComplexEmptyHint,
            icon: const Icon(Icons.copy_all_outlined, size: 16),
            label: const Text('复制原因'),
          ),
        ),
      ];
    }
    final localTerminalId = widget.service.localPrimaryDevice?.terminalId ?? '';
    String terminalLabel(_ComplexActionOption option) {
      final local =
          localTerminalId.isNotEmpty && option.terminalId == localTerminalId;
      final name = local ? '${option.terminalName}（本机）' : option.terminalName;
      return _isTerminalOnline(option.terminalId) ? name : '$name（离线）';
    }

    final terminals = <String, String>{
      for (final option in options) option.terminalId: terminalLabel(option),
    };
    final apps = _orderedAppIds(<String>{
      for (final option in options)
        if (option.terminalId == _terminalId) option.appId,
    });
    final pinnedAppUnavailable =
        _pinnedAppId != null &&
        _pinnedAppId!.isNotEmpty &&
        _appId == _pinnedAppId &&
        !apps.contains(_appId);
    return <Widget>[
      DropdownButtonFormField<String>(
        initialValue: terminals.containsKey(_terminalId) ? _terminalId : null,
        isExpanded: true,
        decoration: const InputDecoration(labelText: '执行终端（一台）'),
        items: <DropdownMenuItem<String>>[
          for (final entry in terminals.entries)
            DropdownMenuItem<String>(
              value: entry.key,
              child: Text(entry.value),
            ),
        ],
        onChanged: (value) => setState(() {
          _terminalId = value ?? '';
          _pinnedTerminalId = value;
          // 换了执行终端，应用预选随之失效，按新终端的能力重新选。
          _pinnedAppId = null;
          _argsActionId = '';
          _invokeArgs = <String, dynamic>{};
          _normalizeComplex();
        }),
      ),
      const SizedBox(height: AppSpacing.sm),
      DropdownButtonFormField<String>(
        initialValue: apps.contains(_appId) || pinnedAppUnavailable
            ? _appId
            : null,
        isExpanded: true,
        decoration: const InputDecoration(labelText: '应用'),
        items: <DropdownMenuItem<String>>[
          if (pinnedAppUnavailable)
            DropdownMenuItem<String>(
              value: _appId,
              enabled: false,
              child: Text('${_appName(_appId)}（暂不可用）'),
            ),
          for (final appId in apps)
            DropdownMenuItem<String>(
              value: appId,
              child: Text(_appName(appId)),
            ),
        ],
        onChanged: (value) => setState(() {
          _appId = value ?? '';
          _pinnedAppId = value;
          _argsActionId = '';
          _invokeArgs = <String, dynamic>{};
          _normalizeComplex();
        }),
      ),
      if (pinnedAppUnavailable) ...[
        const SizedBox(height: AppSpacing.xs),
        Text(
          '「${_appName(_appId)}」在这台执行终端上还没有可用的对话动作，'
          '可等分身能力清单刷新后再试，或改选其它应用。',
          style: AppTextStyles.caption(scheme),
        ),
      ] else ...[
        const SizedBox(height: AppSpacing.sm),
        _buildAppCapabilityCard(context),
        _buildRunParamsSection(context),
      ],
      const SizedBox(height: AppSpacing.sm),
      _buildProjectField(context),
      const SizedBox(height: AppSpacing.xs),
      Text(
        '选定分身与智能应用后，每条消息都会作为对话直接发给应用并续接同一段会话；'
        '运行参数按任务保存，默认即可直接运行。',
        style: AppTextStyles.caption(scheme),
      ),
      const SizedBox(height: AppSpacing.md),
      // 名称放在最后、明确写成可选：远程应用会话的名字默认按「应用 · 项目」生成，
      // 放在最前面会被当成唯一必填项，用户填完名字才发现还缺一堆选择。
      if (_isCreate)
        TextField(
          controller: _name,
          maxLength: 24,
          decoration: const InputDecoration(
            labelText: '任务名称（可选）',
            helperText: '留空自动按「应用 · 项目」生成',
          ),
        ),
    ];
  }

  /// 当前执行终端上报的某个智能应用的全部能力动作。
  ///
  /// 优先读 `app.invoke` 投影里的动作清单（含描述与参数 Schema）；旧形状没有
  /// 投影时按动作 id 前缀回退，确保「查看能力」始终能展示对话与参数。
  List<ChatCapabilityAction> _appActionsFor(String terminalId, String appId) {
    if (terminalId.isEmpty || appId.isEmpty) {
      return const <ChatCapabilityAction>[];
    }
    ChatDeviceStatus? device;
    for (final item in widget.service.devices) {
      if (item.terminalId == terminalId) {
        device = item;
        break;
      }
    }
    if (device == null) {
      return const <ChatCapabilityAction>[];
    }
    final result = <ChatCapabilityAction>[];
    for (final spec in dialogueCarrierSpecsOf(device)) {
      if (spec.hasAppProjection) {
        for (final app in spec.apps) {
          if (app.appId == appId) {
            result.addAll(app.actions);
          }
        }
        continue;
      }
      for (final action in spec.actions) {
        if (action.id == appId || action.id.startsWith('$appId.')) {
          result.add(action);
        }
      }
    }
    if (result.isEmpty) {
      for (final option in _complexOptions) {
        if (option.terminalId == terminalId && option.appId == appId) {
          result.add(option.action);
        }
      }
    }
    return result;
  }

  String _capabilityActionTitle(ChatCapabilityAction action) {
    final label = action.label.trim();
    return label.isNotEmpty ? label : _actionLabel(action.id);
  }

  List<String> _capabilityActionTags(ChatCapabilityAction action) {
    final tags = <String>[];
    if (action.required.contains('instruction')) {
      tags.add('可对话');
    }
    if (action.remoteSession) {
      tags.add('远程会话');
    }
    if (action.sessionResume) {
      tags.add('会话续接');
    }
    if (action.projectDirectory) {
      tags.add('按工程执行');
    }
    return tags;
  }

  String _capabilityParamLine(
    String name,
    Map<String, dynamic> schema,
    bool required,
  ) {
    final parts = <String>[];
    if (name == 'instruction') {
      parts.add('对话输入');
    } else {
      final title = schema['title'];
      parts.add(
        title is String && title.trim().isNotEmpty ? title.trim() : name,
      );
    }
    final type = schema['type'];
    if (type is String && type.isNotEmpty) {
      parts.add(type);
    }
    parts.add(required ? '必填' : '可选');
    final description = schema['description'];
    if (description is String && description.trim().isNotEmpty) {
      parts.add(description.trim());
    }
    if (schema.containsKey('default')) {
      final raw = schema['default'];
      final text = raw is List ? raw.join('、') : '$raw';
      if (text.trim().isNotEmpty) {
        parts.add('默认：${text.trim()}');
      }
    }
    final rawEnum =
        schema['enum'] ??
        (schema['items'] is Map ? (schema['items'] as Map)['enum'] : null);
    if (rawEnum is List) {
      final values = rawEnum.whereType<String>().toList(growable: false);
      if (values.isNotEmpty) {
        parts.add('可选值：${values.join('、')}');
      }
    }
    return parts.join(' · ');
  }

  /// 当前选中的应用动作（用于解析运行参数 Schema）。
  ChatCapabilityAction? get _selectedAction {
    for (final action in _appActionsFor(_terminalId, _appId)) {
      if (action.id == _actionId) {
        return action;
      }
    }
    for (final option in _complexOptions) {
      if (option.terminalId == _terminalId &&
          option.appId == _appId &&
          option.actionId == _actionId) {
        return option.action;
      }
    }
    return null;
  }

  AppParamSchema get _paramSchema {
    final action = _selectedAction;
    if (action == null) {
      return AppParamSchema.empty;
    }
    return AppParamSchema.fromParameters(action.parameters);
  }

  Widget _buildRunParamsSection(BuildContext context) {
    final schema = _paramSchema;
    if (schema.isEmpty) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey<String>('app-run-params'),
      margin: const EdgeInsets.only(top: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.tune_rounded, size: 16, color: scheme.primary),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  '运行参数',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (_invokeArgs.isNotEmpty)
                TextButton(
                  key: const ValueKey<String>('app-param-reset'),
                  onPressed: () =>
                      setState(() => _invokeArgs = <String, dynamic>{}),
                  child: const Text('恢复默认'),
                ),
            ],
          ),
          Text(
            '参数按任务保存并作用于每条消息；界面只展示该应用声明的字段。',
            style: AppTextStyles.caption(scheme),
          ),
          const SizedBox(height: AppSpacing.xs),
          AppParamForm(
            schema: schema,
            value: _invokeArgs,
            onChanged: (next) => setState(() => _invokeArgs = next),
          ),
        ],
      ),
    );
  }

  Widget _buildAppCapabilityCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final actions = _appActionsFor(_terminalId, _appId);
    if (actions.isEmpty) {
      return const SizedBox.shrink();
    }
    return Container(
      key: ValueKey<String>('app-capabilities-$_appId'),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.widgets_outlined, size: 16, color: scheme.primary),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  '「${_appName(_appId)}」提供的能力',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              TextButton(
                key: const ValueKey<String>('app-capabilities-detail'),
                onPressed: () => _showAppCapabilities(context),
                child: const Text('查看参数'),
              ),
            ],
          ),
          for (final action in actions) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              _capabilityActionTitle(action),
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            if (_capabilityActionTags(action).isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xxs),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xxs,
                children: <Widget>[
                  for (final tag in _capabilityActionTags(action))
                    _GroupBadge(label: tag, active: tag == '可对话'),
                ],
              ),
            ],
            if (action.description.trim().isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xxs),
              Text(
                action.description.trim(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.caption(scheme),
              ),
            ],
            const SizedBox(height: AppSpacing.xxs),
            Text(
              '参数：${_capabilityParamNames(action)}',
              style: AppTextStyles.captionFaint(scheme),
            ),
          ],
        ],
      ),
    );
  }

  String _capabilityParamNames(ChatCapabilityAction action) {
    final props = action.properties;
    if (props.isEmpty) {
      return '无';
    }
    final required = action.required;
    return <String>[
      for (final entry in props.entries)
        '${entry.key}（${required.contains(entry.key) ? '必填' : '可选'}）',
    ].join('、');
  }

  Future<void> _showAppCapabilities(BuildContext context) async {
    final actions = _appActionsFor(_terminalId, _appId);
    final scheme = Theme.of(context).colorScheme;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('「${_appName(_appId)}」的能力与参数'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final action in actions) ...<Widget>[
                  Text(
                    _capabilityActionTitle(action),
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  if (_capabilityActionTags(action).isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xxs),
                    Wrap(
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xxs,
                      children: <Widget>[
                        for (final tag in _capabilityActionTags(action))
                          _GroupBadge(label: tag, active: tag == '可对话'),
                      ],
                    ),
                  ],
                  if (action.description.trim().isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      action.description.trim(),
                      style: AppTextStyles.caption(scheme),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.xs),
                  if (action.properties.isEmpty)
                    Text('这个能力没有额外参数。', style: AppTextStyles.caption(scheme))
                  else
                    for (final entry in action.properties.entries)
                      if (entry.value is Map) ...<Widget>[
                        const SizedBox(height: AppSpacing.xxs),
                        Text(
                          '· ${_capabilityParamLine(entry.key, Map<String, dynamic>.from(entry.value as Map), action.required.contains(entry.key))}',
                          style: AppTextStyles.caption(scheme),
                        ),
                      ],
                  const SizedBox(height: AppSpacing.sm),
                  Divider(
                    height: 1,
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
              ],
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 群成员在「当前已选参与分身」上可用的远程会话动作。
  ///
  /// 与分身对话同一套资格判定（`complexTaskReadinessOf` + `remoteAppSessionActionsOf`），
  /// 但这里是并集；真正可选的应只保留每个成员都有的交集。
  List<_ComplexActionOption> get _groupActionOptions {
    if (_participants.isEmpty) {
      return const <_ComplexActionOption>[];
    }
    final result = <_ComplexActionOption>[];
    for (final device in widget.service.devices) {
      if (!_participants.contains(device.terminalId)) {
        continue;
      }
      if (!device.isSatellite && !widget.service.isLocalPrimaryDevice(device)) {
        continue;
      }
      if (!complexTaskReadinessOf(device, requireOnline: false).isReady) {
        continue;
      }
      for (final action in remoteAppSessionActionsOf(device)) {
        final appId = action.id.split('.').first;
        if (appId.isEmpty) {
          continue;
        }
        result.add(
          _ComplexActionOption(
            terminalId: device.terminalId,
            terminalName: device.name,
            appId: appId,
            actionId: action.id,
            action: action,
          ),
        );
      }
    }
    return result;
  }

  /// 所有已选参与分身都装了同一个应用时，这个应用才可绑定。
  Set<String> get _groupCommonApps {
    if (_participants.isEmpty) {
      return const <String>{};
    }
    final options = _groupActionOptions;
    Set<String>? common;
    for (final terminalId in _participants) {
      final apps = <String>{
        for (final option in options)
          if (option.terminalId == terminalId) option.appId,
      };
      common = common == null ? apps : common.intersection(apps);
    }
    return common ?? const <String>{};
  }

  /// 当前应用在每台参与分身上都存在的动作 id。
  Set<String> get _groupCommonActionIds {
    if (_participants.isEmpty || _appId.isEmpty) {
      return const <String>{};
    }
    final options = _groupActionOptions;
    Set<String>? common;
    for (final terminalId in _participants) {
      final actions = <String>{
        for (final option in options)
          if (option.terminalId == terminalId && option.appId == _appId)
            option.actionId,
      };
      common = common == null ? actions : common.intersection(actions);
    }
    return common ?? const <String>{};
  }

  /// 没有可绑定动作的参与分身名称：表单里要点名提示。
  List<String> get _groupMissingActionNames {
    final options = _groupActionOptions;
    final names = <String>[];
    for (final terminalId in _participants) {
      final ready = options.any((option) => option.terminalId == terminalId);
      if (ready) {
        continue;
      }
      final device = widget.service.devices
          .where((item) => item.terminalId == terminalId)
          .firstOrNull;
      names.add(device?.name.isNotEmpty == true ? device!.name : terminalId);
    }
    return names;
  }

  /// 让群的「成员 → 应用 → 动作 → 工作范围」落在有效值上。
  ///
  /// 编辑时如果候选为空（分身离线导致能力清单暂缺），保留原值不动，
  /// 避免一打开编辑就把绑定清掉。
  void _normalizeGroup() {
    final options = _groupActionOptions;
    if (!_isCreate && options.isEmpty) {
      return;
    }
    final apps = _groupCommonApps.toList()..sort();
    if (!apps.contains(_appId)) {
      _appId = apps.isEmpty ? '' : apps.first;
    }
    final actions = _groupCommonActionIds.toList()..sort();
    if (!actions.contains(_actionId)) {
      _actionId = actions.isEmpty ? '' : actions.first;
    }
    if (_isCreate) {
      if (_scopeType == 'project') {
        final projects = _projectOptionsForTerminal;
        if (!projects.any((option) => option.projectId == _projectId)) {
          _projectId = projects.isEmpty ? '' : projects.first.projectId;
        }
        _scopeId = _projectId;
        // 没有可选工程但有分组时，默认绑定第一个整组，避免新建任务群只能卡住。
        if (_projectId.isEmpty) {
          final groups = _groups.where((group) => group.selectable).toList();
          if (groups.isNotEmpty) {
            _scopeType = 'group';
            _groupId = groups.first.id;
            _scopeId = _groupId;
          }
        }
      } else if (_scopeType == 'group') {
        final groups = _groups.where((group) => group.selectable).toList();
        if (!groups.any((group) => group.id == _groupId)) {
          _groupId = groups.isEmpty ? '' : groups.first.id;
        }
        _scopeId = _groupId;
      }
    }
    _syncGroupKeyFromSelection();
  }

  /// 工程所属的账号分组 id；未分组或未知返回空串。
  String _groupOfProject(String projectId) {
    if (projectId.isEmpty) {
      return '';
    }
    for (final option in _options) {
      if (option.projectId == projectId && option.groupId.isNotEmpty) {
        return option.groupId;
      }
    }
    for (final group in _groups) {
      if (group.selectable && group.projectIds.contains(projectId)) {
        return group.id;
      }
    }
    return '';
  }

  /// 当前提交绑定对应的二级分组。
  String get _selectedGroupKey {
    if (_scopeType == 'group' && _groupId.isNotEmpty) {
      return _groupId;
    }
    final group = _groupOfProject(_projectId);
    return group.isEmpty ? _ungroupedKey : group;
  }

  void _syncGroupKeyFromSelection() {
    if (_groupChosenByUser) {
      return;
    }
    _groupKey = _selectedGroupKey;
  }

  /// 一级下拉可选分组：账号分组 + 编辑中的已移除分组。
  List<TopicGroupOption> _groupChoices() {
    final choices = <TopicGroupOption>[];
    final seen = <String>{};
    for (final group in _groups) {
      if (!group.selectable || !seen.add(group.id)) {
        continue;
      }
      choices.add(group);
    }
    if (_scopeType == 'group' && _groupId.isNotEmpty && seen.add(_groupId)) {
      final name = _groupName(_groupId);
      choices.add(
        TopicGroupOption(id: _groupId, name: name.isEmpty ? '原分组（已移除）' : name),
      );
    }
    return choices;
  }

  /// 指定分组下、当前可选的工程；远程应用会话包含执行分身未下载的工程。
  List<TopicProjectOption> _projectsInGroup(String groupKey) {
    final result = <TopicProjectOption>[];
    final seen = <String>{};
    for (final option in _projectOptionsForTerminal) {
      if (!seen.add(option.projectId)) {
        continue;
      }
      final group = _groupOfProject(option.projectId);
      final key = group.isEmpty ? _ungroupedKey : group;
      if (key == groupKey) {
        result.add(option);
      }
    }
    if (_scopeType == 'project' &&
        _projectId.isNotEmpty &&
        seen.add(_projectId)) {
      final group = _groupOfProject(_projectId);
      final key = group.isEmpty ? _ungroupedKey : group;
      if (key == groupKey) {
        final name = _projectName(_projectId);
        result.add(
          TopicProjectOption(
            name: name.isEmpty ? _projectId : name,
            projectId: _projectId,
          ),
        );
      }
    }
    return result;
  }

  List<Widget> _buildGroupFields(BuildContext context) {
    _normalizeGroup();
    // 可选成员：本机接口里的设备 + 房间里的聊天成员 + 自己，按终端 id 去重。
    final terminals = <String, String>{};
    for (final device in widget.service.devices) {
      terminals[device.terminalId] = device.name;
    }
    for (final member in widget.service.members) {
      if (!member.isBot) {
        terminals.putIfAbsent(member.id, () => member.name);
      }
    }
    final self = widget.service.self;
    if (self != null) {
      terminals.putIfAbsent(self.id, () => self.name);
    }
    final commonApps = _groupCommonApps.toList()..sort();
    final appIds = <String>{
      ...commonApps,
      if (_appId.isNotEmpty && !commonApps.contains(_appId) && !_isCreate)
        _appId,
    }.toList(growable: false);
    final actionIds = <String>{
      ..._groupCommonActionIds,
      if (_actionId.isNotEmpty &&
          !_groupCommonActionIds.contains(_actionId) &&
          !_isCreate)
        _actionId,
    }.toList(growable: false);
    final missingNames = _groupMissingActionNames;
    final scheme = Theme.of(context).colorScheme;
    return <Widget>[
      if (_isCreate)
        TextField(
          controller: _name,
          autofocus: true,
          maxLength: 24,
          decoration: const InputDecoration(labelText: '群名称'),
        ),
      if (_isCreate && !_hasDialogEngine)
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.sm),
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              children: <Widget>[
                const Icon(Icons.info_outline, size: 18),
                const SizedBox(width: AppSpacing.sm),
                const Expanded(
                  child: Text(
                    '未启用对话引擎：当前账号还没有启用支持文本输入的智能应用，'
                    '分身会返回「未启用对话引擎」提示。',
                  ),
                ),
                TextButton(
                  onPressed: _dialogEngineDefinitions.isEmpty
                      ? null
                      : _enableDefaultDialogEngine,
                  child: const Text('一键启用对话引擎'),
                ),
              ],
            ),
          ),
        ),
      Text('参与分身（至少一个）', style: AppTextStyles.caption(scheme)),
      const SizedBox(height: AppSpacing.xs),
      if (terminals.isEmpty)
        Text('还没有可用终端：请先让设备上的常驻代理连上', style: AppTextStyles.captionFaint(scheme))
      else
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          children: <Widget>[
            for (final entry in terminals.entries)
              FilterChip(
                label: Text(entry.value),
                selected: _participants.contains(entry.key),
                onSelected: (selected) {
                  setState(() {
                    if (selected) {
                      _participants.add(entry.key);
                    } else {
                      _participants.remove(entry.key);
                    }
                    _normalizeGroup();
                  });
                },
              ),
          ],
        ),
      if (missingNames.isNotEmpty) ...[
        const SizedBox(height: AppSpacing.xs),
        Text(
          '${missingNames.join('、')} 还没有可用的智能应用：先在该分身装好并开启对应应用，'
          '或把它从群里移除。',
          style: AppTextStyles.caption(scheme),
        ),
      ],
      const SizedBox(height: AppSpacing.md),
      DropdownButtonFormField<String>(
        initialValue: appIds.contains(_appId) ? _appId : null,
        isExpanded: true,
        decoration: const InputDecoration(labelText: '智能应用'),
        items: <DropdownMenuItem<String>>[
          for (final appId in appIds)
            DropdownMenuItem<String>(
              value: appId,
              child: Text(_appName(appId)),
            ),
        ],
        onChanged: (value) => setState(() {
          _appId = value ?? '';
          _normalizeGroup();
        }),
      ),
      const SizedBox(height: AppSpacing.sm),
      DropdownButtonFormField<String>(
        initialValue: actionIds.contains(_actionId) ? _actionId : null,
        isExpanded: true,
        decoration: const InputDecoration(labelText: '动作'),
        items: <DropdownMenuItem<String>>[
          for (final actionId in actionIds)
            DropdownMenuItem<String>(
              value: actionId,
              child: Text(_actionLabel(actionId)),
            ),
        ],
        onChanged: (value) => setState(() => _actionId = value ?? ''),
      ),
      const SizedBox(height: AppSpacing.sm),
      _buildProjectField(context),
      const SizedBox(height: AppSpacing.xs),
      Text(
        '每条消息都会作为指令，同时发给群内每台分身的这个动作；'
        '@某分身 可以只发给它。',
        style: AppTextStyles.caption(scheme),
      ),
    ];
  }

  /// 候选终端此刻是否在线：只用于在下拉里标「离线」，不参与候选过滤。
  bool _isTerminalOnline(String terminalId) {
    for (final device in widget.service.devices) {
      if (device.terminalId == terminalId) {
        return device.online;
      }
    }
    return false;
  }

  bool get _hasDialogEngine => hasDialogEngineOf(_subscribedApps);

  /// 公共库中可作为默认对话引擎的智能应用定义。
  List<AppDefinition> get _dialogEngineDefinitions {
    final store = AppScope.maybeOf(context)?.appCatalog;
    if (store == null) {
      return const <AppDefinition>[];
    }
    return <AppDefinition>[
      for (final definition in store.libraryLatest)
        if (definition.kind.supportsSatelliteDialog &&
            hasDialogEngineOf(<ManagedApp>[managedAppView(definition)]))
          definition,
    ];
  }

  Future<void> _enableDefaultDialogEngine() async {
    final store = AppScope.maybeOf(context)?.appCatalog;
    final definition = _dialogEngineDefinitions.firstOrNull;
    if (store == null || definition == null) {
      showGlobalAppMessage('当前没有可启用的对话引擎，请先在应用中心安装一个智能应用');
      return;
    }
    try {
      final ok = await store.subscribeAndSave(definition);
      if (ok && mounted) {
        showGlobalAppMessage('已启用对话引擎：${definition.name}');
      }
    } catch (error) {
      showGlobalAppMessage('启用对话引擎失败：$error');
    }
  }

  /// 应用显示名：已订阅应用里有就用中文名，没有就回落到 id。
  String _appName(String appId) {
    if (appId == 'dialog') {
      return '默认对话';
    }
    for (final app in _subscribedApps) {
      if (app.id == appId) {
        return app.name;
      }
    }
    return appId;
  }

  Iterable<ManagedApp> get _subscribedApps {
    final store = AppScope.maybeOf(context)?.appCatalog;
    if (store != null) {
      return store.subscribedApps;
    }
    // 测试宿主或尚未接入组合根时没有目录；应用名回落到 id。
    return const <ManagedApp>[];
  }

  /// 动作显示名：已订阅应用里有就用中文短名（「执行 WorkBuddy 任务」），
  /// 没有就回落到动作 id。
  ///
  /// 直接把 `workbuddy.run` 摆在列表里，用户看不出这个动作要干什么。
  String _actionLabel(String actionId) {
    if (actionId == 'dialog.dispatch') {
      return '默认对话（自动择优引擎）';
    }
    for (final app in _subscribedApps) {
      for (final spec in app.invokes) {
        if (spec.id == actionId) {
          return spec.label;
        }
      }
    }
    return actionId;
  }

  Widget _buildProjectField(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final groupChoices = _groupChoices();
    final effectiveGroupKey =
        _groupKey != _ungroupedKey &&
            groupChoices.any((group) => group.id == _groupKey)
        ? _groupKey
        : _ungroupedKey;
    final selectedGroup = groupChoices
        .where((group) => group.id == effectiveGroupKey)
        .firstOrNull;
    final projects = _projectsInGroup(effectiveGroupKey);
    final scopeEntries = <DropdownMenuItem<String>>[
      if (selectedGroup != null)
        DropdownMenuItem<String>(
          value: 'g:${selectedGroup.id}',
          child: Text('整个分组（${selectedGroup.projectIds.length} 个工程）'),
        ),
      for (final option in projects)
        DropdownMenuItem<String>(
          value: 'p:${option.projectId}',
          child: Text(
            _isComplex && option.fromCloud && !option.isPresentOn(_terminalId)
                ? '${option.name}（未下载 · 自动下载）'
                : option.name,
          ),
        ),
    ];
    final selectedValue =
        _scopeType == 'group' &&
            _groupId.isNotEmpty &&
            _groupId == effectiveGroupKey
        ? 'g:$_groupId'
        : _scopeType == 'project' &&
              _projectId.isNotEmpty &&
              projects.any((option) => option.projectId == _projectId)
        ? 'p:$_projectId'
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        DropdownButtonFormField<String>(
          key: ValueKey<String>('topic-scope-group-$effectiveGroupKey'),
          initialValue: effectiveGroupKey,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '工程分组'),
          items: <DropdownMenuItem<String>>[
            for (final group in groupChoices)
              DropdownMenuItem<String>(
                value: group.id,
                child: Text('${group.name}（${group.projectIds.length}）'),
              ),
            const DropdownMenuItem<String>(
              value: _ungroupedKey,
              child: Text('未分组'),
            ),
          ],
          onChanged: (value) {
            if (value == null || value == effectiveGroupKey) {
              return;
            }
            setState(() {
              _groupChosenByUser = true;
              _groupKey = value;
              final group = groupChoices
                  .where((item) => item.id == value)
                  .firstOrNull;
              if (group != null) {
                _scopeType = 'group';
                _groupId = group.id;
                _projectId = '';
                _scopeId = group.id;
              } else {
                final first = _projectsInGroup(_ungroupedKey).firstOrNull;
                _scopeType = 'project';
                _groupId = '';
                _projectId = first?.projectId ?? '';
                _scopeId = _projectId;
              }
            });
          },
        ),
        const SizedBox(height: AppSpacing.sm),
        DropdownButtonFormField<String>(
          key: ValueKey<String>(
            'topic-scope-project-$effectiveGroupKey-$_scopeType-$_scopeId',
          ),
          initialValue: selectedValue,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '工程'),
          items: scopeEntries,
          onChanged: (value) {
            if (value == null) {
              return;
            }
            setState(() {
              if (value.startsWith('g:')) {
                final groupId = value.substring(2);
                _scopeType = 'group';
                _groupId = groupId;
                _projectId = '';
                _scopeId = groupId;
              } else if (value.startsWith('p:')) {
                final projectId = value.substring(2);
                _scopeType = 'project';
                _groupId = '';
                _projectId = projectId;
                _scopeId = projectId;
              }
            });
          },
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(_projectHint(), style: AppTextStyles.caption(scheme)),
      ],
    );
  }

  /// 项目下拉下面的说明：读工程中、读失败、没有工程各说各的。
  ///
  /// 「正在读取工程…」不能省：读清单要打网络和 Git，不给进度用户会以为界面卡死。
  String _projectHint() {
    if (_loadingOptions) {
      return '正在读取工程…';
    }
    if (_optionsFailed) {
      return '工程清单读取失败：请检查网络后重新打开这个对话框';
    }
    if (_isComplex) {
      if (_options.isEmpty) {
        return '没有可绑定的工程：分身任务必须绑定一个账号里的工程';
      }
      final available = _projectOptionsForTerminal;
      if (available.isEmpty) {
        return '账号里没有可用的工程：请先同步工程或为工程配置 Git 远程地址';
      }
      final missingNames = <String>[];
      final missingIds = <String>{};
      for (final option in _missingProjectOptions) {
        if (missingIds.add(option.projectId)) {
          missingNames.add(option.name);
        }
      }
      if (_projectId.isNotEmpty && missingIds.contains(_projectId)) {
        final name = _projectName(_projectId);
        return '「${name.isEmpty ? _projectId : name}」在这台执行终端上还没下载：'
            '发送首条消息时会自动下载并准备好工作环境';
      }
      if (missingNames.isNotEmpty) {
        return '以下工程该分身未下载：${missingNames.join('、')}'
            '（选中后发送消息时会自动下载并准备好工作环境）';
      }
      return '远程应用会话必须绑定工程：执行分身会按远程地址在本机反查目录，'
          '未下载时自动下载';
    }
    if (_scopeType == 'group') {
      final group = _groups.where((item) => item.id == _groupId).firstOrNull;
      if (group == null) {
        return _groups.isEmpty ? '正在读取工程分组…' : '请选择一个工程分组：智能应用按整组查询或下载';
      }
      return '绑定分组「${group.name}」：应用可查询或下载整组；单工程操作仍需指定目标工程';
    }
    if (_options.isEmpty) {
      return '没有可绑定的工程：任务群必须绑定一个账号里的工程';
    }
    final available = _projectOptionsForTerminal;
    if (available.isEmpty) {
      return _participants.isEmpty
          ? '先选择参与分身，再挑选每台都已下载的工程'
          : '参与分身还没有下载任何工程：先在分身上克隆或添加，再回来创建';
    }
    final missingNames = <String>[];
    final missingIds = <String>{};
    for (final option in _missingProjectOptions) {
      if (missingIds.add(option.projectId)) {
        missingNames.add(option.name);
      }
    }
    if (missingNames.isEmpty) {
      return '任务群必须绑定工程：每台参与分身都会按远程地址在本机反查目录';
    }
    return '以下工程有参与分身未下载：${missingNames.join('、')}（先在分身上克隆或添加）';
  }

  Future<void> _submit() async {
    final typedName = _isCreate
        ? _name.text.trim()
        : (widget.existing?.name ?? '');
    final String reason;
    if (_isComplex && _scopeType == 'project' && _loadingOptions) {
      // 远程应用会话必须绑工程：工程还在读就先别让用户点「创建」撞一个
      // 莫名其妙的「必须选择项目」。任务群的项目是可选的，不受影响。
      reason = '正在读取工程，请稍候再试';
    } else if (_complexMissingBinding) {
      if (_terminalId.isEmpty || _appId.isEmpty || _actionId.isEmpty) {
        final pinnedUnavailable =
            _pinnedAppId != null &&
            _appId == _pinnedAppId &&
            !_complexOptions.any(
              (option) =>
                  option.terminalId == _terminalId && option.appId == _appId,
            );
        reason = pinnedUnavailable
            ? '「${_appName(_appId)}」在这台执行终端上还没有可用的对话动作'
            : '分身任务必须选择执行终端和智能应用';
      } else if (_scopeType == 'project' &&
          _options.isNotEmpty &&
          _projectOptionsForTerminal.isEmpty) {
        reason = '账号里没有可用的工程：请先同步工程或为工程配置 Git 远程地址';
      } else if (_scopeType == 'group' && _groupId.isEmpty) {
        reason = '分身任务必须选择一个工程分组';
      } else {
        reason = '分身任务必须选择工程或分组';
      }
    } else if (_isComplex &&
        _scopeType == 'project' &&
        _projectId.isNotEmpty &&
        !_projectOptionsForTerminal.any(
          (option) => option.projectId == _projectId,
        )) {
      // 编辑旧任务时保留了原工程，但账号里已经没有这个工程：提交前给准确原因。
      reason = '所选工程不在你的账号里（可能已被移除），请重新选择工程';
    } else if (!_isComplex && _isCreate && typedName.isEmpty) {
      reason = '请填写群名称';
    } else if (!_isComplex && _participants.isEmpty) {
      reason = '请至少选择一个参与分身';
    } else if (!_isComplex && _appId.isEmpty) {
      reason = '任务群必须选择智能应用';
    } else if (!_isComplex && _actionId.isEmpty) {
      reason = '任务群必须选择动作';
    } else if (!_isComplex && _scopeType == 'project' && _loadingOptions) {
      reason = '正在读取工程，请稍候再试';
    } else if (!_isComplex && _scopeType == 'project' && _projectId.isEmpty) {
      reason = '任务群必须选择工程';
    } else if (!_isComplex && _scopeType == 'group' && _groupId.isEmpty) {
      reason = '任务群必须选择工程分组';
    } else if (!_isComplex &&
        _scopeType == 'project' &&
        _projectId.isNotEmpty &&
        !_projectOptionsForTerminal.any(
          (option) => option.projectId == _projectId,
        )) {
      reason = '有参与分身还没有下载该工程：先在分身上克隆或添加';
    } else {
      reason = '';
    }
    if (reason.isNotEmpty) {
      setState(() => _error = reason);
      return;
    }
    final schema = _isComplex ? _paramSchema : AppParamSchema.empty;
    final effectiveArgs = schema.withDefaults(_invokeArgs);
    final argsError = schema.validate(effectiveArgs);
    if (argsError != null) {
      setState(() => _error = argsError);
      return;
    }
    final invokeArgs = schema.diffFromDefaults(effectiveArgs);
    if (_isComplex && invokeArgs.isNotEmpty) {
      final confirmed = await confirmAppParamRisks(context, schema, invokeArgs);
      if (!confirmed || !mounted) {
        return;
      }
    }
    // 远程应用会话的名称可以留空：按「应用 · 项目」生成一个能一眼认出来的默认名。
    final name = typedName.isNotEmpty
        ? typedName
        : (_isCreate && _isComplex ? _autoComplexName() : typedName);
    Navigator.pop(
      context,
      _TopicFormResult(
        name: name,
        kind: widget.kind,
        appId: _appId,
        actionId: _actionId,
        projectId: _scopeType == 'project' ? _projectId : '',
        scopeType: _scopeType,
        scopeId: _scopeType == 'group'
            ? _groupId
            : _scopeType == 'project'
            ? _projectId
            : '',
        participants: _isComplex
            ? <String>[_terminalId]
            : _participants.toList(growable: false),
        // 分身任务只保存与默认值不同的声明参数；默认值由执行端补齐。
        invokeArgs: _isComplex ? invokeArgs : const <String, dynamic>{},
      ),
    );
  }

  /// 远程应用会话的必填绑定是否有缺口。
  bool get _complexMissingBinding =>
      _isComplex &&
      (_terminalId.isEmpty ||
          _appId.isEmpty ||
          _actionId.isEmpty ||
          (_scopeType == 'project' && _projectId.isEmpty) ||
          (_scopeType == 'group' && _groupId.isEmpty) ||
          (_scopeType.isEmpty));

  /// 远程应用会话留空时的默认名称：`应用 · 项目`，撞名加序号。
  ///
  /// 服务端只做 `slice(0, 24)` 与「空名回落成『新主题』」，所以默认名必须在
  /// 客户端生成：列表里直接显示「WorkBuddy · LGroup」比「新主题」有用得多。
  String _autoComplexName() => buildComplexTaskName(
    appName: _appName(_appId),
    projectName: _scopeType == 'group'
        ? _groupName(_groupId)
        : _projectName(_projectId),
    existingNames: <String>{
      for (final topic in widget.service.allTopics) topic.name,
    },
  );

  /// 项目显示名：优先用当前项目下拉里的名字，退回服务端注册表。
  String _projectName(String projectId) {
    if (projectId.isEmpty) {
      return '';
    }
    for (final option in _options) {
      if (option.projectId == projectId) {
        return option.name;
      }
    }
    for (final project in widget.service.projects) {
      if (project.id == projectId) {
        return project.name;
      }
    }
    return '';
  }

  String _groupName(String groupId) {
    for (final group in _groups) {
      if (group.id == groupId) {
        return group.name;
      }
    }
    return '';
  }
}

/// 远程应用会话留空名称时的默认名：`应用 · 项目`，撞名加序号，最长 24 字。
///
/// 独立成顶层函数是为了单测：表单是私有 State，从外面测不到。
String buildComplexTaskName({
  required String appName,
  required String projectName,
  Set<String> existingNames = const <String>{},
}) {
  final parts = <String>[appName, projectName]
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList(growable: false);
  final base = parts.isEmpty ? '远程应用会话' : parts.join(' · ');
  final clipped = _clipName(base);
  // 服务端存的是截断后的名字：主名与截断名都算撞名。
  if (!existingNames.contains(base) && !existingNames.contains(clipped)) {
    return clipped;
  }
  // 撞名就补「（2）」：比塞时间戳省字符，同一天建两个同名任务也分得开。
  for (var index = 2; index < 100; index++) {
    final suffix = '（$index）';
    final stem = base.length <= 24 - suffix.length
        ? base
        : base.substring(0, 24 - suffix.length);
    final candidate = '$stem$suffix';
    if (!existingNames.contains(candidate)) {
      return candidate;
    }
  }
  return _clipName(base);
}

/// 服务端按 24 字存名，超长直接截断（不折行、不加省略号）。
String _clipName(String name) =>
    name.length <= 24 ? name : name.substring(0, 24);

/// 远程应用会话的一个「终端 + 应用动作」候选。
class _ComplexActionOption {
  const _ComplexActionOption({
    required this.terminalId,
    required this.terminalName,
    required this.appId,
    required this.actionId,
    required this.action,
  });

  final String terminalId;
  final String terminalName;
  final String appId;
  final String actionId;

  /// 执行端上报的动作定义（含参数 schema 与远程会话标志）。
  final ChatCapabilityAction action;
}
