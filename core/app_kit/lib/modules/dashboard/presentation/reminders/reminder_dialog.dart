import 'dart:async';
import 'dart:math' as math;

import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderDelivery, RunOn;
import 'package:flutter/material.dart';

import '../../../../core/formatters.dart';
import '../../../../core/reminder_relative_time.dart';
import '../../../../core/reminder_sources.dart';
import '../../../../models/diary_reminder.dart';
import '../../application/reminder_service.dart';
import '../../domain/attention_rule.dart';
import '../../domain/reminder_delivery_mapping.dart';
import '../../../../core/app_logger.dart';
import '../../../../core/design_tokens.dart';
import '../../../../widgets/empty_state.dart';

/// 管理指定日期的日记提醒：可新增、编辑、删除，并可开启每日提前提醒。
///
/// 布局是「上列表、下固定表单」：列表单独滚动，表单始终可见，避免 460px
/// 弹窗里列表和表单共用一个滚动区造成的拥挤。
///
/// 传入 [initialEditReminderId] 时，打开后直接进入该提醒的编辑态，供
/// 「全部提醒」列表点击某条提醒时跳转到对应表单。
class ReminderDialog extends StatefulWidget {
  const ReminderDialog({
    super.key,
    required this.service,
    required this.date,
    this.initialEditReminderId,
    this.now,
  });

  final ReminderService service;
  final DateTime date;
  final String? initialEditReminderId;

  /// 注入当前时间，便于固定相对时间的预览与测试；默认取系统时间。
  final DateTime Function()? now;

  @override
  State<ReminderDialog> createState() => _ReminderDialogState();
}

class _ReminderDialogState extends State<ReminderDialog> {
  final TextEditingController _messageController = TextEditingController();
  final TextEditingController _relativeController = TextEditingController();

  /// 「5 分钟后」「2 天后」这类快捷输入；null 表示使用上面的日期/时间。
  String? _relativeText;
  DateTime? _relativePreview;
  String? _relativeError;
  bool get _useRelative => _relativeText != null;

  static const List<String> _relativePresets = <String>[
    '5 分钟后',
    '10 分钟后',
    '2 天后',
  ];

  DateTime get _now => (widget.now ?? DateTime.now)();

  TimeOfDay _time = const TimeOfDay(hour: 20, minute: 0);
  DateTime? _date;
  String? _editingId;
  DiaryReminder? _editingOriginal;
  bool _remindDaily = false;

  /// 触发范围：false = 只在本机提醒（默认），true = 账号下所有在线设备都提醒。
  bool _runOnAll = false;

  /// 单条投递方式；`follow` 表示跟随全局默认。
  _DeliveryChoice _deliveryChoice = _DeliveryChoice.follow;
  bool _busy = false;
  String? _error;
  String? _notice;

  DiaryReminderStats? _stats;
  int _metaLoadToken = 0;

  bool get _isEditing => _editingId != null;

