import 'dart:async';

import 'package:flutter/material.dart';

import '../core/accents.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../core/web_link.dart';
import '../models/password_entry.dart';
import '../models/vault_basis.dart';
import '../models/vault_folder.dart';
import '../services/vault/vault_folder_service.dart';
import 'empty_state.dart';
import 'vault_countdown.dart';

/// 保险箱统一列表里的一行。
///
/// 一行 = 一个可点开的凭据容器：服务分组标题或同一服务名下的若干账号。
/// 文件夹凭据不再是独立行，而是作为账号上的挂载选项展示在账号行与卡片上。
sealed class VaultListRow {
  const VaultListRow();

  /// 这行属于哪种依据。
  VaultBasisKind get kind;

  /// 行标题：密码是服务名或分组名。
  String get name;

  /// 排序用的时间：密码按组内最近一次更新。
  DateTime get sortTime;
}

/// 密码凭据的一行：同一服务名下的账号归为一组。
class VaultServiceRow extends VaultListRow {
  const VaultServiceRow({
    required this.serviceName,
    required this.entries,
    this.groupName = '',
  });

  final String serviceName;
  final List<PasswordEntry> entries;

  /// 所属的用户自建分组；空串表示「未分组」。
  final String groupName;

  @override
  VaultBasisKind get kind => VaultBasisKind.password;

  @override
  String get name => serviceName;

  @override
  DateTime get sortTime {
    var latest = DateTime.fromMillisecondsSinceEpoch(0);
    for (final entry in entries) {
      if (entry.updatedAt.isAfter(latest)) {
        latest = entry.updatedAt;
      }
    }
    return latest;
  }
}

/// 密码凭据的用户自建分组标题行。
///
/// 只做分区标识与分组管理入口（重命名 / 删除），不承载账号数据；
/// 「未分组」分区也用它渲染，但不提供管理菜单。
class VaultGroupHeaderRow extends VaultListRow {
  const VaultGroupHeaderRow({
    required this.groupName,
    required this.serviceCount,
    this.ungrouped = false,
  });

  final String groupName;

  /// 分组下的服务数量（不是账号数：账号数在各服务卡片上）。
  final int serviceCount;

  /// 是否是「未分组」分区；未分组不提供重命名 / 删除菜单。
  final bool ungrouped;

  @override
  VaultBasisKind get kind => VaultBasisKind.password;

  @override
  String get name => ungrouped ? '未分组' : groupName;

  @override
  DateTime get sortTime => DateTime.fromMillisecondsSinceEpoch(0);
}

/// 保险箱列表：按「分组 → 服务 → 账号」三级组织。
///
/// 分组标题行把列表切成若干分区，分区内的服务卡片默认收起，**一行两张**
/// 并排展示，展开后才列出账号。账号挂载的文件夹凭据在账号行与卡片标题
/// 上显示名称与明文阶段倒计时。
///
/// 行的顺序由调用方组织（页面按分组分区排好后再传入），本组件按传入顺序
/// 渲染、不再自行排序。
class VaultMixedList extends StatelessWidget {
  const VaultMixedList({
    super.key,
    required this.rows,
    required this.folderService,
    required this.onOpenEntry,
    required this.onAddAccount,
    this.onRenameGroup,
    this.onDeleteGroup,
    this.emptyIcon,
    this.emptyTitle,
    this.emptyMessage,
    this.emptyAction,
  });

  final List<VaultListRow> rows;

  /// 账号行与卡片显示挂载文件夹状态 / 倒计时时用；未解锁时为 null。
  final VaultFolderService? folderService;

  final ValueChanged<PasswordEntry> onOpenEntry;

  /// 在某个服务下再加一个账号；参数是服务名与所属分组名（可为空串）。
  final void Function(String serviceName, String groupName) onAddAccount;

  /// 重命名一个用户自建分组；为 null 时不显示分组管理菜单。
  final ValueChanged<String>? onRenameGroup;

