import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/app_surfaces.dart';
import '../core/design_tokens.dart';
import '../core/nav_sections.dart';
import 'chat_name_avatar.dart';

// 侧栏尺寸常量提到文件顶层：State 与子组件都要引用，避免跨类访问私有静态成员。
//
// 宽度按最长标题「终端聊天室」/「用户聊天室」（5 字）设计：横向单行条目
// （图标 + 文字一行）放得下 5 字标题与行尾角标；行高 28px，16 个入口在默认
// 760 高窗口仍能一屏全部露出，不用折叠。
const double _baseWidth = 136;
const double _sidePadding = 8;
const double _topPadding = 14;
const double _bottomPadding = 10;

/// 最长标题的字数（「终端聊天室」），字号放大后按它算侧栏要撑宽多少。
const int _longestLabelChars = 5;

const double _brandGap = 10;

/// 导航行之间的间距。
const double _rowGap = 2;

/// 导航行高度：单行「图标 + 文字」。
///
/// 这是**最小**高度：大字号下文字更高时行自己长高（图标与文字并排，
/// 高度不叠加），所以这里不再按字号估算，直接给一个基准值。
const double _rowHeight = 28;

/// 分组分隔标签的高度。
const double _groupLabelHeight = 14;

/// 分组标签与上方内容的间距。
const double _groupTopGap = 8;

/// 左侧一级导航侧栏。
///
/// 结构：品牌区固定在顶部，设置入口固定在底部，中间是一级导航，
/// 按 [kNavSectionGroups] 分组（个人数据 → 扩展能力 → 网络），组与组之间用一条
/// 轻量文字标签隔开。默认所有入口平铺可见；若某组列入 [lockedGroups]，
/// 该组折叠成可点击的「已锁定」组头、入口行不渲染，点击走 [onGroupUnlock]。
/// 分身端不传这两个参数，行为与平铺时完全一致。
///
/// 视觉语言统一为「图标 + 文字」的单行条目：选中态为柔和 primary 填充加
/// 左侧主色指示条与浅描边；计数角标是浅底小数字，贴在行尾。
class AppSidebar extends StatefulWidget {
  const AppSidebar({
    super.key,
    required this.selectedId,
    required this.onSelected,
    this.pendingBackup = 0,
    this.trashCount = 0,
    this.unreadRooms = 0,
    this.onOpenSettings,
    this.sections = kNavSections,
    this.brandLabel = 'LGroup',
    this.accountLabel = '',
    this.accountName = '',
    this.accountAvatar = '',
    this.accountSignedIn = false,
    this.onOpenAccount,
    this.lockedGroups = const <NavSectionGroup>{},
    this.accountLockedSections = const <NavSectionId>{},
    this.onAccountLockedSelected,
    this.onGroupUnlock,
    this.pinnedId,
    this.rightPaneSectionId,
    this.draggableSections = false,
  });

  /// 当前选中的分区，按稳定 id 比较，不依赖列表下标。
  final NavSectionId selectedId;
  final ValueChanged<NavSectionId> onSelected;
  final int pendingBackup;
  final int trashCount;

  /// 共享聊天室未读总数，挂在「来组团」导航项上。
  final int unreadRooms;
  final VoidCallback? onOpenSettings;

  /// 导航分区，默认取全局数据源；测试可注入自定义数量。
  final List<NavSection> sections;

  /// 品牌区文字。分身端显示「分身」，与主力端区分。
  final String brandLabel;

  /// 已登录账号的邮箱；空串表示未登录。登录后作为头像下方的次要信息。
  final String accountLabel;

  /// 已登录账号的显示名（空串时回落邮箱前缀）。
  final String accountName;

  /// 已登录账号的像素头像 id；空串表示用名字首字。
  final String accountAvatar;

  /// 是否已登录：只影响状态点的颜色与文案。
  final bool accountSignedIn;

  /// 点账号状态条：切到「账号」分区（未登录时就是登录入口）。
  final VoidCallback? onOpenAccount;

