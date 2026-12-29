import 'package:flutter/material.dart';

import '../core/agent_platforms.dart';
import '../core/app_text_styles.dart';
import '../core/design_tokens.dart';
import '../core/satellite_implementations.dart';

import 'package:lgroup_platform_core/platform_core.dart';

import '../models/terminal_slot.dart';

/// 实例编辑结果：新建与编辑共用同一份表单。
class TerminalSlotFormResult {
  const TerminalSlotFormResult({
    required this.label,
    required this.platform,
    required this.implId,
    required this.chatEnabled,
    required this.approvalMode,
    this.arch = '',
    this.allowWriteAuto = false,
    this.allowMediumAuto = false,
  });

  final String label;
  final String platform;

  /// 分身实现 id：新建时选定，编辑时沿用原值（不可改）。
  final String implId;

  /// 架构：空串表示「自动」，安装机自检后取对应产物。
  final String arch;

  final bool chatEnabled;

  /// `confirm` / `auto` / `trust`；主终端实例固定全能，不读这个字段。
  final String approvalMode;

  /// 是否允许自动批准写操作。
  final bool allowWriteAuto;

  /// 是否允许自动批准 L2（部分可逆）写操作。
  final bool allowMediumAuto;
}

/// 新增 / 编辑分身实例。
///
/// 只在「分身」页打开：准入配置（实现、平台、聊天通道、审批模式）属于
/// 分身身份，不属于聊天会话。
///
/// 实现是分身的分发标准件，声明自己支持哪些 `平台 × 架构`：
/// - 平台下拉 = 所选实现支持的平台（桌面三平台口径）；
/// - 实现新建时可选，编辑时锁定（换实现等于换运行时，应重建实例）；
/// - 架构默认「自动」，由安装机自检后取对应产物。
class TerminalSlotEditorDialog extends StatefulWidget {
  const TerminalSlotEditorDialog({
    super.key,
    this.initial,
    this.initialPlatform = '',
    this.nameOnly = false,
    this.implementations = kSatelliteImplementations,
  });

  /// 为空表示新建；非空表示编辑。
  final TerminalSlot? initial;

  /// 新建时预填的平台（从某个席位的「新增」进来就不会选错平台）。
  final String initialPlatform;

  /// 主终端实例：固定全能，只允许改名字。
  final bool nameOnly;

  /// 可选的分身实现；默认为当前软件已注册的实现（v1 只有官方内置）。
  final List<SatelliteImplementation> implementations;

  @override
  State<TerminalSlotEditorDialog> createState() =>
      _TerminalSlotEditorDialogState();
}

