import 'package:flutter/material.dart';

/// 一级导航分区的稳定标识。
///
/// 页面映射、角标、跳转都按 id 关联，不再依赖 List 下标：调整分区顺序时
/// 不会把某个页面或角标连到别的分区。新增分区时必须同时补上
/// [kNavSections]（或顶部栏常驻的 [kTopBarSections]）里的配置和主壳
/// `_buildSectionPage` 的 switch 分支，漏一处编译会直接报错。
enum NavSectionId {
  diary,
  reminders,
  projects,
  files,
  vault,
  library,
  plugins,
  apps,
  tasks,
  backup,
  cliAccess,
  dashboard,
  terminalPlatforms,
  cloud,
  satelliteDialog,
  cloudRooms,
  brain,
}

/// 一级导航的分组。
///
/// 分组描述「入口是什么」，不是「能力在哪里执行」：工程 / 插件 / 应用
/// 在主力端与分身端都归 [capability]，不会因产物不同而漂移。
///
/// [NavSectionGroup.capability]（界面叫「扩展能力」）收拢随账号走的内容：工程由账号
/// 目录同步、插件与应用由账号/服务端供数、终端是账号下的席位与连接、服务是
/// 需要本机保险箱凭据的远端部署管理插件、千里眼（内部仍叫 dashboard）的面板与采集规则随
/// 账号同步（具体指标仍由各端本机插件采集）。
/// [NavSectionGroup.data]（界面叫「个人数据」）是本机私有数据，与账号 / 网络无关，
/// 整组受保险箱门禁保护：日记、保险箱、资料库、备份与文件浏览；文件浏览虽
/// 只是本机目录查看器（文本可编辑保存），但浏览本机任意目录同样属于本机私有内容，
/// 因此随数据组统一解锁，不再单独屏蔽数据目录。文件浏览不在侧栏渲染
/// （[NavSection.sidebarVisible] 为 false），入口固定在顶部快捷入口。
/// [NavSectionGroup.terminal] 收拢端与端之间的网络协作入口（智能对话、用户聊天室、
/// 组团信息、智能代理），界面标签叫「网络」；内部名保留 `terminal`，避免和
/// [NavSectionId.cloud] 混淆。
///
/// 提醒与任务中心不再是侧栏分区：它们常驻顶部栏右侧的「内置功能」组（见
/// [kTopBarSections]），与只展示状态的灯组（LLM / 保险箱 / 云端）分开。两者都不
/// 属于侧栏分组，也不占 Ctrl+1~0 快捷键。注意两者数据归属不同：提醒定义与状态随
/// 账号同步，任务记录只在本机 tasks.db，不随账号走。
///
/// 能力手册不是一级分区：入口在分身页头按钮（分身端在设置页「本机能力」）。
///
/// [NavSection.group] 为 null 的分区不属于任何分组，是常驻独立入口；目前没有
/// 这样的分区，保留该能力给真正需要脱离分组的入口。
enum NavSectionGroup { terminal, data, capability }

extension NavSectionGroupLabel on NavSectionGroup {
  String get label => switch (this) {
    NavSectionGroup.terminal => '网络',
    NavSectionGroup.data => '个人数据',
    NavSectionGroup.capability => '扩展能力',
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

/// 侧栏分组的显示顺序；数据组置顶，网络组在最后。
const List<NavSectionGroup> kNavSectionGroups = <NavSectionGroup>[
  NavSectionGroup.data,
  NavSectionGroup.capability,
  NavSectionGroup.terminal,
];

/// 侧栏徽标的数据来源。
///
/// 徽标不能按导航索引硬编码：分区顺序会变，索引会跟着漂移，曾经出现过
/// 「回收站角标显示的是待备份数量」这种错位。这里让分区自己声明要什么。
/// runningTasks / pendingNotices 由顶部栏的内置功能入口消费，不再出现在侧栏。
enum NavBadgeKind {
  none,
  runningTasks,
  pendingBackup,
  pendingNotices,
  unreadRooms,
}

/// 分区默认落在哪一屏（桌面双屏布局）。
///
/// 默认 [left]：单击侧栏切到左栏。配成 [right] 的分区在双屏可见时默认落进
/// 右栏槽位（后开覆盖），配合 [NavSection.movableBetweenPanes] 可再移到左屏。
/// 页面自带的右屏（如日记日历）不靠这里声明，由主壳按页面状态推送内容项。
enum PanePlacement { left, right }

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
    this.placement = PanePlacement.left,
    this.movableBetweenPanes = false,
    this.supportsCompactPane = false,
    this.sidebarVisible = true,
  }) : assert(
         placement != PanePlacement.right || supportsCompactPane,
         '默认落右屏的分区必须声明 supportsCompactPane（右屏恒为 compact 窄栏）',
       );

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
  /// 分区（含日记、资料库、文件浏览）前都要先验证主密码。分身端
  /// 不持有数据组，也不受此门禁影响。
  bool get requiresUnlock => group?.requiresUnlock ?? false;

  /// 是否需要先登录账号才能查看（云端模块）。
  ///
  /// 登录入口不在侧栏：它是左下角账号按钮弹出的模态框。分身对话 / 用户
  /// 聊天室在未登录时弹登录框，而不是切到某个分区。
  final bool requiresAccount;

  /// 这一项在侧栏上显示哪种计数徽标。
  final NavBadgeKind badge;

  /// 是否在左侧栏渲染入口。
  ///
  /// 默认 true；为 false 的分区仍保留在 [kNavSections] 中（顺序与 Ctrl+快捷键
  /// 不变），只是不在侧栏显示，由顶部快捷入口等其它位置进入。
  final bool sidebarVisible;

  /// 这一项属于哪个分组；null 表示不参与分组的常驻独立入口。
  final NavSectionGroup? group;

  /// 双屏下的默认落屏；默认放左栏。
  final PanePlacement placement;

  /// 是否允许用户在左右屏之间切换位置（右屏标题栏提供「移到左屏」）。
  ///
  /// 保留供默认落右屏的分区声明与契约测试使用；主壳的右栏宿主操作对所有
  /// 固定分区都提供「移到左屏」。
  final bool movableBetweenPanes;

  /// 是否支持在右屏（或任意 compact 窄栏）下完整使用。
  ///
  /// 右屏是固定 360–460px 的窄栏，恒为 `compact` 档；默认落右屏的分区必须
  /// 拥有 compact 形态（选择器折叠、列表换行、核心操作可见），否则
  /// [placement] 不能配成 [PanePlacement.right]（构造断言 + 契约测试守护）。
  final bool supportsCompactPane;
}

