import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_colors.dart';
import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../core/web_link.dart';
import '../data/project_capabilities_manifest.dart';
import '../models/build_record.dart';
import '../models/project_capability.dart';
import '../models/project_health.dart';
import '../models/project_record.dart';
import '../services/project_capability_service.dart';
import '../services/quick_tools_service.dart';
import '../services/remote_version_service.dart';
import '../services/script_runner.dart';
import '../services/shell_service.dart';
import '../services/source_fingerprint_service.dart';
import 'artifact_history_dialog.dart';

/// 工程工作区里的能力面板：构建 / 运行（打开产物 · 开发服务器 · 静态托管）/ 打开 / 发布。
class ProjectCapabilityPanel extends StatefulWidget {
  const ProjectCapabilityPanel({
    super.key,
    required this.project,
    required this.capabilities,
    required this.service,
    required this.onProjectUpdated,
    this.shellService,
    this.active = true,
  });

  final ProjectRecord project;
  final ProjectCapabilities capabilities;
  final ProjectCapabilityService service;
  final ValueChanged<ProjectRecord> onProjectUpdated;
  final ShellService? shellService;
  final bool active;

  @override
  State<ProjectCapabilityPanel> createState() => _ProjectCapabilityPanelState();
}

class _ProjectCapabilityPanelState extends State<ProjectCapabilityPanel> {
  final QuickToolsService _quickTools = QuickToolsService.instance;
  late ProjectCapabilities _capabilities = widget.capabilities;
  CapabilityReadiness _readiness = CapabilityReadiness.empty;
  SourceFingerprint? _fingerprint;
  Object? _fingerprintError;
  bool _loadingFingerprint = true;

