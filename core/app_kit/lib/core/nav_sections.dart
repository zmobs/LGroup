import 'package:flutter/material.dart';

/// 一级导航分区的稳定标识。
///
/// 页面映射、角标、跳转都按 id 关联，不再依赖 List 下标：调整分区顺序时
/// 不会把某个页面或角标连到别的分区。新增分区时必须同时补上
/// [kNavSections] 里的配置和主壳 `_buildSectionPage` 的 switch 分支，
/// 漏一处编译会直接报错。
enum NavSectionId {
  diary,
  reminders,
  projects,
  files,
  vault,
  music,
  library,
  plugins,
  apps,
  tasks,
  backup,
  dashboard,
  terminalPlatforms,
  cloud,
  cloudRooms,
  groupPosts,
  brain,
}

/// 一级导航的分组。
///
/// 分组描述「入口是什么」，不是「能力在哪里执行」：文件 / 工程 / 插件 / 应用
/// 在主力端与分身端都归 [capability]，不会因产物不同而漂移。
///
/// [NavSectionGroup.terminal] 收拢终端形态与连接入口（终端、分身对话、
/// 用户聊天室、智能代理），界面标签叫「云端」；内部名保留 `terminal`，
/// 避免和 [NavSectionId.cloud] 混淆。能力手册不是一级分区：入口在终端页头
/// 按钮（分身端在设置页「本机能力」）。[NavSectionGroup.builtin] 是随程序发布的
/// 内置模块（提醒中心、任务中心、数据大盘），界面标签叫「内置模块」：能力在 cube
/// 里声明、以 CLI 为第一入口、跨设备同义的定义类数据随账号同步。与「扩展能力」
/// 的区别是来源由程序自带，不是用户装/配的。
///
/// [NavSection.group] 为 null 的分区不属于任何分组，是常驻独立入口；目前没有
/// 这样的分区，保留该能力给真正需要脱离分组的入口。
///
/// 界面叫「个人数据」、内部名保留 `data`：这一组是本机私有数据，与账号 / 云端
/// 无关，界面名点明性质，内部名不改（沿用术语表「界面叫法与内部名分离」）。
enum NavSectionGroup { terminal, data, capability, builtin }

extension NavSectionGroupLabel on NavSectionGroup {
  String get label => switch (this) {
    NavSectionGroup.terminal => '云端',
    NavSectionGroup.data => '个人数据',
    NavSectionGroup.capability => '扩展能力',
    NavSectionGroup.builtin => '内置模块',
  };
}

/// 分组级的访问门禁。
///
/// 数据组作为一个整体上锁：加进这一组的新工具自动受保护，不用逐项声明。
/// 账号与云端能力不看保险箱——账号是云端身份，保险箱只保护本机数据，
/// 两者互相独立。
extension NavSectionGroupAccess on NavSectionGroup {
  bool get requiresUnlock => this == NavSectionGroup.data;
}

/// 分组未解锁时在主内容区显示的落地页类型。
///
/// 用枚举而不是直接持有 widget：core 层不依赖 UI，主壳按这里的值去
/// `_buildGroupLandingPage` 选具体页面。新增组要落地页时只改这里的映射。
enum NavSectionGroupLanding { none, unlock }

extension NavSectionGroupLandingFor on NavSectionGroup {
  NavSectionGroupLanding get landing => switch (this) {
    NavSectionGroup.data => NavSectionGroupLanding.unlock,
    _ => NavSectionGroupLanding.none,
  };
}

/// 侧栏分组的显示顺序；数据组置顶，云端组在最后。
const List<NavSectionGroup> kNavSectionGroups = <NavSectionGroup>[
  NavSectionGroup.data,
  NavSectionGroup.capability,
  NavSectionGroup.builtin,
  NavSectionGroup.terminal,
];

/// 侧栏徽标的数据来源。
///
/// 徽标不能按导航索引硬编码：分区顺序会变，索引会跟着漂移，曾经出现过
/// 「回收站角标显示的是待备份数量」这种错位。这里让分区自己声明要什么。
enum NavBadgeKind { none, runningTasks, pendingBackup, pendingNotices }

