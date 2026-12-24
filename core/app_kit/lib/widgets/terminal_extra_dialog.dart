import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/terminal_slot.dart';

/// 编辑一个终端实例上登记的自定义信息。
///
/// 当前只有 RustDesk 设备号（`rustdesk.id`）。保存的是整份 extra map，
/// 应用以后要登记新字段时只改这里的表单，不动存储与接口。
/// 返回 null 表示取消，返回 map 表示整体替换。
class TerminalExtraDialog extends StatefulWidget {
  const TerminalExtraDialog({
    super.key,
    required this.slot,
    this.suggestedRustdeskId = '',
  });

  final TerminalSlot slot;

  /// 设备自报的 ID，作为空表单时的预填；注册值优先，自报只作参考。
  final String suggestedRustdeskId;

  static const String rustdeskKey = 'rustdesk.id';

  static final RegExp _idPattern = RegExp(r'^[0-9A-Za-z_.-]{4,64}$');

  @override
  State<TerminalExtraDialog> createState() => _TerminalExtraDialogState();
}

class _TerminalExtraDialogState extends State<TerminalExtraDialog> {
  final TextEditingController _rustdeskId = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    final registered = widget.slot.extraValue(TerminalExtraDialog.rustdeskKey);
    _rustdeskId.text = registered.isNotEmpty
        ? registered
        : widget.suggestedRustdeskId;
  }

  @override
  void dispose() {
    _rustdeskId.dispose();
    super.dispose();
  }

  void _save() {
    final id = _rustdeskId.text.trim();
    if (id.isNotEmpty && !TerminalExtraDialog._idPattern.hasMatch(id)) {
      setState(() => _error = '设备号只能是 4–64 位数字、字母、下划线、点或短横线');
      return;
    }
    final extra = <String, String>{
      ...widget.slot.extra,
    }..remove('deskflow.host');
    if (id.isEmpty) {
      extra.remove(TerminalExtraDialog.rustdeskKey);
    } else {
      extra[TerminalExtraDialog.rustdeskKey] = id;
    }
    Navigator.of(context).pop<Map<String, String>>(extra);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('注册信息 · ${widget.slot.deviceName}'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '这里登记的信息只给本机应用调用时使用，不参与准入与派发。',
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            TextField(
              controller: _rustdeskId,
              decoration: const InputDecoration(
                labelText: 'RustDesk 设备号',
                hintText: '留空表示清除已登记的设备号',
                isDense: true,
              ),
              onChanged: (_) {
                if (_error != null) {
                  setState(() => _error = null);
                }
              },
            ),
            if (_error != null) ...<Widget>[
              const SizedBox(height: AppSpacing.xs),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}
