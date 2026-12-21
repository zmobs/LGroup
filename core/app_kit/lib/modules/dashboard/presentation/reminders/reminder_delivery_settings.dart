import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../../core/app_feedback.dart';
import '../../../../core/design_tokens.dart';
import '../../../../services/reminder_sound_service.dart';
import '../../application/attention_delivery.dart';
import '../../domain/attention_rule.dart';
import '../../domain/reminder_preferences.dart';

/// 提醒方式全局默认设置。
///
/// 条件提醒规则未单独指定方式时走这里的默认值；提示音同时供「提示音」
/// 方式和日记提醒的附加通道使用。设置保存后立刻对后续提醒生效。
class ReminderDeliverySettings extends StatefulWidget {
  const ReminderDeliverySettings({super.key, required this.delivery});

  final AttentionDelivery delivery;

  @override
  State<ReminderDeliverySettings> createState() =>
      _ReminderDeliverySettingsState();
}

class _ReminderDeliverySettingsState extends State<ReminderDeliverySettings> {
  late ReminderPreferences _draft;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _draft = widget.delivery.preferences;
  }

  Future<void> _pickSound() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.audio,
      allowMultiple: false,
      dialogTitle: '选择提醒提示音',
    );
    final path = result?.files.single.path;
    if (path == null || !mounted) {
      return;
    }
    setState(() => _draft = _draft.copyWith(soundPath: path));
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    setState(() => _saving = true);
    await widget.delivery.setPreferences(_draft);
    if (!mounted) {
      return;
    }
    setState(() => _saving = false);
    context.showAppMessage('提醒方式已保存');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.tune_rounded, size: 18, color: scheme.primary),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  '提醒方式',
                  style: TextStyle(
                    fontSize: AppTextSizes.title,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '未单独设置方式的规则使用这里的默认值；选「静默」时提醒只留在应用内列表，'
              '不写托盘、不发系统通知、不播提示音。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            DropdownButtonFormField<AttentionDeliveryKind>(
              initialValue: _draft.defaultDelivery,
              decoration: const InputDecoration(
                labelText: '默认提醒方式',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final kind in AttentionDeliveryKind.values)
                  DropdownMenuItem(value: kind, child: Text(kind.label)),
              ],
              onChanged: (value) {
                if (value != null) {
                  setState(
                    () => _draft = _draft.copyWith(defaultDelivery: value),
                  );
                }
              },
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _draft.soundPath == null
                        ? '提示音：未设置'
                        : '提示音：${_draft.soundPath}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: _pickSound,
                  icon: const Icon(Icons.folder_open_rounded, size: 16),
                  label: const Text('选择文件'),
                ),
                if (_draft.soundPath != null) ...[
                  IconButton(
                    tooltip: '试听',
                    onPressed: () => unawaited(
                      ReminderSoundService.instance.play(
                        _draft.soundPath,
                        _draft.soundVolume,
                      ),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  ),
                  IconButton(
                    tooltip: '清除',
                    onPressed: () => setState(
                      () => _draft = _draft.copyWith(soundPath: null),
                    ),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ],
            ),
            Row(
              children: [
                Text(
                  '音量',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: _draft.soundVolume,
                    onChanged: (value) => setState(
                      () => _draft = _draft.copyWith(soundVolume: value),
                    ),
                  ),
                ),
                Text(
                  '${(_draft.soundVolume * 100).round()}%',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            SwitchListTile(
              title: const Text('后台托盘提醒'),
              subtitle: const Text('最小化或切到后台时，用托盘提示文字兜底'),
              value: _draft.trayWhenBackground,
              onChanged: (value) => setState(
                () => _draft = _draft.copyWith(trayWhenBackground: value),
              ),
            ),
            SwitchListTile(
              title: const Text('后台系统通知'),
              subtitle: const Text(
                '应用不在前台时，用系统通知（Windows 通知中心 / macOS / Linux）再提示一次',
              ),
              value: _draft.systemNotificationWhenBackground,
              onChanged: (value) => setState(
                () => _draft = _draft.copyWith(
                  systemNotificationWhenBackground: value,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save_outlined, size: 18),
                label: Text(_saving ? '保存中' : '保存'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