  /// 删除一个用户自建分组（账号移入未分组）；为 null 时不显示管理菜单。
  final ValueChanged<String>? onDeleteGroup;

  final IconData? emptyIcon;
  final String? emptyTitle;
  final String? emptyMessage;
  final Widget? emptyAction;

  @override
  Widget build(BuildContext context) {
    final blocks = _groupIntoBlocks(rows);
    if (blocks.isEmpty) {
      return EmptyState(
        icon: emptyIcon ?? Icons.key_outlined,
        title: emptyTitle ?? '还没有任何凭据',
        message: emptyMessage ?? '把常用的服务账号或配置目录保存在这里。',
        action: emptyAction,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 8),
      itemCount: blocks.length,
      separatorBuilder: (context, index) => const SizedBox(height: 12),
      itemBuilder: (context, index) => switch (blocks[index]) {
        _SingleBlock(:final row) => switch (row) {
          VaultGroupHeaderRow(
            :final groupName,
            :final serviceCount,
            :final ungrouped,
          ) =>
            _GroupHeaderRow(
              // 用分组名做 key：列表重排后仍能对上同一分组。
              key: ValueKey('vault-group-$groupName'),
              groupName: groupName,
              serviceCount: serviceCount,
              ungrouped: ungrouped,
              onRename: onRenameGroup,
              onDelete: onDeleteGroup,
            ),
          // 密码服务行不会落进单列分支，连续的服务行统一打成两列网格块。
          VaultServiceRow() => const SizedBox.shrink(),
        },
        _ServiceGridBlock(:final services) => _ServiceCardGrid(
          services: services,
          onOpen: onOpenEntry,
          onAddAccount: onAddAccount,
          folderService: folderService,
        ),
      },
    );
  }

  /// 把扁平行整理成渲染块：文件夹与分组标题各占一块（通栏），
  /// 连续的密码服务行收进同一块，内部按两列排布。
  List<_VaultBlock> _groupIntoBlocks(List<VaultListRow> rows) {
    final blocks = <_VaultBlock>[];
    List<VaultServiceRow>? pending;
    void flush() {
      if (pending != null && pending!.isNotEmpty) {
        blocks.add(_ServiceGridBlock(List.unmodifiable(pending!)));
      }
      pending = null;
    }

    for (final row in rows) {
      if (row is VaultServiceRow) {
        (pending ??= <VaultServiceRow>[]).add(row);
      } else {
        flush();
        blocks.add(_SingleBlock(row));
      }
    }
    flush();
    return blocks;
  }
}

sealed class _VaultBlock {
  const _VaultBlock();
}

class _SingleBlock extends _VaultBlock {
  const _SingleBlock(this.row);

  final VaultListRow row;
}

class _ServiceGridBlock extends _VaultBlock {
  const _ServiceGridBlock(this.services);

  final List<VaultServiceRow> services;
}

/// 组内账号行相对卡片左边界的缩进。
///
/// 数值 = 卡片内边距 14 + 分组图标块 40 + 间距 12。账号行的图标因此正好落在
/// 分组标题文字的起点上，一眼能看出它属于哪个分组。
const double _groupChildIndent = 66;

/// 分组标题行：比服务卡片轻一档，标出分组名与服务数量。
///
/// 用户自建分组带管理菜单（重命名 / 删除账号会移入未分组）；「未分组」
/// 只做分区标识。
class _GroupHeaderRow extends StatelessWidget {
  const _GroupHeaderRow({
    super.key,
    required this.groupName,
    required this.serviceCount,
    required this.ungrouped,
    this.onRename,
    this.onDelete,
  });

  final String groupName;
  final int serviceCount;
  final bool ungrouped;
  final ValueChanged<String>? onRename;
  final ValueChanged<String>? onDelete;

