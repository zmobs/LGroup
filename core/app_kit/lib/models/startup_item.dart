import 'dart:convert';

enum StartupItemKind { registry, startupFolder }

enum StartupItemScope { currentUser, allUsers }

class StartupItem {
  const StartupItem({
    required this.id,
    required this.name,
    required this.command,
    required this.kind,
    required this.scope,
    required this.location,
    required this.approvedLocation,
    required this.enabled,
    this.filePath,
  });

  final String id;
  final String name;
  final String command;
  final StartupItemKind kind;
  final StartupItemScope scope;

  /// 注册表键或启动文件夹的完整路径。
  final String location;
  final String approvedLocation;
  final String? filePath;
  final bool enabled;

  bool get isUserLevel => scope == StartupItemScope.currentUser;

  bool get isRegistry => kind == StartupItemKind.registry;

  String get kindLabel => isRegistry ? '注册表' : '启动文件夹';

  String get scopeLabel => isUserLevel ? '当前用户' : '所有用户';

  String get sourceLabel => '$kindLabel · $scopeLabel';

  String get displayCommand {
    final value = command.trim();
    return value.isEmpty ? '（无法读取启动命令）' : value;
  }

  factory StartupItem.fromMap(Map<String, Object?> map) {
    final kind = map['kind'] == 'startupFolder'
        ? StartupItemKind.startupFolder
        : StartupItemKind.registry;
    final scope = map['scope'] == 'allUsers'
        ? StartupItemScope.allUsers
        : StartupItemScope.currentUser;
    final name = map['name'] as String? ?? '';
    final location = map['location'] as String? ?? '';
    return StartupItem(
      id: '${kind.name}|${scope.name}|$location|$name',
      name: name,
      command: map['command'] as String? ?? '',
      kind: kind,
      scope: scope,
      location: location,
      approvedLocation: map['approvedLocation'] as String? ?? '',
      filePath: map['filePath'] as String?,
      enabled: map['enabled'] as bool? ?? true,
    );
  }

  static List<StartupItem> decodeList(String? text) {
    final value = text?.trim();
    if (value == null || value.isEmpty) {
      return const [];
    }

    final decoded = jsonDecode(value);
    if (decoded is! List) {
      return const [];
    }

    final items = <StartupItem>[];
    for (final raw in decoded) {
      if (raw is Map) {
        items.add(StartupItem.fromMap(Map<String, Object?>.from(raw)));
      }
    }
    return items;
  }
}

class StartupItemDraft {
  const StartupItemDraft({
    required this.name,
    required this.command,
    required this.scope,
  });

  final String name;
  final String command;
  final StartupItemScope scope;
}
