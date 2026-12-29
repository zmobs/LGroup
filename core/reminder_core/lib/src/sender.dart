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

  static ReminderSenderKind _kindFromName(String name) {
    for (final kind in ReminderSenderKind.values) {
      if (kind.name == name) {
        return kind;
      }
    }
    return ReminderSenderKind.externalApp;
  }
}