/// 一级导航分区的单一数据源。
///
/// 侧边栏的图标/标题、主壳的紧凑标题、页面映射、解锁规则与快捷键提示都从
/// 这里派生，避免多处分别维护同一份顺序而不同步。顺序对应 Ctrl+1~9，
/// 最后一项用 Ctrl+0；超出这 10 个位置的分区只在侧栏显示。
class NavSection {
  const NavSection({
    required this.id,
    required this.title,
    required this.outlinedIcon,
    required this.filledIcon,
    this.requiresAccount = false,
    this.badge = NavBadgeKind.none,
    this.group,
  });

  /// 稳定标识；页面与角标都按它关联，不看下标。
  final NavSectionId id;

  /// 导航项文案。
  final String title;

  /// 未选中态图标。
  final IconData outlinedIcon;

  /// 选中态图标。
  final IconData filledIcon;

  /// 是否需要先解锁保险箱才能查看。
  ///
  /// 由所属分组派生，不逐项配置：数据组整体受保险箱保护，进入其中任何
  /// 分区（含日记、音乐、资料库）前都要先验证主密码。分身端不持有数据组，
  /// 也不受此门禁影响。
  bool get requiresUnlock => group?.requiresUnlock ?? false;

  /// 是否需要先登录账号才能查看（云端模块）。
  ///
  /// 登录入口不在侧栏：它是左下角账号按钮弹出的模态框。分身对话 / 用户
  /// 聊天室在未登录时弹登录框，而不是切到某个分区。
  final bool requiresAccount;

  /// 这一项在侧栏上显示哪种计数徽标。
  final NavBadgeKind badge;

  /// 这一项属于哪个分组；null 表示不参与分组的常驻独立入口。
  final NavSectionGroup? group;
}

/// 侧边栏分区，顺序即显示顺序，与 Ctrl+1~9 一一对应。
///
/// 顺序按「数据 → 扩展能力 → 内置 → 云端」排，和 [kNavSectionGroups] 一致；
/// Ctrl+1 打开的就是侧栏第一项，不会再出现快捷键和视觉顺序错位。
const List<NavSection> kNavSections = <NavSection>[
  NavSection(
    id: NavSectionId.diary,
    title: '日记',
    outlinedIcon: Icons.auto_stories_outlined,
    filledIcon: Icons.auto_stories_rounded,
    group: NavSectionGroup.data,
  ),
  NavSection(
    id: NavSectionId.vault,
    title: '保险箱',
    outlinedIcon: Icons.key_outlined,
    filledIcon: Icons.key_rounded,
    group: NavSectionGroup.data,
  ),
  NavSection(
    id: NavSectionId.music,
    title: '音乐',
    outlinedIcon: Icons.music_note_outlined,
    filledIcon: Icons.music_note_rounded,
    group: NavSectionGroup.data,
  ),
  NavSection(
    id: NavSectionId.library,
    title: '资料库',
    outlinedIcon: Icons.perm_media_outlined,
    filledIcon: Icons.perm_media_rounded,
    group: NavSectionGroup.data,
  ),
  NavSection(
    id: NavSectionId.backup,
    title: '备份',
    outlinedIcon: Icons.backup_outlined,
    filledIcon: Icons.backup_rounded,
    badge: NavBadgeKind.pendingBackup,
    group: NavSectionGroup.data,
  ),
  NavSection(
    id: NavSectionId.files,
    title: '文件',
    outlinedIcon: Icons.insert_drive_file_outlined,
    filledIcon: Icons.insert_drive_file_rounded,
    group: NavSectionGroup.capability,
  ),
  NavSection(
    id: NavSectionId.projects,
    title: '工程',
    outlinedIcon: Icons.folder_outlined,
    filledIcon: Icons.folder_rounded,
    group: NavSectionGroup.capability,
  ),
  NavSection(
    id: NavSectionId.plugins,
    title: '插件',
    outlinedIcon: Icons.widgets_outlined,
    filledIcon: Icons.widgets_rounded,
    group: NavSectionGroup.capability,
  ),
  NavSection(
    id: NavSectionId.apps,
    title: '应用',
    outlinedIcon: Icons.inventory_2_outlined,
    filledIcon: Icons.inventory_2_rounded,
    group: NavSectionGroup.capability,
  ),
  NavSection(
    id: NavSectionId.reminders,
    title: '提醒中心',
    outlinedIcon: Icons.notifications_none_outlined,
    filledIcon: Icons.notifications_none_rounded,
    group: NavSectionGroup.builtin,
    // 待确认提醒（到点未确认 + 待确认通知 + 条件提醒）：侧栏显示数量，避免"有提醒但看不见"。
    badge: NavBadgeKind.pendingNotices,
  ),
  NavSection(
    id: NavSectionId.tasks,
    title: '任务中心',
    outlinedIcon: Icons.task_alt_outlined,
    filledIcon: Icons.task_alt_rounded,
    badge: NavBadgeKind.runningTasks,
    group: NavSectionGroup.builtin,
  ),
  NavSection(
    id: NavSectionId.dashboard,
    title: '数据大盘',
    outlinedIcon: Icons.space_dashboard_outlined,
    filledIcon: Icons.space_dashboard_rounded,
    group: NavSectionGroup.builtin,
  ),
  NavSection(
    id: NavSectionId.terminalPlatforms,
    title: '终端',
    outlinedIcon: Icons.devices_other_outlined,
    filledIcon: Icons.devices_other_rounded,
    group: NavSectionGroup.terminal,
  ),
  NavSection(
    id: NavSectionId.cloud,
    title: '分身对话',
    outlinedIcon: Icons.cloud_outlined,
    filledIcon: Icons.cloud_rounded,
    requiresAccount: true,
    group: NavSectionGroup.terminal,
  ),
  NavSection(
    id: NavSectionId.cloudRooms,
    title: '用户聊天室',
    outlinedIcon: Icons.forum_outlined,
    filledIcon: Icons.forum_rounded,
    requiresAccount: true,
    group: NavSectionGroup.terminal,
  ),
  // 组团信息：跨用户的组队/拼团公告，发布与报名都消耗积分，见
  // doc/credits-and-group-posts-adr.md。成团后自动建群，入口回落到用户聊天室。
  NavSection(
    id: NavSectionId.groupPosts,
    title: '组团信息',
    outlinedIcon: Icons.groups_outlined,
    filledIcon: Icons.groups_rounded,
    requiresAccount: true,
    group: NavSectionGroup.terminal,
  ),
  NavSection(
    id: NavSectionId.brain,
    title: '智能代理',
    outlinedIcon: Icons.psychology_outlined,
    filledIcon: Icons.psychology_rounded,
    group: NavSectionGroup.terminal,
  ),
];

