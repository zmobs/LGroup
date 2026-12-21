import 'dart:async';
import 'dart:io';

import 'package:dobuilder_app_kit/services/script_runner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_script_');
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('runs a script and captures the exit code and output', () async {
    final script = File(p.join(tempDirectory.path, 'hello.bat'));
    await script.writeAsString(
      '@echo off\r\necho hello from quick tool\r\nexit /b 3\r\n',
    );

    const runner = ScriptRunner();
    final run = await runner.start(
      toolId: 'test',
      label: '测试脚本',
      scriptPath: script.path,
    );
    await _waitForExit(run);

    expect(run.isRunning, isFalse);
    expect(run.exitCode, 3);
    expect(run.output, contains('hello from quick tool'));
    expect(run.succeeded, isFalse);
  }, skip: !Platform.isWindows);

  test('passes cmd metacharacters through as literal arguments', () async {
    final directory = Directory(p.join(tempDirectory.path, 'with&space'));
    await directory.create();
    final script = File(p.join(directory.path, 'args.bat'));
    await script.writeAsString(
      '@echo off\r\nset "value=%~1"\r\necho "[%value%]"\r\n',
    );

    const runner = ScriptRunner();
    final run = await runner.start(
      toolId: 'test',
      label: '参数脚本',
      scriptPath: script.path,
      arguments: ['a&b'],
    );
    await _waitForExit(run);

    expect(run.exitCode, 0);
    expect(run.output, contains('[a&b]'));
  }, skip: !Platform.isWindows);

  test('runs .dart scripts through dart run', () async {
    final script = File(p.join(tempDirectory.path, 'hello.dart'));
    await script.writeAsString(
      'void main(List<String> args) { print("dart-args:\${args.join(",")}"); }\n',
    );

    const runner = ScriptRunner();
    final run = await runner.start(
      toolId: 'test',
      label: 'Dart 脚本',
      scriptPath: script.path,
      arguments: const ['one', 'two'],
    );
    await _waitForExit(run);

    expect(run.exitCode, 0);
    expect(run.output, contains('dart-args:one,two'));
  }, skip: !Platform.isWindows);

  test('reports a missing script', () async {
    const runner = ScriptRunner();

    await expectLater(
      runner.start(
        toolId: 'test',
        label: '测试脚本',
        scriptPath: p.join(tempDirectory.path, 'missing.bat'),
      ),
      throwsA(isA<ScriptException>()),
    );
  });
}

Future<void> _waitForExit(ScriptRun run) async {
  for (var attempt = 0; attempt < 100 && run.isRunning; attempt++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  if (run.isRunning) {
    throw TimeoutException('脚本运行超时');
  }
}
