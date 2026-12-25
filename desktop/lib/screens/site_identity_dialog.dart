import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/services/vault/site_identity.dart';
import 'package:lgroup_app_kit/services/vault/site_identity_store.dart';
import 'package:lgroup_app_kit/services/vault/vault_site_keys.dart';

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
    final parts = <String>[];
    if (_service.isRunning) {
      parts.add('网页通道 127.0.0.1:${_service.boundPort}');
    }
    if (_service.appRunning) {
      parts.add('本机应用通道已开启');
    }
    final error = _service.lastError;
    if (error != null) {
      parts.add(error);
    } else if (!_store.enabled) {
      parts.add('站点身份服务未开启');
    } else if (parts.isEmpty) {
      parts.add('保险箱未解锁，暂时不会监听');
    }
    return parts.join(' · ');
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
        origin: draft.kind == VaultSiteKeyRepository.kindApp
            ? ''
            : draft.origin,
        requireConfirm: draft.requireConfirm,
        kind: draft.kind,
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
          '删除后「${site.name.isEmpty ? (site.isApp ? '本机应用' : site.origin) : site.name}」'
          '在本机不再被信任，网站或应用需要用新的公钥重新配对。',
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
                    _buildAppChannelSection(scheme),
                    const SizedBox(height: AppSpacing.xl),
                    _buildSiteSection(scheme),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      '网站不会拿到私钥或密码。网页站点需与登记来源完全一致；'
                      '本机应用由应用读取端点文件自动接入，首次调用时在本机确认；'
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
              color: (_service.isRunning || _service.appRunning)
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

  Widget _buildAppChannelSection(ColorScheme scheme) {
    final endpointPath = _service.appEndpointPath;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              Icons.desktop_windows_outlined,
              size: 18,
              color: scheme.primary,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '本机应用接入',
                    style: TextStyle(
                      fontSize: AppTextSizes.bodyLarge,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  Text(
                    '桌面软件读取端点文件自动发现端口与令牌，无需填写地址或端口。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            TextButton.icon(
              onPressed: endpointPath == null
                  ? null
                  : () => unawaited(_copyText(endpointPath, '端点文件路径已复制')),
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('复制接入信息'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SelectableText(
                endpointPath ?? '未开启（解锁保险箱并打开上方开关后生成）',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontFamily: 'monospace',
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                '应用首次调用注册接口时会在这里弹确认，允许后自动生成站点密钥。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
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
          subtitle: '网页站点填来源；本机应用由应用自动登记，无需来源。',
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
    this.kind = VaultSiteKeyRepository.kindWeb,
  });

  final String name;
  final String origin;
  final bool requireConfirm;
  final String kind;
}

class _SiteDraftDialog extends StatefulWidget {
  const _SiteDraftDialog();

  @override
  State<_SiteDraftDialog> createState() => _SiteDraftDialogState();
}

class _SiteDraftDialogState extends State<_SiteDraftDialog> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _originController = TextEditingController();
  final FocusNode _originFocus = FocusNode();
  bool _requireConfirm = true;
  String _kind = VaultSiteKeyRepository.kindWeb;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _originController.dispose();
    _originFocus.dispose();
    super.dispose();
  }

  static bool _looksLikeUrl(String value) {
    final lower = value.toLowerCase();
    return lower.startsWith('http://') || lower.startsWith('https://');
  }

  /// 补全协议并归一成 Origin；不是 http(s) 地址时返回 null。
  ///
  /// 用户常直接写 `127.0.0.1:8080`：本机地址补 `http://`，其余补 `https://`。
  static String? _normalizeOriginInput(String raw) {
    var value = raw.trim();
    if (value.isEmpty) {
      return null;
    }
    if (!value.contains('://')) {
      final lower = value.toLowerCase();
      final isLoopback =
          lower.startsWith('127.') ||
          lower.startsWith('localhost') ||
          lower.startsWith('[::1]') ||
          lower.startsWith('::1');
      value = '${isLoopback ? 'http' : 'https'}://$value';
    }
    final origin = VaultSiteKeyRepository.normalizeOrigin(value);
    final uri = Uri.tryParse(origin);
    if (uri == null || uri.host.isEmpty) {
      return null;
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      return null;
    }
    return origin;
  }

  void _submit() {
    var name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '站点名称不能为空');
      return;
    }
    if (_kind == VaultSiteKeyRepository.kindApp) {
      Navigator.of(context).pop(
        _SiteDraft(
          name: name,
          origin: '',
          requireConfirm: _requireConfirm,
          kind: _kind,
        ),
      );
      return;
    }
    var rawOrigin = _originController.text.trim();
    if (rawOrigin.isEmpty && _looksLikeUrl(name)) {
      rawOrigin = name;
      final host = VaultSiteKeyRepository.normalizeOrigin(name)
          .replaceFirst(RegExp(r'^https?://'), '');
      if (host.isNotEmpty) {
        name = host;
      }
    }
    if (rawOrigin.isEmpty) {
      setState(() => _error = '请填写「站点来源」，例如 http://127.0.0.1:8080');
      _originFocus.requestFocus();
      return;
    }
    final origin = _normalizeOriginInput(rawOrigin);
    if (origin == null) {
      setState(() => _error = '来源要写成 http(s)://地址，例如 http://127.0.0.1:8080');
      _originFocus.requestFocus();
      return;
    }
    Navigator.of(context).pop(
      _SiteDraft(
        name: name,
        origin: origin,
        requireConfirm: _requireConfirm,
        kind: _kind,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isApp = _kind == VaultSiteKeyRepository.kindApp;
    return AlertDialog(
      title: const Text('添加站点'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<String>(
              segments: const [
                ButtonSegment<String>(
                  value: VaultSiteKeyRepository.kindWeb,
                  label: Text('网页站点'),
                  icon: Icon(Icons.public_rounded, size: 18),
                ),
                ButtonSegment<String>(
                  value: VaultSiteKeyRepository.kindApp,
                  label: Text('本机应用'),
                  icon: Icon(Icons.desktop_windows_outlined, size: 18),
                ),
              ],
              selected: <String>{_kind},
              onSelectionChanged: (selection) {
                setState(() {
                  _kind = selection.first;
                  _error = null;
                });
              },
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _nameController,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '站点名称',
                hintText: '给这个网站或应用起个名字',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            if (!isApp) ...[
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _originController,
                focusNode: _originFocus,
                decoration: const InputDecoration(
                  labelText: '站点来源',
                  hintText: 'https://book.laizutuan.com',
                  helperText: '浏览器地址栏里的来源；本机调试可填 http://127.0.0.1:8080，不要带路径',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ] else ...[
              const SizedBox(height: AppSpacing.md),
              Text(
                '应用首次调用注册接口时会在本机弹确认，允许后自动生成密钥；'
                '也可以先在应用里发起接入，这里无需填写来源。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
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
    final sourceLabel = site.isApp ? '本机应用（无需来源）' : site.origin;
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
          site.name.isEmpty ? sourceLabel : site.name,
          style: TextStyle(
            fontSize: AppTextSizes.bodyLarge,
            color: scheme.onSurface,
          ),
        ),
        subtitle: Text(
          '$sourceLabel\n站点 ID ${site.id} · 指纹 '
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
