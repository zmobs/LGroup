import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 按行读取 Dart 源码里的 import 语句。
Iterable<String> _importsOf(File file) {
  return file
      .readAsLinesSync()
      .map((line) => line.trim())
      .where((line) => line.startsWith('import '));
}

List<String> _dartFiles(String path) {
  final root = Directory(path);
  return [
    for (final entity in root.listSync(recursive: true))
      if (entity is File && entity.path.endsWith('.dart')) entity.path,
  ];
}

void main() {
  test('modules/task 不依赖界面、其他模块或提醒语义', () {
    final offenders = <String>[];
    for (final path in _dartFiles('../core/app_kit/lib/modules/task')) {
      for (final line in _importsOf(File(path))) {
        if (line.contains('material.dart') ||
            line.contains('modules/dashboard') ||
            line.contains('screens/') ||
            line.contains('widgets/') ||
            line.contains('reminder')) {
          offenders.add('$path: $line');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('modules/dashboard 不直接写任务中心记录', () {
    final offenders = <String>[];
    for (final path in _dartFiles(
      '../core/app_kit/lib/modules/dashboard/application',
    )) {
      final source = File(path).readAsStringSync();
      for (final method in const [
        'recordFinished(',
        'completeSuccess(',
        'completeFailed(',
        'completeSkipped(',
        'completeCancelled(',
      ]) {
        if (source.contains(method)) {
          offenders.add('$path: $method');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('modules/dashboard 的服务层不再自建周期定时器', () {
    final offenders = <String>[];
    for (final path in _dartFiles(
      '../core/app_kit/lib/modules/dashboard/application',
    )) {
      final source = File(path).readAsStringSync();
      if (source.contains('Timer.periodic')) {
        offenders.add(path);
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('modules/task 的调度器只向 TaskManager 提交，台账收口集中在 TaskManager', () {
    final scheduler = File(
      '../core/app_kit/lib/modules/task/scheduler/task_scheduler.dart',
    ).readAsStringSync();
    expect(scheduler.contains('TaskSubmission('), isTrue);
    expect(scheduler.contains('.submit('), isTrue);
    expect(scheduler.contains('completeSkipped('), isFalse);

    final manager = File(
      '../core/app_kit/lib/modules/task/runtime/task_manager.dart',
    ).readAsStringSync();
    expect(manager.contains('recordFinished('), isTrue);
    expect(manager.contains('completeSkipped('), isTrue);
  });
}
