import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import 'app_config.dart';

/// 一条长期记忆：一句可被再次注入 system prompt 的事实。
///
/// [scope] 为空表示全局；非空时只注入同名 scope（例如某个 bot id）。
/// [source] 只做来源标记（`explicit` 显式记住 / `auto` 自动提炼），不参与决策。
class AgentMemoryEntry {
  const AgentMemoryEntry({
    required this.id,
    required this.scope,
    required this.text,
    required this.source,
    required this.createdAt,
  });

  final String id;
  final String scope;
  final String text;
  final String source;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'scope': scope,
    'text': text,
    'source': source,
    'createdAt': createdAt.toIso8601String(),
  };

  static AgentMemoryEntry? fromJson(Object? raw) {
    if (raw is! Map || raw['text'] is! String) {
      return null;
    }
    final text = (raw['text'] as String).trim();
    if (text.isEmpty) {
      return null;
    }
    final createdRaw = raw['createdAt'];
    DateTime createdAt;
    if (createdRaw is String) {
      createdAt =
          DateTime.tryParse(createdRaw) ??
          DateTime.fromMillisecondsSinceEpoch(0);
    } else {
      createdAt = DateTime.fromMillisecondsSinceEpoch(0);
    }
    return AgentMemoryEntry(
      id: raw['id'] is String && (raw['id'] as String).isNotEmpty
          ? raw['id'] as String
          : 'm_${createdAt.microsecondsSinceEpoch}',
      scope: raw['scope'] is String ? raw['scope'] as String : '',
      text: text.length > maxTextLength
          ? text.substring(0, maxTextLength)
          : text,
      source: raw['source'] is String ? raw['source'] as String : 'explicit',
      createdAt: createdAt,
    );
  }

  static const int maxTextLength = 240;

  /// 去重键：大小写与所有空白都不敏感，避免「记住」同一件事产生多条
  /// （中文事实里加不加空格往往只是输入习惯差异）。
  String get dedupeKey =>
      '$scope\u0000${text.toLowerCase().replaceAll(RegExp(r'\s'), '')}';
}

/// 主终端大脑侧的长期记忆持久化。
///
/// 文件写在配置根目录的 `agent_memory.json`，锁定状态下也能读写；这不是聊天
/// 流水（真相源在服务端 `messages` 表），而是被显式要求记住的少量结构化事实，
/// 损坏后重建最多丢失记忆内容，不影响聊天本身。
class AgentMemoryStore {
  AgentMemoryStore({Directory? rootDirectory, AppConfig? config})
    : file = File(
        p.join(
          (rootDirectory ?? (config ?? AppConfig.instance).rootDirectory).path,
          fileName,
        ),
      );

  static const String fileName = 'agent_memory.json';
  static const int schemaVersion = 1;

  /// 按规范化路径共享实例。聊天页与常驻远程代理都会写同一个记忆文件，
  /// 各自持实例时 `load→modify→save` 会互相覆盖丢记忆；共用实例即共用写队列。
  /// 测试直接用构造函数的临时目录，不经过这里，天然隔离。
  static final Map<String, AgentMemoryStore> _sharedInstances =
      <String, AgentMemoryStore>{};

  static AgentMemoryStore shared({
    Directory? rootDirectory,
    AppConfig? config,
  }) {
    final dir = rootDirectory ?? (config ?? AppConfig.instance).rootDirectory;
    final key = p.normalize(p.absolute(dir.path));
    return _sharedInstances.putIfAbsent(
      key,
      () => AgentMemoryStore(rootDirectory: dir),
    );
  }

  /// 单条文本与总条数都设上限，避免记忆无限膨胀污染每次 prompt。
  static const int maxEntries = 100;

  final File file;
  Future<void> _writeQueue = Future<void>.value();

  Future<void> get idle => _writeQueue;

  Future<List<AgentMemoryEntry>> load() async {
    try {
      if (!await file.exists()) {
        return <AgentMemoryEntry>[];
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map || decoded['entries'] is! List) {
        return <AgentMemoryEntry>[];
      }
      final entries = <AgentMemoryEntry>[];
      for (final raw in decoded['entries'] as List) {
        final entry = AgentMemoryEntry.fromJson(raw);
        if (entry != null) {
          entries.add(entry);
        }
      }
      entries.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return entries.take(maxEntries).toList(growable: false);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'AgentMemory',
        '读取长期记忆失败：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return <AgentMemoryEntry>[];
    }
  }

  /// 新增或更新一条记忆；同 scope 同文本视为更新（刷新时间并前移）。
  Future<void> remember({
    required String text,
    String scope = '',
    String source = 'explicit',
  }) {
    final normalized = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isEmpty) {
      return Future<void>.value();
    }
    final truncated = normalized.length > AgentMemoryEntry.maxTextLength
        ? normalized.substring(0, AgentMemoryEntry.maxTextLength)
        : normalized;
    final next = _writeQueue.then((_) async {
      final entries = await load();
      final dedupeKey = AgentMemoryEntry(
        id: '',
        scope: scope,
        text: truncated,
        source: source,
        createdAt: DateTime.fromMillisecondsSinceEpoch(0),
      ).dedupeKey;
      final now = DateTime.now();
      final updated =
          entries.where((entry) => entry.dedupeKey != dedupeKey).toList()
            ..insert(
              0,
              AgentMemoryEntry(
                id: 'm_${now.microsecondsSinceEpoch}',
                scope: scope,
                text: truncated,
                source: source,
                createdAt: now,
              ),
            );
      await _save(updated.take(maxEntries).toList(growable: false));
    });
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  /// 删除一条记忆（按 id）；不存在时静默。
  Future<void> forget(String id) {
    final next = _writeQueue.then((_) async {
      final kept = (await load()).where((entry) => entry.id != id).toList();
      await _save(kept);
    });
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _save(List<AgentMemoryEntry> entries) {
    final payload = jsonEncode(<String, Object?>{
      'version': schemaVersion,
      'entries': [for (final entry in entries) entry.toJson()],
    });
    return writeStringAtomically(file, payload);
  }
}
