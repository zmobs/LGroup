import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:test/test.dart';

void main() {
  test('parse continuation', () {
    final entries = parseAppLogLines(<String>[
      '2026-12-27 10:00:01.123 [INFO] [App] start',
      '2026-12-27 10:00:02.000 [ERROR] [Zone] boom',
      '    error: x',
    ]);
    expect(entries.length, 2);
    expect(entries[1].level, 'ERROR');
    expect(entries[1].detail, contains('error: x'));
  });
}
