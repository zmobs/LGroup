import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_app_kit/composition/app_scope.dart';
import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/chat/chat_controller.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/widgets/apps/app_icon_tile.dart';

/// 与分身 worker 一致的安装来源标识：包管理器用渠道名，
/// 系统安装包用「archive|平台|架构|格式」（刻意不含 URL）。
String satelliteInstallSourceKey(
  AppInstallSource source,
) => switch (source.kind) {
  AppInstallSourceKind.packageManager => source.manager,
  AppInstallSourceKind.archive =>
    'archive|${source.artifact!.platform}|${source.artifact!.arch}|${source.artifact!.format.wireName}',
  AppInstallSourceKind.script => '',
};

/// 从分身上报的能力规格里读取某个动作允许的安装来源标识。
///
/// 旧分身没有上报 channel enum 时返回空集合，界面退回只展示包管理器渠道。
Set<String> satelliteCapabilityChannels(
  ChatDeviceStatus device,
  String actionId,
) {
  for (final spec in device.capabilitySpecs) {
    if (spec.id != actionId) {
      continue;
    }
    final properties = spec.parameters['properties'];
    if (properties is! Map) {
      continue;
    }
    final channel = properties['channel'];
    if (channel is! Map) {
      continue;
    }
    final enumValues = channel['enum'];
    if (enumValues is List) {
      return enumValues.whereType<String>().toSet();
    }
  }
  return const <String>{};
}

/// 一条下载来源能否由分身远程安装：系统安装包 + 非空 sha256 + 固定域名白名单。
bool isRemoteInstallableArchive(AppInstallSource source) {
  final artifact = source.artifact;
  if (source.kind != AppInstallSourceKind.archive ||
      artifact == null ||
      artifact.isPortable ||
      artifact.sha256.isEmpty ||
      artifact.source != ArtifactSource.external) {
    return false;
  }
  final urls = artifact.urls;
  if (urls.isEmpty) {
    return false;
  }
  for (final url in urls) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        !kRemoteInstallAllowedHosts.contains(uri.host.toLowerCase())) {
      return false;
    }
  }
  return true;
}

/// 分身详情里的应用区块：已安装应用网格 + 「新增应用」弹窗。
///
/// 只使用应用定义里声明且分身能力规格允许的安装来源：包管理器（winget / brew /
/// npm）或系统安装包（dmg / pkg，下载后复核 sha256 并交给固定系统安装器）。
/// 命令与下载地址在确认弹窗里完整展示，实际执行由分身 worker 完成。状态一律以
/// 分身上报、经 `device_status` 推送的最新应用快照为准：安装/卸载任务终态时
/// 分身会主动重采并上报，页面无需重开弹窗或重启分身。
class SatelliteAppsTab extends StatefulWidget {
  const SatelliteAppsTab({
    super.key,
    required this.device,
    required this.platform,
    required this.onDispatch,
    this.catalog,
    this.chat,
  });

  final ChatDeviceStatus device;

  /// 分身后报的平台 id（windows / macos / linux）。
  final String platform;

  /// 应用目录；由页面注入。弹窗路由不在 AppScope 之下，自己查不到定义。
  final AppCatalogStore? catalog;

  /// 聊天控制器：订阅任务进度，把安装结果回填到对应应用项。
  final ChatController? chat;

  /// 派发一条应用管理任务；返回 null 表示已下发，否则是失败原因。
  final Future<String?> Function(String actionId, Map<String, dynamic> args)
  onDispatch;

  @override
  State<SatelliteAppsTab> createState() => _SatelliteAppsTabState();
}

class _SatelliteAppsTabState extends State<SatelliteAppsTab> {
  /// 本次派发请求尚未返回的应用（请求结束且拉到进度后移除）。
  final Set<String> _pending = <String>{};

  /// 本次派发的本地失败原因；成功后的进度一律从 ChatController 的权威缓存读。
  final Map<String, String> _messages = <String, String>{};

  /// 正在派发本机工具扫描任务；完成后以分身重新上报的 tools 快照为准。
  bool _scanningTools = false;

  @override
  void initState() {
    super.initState();
    widget.chat?.addListener(_onChatChanged);
    _refreshTasks();
  }

