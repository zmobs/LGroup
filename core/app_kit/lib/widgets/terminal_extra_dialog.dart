import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/terminal_slot.dart';

/// 编辑一个终端实例上登记的自定义信息。
///
/// 当前暴露两个字段：RustDesk 设备号（`rustdesk.id`）与 Deskflow 主控地址
/// （`deskflow.host`）。保存的是整份 extra map，应用以后要登记新字段时只改
/// 这里的表单，不动存储与接口。返回 null 表示取消，返回 map 表示整体替换。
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

  /// Deskflow 主控机地址（IP 或主机名，不含端口）。
  ///
  /// 只用于界面展示与首次在 Deskflow 界面里填地址时参考：Deskflow 的
  /// `deskflow-core client` 不接受地址参数，地址存在它自己的配置文件里。
  static const String deskflowKey = 'deskflow.host';

  static final RegExp _idPattern = RegExp(r'^[0-9A-Za-z_.-]{4,64}$');
  static final RegExp _hostPattern = RegExp(r'^[0-9A-Za-z._-]{1,253}$');

  @override
  State<TerminalExtraDialog> createState() => _TerminalExtraDialogState();
}

class _TerminalExtraDialogState extends State<TerminalExtraDialog> {
  final TextEditingController _rustdeskId = TextEditingController();
  final TextEditingController _deskflowHost = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    final registered = widget.slot.extraValue(TerminalExtraDialog.rustdeskKey);
    _rustdeskId.text = registered.isNotEmpty
        ? registered
        : widget.suggestedRustdeskId;
    _deskflowHost.text = widget.slot.extraValue(
      TerminalExtraDialog.deskflowKey,
    );
  }

  @override
  void dispose() {
    _rustdeskId.dispose();
    _deskflowHost.dispose();
    super.dispose();
  }

  void _save() {
    final id = _rustdeskId.text.trim();
    if (id.isNotEmpty && !TerminalExtraDialog._idPattern.hasMatch(id)) {
      setState(() => _error = '设备号只能是 4–64 位数字、字母、下划线、点或短横线');
      return;
    }
    final host = _deskflowHost.text.trim();
    if (host.isNotEmpty && !TerminalExtraDialog._hostPattern.hasMatch(host)) {
      setState(() => _error = 'Deskflow 地址只能填 IP 或主机名，不要带协议、路径或端口');
      return;
    }
    final extra = <String, String>{
      ...widget.slot.extra,
      TerminalExtraDialog.rustdeskKey: id,
      TerminalExtraDialog.deskflowKey: host,
    };
    if (id.isEmpty) {
      extra.remove(TerminalExtraDialog.rustdeskKey);
    }
    if (host.isEmpty) {
      extra.remove(TerminalExtraDialog.deskflowKey);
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
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _deskflowHost,
              decoration: const InputDecoration(
                labelText: 'Deskflow 主控地址',
                hintText: '如 192.168.1.10；留空表示清除',
                helperText: '只作登记与填写参考：Deskflow 的地址存在它自己的配置里，不由这里下发',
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
