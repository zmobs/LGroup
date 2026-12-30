import 'dart:io';

import 'app_logger.dart';

/// 终止进程及其派生进程。
///
/// Windows 上 `Process.kill()` 只结束主进程；git push、用户脚本等会派生
/// 子进程并继承 stdout/stderr 管道，只杀主进程会让等待输出的 future 永远
/// 挂起。这里优先用 taskkill 结束整棵进程树；macOS 没有等价命令，改用
/// `ps` 反查子进程后逐个 kill。
Future<void> killProcessTree(Process process) async {
  if (Platform.isMacOS) {
    await _killTreeMacOS(process);
    return;
  }
  if (Platform.isWindows) {
    try {
      final result = await Process.run('taskkill', <String>[
        '/PID',
        '${process.pid}',
        '/T',
        '/F',
      ]);
      if (result.exitCode == 0) {
        return;
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ProcessTree',
        'taskkill 结束进程树失败，回退到 Process.kill：${process.pid}',
        error: error,
        stackTrace: stackTrace,
      );
      // 回退到 Process.kill。
    }
  }
  try {
    process.kill(ProcessSignal.sigkill);
  } catch (error, stackTrace) {
    AppLogger.instance.warn(
      'ProcessTree',
      '结束主进程失败：${process.pid}',
      error: error,
      stackTrace: stackTrace,
    );
    // 进程可能已经退出。
  }
}

/// 先按 `ppid` 建树收集后代，再「先子后主」发送 TERM，最后对残留补 KILL。
Future<void> _killTreeMacOS(Process process) async {
  final descendants = <int>[];
  try {
    final result = await Process.run('ps', const ['-axo', 'pid=,ppid=']);
    if (result.exitCode == 0) {
      final childrenByParent = <int, List<int>>{};
      for (final line in (result.stdout as String).split('\n')) {
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length < 2) {
          continue;
        }
        final pid = int.tryParse(parts[0]);
        final ppid = int.tryParse(parts[1]);
        if (pid == null || ppid == null) {
          continue;
        }
        childrenByParent.putIfAbsent(ppid, () => <int>[]).add(pid);
      }
      void collect(int parent) {
        for (final child in childrenByParent[parent] ?? const <int>[]) {
          collect(child);
          descendants.add(child);
        }
      }

      collect(process.pid);
    }
  } catch (error, stackTrace) {
    AppLogger.instance.warn(
      'ProcessTree',
      'ps 查询子进程失败，退化为只杀主进程：${process.pid}',
      error: error,
      stackTrace: stackTrace,
    );
    // ps 不可用时退化成只杀主进程。
  }

  final targets = <int>[...descendants, process.pid];
  for (final pid in targets) {
    try {
      await Process.run('kill', <String>['-TERM', '$pid']);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ProcessTree',
        '发送 TERM 失败：$pid',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
  await Future<void>.delayed(const Duration(milliseconds: 300));
  for (final pid in targets) {
    try {
      await Process.run('kill', <String>['-KILL', '$pid']);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ProcessTree',
        '发送 KILL 失败：$pid',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
