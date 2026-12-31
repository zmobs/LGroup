import 'package:flutter/material.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart' show RunOn;

import '../../../../core/app_feedback.dart';
import '../../../../core/app_logger.dart';
import '../../../../core/design_tokens.dart';
import '../../../../core/formatters.dart';
import '../../../../core/internal_reminder_api.dart';
import '../../../../core/reminder_relative_time.dart';
import '../../../../models/diary_reminder.dart';
import '../../application/reminder_service.dart';
import '../../domain/attention_rule.dart';
import '../../domain/reminder_delivery_mapping.dart';

/// 打开单条信息的编辑器：新建或编辑一条信息，「定时提醒」只是可选能力。
///
/// - 新建时默认是普通信息（投递即进入待确认）；打开「定时提醒」后才排期。
/// - 编辑时按条目本身决定：通知类只编辑内容/正文，定时类可调提醒参数。
Future<void> showInfoEditor(
  BuildContext context, {
  required ReminderService service,
  DiaryReminder? reminder,
  DateTime? date,
  String pageId = '',
  bool initialReminderEnabled = false,
  DateTime Function()? now,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => InfoEditorDialog(
      service: service,
      reminder: reminder,
      date: date,
      pageId: pageId,
      initialReminderEnabled: initialReminderEnabled,
      now: now,
    ),
  );
}

class InfoEditorDialog extends StatefulWidget {
  const InfoEditorDialog({
    super.key,
    required this.service,
    this.reminder,
    this.date,
    this.pageId = '',
    this.initialReminderEnabled = false,
    this.now,
  });

  final ReminderService service;

  /// 为空表示新建。
  final DiaryReminder? reminder;
  final DateTime? date;

  /// 非空表示从某一篇日记页发起，新建的提醒必须绑定到这一页。
  final String pageId;
  final bool initialReminderEnabled;
  final DateTime Function()? now;

  @override
  State<InfoEditorDialog> createState() => _InfoEditorDialogState();
}

class _InfoEditorDialogState extends State<InfoEditorDialog> {
  final TextEditingController _messageController = TextEditingController();
  final TextEditingController _bodyController = TextEditingController();
  final TextEditingController _relativeController = TextEditingController();

  static const List<String> _relativePresets = <String>[
    '5 分钟后',
    '10 分钟后',
    '2 天后',
  ];

  String? _relativeText;
  DateTime? _relativePreview;
  String? _relativeError;
  bool get _useRelative => _relativeText != null;

  DateTime get _now => (widget.now ?? DateTime.now)();

  TimeOfDay _time = const TimeOfDay(hour: 20, minute: 0);
  DateTime? _date;
  bool _reminderEnabled = false;
  bool _remindDaily = false;
  bool _runOnAll = false;
  AttentionDeliveryKind? _deliveryChoice;
  bool _busy = false;
  String? _error;

  DiaryReminder? get _original => widget.reminder;
  bool get _isEditing => _original != null;
  bool get _canRemind => _original == null || !_original!.isNotice;
  bool get _boundToPage => widget.pageId.trim().isNotEmpty;
  DateTime get _formDate => _date ?? widget.date ?? _now;

  @override
  void initState() {
    super.initState();
    final original = _original;
    if (original == null) {
      _reminderEnabled = widget.initialReminderEnabled || _boundToPage;
      return;
    }
    _messageController.text = original.message;
    _bodyController.text = original.body;
    _reminderEnabled = !original.isNotice;
    _time = TimeOfDay(
      hour: original.scheduledAt.hour,
      minute: original.scheduledAt.minute,
    );
    _date = DateTime(
      original.scheduledAt.year,
      original.scheduledAt.month,
      original.scheduledAt.day,
    );
    _remindDaily = original.remindDaily;
    _runOnAll = original.runOn?.isAll ?? false;
    _deliveryChoice = attentionDeliveryOf(original.delivery);
  }

  @override
  void dispose() {
    _messageController.dispose();
    _bodyController.dispose();
    _relativeController.dispose();
    super.dispose();
  }

