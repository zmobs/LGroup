import 'dart:async';

import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../services/update/app_update_controller.dart';
import '../services/update/app_update_service.dart';
import 'app_async_view.dart';
import 'app_loading.dart';

/// 打开应用更新弹窗。
///
/// [mandatory] 为 true 时不可点遮罩/按 Esc 关闭，也不提供“稍后/跳过”，
/// 只能完成更新（由 [AppUpdateGate] 在强制升级时自动弹出）。
Future<void> showAppUpdateDialog(
  BuildContext context,
  AppUpdateController controller, {
  bool mandatory = false,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: !mandatory,
    builder: (_) =>
        AppUpdateDialog(controller: controller, mandatory: mandatory),
  );
}

/// 应用更新弹窗：展示新版本信息、下载进度、安装入口与失败重试。
class AppUpdateDialog extends StatelessWidget {
  const AppUpdateDialog({
    super.key,
    required this.controller,
    this.mandatory = false,
  });

  final AppUpdateController controller;
  final bool mandatory;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final release = controller.release;
        final phase = controller.phase;
        final version = release?.version ?? '';
        return PopScope(
          canPop: !mandatory,
          child: AlertDialog(
            title: Text(_title(version, phase)),
            content: SizedBox(
              width: 420,
              child: _buildBody(context, release, phase),
            ),
            actions: _buildActions(context, release, phase),
          ),
        );
      },
    );
  }

  String _title(String version, AppUpdatePhase phase) {
    switch (phase) {
      case AppUpdatePhase.downloading:
        return version.isEmpty ? '正在下载更新' : '正在下载更新 v$version';
      case AppUpdatePhase.installing:
      case AppUpdatePhase.installerOpened:
        return version.isEmpty ? '正在安装更新' : '正在安装更新 v$version';
      case AppUpdatePhase.readyToInstall:
        return version.isEmpty ? '更新已就绪' : '更新 v$version 已就绪';
      case AppUpdatePhase.error:
        return controller.updateAvailable ? '更新失败' : '检查更新失败';
      case AppUpdatePhase.upToDate:
        return '已是最新版本';
      case AppUpdatePhase.available:
        return version.isEmpty ? '发现新版本' : '发现新版本 v$version';
      case AppUpdatePhase.idle:
      case AppUpdatePhase.checking:
        return '应用更新';
    }
  }

  Widget _buildBody(
    BuildContext context,
    AppReleaseInfo? release,
    AppUpdatePhase phase,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    if (phase == AppUpdatePhase.downloading) {
      final progress = controller.downloadProgress;
      final received = controller.receivedBytes;
      final total = controller.totalBytes;
      final String detail;
      if (progress != null) {
        detail =
            '已下载 ${(progress * 100).clamp(0, 100).toStringAsFixed(0)}%（${_formatBytes(received)} / ${_formatBytes(total!)}）';
      } else {
        detail = '已下载 ${_formatBytes(received)}';
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppLinearProgress(value: progress, semanticsLabel: '下载更新'),
          const SizedBox(height: AppSpacing.sm),
          Text(detail, style: textTheme.bodySmall),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '下载完成后会自动校验 SHA-256，请保持网络连接。',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    if (phase == AppUpdatePhase.installing ||
        phase == AppUpdatePhase.installerOpened) {
      final message = controller.isRestartingFormat
          ? '正在退出应用并用新版本替换当前安装目录，完成后会自动重启。'
          : '已打开系统安装程序，应用即将退出，请按安装向导完成更新。';
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const AppLoadingIndicator(size: AppLoadingSize.sm),
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: Text(message, style: textTheme.bodyMedium)),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '正在编辑的内容请先保存；应用会在准备完成后自动退出。',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    final error = controller.errorMessage;
    final errorBanner = error == null || error.isEmpty
        ? null
        : AppErrorBanner(message: error);
    if (phase == AppUpdatePhase.error && release == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ?errorBanner,
          const SizedBox(height: AppSpacing.sm),
          Text(
            '请检查网络或服务器地址后重试。',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    if (release == null) {
      return Text(
        controller.phase == AppUpdatePhase.upToDate
            ? '当前已是最新版本 v${controller.result?.currentVersion ?? ''}。'
            : '暂无更新信息。',
      );
    }
    final notes = release.notes.trim();
    final ready = phase == AppUpdatePhase.readyToInstall;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (errorBanner != null) ...<Widget>[
          errorBanner,
          const SizedBox(height: AppSpacing.sm),
        ],
        Text(
          '当前版本 v${controller.result?.currentVersion ?? ''}  →  最新版本 v${release.version}',
          style: textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        if (release.size > 0) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            '安装包大小约 ${_formatBytes(release.size)}',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (controller.mandatory) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            '这是必须安装的更新，完成更新后才能继续使用。',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.error,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
        if (controller.isSkipped) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            '已跳过这个版本，本次仍可手动更新。',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (notes.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text('更新说明', style: textTheme.labelLarge),
          const SizedBox(height: AppSpacing.xs),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 160),
            child: SingleChildScrollView(
              child: Text(notes, style: textTheme.bodyMedium),
            ),
          ),
        ],
        if (ready) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            '更新包已下载并通过 SHA-256 校验。',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }

  List<Widget> _buildActions(
    BuildContext context,
    AppReleaseInfo? release,
    AppUpdatePhase phase,
  ) {
    if (phase == AppUpdatePhase.downloading ||
        phase == AppUpdatePhase.installing ||
        phase == AppUpdatePhase.installerOpened) {
      return const <Widget>[];
    }
    final actions = <Widget>[];
    if (phase == AppUpdatePhase.upToDate ||
        (release == null && phase != AppUpdatePhase.error)) {
      actions.add(
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      );
      return actions;
    }
    if (phase == AppUpdatePhase.error) {
      if (release == null) {
        actions.add(
          FilledButton(
            onPressed: () => unawaited(controller.check()),
            child: const Text('重试'),
          ),
        );
        return actions;
      }
      if (!mandatory) {
        actions.add(
          TextButton(
            onPressed: () {
              controller.clearError();
              Navigator.of(context).pop();
            },
            child: const Text('关闭'),
          ),
        );
      }
      actions.add(
        FilledButton(
          onPressed: () => unawaited(
            controller.hasDownloaded && controller.canAutoApply
                ? controller.installDownloaded()
                : controller.downloadUpdate(),
          ),
          child: const Text('重试'),
        ),
      );
      return actions;
    }
    if (phase == AppUpdatePhase.readyToInstall) {
      if (!mandatory) {
        actions.add(
          TextButton(
            onPressed: () {
              controller.dismissPrompt();
              Navigator.of(context).pop();
            },
            child: const Text('稍后'),
          ),
        );
      }
      actions.add(
        FilledButton(
          onPressed: () => unawaited(
            controller.canAutoApply
                ? controller.installDownloaded()
                : controller.openDownloadedPackage(),
          ),
          child: Text(
            controller.canAutoApply
                ? (controller.isRestartingFormat ? '安装并重启' : '运行安装程序')
                : '打开更新包',
          ),
        ),
      );
      return actions;
    }
    // available（或强制弹窗里的普通状态）
    if (!mandatory) {
      actions.add(
        TextButton(
          onPressed: () {
            controller.dismissPrompt();
            Navigator.of(context).pop();
          },
          child: const Text('稍后'),
        ),
      );
      if (controller.isSkipped) {
        actions.add(
          TextButton(
            onPressed: () => unawaited(controller.clearSkippedVersion()),
            child: const Text('取消跳过'),
          ),
        );
      } else {
        actions.add(
          TextButton(
            onPressed: () {
              unawaited(controller.skipVersion());
              Navigator.of(context).pop();
            },
            child: const Text('跳过此版本'),
          ),
        );
      }
    }
    actions.add(
      FilledButton(
        onPressed: () => unawaited(controller.downloadUpdate()),
        child: Text(controller.canAutoApply ? '立即更新' : '下载更新'),
      ),
    );
    return actions;
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }
}

/// 主界面上方的非阻塞升级提示条。
class AppUpdateBanner extends StatelessWidget {
  const AppUpdateBanner({super.key, required this.controller});

  final AppUpdateController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final release = controller.release;
        if (!controller.shouldPrompt ||
            controller.mandatory ||
            release == null) {
          return const SizedBox.shrink();
        }
        final scheme = Theme.of(context).colorScheme;
        final ready = controller.phase == AppUpdatePhase.readyToInstall;
        final text = ready
            ? '新版本 v${release.version} 已下载并通过校验，可安装并重启'
            : '发现新版本 v${release.version}，下载并校验后会自动安装';
        return Material(
          color: scheme.primaryContainer,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xl,
                vertical: AppSpacing.xs,
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.system_update_alt_rounded,
                    size: 18,
                    color: scheme.onPrimaryContainer,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: scheme.onPrimaryContainer),
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: scheme.onPrimaryContainer,
                    ),
                    onPressed: controller.dismissPrompt,
                    child: const Text('稍后'),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  FilledButton(
                    onPressed: () =>
                        unawaited(showAppUpdateDialog(context, controller)),
                    child: Text(ready ? '安装更新' : '立即更新'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 监听更新状态并在需要强制升级时自动弹出不可关闭的更新弹窗。
class AppUpdateGate extends StatefulWidget {
  const AppUpdateGate({
    super.key,
    required this.controller,
    required this.child,
    this.enabled = true,
  });

  final AppUpdateController controller;
  final Widget child;
  final bool enabled;

  @override
  State<AppUpdateGate> createState() => _AppUpdateGateState();
}

class _AppUpdateGateState extends State<AppUpdateGate> {
  bool _dialogOpen = false;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handleChange);
    WidgetsBinding.instance.addPostFrameCallback((_) => _handleChange());
  }

  @override
  void didUpdateWidget(covariant AppUpdateGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleChange);
      widget.controller.addListener(_handleChange);
    }
    if (oldWidget.enabled != widget.enabled) {
      _handleChange();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleChange);
    super.dispose();
  }

  void _handleChange() {
    if (!mounted || !widget.enabled || _dialogOpen || _scheduled) {
      return;
    }
    final controller = widget.controller;
    if (!controller.mandatory || !controller.shouldPrompt) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      unawaited(_present(controller));
    });
  }

  Future<void> _present(AppUpdateController controller) async {
    if (!mounted || !widget.enabled || _dialogOpen) {
      return;
    }
    if (!controller.mandatory || !controller.shouldPrompt) {
      return;
    }
    _dialogOpen = true;
    try {
      await showAppUpdateDialog(context, controller, mandatory: true);
    } finally {
      _dialogOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
