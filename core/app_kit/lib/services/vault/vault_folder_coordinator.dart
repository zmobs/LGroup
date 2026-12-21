import 'dart:async';

/// 串行化托管文件夹的写入与备份读取，避免备份扫描到半提交状态或对象被
/// 清理时仍在读取。
class VaultFolderCoordinator {
  VaultFolderCoordinator._();

  static final VaultFolderCoordinator instance = VaultFolderCoordinator._();

  Future<void> _tail = Future<void>.value();

  Future<void Function()> acquire() async {
    final previous = _tail;
    final completer = Completer<void>();
    _tail = completer.future;
    await previous;
    var released = false;
    return () {
      if (released) {
        return;
      }
      released = true;
      completer.complete();
    };
  }

  Future<T> run<T>(Future<T> Function() action) async {
    final release = await acquire();
    try {
      return await action();
    } finally {
      release();
    }
  }
}
