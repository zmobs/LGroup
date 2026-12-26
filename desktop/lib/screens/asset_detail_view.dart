import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/accents.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/core/web_link.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';

class AssetDetailView extends StatefulWidget {
  const AssetDetailView({
    super.key,
    required this.repository,
    required this.entry,
    required this.onBack,
    required this.onFinished,
    this.onChanged,
    this.initialTitle,
    this.initialGroup,
    this.availableGroups = const <String>{},
  });

  final PasswordRepository repository;
  final PasswordEntry? entry;

  /// 新建时预填的服务名称（从某个服务分组里「添加账号」进入时使用）。
  final String? initialTitle;

  /// 新建时预填的凭据分组（从某个分组的服务里「添加账号」进入时使用）。
  final String? initialGroup;

  /// 当前已存在的分组名，供分组输入框下方快速选用。
  final Set<String> availableGroups;

  final VoidCallback onBack;
  final VoidCallback onFinished;
  final VoidCallback? onChanged;

  @override
  State<AssetDetailView> createState() => _AssetDetailViewState();
}

/// 一条自定义选项的编辑草稿；控制器由列表持有，随行增删一起释放。
///
/// [secret] 为 true 的是密钥项：值允许多行（PEM / 证书 / 长令牌），列表里默认
/// 收起。
class _OptionDraft {
  _OptionDraft({
    String key = '',
    String value = '',
    this.secret = false,
    this.cliReadable = false,
  }) : keyController = TextEditingController(text: key),
       valueController = TextEditingController(text: value);

  final TextEditingController keyController;
  final TextEditingController valueController;
  final bool secret;

  /// 是否允许本机 CLI 读取这一项；密码字段不在此列。
  bool cliReadable;

  /// 密钥项是否展开。放在草稿上而不是行内部，保存校验失败时页面能直接把
  /// 出问题的那一行摊开，用户不用自己去找。
  bool expanded = false;

  void dispose() {
    keyController.dispose();
    valueController.dispose();
  }
}

class _AssetDetailViewState extends State<AssetDetailView> {
  late final TextEditingController _titleController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;
  late final TextEditingController _notesController;
  late final TextEditingController _phoneController;
  late final TextEditingController _emailController;
  late final TextEditingController _websiteController;
  late final TextEditingController _groupController;
  final FocusNode _titleFocus = FocusNode();
  final List<_OptionDraft> _optionDrafts = <_OptionDraft>[];

  late final DateTime _createdAt;
  DateTime _updatedAt = DateTime.now();
  bool _obscure = true;
  bool _saving = false;
  bool _deleting = false;

  /// 服务名称为空时的错误提示，贴着输入框显示（页面级表单用 errorText）。
  String? _titleError;

  bool get _isNew => widget.entry == null;

  @override
  void initState() {
    super.initState();
    final entry = widget.entry;
    _titleController = TextEditingController(
      text: entry?.title ?? widget.initialTitle ?? '',
    );
    _usernameController = TextEditingController(text: entry?.username ?? '');
    _passwordController = TextEditingController(text: entry?.password ?? '');
    _notesController = TextEditingController(text: entry?.notes ?? '');
    _phoneController = TextEditingController(text: entry?.phone ?? '');
    _emailController = TextEditingController(text: entry?.email ?? '');
    _websiteController = TextEditingController(text: entry?.website ?? '');
    _groupController = TextEditingController(
      text: entry?.group ?? widget.initialGroup ?? '',
    );
    for (final option in entry?.options ?? const <PasswordOption>[]) {
      _optionDrafts.add(
        _OptionDraft(
          key: option.key,
          value: option.value,
          secret: option.secret,
          cliReadable: option.cliReadable,
        ),
      );
    }
    _createdAt = entry?.createdAt ?? DateTime.now();
    _updatedAt = entry?.updatedAt ?? _createdAt;

    if (_isNew) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _titleFocus.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _notesController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _websiteController.dispose();
    _groupController.dispose();
    for (final draft in _optionDrafts) {
      draft.dispose();
    }
    _titleFocus.dispose();
    super.dispose();
  }

