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

/// 分身弹窗「应用」标签页：查看这台分身的应用状态，并派发安装 / 更新 / 卸载。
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

  /// 聊天控制器：订阅任务进度，把安装结果回填到对应应用行。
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

  /// 本行当前的应用管理任务进度（在途优先，其次近期终态）。
  ChatProgressBody? _progressFor(String appId) {
    final chat = widget.chat;
    if (chat == null) {
      return null;
    }
    return chat.appTaskProgress(botId: widget.device.botId, appId: appId);
  }

  /// 本行状态文案：本地失败原因优先，其次取服务端/实时帧维护的最近任务进度。
  String _messageFor(String appId, ChatProgressBody? progress) {
    final local = _messages[appId] ?? '';
    if (local.isNotEmpty) {
      return local;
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

  bool get _online => _liveDevice().online;
  bool get _canManage => _liveDevice().capabilities.contains('app.install');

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
    final archive = source.kind == AppInstallSourceKind.archive
        ? source.artifact
        : null;
    final argv = archive != null
        ? const <String>[]
        : switch (action) {
            _AppAction.install => AppPackageCommands.install(
              source.manager,
              source.packageId,
              widget.platform,
            ),
            _AppAction.update => AppPackageCommands.upgrade(
              source.manager,
              source.packageId,
              widget.platform,
            ),
            _AppAction.uninstall => AppPackageCommands.uninstall(
              source.manager,
              source.packageId,
              widget.platform,
            ),
          };
    if (archive == null && argv.isEmpty) {
      context.showAppError('无法为 $name 生成${action.label}命令');
      return;
    }
    final message = archive != null
        ? '将派发到「${widget.device.name}」，由分身从官方下载地址获取安装包：\n\n'
              '${source.displayLabel}（${archive.format.wireName.toUpperCase()}）\n'
              'URL：${archive.url}\n'
              'sha256：${archive.sha256}\n\n'
              '下载后强制复核 sha256，再交给固定系统安装器；不接受任意 URL 或命令。\n\n'
              '${action.riskHint}执行结果会出现在任务中心；完成后以分身重新上报的状态为准。'
        : '将派发到「${widget.device.name}」，由分身调用本机包管理器执行：\n\n'
              '${AppPackageCommands.text(argv)}\n\n'
              '${action.riskHint}执行结果会出现在任务中心；安装/卸载完成后以分身重新上报的状态为准。';
    final confirmed = await showAppConfirm(
      context,
      title: '${action.label} $name？',
      message: message,
      actionLabel: action.label,
      destructive: action == _AppAction.uninstall,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _pending.add(app.appId);
      _messages.remove(app.appId);
    });
    final failure = await widget.onDispatch(action.id, <String, dynamic>{
      'app': app.appId,
      'channel': satelliteInstallSourceKey(source),
    });
    if (!mounted) {
      return;
    }
    final chat = widget.chat;
    if (failure == null && chat != null) {
      // 派发成功后立刻向服务端拉一次任务列表，把应用行绑定到真实 taskId；
      // 服务端会按同应用在途去重，重复点击不会新建第二个下载任务。
      await chat.refreshAppManageTasks(botId: widget.device.botId);
      if (!mounted) {
        return;
      }
    }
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
    final store = widget.catalog ?? AppScope.maybeOf(context)?.appCatalog;
    final device = _liveDevice();
    final apps = List<ChatAppStatus>.of(device.apps)
      ..sort((a, b) {
        final left = store?.definitionOf(a.appId)?.name ?? a.appId;
        final right = store?.definitionOf(b.appId)?.name ?? b.appId;
        return left.compareTo(right);
      });
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xxl,
        AppSpacing.sm,
        AppSpacing.xxl,
        AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '通过分身本机的包管理器（winget / brew / npm）或官方系统安装包（dmg / pkg）管理应用；'
            '命令与下载地址由应用目录生成，不能传入任意路径或 URL。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              height: 1.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (!_online) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            _Notice(
              icon: Icons.cloud_off_rounded,
              text: '分身当前离线：应用状态与操作需要设备在线。',
              color: AppColors.warning(scheme),
            ),
          ] else if (!_canManage) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            _Notice(
              icon: Icons.system_update_alt_rounded,
              text: '这台分身版本较旧，还没有开放应用管理能力；先升级分身再看这里。',
              color: AppColors.warning(scheme),
            ),
          ],
          if (apps.isEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.lg),
            Text(
              _online ? '分身还没有上报应用状态；安装/卸载或定时刷新成功后会自动显示。' : '设备上线后会显示应用状态。',
              style: AppTextStyles.body(scheme),
            ),
          ] else ...[
            const SizedBox(height: AppSpacing.md),
            for (final app in apps)
              Builder(
                builder: (context) {
                  final progress = _progressFor(app.appId);
                  final running =
                      _pending.contains(app.appId) ||
                      (progress != null && !progress.isTerminal);
                  return _AppRow(
                    key: ValueKey<String>(app.appId),
                    app: app,
                    device: device,
                    definition: store?.definitionOf(app.appId),
                    name: store?.definitionOf(app.appId)?.name ?? app.appId,
                    platform: widget.platform,
                    installed: app.installed,
                    pending: running,
                    message: _messageFor(app.appId, progress),
                    enabled:
                        device.online &&
                        device.capabilities.contains('app.install'),
                    onRun: _run,
                  );
                },
              ),
          ],
        ],
      ),
    );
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

  /// 某个动作可远程派发的来源：必须由分身能力规格声明，且满足来源动作与域名白名单。
  ///
  /// 旧分身没有上报 channel enum 时，退回只展示包管理器渠道，避免派发它不认识的参数。
  List<AppInstallSource> _sourcesFor(_AppAction action) {
    final definition = this.definition;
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
  List<AppInstallSource> get _localSources {
    final definition = this.definition;
    if (definition == null) {
      return const <AppInstallSource>[];
    }
    return <AppInstallSource>[
      for (final source in definition.installSourcesFor(platform))
        if (source.kind == AppInstallSourceKind.archive) source,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final installSources = _sourcesFor(_AppAction.install);
    final updateSources = _sourcesFor(_AppAction.update);
    final uninstallSources = _sourcesFor(_AppAction.uninstall);
    final definition = this.definition;
    final supported = !app.unsupported;
    final channelLabel = installSources.isEmpty
        ? ''
        : installSources
              .map(
                (source) => source.kind == AppInstallSourceKind.packageManager
                    ? source.manager
                    : source.displayLabel,
              )
              .join(' / ');
    final onlyLocal = installSources.isEmpty && _localSources.isNotEmpty;
    final hint = switch ((supported, installed, installSources.isEmpty)) {
      (false, _, _) => '当前系统不支持',
      (true, false, true) => onlyLocal ? '需在本机安装（暂无远程在线渠道）' : '没有在线渠道，需要安装包',
      (true, true, true) =>
        onlyLocal ? '本机安装的应用，无法远程更新或卸载' : '没有在线渠道，无法远程更新或卸载',
      _ => channelLabel,
    };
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
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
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
                    child: const Text('移除'),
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
