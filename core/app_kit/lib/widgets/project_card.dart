import 'dart:async';

import 'package:flutter/material.dart';

import 'app_loading.dart';

import 'package:flutter/services.dart';

import '../core/accents.dart';
import '../core/app_colors.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../models/project_capability.dart';
import '../models/project_health.dart';
import '../models/project_record.dart';
import '../services/project_capability_service.dart';
import 'git_provider_badge.dart';
import 'project_status_badges.dart';

class ProjectCard extends StatelessWidget {
  const ProjectCard({
    super.key,
    required this.record,
    required this.health,
    required this.onTap,
    required this.onRemove,
    required this.onOpenTerminal,
    required this.onReveal,
    required this.onEditRemote,
    required this.onPush,
    this.pushing = false,
    this.pushDisabled = false,
    this.capabilities = ProjectCapabilities.empty,
    this.readiness = CapabilityReadiness.empty,
    this.runningCapabilities = const <String>{},
    this.onInvokeCapability,
    this.onOpenArtifact,
    this.onStopCapability,
    this.onMoveToGroup,
    this.onSetAlias,
    this.onCheckRemoteVersion,
    this.onCheckRemoteArtifacts,
    this.onFetchRemote,
    this.gitProviderLabel,
  });

  final ProjectRecord record;

  /// 状态快照：卡片底色 / 左竖条只看 [ProjectHealth.code]，
  /// 构建、GitHub 产物、部署、打开各自在自己的位置表达。
  final ProjectHealth health;

  final bool pushing;

  /// 批量推送进行中时禁用卡片上的单个推送按钮。
  final bool pushDisabled;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  final VoidCallback onOpenTerminal;
  final VoidCallback onReveal;
  final VoidCallback onEditRemote;
  final VoidCallback onPush;

  /// 工程在 `.dobuilder/capabilities.json` 中声明的能力。
  final ProjectCapabilities capabilities;

  /// 构建是否已是最新、运行目标是否可用。
  final CapabilityReadiness readiness;

  /// 正在运行的能力 id，用于显示忙碌态并避免重复点击。
  final Set<String> runningCapabilities;

  /// 触发某个能力；force 仅对构建生效（跳过缓存）。
  final void Function(ProjectCapability capability, {bool force})?
  onInvokeCapability;

  /// 直接打开能力的产物文件，不执行构建。
  final void Function(ProjectCapability capability)? onOpenArtifact;

  /// 停止正在运行的能力（目前只有开发服务器 / 静态托管这类长驻运行入口）；为空时不出停止入口。
  final void Function(ProjectCapability capability)? onStopCapability;

  /// 把工程移动到其它分组；为空时菜单不显示入口。
  final VoidCallback? onMoveToGroup;

  /// 设置工程别名；为空时菜单不显示入口。
  final VoidCallback? onSetAlias;

  /// 查看线上版本对比（远端部署 vs 本地代码）；仅当部署维度启用时传入。
  final VoidCallback? onCheckRemoteVersion;

  /// 查看 GitHub 产物详情（本地 HEAD 对应的 Actions 运行与多平台产物）。
  final VoidCallback? onCheckRemoteArtifacts;

  /// 获取远端更新（`git fetch`，只更新本地远端引用、不改工作区）。
  /// 不是 Git 仓库时传空，菜单里不出现这一项。
  final VoidCallback? onFetchRemote;

  /// Git 服务商标识名称（GitHub / Gitee / GitLab / 其他）；无远程地址时为空。
  final String? gitProviderLabel;

  /// 右侧按钮的统一槽位与图标尺寸，保证构建 / 更多两个入口等宽等高。
  static const double _kCardActionSlot = 32;
  static const double _kCardActionIcon = 18;

