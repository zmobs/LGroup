import 'dart:async';

/// 延迟触发并串行执行保存任务。
///
/// [schedule] 会重置延迟计时器；[flush] 立即执行并取消待触发的任务。
/// 所有任务都排在同一条队列上，避免慢磁盘上旧写入最后完成并覆盖新内容。
class DebouncedSaver {
  DebouncedSaver({
    required this.onSave,
    this.delay = const Duration(milliseconds: 500),
  });

  final Future<bool> Function() onSave;
  final Duration delay;

  Timer? _timer;
  Future<void> _queue = Future<void>.value();

  void schedule() {
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(flush()));
  }

  void cancelPending() {
    _timer?.cancel();
    _timer = null;
  }

  Future<bool> flush() {
    cancelPending();
    return enqueue(onSave);
  }

  Future<T> enqueue<T>(Future<T> Function() task) {
    final pending = _queue.then((_) => task());
    _queue = pending.then<void>((_) {}, onError: (Object _) {});
    return pending;
  }
}
