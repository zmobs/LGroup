import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';

/// Hub 客户端只读缓存的单个 Hub 命名空间快照。
///
/// 内容是 Hub 权威响应的最小投影：最近大厅/主题消息（保留附件元数据与卡片字段）、
/// 主题列表、助手与设备名册。不保存令牌、凭据、Hub 私钥或模型密钥。
class HubClientCacheSnapshot {
  const HubClientCacheSnapshot({
    required this.hubId,
    required this.updatedAt,
    this.lobbyMessages = const <Map<String, dynamic>>[],
    this.topicMessages = const <String, List<Map<String, dynamic>>>{},
    this.topics = const <Map<String, dynamic>>[],
    this.bots = const <Map<String, dynamic>>[],
    this.devices = const <Map<String, dynamic>>[],
  });

  final String hubId;
  final int updatedAt;
  final List<Map<String, dynamic>> lobbyMessages;
  final Map<String, List<Map<String, dynamic>>> topicMessages;
  final List<Map<String, dynamic>> topics;
  final List<Map<String, dynamic>> bots;
  final List<Map<String, dynamic>> devices;

  Map<String, dynamic> toJson(int schemaVersion) => <String, dynamic>{
    'schema': schemaVersion,
    'hubId': hubId,
    'updatedAt': updatedAt,
    'lobbyMessages': lobbyMessages,
    'topicMessages': topicMessages,
    'topics': topics,
    'bots': bots,
    'devices': devices,
  };

  static HubClientCacheSnapshot? fromJson(
    Object? raw, {
    required int schemaVersion,
    String? expectedHubId,
  }) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    if (map['schema'] != schemaVersion) {
      return null;
    }
    final hubId = map['hubId'];
    final updatedAt = map['updatedAt'];
    if (hubId is! String ||
        hubId.trim().isEmpty ||
        updatedAt is! num ||
        (expectedHubId != null && hubId != expectedHubId)) {
      return null;
    }
    final topicMessages = <String, List<Map<String, dynamic>>>{};
    final rawTopicMessages = map['topicMessages'];
    if (rawTopicMessages is Map) {
      for (final entry in rawTopicMessages.entries) {
        final key = entry.key;
        if (key is! String || key.isEmpty) {
          continue;
        }
        final list = _mapList(entry.value, strict: true);
        if (list == null) {
          return null;
        }
        if (list.isNotEmpty) {
          topicMessages[key] = list;
        }
      }
    } else if (rawTopicMessages != null) {
      return null;
    }
    final lobby = _mapList(map['lobbyMessages'], strict: true);
    final topics = _mapList(map['topics'], strict: true);
    final bots = _mapList(map['bots'], strict: true);
    final devices = _mapList(map['devices'], strict: true);
    if (lobby == null || topics == null || bots == null || devices == null) {
      return null;
    }
    return HubClientCacheSnapshot(
      hubId: hubId,
      updatedAt: updatedAt.toInt(),
      lobbyMessages: lobby,
      topicMessages: topicMessages,
      topics: topics,
      bots: bots,
      devices: devices,
    );
  }

  static List<Map<String, dynamic>>? _mapList(
    Object? raw, {
    bool strict = false,
  }) {
    if (raw == null) {
      return const <Map<String, dynamic>>[];
    }
    if (raw is! List) {
      return strict ? null : const <Map<String, dynamic>>[];
    }
    final result = <Map<String, dynamic>>[];
    for (final item in raw) {
      if (item is! Map) {
        if (strict) {
          return null;
        }
        continue;
      }
      result.add(Map<String, dynamic>.from(item));
    }
    return result;
  }
}

