import 'package:flutter/material.dart';

import '../core/agent_platforms.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../models/terminal_slot.dart';

/// 名额编辑结果：新建与编辑共用同一份表单。
class TerminalSlotFormResult {
  const TerminalSlotFormResult({
    required this.label,
    required this.platform,
    required this.chatEnabled,
    required this.approvalMode,
    this.allowWriteAuto = false,
    this.allowMediumAuto = false,
  });

  final String label;
  final String platform;
  final bool chatEnabled;
  final String approvalMode;

  /// 自动审批模式下是否允许复核器放行写操作。
  final bool allowWriteAuto;

  /// 是否允许自动批准 L2（部分可逆）写操作。
  final bool allowMediumAuto;
}

/// 新增 / 编辑终端名额。
///
/// 只在「终端平台」页打开：准入配置（平台、聊天通道、审批模式）属于终端身份，
/// 不属于聊天会话。
class TerminalSlotEditorDialog extends StatefulWidget {
  const TerminalSlotEditorDialog({
    super.key,
    this.initial,
    this.initialPlatform = '',
    this.nameOnly = false,
  });

  /// 为空表示新建；非空表示编辑。
  final TerminalSlot? initial;

  /// 新建时预填的平台（从某个平台卡片的「新增」进来就不会选错平台）。
  final String initialPlatform;

  /// 主终端名额：固定全能，只允许改名字。
  final bool nameOnly;

  @override
  State<TerminalSlotEditorDialog> createState() =>
      _TerminalSlotEditorDialogState();
}