/// 分身端侧栏的显示顺序：扩展能力 → 内置 → 云端。
///
/// 分身端不持有主力端的数据，数据组在这里不存在；工程是唯一例外——
/// 它只浏览本机磁盘上的工程目录，清单与执行记录写在 agent 自己的
/// 子目录，不碰主力端数据，因此按产物定义开放。数据大盘虽属内置组，但依赖主力端
/// 的全局 AppConfig / TaskCenterService，分身端没有对应注入，暂不开放。
/// 终端是主力端只读信息，不在分身侧栏出现；分身对话仍是分身的关键通道，
/// 配对、收任务和回结果都靠它。能力手册也不在分身侧栏，入口在设置页「本机能力」。
/// 条目仍从 [kNavSections] 取，标题与图标
/// 只有一份来源，不重复写。
const List<NavSectionId> _kSatelliteNavOrder = <NavSectionId>[
  NavSectionId.projects,
  NavSectionId.plugins,
  NavSectionId.apps,
  NavSectionId.tasks,
  NavSectionId.cloud,
];

/// 分身端侧栏分区。
///
/// 用 `where` 从主数据源派生而不是另写一份常量：以后改标题、换图标、
/// 调徽标只需改 [kNavSections]，分身端跟着变。顺序由
/// [_kSatelliteNavOrder] 决定，与主端的顺序无关。
final List<NavSection> kSatelliteNavSections = List<NavSection>.unmodifiable(
  <NavSection>[
    for (final id in _kSatelliteNavOrder)
      kNavSections.firstWhere(
        (section) => section.id == id,
        orElse: () => throw StateError('分身端分区 $id 不在 kNavSections 里'),
      ),
  ],
);

/// 按稳定名取分区 id（快捷入口等配置里存的是 `NavSectionId.name`）。
///
/// 名字对不上时返回 null：调用方给出可读提示，不要静默跳到别的分区。
NavSectionId? navSectionIdByName(String name) {
  for (final id in NavSectionId.values) {
    if (id.name == name) {
      return id;
    }
  }
  return null;
}