/// Hub 客户端持久只读缓存：`<数据目录>/hub_client_cache/`。
///
/// - 按 `hubId` 哈希分命名空间，切换主终端不会串数据；
/// - `active.json` 记录最近活跃 Hub，离线冷启动据此加载（损坏时回退扫描最新有效快照）；
/// - 每个快照带 `schema` 版本与 `updatedAt`，超过 TTL 视为过期；
/// - 写入走跨进程文件锁 + 原子替换，并强制消息/主题数量与文件字节上限；
/// - 损坏/超限/读写失败只记日志，不向上抛异常打断客户端。
class HubClientCacheStore {
  HubClientCacheStore(
    Directory dataDirectory, {
    this.maxBytes = 2 * 1024 * 1024,
    this.ttl = const Duration(days: 7),
    this.maxLobbyMessages = 200,
    this.maxTopicMessages = 100,
    this.maxTopicScopes = 20,
    this.maxTopics = 100,
    this.maxBots = 100,
    this.maxDevices = 100,
  }) : root = Directory(p.join(dataDirectory.path, rootDirectoryName));

  static const String rootDirectoryName = 'hub_client_cache';
  static const int schemaVersion = 1;
  static const String snapshotFileName = 'snapshot.json';
  static const String activeFileName = 'active.json';
  static const String lockFileName = 'cache.lock';
  static const Duration _lockTimeout = Duration(seconds: 3);

  final Directory root;
  final int maxBytes;
  final Duration ttl;
  final int maxLobbyMessages;
  final int maxTopicMessages;
  final int maxTopicScopes;
  final int maxTopics;
  final int maxBots;
  final int maxDevices;

  Directory get _hubsDir => Directory(p.join(root.path, 'hubs'));

  File get _activeFile => File(p.join(root.path, activeFileName));

  File get _lockFile => File(p.join(root.path, lockFileName));

  /// 某 Hub 的缓存命名空间目录（用 hubId 的 SHA-256 前 24 位避免路径注入）。
  Directory namespaceDirectory(String hubId) {
    final key = crypto.sha256
        .convert(utf8.encode(hubId))
        .toString()
        .substring(0, 24);
    return Directory(p.join(_hubsDir.path, key));
  }

  File snapshotFile(String hubId) =>
      File(p.join(namespaceDirectory(hubId).path, snapshotFileName));