class _TerminalSlotEditorDialogState extends State<TerminalSlotEditorDialog> {
  final TextEditingController _label = TextEditingController();
  late String _platform;
  late bool _chatEnabled;
  late String _approvalMode;
  late bool _allowWriteAuto;
  late bool _allowMediumAuto;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _label.text = initial?.label ?? '';
    _platform =
        initial?.platform ??
        (widget.initialPlatform.isNotEmpty
            ? widget.initialPlatform
            : _defaultPlatform());
    _chatEnabled = initial?.chatEnabled ?? true;
    _approvalMode = initial?.approvalMode ?? 'confirm';
    _allowWriteAuto = initial?.allowWriteAuto ?? false;
    _allowMediumAuto = initial?.allowMediumAuto ?? false;
  }

  static String _defaultPlatform() {
    for (final platform in kAgentPlatforms) {
      if (platform.ready) {
        return platform.id;
      }
    }
    return '';
  }

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 主终端名额固定全能，只让改名字：其余字段一律沿用原值。
    if (widget.nameOnly) {
      final initial = widget.initial!;
      return AlertDialog(
        title: const Text('修改我的终端名称'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              TextField(
                controller: _label,
                autofocus: true,
                maxLength: 32,
                decoration: const InputDecoration(
                  labelText: '名称',
                  helperText: '同时作为机器人名和聊天通道名',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '主终端固定为全能：能力全开、不排队、不弹确认卡，这里只能改名字。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final label = _label.text.trim();
              if (label.isEmpty) {
                context.showAppMessage('请填写终端名称');
                return;
              }
              Navigator.of(context).pop(
                TerminalSlotFormResult(
                  label: label,
                  platform: initial.platform,
                  chatEnabled: initial.chatEnabled,
                  approvalMode: initial.approvalMode,
                  allowWriteAuto: initial.allowWriteAuto,
                  allowMediumAuto: initial.allowMediumAuto,
                ),
              );
            },
            child: const Text('保存'),
          ),
        ],
      );
    }
    final selected = agentPlatformById(_platform);
    // 已有名额如果落在未实现平台，只允许查看，不允许再改平台。
    final canChangePlatform =
        widget.initial == null || (selected?.ready ?? false);
    return AlertDialog(
      title: Text(widget.initial == null ? '新增分身名额' : '编辑分身名额'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              TextField(
                controller: _label,
                decoration: const InputDecoration(
                  labelText: '名称',
                  hintText: '例如：Mac mini',
                  border: OutlineInputBorder(),
                  isDense: true,
                  helperText: '同时作为机器人名和聊天通道名',
                ),
                autofocus: true,
              ),
              const SizedBox(height: AppSpacing.md),
              DropdownButtonFormField<String>(
                initialValue: _platform,
                decoration: const InputDecoration(
                  labelText: '平台',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: <DropdownMenuItem<String>>[
                  // 0008 之前的存量名额平台可能为空：允许查看，不允许新建。
                  if (_platform.isEmpty)
                    const DropdownMenuItem<String>(
                      value: '',
                      enabled: false,
                      child: Text('未指定（旧名额）'),
                    ),
                  for (final platform in kAgentPlatforms)
                    DropdownMenuItem<String>(
                      value: platform.id,
                      enabled: platform.ready || platform.id == _platform,
                      child: Text(
                        platform.ready
                            ? platform.label
                            : '${platform.label}（未实现）',
                      ),
                    ),
                ],
                onChanged: canChangePlatform
                    ? (value) {
                        if (value != null) {
                          setState(() => _platform = value);
                        }
                      }
                    : null,
              ),
              if (selected != null && !selected.ready)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    selected.reason,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.error,
                    ),
                  ),
                )
              else if (selected != null && selected.installHint.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    'Agent 安装：${selected.installHint}',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              const SizedBox(height: AppSpacing.sm),
              SwitchListTile(
                value: _chatEnabled,
                onChanged: (value) => setState(() => _chatEnabled = value),
                title: const Text('聊天通道'),
                subtitle: const Text('开启后这台设备还会以成员身份收发普通消息；关闭则只保留机器人'),
                contentPadding: EdgeInsets.zero,
              ),
              const SizedBox(height: AppSpacing.sm),
              DropdownButtonFormField<String>(
                initialValue: _approvalMode,
                decoration: const InputDecoration(
                  labelText: '机器人审批模式',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: const <DropdownMenuItem<String>>[
                  DropdownMenuItem(value: 'confirm', child: Text('每次确认')),
                  DropdownMenuItem(value: 'auto', child: Text('自动审批（主终端 LLM）')),
                  DropdownMenuItem(value: 'trust', child: Text('完全信任')),
                ],
                onChanged: (value) {
                  if (value != null) {
                    setState(() => _approvalMode = value);
                  }
                },
              ),
              if (_approvalMode == 'trust')
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    '完全信任会跳过写操作确认卡，只建议对明确可信的设备开启。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.error,
                    ),
                  ),
                ),
              if (_approvalMode == 'auto')
                CheckboxListTile(
                  value: _allowWriteAuto,
                  onChanged: (value) => setState(() {
                    _allowWriteAuto = value ?? false;
                    if (!_allowWriteAuto) {
                      _allowMediumAuto = false;
                    }
                  }),
                  title: const Text('允许自动批准写操作'),
                  subtitle: const Text(
                    '复核器给 approve 的写操作才免确认卡；'
                    'app.invoke / app.open / automation.run / project.push 仍需本机确认。',
                  ),
                  contentPadding: EdgeInsets.zero,
                ),
              if (_approvalMode == 'auto' && _allowWriteAuto)
                CheckboxListTile(
                  value: _allowMediumAuto,
                  onChanged: (value) =>
                      setState(() => _allowMediumAuto = value ?? false),
                  title: const Text('允许自动批准部分可逆写操作（L2）'),
                  subtitle: const Text(
                    '例如新建目录；预演等级 L2 才可能免卡。'
                    'L3（exec / git push / 网络）始终人工确认。',
                  ),
                  contentPadding: EdgeInsets.zero,
                ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final label = _label.text.trim();
            final platform = agentPlatformById(_platform);
            if (label.isEmpty) {
              context.showAppMessage('请填写分身名称');
              return;
            }
            final keepExistingPlatform =
                widget.initial != null && widget.initial!.platform == _platform;
            if (platform == null ||
                (!platform.ready && !keepExistingPlatform)) {
              context.showAppMessage('该平台暂无无头 Agent，暂不能创建名额');
              return;
            }
            Navigator.of(context).pop(
              TerminalSlotFormResult(
                label: label,
                platform: _platform,
                chatEnabled: _chatEnabled,
                approvalMode: _approvalMode,
                allowWriteAuto: _approvalMode == 'auto' && _allowWriteAuto,
                allowMediumAuto:
                    _approvalMode == 'auto' &&
                    _allowWriteAuto &&
                    _allowMediumAuto,
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