/// 侧边栏分区，顺序即显示顺序，与 Ctrl+1~9 一一对应。
///
/// 顺序按「个人数据 → 扩展能力 → 网络」排，和 [kNavSectionGroups] 一致；
/// Ctrl+1 打开的就是侧栏第一项，不会再出现快捷键和视觉顺序错位。
/// 提醒与任务中心常驻顶部栏，不在侧栏也不占快捷键（见 [kTopBarSections]）。
/// [NavSection.sidebarVisible] 为 false 的分区（如文件浏览）不渲染在侧栏，
/// 但仍保留在列表中的位置与 Ctrl+快捷键，入口放在顶部快捷入口。
const List<NavSection> kNavSections = <NavSection>[
  NavSection(
    id: NavSectionId.diary,
    title: '日记',
    outlinedIcon: Icons.auto_stories_outlined,
    filledIcon: Icons.auto_stories_rounded,
    group: NavSectionGroup.data,
    supportsCompactPane: true,
  ),
  NavSection(
    id: NavSectionId.vault,
    title: '保险箱',
    outlinedIcon: Icons.key_outlined,
    filledIcon: Icons.key_rounded,
    group: NavSectionGroup.data,
  ),
  NavSection(
    id: NavSectionId.library,
    title: '资料库',
    outlinedIcon: Icons.perm_media_outlined,
    filledIcon: Icons.perm_media_rounded,
    group: NavSectionGroup.data,
    supportsCompactPane: true,
  ),
  NavSection(
    id: NavSectionId.backup,
    title: '备份',
    outlinedIcon: Icons.backup_outlined,
    filledIcon: Icons.backup_rounded,
    badge: NavBadgeKind.pendingBackup,
    group: NavSectionGroup.data,
  ),
  // 授权管理：集中管理敏感本机 CLI 授权（保险箱读写授权 / 旧 keypass）。
  // 不在侧栏渲染，入口收进账号面板（登录后可见）；仍归个人数据组，随整组
  // 受保险箱门禁保护，签发授权还要求账号处于登录状态。
  NavSection(
    id: NavSectionId.cliAccess,
    title: '授权管理',
    outlinedIcon: Icons.verified_user_outlined,
    filledIcon: Icons.verified_user_rounded,
    group: NavSectionGroup.data,
    sidebarVisible: false,
  ),
  // 文件浏览：本机目录的浏览器（文本可编辑保存），无账号依赖也无同步；
  // 归个人数据组，随整组统一受保险箱门禁保护（不再单独屏蔽数据目录）。
  // 不在侧栏渲染，入口固定在顶部快捷入口（builtin_files_browser）。
  NavSection(
    id: NavSectionId.files,
    title: '文件浏览',
    outlinedIcon: Icons.insert_drive_file_outlined,
    filledIcon: Icons.insert_drive_file_rounded,
    group: NavSectionGroup.data,
    sidebarVisible: false,
  ),
  NavSection(
    id: NavSectionId.projects,
    title: '工程',
    outlinedIcon: Icons.folder_outlined,
    filledIcon: Icons.folder_rounded,
    group: NavSectionGroup.capability,
    supportsCompactPane: true,
  ),
  NavSection(
    id: NavSectionId.plugins,
    title: '插件',
    outlinedIcon: Icons.widgets_outlined,
    filledIcon: Icons.widgets_rounded,
    group: NavSectionGroup.capability,
    supportsCompactPane: true,
  ),
  NavSection(
    id: NavSectionId.apps,
    title: '应用',
    outlinedIcon: Icons.inventory_2_outlined,
    filledIcon: Icons.inventory_2_rounded,
    group: NavSectionGroup.capability,
    supportsCompactPane: true,
  ),

  NavSection(
    id: NavSectionId.terminalPlatforms,
    title: '分身',
    outlinedIcon: Icons.devices_other_outlined,
    filledIcon: Icons.devices_other_rounded,
    requiresAccount: true,
    group: NavSectionGroup.capability,
  ),
  // 千里眼：内部 id 与能力名仍叫 dashboard，界面统一叫「千里眼」。面板配置随
  // 账号同步，因此归扩展能力；具体观测指标仍由各端本机插件采集。
  NavSection(
    id: NavSectionId.dashboard,
    title: '千里眼',
    outlinedIcon: Icons.space_dashboard_outlined,
    filledIcon: Icons.space_dashboard_rounded,
    group: NavSectionGroup.capability,
    supportsCompactPane: true,
  ),
  // 智能对话：对话类内容默认落右屏（小屏），也允许移到左屏。
  NavSection(
    id: NavSectionId.cloud,
    title: '智能对话',
    outlinedIcon: Icons.cloud_outlined,
    filledIcon: Icons.cloud_rounded,
    requiresAccount: true,
    group: NavSectionGroup.terminal,
    placement: PanePlacement.right,
    movableBetweenPanes: true,
    supportsCompactPane: true,
  ),
  // 分身任务（原名分身对话）：独立模块（satellite-dialog-design §2 v2）。
  // 智能对话只保留大厅与任务群；这里按「执行目标 → 智能应用 → 任务」展示，
  // 内部 id 固定不改。
  NavSection(
    id: NavSectionId.satelliteDialog,
    title: '分身任务',
    outlinedIcon: Icons.devices_other_outlined,
    filledIcon: Icons.devices_other_rounded,
    requiresAccount: true,
    group: NavSectionGroup.terminal,
    placement: PanePlacement.right,
    movableBetweenPanes: true,
    supportsCompactPane: true,
  ),
  // 来组团：用户聊天室与组团信息合并后的统一入口，页内分「聊天室 / 组团信息」
  // 两个页签；组团规则见 doc/credits-and-group-posts-adr.md。
  NavSection(
    id: NavSectionId.cloudRooms,
    title: '来组团',
    outlinedIcon: Icons.groups_outlined,
    filledIcon: Icons.groups_rounded,
    requiresAccount: true,
    group: NavSectionGroup.terminal,
    badge: NavBadgeKind.unreadRooms,
  ),
  NavSection(
    id: NavSectionId.brain,
    title: '智能代理',
    outlinedIcon: Icons.psychology_outlined,
    filledIcon: Icons.psychology_rounded,
    group: NavSectionGroup.terminal,
    supportsCompactPane: true,
  ),
];