  /// 右侧图标按钮的统一样式：32×32 紧凑槽位、零内边距。
  static ButtonStyle _cardActionButtonStyle(ColorScheme scheme) {
    return IconButton.styleFrom(
      minimumSize: const Size(_kCardActionSlot, _kCardActionSlot),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      // 不可用时用明显的低透明度灰色，避免和可用的按钮混在一起。
      disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.22),
    );
  }

  bool get _missing => health.missing;

  /// 打开入口被工程关闭时，run / open 不出现在能力菜单里。
  bool _menuVisible(ProjectCapability capability) {
    if (capability.kind == CapabilityKind.run ||
        capability.kind == CapabilityKind.open) {
      return capabilities.openEnabled;
    }
    return true;
  }

  Iterable<ProjectCapability> get _menuCapabilities => capabilities.items.where(
    (capability) => capability.isValid && _menuVisible(capability),
  );

  Future<void> _showContextMenu(
    BuildContext context,
    Offset globalPosition,
  ) async {
    final overlay = Overlay.of(context).context.findRenderObject();
    if (overlay is! RenderBox) {
      return;
    }

    final action = await showMenu<_ProjectMenuAction>(
      context: context,
      position: RelativeRect.fromRect(
        globalPosition & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        const PopupMenuItem(
          value: _ProjectMenuAction.open,
          child: _ProjectMenuItem(
            icon: Icons.folder_open_outlined,
            label: '打开工程',
          ),
        ),
        const PopupMenuItem(
          value: _ProjectMenuAction.terminal,
          child: _ProjectMenuItem(
            icon: Icons.open_in_new_rounded,
            label: '在外部终端中打开',
          ),
        ),
        const PopupMenuItem(
          value: _ProjectMenuAction.reveal,
          child: _ProjectMenuItem(
            icon: Icons.folder_copy_outlined,
            label: '在资源管理器中打开',
          ),
        ),
        const PopupMenuItem(
          value: _ProjectMenuAction.copyPath,
          child: _ProjectMenuItem(
            icon: Icons.content_copy_rounded,
            label: '复制工程路径',
          ),
        ),
        if (onSetAlias != null)
          const PopupMenuItem(
            value: _ProjectMenuAction.setAlias,
            child: _ProjectMenuItem(
              icon: Icons.drive_file_rename_outline_rounded,
              label: '设置别名…',
            ),
          ),
        if (onFetchRemote != null)
          const PopupMenuItem(
            value: _ProjectMenuAction.fetchRemote,
            child: _ProjectMenuItem(
              icon: Icons.cloud_download_outlined,
              label: '获取远端更新',
            ),
          ),
        if (onCheckRemoteVersion != null)
          const PopupMenuItem(
            value: _ProjectMenuAction.checkRemoteVersion,
            child: _ProjectMenuItem(
              icon: Icons.compare_arrows_rounded,
              label: '查看线上版本',
            ),
          ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _ProjectMenuAction.remove,
          child: _ProjectMenuItem(
            icon: Icons.remove_circle_outline_rounded,
            label: '从记录中移除',
          ),
        ),
      ],
    );

    if (!context.mounted) {
      return;
    }
    switch (action) {
      case _ProjectMenuAction.open:
        onTap();
        break;
      case _ProjectMenuAction.terminal:
        onOpenTerminal();
        break;
      case _ProjectMenuAction.reveal:
        onReveal();
        break;
      case _ProjectMenuAction.copyPath:
        unawaited(_copyProjectPath(context));
        break;
      case _ProjectMenuAction.moveToGroup:
        onMoveToGroup?.call();
        break;
      case _ProjectMenuAction.setAlias:
        onSetAlias?.call();
        break;
      case _ProjectMenuAction.fetchRemote:
        onFetchRemote?.call();
        break;
      case _ProjectMenuAction.editRemote:
        onEditRemote();
        break;
      case _ProjectMenuAction.checkRemoteVersion:
        onCheckRemoteVersion?.call();
        break;
      case _ProjectMenuAction.remove:
        onRemove();
        break;
      case null:
        break;
    }
  }

  /// 把工程目录的完整路径复制到剪贴板，并给出轻提示。
  Future<void> _copyProjectPath(BuildContext context) async {
    try {
      await Clipboard.setData(ClipboardData(text: record.path));
      if (!context.mounted) {
        return;
      }
      context.showAppMessage('已复制工程路径：${record.path}');
    } catch (error) {
      if (!context.mounted) {
        return;
      }
      context.showAppError('复制工程路径失败：$error');
    }
  }

  /// 卡片标题：设置了别名时用别名当主标题，原目录名以灰色小字紧跟其后。
  ///
  /// 目录名不放到行的最右侧：那样会随卡片宽度被推得很远，和下一行的路径
  /// 对不齐。这里让「别名 · 目录名」始终从同一个左起点连续排布，过长时
  /// 整体省略，悬停 tooltip 看全名。
  Widget _buildTitle(ColorScheme scheme) {
    final titleStyle = TextStyle(
      fontSize: AppTextSizes.titleLarge,
      fontWeight: FontWeight.w700,
      height: 1.25,
      color: scheme.onSurface,
    );
    final inlineMetaStyle = TextStyle(
      fontSize: AppTextSizes.small,
      fontWeight: FontWeight.w500,
      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
    );
    final title = record.hasAlias
        ? Text.rich(
            TextSpan(
              children: [
                TextSpan(text: record.displayName, style: titleStyle),
                TextSpan(text: '  ·  ${record.name}', style: inlineMetaStyle),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          )
        : Text(
            record.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: titleStyle,
          );
    return Tooltip(
      message: record.hasAlias
          ? '${record.displayName}（目录 ${record.name}）'
          : record.name,
      child: title,
    );
  }

  /// 标题下的一行：完整路径 + 最近打开时间。
  ///
  /// 副屏窄栏里卡片被右侧操作按钮压窄，路径与时间并排会溢出；窄卡片改成
  /// 路径一行、时间另起一行并允许省略。
  Widget _buildPathRow(ColorScheme scheme) {
    final pathText = Tooltip(
      message: record.path,
      child: Text(
        record.path,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
        ),
      ),
    );
    final timeText = Text(
      '最后打开 ${formatDateTime(record.lastOpenedAt)}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: AppTextSizes.caption,
        color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 240;
        if (compact) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [Expanded(child: pathText)]),
              const SizedBox(height: AppSpacing.xxs),
              Row(
                children: [
                  Icon(
                    Icons.schedule_rounded,
                    size: 12,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.45),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  Expanded(child: timeText),
                ],
              ),
            ],
          );
        }
        return Row(
          children: [
            Flexible(child: pathText),
            const SizedBox(width: AppSpacing.md),
            Icon(
              Icons.schedule_rounded,
              size: 12,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.45),
            ),
            const SizedBox(width: AppSpacing.xxs),
            timeText,
          ],
        );
      },
    );
  }

  /// 目录失效提示：告诉用户记录还在，但磁盘上的目录已经没了。
  Widget _buildMissingRow(ColorScheme scheme) {
    final color = AppColors.warning(scheme);
    return Row(
      children: [
        Icon(Icons.error_outline_rounded, size: 13, color: color),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            '目录不存在，可能已被删除或移动',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ),
      ],
    );
  }

  List<PopupMenuEntry<CapabilityAction>> _capabilityMenuItems() {
    final items = <PopupMenuEntry<CapabilityAction>>[];
    void addSectionTitle(String text) {
      if (items.isNotEmpty) {
        items.add(const PopupMenuDivider());
      }
      items.add(
        PopupMenuItem(
          enabled: false,
          child: Text(
            text,
            style: const TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          ),
        ),
      );
    }

    var wroteLifecycleTitle = false;
    var wroteExtrasTitle = false;
    for (final capability in _menuCapabilities) {
      final isBuild = capability.kind == CapabilityKind.build;
      if (isBuild && !wroteLifecycleTitle) {
        addSectionTitle('生命周期 · 构建');
        wroteLifecycleTitle = true;
      } else if (!isBuild && !wroteExtrasTitle) {
        addSectionTitle('其他能力');
        wroteExtrasTitle = true;
      }
      switch (capability.kind) {
        case CapabilityKind.build:
          final upToDate = readiness.upToDateBuilds.contains(capability.id);
          // 产物存在就能打开；只有「还没构建过」才没有可打开的产物。
          final artifactAvailable =
              upToDate || readiness.availableBuilds.contains(capability.id);
          if (artifactAvailable) {
            items.add(
              PopupMenuItem(
                value: CapabilityAction(capability, openArtifact: true),
                child: _ProjectMenuItem(
                  icon: Icons.play_arrow_rounded,
                  label: '打开${capability.title}产物',
                ),
              ),
            );
          }
          items.add(
            upToDate
                ? PopupMenuItem(
                    value: CapabilityAction(capability, force: true),
                    child: _ProjectMenuItem(
                      icon: Icons.replay_rounded,
                      label: '重新${capability.title}',
                    ),
                  )
                : PopupMenuItem(
                    value: CapabilityAction(capability),
                    child: _ProjectMenuItem(
                      icon: Icons.build_rounded,
                      label: capability.title,
                    ),
                  ),
          );
        case CapabilityKind.run:
          // 运行（含开发服务器 / 静态托管）已独立成右侧的运行按钮，菜单里不重复。
          break;
        case CapabilityKind.open:
          items.add(
            PopupMenuItem(
              value: CapabilityAction(capability),
              child: _ProjectMenuItem(
                icon: Icons.open_in_new_rounded,
                label: capability.title,
              ),
            ),
          );
        case CapabilityKind.publish:
          items.add(
            PopupMenuItem(
              value: CapabilityAction(capability),
              child: _ProjectMenuItem(
                icon: Icons.cloud_upload_outlined,
                label: capability.title,
              ),
            ),
          );
      }
    }
    return items;
  }

  /// 卡片左侧的目录图标：用名称哈希出的点缀色，作为每张卡片的视觉锚点。
  Widget _buildFolderBadge(ColorScheme scheme) {
    final base = accentColorFor(record.name, scheme);
    final accent = scheme.brightness == Brightness.dark
        ? Color.lerp(base, Colors.white, 0.4)!
        : base;
    final color = _missing ? AppColors.warning(scheme) : accent;
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            color.withValues(alpha: 0.20),
            color.withValues(alpha: 0.06),
          ],
        ),
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: color.withValues(alpha: 0.24)),
      ),
      child: Icon(
        _missing ? Icons.folder_off_outlined : Icons.folder_outlined,
        size: 19,
        color: color,
      ),
    );
  }

  /// 标题行：标题 + 紧随其后的部署状态图标。
  Widget _buildTitleRow(ColorScheme scheme) {
    return Row(
      children: [
        Flexible(child: _buildTitle(scheme)),
        if ((gitProviderLabel ?? '').trim().isNotEmpty) ...[
          const SizedBox(width: AppSpacing.xs),
          GitProviderBadge(label: gitProviderLabel!),
        ],
        if (health.deploy.isConfigured) ...[
          const SizedBox(width: AppSpacing.xs),
          DeployStatusChip(deploy: health.deploy, onTap: onCheckRemoteVersion),
        ],
        if (health.artifacts.isConfigured) ...[
          const SizedBox(width: AppSpacing.xs),
          RemoteArtifactChip(
            artifacts: health.artifacts,
            onTap: onCheckRemoteArtifacts,
          ),
        ],
      ],
    );
  }

  /// 运行入口：只有开启「打开软件」且声明了 run 能力时才出现。
  List<OpenEntry> get _runEntries => health.open.visible
      ? health.open.entries
            .where((entry) => entry.kind == CapabilityKind.run)
            .toList(growable: false)
      : const <OpenEntry>[];

  /// 构建菜单里只放构建与额外能力，run 已经独立成运行按钮。
  bool get _hasCapabilityMenu =>
      onInvokeCapability != null &&
      _menuCapabilities.any(
        (capability) => capability.kind != CapabilityKind.run,
      );

  ProjectCapability? _capabilityOf(String id) {
    for (final capability in capabilities.items) {
      if (capability.id == id) {
        return capability;
      }
    }
    return null;
  }

  void _invokeRun(OpenEntry entry) {
    final capability = _capabilityOf(entry.capabilityId);
    if (capability != null) {
      onInvokeCapability?.call(capability);
    }
  }

  /// 构建槽位：颜色表示构建状态，点击打开能力菜单。
  Widget _buildSlot(ColorScheme scheme) {
    final configured = health.build.isConfigured;
    final color = configured
        ? healthToneColor(scheme, health.build.tone)
        : scheme.onSurfaceVariant.withValues(alpha: 0.7);
    if (runningCapabilities.isNotEmpty) {
      const spinner = AppLoadingIndicator(
        size: AppLoadingSize.xs,
        strokeWidth: 2,
      );
      // 长驻运行入口（开发服务器 / 静态托管）运行时保留停止入口：否则卡片上
      // 只剩进度圈，只能绕到工作区能力面板才能停掉本地服务。
      final runningLongRunning = capabilities.items
          .where(
            (capability) =>
                capability.isLongRunning &&
                runningCapabilities.contains(capability.id),
          )
          .toList(growable: false);
      if (runningLongRunning.isEmpty || onStopCapability == null) {
        return spinner;
      }
      return PopupMenuButton<CapabilityAction>(
        tooltip: '执行中，可停止运行',
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onSelected: (choice) => onStopCapability!(choice.capability),
        itemBuilder: (context) => [
          for (final capability in runningLongRunning)
            PopupMenuItem(
              value: CapabilityAction(capability),
              child: _ProjectMenuItem(
                icon: Icons.stop_circle_outlined,
                label: '停止${capability.title}',
              ),
            ),
        ],
        // 进度圈本身只有 13px，撑满整个操作槽位才点得到。
        child: SizedBox(
          width: ProjectActionGroup.slot,
          height: ProjectActionGroup.slot,
          child: Center(child: spinner),
        ),
      );
    }
    final icon = Icon(Icons.handyman_outlined, size: 16, color: color);
    if (!_hasCapabilityMenu) {
      return icon;
    }
    return PopupMenuButton<CapabilityAction>(
      tooltip: configured ? '构建：${health.build.detail}' : '能力',
      enabled: true,
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onSelected: (choice) {
        if (choice.openArtifact && onOpenArtifact != null) {
          onOpenArtifact!(choice.capability);
        } else {
          onInvokeCapability!(choice.capability, force: choice.force);
        }
      },
      itemBuilder: (context) => _capabilityMenuItems(),
      child: icon,
    );
  }

  /// 运行槽位：产物存在就能运行。
  ///
  /// 「当前代码尚未构建」只在工程把 [RunStalePolicy.block] 写进清单时拦截；
  /// 默认允许运行上次构建，并在提示里标明构建时间与「有改动」。
  Widget _runSlot(ColorScheme scheme) {
    final entries = _runEntries;
    if (entries.isEmpty) {
      return Icon(
        Icons.play_arrow_rounded,
        size: 17,
        color: scheme.onSurface.withValues(alpha: 0.16),
      );
    }
    final busy = runningCapabilities.isNotEmpty;
    final enabled =
        !busy && onInvokeCapability != null && entries.any((e) => e.canRun);
    final color = enabled
        ? scheme.onSurfaceVariant
        : scheme.onSurface.withValues(alpha: 0.22);
    final iconData = entries.every((entry) => entry.longRunning)
        ? Icons.terminal_rounded
        : Icons.play_arrow_rounded;
    final icon = Icon(iconData, size: 17, color: color);

    if (entries.length == 1) {
      final entry = entries.single;
      return IconButton(
        key: const Key('project-run-button'),
        onPressed: enabled ? () => _invokeRun(entry) : null,
        tooltip: _runTooltip(entry, busy: busy),
        style: IconButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: icon,
      );
    }
    return PopupMenuButton<OpenEntry>(
      enabled: enabled,
      tooltip: busy ? '执行中' : _runTooltip(_preferredRun(entries), busy: false),
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onSelected: _invokeRun,
      itemBuilder: (context) => [
        for (final entry in entries)
          PopupMenuItem(
            value: entry,
            enabled: entry.canRun,
            child: Row(
              children: [
                Icon(
                  entry.longRunning
                      ? Icons.terminal_rounded
                      : Icons.play_arrow_rounded,
                  size: 18,
                  color: entry.canRun
                      ? scheme.onSurfaceVariant
                      : scheme.onSurface.withValues(alpha: 0.3),
                ),
                const SizedBox(width: 10),
                Text(entry.label),
                if (_runTag(entry).isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(
                    _runTag(entry),
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: scheme.onSurface.withValues(alpha: 0.45),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
      child: icon,
    );
  }

  /// 多入口时挑一个最能代表当前状态的用于槽位提示。
  OpenEntry _preferredRun(List<OpenEntry> entries) {
    for (final entry in entries) {
      if (entry.canRun) {
        return entry;
      }
    }
    return entries.first;
  }

  /// 运行提示：把「能不能运行」和「产物新不新」分开说清楚。
  String _runTooltip(OpenEntry entry, {required bool busy}) {
    if (busy) {
      return '执行中';
    }
    if (!entry.available) {
      return '产物尚未生成，先构建';
    }
    if (entry.blocked) {
      return '当前代码尚未构建，先构建再运行';
    }
    if (entry.stale) {
      if (entry.buildsBeforeRun) {
        return '源码有改动，将先构建再运行';
      }
      final builtAt = entry.builtAt;
      final built = builtAt == null ? '' : '（构建于 ${formatDateTime(builtAt)}）';
      return '运行上次构建的产物$built，当前源码有改动';
    }
    return '运行';
  }

  /// 菜单项尾部短语：说明这个入口为什么不可用或为什么是旧产物。
  String _runTag(OpenEntry entry) {
    if (!entry.available) {
      return '未构建';
    }
    if (entry.blocked) {
      return '先构建';
    }
    if (entry.stale) {
      return entry.buildsBeforeRun ? '先构建' : '有改动';
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.75);
    final tone = health.tone;
    final accent = healthToneColor(scheme, tone);
    final emphasize = health.emphasize;
    // 左侧竖条：除「已就绪 / 未检测」外都画，让列表边缘按颜色一眼分诊。
    final showBar = health.showBar;
    final dark = scheme.brightness == Brightness.dark;
    final cardColor = emphasize
        ? Color.alphaBlend(
            accent.withValues(alpha: dark ? 0.10 : 0.07),
            scheme.surfaceContainerLow,
          )
        : scheme.surfaceContainerLow;

    return GestureDetector(
      onSecondaryTapDown: (details) =>
          unawaited(_showContextMenu(context, details.globalPosition)),
      child: Material(
        color: cardColor,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.sm,
                  AppSpacing.md,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadii.lg),
                  border: Border.all(
                    color: emphasize
                        ? accent.withValues(alpha: 0.85)
                        : scheme.outlineVariant.withValues(alpha: 0.45),
                    width: emphasize ? 1.6 : 1,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // 左侧「文件夹 + 内容」放进内层 Row 单独保持顶部对齐，
                    // 外层 Row 的 center 只作用于右侧按钮组，让它们垂直居中。
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildFolderBadge(scheme),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _buildTitleRow(scheme),
                                const SizedBox(height: AppSpacing.xs),
                                _buildPathRow(scheme),
                                if (health.code.state != CodeState.unknown) ...[
                                  const SizedBox(height: AppSpacing.sm),
                                  CodeStatusRow(
                                    code: health.code,
                                    pushing: pushing,
                                    pushDisabled: pushDisabled,
                                    onPush: onPush,
                                  ),
                                ],
                                if (_missing) ...[
                                  const SizedBox(height: AppSpacing.xs),
                                  _buildMissingRow(scheme),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    // 构建 + 运行双图标框，紧挨更多菜单。
                    if (_hasCapabilityMenu || _runEntries.isNotEmpty) ...[
                      ProjectActionGroup(
                        buildSlot: _buildSlot(scheme),
                        runSlot: _runSlot(scheme),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                    ],
                    PopupMenuButton<_ProjectMenuAction>(
                      tooltip: '更多',
                      enabled: !pushing,
                      style: _cardActionButtonStyle(scheme),
                      onSelected: (action) {
                        switch (action) {
                          case _ProjectMenuAction.open:
                            // 「打开工程」在此菜单已移除（直接点卡片即可），
                            // 该枚举仍供右键菜单使用，此处保留空分支以满足穷尽。
                            break;
                          case _ProjectMenuAction.terminal:
                            onOpenTerminal();
                            break;
                          case _ProjectMenuAction.reveal:
                            onReveal();
                            break;
                          case _ProjectMenuAction.copyPath:
                            // 「复制工程路径」只在卡片右键菜单里露出，
                            // 此 ⋯ 菜单暂不列该项；保留分支以满足穷尽。
                            unawaited(_copyProjectPath(context));
                            break;
                          case _ProjectMenuAction.moveToGroup:
                            onMoveToGroup?.call();
                            break;
                          case _ProjectMenuAction.setAlias:
                            onSetAlias?.call();
                            break;
                          case _ProjectMenuAction.editRemote:
                            onEditRemote();
                            break;
                          case _ProjectMenuAction.fetchRemote:
                            onFetchRemote?.call();
                            break;
                          case _ProjectMenuAction.checkRemoteVersion:
                            onCheckRemoteVersion?.call();
                            break;
                          case _ProjectMenuAction.remove:
                            onRemove();
                            break;
                        }
                      },
                      itemBuilder: (context) => [
                        const PopupMenuItem(
                          value: _ProjectMenuAction.terminal,
                          child: _ProjectMenuItem(
                            icon: Icons.open_in_new_rounded,
                            label: '在外部终端中打开',
                          ),
                        ),
                        const PopupMenuItem(
                          value: _ProjectMenuAction.reveal,
                          child: _ProjectMenuItem(
                            icon: Icons.folder_copy_outlined,
                            label: '在资源管理器中打开',
                          ),
                        ),
                        if (onMoveToGroup != null)
                          const PopupMenuItem(
                            value: _ProjectMenuAction.moveToGroup,
                            child: _ProjectMenuItem(
                              icon: Icons.drive_file_move_outline,
                              label: '移动到分组…',
                            ),
                          ),
                        if (onSetAlias != null)
                          const PopupMenuItem(
                            value: _ProjectMenuAction.setAlias,
                            child: _ProjectMenuItem(
                              icon: Icons.drive_file_rename_outline_rounded,
                              label: '设置别名…',
                            ),
                          ),
                        const PopupMenuDivider(),
                        const PopupMenuItem(
                          value: _ProjectMenuAction.editRemote,
                          child: _ProjectMenuItem(
                            icon: Icons.link_rounded,
                            label: '设置远程仓库',
                          ),
                        ),
                        if (onFetchRemote != null)
                          const PopupMenuItem(
                            value: _ProjectMenuAction.fetchRemote,
                            child: _ProjectMenuItem(
                              icon: Icons.cloud_download_outlined,
                              label: '获取远端更新',
                            ),
                          ),
                        if (onCheckRemoteVersion != null)
                          const PopupMenuItem(
                            value: _ProjectMenuAction.checkRemoteVersion,
                            child: _ProjectMenuItem(
                              icon: Icons.compare_arrows_rounded,
                              label: '查看线上版本',
                            ),
                          ),
                        const PopupMenuDivider(),
                        const PopupMenuItem(
                          value: _ProjectMenuAction.remove,
                          child: _ProjectMenuItem(
                            icon: Icons.remove_circle_outline_rounded,
                            label: '从记录中移除',
                          ),
                        ),
                      ],
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: _kCardActionIcon,
                        color: muted,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                  ],
                ),
              ),
              if (showBar)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: Container(
                    width: 3,
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: const BorderRadius.horizontal(
                        left: Radius.circular(AppRadii.lg),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 工程卡片能力菜单的一项。
///
/// force 只对构建能力有意义：跳过源码指纹缓存，强制重新构建。
/// openArtifact 表示直接打开产物文件，不走能力执行与缓存门禁。
@immutable
class CapabilityAction {
  const CapabilityAction(
    this.capability, {
    this.force = false,
    this.openArtifact = false,
  });

  final ProjectCapability capability;
  final bool force;
  final bool openArtifact;
}

enum _ProjectMenuAction {
  open,
  terminal,
  reveal,
  copyPath,
  moveToGroup,
  setAlias,
  editRemote,
  fetchRemote,
  checkRemoteVersion,
  remove,
}

class _ProjectMenuItem extends StatelessWidget {
  const _ProjectMenuItem({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 18, color: scheme.onSurfaceVariant),
        const SizedBox(width: 10),
        Text(label),
      ],
    );
  }
}
