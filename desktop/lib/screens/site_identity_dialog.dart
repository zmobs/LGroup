import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:dobuilder_app_kit/core/app_confirm.dart';
import 'package:dobuilder_app_kit/core/app_feedback.dart';
import 'package:dobuilder_app_kit/core/app_logger.dart';
import 'package:dobuilder_app_kit/core/design_tokens.dart';
import 'package:dobuilder_app_kit/services/vault/site_identity.dart';
import 'package:dobuilder_app_kit/services/vault/site_identity_store.dart';
import 'package:dobuilder_app_kit/services/vault/vault_site_keys.dart';

/// 打开「站点身份」设置：管理本机站点密钥与本地签名服务。
Future<void> showSiteIdentityDialog(
  BuildContext context, {
  required Directory dataDirectory,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => SiteIdentityDialog(dataDirectory: dataDirectory),
  );
}

/// 站点身份设置弹窗。
///
/// 只管理「用保险箱站点私钥给网页登录签名」：本站点密钥、监听开关和端口。
/// 不再提供账号密码读取、访问令牌或对外发放字段。
class SiteIdentityDialog extends StatefulWidget {
  const SiteIdentityDialog({super.key, required this.dataDirectory});

  final Directory dataDirectory;

  @override
  State<SiteIdentityDialog> createState() => _SiteIdentityDialogState();
}

class _SiteIdentityDialogState extends State<SiteIdentityDialog> {
  final SiteIdentityStore _store = SiteIdentityStore.instance;
  final SiteIdentityService _service = SiteIdentityService.instance;
  final TextEditingController _portController = TextEditingController();

