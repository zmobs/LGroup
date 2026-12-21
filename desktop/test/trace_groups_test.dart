import 'package:dobuilder_app_kit/core/trace_groups.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _location(
  String path,
  String group, {
  bool program = false,
}) {
  return {'path': path, 'group': group, 'isProgram': program};
}

void main() {
  test('groups locations by their group in first-seen order', () {
    final entries = groupTraceLocations([
      _location('/a', '配置'),
      _location('/b', '缓存'),
      _location('/c', '配置'),
    ], isProgram: (_) => false);

    expect(entries.map((entry) => entry.key), ['配置', '缓存']);
    expect(entries.first.value.map((item) => item['path']), ['/a', '/c']);
  });

  test('puts program groups after data groups', () {
    final entries = groupTraceLocations([
      _location('/bin/app', '程序', program: true),
      _location('/data', '数据'),
    ], isProgram: (location) => location['isProgram'] == true);

    expect(entries.map((entry) => entry.key), ['数据', '程序']);
  });

  test('falls back to the other group when group is missing', () {
    final entries = groupTraceLocations([
      {'path': '/a'},
    ], isProgram: (_) => false);

    expect(entries.single.key, '其他');
  });
}
