import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lgroup_vision_core/lgroup_vision_core.dart';

import '../../../../core/app_confirm.dart';
import '../../../../core/app_logger.dart';
import '../../../../core/design_tokens.dart';
import '../../../../widgets/app_form_dialog.dart';
import '../application/custom_vision_point_executor.dart';
import '../application/custom_vision_point_service.dart';
import '../domain/custom_vision_point.dart';

Future<void> showCustomVisionPointDialog(
  BuildContext context, {
  CustomVisionPointService? service,
  CustomVisionPoint? existing,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => CustomVisionPointDialog(
      service: service ?? CustomVisionPointService.instance,
      existing: existing,
    ),
  );
}

/// 自定义观测点创建/编辑弹窗：自然语言描述 → LLM 生成 → 试运行 → 保存。
class CustomVisionPointDialog extends StatefulWidget {
  const CustomVisionPointDialog({
    super.key,
    required this.service,
    this.existing,
  });

  final CustomVisionPointService service;
  final CustomVisionPoint? existing;

  @override
  State<CustomVisionPointDialog> createState() =>
      _CustomVisionPointDialogState();
}

class _CustomVisionPointDialogState extends State<CustomVisionPointDialog> {
  late final TextEditingController _promptController;
  late final TextEditingController _titleController;
  late final TextEditingController _scriptController;

  CustomVisionDraft? _draft;
  ObservationSnapshot? _preview;
  String? _error;
  bool _generating = false;
  bool _previewing = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _promptController = TextEditingController(text: existing?.prompt ?? '');
    _titleController = TextEditingController(text: existing?.title ?? '');
    _scriptController = TextEditingController(text: existing?.script ?? '');
    if (existing != null) {
      _draft = CustomVisionDraft(point: existing);
    }
  }

  @override
  void dispose() {
    _promptController.dispose();
    _titleController.dispose();
    _scriptController.dispose();
    super.dispose();
  }

  CustomVisionPoint? _currentPoint() {
    final draft = _draft;
    if (draft == null) {
      return null;
    }
    final title = _titleController.text.trim();
    final script = _scriptController.text.trim();
    return draft.point.copyWith(
      title: title.isEmpty ? draft.point.title : title,
      script: script.isEmpty ? draft.point.script : script,
    );
  }

  Future<void> _generate() async {
    if (_generating) {
      return;
    }
    setState(() {
      _generating = true;
      _error = null;
      _preview = null;
    });
    try {
      final draft = await widget.service.generate(
        _promptController.text,
        existingId: widget.existing?.id,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _draft = draft;
        _titleController.text = draft.point.title;
        _scriptController.text = draft.point.script;
      });
    } on CustomVisionException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      AppLogger.instance.warn('Vision', '生成自定义观测点失败', error: error);
      if (mounted) {
        setState(() => _error = '生成失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _generating = false);
      }
    }
  }

  Future<void> _runPreview() async {
    final point = _currentPoint();
    if (_previewing || point == null) {
      return;
    }
    setState(() {
      _previewing = true;
      _error = null;
      _preview = null;
    });
    try {
      final snapshot = await widget.service.preview(point);
      if (mounted) {
        setState(() => _preview = snapshot);
      }
    } on CustomVisionException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      AppLogger.instance.warn('Vision', '试运行自定义观测点失败', error: error);
      if (mounted) {
        setState(() => _error = '试运行失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _previewing = false);
      }
    }
  }

  Future<void> _save() async {
    final point = _currentPoint();
    if (_saving || point == null) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.service.savePoint(point);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } on CustomVisionException catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.message;
        });
      }
    } catch (error) {
      AppLogger.instance.warn('Vision', '保存自定义观测点失败', error: error);
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '保存失败：$error';
        });
      }
    }
  }

  Future<void> _delete() async {
    final existing = widget.existing;
    if (existing == null || _saving) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '删除观测点？',
      message: '将删除「${existing.title}」及其采集脚本，已缓存的数据保留在磁盘上。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await widget.service.deletePoint(existing.id);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } catch (error) {
      AppLogger.instance.warn('Vision', '删除自定义观测点失败', error: error);
      if (mounted) {
        setState(() => _error = '删除失败：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final busy = _generating || _previewing || _saving;
    final draft = _draft;
    final existing = widget.existing;

    return AppFormDialog(
      title: existing == null ? '新建自定义观测点' : '编辑自定义观测点',
      width: 560,
      confirmLabel: '保存',
      busy: busy,
      confirmEnabled: draft != null,
      onConfirm: _save,
      leadingActions: [
        if (existing != null)
          TextButton.icon(
            onPressed: busy ? null : _delete,
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            label: const Text('删除'),
            style: TextButton.styleFrom(foregroundColor: scheme.error),
          ),
      ],
      secondaryActions: [
        OutlinedButton(
          onPressed: busy || draft == null ? null : _runPreview,
          child: Text(_previewing ? '试运行中…' : '试运行'),
        ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 520),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '用一句话说明要采集什么（例如「每天早上看某个接口返回的余额」），'
                '模型会生成指标、周期与采集脚本；先试运行确认能取到数据再保存。',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _promptController,
                minLines: 3,
                maxLines: 5,
                enabled: !busy,
                decoration: const InputDecoration(
                  labelText: '想采集的数据',
                  hintText: '例如：采集 https://api.example.com/status 返回的剩余额度与状态',
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  onPressed: busy ? null : _generate,
                  icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                  label: Text(_generating ? '生成中…' : '生成观测点'),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  _error!,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.error,
                  ),
                ),
              ],
              if (draft != null) ...[
                const SizedBox(height: AppSpacing.md),
                TextField(
                  controller: _titleController,
                  enabled: !busy,
                  decoration: const InputDecoration(labelText: '名称'),
                ),
                const SizedBox(height: AppSpacing.sm),
                _SummaryLine(
                  label: '周期',
                  value: _intervalLabel(draft.point.schedule.interval),
                ),
                _SummaryLine(
                  label: '允许主机',
                  value: draft.point.allowedHosts.join('、'),
                ),
                _SummaryLine(
                  label: '指标',
                  value: draft.point.metrics
                      .map((metric) => '${metric.label}(${metric.id})')
                      .join('、'),
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: _scriptController,
                  enabled: !busy,
                  minLines: 6,
                  maxLines: 12,
                  style: const TextStyle(
                    fontSize: AppTextSizes.small,
                    fontFamily: 'Consolas',
                  ),
                  decoration: const InputDecoration(
                    labelText: '采集脚本（可手动微调）',
                    alignLabelWithHint: true,
                  ),
                ),
                if (_preview != null) ...[
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    '试运行结果',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  for (final metric in draft.point.metrics)
                    _SummaryLine(
                      label: metric.label,
                      value: _formatSample(
                        metric,
                        _preview!.metrics[metric.id],
                      ),
                    ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  static String _intervalLabel(Duration? interval) {
    final value = interval ?? const Duration(minutes: 5);
    if (value.inSeconds < 60) {
      return '每 ${value.inSeconds} 秒';
    }
    if (value.inMinutes < 60) {
      return '每 ${value.inMinutes} 分钟';
    }
    return '每 ${value.inHours} 小时';
  }

  static String _formatSample(MetricDescriptor metric, MetricSample? sample) {
    if (sample == null) {
      return '未返回';
    }
    return metric.format(sample);
  }
}

class _SummaryLine extends StatelessWidget {
  const _SummaryLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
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
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