/// 常驻顶部栏右侧「内置功能」组的分区入口。
///
/// 提醒与任务中心都不常被手动触发，属于「状态一眼可见、点了才展开」的入口，
/// 因此不占侧栏分区（也不占 Ctrl+1~0），而是和只展示状态的状态灯组（LLM /
/// 保险箱 / 云端）一起放在顶部栏右侧。顺序即显示顺序：提醒、任务中心。
const List<NavSection> kTopBarSections = <NavSection>[
  NavSection(
    id: NavSectionId.reminders,
    title: '信息',
    outlinedIcon: Icons.notifications_none_outlined,
    filledIcon: Icons.notifications_none_rounded,
    // 待确认提醒（到点未确认 + 待确认通知 + 条件提醒）：入口显示数量，避免
    // 「有提醒但看不见」。
    badge: NavBadgeKind.pendingNotices,
  ),
  NavSection(
    id: NavSectionId.tasks,
    title: '任务中心',
    outlinedIcon: Icons.task_alt_outlined,
    filledIcon: Icons.task_alt_rounded,
    badge: NavBadgeKind.runningTasks,
  ),
];

/// 主壳页面托管用的全量分区：侧栏分区在前，顶部栏常驻分区在后。
///
/// 主壳的页面栈与索引按这张表；侧栏只渲染 [kNavSections]。两者共用同一份
/// [NavSection] 对象，标题、图标与徽标不会漂移。
const List<NavSection> kAllNavSections = <NavSection>[
  ...kNavSections,
  ...kTopBarSections,
];

/// 分身端侧栏只保留「智能对话」：配对、收任务、回结果都靠它。
///
/// 分身是执行节点，不是第二套个人工作台；工程 / 插件 / 应用 / 任务中心这类
/// 浏览与管理入口一律不进一级导航，避免出现「数据在哪台机器」的误读。
/// 运行状态、派发任务、本机定时任务与本机能力清单收在设置页，保留排障所需的
/// 可观测性而不占侧栏。条目仍从 [kNavSections] 取，标题与图标只有一份来源。
const List<NavSectionId> _kSatelliteNavOrder = <NavSectionId>[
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

/// 按稳定 id 取分区配置（侧栏分区与顶部栏常驻分区共用一份）。
NavSection navSectionFor(NavSectionId id) => kAllNavSections.firstWhere(
  (section) => section.id == id,
  orElse: () => throw StateError('分区 $id 不在 kAllNavSections 里'),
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