  /// 处于锁定状态的分组：该组入口行不渲染，组标签显示为可点击的锁定头。
  ///
  /// 默认空集，分身端与测试宿主不传就保持「分组只做视觉分隔」的原行为。
  final Set<NavSectionGroup> lockedGroups;

  /// 需要登录账号才能进入的分区：保留入口行，显示锁图标与弱化样式，点击走
  /// [onAccountLockedSelected]，由主壳弹登录框。
  final Set<NavSectionId> accountLockedSections;

  /// 点击账号锁定分区时的回调；为 null 时仍交给 [onSelected]。
  final ValueChanged<NavSectionId>? onAccountLockedSelected;

  /// 已固定在右侧双屏的分区：该项置灰、不可点，并显示固定图标。
  ///
  /// null 表示当前没有固定分区（单屏或右栏为空）。
  final NavSectionId? pinnedId;

  /// 当前显示在右栏的分区：侧栏同步高亮，标明内容正在右屏。
  final NavSectionId? rightPaneSectionId;

  /// 是否允许从侧栏拖拽分区到右屏。
  ///
  /// 只有双屏开启时主壳传 true；其它宿主（分身端、设置页）保持默认 false，
  /// 不改变原有单击行为。
  final bool draggableSections;

  /// 点击锁定组标签时请求解锁。为 null 时锁定头不可点。
  final ValueChanged<NavSectionGroup>? onGroupUnlock;

  @override
  State<AppSidebar> createState() => _AppSidebarState();
}

class _AppSidebarState extends State<AppSidebar> {
  int _badgeFor(NavSection section) {
    return switch (section.badge) {
      // 提醒与任务中心常驻顶部栏，不走侧栏徽标；若被测试注入到侧栏也返回 0。
      NavBadgeKind.runningTasks => 0,
      NavBadgeKind.pendingBackup => widget.pendingBackup,
      NavBadgeKind.pendingNotices => 0,
      NavBadgeKind.unreadRooms => widget.unreadRooms,
      NavBadgeKind.none => 0,
    };
  }

