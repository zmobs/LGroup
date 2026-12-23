import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../data/app_config.dart';
import '../../data/app_paths.dart';
import '../../models/web_bookmark.dart';
import 'bookmark_icon_service.dart';

/// 网址收藏插件的数据存储、站点图标缓存与系统浏览器调用。
///
/// 书签保存在数据目录的 `web_bookmarks.json`（与日记、音乐、密码库同目录），
/// 因此会被备份系统当作普通文件加密上传并随整份数据目录恢复。站点图标抓下来
/// 后按 64px PNG 缓存在数据目录的 `bookmark_icons/` 里，只当缓存用：删掉或换机器
/// 后会自动重新抓取。老版本放在 `config.json` 的 `plugins.web_bookmarks.bookmarks`，
/// 首次加载时自动迁移。修改后通过 [ChangeNotifier] 通知插件页立即刷新。
class BookmarkService extends ChangeNotifier {
  BookmarkService({
    AppConfig? config,
    Directory? dataDirectory,
    Future<bool> Function(Uri uri)? launcher,
    BookmarkIconService? iconService,
  }) : _config = config ?? AppConfig.instance,
       _dataDirectory =
           dataDirectory ??
           config?.defaultDataDirectory ??
           AppConfig.instance.defaultDataDirectory,
       _launcher = launcher ?? _defaultLauncher,
       _icons = iconService ?? BookmarkIconService();

  static final BookmarkService instance = BookmarkService();

  static const String pluginId = 'web_bookmarks';
  static const String bookmarksKey = 'bookmarks';
  static const int maxBookmarks = 200;

  /// 一次「重新获取全部图标」同时抓取的条数。
  static const int iconFetchConcurrency = 3;

  final AppConfig _config;
  final Future<bool> Function(Uri uri) _launcher;
  final BookmarkIconService _icons;

  Directory _dataDirectory;
  List<WebBookmark> _bookmarks = const [];
  bool _loaded = false;
  Future<void>? _loadFuture;
  bool _saving = false;
  Future<void> _writeLock = Future<void>.value();

  /// 本会话已经尝试抓过图标的书签，失败后不再随每次重建重试。
  final Set<String> _iconAttempted = <String>{};

  /// 正在抓取图标的书签，避免同一张图标被并发重复抓。
  final Map<String, Future<bool>> _iconFutures = <String, Future<bool>>{};

  /// 图标文件名里的自增序号，保证同一毫秒内刷新也能换到新文件名。
  int _iconSequence = 0;

  /// 图标 data URL 缓存；DSL 列表用 `data:image/png;base64,...` 展示本地图标，
  /// 同一张图标只读盘与编码一次。
  final Map<String, String> _iconDataUrls = <String, String>{};

  /// 单张图标转 data URL 的体积上限，挡住异常大的缓存文件。
  static const int maxIconDataBytes = 512 * 1024;

  static Future<bool> _defaultLauncher(Uri uri) {
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  List<WebBookmark> get bookmarks => List<WebBookmark>.unmodifiable(_bookmarks);

  /// 现有分组名（按首次出现顺序，不含「未分组」）。
  List<String> get groupNames {
    final seen = <String>{};
    final names = <String>[];
    for (final bookmark in _bookmarks) {
      if (bookmark.group.isNotEmpty && seen.add(bookmark.group)) {
        names.add(bookmark.group);
      }
    }
    return List<String>.unmodifiable(names);
  }

  bool get loaded => _loaded;

  bool get saving => _saving;

  bool get isEmpty => _bookmarks.isEmpty;

  File get _file =>
      File(p.join(_dataDirectory.path, AppPaths.webBookmarksFileName));

  Directory get _iconsDirectory => Directory(
    p.join(_dataDirectory.path, AppPaths.bookmarkIconsDirectoryName),
  );

  /// 绑定当前数据目录，切换目录或恢复后调用。
  Future<void> configure(Directory dataDirectory) async {
    if (p.equals(_dataDirectory.path, dataDirectory.path)) {
      return;
    }
    _dataDirectory = dataDirectory;
    await reload();
  }

  /// 丢弃缓存重新读取，供数据目录切换与恢复完成后调用。
  Future<void> reload() async {
    _loaded = false;
    _loadFuture = null;
    _iconAttempted.clear();
    _iconDataUrls.clear();
    await load();
  }

  Future<void> load() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loadFuture ??= _load().whenComplete(() {
      _loadFuture = null;
    });
  }