class _TerminalSlotEditorDialogState extends State<TerminalSlotEditorDialog> {
  final TextEditingController _label = TextEditingController();
  String? _labelError;
  String? _formError;
  late String _implId;
  late String _platform;
  late String _arch;
  late bool _chatEnabled;
  late String _approvalMode;
  late bool _allowWriteAuto;
  late bool _allowMediumAuto;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _label.text = initial?.label ?? '';
    if (initial != null) {
      _implId = initial.implId;
      _platform = initial.platform;
      _arch = initial.arch;
    } else {
      final impl = _defaultImplementation();
      _implId = impl.id;
      _arch = '';
      _platform =
          widget.initialPlatform.isNotEmpty &&
              impl.supports(widget.initialPlatform)
          ? widget.initialPlatform
          : _defaultPlatformOf(impl);
    }
    _chatEnabled = initial?.chatEnabled ?? true;
    _approvalMode = initial?.approvalMode ?? 'confirm';
    _allowWriteAuto = initial?.allowWriteAuto ?? false;
    _allowMediumAuto = initial?.allowMediumAuto ?? false;
  }

  /// 当前选中的实现。
  ///
  /// 优先用调用方传入的实现列表（分身页传的是产物索引派生的「生效
  /// 实现」）；找不到再查全局注册表——实例引用了未知实现时按官方实现
  /// 展示，不允许静默改写。
  SatelliteImplementation? get _impl {
    for (final implementation in widget.implementations) {
      if (implementation.id == _implId) {
        return implementation;
      }
    }
    return satelliteImplementationById(_implId);
  }

  SatelliteImplementation _defaultImplementation() {
    if (widget.implementations.isEmpty) {
      return kOfficialSatelliteImplementation;
    }
    return widget.implementations.first;
  }

  /// 实现支持的平台按桌面口径排序（macOS → Linux → Windows）。
  static String _defaultPlatformOf(SatelliteImplementation implementation) {
    for (final platform in kSatelliteTerminalPlatforms) {
      if (implementation.supports(platform.id)) {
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

  /// 平台选项：实现支持的平台 + 存量实例当前平台（只读保留）。
  List<TerminalPlatform> _platformOptions(SatelliteImplementation? impl) {
    final options = <TerminalPlatform>[
      for (final platform in kSatelliteTerminalPlatforms)
        if (impl != null && impl.supports(platform.id)) platform,
    ];
    final current = terminalPlatformById(_platform);
    if (_platform.isNotEmpty &&
        current != null &&
        !options.any((platform) => platform.id == current.id)) {
      options.add(current);
    }
    return options;
  }

  /// 平台是否还能改：新建可改；编辑只允许在实现支持的平台之间改。
  bool get _canChangePlatform {
    final impl = _impl;
    if (impl == null) {
      return false;
    }
    if (widget.initial == null) {
      return true;
    }
    return _platformOptions(impl).length > 1;
  }

  String _platformHint(SatelliteImplementation? impl) {
    if (_platform.isEmpty) {
      return '';
    }
    if (impl != null && !impl.supports(_platform)) {
      return '当前实现不支持 ${terminalPlatformById(_platform)?.label ?? _platform}；'
          '旧实例可保留查看，新建请换一个平台。';
    }
    final platform = agentPlatformById(_platform);
    if (platform == null) {
      return '';
    }
    if (!platform.ready) {
      return platform.reason;
    }
    return platform.installHint.isEmpty
        ? ''
        : 'Agent 安装：${platform.installHint}';
  }

  /// 平台支持面之外的第二行提示：该平台另有带界面的分身产物（app）。
  String _uiArtifactHint(SatelliteImplementation? impl) {
    if (_platform.isEmpty ||
        impl == null ||
        !impl.supports(_platform) ||
        !impl.hasAppFor(_platform)) {
      return '';
    }
    return '该平台另有带界面的分身产物（app），可从「最新产物」下载分身界面。';
  }

  /// 平台被实现支持时，架构下拉取该实现的架构矩阵；
  /// 只有一个架构时不占位（例如官方 Windows 只有 x64）。
  List<String> _archOptions(SatelliteImplementation? impl) {
    if (impl == null || _platform.isEmpty) {
      return const <String>[];
    }
    return impl.archesFor(_platform);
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
                onChanged: (_) {
                  if (_labelError != null) {
                    setState(() => _labelError = null);
                  }
                },
                decoration: InputDecoration(
                  labelText: '名称',
                  helperText: '同时作为机器人名和聊天通道名',
                  errorText: _labelError,
                  border: const OutlineInputBorder(),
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
                setState(() => _labelError = '请填写终端名称');
                return;
              }
              Navigator.of(context).pop(
                TerminalSlotFormResult(
                  label: label,
                  platform: initial.platform,
                  implId: initial.implId,
                  arch: initial.arch,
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
    final impl = _impl;
    final platformOptions = _platformOptions(impl);
    final archOptions = _archOptions(impl);
    final showArchField = archOptions.length > 1;
    final platformHint = _platformHint(impl);
    final uiArtifactHint = _uiArtifactHint(impl);
    final platformSupported =
        impl != null && (_platform.isEmpty || impl.supports(_platform));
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
                onChanged: (_) {
                  if (_labelError != null) {
                    setState(() => _labelError = null);
                  }
                },
                decoration: InputDecoration(
                  labelText: '名称',
                  hintText: '例如：Mac mini',
                  errorText: _labelError,
                  border: const OutlineInputBorder(),
                  isDense: true,
                  helperText: '同时作为机器人名和聊天通道名',
                ),
                autofocus: true,
              ),
              const SizedBox(height: AppSpacing.md),
              DropdownButtonFormField<String>(
                initialValue: _implId,
                decoration: const InputDecoration(
                  labelText: '分身实现',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: <DropdownMenuItem<String>>[
                  for (final implementation in widget.implementations)
                    DropdownMenuItem<String>(
                      value: implementation.id,
                      child: Text(
                        implementation.isBuiltin
                            ? implementation.name
                            : '${implementation.name}（自注册）',
                      ),
                    ),
                  if (impl == null)
                    DropdownMenuItem<String>(
                      value: _implId,
                      enabled: false,
                      child: Text('未知实现（$_implId）'),
                    ),
                ],
                // 实现在新建时选定，编辑时不可更改：换实现等于换运行时。
                onChanged: widget.initial == null
                    ? (value) {
                        if (value == null || value == _implId) {
                          return;
                        }
                        final next = satelliteImplementationById(value);
                        setState(() {
                          _implId = value;
                          _arch = '';
                          if (next != null && !next.supports(_platform)) {
                            _platform = _defaultPlatformOf(next);
                          }
                        });
                      }
                    : null,
              ),
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(
                  widget.initial == null
                      ? '实现是分身的分发标准件，决定可选的平台与架构；保存后不可更改。'
                      : '实现已固定；如需更换，请删除后重建实例。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              DropdownButtonFormField<String>(
                initialValue: _platform.isEmpty ? '' : _platform,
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
                  for (final platform in platformOptions)
                    DropdownMenuItem<String>(
                      value: platform.id,
                      child: Text(platform.label),
                    ),
                ],
                onChanged: _canChangePlatform
                    ? (value) {
                        if (value == null || value == _platform) {
                          return;
                        }
                        setState(() {
                          _platform = value;
                          final arches =
                              impl?.archesFor(value) ?? const <String>[];
                          if (_arch.isNotEmpty && !arches.contains(_arch)) {
                            _arch = '';
                          }
                        });
                      }
                    : null,
              ),
              if (platformHint.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    platformHint,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: platformSupported
                          ? scheme.onSurfaceVariant
                          : scheme.error,
                    ),
                  ),
                ),
              if (uiArtifactHint.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    uiArtifactHint,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (showArchField) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                DropdownButtonFormField<String>(
                  initialValue: _arch,
                  decoration: const InputDecoration(
                    labelText: '架构',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: <DropdownMenuItem<String>>[
                    const DropdownMenuItem<String>(
                      value: '',
                      child: Text('自动（安装机自检）'),
                    ),
                    for (final arch in archOptions)
                      DropdownMenuItem<String>(
                        value: arch,
                        child: Text(satelliteArchLabel(arch)),
                      ),
                  ],
                  onChanged: (value) => setState(() => _arch = value ?? ''),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    '自动时由安装机上报的架构决定下载哪一份产物；'
                    '为别的机器准备安装包时可手动指定。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              if (_formError != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    _formError!,
                    style: AppTextStyles.small(scheme)
                        .copyWith(color: scheme.error),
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
            if (label.isEmpty) {
              setState(() => _labelError = '请填写分身名称');
              return;
            }
            if (impl == null) {
              setState(() => _formError = '该分身实现未注册，不能创建实例');
              return;
            }
            final keepExistingPlatform =
                widget.initial != null && widget.initial!.platform == _platform;
            if (_platform.isEmpty ||
                (!impl.supports(_platform) && !keepExistingPlatform)) {
              setState(() => _formError = '该实现不支持所选平台，请重新选择');
              return;
            }
            if (_arch.isNotEmpty &&
                !impl.archesFor(_platform).contains(_arch)) {
              setState(() => _formError = '该实现不支持所选架构，请重新选择');
              return;
            }
            Navigator.of(context).pop(
              TerminalSlotFormResult(
                label: label,
                platform: _platform,
                implId: impl.id,
                arch: _arch,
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
