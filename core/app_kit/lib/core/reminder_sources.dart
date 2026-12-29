import 'package:flutter/material.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderSender, ReminderSenderKind;

/// 提醒来源的分组，用于筛选栏的稳定排序。
///
/// 分组描述「谁发起的」：我 / 内置模块 / 本机工具 / 外部应用。未登记的
/// 来源统一落到 [external]，界面上保留原始 id 并标注「外部」，不静默吞掉。
enum ReminderSourceGroup { me, builtin, tools, external }

extension ReminderSourceGroupLabel on ReminderSourceGroup {
  String get label => switch (this) {
    ReminderSourceGroup.me => '我',
    ReminderSourceGroup.builtin => '内置模块',
    ReminderSourceGroup.tools => '本机工具',
    ReminderSourceGroup.external => '外部应用',
  };
}

/// 一个来源的展示信息：稳定 id → 中文名 + 图标 + 分组。
class ReminderSourceInfo {
  const ReminderSourceInfo({
    required this.id,
    required this.label,
    required this.icon,
    required this.group,
    this.external = false,
  });

  final String id;
  final String label;
  final IconData icon;
  final ReminderSourceGroup group;

  /// 未登记来源：标签保留原始 id，并追加「外部」。
  final bool external;

  String get displayLabel => external ? '$label · 外部' : label;
}

/// 提醒来源目录：只做展示映射，不改 `source` 落盘格式与 CLI `--source` 语义。
abstract final class ReminderSourceCatalog {
  /// 条件规则在列表里的伪来源；不对应 `Reminder.source` 的落盘值。
  static const String condition = '__condition__';

  static const Map<String, ReminderSourceInfo> _known =
      <String, ReminderSourceInfo>{
        condition: ReminderSourceInfo(
          id: condition,
          label: '条件规则',
          icon: Icons.rule_rounded,
          group: ReminderSourceGroup.builtin,
        ),
        'diary': ReminderSourceInfo(
          id: 'diary',
          label: '日记',
          icon: Icons.auto_stories_outlined,
          group: ReminderSourceGroup.me,
        ),
        'manual': ReminderSourceInfo(
          id: 'manual',
          label: '我',
          icon: Icons.person_outline_rounded,
          group: ReminderSourceGroup.me,
        ),
        'cli': ReminderSourceInfo(
          id: 'cli',
          label: '命令行',
          icon: Icons.terminal_rounded,
          group: ReminderSourceGroup.tools,
        ),
        'projects': ReminderSourceInfo(
          id: 'projects',
          label: '工程',
          icon: Icons.widgets_outlined,
          group: ReminderSourceGroup.builtin,
        ),
        'approval': ReminderSourceInfo(
          id: 'approval',
          label: '权限确认',
          icon: Icons.verified_user_outlined,
          group: ReminderSourceGroup.builtin,
        ),
        'build-watch': ReminderSourceInfo(
          id: 'build-watch',
          label: '构建守望',
          icon: Icons.precision_manufacturing_outlined,
          group: ReminderSourceGroup.tools,
        ),
        'automation': ReminderSourceInfo(
          id: 'automation',
          label: '自动化',
          icon: Icons.bolt_outlined,
          group: ReminderSourceGroup.tools,
        ),
        'backup': ReminderSourceInfo(
          id: 'backup',
          label: '备份',
          icon: Icons.backup_outlined,
          group: ReminderSourceGroup.tools,
        ),
        'quickTool': ReminderSourceInfo(
          id: 'quickTool',
          label: '快捷入口',
          icon: Icons.flash_on_outlined,
          group: ReminderSourceGroup.tools,
        ),
      };

  /// 解析来源 id；未登记的原样保留并归入「外部应用」。
  static ReminderSourceInfo resolve(String raw) {
    final id = raw.trim();
    final known = _known[id];
    if (known != null) {
      return known;
    }
    if (id.isEmpty) {
      return const ReminderSourceInfo(
        id: '',
        label: '未知来源',
        icon: Icons.help_outline_rounded,
        group: ReminderSourceGroup.external,
        external: true,
      );
    }
    return ReminderSourceInfo(
      id: id,
      label: id,
      icon: Icons.apps_outlined,
      group: ReminderSourceGroup.external,
      external: true,
    );
  }

