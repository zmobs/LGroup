import 'dart:io';

import 'package:dobuilder_app_kit/core/quick_tool_logs.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('do_builder_run_logs_');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('writes one log per run and reads it back', () async {
    final path = await QuickToolLogs.write(
      rootDirectory: root,
      label: '打包调试',
      output: 'line1\n退出码 5\n',
      startedAt: DateTime(2026, 11, 14, 10, 11, 6),
    );

    expect(path, isNotNull);
    expect(File(path!).existsSync(), isTrue);
    expect(path, contains('logs'));
    expect(path, contains('20261114-101106'));
    expect(path, contains('打包调试'));
    expect(await QuickToolLogs.read(path), contains('退出码 5'));
  });

  test('keeps the tail when the output is very long', () async {
    final path = await QuickToolLogs.write(
      rootDirectory: root,
      label: 'build',
      output: '${'a' * (QuickToolLogs.maxChars + 100)}TAIL',
      startedAt: DateTime(2026, 11, 14, 10, 0, 0),
    );

    final text = await QuickToolLogs.read(path!);
    expect(text, endsWith('TAIL'));
    expect(text, startsWith('…（前'));
  });

  test('sanitizes the label into a file name', () async {
    final path = await QuickToolLogs.write(
      rootDirectory: root,
      label: 'a/b:c*d',
      output: 'x',
      startedAt: DateTime(2026, 11, 14, 10, 0, 0),
    );

    expect(path, isNotNull);
    expect(File(path!).existsSync(), isTrue);
  });

  test('prunes old logs and keeps the newest ones', () async {
    for (var minute = 0; minute < QuickToolLogs.maxKept + 5; minute++) {
      await QuickToolLogs.write(
        rootDirectory: root,
        label: 'run',
        output: 'out $minute',
        startedAt: DateTime(2026, 11, 14, 10).add(Duration(minutes: minute)),
      );
    }

    final files = QuickToolLogs.directoryFor(root)
        .listSync()
        .whereType<File>()
        .toList();
    expect(files, hasLength(QuickToolLogs.maxKept));
    expect(
      files.any((file) => file.path.endsWith('20261114-100000-run.log')),
      isFalse,
    );
  });

  test(
    'reads a missing log as a readable message instead of throwing',
    () async {
      final text = await QuickToolLogs.read('${root.path}\\nope.log');
      expect(text, contains('无法读取日志'));
    },
  );
}
