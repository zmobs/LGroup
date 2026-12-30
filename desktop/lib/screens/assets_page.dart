import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_app_kit/models/vault_basis.dart';
import 'package:lgroup_app_kit/services/vault/vault_folder_service.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/vault_folder_import.dart';
import 'package:lgroup_app_kit/widgets/vault_mixed_list.dart';
import 'package:lgroup_app_kit/widgets/vault_name_dialog.dart';

import 'asset_detail_view.dart';

/// 保险箱页的列表筛选。
///
/// 顶部筛选器用「全部 / 文件夹凭据 / 密码凭据」三档，与
/// [vaultBasisCatalog] 的登记顺序一致。
enum VaultListFilter {
  all,
  folder,
  password;

  VaultBasisKind? get kind => switch (this) {
    VaultListFilter.all => null,
    VaultListFilter.folder => VaultBasisKind.folder,
    VaultListFilter.password => VaultBasisKind.password,
  };

  String get label => switch (this) {
    VaultListFilter.all => '全部',
    VaultListFilter.folder => vaultBasisDescriptor(VaultBasisKind.folder).title,
    VaultListFilter.password => vaultBasisDescriptor(
      VaultBasisKind.password,
    ).title,
  };
}

class AssetsPage extends StatefulWidget {
  const AssetsPage({
    super.key,
    required this.repository,
    this.vaultFolderService,
    this.onChanged,
  });

  final PasswordRepository repository;

  /// 托管文件夹服务；保险箱未解锁时为 null。
  final VaultFolderService? vaultFolderService;
  final VoidCallback? onChanged;

  @override
  State<AssetsPage> createState() => _AssetsPageState();
}

class _AssetsPageState extends State<AssetsPage> {
  final TextEditingController _searchController = TextEditingController();

  List<PasswordEntry> _entries = [];
  List<String> _groups = const [];
  bool _loading = true;
  String _query = '';
  VaultListFilter _filter = VaultListFilter.all;
  PasswordEntry? _selectedEntry;
  bool _creating = false;
  String? _presetServiceName;
  String? _presetGroupName;
  Timer? _searchTimer;
  VaultFolderService? _folderService;

  @override
  void initState() {
    super.initState();
    _folderService = widget.vaultFolderService;
    _folderService?.addListener(_onFolderServiceChanged);
    _load();
  }

