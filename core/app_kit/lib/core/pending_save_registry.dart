import 'dart:async';

import 'app_logger.dart';

typedef PendingSaveCallback = Future<void> Function();

class PendingSaveRegistry {
  PendingSaveRegistry._();

  static final Map<String, PendingSaveCallback> _savers =
      <String, PendingSaveCallback>{};

  static void register(String id, PendingSaveCallback flush) {
    _savers[id] = flush;
  }

  static void unregister(String id) {
    _savers.remove(id);
  }

  static Future<void> flushAll({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final pending = Map<String, PendingSaveCallback>.from(_savers);
    if (pending.isEmpty) {
      return;
    }
    await Future.wait([
      for (final entry in pending.entries)
        Future<void>(() async {
          try {
            await entry.value().timeout(timeout);
          } catch (error, stackTrace) {
            AppLogger.instance.error(
              'Shutdown',
              '退出前保存失败：${entry.key}',
              error: error,
              stackTrace: stackTrace,
            );
          }
        }),
    ]);
  }
}
