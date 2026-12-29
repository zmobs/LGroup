import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/services/bug_report/bug_report_service.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/ctl/app_screenshot_service.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';

/// 一键报障对话框：填写问题描述、预览/重截/更换截图并提交。
///
/// 依赖由调用方显式注入（服务、账号控制器、截图服务），避免在弹窗里直接抓单例。
class BugReportDialog extends StatefulWidget {
  const BugReportDialog({
    super.key,
    required this.dataDirectory,
    required this.service,
    this.accountController,
    this.screenshotService,
    this.initialScreenshotPath,
  });

  final Directory dataDirectory;
  final BugReportService service;
  final AccountController? accountController;
  final AppScreenshotService? screenshotService;
  final String? initialScreenshotPath;

  @override
  State<BugReportDialog> createState() => _BugReportDialogState();
}

class _BugReportDialogState extends State<BugReportDialog> {
  static const String _tag = 'BugReport';

  late final TextEditingController _descriptionController;
  String? _screenshotPath;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _descriptionController = TextEditingController();
    final initial = widget.initialScreenshotPath?.trim() ?? '';
    _screenshotPath = initial.isEmpty ? null : initial;
  }

  @override
  void dispose() {
    _descriptionController.dispose();
    super.dispose();
  }

  bool get _canSubmit =>
      !_submitting && _descriptionController.text.trim().isNotEmpty;

  Future<void> _captureAgain() async {
    final service = widget.screenshotService ?? AppScreenshotService.instance;
    try {
      final result = await service.capture(dataDirectory: widget.dataDirectory);
      final raw = result['path'];
      if (!mounted) {
        return;
      }
      if (raw is String && raw.trim().isNotEmpty) {
        setState(() => _screenshotPath = raw.trim());
      } else {
        context.showAppError('截屏失败，请重试');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '重新截屏失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('截屏失败：$error');
      }
    }
  }

  Future<void> _pickImage() async {
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.image);
      final file = result?.files.isNotEmpty == true
          ? result!.files.first
          : null;
      final path = file?.path?.trim() ?? '';
      if (path.isEmpty || !mounted) {
        return;
      }
      final ext = p.extension(path).toLowerCase();
      if (ext != '.png' && ext != '.jpg' && ext != '.jpeg') {
        context.showAppError('截图仅支持 PNG 或 JPEG 格式');
        return;
      }
      setState(() => _screenshotPath = path);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '选择截图失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('选择图片失败：$error');
      }
    }
  }

  Future<void> _submit() async {
    if (_submitting) {
      return;
    }
    final description = _descriptionController.text.trim();
    if (description.isEmpty) {
      return;
    }
    setState(() => _submitting = true);
    try {
      final account = widget.accountController;
      String? accessToken;
      ChatCredentials? terminalCredentials;
      if (account != null && account.signedIn) {
        accessToken = await account.service.ensureAccess();
      }
      if ((accessToken == null || accessToken.trim().isEmpty) &&
          account != null) {
        terminalCredentials = account.terminal;
      }
      if (accessToken == null &&
          (terminalCredentials == null ||
              terminalCredentials.terminalId.trim().isEmpty ||
              terminalCredentials.token.trim().isEmpty)) {
        if (mounted) {
          context.showAppError('请先登录账号后再提交报障');
        }
        return;
      }
      final receipt = await widget.service.submit(
        accessToken: accessToken,
        terminalCredentials: terminalCredentials,
        description: description,
        screenshotPath: _screenshotPath,
      );
      if (!mounted) {
        return;
      }
      context.showAppMessage('报障已提交：${receipt.id}');
      Navigator.of(context).pop();
    } on BugReportException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        _tag,
        '提交报障失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('提交报障失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.report_problem_outlined, size: 20, color: scheme.primary),
          const AppGap.sm(),
          Expanded(
            child: Text('一键报障', style: AppTextStyles.sectionTitle(scheme)),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '请描述遇到的问题。提交时会自动附带当前窗口截图、脱敏后的运行日志与诊断信息。',
                style: AppTextStyles.bodyMuted(scheme),
              ),
              const AppGap.md(),
              TextField(
                controller: _descriptionController,
                enabled: !_submitting,
                minLines: 4,
                maxLines: 8,
                maxLength: BugReportService.maxDescriptionLength,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  hintText: '例如：打开某个页面后卡住、按钮点击没有反应…',
                  border: OutlineInputBorder(),
                ),
              ),
              const AppGap.sm(),
              Text('当前窗口截图（可选）', style: AppTextStyles.label(scheme)),
              const AppGap.sm(),
              _buildScreenshotArea(scheme),
              const AppGap.md(),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  AppBusyButton(
                    label: '重新截屏',
                    icon: Icons.photo_camera_outlined,
                    busyLabel: '截屏中…',
                    enabled: !_submitting,
                    onPressed: _captureAgain,
                  ),
                  AppBusyButton(
                    label: '选择图片',
                    icon: Icons.image_outlined,
                    busyLabel: '打开中…',
                    enabled: !_submitting,
                    onPressed: _pickImage,
                  ),
                  if (_screenshotPath != null)
                    TextButton.icon(
                      onPressed: _submitting
                          ? null
                          : () => setState(() => _screenshotPath = null),
                      icon: const Icon(Icons.close_rounded, size: 16),
                      label: const Text('移除截图'),
                    ),
                ],
              ),
              const AppGap.md(),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.privacy_tip_outlined,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                  const AppGap.sm(),
                  Expanded(
                    child: Text(
                      '截图会包含当前窗口内容，请确认画面中不含密码、密钥等敏感信息；日志与诊断会在上传前脱敏。',
                      style: AppTextStyles.small(scheme),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        AppBusyButton(
          label: '提交报障',
          busyLabel: '提交中…',
          variant: AppButtonVariant.primary,
          enabled: _canSubmit,
          busy: _submitting,
          onPressed: _submit,
        ),
      ],
    );
  }

  Widget _buildScreenshotArea(ColorScheme scheme) {
    final path = _screenshotPath;
    if (path == null || path.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(AppSpacing.lg),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(AppRadii.md),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Text('未附带截图', style: AppTextStyles.small(scheme)),
      );
    }
    return Container(
      constraints: const BoxConstraints(maxHeight: 200),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.file(
        File(path),
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Text('截图预览加载失败', style: AppTextStyles.small(scheme)),
        ),
      ),
    );
  }
}
