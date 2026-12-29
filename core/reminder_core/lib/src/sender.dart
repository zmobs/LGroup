/// 发信人身份：与 `source`（投递来源/通道）区分开。
///
/// `source` 是自由字符串，用来表达从哪个通道投递；[ReminderSender] 描述
/// 「谁发的」——外部应用（带 `app id` 与认证标记）、本机设备、内置模块或
/// 命令行。旧数据没有 `sender` 时由客户端按 `source` 回退推导。
library;

/// 发信人类型；决定界面上的身份徽标与图标。
enum ReminderSenderKind {
  /// 用户本人（手工新建、日记提醒）。
  self,

  /// 本机设备或本机工具（自动化、构建守望、备份等）。
  device,

  /// 内置模块（条件规则、权限确认等）。
  builtin,

  /// 命令行 / agent 工具。
  cli,

  /// 外部应用（经服务端信箱接口投递）。
  externalApp,
}

/// 一条提醒/通知的发信人。
class ReminderSender {
  const ReminderSender({
    required this.kind,
    required this.id,
    required this.name,
    this.verified = false,
  });

  final ReminderSenderKind kind;

  /// 稳定标识：外部应用用 `app_*`，内置/本机用来源 id。
  final String id;

  /// 展示名，最长 [ReminderLimits.senderNameMaxLength] 字。
  final String name;

  /// 是否经过服务端/管理台登记认证（仅外部应用有意义）。
  final bool verified;

  bool get isExternal => kind == ReminderSenderKind.externalApp;

  ReminderSender copyWith({
    ReminderSenderKind? kind,
    String? id,
    String? name,
    bool? verified,
  }) {
    return ReminderSender(
      kind: kind ?? this.kind,
      id: id ?? this.id,
      name: name ?? this.name,
      verified: verified ?? this.verified,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    'id': id,
    'name': name,
    'verified': verified,
  };

  /// 宽松解析：结构不对返回 null。
  static ReminderSender? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = '${raw['id'] ?? ''}'.trim();
    final name = '${raw['name'] ?? ''}'.trim();
    if (id.isEmpty && name.isEmpty) {
      return null;
    }
    return ReminderSender(
      kind: _kindFromName('${raw['kind'] ?? ''}'),
      id: id.isEmpty ? name : id,
      name: name.isEmpty ? id : name,
      verified: raw['verified'] == true,
    );
  }

  /// 按旧 `source` 推导结构化发信人：新建/编辑提醒时自动补齐，客户端展示
  /// 不再依赖各自的来源目录；未知来源按外部应用处理且不带认证标记。
  static ReminderSender? forSource(String source) {
    final id = source.trim();
    if (id.isEmpty) {
      return null;
    }
    return switch (id) {
      'manual' => const ReminderSender(
        kind: ReminderSenderKind.self,
        id: 'self',
        name: '我',
      ),
      'diary' => const ReminderSender(
        kind: ReminderSenderKind.self,
        id: 'diary',
        name: '日记',
      ),
      'cli' => const ReminderSender(
        kind: ReminderSenderKind.cli,
        id: 'cli',
        name: '命令行',
      ),
      'condition' || '__condition__' => const ReminderSender(
        kind: ReminderSenderKind.builtin,
        id: 'builtin:condition',
        name: '条件规则',
      ),
      'approval' => const ReminderSender(
        kind: ReminderSenderKind.builtin,
        id: 'approval',
        name: '权限确认',
      ),
      'projects' => const ReminderSender(
        kind: ReminderSenderKind.builtin,
        id: 'projects',
        name: '工程',
      ),
      'build-watch' => const ReminderSender(
        kind: ReminderSenderKind.device,
        id: 'build-watch',
        name: '构建守望',
      ),
      'automation' => const ReminderSender(
        kind: ReminderSenderKind.device,
        id: 'automation',
        name: '自动化',
      ),
      'backup' => const ReminderSender(
        kind: ReminderSenderKind.device,
        id: 'backup',
        name: '备份',
      ),
      'quickTool' => const ReminderSender(
        kind: ReminderSenderKind.device,
        id: 'quickTool',
        name: '快捷入口',
      ),
      _ => ReminderSender(
        kind: ReminderSenderKind.externalApp,
        id: id,
        name: id,
      ),
    };
  }

  static ReminderSenderKind _kindFromName(String name) {
    for (final kind in ReminderSenderKind.values) {
      if (kind.name == name) {
        return kind;
      }
    }
    return ReminderSenderKind.externalApp;
  }
}
