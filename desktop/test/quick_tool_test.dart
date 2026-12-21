import 'package:dobuilder_app_kit/models/quick_tool.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('round-trips a script quick tool through json', () {
    const tool = QuickTool(
      id: 'pack_debug_all',
      iconKey: 'bug',
      label: '打包调试',
      kind: QuickToolKind.script,
      scriptPath: r'D:\scripts\pack debug.bat',
      arguments: ['--out=dist', '--out', 'my dir'],
      workingDirectory: r'D:\scripts',
      runInBackground: false,
      artifactPattern: r'D:\dist\debug\admin\*\geo_client_admin.exe',
    );

    final restored = QuickTool.fromJson(tool.toJson());

    expect(restored.id, tool.id);
    expect(restored.iconKey, tool.iconKey);
    expect(restored.label, tool.label);
    expect(restored.kind, QuickToolKind.script);
    expect(restored.scriptPath, tool.scriptPath);
    expect(restored.arguments, tool.arguments);
    expect(restored.workingDirectory, tool.workingDirectory);
    expect(restored.runInBackground, isFalse);
    expect(restored.artifactPattern, tool.artifactPattern);
  });

  test('defaults missing json fields safely', () {
    final tool = QuickTool.fromJson(const {});

    expect(tool.kind, QuickToolKind.script);
    expect(tool.label, isEmpty);
    expect(tool.iconKey, 'play');
    expect(tool.arguments, isEmpty);
    expect(tool.runInBackground, isTrue);
    expect(tool.artifactPattern, isEmpty);
  });

  test('splits and formats quoted arguments', () {
    expect(splitArguments('--out=dist --name "my package"'), [
      '--out=dist',
      '--name',
      'my package',
    ]);
    expect(
      formatArguments(['--out=dist', '--name', 'my package']),
      '--out=dist --name "my package"',
    );
  });
}