  @override
  void didUpdateWidget(covariant SatelliteAppsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chat != widget.chat) {
      oldWidget.chat?.removeListener(_onChatChanged);
      widget.chat?.addListener(_onChatChanged);
    }
    if (oldWidget.chat != widget.chat ||
        oldWidget.device.botId != widget.device.botId) {
      _refreshTasks();
    }
  }

  void _refreshTasks() {
    final chat = widget.chat;
    if (chat == null || widget.device.botId.isEmpty) {
      return;
    }
    unawaited(chat.refreshAppManageTasks(botId: widget.device.botId));
  }

  @override
  void dispose() {
    widget.chat?.removeListener(_onChatChanged);
    super.dispose();
  }

  void _onChatChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  /// 取这台设备的最新状态：弹窗打开后 `widget.device` 是入场时的快照，
  /// 而分身主动上报会经 `device_status` 刷新 ChatController.devices；
  /// 这里按 botId 取实时值，保证应用状态与「被控」能力即时生效。
  ChatDeviceStatus _liveDevice() {
    final chat = widget.chat;
    if (chat != null) {
      for (final device in chat.devices) {
        if (device.botId == widget.device.botId) {
          return device;
        }
      }
    }
    return widget.device;
  }

  Future<void> _run(
    ChatAppStatus app,
    AppDefinition definition,
    AppInstallSource source,
    _AppAction action,
  ) async {
    final name = definition.name.isEmpty ? app.appId : definition.name;
    final result = await _dispatchAppAction(
      context: context,
      deviceName: widget.device.name,
      botId: widget.device.botId,
      platform: widget.platform,
      app: app,
      definition: definition,
      source: source,
      action: action,
      onDispatch: widget.onDispatch,
      chat: widget.chat,
      onConfirmed: () {
        if (!mounted) {
          return;
        }
        setState(() {
          _pending.add(app.appId);
          _messages.remove(app.appId);
        });
      },
    );
    if (!mounted || result.canceled) {
      return;
    }
    final failure = result.failure;
    final chat = widget.chat;
    setState(() {
      _pending.remove(app.appId);
      if (failure != null) {
        _messages[app.appId] = failure;
      } else {
        _messages.remove(app.appId);
        if (chat == null) {
          _messages[app.appId] = '已派发到分身，执行中…';
        }
      }
    });
    if (failure != null) {
      context.showAppError(failure);
    } else {
      context.showAppMessage(
        '已派发到「${widget.device.name}」：${action.label}$name，执行中…',
      );
    }
  }

  Future<void> _scanTools() async {
    final device = _liveDevice();
    if (_scanningTools ||
        !device.online ||
        !device.capabilities.contains('device.tools.discover')) {
      return;
    }
    setState(() => _scanningTools = true);
    final failure = await widget.onDispatch(
      'device.tools.discover',
      const <String, dynamic>{},
    );
    if (!mounted) {
      return;
    }
    setState(() => _scanningTools = false);
    if (failure != null) {
      context.showAppError(failure);
    } else {
      context.showAppMessage('已派发到「${device.name}」：扫描本机工具，结果会自动更新。');
    }
  }

  Future<void> _openAddAppsDialog() async {
    final store = widget.catalog ?? AppScope.maybeOf(context)?.appCatalog;
    await showDialog<void>(
      context: context,
      builder: (_) => _AddAppsDialog(
        device: widget.device,
        platform: widget.platform,
        catalog: store,
        chat: widget.chat,
        onDispatch: widget.onDispatch,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final store = widget.catalog ?? AppScope.maybeOf(context)?.appCatalog;
    final device = _liveDevice();
    final apps = List<ChatAppStatus>.of(device.apps)
      ..sort((a, b) {
        final left = store?.definitionOf(a.appId)?.name ?? a.appId;
        final right = store?.definitionOf(b.appId)?.name ?? b.appId;
        return left.compareTo(right);
      });
    final installedApps = apps.where((app) => app.installed).toList();
    final canManage =
        device.online && device.capabilities.contains('app.install');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(
              Icons.widgets_outlined,
              size: 16,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: AppSpacing.xs),
            Expanded(child: Text('已安装应用', style: AppTextStyles.label(scheme))),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              onPressed: canManage ? _openAddAppsDialog : null,
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('新增应用'),
            ),
          ],
        ),
        if (!device.online) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          _Notice(
            icon: Icons.cloud_off_rounded,
            text: '分身当前离线：应用状态与操作需要设备在线。',
            color: AppColors.warning(scheme),
          ),
        ] else if (!canManage) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          _Notice(
            icon: Icons.system_update_alt_rounded,
            text: '这台分身版本较旧，还没有开放应用管理能力；先升级分身再看这里。',
            color: AppColors.warning(scheme),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        if (installedApps.isEmpty)
          Text(
            device.online ? '还没有已安装的应用；点「新增应用」选择要安装到分身的应用。' : '设备上线后会显示已安装的应用。',
            style: AppTextStyles.body(scheme),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 140,
              mainAxisSpacing: AppSpacing.sm,
              crossAxisSpacing: AppSpacing.sm,
              mainAxisExtent: 156,
            ),
            itemCount: installedApps.length,
            itemBuilder: (context, index) {
              final app = installedApps[index];
              final progress = _appProgress(
                widget.chat,
                widget.device.botId,
                app.appId,
              );
              final running =
                  _pending.contains(app.appId) ||
                  (progress != null && !progress.isTerminal);
              final definition = store?.definitionOf(app.appId);
              return _InstalledAppTile(
                key: ValueKey<String>(app.appId),
                app: app,
                device: device,
                definition: definition,
                name: definition?.name ?? app.appId,
                platform: widget.platform,
                pending: running,
                message: _appMessage(
                  app.appId,
                  progress,
                  _messages[app.appId] ?? '',
                ),
                enabled: canManage,
                onRun: _run,
              );
            },
          ),
        const SizedBox(height: AppSpacing.xl),
        Row(
          children: <Widget>[
            Icon(
              Icons.terminal_rounded,
              size: 16,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: AppSpacing.xs),
            Expanded(child: Text('本机工具', style: AppTextStyles.label(scheme))),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              onPressed:
                  device.online &&
                      device.capabilities.contains('device.tools.discover') &&
                      !_scanningTools
                  ? _scanTools
                  : null,
              icon: _scanningTools
                  ? const AppLoadingIndicator(size: AppLoadingSize.xs)
                  : const Icon(Icons.search_rounded, size: 16),
              label: const Text('扫描本机工具'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        if (device.tools.isEmpty)
          Text(
            device.online &&
                    device.capabilities.contains('device.tools.discover')
                ? '尚未扫描；点「扫描本机工具」探测这台设备 PATH 里可用的 CLI 工具。发现结果只用于展示，不会自动开放调用。'
                : '这台分身版本较旧或当前离线，暂无本机工具扫描结果。',
            style: AppTextStyles.small(scheme),
          )
        else
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: <Widget>[
              for (final tool in List<ChatDiscoveredTool>.of(
                device.tools,
              )..sort((a, b) => a.name.compareTo(b.name)))
                _ToolChip(tool: tool),
            ],
          ),
      ],
    );
  }
}

