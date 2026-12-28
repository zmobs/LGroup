import 'dart:convert';
import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 在临时目录里用真实的 `single_instance_lock.dart` 源码 + 只依赖 dart:io 的探针
/// 启动子进程。不能直接 `dart run` 本包的脚本：Windows 上并行构建原生资源会因
/// 主测试进程已加载 sqlite3.dll 而无法覆盖 `.dart_tool/lib/sqlite3.dll`。
Future<String> _probe(Directory helperDir, String lockPath) async {
  final result = await Process.run(
    Platform.resolvedExecutable,
    <String>['lock_probe.dart', lockPath],
    workingDirectory: helperDir.path,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (result.exitCode != 0) {
    fail('lock probe 失败（${result.exitCode}）：${result.stderr}');
  }
  final lines = (result.stdout as String)
      .trim()
      .split(RegExp(r'\r?\n'))
      .where((line) => line.trim().isNotEmpty)
      .toList();
  return lines.isEmpty ? '' : lines.last.trim();
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_lock_');
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('持锁时其他进程无法抢占，释放后可重新获取', () async {
    final helperDir = Directory(p.join(temp.path, 'probe'))..createSync();
    File(p.join(helperDir.path, 'single_instance_lock.dart')).writeAsStringSync(
      File('lib/src/daemon/single_instance_lock.dart').readAsStringSync(),
    );
    File(p.join(helperDir.path, 'lock_probe.dart')).writeAsStringSync('''
import 'dart:io';
import 'single_instance_lock.dart';

void main(List<String> args) {
  final lock = SingleInstanceLock(File(args.first));
  final acquired = lock.tryAcquire();
  stdout.writeln(acquired ? 'acquired' : 'locked');
  lock.release();
}
''');

    final lockFile = File(p.join(temp.path, 'hub.lock'));
    final lock = SingleInstanceLock(lockFile);
    addTearDown(lock.release);
    expect(lock.tryAcquire(), isTrue);
    expect(lock.isHeld, isTrue);
    // 同进程重复获取是幂等的。
    expect(lock.tryAcquire(), isTrue);

    expect(await _probe(helperDir, lockFile.path), 'locked');

    lock.release();
    expect(lock.isHeld, isFalse);
    // Windows 上被锁文件不可读，释放后再验证 pid 已写入。
    expect(lockFile.readAsStringSync().trim(), '$pid');

    expect(await _probe(helperDir, lockFile.path), 'acquired');
  });

  test('重复 release 安全', () {
    final lockFile = File(p.join(temp.path, 'hub.lock'));
    final lock = SingleInstanceLock(lockFile);
    expect(lock.tryAcquire(), isTrue);
    lock.release();
    lock.release();
    expect(lock.isHeld, isFalse);
    // 释放后本进程可再次获取。
    expect(lock.tryAcquire(), isTrue);
    lock.release();
  });
}
