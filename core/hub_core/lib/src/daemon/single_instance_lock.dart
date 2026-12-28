import 'dart:io';

/// 基于 OS 文件锁的单实例锁：进程退出/崩溃时由系统自动释放，不依赖删除锁文件。
class SingleInstanceLock {
  SingleInstanceLock(this.file);

  final File file;
  RandomAccessFile? _handle;

  bool get isHeld => _handle != null;

  /// 非阻塞抢占锁：成功返回 true，已有存活实例持锁返回 false。
  ///
  /// 使用非阻塞 `FileLock.exclusive`；若平台实现阻塞（极少数文件系统异常）则由调用方
  /// 只在启动路径调用一次；正常 Windows/Linux/macOS 的 local FS 均为立即返回/抛错。
  bool tryAcquire() {
    if (_handle != null) {
      return true;
    }
    file.parent.createSync(recursive: true);
    final handle = file.openSync(mode: FileMode.append);
    try {
      handle.lockSync(FileLock.exclusive);
    } on FileSystemException {
      handle.closeSync();
      return false;
    }
    try {
      handle.truncateSync(0);
      handle.setPositionSync(0);
      handle.writeStringSync('$pid\n');
      handle.flushSync();
    } on FileSystemException {
      // 写 pid 失败不影响持锁。
    }
    _handle = handle;
    return true;
  }

  /// 释放锁并关闭句柄；不删除锁文件（避免删掉别的实例正在使用的 inode）。
  void release() {
    final handle = _handle;
    _handle = null;
    if (handle == null) {
      return;
    }
    try {
      handle.unlockSync();
    } on FileSystemException {
      // 忽略解锁失败；close 会释放锁。
    }
    try {
      handle.closeSync();
    } on FileSystemException {
      // 忽略关闭失败。
    }
  }
}
