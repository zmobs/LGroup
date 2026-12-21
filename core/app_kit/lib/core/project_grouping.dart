import '../models/project_record.dart';

/// 一个分组及其工程，供列表分组渲染。
class ProjectGroupView {
  const ProjectGroupView({required this.name, required this.records});

  /// 分组名；空串表示未分组。
  final String name;

  final List<ProjectRecord> records;

  bool get isUngrouped => name.trim().isEmpty;

  String get displayName => isUngrouped ? '未分组' : name;

  int get count => records.length;
}

/// 把工程按分组名归并，顺序由 [order] 决定。
///
/// - 先按保存的分组顺序输出（允许空分组，便于先建组再移动工程）；
/// - 再补上记录里出现过、但顺序表里没有的分组（按名称排序）；
/// - 未分组工程永远排最后。
///
/// 纯函数，方便单测；不负责持久化分组顺序。
List<ProjectGroupView> groupProjects(
  List<ProjectRecord> records,
  List<String> order,
) {
  final byGroup = <String, List<ProjectRecord>>{};
  for (final record in records) {
    byGroup
        .putIfAbsent(record.group.trim(), () => <ProjectRecord>[])
        .add(record);
  }

  final names = <String>[];
  void addName(String raw) {
    final name = raw.trim();
    if (name.isEmpty || names.contains(name)) {
      return;
    }
    names.add(name);
  }

  for (final name in order) {
    addName(name);
  }
  final extras =
      byGroup.keys
          .where((name) => name.isNotEmpty && !names.contains(name))
          .toList()
        ..sort();
  for (final name in extras) {
    addName(name);
  }

  final views = <ProjectGroupView>[
    for (final name in names)
      ProjectGroupView(name: name, records: byGroup[name] ?? const []),
  ];
  final ungrouped = byGroup[kUngroupedProjects];
  if (ungrouped != null && ungrouped.isNotEmpty) {
    views.add(ProjectGroupView(name: kUngroupedProjects, records: ungrouped));
  }
  return views;
}

/// 记录里实际出现过的分组名（不含未分组、去重、排序），供「移动分组」选择。
List<String> referencedGroupNames(List<ProjectRecord> records) {
  final names = <String>{
    for (final record in records)
      if (record.group.trim().isNotEmpty) record.group.trim(),
  }.toList()..sort();
  return names;
}

/// 规范化分组顺序表：去空、去重、保持原顺序。
List<String> normalizeGroupOrder(Iterable<String> names) {
  final result = <String>[];
  for (final raw in names) {
    final name = raw.trim();
    if (name.isEmpty || result.contains(name)) {
      continue;
    }
    result.add(name);
  }
  return result;
}
