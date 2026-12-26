import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:flutter_test/flutter_test.dart';

/// 导航分区的契约测试。
///
/// 页面、角标和解锁规则都按 [NavSectionId] 关联；这些断言保证 id 没有重复、
/// 没有遗漏，也没有被应用到错误的分区上——历史上顺序调整时角标错位过一次。
void main() {
  test('每个分区 id 唯一且覆盖全部 NavSectionId', () {
    final ids = kNavSections.map((section) => section.id).toList();

    expect(ids.toSet(), hasLength(ids.length), reason: '分区 id 不能重复');
    expect(ids.toSet(), NavSectionId.values.toSet(), reason: '每个 id 都要有对应分区');
    expect(kNavSections, hasLength(NavSectionId.values.length));
  });

  test('分区 id、标题与解锁规则保持对应', () {
    final byId = {for (final section in kNavSections) section.id: section};

    expect(byId[NavSectionId.diary]!.title, '日记');
    expect(byId[NavSectionId.projects]!.title, '工程');
    expect(byId[NavSectionId.files]!.title, '文件阅读');
    expect(byId[NavSectionId.vault]!.title, '保险箱');
    expect(byId[NavSectionId.music]!.title, '音乐');
    expect(byId[NavSectionId.library]!.title, '资料库');
    expect(byId[NavSectionId.plugins]!.title, '插件');
    expect(byId[NavSectionId.apps]!.title, '应用');
    expect(byId[NavSectionId.services]!.title, '服务');
    expect(byId[NavSectionId.tasks]!.title, '任务中心');
    expect(byId[NavSectionId.backup]!.title, '备份');
    expect(byId[NavSectionId.dashboard]!.title, '数据大盘');
    expect(byId[NavSectionId.reminders]!.title, '提醒');
    expect(byId[NavSectionId.terminalPlatforms]!.title, '分身');
    expect(byId[NavSectionId.cloud]!.title, '智能对话');
    expect(byId[NavSectionId.satelliteDialog]!.title, '分身对话');
    expect(byId[NavSectionId.cloudRooms]!.title, '用户聊天室');
    expect(byId[NavSectionId.groupPosts]!.title, '组团信息');
    expect(byId[NavSectionId.brain]!.title, '智能代理');

    // 数据组作为一个整体受保险箱保护：进入其中任何分区前都要先解锁。
    final locked = {
      for (final section in kNavSections)
        if (section.requiresUnlock) section.id,
    };
    expect(locked, <NavSectionId>{
      NavSectionId.diary,
      NavSectionId.vault,
      NavSectionId.music,
      NavSectionId.library,
      NavSectionId.backup,
    });

    // 网络模块改成「先登录账号」：登录入口是左下角账号按钮弹出的对话框，
    // 不是一级导航分区。终端聊天室 / 用户聊天室 / 组团信息都要账号。
    final accountGated = {
      for (final section in kNavSections)
        if (section.requiresAccount) section.id,
    };
    expect(accountGated, {
      NavSectionId.cloud,
      NavSectionId.satelliteDialog,
      NavSectionId.cloudRooms,
      NavSectionId.groupPosts,
      NavSectionId.terminalPlatforms,
    });
  });

  test('分区按数据、扩展能力、内置、网络四组归类', () {
    final byId = {for (final section in kNavSections) section.id: section};

    for (final id in <NavSectionId>[
      NavSectionId.diary,
      NavSectionId.vault,
      NavSectionId.music,
      NavSectionId.library,
      NavSectionId.backup,
    ]) {
      expect(byId[id]!.group, NavSectionGroup.data, reason: '$id 应归数据');
    }
    // 扩展能力 = 随账号走的内容：工程、插件、应用 + 提醒 + 终端。
    for (final id in <NavSectionId>[
      NavSectionId.projects,
      NavSectionId.plugins,
      NavSectionId.apps,
      NavSectionId.services,
      NavSectionId.reminders,
      NavSectionId.terminalPlatforms,
    ]) {
      expect(byId[id]!.group, NavSectionGroup.capability, reason: '$id 应归能力');
    }
    // 内置模块 = 随程序自带、不随账号走：任务中心、数据大盘、文件。
    for (final id in <NavSectionId>[
      NavSectionId.tasks,
      NavSectionId.dashboard,
      NavSectionId.files,
    ]) {
      expect(byId[id]!.group, NavSectionGroup.builtin, reason: '$id 应归内置');
    }
    for (final id in <NavSectionId>[
      NavSectionId.cloud,
      NavSectionId.satelliteDialog,
      NavSectionId.cloudRooms,
      NavSectionId.groupPosts,
      NavSectionId.brain,
    ]) {
      expect(byId[id]!.group, NavSectionGroup.terminal, reason: '$id 应归网络组');
    }
    expect(kNavSectionGroups, <NavSectionGroup>[
      NavSectionGroup.data,
      NavSectionGroup.capability,
      NavSectionGroup.builtin,
      NavSectionGroup.terminal,
    ]);
    expect(NavSectionGroup.data.label, '个人数据');
    expect(NavSectionGroup.capability.label, '扩展能力');
    expect(NavSectionGroup.builtin.label, '内置模块');
    expect(NavSectionGroup.terminal.label, '网络');
  });

  test('解锁门禁从分组派生，数据组整体受保护', () {
    // 门禁的单一数据源是分组，不是逐项打勾：只有数据组需要解锁，
    // 以后往数据组加新分区会自动受保护，不用记得补 requiresUnlock。
    expect(NavSectionGroup.data.requiresUnlock, isTrue);
    for (final group in <NavSectionGroup>[
      NavSectionGroup.capability,
      NavSectionGroup.builtin,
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
      NavSectionGroup.builtin,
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

  test('协作主题不再是导航分区', () {
    expect(
      kNavSections.map((section) => section.title),
      isNot(contains('主题')),
      reason: '主题是分身对话的附属功能，不占一级导航',
    );
  });

  test('角标只挂在对应分区上', () {
    final badges = {
      for (final section in kNavSections) section.id: section.badge,
    };

    expect(badges[NavSectionId.tasks], NavBadgeKind.runningTasks);
    expect(badges[NavSectionId.backup], NavBadgeKind.pendingBackup);
    expect(badges[NavSectionId.reminders], NavBadgeKind.pendingNotices);

    const badged = {
      NavSectionId.tasks,
      NavSectionId.backup,
      NavSectionId.reminders,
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

  test('提醒归扩展能力组，数据大盘归内置组', () {
    final byId = {for (final section in kNavSections) section.id: section};
    expect(byId[NavSectionId.reminders]?.title, '提醒');
    expect(byId[NavSectionId.reminders]?.group, NavSectionGroup.capability);
    expect(byId[NavSectionId.dashboard]?.title, '数据大盘');
    expect(byId[NavSectionId.dashboard]?.group, NavSectionGroup.builtin);
    expect(
      kSatelliteNavSections.map((section) => section.id),
      isNot(contains(NavSectionId.reminders)),
    );
    expect(
      kSatelliteNavSections.map((section) => section.id),
      isNot(contains(NavSectionId.dashboard)),
    );
  });
}