  List<PasswordOption> _draftOptions() => [
    for (final draft in _optionDrafts)
      if (draft.keyController.text.trim().isNotEmpty)
        PasswordOption(
          key: draft.keyController.text.trim(),
          value: draft.secret
              ? normalizeSecretText(draft.valueController.text)
              : draft.valueController.text,
          secret: draft.secret,
          cliReadable: draft.cliReadable,
        ),
  ];

  bool _sameOptions(List<PasswordOption> a, List<PasswordOption> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var index = 0; index < a.length; index++) {
      if (a[index].key != b[index].key ||
          a[index].value != b[index].value ||
          a[index].secret != b[index].secret ||
          a[index].cliReadable != b[index].cliReadable) {
        return false;
      }
    }
    return true;
  }

  bool get _hasChanges {
    final entry = widget.entry;
    final options = _draftOptions();
    if (entry == null) {
      return _titleController.text.trim() !=
              (widget.initialTitle ?? '').trim() ||
          _usernameController.text.trim().isNotEmpty ||
          _passwordController.text.isNotEmpty ||
          _notesController.text.trim().isNotEmpty ||
          _phoneController.text.trim().isNotEmpty ||
          _emailController.text.trim().isNotEmpty ||
          _websiteController.text.trim().isNotEmpty ||
          _groupController.text.trim() != (widget.initialGroup ?? '').trim() ||
          options.isNotEmpty;
    }
    return _titleController.text.trim() != entry.title ||
        _usernameController.text.trim() != entry.username ||
        _passwordController.text != entry.password ||
        _notesController.text.trim() != entry.notes ||
        _phoneController.text.trim() != entry.phone ||
        _emailController.text.trim() != entry.email ||
        _websiteController.text.trim() != entry.website ||
        _groupController.text.trim() != entry.group ||
        !_sameOptions(options, entry.options);
  }

  Future<void> _handleBack() async {
    if (_saving || _deleting) {
      return;
    }
    if (!_hasChanges) {
      widget.onBack();
      return;
    }

    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('放弃未保存的修改？'),
          content: const Text('当前填写的内容还没有保存，返回后将会丢失。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('继续编辑'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error,
                foregroundColor: Theme.of(dialogContext).colorScheme.onError,
              ),
              child: const Text('放弃修改'),
            ),
          ],
        );
      },
    );

    if (discard == true) {
      widget.onBack();
    }
  }

  Future<void> _save() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _titleError = '请先填写服务名称');
      _titleFocus.requestFocus();
      return;
    }

    for (final draft in _optionDrafts) {
      if (!draft.secret) {
        continue;
      }
      final label = draft.keyController.text.trim();
      if (label.isEmpty && draft.valueController.text.trim().isEmpty) {
        continue;
      }
      final issue = draft.valueController.text.trim().isEmpty
          ? '还没有粘贴密钥内容'
          : secretTextIssue(draft.valueController.text);
      if (issue != null) {
        draft.expanded = true;
        setState(() {});
        context.showAppError(label.isEmpty ? issue : '「$label」$issue');
        return;
      }
    }

    setState(() => _saving = true);
    final now = DateTime.now();
    final entry = PasswordEntry(
      id: widget.entry?.id,
      title: title,
      username: _usernameController.text.trim(),
      password: _passwordController.text,
      notes: _notesController.text.trim(),
      phone: _phoneController.text.trim(),
      email: _emailController.text.trim(),
      website: _websiteController.text.trim(),
      group: _groupController.text.trim(),
      options: _draftOptions(),
      ownerPlugin: widget.entry?.ownerPlugin ?? '',
      createdAt: _createdAt,
      updatedAt: now,
    );

    try {
      if (entry.id == null) {
        await widget.repository.insert(entry);
      } else {
        await widget.repository.update(entry);
      }
      if (!mounted) {
        return;
      }
      _updatedAt = now;
      widget.onChanged?.call();
      _showMessage('已保存「$title」的账号');
      widget.onFinished();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '保存账号失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() => _saving = false);
      context.showAppError('保存失败：$error');
    }
  }

  Future<void> _delete() async {
    final entry = widget.entry;
    if (entry == null || entry.id == null) {
      widget.onBack();
      return;
    }

    final confirmed = await showAppConfirm(
      context,
      title: '删除这个账号？',
      message: '「${entry.title}」下的这个账号将被永久删除，此操作无法撤销。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }

    setState(() => _deleting = true);
    try {
      await widget.repository.delete(entry.id!);
      if (!mounted) {
        return;
      }
      widget.onChanged?.call();
      _showMessage('已删除「${entry.title}」的账号');
      widget.onFinished();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '删除账号失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() => _deleting = false);
      context.showAppError('删除失败：$error');
    }
  }

  Future<void> _copyPassword() async {
    final password = _passwordController.text;
    if (password.isEmpty) {
      context.showAppError('还没有可复制的密码');
      return;
    }
    await Clipboard.setData(ClipboardData(text: password));
    _showMessage('密码已复制到剪贴板');
  }

  void _generatePassword() {
    const chars =
        'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#\$%^&*()-_=+';
    final random = Random.secure();
    final password = List.generate(
      16,
      (_) => chars[random.nextInt(chars.length)],
    ).join();
    _passwordController.text = password;
    setState(() => _obscure = false);
    _showMessage('已生成新密码，保存后生效');
  }

  void _showMessage(String message) => context.showAppMessage(message);

  void _addOption({bool secret = false}) {
    setState(() => _optionDrafts.add(_OptionDraft(secret: secret)));
  }

  /// 用系统浏览器打开填写的网站主页。
  Future<void> _openWebsite() async {
    final raw = _websiteController.text.trim();
    if (raw.isEmpty) {
      context.showAppError('还没有填写网站主页');
      return;
    }
    final uri = parseWebLink(raw);
    if (uri == null) {
      context.showAppError('网站主页格式不正确，请填写完整网址');
      return;
    }
    final opened = await openWebLink(raw);
    if (!opened && mounted) {
      context.showAppError('无法打开浏览器，请手动访问 $raw');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                onPressed: _saving || _deleting ? null : _handleBack,
                icon: const Icon(Icons.arrow_back_rounded, size: 20),
                style: IconButton.styleFrom(
                  backgroundColor: scheme.surfaceContainerHigh,
                  foregroundColor: scheme.onSurfaceVariant,
                ),
                tooltip: '返回',
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _isNew ? '新建密码' : '密码详情',
                      style: TextStyle(
                        fontSize: AppTextSizes.headline,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.4,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _isNew ? '填写服务名称、账号与联系方式，保存到本地' : '修改后点击保存即可生效',
                      style: TextStyle(
                        fontSize: AppTextSizes.body,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                      ),
                    ),
                  ],
                ),
              ),
              if (!_isNew)
                TextButton.icon(
                  onPressed: _saving || _deleting ? null : _delete,
                  style: TextButton.styleFrom(foregroundColor: scheme.error),
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('删除'),
                ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: _saving || _deleting ? null : _save,
                icon: _saving
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.onPrimary,
                        ),
                      )
                    : const Icon(Icons.check_rounded, size: 18),
                label: Text(_saving ? '保存中…' : '保存'),
              ),
            ],
          ),
          const SizedBox(height: 22),
          Expanded(
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: _buildForm(scheme),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildForm(ColorScheme scheme) {
    final accent = accentColorFor(_titleController.text, scheme);

    return Container(
      padding: const EdgeInsets.all(26),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Text(
                  initialFor(_titleController.text),
                  style: TextStyle(
                    fontSize: AppTextSizes.display,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _FieldLabel('服务名称'),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _titleController,
                      focusNode: _titleFocus,
                      onChanged: (_) => setState(() {
                        if (_titleError != null &&
                            _titleController.text.trim().isNotEmpty) {
                          _titleError = null;
                        }
                      }),
                      style: const TextStyle(
                        fontSize: AppTextSizes.heading,
                        fontWeight: FontWeight.w700,
                      ),
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        hintText: '例如：GitHub',
                        errorText: _titleError,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
          const _FieldLabel('网站主页'),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _websiteController,
                  textInputAction: TextInputAction.next,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    hintText: '例如：https://github.com',
                    prefixIcon: Icon(Icons.language_rounded, size: 19),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _ActionIconButton(
                icon: Icons.open_in_new_rounded,
                tooltip: '打开网站主页',
                onTap: _openWebsite,
              ),
            ],
          ),
          const SizedBox(height: 20),
          const _FieldLabel('分组'),
          const SizedBox(height: 6),
          TextField(
            controller: _groupController,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              hintText: '选填，例如：工作 / 云服务',
              prefixIcon: Icon(Icons.category_outlined, size: 19),
            ),
          ),
          if (widget.availableGroups.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final group in widget.availableGroups.toList()..sort())
                  ActionChip(
                    label: Text(group),
                    tooltip: '使用分组「$group」',
                    onPressed: () =>
                        setState(() => _groupController.text = group),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 20),
          const _FieldLabel('账号'),
          const SizedBox(height: 6),
          TextField(
            controller: _usernameController,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              hintText: '登录账号或用户名',
              prefixIcon: Icon(Icons.person_outline_rounded, size: 19),
            ),
          ),
          const SizedBox(height: 20),
          const _FieldLabel('手机号'),
          const SizedBox(height: 6),
          TextField(
            controller: _phoneController,
            textInputAction: TextInputAction.next,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              hintText: '选填',
              prefixIcon: Icon(Icons.smartphone_rounded, size: 19),
            ),
          ),
          const SizedBox(height: 20),
          const _FieldLabel('邮箱'),
          const SizedBox(height: 6),
          TextField(
            controller: _emailController,
            textInputAction: TextInputAction.next,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              hintText: '选填',
              prefixIcon: Icon(Icons.alternate_email_rounded, size: 19),
            ),
          ),
          const SizedBox(height: 20),
          const _FieldLabel('密码'),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _passwordController,
                  obscureText: _obscure,
                  enableSuggestions: false,
                  autocorrect: false,
                  style: TextStyle(
                    fontSize: AppTextSizes.titleLarge,
                    letterSpacing: _obscure ? 2 : 0,
                  ),
                  decoration: const InputDecoration(
                    hintText: '输入或生成一个密码',
                    prefixIcon: Icon(Icons.lock_outline_rounded, size: 19),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _ActionIconButton(
                icon: _obscure
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                tooltip: _obscure ? '显示密码' : '隐藏密码',
                onTap: () => setState(() => _obscure = !_obscure),
              ),
              const SizedBox(width: 8),
              _ActionIconButton(
                icon: Icons.copy_rounded,
                tooltip: '复制密码',
                onTap: _copyPassword,
              ),
              const SizedBox(width: 8),
              _ActionIconButton(
                icon: Icons.autorenew_rounded,
                tooltip: '生成随机密码',
                onTap: _generatePassword,
              ),
            ],
          ),
          const SizedBox(height: 20),
          const _FieldLabel('备注'),
          const SizedBox(height: 6),
          TextField(
            controller: _notesController,
            maxLines: 6,
            minLines: 4,
            style: const TextStyle(fontSize: AppTextSizes.title, height: 1.6),
            decoration: const InputDecoration(hintText: '安全问题、关联邮箱、使用说明…'),
          ),
          const SizedBox(height: 22),
          Divider(color: scheme.outlineVariant.withValues(alpha: 0.4)),
          const SizedBox(height: 8),
          Row(
            children: [
              const Expanded(child: _FieldLabel('自定义选项')),
              TextButton.icon(
                onPressed: () => _addOption(secret: true),
                icon: const Icon(Icons.vpn_key_outlined, size: 16),
                label: const Text('添加密钥'),
              ),
              TextButton.icon(
                onPressed: _addOption,
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('添加选项'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'key-value 附加配置（例如 API 地址、令牌），默认仅在本机保管。\n'
            '「密钥」是多行长文本（PEM 私钥、证书、长令牌），列表里默认收起。\n'
            '点击行尾终端图标可允许本机 CLI 只读；密码字段永不开放，密钥项只能由 5 分钟 secret keypass 读取。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              height: 1.5,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(height: 12),
          if (_optionDrafts.isEmpty)
            Text(
              '还没有自定义选项。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            )
          else
            for (var index = 0; index < _optionDrafts.length; index++) ...[
              _OptionRow(
                draft: _optionDrafts[index],
                onRemove: () => setState(() {
                  final draft = _optionDrafts.removeAt(index);
                  draft.dispose();
                }),
                onChanged: () => setState(() {}),
              ),
              if (index < _optionDrafts.length - 1) const SizedBox(height: 10),
            ],
          const SizedBox(height: 22),
          Divider(color: scheme.outlineVariant.withValues(alpha: 0.4)),
          const SizedBox(height: 14),
          Wrap(
            spacing: 24,
            runSpacing: 8,
            children: [
              _MetaText(
                icon: Icons.schedule_rounded,
                text: '创建于 ${formatDateTime(_createdAt)}',
              ),
              _MetaText(
                icon: Icons.update_rounded,
                text: '更新于 ${formatDateTime(_updatedAt)}',
              ),
              const _MetaText(
                icon: Icons.computer_rounded,
                text: '本地 SQLCipher 加密',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: AppTextSizes.body,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant
            .withValues(alpha: 0.8),
      ),
    );
  }
}

/// 自定义选项的一行：名称、值（可打码）与删除按钮。
///
/// 密钥项（[PasswordOption.secret]）换一种排版：值是长文本，默认收起，只显示
/// 行数与字节数，展开后才能编辑或从文件导入。
class _OptionRow extends StatefulWidget {
  const _OptionRow({
    required this.draft,
    required this.onRemove,
    required this.onChanged,
  });

  final _OptionDraft draft;
  final VoidCallback onRemove;
  final VoidCallback onChanged;

  @override
  State<_OptionRow> createState() => _OptionRowState();
}

class _OptionRowState extends State<_OptionRow> {
  bool _obscure = true;
  bool _reading = false;

  @override
  void initState() {
    super.initState();
    // 新建的空密钥项直接展开（省一次点击），已有内容的默认收起。
    widget.draft.expanded =
        widget.draft.secret && widget.draft.valueController.text.trim().isEmpty;
  }

  /// 密钥内容的行数与字节数，收起时展示，展开时做尺寸提示。
  String get _secretSummary {
    final text = normalizeSecretText(widget.draft.valueController.text);
    if (text.isEmpty) {
      return '还没有内容';
    }
    final lines = '\n'.allMatches(text).length + 1;
    return '$lines 行 · ${utf8.encode(text).length} 字节';
  }

  Widget _keyField(String hint) {
    return TextField(
      controller: widget.draft.keyController,
      textInputAction: TextInputAction.next,
      style: const TextStyle(fontSize: AppTextSizes.body),
      decoration: InputDecoration(
        hintText: hint,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
      ),
    );
  }

  Future<void> _importSecretFile() async {
    setState(() => _reading = true);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
      );
      if (result == null || result.files.isEmpty) {
        return;
      }
      final path = result.files.single.path;
      if (path == null) {
        return;
      }
      final file = File(path);
      if (await file.length() > 256 * 1024) {
        if (mounted) {
          context.showAppError('这个文件太大，密钥文件通常只有几 KB');
        }
        return;
      }
      final text = normalizeSecretText(await file.readAsString());
      if (!mounted) {
        return;
      }
      widget.draft.valueController.text = text;
      setState(() => widget.draft.expanded = true);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Vault',
        '读取密钥文件失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('无法读取该文件：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _reading = false);
      }
    }
  }

  void _toggleCliReadable() {
    setState(() => widget.draft.cliReadable = !widget.draft.cliReadable);
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.75);

    if (widget.draft.secret) {
      return _buildSecret(scheme, muted);
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(flex: 2, child: _keyField('名称，例如 api_token')),
        const SizedBox(width: 8),
        Expanded(
          flex: 3,
          child: TextField(
            controller: widget.draft.valueController,
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            style: const TextStyle(fontSize: AppTextSizes.body),
            decoration: InputDecoration(
              hintText: '值',
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 12,
              ),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 18,
                ),
                color: muted,
                tooltip: _obscure ? '显示值' : '隐藏值',
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: widget.draft.cliReadable
              ? '已允许本机 CLI 读取，点击关闭'
              : '允许本机 CLI 读取这个选项',
          child: IconButton(
            onPressed: _toggleCliReadable,
            icon: Icon(
              widget.draft.cliReadable
                  ? Icons.terminal_rounded
                  : Icons.terminal_outlined,
              size: 18,
            ),
            color: widget.draft.cliReadable ? scheme.primary : muted,
          ),
        ),
        IconButton(
          onPressed: widget.onRemove,
          tooltip: '删除这个选项',
          icon: const Icon(Icons.delete_outline_rounded, size: 18),
          color: scheme.error,
        ),
      ],
    );
  }

  Widget _buildSecret(ColorScheme scheme, Color muted) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(flex: 2, child: _keyField('名称，例如 private_key')),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.vpn_key_outlined,
                      size: 14,
                      color: scheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      widget.draft.cliReadable ? '密钥 · CLI 可读' : '密钥',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                  ],
                ),
              ),
              Tooltip(
                message: widget.draft.cliReadable
                    ? '已允许 CLI 用 5 分钟 secret keypass 读取，点击关闭'
                    : '允许 CLI 用 5 分钟 secret keypass 读取这个密钥项',
                child: IconButton(
                  onPressed: _toggleCliReadable,
                  icon: Icon(
                    widget.draft.cliReadable
                        ? Icons.terminal_rounded
                        : Icons.terminal_outlined,
                    size: 18,
                  ),
                  color: widget.draft.cliReadable ? scheme.primary : muted,
                ),
              ),
              IconButton(
                onPressed: widget.onRemove,
                tooltip: '删除这个密钥项',
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                color: scheme.error,
              ),
            ],
          ),
          if (!widget.draft.expanded)
            Row(
              children: [
                Icon(Icons.lock_outline_rounded, size: 15, color: muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '已收起 · $_secretSummary',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: muted,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => widget.draft.expanded = true),
                  child: const Text('展开编辑'),
                ),
              ],
            )
          else ...[
            const SizedBox(height: 8),
            TextField(
              controller: widget.draft.valueController,
              minLines: 6,
              maxLines: 14,
              enableSuggestions: false,
              autocorrect: false,
              style: const TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.45,
              ),
              decoration: const InputDecoration(
                hintText: '粘贴 PEM 或长文本，例如私钥、证书',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                TextButton.icon(
                  onPressed: _reading ? null : _importSecretFile,
                  icon: const Icon(Icons.file_open_outlined, size: 16),
                  label: Text(_reading ? '读取中…' : '从文件导入'),
                ),
                Expanded(
                  child: Text(
                    _secretSummary,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: muted,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      setState(() => widget.draft.expanded = false),
                  child: const Text('收起'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _ActionIconButton extends StatelessWidget {
  const _ActionIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Tooltip(
      message: tooltip,
      child: Material(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Icon(icon, size: 20, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
    );
  }
}

class _MetaText extends StatelessWidget {
  const _MetaText({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = scheme.onSurfaceVariant.withValues(alpha: 0.65);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 5),
        Text(
          text,
          style: TextStyle(fontSize: AppTextSizes.small, color: color),
        ),
      ],
    );
  }
}
