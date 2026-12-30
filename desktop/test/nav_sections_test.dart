import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:flutter_test/flutter_test.dart';

/// 导航分区的契约测试。
///
/// 页面、角标和解锁规则都按 [NavSectionId] 关联；这些断言保证 id 没有重复、
/// 没有遗漏，也没有被应用到错误的分区上——历史上顺序调整时角标错位过一次。
void main() {
  test('每个分区 id 唯一且覆盖全部 NavSectionId', () {
    final ids = kAllNavSections.map((section) => section.id).toList();

    expect(ids.toSet(), hasLength(ids.length), reason: '分区 id 不能重复');
    expect(ids.toSet(), NavSectionId.values.toSet(), reason: '每个 id 都要有对应分区');
    expect(kAllNavSections, hasLength(NavSectionId.values.length));
    // 顶部栏常驻分区不进侧栏，避免同一个入口出现两次。
    final sidebarIds = kNavSections.map((section) => section.id).toSet();
    for (final section in kTopBarSections) {
      expect(
        sidebarIds.contains(section.id),
        isFalse,
        reason: '${section.id} 不应在侧栏',
      );
    }
  });

  test('分区 id、标题与解锁规则保持对应', () {
    final byId = {for (final section in kAllNavSections) section.id: section};

    expect(byId[NavSectionId.diary]!.title, '日记');
    expect(byId[NavSectionId.projects]!.title, '工程');
    expect(byId[NavSectionId.files]!.title, '文件浏览');
    expect(byId[NavSectionId.vault]!.title, '保险箱');
    expect(byId[NavSectionId.library]!.title, '资料库');
    expect(byId[NavSectionId.plugins]!.title, '插件');
    expect(byId[NavSectionId.apps]!.title, '应用');
    expect(byId[NavSectionId.tasks]!.title, '任务中心');
    expect(byId[NavSectionId.backup]!.title, '备份');
    expect(byId[NavSectionId.cliAccess]!.title, '授权管理');
    expect(byId[NavSectionId.dashboard]!.title, '千里眼');
    expect(byId[NavSectionId.reminders]!.title, '信息');
    expect(byId[NavSectionId.terminalPlatforms]!.title, '分身');
    expect(byId[NavSectionId.cloud]!.title, '智能对话');
    expect(byId[NavSectionId.satelliteDialog]!.title, '分身任务');
    expect(byId[NavSectionId.cloudRooms]!.title, '来组团');
    expect(byId[NavSectionId.brain]!.title, '智能代理');

    // 数据组作为一个整体受保险箱保护：进入其中任何分区前都要先解锁。
    final locked = {
      for (final section in kNavSections)
        if (section.requiresUnlock) section.id,
    };
    expect(locked, <NavSectionId>{
      NavSectionId.diary,
      NavSectionId.vault,
      NavSectionId.library,
      NavSectionId.backup,
      NavSectionId.cliAccess,
      NavSectionId.files,
    });

    // 网络模块改成「先登录账号」：登录入口是左下角账号按钮弹出的对话框，
    // 不是一级导航分区。终端聊天室 / 来组团都要账号。
    final accountGated = {
      for (final section in kNavSections)
        if (section.requiresAccount) section.id,
    };
    expect(accountGated, {
      NavSectionId.cloud,
      NavSectionId.satelliteDialog,
      NavSectionId.cloudRooms,
      NavSectionId.terminalPlatforms,
    });
  });

  test('分区按个人数据、扩展能力、网络三组归类', () {
    final byId = {for (final section in kNavSections) section.id: section};

    // 个人数据 = 本机私有内容（整组受保险箱门禁）：文件浏览随数据组统一解锁。
    for (final id in <NavSectionId>[
      NavSectionId.diary,
      NavSectionId.vault,
      NavSectionId.library,
      NavSectionId.backup,
      NavSectionId.cliAccess,
      NavSectionId.files,
    ]) {
      expect(byId[id]!.group, NavSectionGroup.data, reason: '$id 应归数据');
    }
    // 扩展能力 = 随账号走的内容：工程、插件、应用、服务、终端与千里眼。
    for (final id in <NavSectionId>[
      NavSectionId.projects,
      NavSectionId.plugins,
      NavSectionId.apps,
      NavSectionId.terminalPlatforms,
      NavSectionId.dashboard,
    ]) {
      expect(byId[id]!.group, NavSectionGroup.capability, reason: '$id 应归能力');
    }
    for (final id in <NavSectionId>[
      NavSectionId.cloud,
      NavSectionId.satelliteDialog,
      NavSectionId.cloudRooms,
      NavSectionId.brain,
    ]) {
      expect(byId[id]!.group, NavSectionGroup.terminal, reason: '$id 应归网络组');
    }
    expect(kNavSectionGroups, <NavSectionGroup>[
      NavSectionGroup.data,
      NavSectionGroup.capability,
      NavSectionGroup.terminal,
    ]);
    expect(NavSectionGroup.data.label, '个人数据');
    expect(NavSectionGroup.capability.label, '扩展能力');
    expect(NavSectionGroup.terminal.label, '网络');
  });

  test('文件浏览与授权管理不在侧栏渲染，但保留在导航列表中的位置', () {
    final byId = {for (final section in kNavSections) section.id: section};
    const hidden = <NavSectionId>{NavSectionId.files, NavSectionId.cliAccess};

    for (final id in hidden) {
      expect(byId[id]!.sidebarVisible, isFalse, reason: '$id 不应在侧栏显示');
    }
    expect(kNavSections.indexWhere((s) => s.id == NavSectionId.files), 5);
    expect(kNavSections.indexWhere((s) => s.id == NavSectionId.cliAccess), 4);
    for (final section in kNavSections) {
      if (hidden.contains(section.id)) {
        continue;
      }
      expect(section.sidebarVisible, isTrue, reason: '${section.title} 应在侧栏显示');
    }
  });

  test('解锁门禁从分组派生，数据组整体受保护', () {
    // 门禁的单一数据源是分组，不是逐项打勾：只有数据组需要解锁，
    // 以后往数据组加新分区会自动受保护，不用记得补 requiresUnlock。
    expect(NavSectionGroup.data.requiresUnlock, isTrue);
    for (final group in <NavSectionGroup>[
      NavSectionGroup.capability,
      NavSectionGroup.terminal,
    ]) {
      expect(group.requiresUnlock, isFalse, reason: '${group.label} 不应需要解锁');
    }

    // 每个分区的 requiresUnlock 必须与所属分组一致。
    for (final section in kNavSections) {
      expect(
        section.requiresUnlock,
        section.group?.requiresUnlock ?? false,
        reason: '${section.title} 的门禁应派生自分组',
      );
    }

    // 分身端不涉及主力端数据，不该被数据组门禁波及。
    for (final section in kSatelliteNavSections) {
      expect(
        section.requiresUnlock,
        isFalse,
        reason: '分身端 ${section.title} 不应需要解锁',
      );
    }
  });

  test('落地页从分组派生，只有数据组有解锁页', () {
    // 冷启动落到哪个组的落地页由分组决定；只有数据组配了解锁页，
    // 其余分组落地到分区内容（由主壳按需渲染）。
    expect(NavSectionGroup.data.landing, NavSectionGroupLanding.unlock);
    for (final group in <NavSectionGroup>[
      NavSectionGroup.capability,
      NavSectionGroup.terminal,
    ]) {
      expect(
        group.landing,
        NavSectionGroupLanding.none,
        reason: '${group.label} 不应有落地页',
      );
    }

    // 门禁与落地页配套：有解锁页的组必然是要解锁的组。
    for (final group in kNavSectionGroups) {
      if (group.landing == NavSectionGroupLanding.unlock) {
        expect(group.requiresUnlock, isTrue, reason: '${group.label} 解锁页却无门禁');
      }
    }
  });

  test('账号不是一级导航分区', () {
    // 登录入口固定在侧栏左下角的账号按钮，点开模态框；把「账号」加回侧栏
    // 会让同一个入口出现两次（历史问题）。
    expect(kNavSections.map((section) => section.title), isNot(contains('账号')));
  });

  test('默认落右屏的分区必须声明支持 compact 分栏', () {
    for (final section in kAllNavSections) {
      if (section.placement != PanePlacement.right) {
        continue;
      }
      expect(
        section.supportsCompactPane,
        isTrue,
        reason: '${section.title} 默认落右屏（恒为 compact 窄栏），必须支持 compact 形态',
      );
    }
    final byId = {for (final section in kAllNavSections) section.id: section};
    expect(byId[NavSectionId.cloud]!.supportsCompactPane, isTrue);
    expect(byId[NavSectionId.satelliteDialog]!.supportsCompactPane, isTrue);
    // 已具备窄栏形态的内置页面：固定到右屏可直接渲染，不走未适配提示。
    expect(
      <NavSectionId>{
        for (final section in kAllNavSections)
          if (section.supportsCompactPane) section.id,
      },
      containsAll(<NavSectionId>[
        NavSectionId.diary,
        NavSectionId.library,
        NavSectionId.projects,
        NavSectionId.plugins,
        NavSectionId.apps,
        NavSectionId.dashboard,
        NavSectionId.brain,
        NavSectionId.cloud,
        NavSectionId.satelliteDialog,
      ]),
    );
  });

  test('智能对话默认落右屏可移左屏，其余分区默认左屏', () {
    final byId = {for (final section in kAllNavSections) section.id: section};

    for (final id in <NavSectionId>[
      NavSectionId.cloud,
      NavSectionId.satelliteDialog,
    ]) {
      expect(
        byId[id]!.placement,
        PanePlacement.right,
        reason: '${byId[id]!.title} 默认落右屏',
      );
      expect(
        byId[id]!.movableBetweenPanes,
        isTrue,
        reason: '${byId[id]!.title} 允许移到左屏',
      );
    }
    for (final section in kAllNavSections) {
      if (section.id == NavSectionId.cloud ||
          section.id == NavSectionId.satelliteDialog) {
        continue;
      }
      expect(
        section.placement,
        PanePlacement.left,
        reason: '${section.title} 默认单屏落左栏',
      );
      expect(section.movableBetweenPanes, isFalse);
    }
  });

  test('协作主题不再是导航分区', () {
    expect(
      kNavSections.map((section) => section.title),
      isNot(contains('主题')),
      reason: '主题是分身对话的附属功能，不占一级导航',
    );
  });

  test('角标只挂在对应分区上', () {
    final badges = {
      for (final section in kAllNavSections) section.id: section.badge,
    };

    expect(badges[NavSectionId.tasks], NavBadgeKind.runningTasks);
    expect(badges[NavSectionId.backup], NavBadgeKind.pendingBackup);
    expect(badges[NavSectionId.reminders], NavBadgeKind.pendingNotices);
    expect(badges[NavSectionId.cloudRooms], NavBadgeKind.unreadRooms);

    const badged = {
      NavSectionId.tasks,
      NavSectionId.backup,
      NavSectionId.reminders,
      NavSectionId.cloudRooms,
    };
    for (final entry in badges.entries) {
      if (!badged.contains(entry.key)) {
        expect(entry.value, NavBadgeKind.none, reason: '${entry.key} 不应带角标');
      }
    }
  });

  test('分身端侧栏只保留分身对话', () {
    expect(
      kSatelliteNavSections.map((section) => section.id).toList(),
      <NavSectionId>[NavSectionId.cloud],
    );
    // 条目从主数据源派生：标题、图标、徽标必须与主力端同一份。
    final byId = {for (final section in kNavSections) section.id: section};
    for (final section in kSatelliteNavSections) {
      expect(
        identical(section, byId[section.id]),
        isTrue,
        reason: '${section.id} 应当是 kNavSections 里的同一对象',
      );
    }
  });

  test('提醒与任务中心常驻顶部栏，千里眼归扩展能力组', () {
    final sidebarById = {
      for (final section in kNavSections) section.id: section,
    };
    final topBarById = {
      for (final section in kTopBarSections) section.id: section,
    };
    expect(topBarById.keys, <NavSectionId>[
      NavSectionId.reminders,
      NavSectionId.tasks,
    ]);
    expect(topBarById[NavSectionId.reminders]!.title, '信息');
    expect(topBarById[NavSectionId.tasks]!.title, '任务中心');
    expect(topBarById[NavSectionId.reminders]!.group, isNull);
    expect(topBarById[NavSectionId.tasks]!.group, isNull);
    expect(sidebarById.containsKey(NavSectionId.reminders), isFalse);
    expect(sidebarById.containsKey(NavSectionId.tasks), isFalse);
    expect(sidebarById[NavSectionId.dashboard]!.title, '千里眼');
    expect(
      sidebarById[NavSectionId.dashboard]!.group,
      NavSectionGroup.capability,
    );
    // 顶部栏入口与侧栏共用同一份 NavSection 对象。
    for (final section in kTopBarSections) {
      expect(
        identical(
          section,
          kAllNavSections.firstWhere((s) => s.id == section.id),
        ),
        isTrue,
      );
    }
    expect(
      kSatelliteNavSections.map((section) => section.id),
      isNot(contains(NavSectionId.reminders)),
    );
    expect(
      kSatelliteNavSections.map((section) => section.id),
      isNot(contains(NavSectionId.dashboard)),
    );
    expect(
      kSatelliteNavSections.map((section) => section.id),
      isNot(contains(NavSectionId.tasks)),
    );
  });
}