  Future<void> _load() async {
    final file = _file;
    if (!await file.exists()) {
      await _migrateLegacy(file);
    }
    var bookmarks = const <WebBookmark>[];
    if (await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          bookmarks = _readBookmarks(decoded[bookmarksKey]);
        }
      } catch (error) {
        AppLogger.instance.warn(
          'Bookmark',
          '读取书签文件失败：${file.path}',
          error: error,
        );
      }
    }
    _bookmarks = bookmarks;
    _loaded = true;
    notifyListeners();
  }

  /// 把旧版 `config.json` 里的书签搬到数据目录，只做一次。
  Future<void> _migrateLegacy(File target) async {
    try {
      final values = await _config.readPluginConfig(pluginId);
      final legacy = _readBookmarks(values[bookmarksKey]);
      if (legacy.isEmpty) {
        return;
      }
      await writeStringAtomically(
        target,
        jsonEncode(<String, Object?>{
          bookmarksKey: legacy.map((item) => item.toJson()).toList(),
        }),
      );
      await _config.writePluginConfig(pluginId, const <String, dynamic>{});
      AppLogger.instance.info(
        'Bookmark',
        '已从 config.json 迁移 ${legacy.length} 条网址收藏',
      );
    } catch (error) {
      // 迁移失败不阻断新文件的使用，下次启动还会再试一次。
      AppLogger.instance.warn('Bookmark', '迁移旧网址收藏失败', error: error);
    }
  }

  static List<WebBookmark> _readBookmarks(Object? raw) {
    if (raw is! List) {
      return const [];
    }
    final bookmarks = <WebBookmark>[];
    final seenIds = <String>{};
    for (final item in raw) {
      if (item is! Map) {
        continue;
      }
      final bookmark = WebBookmark.fromJson(Map<String, dynamic>.from(item));
      if (bookmark.url.isEmpty || !seenIds.add(bookmark.id)) {
        continue;
      }
      bookmarks.add(bookmark);
      if (bookmarks.length >= maxBookmarks) {
        break;
      }
    }
    return List<WebBookmark>.unmodifiable(bookmarks);
  }

  /// 覆盖保存全部书签；顺序就是插件页列表里的展示顺序。
  ///
  /// 网址变了的收藏会清掉旧图标并重新抓取；新加的收藏也会顺手抓一次图标；
  /// 被删掉的收藏，它的图标文件一并清掉。抓取在后台进行，不阻塞保存。
  Future<void> save(List<WebBookmark> bookmarks) async {
    final normalized = _normalizeForSave(bookmarks);
    final previous = _bookmarks;
    final previousById = <String, WebBookmark>{
      for (final item in previous) item.id: item,
    };

    final next = <WebBookmark>[];
    final iconsToDelete = <String>{};
    final iconsToFetch = <WebBookmark>[];
    for (final bookmark in normalized) {
      final old = previousById[bookmark.id];
      final urlChanged = old != null && old.url != bookmark.url;
      if (urlChanged) {
        _iconAttempted.remove(bookmark.id);
        final oldIcon = old.iconFileName;
        if (oldIcon != null) {
          iconsToDelete.add(oldIcon);
        }
        final cleared = bookmark.copyWith(clearIcon: true);
        next.add(cleared);
        iconsToFetch.add(cleared);
        continue;
      }
      next.add(bookmark);
      if (old == null) {
        iconsToFetch.add(bookmark);
      }
    }
    final nextIds = <String>{for (final item in next) item.id};
    for (final entry in previousById.entries) {
      final icon = entry.value.iconFileName;
      if (!nextIds.contains(entry.key) && icon != null) {
        iconsToDelete.add(icon);
      }
    }

    _saving = true;
    notifyListeners();
    try {
      _bookmarks = List<WebBookmark>.unmodifiable(next);
      _loaded = true;
      await _persist();
    } finally {
      _saving = false;
      notifyListeners();
    }

    for (final name in iconsToDelete) {
      unawaited(_deleteIconFile(name));
    }
    for (final bookmark in iconsToFetch) {
      unawaited(_fetchIcon(bookmark));
    }
  }

  static List<WebBookmark> _normalizeForSave(List<WebBookmark> bookmarks) {
    final next = <WebBookmark>[];
    final seenIds = <String>{};
    for (final bookmark in bookmarks) {
      final url = bookmark.url.trim();
      if (url.isEmpty || !seenIds.add(bookmark.id)) {
        continue;
      }
      final title = bookmark.title.trim();
      next.add(
        WebBookmark(
          id: bookmark.id,
          title: title.isEmpty ? (normalizeWebUrl(url)?.host ?? url) : title,
          url: url,
          group: WebBookmark.sanitizeGroup(bookmark.group),
          iconFileName: WebBookmark.sanitizeIconFileName(bookmark.iconFileName),
        ),
      );
      if (next.length >= maxBookmarks) {
        break;
      }
    }
    return next;
  }

  /// 书签图标的本地文件；没有图标或文件名非法时返回 null。
  File? iconFileFor(WebBookmark bookmark) {
    final name = WebBookmark.sanitizeIconFileName(bookmark.iconFileName);
    if (name == null) {
      return null;
    }
    return File(p.join(_iconsDirectory.path, name));
  }

  /// 确保这条收藏的图标已经在本地；没有就后台抓一次（同一次运行里只试一次）。
  Future<void> ensureIcon(WebBookmark bookmark) async {
    if (_iconFutures.containsKey(bookmark.id)) {
      return;
    }
    final file = iconFileFor(bookmark);
    if (file != null && await file.exists()) {
      return;
    }
    if (!_iconAttempted.add(bookmark.id)) {
      return;
    }
    await _fetchIcon(bookmark);
  }

  /// 重新抓取一条收藏的图标（用户主动点「刷新图标」时用），返回是否成功。
  Future<bool> refreshIcon(WebBookmark bookmark) async {
    _iconAttempted.add(bookmark.id);
    final inFlight = _iconFutures[bookmark.id];
    if (inFlight != null) {
      // 上一次抓取还在跑：等它收尾再抓，避免两次写入互相覆盖。
      await inFlight;
    }
    return _fetchIcon(bookmark);
  }

  /// 重新抓取全部图标，返回更新成功的条数。
  Future<int> refreshAllIcons() async {
    final snapshot = List<WebBookmark>.of(_bookmarks);
    var updated = 0;
    for (var i = 0; i < snapshot.length; i += iconFetchConcurrency) {
      final batch = snapshot
          .skip(i)
          .take(iconFetchConcurrency)
          .toList(growable: false);
      final results = await Future.wait(batch.map(refreshIcon));
      updated += results.where((succeeded) => succeeded).length;
    }
    return updated;
  }

  /// 等这条收藏的站点信息抓取完成（标题 + 图标），返回最新数据。
  ///
  /// 抓取本身由 [save] 在后台启动，这里复用同一份在途任务，保存后能立刻拿到
  /// 自动补全的标题与图标；超时由调用方控制。
  Future<WebBookmark?> enrich(WebBookmark bookmark) async {
    await _fetchIcon(bookmark);
    return _bookmarkById(bookmark.id);
  }

  /// 书签图标的 data URL（`data:image/png;base64,...`），DSL 列表直接展示。
  Future<String?> iconDataUrl(WebBookmark bookmark) async {
    final name = WebBookmark.sanitizeIconFileName(bookmark.iconFileName);
    if (name == null) {
      return null;
    }
    final cached = _iconDataUrls[name];
    if (cached != null) {
      return cached;
    }
    final file = File(p.join(_iconsDirectory.path, name));
    try {
      if (!await file.exists()) {
        return null;
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > maxIconDataBytes) {
        return null;
      }
      final url = 'data:image/png;base64,${base64Encode(bytes)}';
      _iconDataUrls[name] = url;
      return url;
    } catch (error) {
      AppLogger.instance.debug('Bookmark', '读取图标缓存失败：$name（$error）');
      return null;
    }
  }

  /// 同一个书签的抓取只跑一份：已有在途任务就复用它，避免并发重复下载。
  Future<bool> _fetchIcon(WebBookmark bookmark) {
    final inFlight = _iconFutures[bookmark.id];
    if (inFlight != null) {
      return inFlight;
    }
    final future = _runIconFetch(bookmark).whenComplete(() {
      _iconFutures.remove(bookmark.id);
    });
    _iconFutures[bookmark.id] = future;
    return future;
  }

  Future<bool> _runIconFetch(WebBookmark bookmark) async {
    final uri = normalizeWebUrl(bookmark.url);
    if (uri == null) {
      return false;
    }
    try {
      final site = await _icons.fetchSite(uri);
      final current = _bookmarkById(bookmark.id);
      if (current == null || current.url != bookmark.url) {
        // 抓取期间书签被删掉或改成了别的网址，这次结果作废。
        return false;
      }
      var updated = current;
      var changed = false;
      final png = site.png;
      if (png != null && png.isNotEmpty) {
        final name = _newIconFileName(current);
        await writeBytesAtomically(
          File(p.join(_iconsDirectory.path, name)),
          png,
        );
        updated = updated.copyWith(iconFileName: name);
        changed = true;
      } else {
        AppLogger.instance.debug('Bookmark', '没有取到站点图标：${bookmark.url}');
      }
      // 名称还是域名默认值时，用页面标题补全；用户改过的名字不覆盖。
      final siteTitle = site.title?.trim() ?? '';
      if (siteTitle.isNotEmpty && _hasAutoTitle(updated)) {
        updated = updated.copyWith(title: siteTitle);
        changed = true;
      }
      if (!changed) {
        return false;
      }
      final previousIcon = current.iconFileName;
      _replaceBookmark(updated);
      await _persist();
      notifyListeners();
      if (updated.iconFileName != null &&
          previousIcon != null &&
          previousIcon != updated.iconFileName) {
        await _deleteIconFile(previousIcon);
      }
      return true;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Bookmark',
        '缓存站点图标失败：${bookmark.url}',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  /// 标题是否仍是「按域名生成的默认值」——只有这种标题允许被页面标题覆盖。
  static bool _hasAutoTitle(WebBookmark bookmark) {
    final host = bookmark.host;
    return host.isNotEmpty && bookmark.title.trim() == host;
  }

  /// 文件名里带时间戳与自增序号：刷新图标后换成新文件，图片缓存自然失效。
  String _newIconFileName(WebBookmark bookmark) {
    final safeId = bookmark.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final prefix = safeId.length > 48 ? safeId.substring(0, 48) : safeId;
    _iconSequence++;
    return '$prefix-${DateTime.now().millisecondsSinceEpoch}-$_iconSequence.png';
  }

  WebBookmark? _bookmarkById(String id) {
    for (final item in _bookmarks) {
      if (item.id == id) {
        return item;
      }
    }
    return null;
  }

  void _replaceBookmark(WebBookmark updated) {
    _bookmarks = List<WebBookmark>.unmodifiable(<WebBookmark>[
      for (final item in _bookmarks)
        if (item.id == updated.id) updated else item,
    ]);
  }

  /// 串行落盘：图标回填与用户保存可能同时发生，后一次快照必须在前一次之后写。
  Future<void> _persist() async {
    final previous = _writeLock;
    final done = Completer<void>();
    _writeLock = done.future;
    try {
      await previous;
    } catch (_) {
      // 上一次写入失败不影响这一次。
    }
    try {
      await writeStringAtomically(
        _file,
        jsonEncode(<String, Object?>{
          bookmarksKey: _bookmarks.map((item) => item.toJson()).toList(),
        }),
      );
    } catch (_) {
      done.complete();
      rethrow;
    }
    done.complete();
  }

  Future<void> _deleteIconFile(String fileName) async {
    final name = WebBookmark.sanitizeIconFileName(fileName);
    if (name == null) {
      return;
    }
    _iconDataUrls.remove(name);
    try {
      final file = File(p.join(_iconsDirectory.path, name));
      if (await file.exists()) {
        await file.delete();
      }
    } catch (error) {
      AppLogger.instance.warn('Bookmark', '删除图标缓存失败：$fileName', error: error);
    }
  }

  /// 用系统默认浏览器打开一条书签，返回是否成功发起。
  Future<bool> open(WebBookmark bookmark) async {
    final uri = normalizeWebUrl(bookmark.url);
    if (uri == null) {
      AppLogger.instance.warn('Bookmark', '网址无效：${bookmark.url}');
      return false;
    }
    try {
      final opened = await _launcher(uri);
      if (!opened) {
        AppLogger.instance.warn('Bookmark', '系统浏览器未能打开：${bookmark.url}');
      }
      return opened;
    } catch (error) {
      AppLogger.instance.error(
        'Bookmark',
        '打开网址失败：${bookmark.url}',
        error: error,
      );
      return false;
    }
  }
}