  bool get _hasMenu => !ungrouped && (onRename != null || onDelete != null);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.75);
    final displayName = ungrouped ? '未分组' : groupName;

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
      child: Row(
        children: [
          Icon(Icons.category_outlined, size: 16, color: muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
          Text(
            serviceCount == 0 ? '空分组' : '$serviceCount 个服务',
            style: TextStyle(fontSize: AppTextSizes.small, color: muted),
          ),
          if (_hasMenu) ...[
            const SizedBox(width: 4),
            PopupMenuButton<String>(
              tooltip: '分组管理',
              iconSize: 18,
              onSelected: (action) {
                if (action == 'rename') {
                  onRename?.call(groupName);
                } else if (action == 'delete') {
                  onDelete?.call(groupName);
                }
              },
              itemBuilder: (context) => [
                if (onRename != null)
                  const PopupMenuItem(value: 'rename', child: Text('重命名分组')),
                if (onDelete != null)
                  const PopupMenuItem(value: 'delete', child: Text('删除分组')),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 分组内密码服务卡片的排布：一行两张；展开账号的卡片自动占满整行。
///
/// 展开状态由本组件持有而不是每张卡片各自持有：这样展开/收起时卡片能在
/// 同一行（半宽）与整行（通栏）之间切换，账号列表不会被半宽挤压。
class _ServiceCardGrid extends StatefulWidget {
  const _ServiceCardGrid({
    required this.services,
    required this.onOpen,
    required this.onAddAccount,
    this.folderService,
  });

  final List<VaultServiceRow> services;
  final ValueChanged<PasswordEntry> onOpen;
  final void Function(String serviceName, String groupName) onAddAccount;
  final VaultFolderService? folderService;

  @override
  State<_ServiceCardGrid> createState() => _ServiceCardGridState();
}

class _ServiceCardGridState extends State<_ServiceCardGrid> {
  final Set<String> _expanded = <String>{};

  void _toggle(VaultServiceRow row) {
    final key = _serviceKey(row);
    setState(() {
      if (!_expanded.remove(key)) {
        _expanded.add(key);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    // 相邻的两张收起卡片并排；展开的卡片单独占满一行。
    final lines = <List<VaultServiceRow>>[];
    for (final row in widget.services) {
      final last = lines.isEmpty ? null : lines.last;
      if (_expanded.contains(_serviceKey(row))) {
        lines.add([row]);
      } else if (last != null &&
          last.length == 1 &&
          !_expanded.contains(_serviceKey(last.single))) {
        last.add(row);
      } else {
        lines.add([row]);
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < lines.length; index++) ...[
          if (index > 0) const SizedBox(height: 12),
          _ServiceCardLine(
            rows: lines[index],
            expandedKeys: _expanded,
            onToggle: _toggle,
            onOpen: widget.onOpen,
            onAddAccount: widget.onAddAccount,
            folderService: widget.folderService,
          ),
        ],
      ],
    );
  }
}

String _serviceKey(VaultServiceRow row) =>
    '${row.groupName}\u0000${row.serviceName}';

/// 一行两张密码服务卡片；展开态或奇数最后一张时只放一张，占满整行。
class _ServiceCardLine extends StatelessWidget {
  const _ServiceCardLine({
    required this.rows,
    required this.expandedKeys,
    required this.onToggle,
    required this.onOpen,
    required this.onAddAccount,
    this.folderService,
  });

  final List<VaultServiceRow> rows;
  final Set<String> expandedKeys;
  final ValueChanged<VaultServiceRow> onToggle;
  final ValueChanged<PasswordEntry> onOpen;
  final void Function(String serviceName, String groupName) onAddAccount;
  final VaultFolderService? folderService;

  Widget _card(VaultServiceRow row) => _ServiceRowCard(
    key: ValueKey('vault-service-card-${row.groupName}-${row.serviceName}'),
    serviceName: row.serviceName,
    groupName: row.groupName,
    entries: row.entries,
    expanded: expandedKeys.contains(_serviceKey(row)),
    onToggle: () => onToggle(row),
    onOpen: onOpen,
    onAddAccount: onAddAccount,
    folderService: folderService,
  );

  @override
  Widget build(BuildContext context) {
    if (rows.length == 1) {
      return _card(rows.single);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: _card(rows[0])),
        const SizedBox(width: 12),
        Expanded(child: _card(rows[1])),
      ],
    );
  }
}

/// 密码凭据分组卡片：服务名 + 组内账号，与文件夹行结构同构。
///
/// 默认收起：标题行给出服务名与账号数量，点标题行或右侧箭头才展开账号，
/// 账号一多时列表不会被撑得很长。展开状态由 [_ServiceCardGrid] 持有，
/// 列表重排不会丢；展开后卡片占满整行，账号行仍从标题文字起点缩进。
class _ServiceRowCard extends StatelessWidget {
  const _ServiceRowCard({
    super.key,
    required this.serviceName,
    required this.groupName,
    required this.entries,
    required this.expanded,
    required this.onToggle,
    required this.onOpen,
    required this.onAddAccount,
    this.folderService,
  });

  final String serviceName;
  final String groupName;
  final List<PasswordEntry> entries;
  final bool expanded;
  final VoidCallback onToggle;
  final ValueChanged<PasswordEntry> onOpen;
  final void Function(String serviceName, String groupName) onAddAccount;
  final VaultFolderService? folderService;

  /// 账号挂载的文件夹凭据列表，用于卡片标题显示状态与倒计时。
  List<VaultFolder> _attachedFolders() {
    final service = folderService;
    if (service == null) {
      return const <VaultFolder>[];
    }
    final folders = <VaultFolder>[];
    for (final entry in entries) {
      final folderId = entry.folderId;
      if (folderId == null) {
        continue;
      }
      final folder = service.folderById(folderId);
      if (folder != null) {
        folders.add(folder);
      }
    }
    return folders;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = accentColorFor(serviceName, scheme);
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.75);
    final basisTitle = vaultBasisDescriptor(VaultBasisKind.password).title;
    final attachedFolders = _attachedFolders();
    DateTime? activeUntil;
    for (final folder in attachedFolders) {
      final until = folderService?.plaintextUntilFor(folder.id);
      if (until != null &&
          (activeUntil == null || until.isBefore(activeUntil))) {
        activeUntil = until;
      }
    }

    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      alignment: Alignment.center,
                      child: Icon(Icons.key_outlined, size: 20, color: accent),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            serviceName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.titleLarge,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  '$basisTitle · ${entries.length} 个账号',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: AppTextSizes.small,
                                    color: muted,
                                  ),
                                ),
                              ),
                              if (activeUntil != null)
                                Flexible(
                                  child: VaultCountdownText(
                                    expiresAt: activeUntil,
                                    prefix: ' · 明文剩余 ',
                                    expiredText: ' · 已到期，正在加密…',
                                    style: TextStyle(
                                      fontSize: AppTextSizes.small,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.primary,
                                    ),
                                  ),
                                )
                              else if (attachedFolders.isNotEmpty)
                                Text(
                                  ' · 含文件夹凭据',
                                  style: TextStyle(
                                    fontSize: AppTextSizes.small,
                                    color: muted,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => onAddAccount(serviceName, groupName),
                      icon: const Icon(Icons.add_rounded, size: 16),
                      label: const Text('添加账号'),
                    ),
                    IconButton(
                      onPressed: onToggle,
                      tooltip: expanded ? '收起账号' : '展开账号',
                      icon: Icon(
                        expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 20,
                      ),
                      color: scheme.onSurfaceVariant,
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
              ),
            ),
            if (expanded) ...[
              Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
              for (var index = 0; index < entries.length; index++) ...[
                if (index > 0)
                  Divider(
                    height: 1,
                    indent: _groupChildIndent,
                    endIndent: 16,
                    color: scheme.outlineVariant.withValues(alpha: 0.25),
                  ),
                _AccountRow(
                  entry: entries[index],
                  folderService: folderService,
                  onTap: () => onOpen(entries[index]),
                ),
              ],
              const SizedBox(height: 4),
            ],
          ],
        ),
      ),
    );
  }
}