  /// 按「分组顺序 → 中文名」排序，供筛选栏稳定展示。
  static int compare(ReminderSourceInfo a, ReminderSourceInfo b) {
    final group = a.group.index.compareTo(b.group.index);
    if (group != 0) {
      return group;
    }
    return a.label.compareTo(b.label);
  }
}

/// 发信人展示信息：结构化 `sender` 优先，旧数据按来源目录回退推导。
class ReminderSenderInfo {
  const ReminderSenderInfo({
    required this.id,
    required this.name,
    required this.kind,
    required this.icon,
    this.verified = false,
    this.sourceLabel,
  });

  final String id;
  final String name;
  final ReminderSenderKind kind;
  final IconData icon;

  /// 外部应用经服务端/管理台登记认证。
  final bool verified;

  /// 发信人与来源不同时的次要说明（如来源通道名）。
  final String? sourceLabel;

  String get kindLabel => switch (kind) {
    ReminderSenderKind.self => '我',
    ReminderSenderKind.device => '本机',
    ReminderSenderKind.builtin => '内置模块',
    ReminderSenderKind.cli => '命令行',
    ReminderSenderKind.externalApp => '外部应用',
  };

  String get displayName => verified ? '$name · 已认证' : name;
}

/// 发信人目录：把结构化 `sender` 或旧 `source` 统一成界面展示模型。
abstract final class ReminderSenderCatalog {
  static const String _selfId = 'self';
  static const String _legacyConditionId = 'builtin:condition';

  /// 解析发信人：`sender` 非空时直接采用；否则按 `source` 回退。
  static ReminderSenderInfo resolve(ReminderSender? sender, String source) {
    if (sender != null && sender.name.trim().isNotEmpty) {
      final sourceInfo = ReminderSourceCatalog.resolve(source);
      final name = sender.name.trim();
      return ReminderSenderInfo(
        id: sender.id.trim().isEmpty ? name : sender.id.trim(),
        name: name,
        kind: sender.kind,
        icon: _iconFor(sender.kind),
        verified: sender.verified,
        sourceLabel: source.trim().isEmpty || sourceInfo.label == name
            ? null
            : sourceInfo.displayLabel,
      );
    }
    return fromSource(source);
  }

  /// 旧数据回退：按来源分组推导发信人类型与名称。
  static ReminderSenderInfo fromSource(String source) {
    final info = ReminderSourceCatalog.resolve(source);
    if (source.trim() == ReminderSourceCatalog.condition) {
      return ReminderSenderInfo(
        id: _legacyConditionId,
        name: info.label,
        kind: ReminderSenderKind.builtin,
        icon: _iconFor(ReminderSenderKind.builtin),
      );
    }
    final kind = switch (info.group) {
      ReminderSourceGroup.me => ReminderSenderKind.self,
      ReminderSourceGroup.builtin => ReminderSenderKind.builtin,
      ReminderSourceGroup.tools =>
        info.id == 'cli' ? ReminderSenderKind.cli : ReminderSenderKind.device,
      ReminderSourceGroup.external => ReminderSenderKind.externalApp,
    };
    final id = info.group == ReminderSourceGroup.me && info.id == 'manual'
        ? _selfId
        : info.id.isEmpty
        ? 'unknown'
        : info.id;
    return ReminderSenderInfo(
      id: id,
      name: info.label,
      kind: kind,
      icon: _iconFor(kind),
    );
  }

  static IconData _iconFor(ReminderSenderKind kind) => switch (kind) {
    ReminderSenderKind.self => Icons.person_outline_rounded,
    ReminderSenderKind.device => Icons.computer_rounded,
    ReminderSenderKind.builtin => Icons.widgets_outlined,
    ReminderSenderKind.cli => Icons.terminal_rounded,
    ReminderSenderKind.externalApp => Icons.apps_outlined,
  };
}
