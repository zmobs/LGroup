List<MapEntry<String, List<Map<String, Object?>>>> groupTraceLocations(
  List<Map<String, Object?>> locations, {
  required bool Function(Map<String, Object?> location) isProgram,
}) {
  final groups = <String, List<Map<String, Object?>>>{};
  final groupOrder = <String>[];
  for (final location in locations) {
    final group = location['group'] as String? ?? '其他';
    if (!groups.containsKey(group)) {
      groupOrder.add(group);
    }
    groups.putIfAbsent(group, () => []).add(location);
  }

  return groups.entries.toList()..sort((a, b) {
    final aProgram = isProgram(a.value.first) ? 1 : 0;
    final bProgram = isProgram(b.value.first) ? 1 : 0;
    if (aProgram != bProgram) {
      return aProgram - bProgram;
    }
    return groupOrder.indexOf(a.key).compareTo(groupOrder.indexOf(b.key));
  });
}