Future<void> _extendFolderPlaintext(
  VaultFolderService? service,
  String folderId,
) async {
  if (service == null) {
    return;
  }
  try {
    await service.extendPlaintext(folderId);
  } catch (_) {
    // 已自动加密或锁箱时续期失败是正常竞态，界面会随服务通知刷新。
  }
}

/// 用来标识这条账号的一行：账号优先，其次邮箱，最后手机号。
String accountIdentifierOf(PasswordEntry entry) {
  for (final value in [entry.username, entry.email, entry.phone]) {
    if (value.trim().isNotEmpty) {
      return value.trim();
    }
  }
  return '';
}

/// 副标题补充账号之外的邮箱、手机号与网站，都没有时显示更新时间。
String accountSecondaryOf(PasswordEntry entry) {
  final identifier = accountIdentifierOf(entry);
  final parts = <String>[];
  final email = entry.email.trim();
  if (email.isNotEmpty && email != identifier) {
    parts.add(email);
  }
  final phone = entry.phone.trim();
  if (phone.isNotEmpty && phone != identifier) {
    parts.add(phone);
  }
  final website = entry.website.trim();
  if (website.isNotEmpty) {
    parts.add(parseWebLink(website)?.host ?? website);
  }
  if (parts.isEmpty) {
    return '更新于 ${formatDateTime(entry.updatedAt)}';
  }
  return parts.join(' · ');
}