  DateTime get _formDate => _date ?? widget.date;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_handleServiceChanged);
    // 从「全部提醒」跳进来时直接载入目标提醒，用户不必再点一次编辑。
    final initial = widget.initialEditReminderId == null
        ? null
        : widget.service.reminders
              .where((item) => item.id == widget.initialEditReminderId)
              .firstOrNull;
    if (initial != null) {
      _startEdit(initial);
    }
    unawaited(_loadMeta());
  }

  @override
  void dispose() {
    widget.service.removeListener(_handleServiceChanged);
    _messageController.dispose();
    _relativeController.dispose();
    super.dispose();
  }

  void _handleServiceChanged() {
    if (!mounted) {
      return;
    }
    setState(() {});
    unawaited(_loadMeta());
  }

  /// 切回「指定日期/时间」模式；手动改日期或时间时会调用。
  void _clearRelative({bool clearController = true}) {
    _relativeText = null;
    _relativePreview = null;
    _relativeError = null;
    if (clearController) {
      _relativeController.clear();
    }
  }

  /// 选中快捷时间或输入自定义相对时间，并把日期/时间字段同步成预览值。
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

  /// 提醒汇总统计来自数据库；失败不影响提醒本身的增删改。
  Future<void> _loadMeta() async {
    final token = ++_metaLoadToken;
    try {
      final stats = await widget.service.stats();
      if (!mounted || token != _metaLoadToken) {
        return;
      }
      setState(() {
        _stats = stats;
      });
    } catch (_) {
      // 统计读取失败不影响提醒本身的增删改。
    }
  }

  void _startEdit(DiaryReminder reminder) {
    setState(() {
      _editingId = reminder.id;
      _editingOriginal = reminder;
      _messageController.text = reminder.message;
      _time = TimeOfDay(
        hour: reminder.scheduledAt.hour,
        minute: reminder.scheduledAt.minute,
      );
      _date = DateTime(
        reminder.scheduledAt.year,
        reminder.scheduledAt.month,
        reminder.scheduledAt.day,
      );
      _remindDaily = reminder.remindDaily;
      _runOnAll = reminder.runOn?.isAll ?? false;
      _deliveryChoice = _choiceOf(reminder.delivery);
      _clearRelative();
      _error = null;
    });
  }

  void _resetForm({String? notice}) {
    setState(() {
      _editingId = null;
      _editingOriginal = null;
      _messageController.clear();
      _time = const TimeOfDay(hour: 20, minute: 0);
      _date = null;
      _remindDaily = false;
      _runOnAll = false;
      _deliveryChoice = _DeliveryChoice.follow;
      _clearRelative();
      _error = null;
      _notice = notice;
    });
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

  Future<void> _submit() async {
    final DateTime scheduledAt;
    if (_useRelative) {
      try {
        // 以提交时刻为基准重算，避免用户停留在表单里时相对时间被拉长。
        scheduledAt = resolveReminderRelativeTime(_relativeText!, _now);
      } on ReminderRelativeTimeException catch (error) {
        setState(() => _error = error.reason);
        return;
      }
    } else {
      final date = _formDate;
      scheduledAt = DateTime(
        date.year,
        date.month,
        date.day,
        _time.hour,
        _time.minute,
      );
    }
    final original = _editingOriginal;
    // 提醒精度到分钟；旧数据可能带秒，只要分钟相同就不算改时间，避免
    // 编辑文字时被「时间需要晚于当前时间」挡住。
    final timeChanged =
        original == null || !_sameMinute(original.scheduledAt, scheduledAt);
    if (timeChanged && !scheduledAt.isAfter(_now)) {
      setState(() => _error = '提醒时间需要晚于当前时间');
      return;
    }

    final targetDateKey = formatDateKey(scheduledAt);
    final movedTo = targetDateKey != formatDateKey(widget.date)
        ? targetDateKey
        : null;
    final localDevice = widget.service.deviceId?.trim() ?? '';
    final initialRunOn = _editingOriginal?.runOn;
    final initialAll = initialRunOn?.isAll ?? false;
    final RunOn? runOn;
    if (_runOnAll) {
      runOn = const RunOn.all();
    } else if (initialAll) {
      // 从「所有设备」切回仅本机：绑定到当前设备。
      runOn = localDevice.isEmpty ? null : RunOn.one(localDevice);
    } else {
      // 没动开关就保留原绑定（可能是另一台设备）；新建时为 null，由服务默认绑本机。
      runOn = initialRunOn;
    }
    final delivery = _deliveryOf(_deliveryChoice);
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      if (_isEditing) {
        final updated = await widget.service.updateReminder(
          _editingId!,
          scheduledAt: scheduledAt,
          message: _messageController.text,
          remindDaily: _remindDaily,
          runOn: runOn,
          delivery: delivery,
          clearDelivery: delivery == null,
        );
        if (!mounted) {
          return;
        }
        if (movedTo == null) {
          // 保存成功后停留在编辑态并同步最新值。如果像新增那样直接清空
          // 表单，「每天提醒一次」等勾选会跟着消失，容易误以为没保存上。
          setState(() {
            if (updated != null) {
              _editingOriginal = updated;
              _remindDaily = updated.remindDaily;
              _deliveryChoice = _choiceOf(updated.delivery);
            }
            _error = null;
            _notice = '已保存修改';
          });
        } else {
          _resetForm(notice: '提醒已移动到 $movedTo，可在对应日期查看');
        }
      } else {
        await widget.service.addReminder(
          scheduledAt: scheduledAt,
          message: _messageController.text,
          remindDaily: _remindDaily,
          runOn: runOn,
          delivery: delivery,
        );
        if (!mounted) {
          return;
        }
        _resetForm(
          notice: movedTo == null ? '已添加提醒' : '提醒已添加到 $movedTo，可在对应日期查看',
        );
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '${_isEditing ? '保存' : '添加'}提醒失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = '${_isEditing ? '保存' : '添加'}提醒失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  static bool _sameMinute(DateTime a, DateTime b) {
    return a.year == b.year &&
        a.month == b.month &&
        a.day == b.day &&
        a.hour == b.hour &&
        a.minute == b.minute;
  }

  Future<void> _remove(DiaryReminder reminder) async {
    try {
      await widget.service.removeReminder(reminder.id);
      if (mounted && _editingId == reminder.id) {
        _resetForm();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '删除提醒失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = '删除提醒失败：$error');
      }
    }
  }

  Future<void> _markDone(DiaryReminder reminder) async {
    try {
      await widget.service.markDone(reminder.id);
      if (!mounted) {
        return;
      }
      if (_editingId == reminder.id) {
        _resetForm(notice: '已标记为完成');
      } else {
        setState(() => _notice = '已标记为完成');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '标记提醒完成失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = '标记完成失败：$error');
      }
    }
  }

  /// 提前结束一条还未到点的提醒：立即标记为完成，不再触发后续通知。
  Future<void> _finishEarly(DiaryReminder reminder) async {
    try {
      await widget.service.markDone(reminder.id);
      if (!mounted) {
        return;
      }
      _resetForm(notice: '已提前结束提醒');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '提前结束提醒失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = '提前结束提醒失败：$error');
      }
    }
  }

  Future<void> _snooze(DiaryReminder reminder) async {
    final previousDate = reminder.dateKey;
    try {
      final updated = await widget.service.snooze(reminder.id);
      if (!mounted || updated == null) {
        return;
      }
      final message = updated.dateKey == previousDate
          ? '已推迟到 ${formatDateTime(updated.scheduledAt)}'
          : '已推迟到 ${updated.dateKey}，可在对应日期查看';
      if (_editingId == reminder.id) {
        _resetForm(notice: message);
      } else {
        setState(() => _notice = message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '稍后提醒失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = '稍后提醒失败：$error');
      }
    }
  }

  Future<void> _postpone(DiaryReminder reminder) async {
    final previousDate = reminder.dateKey;
    try {
      final updated = await widget.service.postpone(reminder.id);
      if (!mounted || updated == null) {
        return;
      }
      final message = updated.dateKey == previousDate
          ? '已顺延到 ${formatDateTime(updated.scheduledAt)}'
          : '已顺延到 ${updated.dateKey}，可在对应日期查看';
      if (_editingId == reminder.id) {
        _resetForm(notice: message);
      } else {
        setState(() => _notice = message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Diary',
        '顺延提醒失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = '顺延提醒失败：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final width = math.max(320.0, math.min(620.0, size.width - 80));
    final height = math.max(420.0, math.min(660.0, size.height - 80));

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
        child: ListenableBuilder(
          listenable: widget.service,
          builder: (context, _) {
            final reminders = widget.service.remindersFor(widget.date);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(scheme, reminders),
                Divider(
                  height: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.4),
                ),
                _buildMetrics(scheme, reminders),
                Expanded(
                  child: reminders.isEmpty
                      ? const EmptyState(
                          icon: Icons.alarm_off_rounded,
                          title: '这一天还没有提醒',
                          message: '在下方填写内容，添加一条',
                          compact: true,
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          itemCount: reminders.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: AppSpacing.sm),
                          itemBuilder: (context, index) {
                            final reminder = reminders[index];
                            return _ReminderRow(
                              reminder: reminder,
                              selected: _editingId == reminder.id,
                              busy: _busy,
                              onMarkDone: () => _markDone(reminder),
                              onSnooze: () => _snooze(reminder),
                              onPostpone: () => _postpone(reminder),
                              onEdit: () => _startEdit(reminder),
                              onDelete: () => _remove(reminder),
                            );
                          },
                        ),
                ),
                _buildForm(scheme, height),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildHeader(ColorScheme scheme, List<DiaryReminder> reminders) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: scheme.tertiary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(AppRadii.md),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.alarm_rounded, size: 20, color: scheme.tertiary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${formatChineseDate(widget.date)} 提醒',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.titleLarge,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  reminders.isEmpty
                      ? '提醒保存在本机数据库，不占用日记正文'
                      : '当天 ${reminders.length} 条 · 保存在本机数据库',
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
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close_rounded, size: 20),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetrics(ColorScheme scheme, List<DiaryReminder> reminders) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: _MetricTile(
              scheme: scheme,
              label: '待提醒',
              value: _stats == null ? '—' : '${_stats!.pending}',
              color: scheme.tertiary,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: _MetricTile(
              scheme: scheme,
              label: '已完成',
              value: _stats == null ? '—' : '${_stats!.done}',
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: _MetricTile(
              scheme: scheme,
              label: '当天',
              value: '${reminders.length}',
              color: scheme.primary,
            ),
          ),
        ],
      ),
    );
  }

  /// 正在编辑的提醒是否绑定在另一台设备（本机不会触发）。
  bool _runOnBoundElsewhere() {
    final scope = _editingOriginal?.runOn;
    if (scope == null || scope.isAll) {
      return false;
    }
    final local = widget.service.deviceId?.trim() ?? '';
    if (local.isEmpty) {
      return true;
    }
    return !scope.matches(local);
  }

  /// 底部表单：字段区单独滚动，主操作按钮钉在最底部常驻。
  ///
  /// 早期把整个表单塞进一个 `maxHeight` 滚动区，窗口一矮「添加提醒」按钮
  /// 就被折叠到需要滚动才点得到。改成「可滚动字段 + 固定操作区」后，按钮
  /// 始终可见；字段太多撑满空间时，只有上方字段区滚动。
  ///
  /// 上限取「弹窗高 − 固定区 − 列表最小高」：表单内容装得下就完整显示
  /// （含 checkbox），装不下才滚动；同时保证上方 `Expanded` 列表区至少留
  /// 出空状态所需高度，避免矮窗口把空状态挤到溢出。
  Widget _buildForm(ColorScheme scheme, double dialogHeight) {
    return Material(
      color: scheme.surfaceContainerLow,
      child: Container(
        constraints: BoxConstraints(
          maxHeight: math.max(150.0, dialogHeight - 260.0),
        ),
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  AppSpacing.lg,
                  AppSpacing.xl,
                  AppSpacing.sm,
                ),
                child: _buildFormFields(scheme),
              ),
            ),
            _buildFormActions(scheme),
          ],
        ),
      ),
    );
  }

  /// 表单字段区：标题、内容、日期时间、标签、每日提醒。
  Widget _buildFormFields(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(
              _isEditing ? Icons.edit_rounded : Icons.add_alarm_rounded,
              size: 16,
              color: scheme.primary,
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              _isEditing ? '编辑提醒' : '新增提醒',
              style: TextStyle(
                fontSize: AppTextSizes.bodyLarge,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const Spacer(),
            if (_isEditing)
              TextButton(
                onPressed: _busy ? null : () => _resetForm(),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                  ),
                  minimumSize: const Size(0, 30),
                ),
                child: const Text('取消编辑'),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        if (_editingOriginal != null) ...[
          _SenderInfoCard(
            info: ReminderSenderCatalog.resolve(
              _editingOriginal!.sender,
              _editingOriginal!.source,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        TextField(
          controller: _messageController,
          maxLength: 80,
          enabled: !_busy,
          decoration: const InputDecoration(
            labelText: '提醒内容',
            hintText: '例如：写今天的日记',
            isDense: true,
            border: OutlineInputBorder(),
            counterText: '',
          ),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: AppSpacing.md),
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
            Icon(Icons.fast_forward_rounded, size: 16, color: scheme.primary),
            const SizedBox(width: AppSpacing.sm),
            Text(
              '相对时间',
              style: TextStyle(
                fontSize: AppTextSizes.bodyLarge,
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
        const SizedBox(height: AppSpacing.xs),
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
          onSubmitted: (_) => _submit(),
        ),
        if (_relativePreview != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              Icon(Icons.schedule_rounded, size: 13, color: scheme.tertiary),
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
          title: Text('所有设备都提醒', style: TextStyle(fontSize: AppTextSizes.body)),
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
            child: DropdownButton<_DeliveryChoice>(
              value: _deliveryChoice,
              isDense: true,
              isExpanded: true,
              items: <DropdownMenuItem<_DeliveryChoice>>[
                const DropdownMenuItem<_DeliveryChoice>(
                  value: _DeliveryChoice.follow,
                  child: Text('跟随默认'),
                ),
                for (final kind in AttentionDeliveryKind.values)
                  DropdownMenuItem<_DeliveryChoice>(
                    value: _choiceOfDelivery(kind),
                    child: Text(kind.label),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(
                      () => _deliveryChoice = value ?? _DeliveryChoice.follow,
                    ),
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
          // 冗长的机制说明折进右侧信息图标，省出一行高度给字段区。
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
    );
  }

  /// 固定在表单底部的操作区：错误/成功提示 + 主操作按钮，不随字段区滚动。
  Widget _buildFormActions(ColorScheme scheme) {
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
          if (_notice != null) ...[
            Row(
              children: [
                Icon(
                  Icons.check_circle_outline_rounded,
                  size: 14,
                  color: scheme.primary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    _notice!,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.primary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          Row(
            children: [
              if (_isEditing &&
                  _editingOriginal != null &&
                  !_editingOriginal!.isDone) ...[
                Flexible(
                  child: OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _finishEarly(_editingOriginal!),
                    icon: const Icon(Icons.stop_circle_outlined, size: 16),
                    label: const Text('提前结束'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
              ],
              if (_isEditing) ...[
                Flexible(
                  child: OutlinedButton(
                    onPressed: _busy ? null : () => _resetForm(),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 40),
                    ),
                    child: const Text('取消'),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
              ],
              Expanded(
                flex: 2,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _submit,
                  icon: Icon(
                    _isEditing ? Icons.save_outlined : Icons.add_alarm_rounded,
                    size: 18,
                  ),
                  label: Text(_isEditing ? '保存修改' : '添加提醒'),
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

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.scheme,
    required this.label,
    required this.value,
    required this.color,
  });

  final ColorScheme scheme;
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Row(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: AppTextSizes.title,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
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
}

/// 单条提醒：时间列 + 内容 + 悬停时才出现的操作按钮。
class _ReminderRow extends StatefulWidget {
  const _ReminderRow({
    required this.reminder,
    required this.selected,
    required this.busy,
    required this.onMarkDone,
    required this.onSnooze,
    required this.onPostpone,
    required this.onEdit,
    required this.onDelete,
  });

  final DiaryReminder reminder;
  final bool selected;
  final bool busy;
  final VoidCallback onMarkDone;
  final VoidCallback onSnooze;
  final VoidCallback onPostpone;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  State<_ReminderRow> createState() => _ReminderRowState();
}

class _ReminderRowState extends State<_ReminderRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reminder = widget.reminder;
    final done = reminder.isDone;
    // 已到点但还没确认：动作常驻显示，用户不用先悬停才找得到「完成 / 稍后」。
    final awaiting = !done && reminder.isAwaitingAck;
    final showActions = _hovered || widget.selected || awaiting;
    final messageColor = done
        ? scheme.onSurfaceVariant.withValues(alpha: 0.65)
        : scheme.onSurface;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.busy ? null : widget.onEdit,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          decoration: BoxDecoration(
            color: widget.selected
                ? scheme.primaryContainer.withValues(alpha: 0.24)
                : (_hovered
                      ? scheme.surfaceContainerHigh.withValues(alpha: 0.7)
                      : scheme.surfaceContainerLow),
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(
              color: widget.selected
                  ? scheme.primary.withValues(alpha: 0.45)
                  : scheme.outlineVariant.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 52,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${twoDigits(reminder.scheduledAt.hour)}:'
                      '${twoDigits(reminder.scheduledAt.minute)}',
                      style: TextStyle(
                        fontSize: AppTextSizes.title,
                        fontWeight: FontWeight.w700,
                        color: done
                            ? scheme.onSurfaceVariant.withValues(alpha: 0.6)
                            : scheme.tertiary,
                      ),
                    ),
                    if (reminder.remindDaily)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Row(
                          children: [
                            Icon(
                              Icons.repeat_rounded,
                              size: 11,
                              color: scheme.tertiary.withValues(alpha: 0.8),
                            ),
                            const SizedBox(width: 2),
                            Text(
                              '每日',
                              style: TextStyle(
                                fontSize: AppTextSizes.caption,
                                color: scheme.tertiary.withValues(alpha: 0.8),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (reminder.runOn?.isAll ?? false)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          '全部设备',
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.primary.withValues(alpha: 0.8),
                          ),
                        ),
                      ),
                    if (done)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          '已完成',
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.6,
                            ),
                          ),
                        ),
                      )
                    else if (awaiting)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          '待确认',
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            fontWeight: FontWeight.w700,
                            color: scheme.tertiary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      reminder.message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.bodyLarge,
                        fontWeight: FontWeight.w600,
                        color: messageColor,
                        decoration: done
                            ? TextDecoration.lineThrough
                            : TextDecoration.none,
                        decorationColor: messageColor,
                      ),
                    ),
                  ],
                ),
              ),
              AnimatedOpacity(
                duration: const Duration(milliseconds: 100),
                opacity: showActions ? 1 : 0,
                child: IgnorePointer(
                  ignoring: !showActions,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!done)
                        _RowAction(
                          tooltip: '标记完成',
                          icon: Icons.check_circle_outline_rounded,
                          color: scheme.primary,
                          onPressed: widget.busy ? null : widget.onMarkDone,
                        ),
                      if (!done)
                        _RowAction(
                          tooltip: '稍后 10 分钟',
                          icon: Icons.snooze_rounded,
                          color: scheme.onSurfaceVariant,
                          onPressed: widget.busy ? null : widget.onSnooze,
                        ),
                      if (!done)
                        _RowAction(
                          tooltip: '顺延 1 天',
                          icon: Icons.calendar_today_rounded,
                          color: scheme.onSurfaceVariant,
                          onPressed: widget.busy ? null : widget.onPostpone,
                        ),
                      _RowAction(
                        tooltip: '编辑提醒',
                        icon: Icons.edit_outlined,
                        color: widget.selected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                        onPressed: widget.busy ? null : widget.onEdit,
                      ),
                      _RowAction(
                        tooltip: '删除提醒',
                        icon: Icons.delete_outline_rounded,
                        color: scheme.onSurfaceVariant,
                        onPressed: widget.busy ? null : widget.onDelete,
                      ),
                    ],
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

class _RowAction extends StatelessWidget {
  const _RowAction({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 18, color: color),
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
    );
  }
}

/// 相对时间快捷项：点与当前值相同时高亮，手动改日期/时间后自动取消。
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

/// 编辑器里的投递方式选择：ollow 单独占一个选项，避免用 null 混进下拉。
enum _DeliveryChoice { follow, toast, confirm, tray, sound, silent }

ReminderDelivery? _deliveryOf(_DeliveryChoice choice) {
  return switch (choice) {
    _DeliveryChoice.follow => null,
    _DeliveryChoice.toast => ReminderDelivery.toast,
    _DeliveryChoice.confirm => ReminderDelivery.confirm,
    _DeliveryChoice.tray => ReminderDelivery.tray,
    _DeliveryChoice.sound => ReminderDelivery.sound,
    _DeliveryChoice.silent => ReminderDelivery.silent,
  };
}

_DeliveryChoice _choiceOf(ReminderDelivery? delivery) {
  return switch (delivery) {
    null => _DeliveryChoice.follow,
    ReminderDelivery.toast => _DeliveryChoice.toast,
    ReminderDelivery.confirm => _DeliveryChoice.confirm,
    ReminderDelivery.tray => _DeliveryChoice.tray,
    ReminderDelivery.sound => _DeliveryChoice.sound,
    ReminderDelivery.silent => _DeliveryChoice.silent,
  };
}

_DeliveryChoice _choiceOfDelivery(AttentionDeliveryKind kind) {
  return _choiceOf(reminderDeliveryOf(kind));
}

/// 发信人信息卡：显示谁发的、身份类型与认证状态。
class _SenderInfoCard extends StatelessWidget {
  const _SenderInfoCard({required this.info});

  final ReminderSenderInfo info;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(info.icon, size: 16, color: scheme.primary),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        info.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    if (info.verified) ...[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.verified_rounded,
                        size: 14,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        '已认证',
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.primary,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    info.kindLabel,
                    if (info.sourceLabel != null) '来源 ${info.sourceLabel}',
                    'ID ${info.id}',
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
        ],
      ),
    );
  }
}