  /// 回收站已并入备份，这里把「有待恢复文件」作为备份项的次要信号：
  /// 主徽标仍是待备份数量，另有待恢复时在图标上叠一个小圆点。
  bool _hasRecoveryDot(NavSection section) {
    return section.badge == NavBadgeKind.pendingBackup && widget.trashCount > 0;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    final sidebarTop = AppSurfaces.panel(scheme);
    final sidebarBottom = Color.lerp(
      sidebarTop,
      AppSurfaces.inset(scheme),
      0.22,
    )!;
    return Container(
      width: _widthFor(context),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[sidebarTop, sidebarBottom],
        ),
        border: Border(right: BorderSide(color: AppSurfaces.border(scheme))),
        boxShadow: AppSurfaces.cardShadow(scheme.brightness),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          _sidePadding,
          _topPadding,
          _sidePadding,
          _bottomPadding,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildBrand(scheme),
            const SizedBox(height: _brandGap),
            Expanded(child: _buildNavList(context)),
            if (widget.onOpenAccount != null)
              _AccountButton(
                label: widget.accountLabel,
                name: widget.accountName,
                avatar: widget.accountAvatar,
                signedIn: widget.accountSignedIn,
                onPressed: widget.onOpenAccount!,
              ),
            if (widget.onOpenSettings != null)
              _SettingsButton(onPressed: widget.onOpenSettings!),
          ],
        ),
      ),
    );
  }

  /// 侧栏宽度：基准宽度 + 大字号下文字变宽的部分。
  ///
  /// 最长标题是五字（「终端聊天室」），字号放大后按比例把侧栏一起撑宽，
  /// 免得标题被截成省略号。
  double _widthFor(BuildContext context) {
    final scaled = MediaQuery.textScalerOf(context).scale(AppTextSizes.small);
    final extra = math.max(
      0.0,
      (scaled - AppTextSizes.small) * _longestLabelChars,
    );
    return _baseWidth + extra;
  }

  Widget _buildNavList(BuildContext context) {
    // 不在侧栏展示的分区（sidebarVisible == false）直接跳过；它们仍留在
    // kNavSections 里占位，快捷键和页面映射不受影响。
    final visibleSections = widget.sections
        .where((section) => section.sidebarVisible)
        .toList(growable: false);
    // 常驻入口（group == null）置顶，其余按分组顺序平铺。
    final constant = visibleSections
        .where((section) => section.group == null)
        .toList(growable: false);
    final groups = <NavSectionGroup>[
      for (final group in kNavSectionGroups)
        if (visibleSections.any((section) => section.group == group)) group,
    ];

    // 只有一个分组时不画组标签：测试注入的自定义分区保持旧行为。
    final showGroupLabels = groups.length > 1;

    final rowHeight = _rowHeight;
    final items = <Widget>[];

    for (final section in constant) {
      items.add(_buildRow(section, rowHeight));
    }
    if (constant.isNotEmpty && groups.isNotEmpty) {
      items.add(const _SectionDivider());
    }
    for (final group in groups) {
      final locked = widget.lockedGroups.contains(group);
      if (showGroupLabels) {
        items.add(
          locked
              ? _LockedGroupLabel(
                  label: group.label,
                  onTap: widget.onGroupUnlock == null
                      ? null
                      : () => widget.onGroupUnlock!(group),
                )
              : _GroupLabel(label: group.label),
        );
      }
      // 锁定的组折叠：入口行不渲染，只留一个可点击的锁定头。
      if (locked) {
        continue;
      }
      for (final section in visibleSections) {
        if (section.group == group) {
          items.add(_buildRow(section, rowHeight));
        }
      }
    }

    return ListView(padding: EdgeInsets.zero, children: items);
  }

  Widget _buildRow(NavSection section, double height) {
    final pinned = section.id == widget.pinnedId;
    final accountLocked = widget.accountLockedSections.contains(section.id);
    final rightActive =
        section.id == widget.rightPaneSectionId &&
        section.id != widget.selectedId;
    return _NavRow(
      section: section,
      height: height,
      selected: section.id == widget.selectedId || rightActive,
      badge: _badgeFor(section),
      showRecoveryDot: _hasRecoveryDot(section),
      pinned: pinned,
      accountLocked: accountLocked,
      draggable: widget.draggableSections && !pinned,
      onTap: pinned
          ? null
          : accountLocked && widget.onAccountLockedSelected != null
          ? () => widget.onAccountLockedSelected!(section.id)
          : () => widget.onSelected(section.id),
    );
  }

  Widget _buildBrand(ColorScheme scheme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(AppRadii.md),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.dashboard_customize_outlined,
              color: scheme.primary,
              size: 17,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            widget.brandLabel,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

/// 分组分隔标签：只有文字和一条细线，纯粹用来区分分组，不再承担展开／收起。
class _GroupLabel extends StatelessWidget {
  const _GroupLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: _groupTopGap, bottom: 3),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: _groupLabelHeight),
        child: Row(
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.caption - 0.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.6,
                height: 1.2,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.62),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Container(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.28),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 锁定分组的组头：锁图标 + 组名 + 「已锁定」，点一下请求解锁。