  /// 读取最近活跃 Hub 的快照；active 指针缺失/损坏时扫描最新有效快照。
  Future<HubClientCacheSnapshot?> loadActive() async {
    try {
      final active = await _readActiveHubId();
      if (active != null) {
        final snapshot = await loadHub(active);
        if (snapshot != null) {
          return snapshot;
        }
      }
      return await _loadNewestValidSnapshot();
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'HubCache',
        '读取只读缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  /// 读取指定 Hub 的快照；不存在、损坏、schema 不匹配或过期均返回 null。
  Future<HubClientCacheSnapshot?> loadHub(String hubId) async {
    if (hubId.trim().isEmpty) {
      return null;
    }
    final file = snapshotFile(hubId);
    try {
      if (!await file.exists()) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      final snapshot = HubClientCacheSnapshot.fromJson(
        decoded,
        schemaVersion: schemaVersion,
        expectedHubId: hubId,
      );
      if (snapshot == null) {
        AppLogger.instance.warn('HubCache', '缓存快照损坏或版本不匹配，忽略：${file.path}');
        return null;
      }
      if (_isExpired(snapshot.updatedAt)) {
        AppLogger.instance.info('HubCache', '缓存已过期，忽略并清理：$hubId');
        await _deleteQuietly(file);
        return null;
      }
      return snapshot;
    } on FormatException {
      AppLogger.instance.warn('HubCache', '缓存快照不是合法 JSON，忽略：${file.path}');
      return null;
    } on FileSystemException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'HubCache',
        '读取缓存快照失败：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'HubCache',
        '解析缓存快照失败：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  /// 写入快照：裁剪到数量/字节上限后原子写，并更新 active 指针。
  ///
  /// 内部使用同步文件锁/原子替换，保证调用方返回时文件句柄已关闭；
  /// 避免测试/退出阶段仍有后台写句柄占用数据目录。
  Future<void> save(HubClientCacheSnapshot snapshot) async {
    if (snapshot.hubId.trim().isEmpty) {
      return;
    }
    try {
      _withWriteLockSync(() {
        final payload = _buildBoundedPayload(snapshot);
        final file = snapshotFile(snapshot.hubId);
        file.parent.createSync(recursive: true);
        _writeStringAtomicallySync(file, jsonEncode(payload));
        _writeStringAtomicallySync(
          _activeFile,
          jsonEncode(<String, dynamic>{
            'hubId': snapshot.hubId,
            'updatedAt': snapshot.updatedAt,
          }),
        );
      });
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'HubCache',
        '写入只读缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 清理所有超过 TTL 的缓存命名空间；损坏/不可读的条目跳过不动。
  Future<void> cleanupExpired() async {
    try {
      if (!await _hubsDir.exists()) {
        return;
      }
      await _withWriteLock(() async {
        final hubsDir = _hubsDir;
        if (!await hubsDir.exists()) {
          return;
        }
        await for (final entity in hubsDir.list(followLinks: false)) {
          if (entity is! Directory) {
            continue;
          }
          final file = File(p.join(entity.path, snapshotFileName));
          try {
            if (!await file.exists()) {
              await _deleteDirQuietly(entity);
              continue;
            }
            final decoded = jsonDecode(await file.readAsString());
            final snapshot = HubClientCacheSnapshot.fromJson(
              decoded,
              schemaVersion: schemaVersion,
            );
            if (snapshot == null) {
              continue;
            }
            if (_isExpired(snapshot.updatedAt)) {
              await _deleteDirQuietly(entity);
              final active = await _readActiveHubId();
              if (active == snapshot.hubId) {
                await _deleteQuietly(_activeFile);
              }
            }
          } on Object {
            // 单个损坏文件不影响其它命名空间清理。
          }
        }
      });
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'HubCache',
        '清理过期缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 隐私清理：删除某个 Hub 的缓存。
  Future<void> clearHub(String hubId) async {
    if (hubId.trim().isEmpty) {
      return;
    }
    try {
      await _withWriteLock(() async {
        await _deleteDirQuietly(namespaceDirectory(hubId));
        final active = await _readActiveHubId();
        if (active == hubId) {
          await _deleteQuietly(_activeFile);
        }
      });
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'HubCache',
        '清理单个 Hub 缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 隐私清理：删除全部 Hub 客户端缓存（退出/注销时可选调用）。
  Future<void> clearAll() async {
    try {
      await _withWriteLock(() async {
        await _deleteQuietly(_activeFile);
        await _deleteDirQuietly(_hubsDir);
      });
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'HubCache',
        '清理全部缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  bool _isExpired(int updatedAt) {
    if (ttl < Duration.zero) {
      return false;
    }
    final age = DateTime.now().millisecondsSinceEpoch - updatedAt;
    return age > ttl.inMilliseconds;
  }

  Future<String?> _readActiveHubId() async {
    try {
      final file = _activeFile;
      if (!await file.exists()) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return null;
      }
      final hubId = decoded['hubId'];
      if (hubId is! String || hubId.trim().isEmpty) {
        return null;
      }
      return hubId;
    } on Object {
      return null;
    }
  }

  Future<HubClientCacheSnapshot?> _loadNewestValidSnapshot() async {
    final hubsDir = _hubsDir;
    if (!await hubsDir.exists()) {
      return null;
    }
    HubClientCacheSnapshot? newest;
    await for (final entity in hubsDir.list(followLinks: false)) {
      if (entity is! Directory) {
        continue;
      }
      final file = File(p.join(entity.path, snapshotFileName));
      try {
        if (!await file.exists()) {
          continue;
        }
        final decoded = jsonDecode(await file.readAsString());
        final snapshot = HubClientCacheSnapshot.fromJson(
          decoded,
          schemaVersion: schemaVersion,
        );
        if (snapshot == null || _isExpired(snapshot.updatedAt)) {
          continue;
        }
        if (newest == null || snapshot.updatedAt > newest.updatedAt) {
          newest = snapshot;
        }
      } on Object {
        // 跳过损坏的命名空间。
      }
    }
    return newest;
  }

  Map<String, dynamic> _buildBoundedPayload(HubClientCacheSnapshot snapshot) {
    final lobby = _sortedRecent(snapshot.lobbyMessages, maxLobbyMessages);
    final topicEntries = <MapEntry<String, List<Map<String, dynamic>>>>[];
    for (final entry in snapshot.topicMessages.entries) {
      if (entry.key.trim().isEmpty) {
        continue;
      }
      final trimmed = _sortedRecent(entry.value, maxTopicMessages);
      if (trimmed.isNotEmpty) {
        topicEntries.add(MapEntry(entry.key, trimmed));
      }
    }
    topicEntries.sort((a, b) {
      final at = _lastMessageTime(a.value);
      final bt = _lastMessageTime(b.value);
      return bt.compareTo(at);
    });
    final topicMessages = <String, List<Map<String, dynamic>>>{
      for (final entry in topicEntries.take(maxTopicScopes))
        entry.key: entry.value,
    };
    final topics = _sortedRecentTopics(snapshot.topics, maxTopics);
    final bots = _takeTail(snapshot.bots, maxBots);
    final devices = _takeTail(snapshot.devices, maxDevices);

    var payload = <String, dynamic>{
      ...HubClientCacheSnapshot(
        hubId: snapshot.hubId,
        updatedAt: snapshot.updatedAt,
        lobbyMessages: lobby,
        topicMessages: topicMessages,
        topics: topics,
        bots: bots,
        devices: devices,
      ).toJson(schemaVersion),
    };

    while (utf8.encode(jsonEncode(payload)).length > maxBytes) {
      if (_trimOneMessage(payload, 'lobbyMessages')) {
        continue;
      }
      final scopes = payload['topicMessages'];
      if (scopes is Map && scopes.isNotEmpty) {
        final keys = scopes.keys.map((key) => '$key').toList();
        var largestKey = keys.first;
        var largestLen = (scopes[largestKey] as List).length;
        for (final key in keys) {
          final len = (scopes[key] as List).length;
          if (len > largestLen) {
            largestKey = key;
            largestLen = len;
          }
        }
        if (largestLen > 1) {
          (scopes[largestKey] as List).removeAt(0);
        } else {
          scopes.remove(largestKey);
        }
        if (scopes.isEmpty) {
          payload.remove('topicMessages');
        }
        continue;
      }
      if (_trimOneMessage(payload, 'topics')) {
        continue;
      }
      if (_trimOneMessage(payload, 'bots')) {
        continue;
      }
      if (_trimOneMessage(payload, 'devices')) {
        continue;
      }
      // 只剩元数据仍超限（极端 hubId/配置），退化为空数据快照。
      payload = HubClientCacheSnapshot(
        hubId: snapshot.hubId,
        updatedAt: snapshot.updatedAt,
      ).toJson(schemaVersion);
      if (utf8.encode(jsonEncode(payload)).length <= maxBytes) {
        break;
      }
      break;
    }
    return payload;
  }

  bool _trimOneMessage(Map<String, dynamic> payload, String key) {
    final list = payload[key];
    if (list is List && list.isNotEmpty) {
      list.removeAt(0);
      return true;
    }
    return false;
  }

  List<Map<String, dynamic>> _sortedRecent(
    List<Map<String, dynamic>> items,
    int limit,
  ) {
    final sorted = List<Map<String, dynamic>>.of(items);
    sorted.sort((a, b) {
      final cmp = _messageTime(a).compareTo(_messageTime(b));
      if (cmp != 0) {
        return cmp;
      }
      final as = _messageSeq(a);
      final bs = _messageSeq(b);
      if (as != bs) {
        return as.compareTo(bs);
      }
      return '${a['id'] ?? ''}'.compareTo('${b['id'] ?? ''}');
    });
    if (sorted.length <= limit) {
      return sorted;
    }
    return sorted.sublist(sorted.length - limit);
  }

  List<Map<String, dynamic>> _sortedRecentTopics(
    List<Map<String, dynamic>> items,
    int limit,
  ) {
    final sorted = List<Map<String, dynamic>>.of(items);
    sorted.sort((a, b) {
      final al = a['lastActiveAt'];
      final bl = b['lastActiveAt'];
      return (bl is num ? bl.toInt() : 0).compareTo(al is num ? al.toInt() : 0);
    });
    if (sorted.length <= limit) {
      return sorted;
    }
    return sorted.sublist(0, limit);
  }

  List<Map<String, dynamic>> _takeTail(
    List<Map<String, dynamic>> items,
    int limit,
  ) {
    if (items.length <= limit) {
      return List<Map<String, dynamic>>.of(items);
    }
    return items.sublist(items.length - limit);
  }

  int _messageTime(Map<String, dynamic> map) {
    final value = map['createdAt'];
    return value is num ? value.toInt() : 0;
  }

  int _messageSeq(Map<String, dynamic> map) {
    final value = map['seq'];
    return value is num ? value.toInt() : 0;
  }

  int _lastMessageTime(List<Map<String, dynamic>> messages) {
    var max = 0;
    for (final message in messages) {
      final value = _messageTime(message);
      if (value > max) {
        max = value;
      }
    }
    return max;
  }

  static int _syncTempCounter = 0;

  void _withWriteLockSync(void Function() action) {
    root.createSync(recursive: true);
    RandomAccessFile? handle;
    try {
      handle = _lockFile.openSync(mode: FileMode.append);
      final deadline = DateTime.now().add(_lockTimeout);
      var locked = false;
      while (true) {
        try {
          handle.lockSync(FileLock.exclusive);
          locked = true;
          break;
        } on FileSystemException {
          if (DateTime.now().isAfter(deadline)) {
            break;
          }
          sleep(const Duration(milliseconds: 20));
        }
      }
      if (!locked) {
        throw TimeoutException('获取缓存写锁超时');
      }
      action();
    } finally {
      if (handle != null) {
        try {
          handle.unlockSync();
        } on Object {
          // 忽略解锁失败。
        }
        try {
          handle.closeSync();
        } on Object {
          // 忽略关闭失败。
        }
      }
    }
  }

  void _writeStringAtomicallySync(File file, String content) {
    final suffix =
        '${DateTime.now().microsecondsSinceEpoch}-${_syncTempCounter++}';
    final temp = File('${file.path}.$suffix.tmp');
    try {
      temp.writeAsStringSync(content, flush: true);
      try {
        temp.renameSync(file.path);
      } on FileSystemException {
        try {
          if (file.existsSync()) {
            file.deleteSync();
          }
        } on Object {
          // 交给下面覆盖写兜底。
        }
        try {
          temp.renameSync(file.path);
        } on FileSystemException {
          file.writeAsStringSync(content, flush: true);
          try {
            if (temp.existsSync()) {
              temp.deleteSync();
            }
          } on Object {
            // 临时文件清理失败不影响写入结果。
          }
        }
      }
    } on Object {
      try {
        if (temp.existsSync()) {
          temp.deleteSync();
        }
      } on Object {
        // 忽略清理失败。
      }
      rethrow;
    }
  }

  Future<T> _withWriteLock<T>(Future<T> Function() action) async {
    await root.create(recursive: true);
    RandomAccessFile? handle;
    try {
      handle = await _lockFile.open(mode: FileMode.append);
      final deadline = DateTime.now().add(_lockTimeout);
      var locked = false;
      while (true) {
        try {
          await handle.lock(FileLock.exclusive);
          locked = true;
          break;
        } on FileSystemException {
          if (DateTime.now().isAfter(deadline)) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
      if (!locked) {
        throw TimeoutException('获取缓存写锁超时');
      }
      return await action();
    } finally {
      if (handle != null) {
        try {
          await handle.unlock();
        } on Object {
          // 忽略解锁失败。
        }
        try {
          await handle.close();
        } on Object {
          // 忽略关闭失败。
        }
      }
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // 清理失败不影响读路径。
    }
  }

  Future<void> _deleteDirQuietly(Directory directory) async {
    try {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } on FileSystemException {
      // 清理失败不影响读路径。
    }
  }
}