  List<VaultSiteKey> _sites = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _portController.text = '${_store.port}';
    _store.addListener(_onStoreChanged);
    unawaited(_prepare());
  }

  @override
  void dispose() {
    _store.removeListener(_onStoreChanged);
    _portController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _prepare() async {
    if (!_store.isReady) {
      await _store.init(widget.dataDirectory);
    }
    await _loadSites();
  }

  Future<void> _loadSites() async {
    final repository = _service.siteKeys;
    if (repository == null) {
      if (mounted) {
        setState(() => _sites = const []);
      }
      return;
    }
    final sites = await repository.list();
    if (mounted) {
      setState(() => _sites = sites);
    }
  }

  String get _statusText {
    if (_service.isRunning) {
      return '正在监听 127.0.0.1:${_service.boundPort}';
    }
    final error = _service.lastError;
    if (error != null) {
      return error;
    }
    if (!_store.enabled) {
      return '站点身份服务未开启';
    }
    return '保险箱未解锁，暂时不会监听';
  }

  Future<void> _setEnabled(bool enabled) async {
    await _store.setEnabled(enabled);
    await _applySettings();
  }

  Future<void> _savePort() async {
    final port = int.tryParse(_portController.text.trim());
    if (port == null || port < 1024 || port > 65535) {
      context.showAppError('端口需在 1024 到 65535 之间');
      return;
    }
    final accepted = await _store.setPort(port);
    if (!mounted) {
      return;
    }
    if (!accepted) {
      context.showAppError('端口需在 1024 到 65535 之间');
      return;
    }
    await _applySettings();
  }

  Future<void> _applySettings() async {
    setState(() => _busy = true);
    final error = await _service.applySettings();
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    if (error != null) {
      context.showAppError(error);
    } else if (_service.isRunning) {
      context.showAppMessage('站点身份服务已按当前配置重启');
    }
  }

  Future<void> _addSite() async {
    final repository = _service.siteKeys;
    if (repository == null) {
      context.showAppError('请先解锁保险箱，再添加站点');
      return;
    }
    final draft = await showDialog<_SiteDraft>(
      context: context,
      builder: (_) => const _SiteDraftDialog(),
    );
    if (draft == null || !mounted) {
      return;
    }
    try {
      final site = await repository.create(
        name: draft.name,
        origin: draft.origin,
        requireConfirm: draft.requireConfirm,
      );
      await _loadSites();
      if (!mounted) {
        return;
      }
      await _copyText(site.publicKey, '公钥已复制，粘贴到网站后台即可');
      AppLogger.instance.info('SiteIdentity', '新增站点：${site.name}（${site.id}）');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'SiteIdentity',
        '新增站点失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('新增站点失败，请查看运行日志');
      }
    }
  }

  Future<void> _deleteSite(VaultSiteKey site) async {
    final repository = _service.siteKeys;
    if (repository == null) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '删除站点',
      message:
          '删除后「${site.name.isEmpty ? site.origin : site.name}」在本机不再被信任，'
          '网站需要用新的公钥重新配对。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await repository.delete(site.id);
    await _loadSites();
    if (mounted) {
      context.showAppMessage('已删除站点');
    }
  }

  Future<void> _copyText(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      context.showAppMessage(message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppSpacing.xxl),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(scheme),
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildSwitchSection(scheme),
                    const SizedBox(height: AppSpacing.xl),
                    _buildSiteSection(scheme),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      '网站不会拿到私钥或密码。页面来源需与站点登记完全一致；'
                      '每次签名可按站点要求在本机确认。',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
      ),
      child: Row(
        children: [
          Icon(Icons.verified_user_outlined, size: 20, color: scheme.primary),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '站点身份',
                  style: TextStyle(
                    fontSize: AppTextSizes.titleLarge,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  '用保险箱里的站点密钥登录你自建的网站',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close_rounded),
            tooltip: '关闭',
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _buildSwitchSection(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _store.enabled,
          title: const Text('允许站点身份签名'),
          subtitle: Text(
            _statusText,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: _service.isRunning
                  ? scheme.primary
                  : scheme.onSurfaceVariant,
            ),
          ),
          onChanged: _busy ? null : (value) => unawaited(_setEnabled(value)),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _portController,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: '端口',
                  helperText: '默认 47821，网站配置里的签名地址要使用同一端口',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            FilledButton.tonal(
              onPressed: _busy ? null : () => unawaited(_savePort()),
              child: const Text('保存端口'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSiteSection(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionHeader(
          scheme: scheme,
          icon: Icons.public_rounded,
          title: '登录站点',
          subtitle: '把站点 ID 和公钥填到网站服务端配置；私钥只保留在本机。',
          actionLabel: '添加站点',
          onAction: () => unawaited(_addSite()),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (_sites.isEmpty)
          _EmptyHint(scheme: scheme, text: '还没有登记站点。')
        else
          for (final site in _sites)
            _SiteTile(
              scheme: scheme,
              site: site,
              onCopyKey: () =>
                  unawaited(_copyText(site.publicKey, '公钥已复制，粘贴到网站后台即可')),
              onCopyId: () =>
                  unawaited(_copyText(site.id, '站点 ID 已复制，粘贴到网站配置即可')),
              onDelete: () => unawaited(_deleteSite(site)),
            ),
      ],
    );
  }
}

class _SiteDraft {
  const _SiteDraft({
    required this.name,
    required this.origin,
    required this.requireConfirm,
  });

  final String name;
  final String origin;
  final bool requireConfirm;
}

class _SiteDraftDialog extends StatefulWidget {
  const _SiteDraftDialog();

  @override
  State<_SiteDraftDialog> createState() => _SiteDraftDialogState();
}

class _SiteDraftDialogState extends State<_SiteDraftDialog> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _originController = TextEditingController();
  bool _requireConfirm = true;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _originController.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _nameController.text.trim();
    final origin = VaultSiteKeyRepository.normalizeOrigin(
      _originController.text,
    );
    if (name.isEmpty) {
      setState(() => _error = '站点名称不能为空');
      return;
    }
    if (!origin.startsWith('http://') && !origin.startsWith('https://')) {
      setState(() => _error = '来源要写成 https://你的域名');
      return;
    }
    Navigator.of(context).pop(
      _SiteDraft(name: name, origin: origin, requireConfirm: _requireConfirm),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('添加站点'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _nameController,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '站点名称',
                hintText: '给这个网站起个名字',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _originController,
              decoration: const InputDecoration(
                labelText: '站点来源',
                hintText: 'https://book.laizutuan.com',
                helperText: '浏览器地址栏里的 Origin，不要带路径或结尾斜杠',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _requireConfirm,
              title: const Text('每次签名都询问'),
              subtitle: Text(
                '关闭后该站点可以静默签名，登录更快',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              onChanged: (value) => setState(() => _requireConfirm = value),
            ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.error,
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('生成密钥')),
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.scheme,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.onAction,
  });

  final ColorScheme scheme;
  final IconData icon;
  final String title;
  final String subtitle;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: scheme.primary),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: AppTextSizes.bodyLarge,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        TextButton.icon(
          onPressed: onAction,
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(actionLabel),
        ),
      ],
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.scheme, required this.text});

  final ColorScheme scheme;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _SiteTile extends StatelessWidget {
  const _SiteTile({
    required this.scheme,
    required this.site,
    required this.onCopyKey,
    required this.onCopyId,
    required this.onDelete,
  });

  final ColorScheme scheme;
  final VaultSiteKey site;
  final VoidCallback onCopyKey;
  final VoidCallback onCopyId;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        title: Text(
          site.name.isEmpty ? site.origin : site.name,
          style: TextStyle(
            fontSize: AppTextSizes.bodyLarge,
            color: scheme.onSurface,
          ),
        ),
        subtitle: Text(
          '${site.origin}\n站点 ID ${site.id} · 指纹 '
          '${VaultSiteKeyRepository.fingerprint(site.publicKey)}'
          '${site.requireConfirm ? '' : ' · 静默签名'}',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            color: scheme.onSurfaceVariant,
            fontFamily: 'monospace',
          ),
        ),
        isThreeLine: true,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.badge_outlined, size: 18),
              tooltip: '复制站点 ID',
              onPressed: onCopyId,
            ),
            IconButton(
              icon: const Icon(Icons.copy_rounded, size: 18),
              tooltip: '复制公钥',
              onPressed: onCopyKey,
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline_rounded, size: 18),
              tooltip: '删除站点',
              onPressed: onDelete,
            ),
          ],
        ),
      ),
    );
  }
}