///
/// 取代 [_GroupLabel] 出现在锁定组的位置，同时该组的入口行不渲染，
/// 视觉上就是「整组折叠锁住」。整行是一个可点击的语义按钮。
class _LockedGroupLabel extends StatelessWidget {
  const _LockedGroupLabel({required this.label, this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: _groupTopGap, bottom: 2),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: _groupLabelHeight),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadii.md),
          child: InkWell(
            key: ValueKey('locked-group-$label'),
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppRadii.md),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
              child: Row(
                children: [
                  Icon(
                    Icons.lock_outlined,
                    size: 13,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: AppTextSizes.caption - 0.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.6,
                      height: 1.2,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.62),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '已锁定',
                    style: TextStyle(
                      fontSize: AppTextSizes.caption - 0.5,
                      letterSpacing: 0.3,
                      color: scheme.outline.withValues(alpha: 0.85),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Container(
                      height: 1,
                      color: scheme.outlineVariant.withValues(alpha: 0.28),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 常驻入口与分组之间的细分割线。
class _SectionDivider extends StatelessWidget {
  const _SectionDivider();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 1,
      margin: const EdgeInsets.symmetric(vertical: 8),
      color: scheme.outlineVariant.withValues(alpha: 0.28),
    );
  }
}

/// 导航行：图标 + 文字一行。
///
/// 普通入口减弱为中性弱化色；选中项使用柔和主色填充 + 左侧 2px 主色指示条，
/// 并在悬停时给出柔和的表面过渡。
class _NavRow extends StatefulWidget {
  const _NavRow({
    required this.section,
    required this.height,
    required this.selected,
    required this.onTap,
    this.badge = 0,
    this.showRecoveryDot = false,
    this.pinned = false,
    this.accountLocked = false,
    this.draggable = false,
  });

  final NavSection section;
  final double height;
  final bool selected;
  final int badge;

  /// 备份项是否叠加「有文件待恢复」的小圆点。
  final bool showRecoveryDot;

  /// 该分区已固定在右侧双屏：置灰、不可点、显示固定图标。
  final bool pinned;

  /// 需要登录账号：保留入口，显示锁图标与弱化样式。
  final bool accountLocked;

  /// 允许拖到右屏固定（仅双屏开启时）。
  final bool draggable;

  final VoidCallback? onTap;

  @override
  State<_NavRow> createState() => _NavRowState();
}

class _NavRowState extends State<_NavRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final section = widget.section;
    final selected = widget.selected;
    final pinned = widget.pinned;
    final accountLocked = widget.accountLocked;
    final color = pinned || accountLocked
        ? scheme.outline
        : selected
        ? scheme.primary
        : scheme.onSurfaceVariant.withValues(alpha: _hovered ? 1 : 0.86);

    final active = selected && !pinned;
    final fill = active
        ? Color.alphaBlend(
            scheme.primary.withValues(alpha: 0.12),
            AppSurfaces.raised(scheme),
          )
        : _hovered && widget.onTap != null
        ? AppSurfaces.hover(scheme)
        : Colors.transparent;

    final row = Padding(
      padding: const EdgeInsets.only(bottom: _rowGap),
      child: MouseRegion(
        cursor: widget.onTap == null
            ? MouseCursor.defer
            : SystemMouseCursors.click,
        onEnter: (_) {
          if (!_hovered) {
            setState(() => _hovered = true);
          }
        },
        onExit: (_) {
          if (_hovered) {
            setState(() => _hovered = false);
          }
        },
        child: AnimatedContainer(
          duration: AppMotion.fast,
          curve: AppMotion.standardCurve,
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(AppRadii.md),
            border: Border.all(
              color: active
                  ? scheme.primary.withValues(alpha: 0.3)
                  : _hovered && widget.onTap != null
                  ? AppSurfaces.highlightBorder(scheme)
                  : Colors.transparent,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onTap,
              hoverColor: Colors.transparent,
              child: Stack(
                children: [
                  if (active)
                    Positioned(
                      left: 0,
                      top: 5,
                      bottom: 5,
                      child: Container(
                        width: 2,
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          borderRadius: BorderRadius.circular(AppRadii.pill),
                        ),
                      ),
                    ),
                  Container(
                    // 用最小高度而不是固定高度：大字号下文字更高时让行自己长高，
                    // 既不溢出，高度也不会被压扁。
                    constraints: BoxConstraints(minHeight: widget.height),
                    padding: const EdgeInsets.symmetric(
                      vertical: 4,
                      horizontal: 8,
                    ),
                    child: Row(
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Icon(
                              selected
                                  ? section.filledIcon
                                  : section.outlinedIcon,
                              size: 17,
                              color: color,
                            ),
                            if (widget.showRecoveryDot)
                              const Positioned(
                                // 贴在图标右下角，不跟行尾的数字角标挤在一起。
                                right: -3,
                                bottom: -3,
                                child: _RecoveryDot(),
                              ),
                            if (accountLocked)
                              Positioned(
                                right: -4,
                                bottom: -3,
                                child: Icon(
                                  Icons.lock_outlined,
                                  size: 10,
                                  color: scheme.outline,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            section.title,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.small,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: color,
                            ),
                          ),
                        ),
                        if (widget.badge > 0)
                          _NavBadge(count: widget.badge, selected: selected),
                        if (pinned)
                          Padding(
                            padding: const EdgeInsets.only(left: 4),
                            child: Icon(
                              Icons.push_pin_outlined,
                              size: 13,
                              color: scheme.outline,
                              key: ValueKey('nav-pinned-${section.id.name}'),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (pinned) {
      return Tooltip(
        message: '已固定在右侧',
        child: Opacity(opacity: 0.45, child: row),
      );
    }
    if (!widget.draggable) {
      return row;
    }
    return Draggable<NavSectionId>(
      data: section.id,
      maxSimultaneousDrags: 1,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: _NavDragFeedback(section: section),
      childWhenDragging: Opacity(opacity: 0.35, child: row),
      child: row,
    );
  }
}

/// 从侧栏拖出分区时的跟随光标小标签。
class _NavDragFeedback extends StatelessWidget {
  const _NavDragFeedback({required this.section});

  final NavSection section;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 8,
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(AppRadii.md),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(section.filledIcon, size: 15, color: scheme.primary),
            const AppGap.xs(),
            Text(
              section.title,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 计数徽标：浅底 + 同色数字，不再是实心红块，也不再压在卡片描边上。
class _NavBadge extends StatelessWidget {
  const _NavBadge({required this.count, required this.selected});

  final int count;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected ? scheme.primary : scheme.error;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      constraints: const BoxConstraints(minWidth: 15, minHeight: 13),
      decoration: BoxDecoration(
        color: foreground.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      alignment: Alignment.center,
      child: Text(
        count > 99 ? '99+' : '$count',
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          height: 1.0,
          fontWeight: FontWeight.w700,
          color: foreground,
        ),
      ),
    );
  }
}

class _RecoveryDot extends StatelessWidget {
  const _RecoveryDot();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('backup-recovery-dot'),
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: scheme.error,
        shape: BoxShape.circle,
        border: Border.all(color: AppSurfaces.panel(scheme), width: 1.5),
      ),
    );
  }
}

/// 底部账号状态条：与设置入口同一套语言。
///
/// 「登录状态全局维护和展示」在这里落地：未登录显示「未登录」，登录后显示
/// 邮箱前缀；点一下切到账号分区（未登录时就是登录页）。
class _AccountButton extends StatelessWidget {
  const _AccountButton({
    required this.label,
    required this.name,
    required this.avatar,
    required this.signedIn,
    required this.onPressed,
  });

  final String label;
  final String name;
  final String avatar;
  final bool signedIn;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = label.isEmpty ? '已登录' : label.split('@').first;
    final displayName = name.trim().isEmpty ? fallback : name.trim();
    final color = signedIn ? scheme.primary : scheme.onSurfaceVariant;
    return Tooltip(
      message: signedIn ? '账号：$label' : '未登录，点击登录',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: const ValueKey('sidebar-account-entry'),
          onTap: onPressed,
          borderRadius: BorderRadius.circular(AppRadii.md),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
            child: Row(
              children: [
                if (signedIn)
                  NameAvatar(name: displayName, avatar: avatar, radius: 12)
                else
                  Icon(Icons.person_outline_rounded, size: 17, color: color),
                const AppGap.sm(),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        signedIn ? displayName : '未登录',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          fontWeight: FontWeight.w600,
                          color: signedIn ? scheme.onSurface : color,
                        ),
                      ),
                      if (signedIn && label.isNotEmpty)
                        Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.outline,
                          ),
                        ),
                    ],
                  ),
                ),
                if (signedIn)
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 底部设置入口：与导航行同一套「图标 + 文字」语言。
class _SettingsButton extends StatelessWidget {
  const _SettingsButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Tooltip(
      message: '设置',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(AppRadii.md),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
            child: Row(
              children: [
                Icon(
                  Icons.settings_outlined,
                  size: 17,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Text(
                  '设置',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