class _AccountRow extends StatelessWidget {
  const _AccountRow({
    required this.entry,
    required this.onTap,
    this.folderService,
  });

  final PasswordEntry entry;
  final VoidCallback onTap;
  final VaultFolderService? folderService;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.75);
    final identifier = accountIdentifierOf(entry);
    final folderId = entry.folderId;
    final folder = folderId == null
        ? null
        : folderService?.folderById(folderId);
    final plaintextUntil = folder == null
        ? null
        : folderService?.plaintextUntilFor(folder.id);
    final folderName = folder == null
        ? ''
        : (folder.name.trim().isEmpty ? folder.id : folder.name);

    return InkWell(
      onTap: onTap,
      child: Padding(
        // 左侧缩进：组内账号比分组标题更靠右，标明它属于这个分组。
        padding: const EdgeInsets.fromLTRB(_groupChildIndent, 12, 16, 12),
        child: Row(
          children: [
            Icon(Icons.person_outline_rounded, size: 18, color: muted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    identifier.isEmpty ? '未填写账号' : identifier,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.title,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    accountSecondaryOf(entry),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: muted,
                    ),
                  ),
                  if (folderId != null) ...[
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Icon(
                          Icons.folder_copy_outlined,
                          size: 14,
                          color: muted,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            folder == null ? '文件夹凭据已移除' : folderName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.small,
                              color: muted,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (folder != null && plaintextUntil != null) ...[
                          VaultCountdownText(
                            expiresAt: plaintextUntil,
                            prefix: '明文剩余 ',
                            expiredText: '已到期，正在加密…',
                            style: TextStyle(
                              fontSize: AppTextSizes.small,
                              fontWeight: FontWeight.w600,
                              color: scheme.primary,
                            ),
                          ),
                          const SizedBox(width: 4),
                          TextButton(
                            onPressed: () => unawaited(
                              _extendFolderPlaintext(folderService, folder.id),
                            ),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              minimumSize: const Size(0, 26),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text('续期'),
                          ),
                        ] else if (folder != null)
                          Text(
                            '已加密',
                            style: TextStyle(
                              fontSize: AppTextSizes.small,
                              color: muted,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),
            Icon(Icons.lock_outline_rounded, size: 13, color: muted),
            const SizedBox(width: 5),
            Text(
              entry.password.isEmpty ? '未设置密码' : '••••••••',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                letterSpacing: entry.password.isEmpty ? 0 : 1.4,
                color: muted,
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, size: 18, color: muted),
          ],
        ),
      ),
    );
  }
}