  @override
  void didUpdateWidget(AssetsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.vaultFolderService, widget.vaultFolderService)) {
      oldWidget.vaultFolderService?.removeListener(_onFolderServiceChanged);
      _folderService = widget.vaultFolderService;
      _folderService?.addListener(_onFolderServiceChanged);
    }
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _searchController.dispose();
    _folderService?.removeListener(_onFolderServiceChanged);
    super.dispose();
  }

  /// 托管文件夹在别处被改名 / 移除时，列表要跟着变。
  void _onFolderServiceChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _load() async {
    try {
      final entries = await widget.repository.list(query: _query);
      // 分组目录另读一次：空分组没有凭据，不会出现在 entries 里。
      final groups = await widget.repository.groupNames();
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = entries;
        _groups = groups;
        _loading = false;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '加载凭据列表失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() => _loading = false);
      _showError('密码加载失败：$error');
    }
  }

  void _handleSearch(String value) {
    setState(() => _query = value);
    _searchTimer?.cancel();
    _searchTimer = Timer(const Duration(milliseconds: 250), _load);
  }

  void _openNewEntry({String? service, String? group}) {
    setState(() {
      _selectedEntry = null;
      _presetServiceName = service;
      _presetGroupName = group;
      _creating = true;
    });
  }

  void _openEntry(PasswordEntry entry) {
    setState(() {
      _creating = false;
      _presetServiceName = null;
      _presetGroupName = null;
      _selectedEntry = entry;
    });
  }

  void _closeDetail() {
    setState(() {
      _creating = false;
      _presetServiceName = null;
      _presetGroupName = null;
      _selectedEntry = null;
    });
    unawaited(_load());
  }

  /// 失败提示。走包装方法而不是直接用 context，避免跨 await 使用 BuildContext。
  void _showError(String message) => context.showAppError(message);

  void _showMessage(String message) => context.showAppMessage(message);

  /// 把两类依据汇成一个列表：文件夹凭据按名称搜，密码凭据按账号字段搜。
  ///
  /// 密码条目由仓库在数据库里过滤（标题 / 分组 / 账号 / 手机号 / 邮箱 /
  /// 网站 / 备注 / 选项），文件夹凭据的名称只在密文里，服务层按名称过滤后
  /// 返回。列表行顺序在本方法里组织好：文件夹在前，密码凭据按
  /// 「分组标题 → 组内服务」分区排布，组件按传入顺序渲染。
  List<VaultListRow> _buildRows() {
    final rows = <VaultListRow>[];
    final service = _folderService;

    if (service != null && _filter != VaultListFilter.password) {
      final folders = [...service.searchFolders(_query)]
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      for (final folder in folders) {
        rows.add(VaultFolderRow(folder: folder));
      }
    }

    if (_filter != VaultListFilter.folder) {
      for (final section in _sectionEntries(_entries, _groups)) {
        rows.add(
          VaultGroupHeaderRow(
            groupName: section.groupName,
            serviceCount: section.services.length,
            ungrouped: section.isUngrouped,
          ),
        );
        for (final group in section.services) {
          rows.add(
            VaultServiceRow(
              serviceName: group.name,
              entries: group.entries,
              groupName: section.groupName,
            ),
          );
        }
      }
    }
    return rows;
  }

  /// 编辑器可选的分组名：取自分组目录（含空分组）。
  Set<String> get _availableGroups => {
    for (final group in _groups)
      if (group.trim().isNotEmpty) group.trim(),
  };

  /// 新建空分组：先建目录，建好后可在编辑凭据时选用。
  Future<void> _createGroup() async {
    final name = await VaultNameDialog.show(
      context,
      title: '新建分组',
      initialName: '',
      helper: '分组用来整理密码凭据，可以先建空分组，之后在编辑凭据时选用。',
      confirmLabel: '创建',
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty) {
      return;
    }
    if (_groups.contains(trimmed)) {
      _showError('分组「$trimmed」已存在');
      return;
    }
    try {
      await widget.repository.createGroup(trimmed);
      if (!mounted) {
        return;
      }
      _showMessage('已新建分组「$trimmed」');
      unawaited(_load());
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '新建分组失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      _showError('新建分组失败：$error');
    }
  }

  /// 重命名分组：只改分组名，服务与账号内容不动。
  Future<void> _renameGroup(String groupName) async {
    final newName = await VaultNameDialog.show(
      context,
      title: '重命名分组',
      initialName: groupName,
      helper: '只改分组名，分组下的服务与账号不受影响。',
    );
    final trimmed = newName?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == groupName) {
      return;
    }
    if (_groups.contains(trimmed)) {
      _showError('分组「$trimmed」已存在');
      return;
    }
    try {
      await widget.repository.moveGroup(from: groupName, to: trimmed);
      if (!mounted) {
        return;
      }
      _showMessage('已重命名分组为「$trimmed」');
      unawaited(_load());
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '重命名分组失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      _showError('重命名分组失败：$error');
    }
  }

  /// 删除分组：账号本身不删，全部移入「未分组」。
  Future<void> _deleteGroup(String groupName) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除分组「$groupName」？',
      message: '分组下的账号会移入「未分组」，账号本身不会被删除。',
      actionLabel: '删除分组',
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    try {
      await widget.repository.moveGroup(from: groupName, to: '');
      if (!mounted) {
        return;
      }
      _showMessage('已删除分组，账号移入未分组');
      unawaited(_load());
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Vault',
        '删除分组失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      _showError('删除分组失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_creating || _selectedEntry != null) {
      return AssetDetailView(
        repository: widget.repository,
        entry: _selectedEntry,
        initialTitle: _presetServiceName,
        initialGroup: _presetGroupName,
        availableGroups: _availableGroups,
        onBack: _closeDetail,
        onFinished: _closeDetail,
        onChanged: widget.onChanged,
      );
    }

    final scheme = Theme.of(context).colorScheme;
    final rows = _buildRows();
    final hasQuery = _query.trim().isNotEmpty;

    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: '保险箱',
            subtitle: '本地加密保管${vaultBasisTitleSummary()}',
          ),
          const SizedBox(height: 18),
          _buildToolbar(scheme),
          const SizedBox(height: 12),
          Expanded(
            child: _loading
                ? const Center(
                    child: AppLoadingIndicator(
                      size: AppLoadingSize.md,
                      strokeWidth: 2.4,
                    ),
                  )
                : VaultMixedList(
                    rows: rows,
                    folderService: _folderService,
                    onOpenEntry: _openEntry,
                    onAddAccount: (serviceName, groupName) =>
                        _openNewEntry(service: serviceName, group: groupName),
                    onRenameGroup: _renameGroup,
                    onDeleteGroup: _deleteGroup,
                    emptyIcon: hasQuery
                        ? Icons.search_off_rounded
                        : Icons.key_outlined,
                    emptyTitle: hasQuery ? '没有匹配的结果' : '还没有任何凭据',
                    emptyMessage: hasQuery
                        ? '换个关键词试试，或清空搜索查看全部。'
                        : '把常用的服务账号或配置目录保存在这里，'
                              '同一服务下的多个账号会自动分组。',
                    emptyAction: hasQuery
                        ? OutlinedButton.icon(
                            onPressed: () {
                              _searchController.clear();
                              _handleSearch('');
                            },
                            icon: const Icon(Icons.close_rounded, size: 17),
                            label: const Text('清空搜索'),
                          )
                        : FilledButton.icon(
                            onPressed: () => _openNewEntry(),
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: const Text('新建账号'),
                          ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 顶部工具栏：搜索框、类型筛选器与新建入口。
  ///
  /// 默认双屏下左栏较窄，用 Wrap 让按钮在宽度不够时自动换行，避免横向溢出。
  Widget _buildToolbar(ColorScheme scheme) {
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SizedBox(
          width: 250,
          child: TextField(
            controller: _searchController,
            onChanged: _handleSearch,
            style: const TextStyle(fontSize: AppTextSizes.bodyLarge),
            decoration: InputDecoration(
              hintText: '搜索名称、账号、邮箱或手机号',
              prefixIcon: const Icon(Icons.search_rounded, size: 18),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 13,
              ),
              hintStyle: TextStyle(
                fontSize: AppTextSizes.body,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
          ),
        ),
        _buildFilterChips(scheme),
        if (_filter != VaultListFilter.folder)
          OutlinedButton.icon(
            onPressed: () => unawaited(_createGroup()),
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
            label: const Text('新建分组'),
          ),
        _buildNewButton(scheme),
      ],
    );
  }

  /// 类型筛选器。文件夹与密码两种依据用图标区分，标题取自
  /// [vaultBasisCatalog]，界面上只有一处称呼来源。
  Widget _buildFilterChips(ColorScheme scheme) {
    return Wrap(
      spacing: 8,
      children: [
        for (final filter in VaultListFilter.values)
          ChoiceChip(
            selected: _filter == filter,
            onSelected: (_) => setState(() => _filter = filter),
            avatar: filter.kind == null
                ? null
                : Icon(
                    vaultBasisDescriptor(filter.kind!).icon,
                    size: 16,
                    color: _filter == filter
                        ? scheme.onSecondaryContainer
                        : scheme.onSurfaceVariant,
                  ),
            label: Text(filter.label),
          ),
      ],
    );
  }

  /// 新建入口：密码凭据走表单，文件夹凭据走目录选择，两种都从这里进。
  Widget _buildNewButton(ColorScheme scheme) {
    return MenuAnchor(
      builder: (context, controller, child) => FilledButton.icon(
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        icon: const Icon(Icons.add_rounded, size: 18),
        label: const Text('新建凭据'),
      ),
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.key_outlined, size: 18),
          onPressed: () => _openNewEntry(),
          child: Text(
            '新建${vaultBasisDescriptor(VaultBasisKind.password).title}',
          ),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.folder_copy_outlined, size: 18),
          onPressed: () => _importFolder(),
          child: Text('导入${vaultBasisDescriptor(VaultBasisKind.folder).title}'),
        ),
      ],
    );
  }

  Future<void> _importFolder() async {
    final service = widget.vaultFolderService;
    if (service == null) {
      _showError('保险箱未解锁，无法导入文件夹凭据。');
      return;
    }
    await pickAndImportVaultFolder(context, service);
  }

  /// 把账号先按用户分组分区、再按服务名归组。
  ///
  /// 分组名为空串表示「未分组」。[groups] 是持久化的分组目录（含空分组），
  /// 与 entries 里出现的分组取并集：空分组也会显示，历史数据里只写在凭据
  /// 上的分组同样不会丢。显式分组按组内最近更新时间倒序排，同时间按名称
  /// 排；「未分组」固定排最后，鼓励把常用凭据归组。
  List<_GroupSection> _sectionEntries(
    List<PasswordEntry> entries,
    List<String> groups,
  ) {
    final includeEmptyGroups = _query.trim().isEmpty;
    final groupBuckets = <String, List<PasswordEntry>>{
      // 搜索时空分组没有命中内容，不参与展示，免得干扰结果。
      for (final name in groups)
        if (name.trim().isNotEmpty && includeEmptyGroups)
          name.trim(): <PasswordEntry>[],
    };
    for (final entry in entries) {
      final name = entry.group.trim();
      groupBuckets.putIfAbsent(name, () => <PasswordEntry>[]).add(entry);
    }
    return [
      for (final item in groupBuckets.entries)
        _GroupSection(
          groupName: item.key,
          services: _serviceGroups(item.value),
        ),
    ]..sort((a, b) {
      if (a.isUngrouped != b.isUngrouped) {
        return a.isUngrouped ? 1 : -1;
      }
      final byLatest = b.latest.compareTo(a.latest);
      return byLatest != 0 ? byLatest : a.groupName.compareTo(b.groupName);
    });
  }

  /// 同一个分组内按服务名称归组，组内按最近更新倒序。
  List<_ServiceGroup> _serviceGroups(List<PasswordEntry> entries) {
    final buckets = <String, List<PasswordEntry>>{};
    for (final entry in entries) {
      final name = entry.title.trim().isEmpty ? '未命名服务' : entry.title.trim();
      buckets.putIfAbsent(name, () => <PasswordEntry>[]).add(entry);
    }
    return [
      for (final item in buckets.entries)
        _ServiceGroup(name: item.key, entries: item.value),
    ]..sort((a, b) => b.latest.compareTo(a.latest));
  }
}

class _ServiceGroup {
  const _ServiceGroup({required this.name, required this.entries});

  final String name;
  final List<PasswordEntry> entries;

  DateTime get latest {
    var latest = DateTime.fromMillisecondsSinceEpoch(0);
    for (final entry in entries) {
      if (entry.updatedAt.isAfter(latest)) {
        latest = entry.updatedAt;
      }
    }
    return latest;
  }
}

class _GroupSection {
  const _GroupSection({required this.groupName, required this.services});

  /// 空串表示「未分组」。
  final String groupName;
  final List<_ServiceGroup> services;

  bool get isUngrouped => groupName.isEmpty;

  DateTime get latest {
    var latest = DateTime.fromMillisecondsSinceEpoch(0);
    for (final service in services) {
      if (service.latest.isAfter(latest)) {
        latest = service.latest;
      }
    }
    return latest;
  }
}
