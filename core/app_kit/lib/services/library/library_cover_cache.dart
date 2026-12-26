import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show ImageProvider, MemoryImage;
import 'package:path/path.dart' as p;

/// 资料库音频内嵌封面的进程内缓存。
///
/// 插件只拿到不透明短地址 `library-cover://item/<id>`；宿主 `image` 组件经
/// `imageResolver` 查这里拿到 `MemoryImage`，避免把 base64 塞进插件状态或 UI 树。
final class LibraryCoverCache {
  LibraryCoverCache._();

  static final LibraryCoverCache instance = LibraryCoverCache._();

  static const String uriPrefix = 'library-cover://item/';
  static const int maxBytes = 2 * 1024 * 1024;
  static const int maxEntries = 32;

  final LinkedHashMap<String, Uint8List> _entries =
      LinkedHashMap<String, Uint8List>();

  String _key(Directory dataDirectory, String itemId) =>
      '${p.normalize(p.absolute(dataDirectory.path))}|$itemId';

  /// 存一张封面；超过 [maxBytes] 视为无效（返回 false）。超过容量按 LRU 淘汰。
  bool put(Directory dataDirectory, String itemId, Uint8List bytes) {
    if (itemId.trim().isEmpty || bytes.isEmpty || bytes.length > maxBytes) {
      return false;
    }
    final key = _key(dataDirectory, itemId.trim());
    _entries.remove(key);
    _entries[key] = bytes;
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    return true;
  }

  String uriFor(String itemId) => '$uriPrefix${itemId.trim()}';

  /// 按插件给的不透明短地址取封面；不是封面地址或缓存未命中时返回 null。
  ImageProvider? providerFor(Directory dataDirectory, String src) {
    final value = src.trim();
    if (!value.startsWith(uriPrefix)) {
      return null;
    }
    final itemId = value.substring(uriPrefix.length).trim();
    if (itemId.isEmpty) {
      return null;
    }
    final key = _key(dataDirectory, itemId);
    final bytes = _entries.remove(key);
    if (bytes == null) {
      return null;
    }
    // 命中后移到尾部，保持 LRU 顺序。
    _entries[key] = bytes;
    return MemoryImage(bytes);
  }

  /// 只用于测试：清空缓存。
  void clear() => _entries.clear();
}