/// 一个已发现的本机 CLI 工具标签：名称 + 版本 + 是否受管应用。
class _ToolChip extends StatelessWidget {
  const _ToolChip({required this.tool});

  final ChatDiscoveredTool tool;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final version = tool.version.trim();
    return Container(
      key: ValueKey<String>('tool-${tool.name}'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(tool.name, style: AppTextStyles.bodyStrong(scheme)),
          if (version.isNotEmpty) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            Text(
              version,
              style: AppTextStyles.small(scheme)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
          if (tool.appId.isNotEmpty) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              child: Text(
                '受管应用',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: scheme.onPrimaryContainer,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 一次派发确认和执行的结果：取消与成功失败分开返回，方便调用方收尾。
class _DispatchResult {
  const _DispatchResult.canceled() : canceled = true, failure = null;
  const _DispatchResult.completed(this.failure) : canceled = false;

  final bool canceled;
  final String? failure;
}

/// 确认 + 派发一条应用管理任务；确认框仍完整展示命令或下载地址。
Future<_DispatchResult> _dispatchAppAction({
  required BuildContext context,
  required String deviceName,
  required String botId,
  required String platform,
  required ChatAppStatus app,
  required AppDefinition definition,
  required AppInstallSource source,
  required _AppAction action,
  required Future<String?> Function(String actionId, Map<String, dynamic> args)
  onDispatch,
  required ChatController? chat,
  required VoidCallback onConfirmed,
}) async {
  final name = definition.name.isEmpty ? app.appId : definition.name;
  final archive = source.kind == AppInstallSourceKind.archive
      ? source.artifact
      : null;
  final argv = archive != null
      ? const <String>[]
      : switch (action) {
          _AppAction.install => AppPackageCommands.install(
            source.manager,
            source.packageId,
            platform,
          ),
          _AppAction.update => AppPackageCommands.upgrade(
            source.manager,
            source.packageId,
            platform,
          ),
          _AppAction.uninstall => AppPackageCommands.uninstall(
            source.manager,
            source.packageId,
            platform,
          ),
        };
  if (archive == null && argv.isEmpty) {
    context.showAppError('无法为 $name 生成${action.label}命令');
    return const _DispatchResult.canceled();
  }
  final message = archive != null
      ? '将派发到「$deviceName」，由分身从官方下载地址获取安装包：\n\n'
            '${source.displayLabel}（${archive.format.wireName.toUpperCase()}）\n'
            'URL：${archive.url}\n'
            'sha256：${archive.sha256}\n\n'
            '下载后强制复核 sha256，再交给固定系统安装器；不接受任意 URL 或命令。\n\n'
            '${action.riskHint}执行结果会出现在「任务」中；完成后以分身重新上报的状态为准。'
      : '将派发到「$deviceName」，由分身调用本机包管理器执行：\n\n'
            '${AppPackageCommands.text(argv)}\n\n'
            '${action.riskHint}执行结果会出现在「任务」中；安装/卸载完成后以分身重新上报的状态为准。';
  final confirmed = await showAppConfirm(
    context,
    title: '${action.label} $name？',
    message: message,
    actionLabel: action.label,
    destructive: action == _AppAction.uninstall,
  );
  if (!confirmed || !context.mounted) {
    return const _DispatchResult.canceled();
  }
  onConfirmed();
  final failure = await onDispatch(action.id, <String, dynamic>{
    'app': app.appId,
    'channel': satelliteInstallSourceKey(source),
  });
  if (failure == null && chat != null) {
    // 派发成功后立刻向服务端拉一次任务列表，把应用项绑定到真实 taskId；
    // 服务端会按同应用在途去重，重复点击不会新建第二个下载任务。
    await chat.refreshAppManageTasks(botId: botId);
  }
  return _DispatchResult.completed(failure);
}

ChatProgressBody? _appProgress(
  ChatController? chat,
  String botId,
  String appId,
) {
  if (chat == null) {
    return null;
  }
  return chat.appTaskProgress(botId: botId, appId: appId);
}

/// 应用项状态文案：本地失败原因优先，其次取服务端/实时帧维护的最近任务进度。
String _appMessage(
  String appId,
  ChatProgressBody? progress,
  String localMessage,
) {
  if (localMessage.isNotEmpty) {
    return localMessage;
  }
  if (progress == null) {
    return '';
  }
  return _progressText(progress);
}

String _progressText(ChatProgressBody progress) {
  final note = progress.note.trim();
  final clipped = note.length > 160 ? '${note.substring(0, 160)}…' : note;
  switch (progress.status) {
    case 'success':
      return clipped.isEmpty ? '已完成' : '已完成：$clipped';
    case 'failed':
    case 'timeout':
    case 'expired':
      return clipped.isEmpty ? '执行失败' : '失败：$clipped';
    case 'canceled':
    case 'rejected':
      return '已取消';
    case 'pending_approval':
      return '等待主终端确认';
    default:
      return clipped.isEmpty ? '已派发到分身，执行中…' : '执行中：$clipped';
  }
}

enum _AppAction {
  install('app.install', '安装', '安装会下载并写入系统目录，可能需要管理员权限。'),
  update('app.update', '更新', '更新会下载最新版本并覆盖现有安装。'),
  uninstall('app.uninstall', '卸载', '卸载会移除分身上的程序，相关配置可能一并删除。');

  const _AppAction(this.id, this.label, this.riskHint);

  final String id;
  final String label;
  final String riskHint;
}

/// 某个动作可远程派发的来源：必须由分身能力规格声明，且满足来源动作与域名白名单。
///
/// 旧分身没有上报 channel enum 时，退回只展示包管理器渠道，避免派发它不认识的参数。
List<AppInstallSource> _sourcesForAction({
  required ChatDeviceStatus device,
  required String platform,
  required AppDefinition? definition,
  required _AppAction action,
}) {
  if (definition == null) {
    return const <AppInstallSource>[];
  }
  final requiredAction = switch (action) {
    _AppAction.install => AppInstallAction.install,
    _AppAction.update => AppInstallAction.update,
    _AppAction.uninstall => AppInstallAction.uninstall,
  };
  final allowed = satelliteCapabilityChannels(device, action.id);
  final sources = <AppInstallSource>[];
  for (final source in definition.installSourcesFor(platform)) {
    if (!source.supportsAction(requiredAction)) {
      continue;
    }
    final key = satelliteInstallSourceKey(source);
    if (allowed.isEmpty) {
      if (source.kind != AppInstallSourceKind.packageManager ||
          !kPackageManagers.contains(source.manager)) {
        continue;
      }
    } else if (!allowed.contains(key)) {
      continue;
    }
    if (source.kind == AppInstallSourceKind.archive &&
        !isRemoteInstallableArchive(source)) {
      continue;
    }
    sources.add(source);
  }
  return sources;
}

/// 本机安装/下载类来源：用来区分「没有渠道」与「只能本机装」。
List<AppInstallSource> _localSourcesFor(
  String platform,
  AppDefinition? definition,
) {
  if (definition == null) {
    return const <AppInstallSource>[];
  }
  return <AppInstallSource>[
    for (final source in definition.installSourcesFor(platform))
      if (source.kind == AppInstallSourceKind.archive) source,
  ];
}

String _availabilityHint({
  required bool supported,
  required bool installed,
  required List<AppInstallSource> installSources,
  required List<AppInstallSource> localSources,
}) {
  final channelLabel = installSources.isEmpty
      ? ''
      : installSources
            .map(
              (source) => source.kind == AppInstallSourceKind.packageManager
                  ? source.manager
                  : source.displayLabel,
            )
            .join(' / ');
  final onlyLocal = installSources.isEmpty && localSources.isNotEmpty;
  return switch ((supported, installed, installSources.isEmpty)) {
    (false, _, _) => '当前系统不支持',
    (true, false, true) => onlyLocal ? '需在本机安装（暂无远程在线渠道）' : '没有在线渠道，需要安装包',
    (true, true, true) => onlyLocal ? '本机安装的应用，无法远程更新或卸载' : '没有在线渠道，无法远程更新或卸载',
    _ => channelLabel,
  };
}

/// 已安装应用网格项：图标 + 名称 + 状态/进度 + 更新/卸载入口。
class _InstalledAppTile extends StatelessWidget {
  const _InstalledAppTile({
    super.key,
    required this.app,
    required this.device,
    required this.definition,
    required this.name,
    required this.platform,
    required this.pending,
    required this.message,
    required this.enabled,
    required this.onRun,
  });

  final ChatAppStatus app;
  final ChatDeviceStatus device;
  final AppDefinition? definition;
  final String name;
  final String platform;
  final bool pending;
  final String message;
  final bool enabled;
  final Future<void> Function(
    ChatAppStatus,
    AppDefinition,
    AppInstallSource,
    _AppAction,
  )
  onRun;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final definition = this.definition;
    final supported = !app.unsupported;
    final updateSources = _sourcesForAction(
      device: device,
      platform: platform,
      definition: definition,
      action: _AppAction.update,
    );
    final uninstallSources = _sourcesForAction(
      device: device,
      platform: platform,
      definition: definition,
      action: _AppAction.uninstall,
    );
    final canAct = enabled && supported && definition != null && !pending;
    final statusText = message.isNotEmpty ? message : '已安装';
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Center(
            child: AppIconTile(
              appId: app.appId,
              name: name,
              iconUrl: definition?.icon ?? '',
              size: 44,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: AppTextStyles.bodyStrong(scheme),
          ),
          const SizedBox(height: AppSpacing.xxs),
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: Text(
                statusText,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: AppTextStyles.small(scheme).copyWith(
                  color: pending ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          if (pending)
            const Center(child: AppLoadingIndicator(size: AppLoadingSize.xs))
          else if (canAct &&
              (updateSources.isNotEmpty || uninstallSources.isNotEmpty))
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                if (updateSources.isNotEmpty)
                  _tileButton(
                    '更新',
                    () => onRun(
                      app,
                      definition,
                      updateSources.first,
                      _AppAction.update,
                    ),
                  ),
                if (uninstallSources.isNotEmpty)
                  _tileButton(
                    '卸载',
                    () => onRun(
                      app,
                      definition,
                      uninstallSources.first,
                      _AppAction.uninstall,
                    ),
                  ),
              ],
            )
          else
            const SizedBox(height: AppSpacing.xxl + AppSpacing.xs),
        ],
      ),
    );
  }

  Widget _tileButton(String label, VoidCallback onPressed) {
    return TextButton(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      onPressed: onPressed,
      child: Text(label),
    );
  }
}

/// 新增应用弹窗：列出当前未安装的应用，逐项确认后派发安装。
class _AddAppsDialog extends StatefulWidget {
  const _AddAppsDialog({
    required this.device,
    required this.platform,
    required this.catalog,
    required this.chat,
    required this.onDispatch,
  });

  final ChatDeviceStatus device;
  final String platform;
  final AppCatalogStore? catalog;
  final ChatController? chat;
  final Future<String?> Function(String actionId, Map<String, dynamic> args)
  onDispatch;

  @override
  State<_AddAppsDialog> createState() => _AddAppsDialogState();
}

class _AddAppsDialogState extends State<_AddAppsDialog> {
  final Set<String> _pending = <String>{};
  final Map<String, String> _messages = <String, String>{};

  @override
  void initState() {
    super.initState();
    widget.chat?.addListener(_onChatChanged);
  }

  @override
  void didUpdateWidget(covariant _AddAppsDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chat != widget.chat) {
      oldWidget.chat?.removeListener(_onChatChanged);
      widget.chat?.addListener(_onChatChanged);
    }
  }

  @override
  void dispose() {
    widget.chat?.removeListener(_onChatChanged);
    super.dispose();
  }

  void _onChatChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  ChatDeviceStatus _liveDevice() {
    final chat = widget.chat;
    if (chat != null) {
      for (final device in chat.devices) {
        if (device.botId == widget.device.botId) {
          return device;
        }
      }
    }
    return widget.device;
  }

  Future<void> _run(
    ChatAppStatus app,
    AppDefinition definition,
    AppInstallSource source,
    _AppAction action,
  ) async {
    final name = definition.name.isEmpty ? app.appId : definition.name;
    final result = await _dispatchAppAction(
      context: context,
      deviceName: widget.device.name,
      botId: widget.device.botId,
      platform: widget.platform,
      app: app,
      definition: definition,
      source: source,
      action: action,
      onDispatch: widget.onDispatch,
      chat: widget.chat,
      onConfirmed: () {
        if (!mounted) {
          return;
        }
        setState(() {
          _pending.add(app.appId);
          _messages.remove(app.appId);
        });
      },
    );
    if (!mounted || result.canceled) {
      return;
    }
    final failure = result.failure;
    final chat = widget.chat;
    setState(() {
      _pending.remove(app.appId);
      if (failure != null) {
        _messages[app.appId] = failure;
      } else {
        _messages.remove(app.appId);
        if (chat == null) {
          _messages[app.appId] = '已派发到分身，执行中…';
        }
      }
    });
    if (failure != null) {
      context.showAppError(failure);
    } else {
      context.showAppMessage(
        '已派发到「${widget.device.name}」：${action.label}$name，执行中…',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final store = widget.catalog;
    final device = _liveDevice();
    final apps = device.apps.where((app) => !app.installed).toList()
      ..sort((a, b) {
        final left = store?.definitionOf(a.appId)?.name ?? a.appId;
        final right = store?.definitionOf(b.appId)?.name ?? b.appId;
        return left.compareTo(right);
      });
    final canManage =
        device.online && device.capabilities.contains('app.install');
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xxl,
                AppSpacing.xl,
                AppSpacing.xxl,
                AppSpacing.sm,
              ),
              child: Text('新增应用', style: AppTextStyles.cardTitle(scheme)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxl),
              child: Text(
                '从应用列表选择要安装到这台分身的应用；命令与下载地址由应用目录生成。',
                style: AppTextStyles.small(scheme),
              ),
            ),
            if (!device.online) ...<Widget>[
              const SizedBox(height: AppSpacing.sm),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxl),
                child: _Notice(
                  icon: Icons.cloud_off_rounded,
                  text: '分身当前离线：安装操作需要设备在线。',
                  color: AppColors.warning(scheme),
                ),
              ),
            ] else if (!canManage) ...<Widget>[
              const SizedBox(height: AppSpacing.sm),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxl),
                child: _Notice(
                  icon: Icons.system_update_alt_rounded,
                  text: '这台分身版本较旧，还没有开放应用管理能力。',
                  color: AppColors.warning(scheme),
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Flexible(
              child: apps.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xxl,
                      ),
                      child: Text(
                        '没有可安装的应用；分身尚未上报应用列表，或所有应用都已安装。',
                        style: AppTextStyles.body(scheme),
                      ),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xxl,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          for (final app in apps)
                            Builder(
                              builder: (context) {
                                final progress = _appProgress(
                                  widget.chat,
                                  widget.device.botId,
                                  app.appId,
                                );
                                final running =
                                    _pending.contains(app.appId) ||
                                    (progress != null && !progress.isTerminal);
                                final definition = store?.definitionOf(
                                  app.appId,
                                );
                                return _AppRow(
                                  key: ValueKey<String>(app.appId),
                                  app: app,
                                  device: device,
                                  definition: definition,
                                  name: definition?.name ?? app.appId,
                                  platform: widget.platform,
                                  installed: false,
                                  pending: running,
                                  message: _appMessage(
                                    app.appId,
                                    progress,
                                    _messages[app.appId] ?? '',
                                  ),
                                  enabled: canManage,
                                  onRun: _run,
                                );
                              },
                            ),
                        ],
                      ),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xxl,
                AppSpacing.sm,
                AppSpacing.xxl,
                AppSpacing.lg,
              ),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('关闭'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({
    super.key,
    required this.app,
    required this.device,
    required this.definition,
    required this.name,
    required this.platform,
    required this.installed,
    required this.pending,
    required this.message,
    required this.enabled,
    required this.onRun,
  });

  final ChatAppStatus app;
  final ChatDeviceStatus device;
  final AppDefinition? definition;
  final String name;
  final String platform;
  final bool installed;
  final bool pending;
  final String message;
  final bool enabled;
  final Future<void> Function(
    ChatAppStatus,
    AppDefinition,
    AppInstallSource,
    _AppAction,
  )
  onRun;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final definition = this.definition;
    final installSources = _sourcesForAction(
      device: device,
      platform: platform,
      definition: definition,
      action: _AppAction.install,
    );
    final updateSources = _sourcesForAction(
      device: device,
      platform: platform,
      definition: definition,
      action: _AppAction.update,
    );
    final uninstallSources = _sourcesForAction(
      device: device,
      platform: platform,
      definition: definition,
      action: _AppAction.uninstall,
    );
    final supported = !app.unsupported;
    final hint = _availabilityHint(
      supported: supported,
      installed: installed,
      installSources: installSources,
      localSources: _localSourcesFor(platform, definition),
    );
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      name,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodyStrong(scheme),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      installed ? '已安装 · $hint' : '未安装 · $hint',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: installed
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (pending)
                const AppLoadingIndicator(size: AppLoadingSize.sm)
              else if (!installed &&
                  enabled &&
                  supported &&
                  definition != null &&
                  installSources.isNotEmpty)
                FilledButton.tonal(
                  onPressed: () => onRun(
                    app,
                    definition,
                    installSources.first,
                    _AppAction.install,
                  ),
                  child: const Text('安装'),
                )
              else if (installed &&
                  enabled &&
                  supported &&
                  definition != null) ...<Widget>[
                if (updateSources.isNotEmpty)
                  TextButton(
                    onPressed: () => onRun(
                      app,
                      definition,
                      updateSources.first,
                      _AppAction.update,
                    ),
                    child: const Text('更新'),
                  ),
                if (uninstallSources.isNotEmpty) ...<Widget>[
                  const SizedBox(width: AppSpacing.xs),
                  TextButton(
                    onPressed: () => onRun(
                      app,
                      definition,
                      uninstallSources.first,
                      _AppAction.uninstall,
                    ),
                    child: const Text('卸载'),
                  ),
                ],
              ],
            ],
          ),
          if (message.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              message,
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
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text, required this.color});

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 16, color: color),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.45,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