  void _clearRelative({bool clearController = true}) {
    _relativeText = null;
    _relativePreview = null;
    _relativeError = null;
    if (clearController) {
      _relativeController.clear();
    }
  }

  void _applyRelative(String value) {
    final expression = value.trim();
    if (expression.isEmpty) {
      _clearRelative(clearController: false);
      return;
    }
    setState(() {
      _relativeText = expression;
      _relativeError = null;
      try {
        final target = resolveReminderRelativeTime(expression, _now);
        _relativePreview = target;
        _date = DateTime(target.year, target.month, target.day);
        _time = TimeOfDay.fromDateTime(target);
      } on ReminderRelativeTimeException catch (error) {
        _relativePreview = null;
        _relativeError = error.reason;
      }
    });
  }

  void _applyRelativePreset(String preset) {
    _relativeController.text = preset;
    _applyRelative(preset);
  }

  Future<void> _pickDate() async {
    final now = _now;
    final picked = await showDatePicker(
      context: context,
      initialDate: _formDate,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 5),
      helpText: '选择提醒日期',
    );
    if (picked != null && mounted) {
      setState(() {
        _date = picked;
        _clearRelative();
      });
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _time,
      helpText: '选择提醒时刻',
    );
    if (picked != null && mounted) {
      setState(() {
        _time = picked;
        _clearRelative();
      });
    }
  }

  bool _runOnBoundElsewhere() {
    final scope = _original?.runOn;
    if (scope == null || scope.isAll) {
      return false;
    }
    final local = widget.service.deviceId?.trim() ?? '';
    if (local.isEmpty) {
      return true;
    }
    return !scope.matches(local);
  }

  RunOn? _resolveRunOn() {
    final localDevice = widget.service.deviceId?.trim() ?? '';
    final initialRunOn = _original?.runOn;
    final initialAll = initialRunOn?.isAll ?? false;
    if (_runOnAll) {
      return const RunOn.all();
    }
    if (initialAll) {
      return localDevice.isEmpty ? null : RunOn.one(localDevice);
    }
    return initialRunOn;
  }

  DateTime? _resolveScheduledAt() {
    if (_useRelative) {
      try {
        return resolveReminderRelativeTime(_relativeText!, _now);
      } on ReminderRelativeTimeException catch (error) {
        setState(() => _error = error.reason);
        return null;
      }
    }
    final date = _formDate;
    return DateTime(date.year, date.month, date.day, _time.hour, _time.minute);
  }

  static bool _sameMinute(DateTime a, DateTime b) {
    return a.year == b.year &&
        a.month == b.month &&
        a.day == b.day &&
        a.hour == b.hour &&
        a.minute == b.minute;
  }

  Future<void> _submit() async {
    final message = _messageController.text.trim();
    if (message.isEmpty) {
      setState(() => _error = '请填写信息内容');
      return;
    }
    final body = _bodyController.text.trim();
    final original = _original;
    final remind = _canRemind && _reminderEnabled;

    DateTime? scheduledAt;
    if (remind) {
      scheduledAt = _resolveScheduledAt();
      if (scheduledAt == null) {
        return;
      }
      final timeChanged =
          original == null || !_sameMinute(original.scheduledAt, scheduledAt);
      if (timeChanged && !scheduledAt.isAfter(_now)) {
        setState(() => _error = '提醒时间需要晚于当前时间');
        return;
      }
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (original != null) {
        final delivery = reminderDeliveryOf(_deliveryChoice);
        final updated = await widget.service.updateReminder(
          original.id,
          scheduledAt: remind ? scheduledAt! : original.scheduledAt,
          message: message,
          body: body,
          remindDaily: remind ? _remindDaily : original.remindDaily,
          runOn: remind ? _resolveRunOn() : null,
          delivery: remind ? delivery : original.delivery,
          clearDelivery: remind && delivery == null,
        );
        if (updated == null) {
          if (mounted) {
            setState(() => _error = '这条信息已不存在');
          }
          return;
        }
        if (!mounted) {
          return;
        }
        Navigator.of(context).pop();
        showGlobalAppMessage('已保存信息');
        return;
      }

      if (remind) {
        await widget.service.addReminder(
          scheduledAt: scheduledAt!,
          message: message,
          body: body,
          pageId: widget.pageId,
          remindDaily: _remindDaily,
          runOn: _resolveRunOn(),
          delivery: reminderDeliveryOf(_deliveryChoice),
        );
        if (!mounted) {
          return;
        }
        Navigator.of(context).pop();
        showGlobalAppMessage(_boundToPage ? '已添加提醒' : '已添加信息');
        return;
      }

      final posted = await widget.service.postNotice(
        InternalReminderNotice(title: message, body: body, source: 'manual'),
      );
      if (!mounted) {
        return;
      }
      if (!posted) {
        setState(() => _error = '添加信息失败，请重试');
        return;
      }
      Navigator.of(context).pop();
      showGlobalAppMessage('已添加信息');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '${_isEditing ? '保存' : '添加'}信息失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = '${_isEditing ? '保存' : '添加'}信息失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final width = (size.width - 80).clamp(320.0, 560.0).toDouble();
    final height = (size.height - 80).clamp(380.0, 680.0).toDouble();
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg + 4),
      ),
      child: SizedBox(
        width: width,
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(scheme),
            Divider(
              height: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  AppSpacing.lg,
                  AppSpacing.xl,
                  AppSpacing.sm,
                ),
                child: _buildFields(scheme),
              ),
            ),
            Divider(
              height: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
            _buildActions(scheme),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 12, 12),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadii.md),
            ),
            alignment: Alignment.center,
            child: Icon(
              _isEditing ? Icons.edit_rounded : Icons.add_rounded,
              size: 20,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _isEditing ? '编辑信息' : (_boundToPage ? '新建提醒' : '新建信息'),
                  style: TextStyle(
                    fontSize: AppTextSizes.titleLarge,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _boundToPage
                      ? '提醒会绑定在当前日记页下，一页可以添加多条。'
                      : '提醒是信息的可选能力：需要时打开「定时提醒」，否则作为普通信息直接待确认。',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Tooltip(
            message: '关闭',
            child: IconButton(
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close_rounded, size: 20),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFields(ColorScheme scheme) {
    final original = _original;
    final showCapacity = _canRemind;
    final reminderOn = _canRemind && _reminderEnabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (original != null) ...[
          Row(
            children: [
              Icon(
                Icons.send_outlined,
                size: 15,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  '来自 ${original.source}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        TextField(
          controller: _messageController,
          maxLength: 80,
          enabled: !_busy,
          decoration: InputDecoration(
            labelText: _boundToPage ? '提醒内容' : '信息内容',
            hintText: '例如：写今天的日记',
            isDense: true,
            border: OutlineInputBorder(),
            counterText: '',
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        TextField(
          controller: _bodyController,
          enabled: !_busy,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(
            labelText: '正文（可选）',
            hintText: '补充说明或链接内容',
            isDense: true,
            border: OutlineInputBorder(),
          ),
        ),
        if (showCapacity) ...[
          const SizedBox(height: AppSpacing.md),
          Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.35),
          ),
          if (original == null && !_boundToPage)
            SwitchListTile(
              value: _reminderEnabled,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _reminderEnabled = value),
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: EdgeInsets.zero,
              title: const Text('定时提醒'),
              subtitle: Text(
                _reminderEnabled ? '到点后在「待确认」里提醒你。' : '关闭时作为普通信息直接进入「待确认」。',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(
                top: AppSpacing.sm,
                bottom: AppSpacing.xs,
              ),
              child: Row(
                children: [
                  Icon(Icons.alarm_rounded, size: 16, color: scheme.primary),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    '定时提醒',
                    style: TextStyle(
                      fontSize: AppTextSizes.bodyLarge,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          if (reminderOn) ...[
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _pickDate,
                    icon: const Icon(Icons.calendar_today_outlined, size: 16),
                    label: Text(formatDateKey(_formDate)),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 38),
                      alignment: Alignment.centerLeft,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _pickTime,
                    icon: const Icon(Icons.schedule_rounded, size: 17),
                    label: Text(
                      '${twoDigits(_time.hour)}:${twoDigits(_time.minute)}',
                    ),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 38),
                      alignment: Alignment.centerLeft,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Text(
                  '相对时间',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const Spacer(),
                if (_useRelative)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() => _clearRelative()),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                      ),
                      minimumSize: const Size(0, 30),
                    ),
                    child: const Text('清除'),
                  ),
              ],
            ),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: [
                for (final preset in _relativePresets)
                  _RelativePresetChip(
                    label: preset,
                    selected: _relativeText == preset,
                    enabled: !_busy,
                    onTap: () => _applyRelativePreset(preset),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            TextField(
              controller: _relativeController,
              enabled: !_busy,
              decoration: InputDecoration(
                labelText: '自定义相对时间',
                hintText: '例如：十分钟后、1 小时 30 分钟后',
                isDense: true,
                border: const OutlineInputBorder(),
                errorText: _relativeError,
              ),
              onChanged: _applyRelative,
            ),
            if (_relativePreview != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Row(
                children: [
                  Icon(
                    Icons.schedule_rounded,
                    size: 13,
                    color: scheme.tertiary,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      '将在 ${formatDateTime(_relativePreview!)} 提醒（$_relativeText）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.tertiary,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            if (_runOnBoundElsewhere()) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs,
                ),
                decoration: BoxDecoration(
                  color: scheme.tertiary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(AppRadii.md),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: scheme.tertiary,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Text(
                        '这条提醒绑定在另一台设备，本机不会触发；保存保持不变，'
                        '打开下方开关可让所有设备都提醒。',
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
            ],
            SwitchListTile(
              value: _runOnAll,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _runOnAll = value),
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: EdgeInsets.zero,
              title: Text(
                '所有设备都提醒',
                style: TextStyle(fontSize: AppTextSizes.body),
              ),
              subtitle: _runOnAll
                  ? Text(
                      '账号下每台在线设备都会到点提醒；靠状态同步去重，仍可能重复弹一次。',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    )
                  : null,
            ),
            const SizedBox(height: AppSpacing.xs),
            InputDecorator(
              decoration: const InputDecoration(
                labelText: '提醒方式',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<AttentionDeliveryKind?>(
                  value: _deliveryChoice,
                  isDense: true,
                  isExpanded: true,
                  items: <DropdownMenuItem<AttentionDeliveryKind?>>[
                    const DropdownMenuItem<AttentionDeliveryKind?>(
                      value: null,
                      child: Text('跟随默认'),
                    ),
                    for (final kind in AttentionDeliveryKind.values)
                      DropdownMenuItem<AttentionDeliveryKind?>(
                        value: kind,
                        child: Text(kind.label),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _deliveryChoice = value),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            CheckboxListTile(
              value: _remindDaily,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _remindDaily = value ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: EdgeInsets.zero,
              title: Row(
                children: [
                  Expanded(
                    child: Text(
                      '未到提醒日期前，每天提前提醒一次',
                      style: TextStyle(fontSize: AppTextSizes.body),
                    ),
                  ),
                  Tooltip(
                    message: '每天在设定时刻提前提醒；到指定日期当天按原时间提醒',
                    child: Icon(
                      Icons.info_outline_rounded,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildActions(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.sm,
        AppSpacing.xl,
        AppSpacing.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_error != null) ...[
            Text(
              _error!,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: scheme.error,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 40),
                  ),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                flex: 2,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _submit,
                  icon: Icon(
                    _isEditing ? Icons.save_outlined : Icons.add_rounded,
                    size: 18,
                  ),
                  label: Text(
                    _isEditing ? '保存修改' : (_boundToPage ? '添加提醒' : '添加信息'),
                  ),
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RelativePresetChip extends StatelessWidget {
  const _RelativePresetChip({
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = selected ? scheme.tertiary : scheme.onSurfaceVariant;
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(AppRadii.md),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        decoration: BoxDecoration(
          color: selected
              ? scheme.tertiary.withValues(alpha: 0.14)
              : scheme.surfaceContainerHighest.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(AppRadii.md),
          border: Border.all(
            color: selected
                ? scheme.tertiary.withValues(alpha: 0.45)
                : scheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ),
    );
  }
}
