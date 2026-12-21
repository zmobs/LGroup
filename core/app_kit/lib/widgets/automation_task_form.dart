import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 触发方式：固定间隔或每天时点（含星期几）。
class AutomationTaskTriggerFields extends StatelessWidget {
  const AutomationTaskTriggerFields({
    super.key,
    required this.kind,
    required this.intervalController,
    required this.timesController,
    required this.weekdays,
    required this.onKindChanged,
    required this.onWeekdayToggled,
  });

  static const List<String> weekdayLabels = ['一', '二', '三', '四', '五', '六', '日'];

  /// `interval` 或 `daily`。
  final String kind;
  final TextEditingController intervalController;
  final TextEditingController timesController;
  final Set<int> weekdays;
  final ValueChanged<String> onKindChanged;
  final void Function(int day, bool selected) onWeekdayToggled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(
              value: 'interval',
              icon: Icon(Icons.schedule_rounded, size: 16),
              label: Text('固定间隔'),
            ),
            ButtonSegment(
              value: 'daily',
              icon: Icon(Icons.access_time_rounded, size: 16),
              label: Text('每天时点'),
            ),
          ],
          selected: <String>{kind},
          onSelectionChanged: (values) => onKindChanged(values.first),
        ),
        const SizedBox(height: AppSpacing.md),
        if (kind == 'interval')
          SizedBox(
            width: 180,
            child: TextFormField(
              controller: intervalController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: '间隔（分钟）',
                prefixIcon: Icon(Icons.schedule_rounded),
                isDense: true,
              ),
              validator: (value) {
                if (kind != 'interval') {
                  return null;
                }
                final minutes = int.tryParse(value?.trim() ?? '');
                if (minutes == null || minutes <= 0) {
                  return '请输入正整数';
                }
                if (minutes > 10080) {
                  return '最多 7 天';
                }
                return null;
              },
            ),
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: timesController,
                decoration: const InputDecoration(
                  labelText: '时点（HH:mm，逗号分隔）',
                  hintText: '08:00, 20:00',
                  prefixIcon: Icon(Icons.access_time_rounded),
                  isDense: true,
                ),
                validator: (value) {
                  if (kind != 'daily') {
                    return null;
                  }
                  final valid = (value ?? '').split(RegExp(r'[\s,，;；]+')).any((
                    item,
                  ) {
                    final match = RegExp(r'^(\d{1,2}):(\d{1,2})$')
                        .firstMatch(item.trim());
                    if (match == null) {
                      return false;
                    }
                    return int.parse(match.group(1)!) <= 23 &&
                        int.parse(match.group(2)!) <= 59;
                  });
                  if (!valid) {
                    return '至少填一个有效时点，如 08:00';
                  }
                  return null;
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: 6,
                children: [
                  for (var day = 1; day <= 7; day++)
                    FilterChip(
                      label: Text(weekdayLabels[day - 1]),
                      selected: weekdays.contains(day),
                      onSelected: (selected) => onWeekdayToggled(day, selected),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '不选星期表示每天；触发点对齐本地时间。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// 脚本文本框（含语法错误提示）。
class AutomationTaskScriptField extends StatelessWidget {
  const AutomationTaskScriptField({
    super.key,
    required this.controller,
    required this.errorText,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String? errorText;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      minLines: 10,
      maxLines: 18,
      style: const TextStyle(
        fontFamily: 'Consolas',
        fontFamilyFallback: <String>['Cascadia Mono', 'Courier New'],
        fontSize: AppTextSizes.bodyLarge,
        height: 1.45,
      ),
      decoration: InputDecoration(
        labelText: '脚本',
        alignLabelWithHint: true,
        hintText:
            "const res = await app.http.get('https://example.com/api');\n"
            "const data = JSON.parse(res.body);\n"
            "await app.storage.set('last', String(data.stock));\n"
            "return { stock: data.stock };",
        helperText:
            '只有 app.http / app.storage / app.notify / app.diary / '
            'app.tasks / app.log；diary 与 tasks 需在上方授权，'
            '没有 fetch、DOM 或文件系统',
        errorText: errorText,
        border: const OutlineInputBorder(),
      ),
      onChanged: onChanged,
      validator: (value) {
        if ((value ?? '').trim().isEmpty) {
          return '请填写脚本';
        }
        return null;
      },
    );
  }
}

/// 脚本可申请的权限开关。
class AutomationTaskPermissionFields extends StatelessWidget {
  const AutomationTaskPermissionFields({
    super.key,
    required this.notify,
    required this.diaryAccess,
    required this.taskAccess,
    required this.appsAccess,
    required this.onNotifyChanged,
    required this.onDiaryChanged,
    required this.onTasksChanged,
    required this.onAppsChanged,
  });

  final bool notify;
  final bool diaryAccess;
  final bool taskAccess;
  final bool appsAccess;
  final ValueChanged<bool> onNotifyChanged;
  final ValueChanged<bool> onDiaryChanged;
  final ValueChanged<bool> onTasksChanged;
  final ValueChanged<bool> onAppsChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          value: notify,
          onChanged: onNotifyChanged,
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('允许发送通知'),
          subtitle: const Text('脚本可调用 app.notify(title, body)'),
        ),
        SwitchListTile(
          value: diaryAccess,
          onChanged: onDiaryChanged,
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('允许读取日记（只读）'),
          subtitle: const Text('脚本可调用 app.diary.read(from, to)，不能修改日记'),
        ),
        SwitchListTile(
          value: taskAccess,
          onChanged: onTasksChanged,
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('允许读取任务记录（只读）'),
          subtitle: const Text('脚本可调用 app.tasks.list(limit)'),
        ),
        SwitchListTile(
          value: appsAccess,
          onChanged: onAppsChanged,
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('允许调用已注册应用'),
          subtitle: const Text(
            '脚本可调用 app.invoke(...) / app.status(app)，只能调用应用页声明的动作',
          ),
        ),
      ],
    );
  }
}
