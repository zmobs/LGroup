import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/chat_models.dart';
import '../services/chat/bot_capability_catalog.dart';

/// 一次派发请求：选中的动作与填好的参数。
class DeviceDispatchRequest {
  const DeviceDispatchRequest({required this.actionId, required this.args});

  final String actionId;
  final Map<String, dynamic> args;
}

/// 向一台设备派发结构化任务。
///
/// 字段由设备上报的能力 Schema 生成：主力端只负责填参数，
/// 动作是否存在、参数是否合法最终仍由执行端校验。
class ChatDeviceDispatchDialog extends StatefulWidget {
  const ChatDeviceDispatchDialog({
    super.key,
    required this.device,
    required this.botName,
  });

  final ChatDeviceStatus device;

  /// 设备助手名，用于标题里的「派发给谁」。
  final String botName;

  @override
  State<ChatDeviceDispatchDialog> createState() =>
      _ChatDeviceDispatchDialogState();
}

class _ChatDeviceDispatchDialogState extends State<ChatDeviceDispatchDialog> {
  late List<ChatCapabilitySpec> _specs;
  late ChatCapabilitySpec? _selected;
  final Map<String, TextEditingController> _controllers =
      <String, TextEditingController>{};
  final Map<String, bool> _booleans = <String, bool>{};
  final Map<String, String> _enums = <String, String>{};
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    final platform = widget.device.platform.trim();
    final hasSpecs = widget.device.capabilitySpecs.isNotEmpty;
    _specs = <ChatCapabilitySpec>[
      for (final spec in widget.device.capabilitySpecs)
        if (widget.device.capabilities.contains(spec.id) &&
            spec.supportsPlatform(platform))
          spec,
    ];
    // 老版本设备只上报能力 id、没有参数 Schema：按无参数动作列出，
    // 仍可派发，只是不能填参数。
    if (_specs.isEmpty && !hasSpecs) {
      _specs = <ChatCapabilitySpec>[
        for (final id in widget.device.capabilities) ChatCapabilitySpec(id: id),
      ];
    }
    _select(_specs.isEmpty ? null : _specs.first);
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  /// 切换动作：重建该动作的输入控件，保留同名字段的已填值。
  void _select(ChatCapabilitySpec? spec) {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    _controllers.clear();
    _booleans.clear();
    _enums.clear();
    _selected = spec;
    if (spec == null) {
      return;
    }
    for (final entry in spec.properties.entries) {
      final schema = entry.value is Map
          ? Map<String, dynamic>.from(entry.value as Map)
          : const <String, dynamic>{};
      final type = schema['type'];
      final enumValues = schema['enum'];
      if (type == 'boolean') {
        _booleans[entry.key] = schema['default'] == true;
      } else if (enumValues is List && enumValues.isNotEmpty) {
        _enums[entry.key] = '${enumValues.first}';
      } else {
        _controllers[entry.key] = TextEditingController(
          text: schema['default'] == null ? '' : '${schema['default']}',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final spec = _selected;
    return AlertDialog(
      title: Text('给${widget.botName}派发任务'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (_specs.isEmpty)
                  Text(
                    '这台设备没有上报可执行的动作，请确认它运行的是最新版本。',
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      color: scheme.onSurfaceVariant,
                    ),
                  )
                else ...<Widget>[
                  DropdownButtonFormField<String>(
                    initialValue: spec?.id,
                    decoration: const InputDecoration(labelText: '动作'),
                    items: <DropdownMenuItem<String>>[
                      for (final item in _specs)
                        DropdownMenuItem<String>(
                          value: item.id,
                          child: Text(botCapabilityLabel(item.id)),
                        ),
                    ],
                    onChanged: (value) {
                      if (value == null) {
                        return;
                      }
                      setState(() {
                        _select(_specs.firstWhere((item) => item.id == value));
                      });
                    },
                  ),
                  if (spec != null && spec.description.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      spec.description,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (spec != null && spec.hasParameters) ...[
                    const SizedBox(height: AppSpacing.md),
                    for (final entry in spec.properties.entries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.md),
                        child: _buildField(
                          entry.key,
                          entry.value,
                          spec.required.contains(entry.key),
                        ),
                      ),
                  ],
                  if (spec != null && spec.write) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      '这是写操作：设备本机还需确认一次才会执行。',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: spec == null ? null : _submit,
          child: const Text('派发任务'),
        ),
      ],
    );
  }

  /// 按 Schema 生成一个输入控件：布尔用勾选、枚举用下拉、其余按文本处理。
  Widget _buildField(String key, Object? rawSchema, bool required) {
    final schema = rawSchema is Map
        ? Map<String, dynamic>.from(rawSchema)
        : const <String, dynamic>{};
    final label = schema['description'] is String
        ? '${schema['description']}'
        : key;
    final type = schema['type'];
    final enumValues = schema['enum'];
    if (type == 'boolean') {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: _booleans[key] ?? false,
        title: Text(label, style: const TextStyle(fontSize: AppTextSizes.body)),
        onChanged: (value) => setState(() => _booleans[key] = value),
      );
    }
    if (enumValues is List && enumValues.isNotEmpty) {
      return DropdownButtonFormField<String>(
        initialValue: _enums[key],
        decoration: InputDecoration(labelText: label),
        items: <DropdownMenuItem<String>>[
          for (final item in enumValues)
            DropdownMenuItem<String>(value: '$item', child: Text('$item')),
        ],
        onChanged: (value) => setState(() => _enums[key] = value ?? ''),
        validator: (value) =>
            required && (value == null || value.isEmpty) ? '请选择$label' : null,
      );
    }
    final controller = _controllers.putIfAbsent(
      key,
      () => TextEditingController(),
    );
    final numeric = type == 'integer' || type == 'number';
    return TextFormField(
      controller: controller,
      keyboardType: numeric
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      decoration: InputDecoration(labelText: required ? '$label（必填）' : label),
      validator: (value) {
        final text = value?.trim() ?? '';
        if (required && text.isEmpty) {
          return '请填写$label';
        }
        if (text.isNotEmpty &&
            type == 'integer' &&
            int.tryParse(text) == null) {
          return '需要整数';
        }
        if (text.isNotEmpty &&
            type == 'number' &&
            double.tryParse(text) == null) {
          return '需要数字';
        }
        return null;
      },
    );
  }

  void _submit() {
    final spec = _selected;
    if (spec == null) {
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    final args = <String, dynamic>{};
    for (final entry in spec.properties.entries) {
      final key = entry.key;
      final schema = entry.value is Map
          ? Map<String, dynamic>.from(entry.value as Map)
          : const <String, dynamic>{};
      if (_booleans.containsKey(key)) {
        args[key] = _booleans[key];
        continue;
      }
      if (_enums.containsKey(key)) {
        args[key] = _enums[key];
        continue;
      }
      final text = _controllers[key]?.text.trim() ?? '';
      if (text.isEmpty) {
        continue;
      }
      args[key] = switch (schema['type']) {
        'integer' => int.tryParse(text) ?? text,
        'number' => double.tryParse(text) ?? text,
        _ => text,
      };
    }
    Navigator.of(context)
        .pop(DeviceDispatchRequest(actionId: spec.id, args: args));
  }
}
