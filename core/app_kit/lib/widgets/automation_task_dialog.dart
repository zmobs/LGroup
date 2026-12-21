import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import '../services/automation/script_validator.dart';
import 'automation_task_form.dart';

/// 脚本语法检查回调；真实实现走 [validateAutomationScript]。
typedef AutomationScriptCheck = Future<ScriptValidationResult> Function(
  String script,
);

/// 新建/编辑一条计划任务。
Future<AutomationTask?> showAutomationTaskDialog(
  BuildContext context, {
  AutomationTask? initial,
  AutomationScriptCheck? scriptCheck,
}) {
  return showDialog<AutomationTask>(
    context: context,
    barrierDismissible: false,
    builder: (_) =>
        _AutomationTaskDialog(initial: initial, scriptCheck: scriptCheck),
  );
}

class _AutomationTaskDialog extends StatefulWidget {
  const _AutomationTaskDialog({this.initial, this.scriptCheck});

  final AutomationTask? initial;

  /// 测试注入；正式运行时走 [validateAutomationScript]。
  final AutomationScriptCheck? scriptCheck;

  @override
  State<_AutomationTaskDialog> createState() => _AutomationTaskDialogState();
}

class _AutomationTaskDialogState extends State<_AutomationTaskDialog> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _intervalController;
  late final TextEditingController _timesController;
  late final TextEditingController _hostsController;
  late final TextEditingController _scriptController;
  late final AutomationScriptCheck _scriptCheck =
      widget.scriptCheck ?? validateAutomationScript;
  late String _kind;
  late Set<int> _weekdays;
  late bool _notify;
  late bool _diaryAccess;
  late bool _taskAccess;
  late bool _appsAccess;
  late bool _enabled;
  bool _saving = false;
  String? _scriptError;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _nameController = TextEditingController(text: initial?.name ?? '');
    _hostsController = TextEditingController(
      text: initial == null ? '' : initial.httpHosts.join(', '),
    );
    _scriptController = TextEditingController(text: initial?.script ?? '');
    final trigger = initial?.trigger;
    if (trigger is DailyTimesTrigger) {
      _kind = 'daily';
      _timesController = TextEditingController(text: trigger.times.join(', '));
      _weekdays = {...trigger.weekdays};
      _intervalController = TextEditingController();
    } else {
      _kind = 'interval';
      _intervalController = TextEditingController(
        text: '${initial?.interval.inMinutes ?? 30}',
      );
      _timesController = TextEditingController();
      _weekdays = <int>{};
    }
    _notify = initial?.notify ?? false;
    _diaryAccess =
        initial?.capabilities.contains(TaskCapability.diary) ?? false;
    _taskAccess = initial?.capabilities.contains(TaskCapability.tasks) ?? false;
    _appsAccess = initial?.capabilities.contains(TaskCapability.apps) ?? false;
    _enabled = initial?.enabled ?? true;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _intervalController.dispose();
    _timesController.dispose();
    _hostsController.dispose();
    _scriptController.dispose();
    super.dispose();
  }

  Set<String> get _hosts {
    return _hostsController.text
        .split(RegExp(r'[\s,，]+'))
        .map((value) => value.trim().toLowerCase())
        .where((value) => value.isNotEmpty)
        .toSet();
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    setState(() {
      _saving = true;
      _scriptError = null;
    });

    ScriptValidationResult validation;
    try {
      validation = await _scriptCheck(_scriptController.text);
    } catch (error) {
      validation = ScriptValidationResult.invalid('检查脚本失败：$error');
    }
    if (!mounted) {
      return;
    }
    if (!validation.isValid) {
      setState(() {
        _saving = false;
        _scriptError = validation.error;
      });
      return;
    }

    final AutomationTrigger trigger;
    if (_kind == 'daily') {
      trigger = DailyTimesTrigger(
        times: _timesController.text.split(RegExp(r'[\s,，;；]+')),
        weekdays: _weekdays,
      );
    } else {
      trigger = IntervalTrigger(
        Duration(minutes: int.parse(_intervalController.text.trim())),
      );
    }
    final task = AutomationTask(
      id:
          widget.initial?.id ??
          'automation_${DateTime.now().microsecondsSinceEpoch}',
      name: _nameController.text.trim(),
      script: _scriptController.text,
      httpHosts: _hosts,
      trigger: trigger,
      capabilities: <TaskCapability>{
        TaskCapability.http,
        TaskCapability.storage,
        if (_notify) TaskCapability.notify,
        if (_diaryAccess) TaskCapability.diary,
        if (_taskAccess) TaskCapability.tasks,
        if (_appsAccess) TaskCapability.apps,
      },
      enabled: _enabled,
    );
    Navigator.of(context).pop(task);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final editing = widget.initial != null;
    final width = math.max(
      320.0,
      math.min(760.0, MediaQuery.sizeOf(context).width - 120),
    );
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            editing ? Icons.edit_note_rounded : Icons.add_task_rounded,
            size: 20,
            color: scheme.primary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(editing ? '编辑计划任务' : '新建计划任务'),
        ],
      ),
      content: SizedBox(
        width: width,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: '名称',
                    hintText: '例如：检测库存',
                    prefixIcon: Icon(Icons.label_outline_rounded),
                    isDense: true,
                  ),
                  validator: (value) {
                    final text = value?.trim() ?? '';
                    if (text.isEmpty) {
                      return '请填写任务名称';
                    }
                    if (text.length > 80) {
                      return '名称最多 80 个字符';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: AppSpacing.md),
                AutomationTaskTriggerFields(
                  kind: _kind,
                  intervalController: _intervalController,
                  timesController: _timesController,
                  weekdays: _weekdays,
                  onKindChanged: (value) => setState(() => _kind = value),
                  onWeekdayToggled: (day, selected) => setState(() {
                    if (selected) {
                      _weekdays.add(day);
                    } else {
                      _weekdays.remove(day);
                    }
                  }),
                ),
                const SizedBox(height: AppSpacing.md),
                AutomationTaskPermissionFields(
                  notify: _notify,
                  diaryAccess: _diaryAccess,
                  taskAccess: _taskAccess,
                  appsAccess: _appsAccess,
                  onNotifyChanged: (value) => setState(() => _notify = value),
                  onDiaryChanged: (value) =>
                      setState(() => _diaryAccess = value),
                  onTasksChanged: (value) =>
                      setState(() => _taskAccess = value),
                  onAppsChanged: (value) => setState(() => _appsAccess = value),
                ),
                const SizedBox(height: AppSpacing.md),
                TextFormField(
                  controller: _hostsController,
                  decoration: const InputDecoration(
                    labelText: '允许访问的主机',
                    hintText: 'example.com, *.example.com',
                    prefixIcon: Icon(Icons.public_rounded),
                    helperText: '逗号或空格分隔；留空表示脚本不能联网',
                    isDense: true,
                  ),
                  validator: (value) {
                    for (final host in _hosts) {
                      if (host.contains('://') ||
                          host.contains('/') ||
                          host.contains(':')) {
                        return '只填主机名，不要带协议、路径或端口';
                      }
                    }
                    return null;
                  },
                ),
                const SizedBox(height: AppSpacing.md),
                AutomationTaskScriptField(
                  controller: _scriptController,
                  errorText: _scriptError,
                  onChanged: (_) {
                    if (_scriptError != null) {
                      setState(() => _scriptError = null);
                    }
                  },
                ),
                const SizedBox(height: AppSpacing.sm),
                SwitchListTile(
                  value: _enabled,
                  onChanged: (value) => setState(() => _enabled = value),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('启用'),
                  subtitle: const Text('关闭后保留任务，但调度器不再触发'),
                ),
                const SizedBox(height: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHigh.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.shield_outlined,
                        size: 17,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          '脚本运行在隔离的 QuickJS 环境里，只能使用上方授权的主机和能力；'
                          '保存前请确认脚本内容，尤其是会修改数据或发送通知的部分。',
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            height: 1.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(
            _saving
                ? '检查中…'
                : editing
                ? '保存'
                : '创建',
          ),
        ),
      ],
    );
  }
}
