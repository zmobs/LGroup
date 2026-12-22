import 'package:dobuilder_satellite_core/dobuilder_satellite_core.dart';
import 'package:flutter/material.dart';

import '../core/agent_platforms.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../models/terminal_slot.dart';

/// 实例编辑结果：新建与编辑共用同一份表单。
class TerminalSlotFormResult {
  const TerminalSlotFormResult({
    required this.label,
    required this.platform,
    required this.chatEnabled,
    required this.approvalMode,
    this.allowWriteAuto = false,
    this.allowMediumAuto = false,
    this.expectedArtifact,
  });

  final String label;
  final String platform;
  final bool chatEnabled;
  final String approvalMode;

  /// 自动审批模式下是否允许复核器放行写操作。
  final bool allowWriteAuto;

  /// 是否允许自动批准 L2（部分可逆）写操作。
  final bool allowMediumAuto;

  /// 登记到实例 extra 里的预期产物；null 表示不指定（安装时取最新）。
  final ExpectedArtifact? expectedArtifact;
}

/// 新增 / 编辑终端实例。
///
/// 只在「终端平台」页打开：准入配置（平台、聊天通道、审批模式）属于终端身份，
/// 不属于聊天会话。
class TerminalSlotEditorDialog extends StatefulWidget {
  const TerminalSlotEditorDialog({
    super.key,
    this.initial,
    this.initialPlatform = '',
    this.nameOnly = false,
    this.artifacts = const <SatelliteArtifact>[],
  });

  /// 为空表示新建；非空表示编辑。
  final TerminalSlot? initial;

  /// 新建时预填的平台（从某个平台卡片的「新增」进来就不会选错平台）。
  final String initialPlatform;

  /// 主终端实例：固定全能，只允许改名字。
  final bool nameOnly;

  /// 服务器当前最新产物索引；用于选择预期产物（只记录 SHA，不做严格锁定）。
  final List<SatelliteArtifact> artifacts;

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
  ExpectedArtifact? _expectedArtifact;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _expectedArtifact = ExpectedArtifact.fromExtra(initial?.extra);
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

  List<SatelliteArtifact> _agentArtifactsFor(String platform) {
    final seen = <String>{};
    final list =
        widget.artifacts
            .where(
              (a) =>
                  a.kind == 'agent' &&
                  a.platform == platform &&
                  a.sha.isNotEmpty &&
                  seen.add('${a.arch}|${a.sha}'),
            )
            .toList()
          ..sort((a, b) => b.builtAt.compareTo(a.builtAt));
    return list;
  }

  String _artifactLabel(SatelliteArtifact artifact) {
    final parts = <String>[artifact.arch.toUpperCase(), artifact.shortSha];
    final time = artifact.builtAtTime;
    if (time != null) {
      parts.add('${time.year}-${twoDigits(time.month)}-${twoDigits(time.day)}');
    }
    return parts.join(' · ');
  }

  Widget _buildArtifactPicker(ColorScheme scheme) {
    final artifacts = _agentArtifactsFor(_platform);
    final selectedKey = _expectedArtifact == null
        ? ''
        : '${_expectedArtifact!.arch}|${_expectedArtifact!.sha}';
    final missingSelected =
        selectedKey.isNotEmpty &&
        !artifacts.any((a) => '${a.arch}|${a.sha}' == selectedKey);
    final hint = artifacts.isEmpty
        ? '暂未读取到该平台的产物索引；可先不指定，安装时自动取最新。'
        : '只记录预期 SHA；安装后若与服务器最新产物不一致会给出提示。不指定则安装时取最新。';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        DropdownButtonFormField<String>(
          key: ValueKey<String>(
            'artifact-$_platform-${widget.initial?.id ?? ''}',
          ),
          initialValue: selectedKey,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: '分身构建产物',
            border: OutlineInputBorder(),
            isDense: true,
          ),
          items: <DropdownMenuItem<String>>[
            const DropdownMenuItem<String>(
              value: '',
              child: Text('不指定（安装时取最新）'),
            ),
            for (final artifact in artifacts)
              DropdownMenuItem<String>(
                value: '${artifact.arch}|${artifact.sha}',
                child: Text(_artifactLabel(artifact)),
              ),
            if (missingSelected)
              DropdownMenuItem<String>(
                value: selectedKey,
                child: Text(
                  '${_expectedArtifact!.arch.toUpperCase()} · '
                  '${_expectedArtifact!.shortSha}（已不在服务器最新列表）',
                ),
              ),
          ],
          onChanged: (value) {
            setState(() {
              if (value == null || value.isEmpty) {
                _expectedArtifact = null;
                return;
              }
              final picked = artifacts
                  .where((a) => '${a.arch}|${a.sha}' == value)
                  .toList();
              if (picked.isNotEmpty) {
                _expectedArtifact = ExpectedArtifact(
                  platform: _platform,
                  arch: picked.first.arch,
                  sha: picked.first.sha,
                );
              } else if (_expectedArtifact != null) {
                final current = _expectedArtifact!;
                _expectedArtifact = ExpectedArtifact(
                  platform: _platform,
                  arch: current.arch,
                  sha: current.sha,
                );
              }
            });
          },
        ),
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: Text(
            hint,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 主终端实例固定全能，只让改名字：其余字段一律沿用原值。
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
                  expectedArtifact: ExpectedArtifact.fromExtra(initial.extra),
                ),
              );
            },
            child: const Text('保存'),
          ),
        ],
      );
    }
    final selected = agentPlatformById(_platform);
    // 已有实例如果落在未实现平台，只允许查看，不允许再改平台。
    final canChangePlatform =
        widget.initial == null || (selected?.ready ?? false);
    return AlertDialog(
      title: Text(widget.initial == null ? '新增分身实例' : '编辑分身实例'),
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
                  // 0008 之前的存量实例平台可能为空：允许查看，不允许新建。
                  if (_platform.isEmpty)
                    const DropdownMenuItem<String>(
                      value: '',
                      enabled: false,
                      child: Text('未指定（旧实例）'),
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
                          setState(() {
                            if (value != _platform) {
                              _platform = value;
                              _expectedArtifact = null;
                            }
                          });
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
              const SizedBox(height: AppSpacing.md),
              _buildArtifactPicker(scheme),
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
              context.showAppMessage('该平台暂无无头 Agent，暂不能创建实例');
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
                expectedArtifact: _expectedArtifact,
              ),
            );
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