  // 远端版本对比（只读）。
  RemoteVersionService? _remoteVersionService;
  VersionCheck? _versionResult;
  bool _versionLoading = false;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_handleServiceChanged);
    if (widget.active) {
      unawaited(_refresh());
    }
  }

  @override
  void didUpdateWidget(covariant ProjectCapabilityPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project.path != widget.project.path) {
      _capabilities = widget.capabilities;
      if (widget.active) {
        unawaited(_refresh());
      }
      return;
    }
    if (!widget.active) {
      return;
    }
    if (oldWidget.project != widget.project ||
        oldWidget.capabilities != widget.capabilities ||
        !oldWidget.active) {
      unawaited(_refresh());
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_handleServiceChanged);
    super.dispose();
  }

  void _handleServiceChanged() {
    if (mounted && widget.active) {
      unawaited(_refreshReadiness());
    }
  }

  Future<void> _refresh() async {
    setState(() {
      _loadingFingerprint = true;
      _fingerprintError = null;
      _versionResult = null;
    });
    final capabilities = await widget.service.loadCapabilities(
      widget.project.path,
    );
    if (capabilities.remoteVersion?.enabled == true) {
      // 有远端配置就先发起对比，不等指纹读取完成。
      unawaited(_checkVersion());
    } else {
      setState(() => _versionLoading = false);
    }
    try {
      final fingerprint = await widget.service.readFingerprint(
        widget.project,
        capabilities: capabilities,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _capabilities = capabilities;
        _fingerprint = fingerprint;
        _loadingFingerprint = false;
      });
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '读取源码指纹失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _capabilities = capabilities;
        _fingerprint = null;
        _fingerprintError = error;
        _loadingFingerprint = false;
      });
    }
    await _refreshReadiness();
  }

  Future<void> _refreshReadiness() async {
    final readiness = await widget.service.readiness(
      widget.project,
      _capabilities,
    );
    if (!mounted) {
      return;
    }
    setState(() => _readiness = readiness);
  }

  /// 只读地对比远端部署版本与本地代码，触发一次网络 + git 采样。
  Future<void> _checkVersion() async {
    final source = _capabilities.remoteVersion;
    if (source == null || !source.enabled) {
      return;
    }
    setState(() {
      _versionLoading = true;
      _versionResult = null;
    });
    final service = _remoteVersionService ??= RemoteVersionService();
    final result = await service.check(widget.project.path, source);
    if (!mounted) {
      return;
    }
    setState(() {
      _versionResult = result;
      _versionLoading = false;
    });
  }

  ScriptRun? _runningRun(ProjectCapability capability) {
    final toolId = ProjectCapabilityService.toolIdFor(
      widget.project.path,
      capability.id,
    );
    for (final run in _quickTools.runs) {
      if (run.toolId == toolId && run.isRunning) {
        return run;
      }
    }
    return null;
  }

  Future<void> _execute(
    ProjectCapability capability, {
    bool force = false,
  }) async {
    // 远程构建会触发仓库里的 workflow（服务端动作），执行前列出目标请用户确认，
    // 避免误触发；这也是陌生仓库脚本的信任边界提示。
    if (capability.isRemoteBuild && capability.github != null && !force) {
      final config = capability.github!;
      final inputs = config.inputs.isEmpty
          ? '（无）'
          : config.inputs.entries
                .map((entry) => '${entry.key}=${entry.value}')
                .join('、');
      final confirmed = await showAppConfirm(
        context,
        title: '触发远程构建',
        message:
            '将向仓库「${config.repo.isEmpty ? 'origin' : config.repo}」'
            '触发工作流 ${config.workflow}\n'
            '分支：${config.ref.isEmpty ? '当前分支' : config.ref}\n'
            '输入：$inputs\n'
            '构建在 GitHub Actions 上运行，产物会自动下载回本地。',
        actionLabel: '触发构建',
      );
      if (!confirmed || !mounted) {
        return;
      }
    }
    try {
      await widget.service.execute(
        widget.project,
        _capabilities,
        capability,
        force: force,
      );
      if (!mounted) {
        return;
      }
      context.showAppMessage(_startedMessage(capability, force: force));
      unawaited(_refreshReadiness());
    } on CapabilitySkipped catch (skipped) {
      if (!mounted) {
        return;
      }
      final message = skipped.remote
          ? '「${capability.title}」的提交与工作流输入未变化，通常无需重新触发远程构建。仍要强制构建吗？'
          : '「${capability.title}」的源码指纹与上次成功构建一致，通常无需重复构建。仍要强制构建吗？';
      final proceed = await showAppConfirm(
        context,
        title: skipped.remote ? '构建依据未变化' : '源码未变化',
        message: message,
        actionLabel: '强制构建',
      );
      if (proceed) {
        await _execute(capability, force: true);
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Projects',
        '执行「${capability.title}」失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('「${capability.title}」执行失败：$error');
      }
    }
  }

  String _startedMessage(ProjectCapability capability, {required bool force}) {
    final prefix = force ? '（强制）' : '';
    return switch (capability.kind) {
      CapabilityKind.build =>
        capability.isRemoteBuild
            ? '${capability.title}$prefix已触发，等待 GitHub Actions 完成后自动取回产物'
            : '${capability.title}$prefix已开始，可在“任务”查看进度',
      CapabilityKind.publish => '${capability.title}已开始，可在“任务”查看进度',
      CapabilityKind.run when capability.isLongRunning =>
        '${capability.title}已启动',
      CapabilityKind.run || CapabilityKind.open =>
        capability.stale == RunStalePolicy.build
            ? '${capability.title}：先构建，完成后自动打开'
            : '${capability.title}已执行',
    };
  }

  ShellService get _shell => widget.shellService ?? const ShellService();

  Future<void> _openArtifact(ProjectCapability capability) async {
    final path = await widget.service.resolveArtifact(
      widget.project,
      _capabilities,
      capability,
    );
    if (!mounted) {
      return;
    }
    if (path == null || path.isEmpty) {
      context.showAppError('未找到「${capability.title}」的产物，请先构建');
      return;
    }
    try {
      await _shell.openPath(path);
    } on ShellException catch (error) {
      AppLogger.instance.error('Projects', '打开产物失败', error: error);
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  Future<void> _openHistory(ProjectCapability capability) async {
    final buildCapability = capability.kind == CapabilityKind.build
        ? capability
        : _capabilities.buildFor(capability);
    final builds = buildCapability == null
        ? const <BuildRecord>[]
        : await widget.service.buildHistory(widget.project, buildCapability);
    final artifacts = await widget.service.listArtifacts(
      widget.project,
      _capabilities,
      capability,
    );
    if (!mounted) {
      return;
    }
    final recorded = <String>{
      for (final build in builds)
        for (final artifact in build.artifacts) p.normalize(artifact.path),
    };
    final remaining = [
      for (final artifact in artifacts)
        if (!recorded.contains(p.normalize(artifact.path))) artifact,
    ];
    await showArtifactHistoryDialog(
      context,
      appName: widget.project.name,
      buildLabel: capability.title,
      artifacts: remaining,
      builds: builds,
      onOpen: (path) async {
        try {
          await _shell.openPath(path);
        } on ShellException catch (error) {
          AppLogger.instance.error('Projects', '打开历史产物失败', error: error);
          if (mounted) {
            context.showAppError(error.message);
          }
        }
      },
      onReveal: (path) => _shell.revealFile(path),
    );
  }

  Future<void> _openManifest() async {
    final path = ProjectCapabilitiesManifest.pathFor(widget.project.path);
    final file = File(path);
    if (!await file.exists()) {
      if (mounted) {
        context.showAppMessage('这个工程还没有 $path，先在 .dobuilder 下创建能力清单。');
      }
      return;
    }
    try {
      await _shell.openPath(path);
    } on ShellException catch (error) {
      AppLogger.instance.error('Projects', '打开能力清单失败', error: error);
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: _quickTools,
      builder: (context, _) {
        // 生命周期·构建：v2 由清单按环境合成（id=`build.<env>`），v1 直接是
        // capabilities[] 里的构建项；两者都以 kind==build 出现在 items 中。
        final buildCards = _capabilities.items
            .where((item) => item.kind == CapabilityKind.build)
            .toList();
        // 运行：打开产物 / 开发服务器 / 静态托管，都归同一个业务阶段。
        final runCards = _capabilities.items
            .where((item) => item.kind == CapabilityKind.run)
            .toList();
        // 其他能力：打开 / 手动发布。
        final otherCards = _capabilities.items
            .where(
              (item) =>
                  item.kind == CapabilityKind.open ||
                  item.kind == CapabilityKind.publish,
            )
            .toList();
        final hasLifecycle =
            buildCards.isNotEmpty || _capabilities.remoteVersion != null;
        // 只配了部署验证、没有额外能力的工程也要展示生命周期区块，
        // 否则会被误判成「没有声明任何能力」。
        final hasContent =
            _capabilities.isNotEmpty || _capabilities.remoteVersion != null;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(scheme),
              const SizedBox(height: AppSpacing.md),
              _buildFingerprintRow(scheme),
              if (!hasContent) ...[
                const SizedBox(height: AppSpacing.lg),
                _buildEmpty(scheme),
              ] else ...[
                if (hasLifecycle) ...[
                  const SizedBox(height: AppSpacing.lg),
                  _buildSectionTitle(scheme, '生命周期'),
                  for (final capability in buildCards) ...[
                    const SizedBox(height: AppSpacing.sm),
                    _buildCapabilityCard(scheme, capability),
                  ],
                  const SizedBox(height: AppSpacing.sm),
                  _buildDeployBlock(scheme),
                ],
                if (runCards.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.lg),
                  _buildSectionTitle(scheme, '运行'),
                  for (final capability in runCards) ...[
                    const SizedBox(height: AppSpacing.sm),
                    _buildCapabilityCard(scheme, capability),
                  ],
                ],
                if (otherCards.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.lg),
                  _buildSectionTitle(scheme, '其他能力'),
                  for (final capability in otherCards) ...[
                    const SizedBox(height: AppSpacing.sm),
                    _buildCapabilityCard(scheme, capability),
                  ],
                ],
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildSectionTitle(ColorScheme scheme, String title) {
    return Text(
      title,
      style: TextStyle(
        fontSize: AppTextSizes.caption,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
        color: scheme.onSurfaceVariant,
      ),
    );
  }

  /// 生命周期·部署验证：配置了就走远端对比，未配置则静默视为部署成功（绿）。
  Widget _buildDeployBlock(ColorScheme scheme) {
    if (_capabilities.remoteVersion != null) {
      return _buildVersionBlock(scheme);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Row(
        children: [
          Icon(
            Icons.check_circle_outline_rounded,
            size: 16,
            color: AppColors.success(scheme),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '部署验证：未配置，默认视为已部署成功。',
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

  Widget _buildHeader(ColorScheme scheme) {
    return Row(
      children: [
        Expanded(
          child: Text(
            '构建与部署验证属于工程生命周期；运行（打开产物 / 开发服务器 / 静态托管）与发布按需声明，均位于 .dobuilder/capabilities.json。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        IconButton(
          tooltip: '重新读取能力清单',
          onPressed: () => unawaited(_refresh()),
          icon: const Icon(Icons.refresh_rounded, size: 19),
          visualDensity: VisualDensity.compact,
        ),
        IconButton(
          tooltip: '打开能力清单',
          onPressed: () => unawaited(_openManifest()),
          icon: const Icon(Icons.description_outlined, size: 19),
          visualDensity: VisualDensity.compact,
        ),
      ],
    );
  }

  Widget _buildEmpty(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '这个工程还没有声明任何能力。',
            style: TextStyle(
              fontSize: AppTextSizes.title,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '在工程根创建 .dobuilder/capabilities.json，声明 build / run / open / publish '
            '能力，LGroup 就会在这里显示对应入口。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              height: 1.6,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFingerprintRow(ColorScheme scheme) {
    final text = _loadingFingerprint
        ? '正在读取工程 Git 指纹…'
        : _fingerprintError != null
        ? 'Git 指纹不可用（该能力不会启用缓存）'
        : 'HEAD ${_fingerprint!.headCommit} · ${_fingerprint!.changeLabel}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Row(
        children: [
          Icon(
            Icons.fingerprint_rounded,
            size: 17,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: _fingerprintError == null
                    ? scheme.onSurfaceVariant
                    : scheme.error,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            tooltip: '重新读取指纹',
            onPressed: () => unawaited(_refresh()),
            icon: const Icon(Icons.refresh_rounded, size: 16),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  /// 构建能力的执行状态：走 `build.<env>` 规范 key，并兼容迁移前的旧能力 id。
  CapabilityState? _buildState(ProjectCapability capability) {
    final keys = ProjectCapabilityService.buildStateKeys(capability);
    return widget.project.buildState(
      stateKey: keys.stateKey,
      legacyKey: keys.legacyKey,
    );
  }

  Widget _buildCapabilityCard(
    ColorScheme scheme,
    ProjectCapability capability,
  ) {
    final running = _runningRun(capability);
    final upToDate = _readiness.upToDateBuilds.contains(capability.id);
    final isRunTarget =
        capability.kind == CapabilityKind.run ||
        capability.kind == CapabilityKind.open;
    final runEntry = isRunTarget
        ? OpenEntry.fromCapability(_capabilities, _readiness, capability)
        : null;
    final state = capability.kind == CapabilityKind.build
        ? _buildState(capability)
        : widget.project.capabilityState(capability.id);
    final hasArtifacts =
        capability.artifacts.isNotEmpty ||
        widget.service.effectiveArtifacts(_capabilities, capability).isNotEmpty;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                _iconForCapability(capability),
                size: 18,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  capability.title,
                  style: const TextStyle(
                    fontSize: AppTextSizes.title,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (hasArtifacts)
                IconButton(
                  tooltip: '查看历史产物',
                  onPressed: () => unawaited(_openHistory(capability)),
                  icon: const Icon(Icons.history_rounded, size: 18),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _statusText(
              capability,
              upToDate: upToDate,
              state: state,
              runEntry: runEntry,
            ),
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          _buildPrimaryAction(
            capability,
            running: running,
            upToDate: upToDate,
            runEntry: runEntry,
          ),
        ],
      ),
    );
  }

  Widget _buildPrimaryAction(
    ProjectCapability capability, {
    required ScriptRun? running,
    required bool upToDate,
    OpenEntry? runEntry,
  }) {
    if (running != null) {
      if (capability.isLongRunning) {
        return OutlinedButton.icon(
          onPressed: () => unawaited(widget.service.cancel(running)),
          icon: const Icon(Icons.stop_rounded, size: 17),
          label: const Text('停止运行'),
        );
      }
      return OutlinedButton.icon(
        onPressed: null,
        icon: const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        label: Text('执行中…'),
      );
    }

    return switch (capability.kind) {
      CapabilityKind.build => _buildAction(capability, upToDate: upToDate),
      CapabilityKind.run ||
      CapabilityKind.open => _runAction(capability, runEntry),
      CapabilityKind.publish => FilledButton.icon(
        onPressed: () => unawaited(_execute(capability)),
        icon: const Icon(Icons.cloud_upload_outlined, size: 17),
        label: Text(capability.title),
      ),
    };
  }

  /// 构建入口：已就绪时主按钮是打开产物，过期时仍保留「打开旧产物」。
  Widget _buildAction(ProjectCapability capability, {required bool upToDate}) {
    if (upToDate) {
      return Row(
        children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: () => unawaited(_openArtifact(capability)),
              icon: const Icon(Icons.play_arrow_rounded, size: 17),
              label: const Text('打开产物'),
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: '重新构建',
            onPressed: () => unawaited(_execute(capability, force: true)),
            icon: const Icon(Icons.replay_rounded, size: 18),
            visualDensity: VisualDensity.compact,
          ),
        ],
      );
    }
    final artifactAvailable = _readiness.availableBuilds.contains(
      capability.id,
    );
    if (!artifactAvailable) {
      return FilledButton.icon(
        onPressed: () => unawaited(_execute(capability)),
        icon: const Icon(Icons.build_rounded, size: 17),
        label: Text(capability.title),
      );
    }
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: () => unawaited(_execute(capability)),
            icon: const Icon(Icons.build_rounded, size: 17),
            label: Text(capability.title),
          ),
        ),
        const SizedBox(width: 6),
        IconButton(
          tooltip: '打开旧的构建产物',
          onPressed: () => unawaited(_openArtifact(capability)),
          icon: const Icon(Icons.play_arrow_rounded, size: 18),
          visualDensity: VisualDensity.compact,
        ),
      ],
    );
  }

  /// 运行 / 打开入口：产物在就能点；过期只做提示，严格策略才禁用。
  Widget _runAction(ProjectCapability capability, OpenEntry? entry) {
    final icon = capability.kind == CapabilityKind.open
        ? Icons.open_in_new_rounded
        : capability.isLongRunning
        ? Icons.terminal_rounded
        : Icons.play_arrow_rounded;
    final button = FilledButton.icon(
      onPressed: entry?.canRun == false
          ? null
          : () => unawaited(_execute(capability)),
      icon: Icon(icon, size: 17),
      label: Text(capability.title),
    );
    if (entry == null) {
      return button;
    }
    final tip = _runHint(entry);
    // 只有「不可用 / 过期」才加提示，避免每次悬停都弹一句废话。
    return tip == null ? button : Tooltip(message: tip, child: button);
  }

  /// 运行入口的异常说明；一切正常时返回 null。
  String? _runHint(OpenEntry entry) {
    if (!entry.available) {
      return '产物尚未生成，先构建';
    }
    if (entry.blocked) {
      return '当前代码尚未构建，先构建再运行';
    }
    if (entry.stale) {
      if (entry.buildsBeforeRun) {
        return '源码有改动，将先构建再打开';
      }
      final builtAt = entry.builtAt;
      final when = builtAt == null ? '上次构建' : '构建于 ${formatDateTime(builtAt)}';
      return '$when，当前源码有改动，仍可运行';
    }
    return null;
  }

  String _runStatusText(OpenEntry entry) => _runHint(entry) ?? '目标可用';

  String _statusText(
    ProjectCapability capability, {
    required bool upToDate,
    required CapabilityState? state,
    OpenEntry? runEntry,
  }) {
    final completedAt = state?.completedAt;
    return switch (capability.kind) {
      CapabilityKind.build =>
        upToDate
            ? '源码未变化，产物已就绪'
            : completedAt == null
            ? '尚未构建'
            : '上次构建 ${formatDateTime(DateTime.fromMillisecondsSinceEpoch(completedAt))}',
      CapabilityKind.publish =>
        completedAt == null
            ? '尚未发布'
            : '上次发布 ${formatDateTime(DateTime.fromMillisecondsSinceEpoch(completedAt))}',
      CapabilityKind.run when capability.isLongRunning =>
        capability.mode == RunMode.static
            ? '静态托管'
                  '${capability.url.trim().isEmpty ? '' : ' · ${capability.url.trim()}'}'
            : '按需启动本地服务'
                  '${capability.url.trim().isEmpty ? '' : ' · ${capability.url.trim()}'}',
      CapabilityKind.run || CapabilityKind.open =>
        runEntry == null ? '目标尚未生成' : _runStatusText(runEntry),
    };
  }

  static IconData _iconForCapability(ProjectCapability capability) {
    if (capability.isLongRunning) {
      return Icons.terminal_rounded;
    }
    return switch (capability.kind) {
      CapabilityKind.build => Icons.build_rounded,
      CapabilityKind.run => Icons.play_arrow_rounded,
      CapabilityKind.open => Icons.open_in_new_rounded,
      CapabilityKind.publish => Icons.cloud_upload_outlined,
    };
  }

  Widget _buildVersionBlock(ColorScheme scheme) {
    final source = _capabilities.remoteVersion;
    if (source == null) {
      return const SizedBox.shrink();
    }
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.compare_arrows_rounded,
                size: 18,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  '远端版本对比',
                  style: TextStyle(
                    fontSize: AppTextSizes.title,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                source.scheme.label,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              IconButton(
                tooltip: '重新对比',
                onPressed: _versionLoading
                    ? null
                    : () => unawaited(_checkVersion()),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (!source.enabled)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Icon(
                    Icons.remove_circle_outline_rounded,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '部署验证已关闭：部署状态恒为绿，不发起线上对比。',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (_versionLoading)
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(
                  '正在对比远端与本地版本…',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            )
          else if (_versionResult == null)
            Text(
              '点击刷新，对比线上部署版本与本地代码。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            )
          else if (!_versionResult!.succeeded)
            Text(
              _versionResult!.error ?? '版本对比失败。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.error,
                height: 1.5,
              ),
            )
          else
            _buildVersionResult(scheme, _versionResult!),
          if (source.manualUrl.isNotEmpty) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => unawaited(_openManualDeploy()),
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('手动部署'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 打开工程配置的手动部署页面（如 GitHub Actions），由用户自己触发。
  Future<void> _openManualDeploy() async {
    final url = _capabilities.remoteVersion?.manualUrl ?? '';
    if (url.isEmpty) {
      return;
    }
    final opened = await openWebLink(url);
    if (opened) {
      return;
    }
    AppLogger.instance.error('Projects', '打开手动部署页面失败', error: url);
    if (mounted) {
      context.showAppError('打开手动部署页面失败：$url');
    }
  }

  Widget _buildVersionResult(ColorScheme scheme, VersionCheck result) {
    final status = result.status ?? VersionStatus.remoteNotInLocal;
    final statusColor = switch (status) {
      VersionStatus.synced => scheme.primary,
      VersionStatus.localBehind ||
      VersionStatus.remoteNotInLocal => scheme.error,
      VersionStatus.localAhead || VersionStatus.diverged => scheme.tertiary,
    };
    final summary = result.countSummary;
    final statusLine = summary.isEmpty
        ? status.label
        : '${status.label} · $summary';

    final remoteBits = <String>[_shortCommit(result.remoteCommit)];
    if (result.branch != null) {
      remoteBits.add(result.branch!);
    }
    if (result.builtAt != null) {
      remoteBits.add(formatDateTime(result.builtAt!));
    }
    final localBits = <String>[_shortCommit(result.localCommit)];
    if (result.localDirty) {
      localBits.add('有未提交改动');
    }

    final hint = switch (status) {
      VersionStatus.synced when result.localDirty => '提交已对齐，但本地有未提交改动尚未包含在远端。',
      VersionStatus.remoteNotInLocal =>
        '远端提交不在本地仓库，可回工程列表执行「获取远端更新」，或在外部工具 git fetch 后重试。',
      _ => null,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          statusLine,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            fontWeight: FontWeight.w600,
            color: statusColor,
          ),
        ),
        const SizedBox(height: 6),
        _versionDetailRow(scheme, '远端', remoteBits.join(' · ')),
        _versionDetailRow(scheme, '本地', localBits.join(' · ')),
        if (hint != null) ...[
          const SizedBox(height: 6),
          Text(
            hint,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
        ],
      ],
    );
  }

  Widget _versionDetailRow(ColorScheme scheme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 36,
            child: Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _shortCommit(String commit) {
    final trimmed = commit.trim();
    return trimmed.length > 7 ? trimmed.substring(0, 7) : trimmed;
  }
}
