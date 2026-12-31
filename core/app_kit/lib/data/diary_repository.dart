import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import 'diary_attachment_markdown.dart';
import 'diary_page_file.dart';
import 'diary_pages.dart';
import 'diary_pages_migration.dart';
import 'diary_segment_docs.dart';
import 'diary_segment_file.dart';
import 'diary_repair.dart';
import 'diary_segment_markdown.dart';

class DiaryRepository {
  DiaryRepository(this._directory);

  static final RegExp _dateKeyPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// 同一数据目录下同一天的读写共享一条队列。
  ///
  /// 日记页和提醒服务可能同时操作同一天的文件，串行化可以避免一边读、一边写
  /// 导致的半截内容或互相覆盖。锁按"日期目录"划分，因为一天可能不止一个文件
  /// （后续的 Segment 独立文件也走同一把锁）。
  static final Map<String, Future<void>> _locks = {};

  final Directory _directory;

  Directory get dataDirectory => _directory;

  /// 当天日记目录：`<数据目录>/<date>`。
  Directory _dayDirectoryFor(String dateKey) =>
      Directory(p.join(_directory.path, _validatedDateKey(dateKey)));

  /// 主日记文件（新布局）：`<数据目录>/<date>/<date>.md`。
  File _fileFor(String dateKey) => File(
    p.join(_dayDirectoryFor(dateKey).path, '${_validatedDateKey(dateKey)}.md'),
  );

  /// 旧布局的平铺文件 `<数据目录>/<date>.md`，只读兼容。
  File _legacyFileFor(String dateKey) =>
      File(p.join(_directory.path, '${_validatedDateKey(dateKey)}.md'));

  String _validatedDateKey(String dateKey) {
    if (!_dateKeyPattern.hasMatch(dateKey)) {
      throw ArgumentError.value(dateKey, 'dateKey', 'Expected YYYY-MM-DD');
    }
    return dateKey;
  }

  /// 读路径：新布局优先，旧布局兜底；都不存在返回 null。
  Future<File?> _locateMainFile(String dateKey) async {
    final file = _fileFor(dateKey);
    if (await file.exists()) {
      return file;
    }
    final legacy = _legacyFileFor(dateKey);
    return await legacy.exists() ? legacy : null;
  }

  /// 写路径：确保当天走新布局，并把旧的平铺文件搬进日期目录。
  ///
  /// 同卷 rename 是原子的，不会出现写了一半的文件；搬完再写，避免新旧两份
  /// 同时存在导致内容分叉。
  Future<File> _prepareMainFile(String dateKey) async {
    final directory = _dayDirectoryFor(dateKey);
    await directory.create(recursive: true);
    final file = _fileFor(dateKey);
    if (await file.exists()) {
      return file;
    }
    final legacy = _legacyFileFor(dateKey);
    if (await legacy.exists()) {
      await legacy.rename(file.path);
    }
    return file;
  }

  /// 一天的内容清空后，目录里也没别的文件时把空目录一并删掉。
  Future<void> _pruneDayDirectory(String dateKey) async {
    final directory = _dayDirectoryFor(dateKey);
    if (!await directory.exists()) {
      return;
    }
    var empty = true;
    await for (final _ in directory.list(followLinks: false)) {
      empty = false;
      break;
    }
    if (empty) {
      await directory.delete();
    }
  }

  Future<String> contentFor(String dateKey) {
    return _synchronized(dateKey, () async {
      final day = await _readDay(dateKey);
      return _composePages(day.pages);
    });
  }

  Future<void> save(String dateKey, String content) {
    return _synchronized(dateKey, () async {
      final bundle = DiaryLegacyPages.convert(content, dateKey: dateKey);
      final previous = await _referencedSegmentFiles(dateKey);
      await _saveDay(dateKey, bundle.pages);
      // 旧平铺碎片升级成页目录后不再被索引引用，顺手删掉，避免同一段内容留两份。
      // 目录形态（`seg_x/content.md`）里可能还有额外文档，交给迁移处理，这里不动。
      final directory = _dayDirectoryFor(dateKey);
      for (final target in previous) {
        final segments = DiarySegmentFile.targetSegments(target);
        if (segments == null || segments.length != 1) {
          continue;
        }
        await _deleteQuietly(File(p.join(directory.path, segments.single)));
      }
    });
  }

  /// 读取旧格式的展开正文（页标记 + 内联碎片），供迁移使用。
  ///
  /// 新格式下返回的是页拼装文本，不含内联碎片；迁移是幂等的，重复读没有副作用。
  Future<String> legacyExpandedContentFor(String dateKey) {
    return _synchronized(dateKey, () => _readDayContent(dateKey));
  }

  /// 某天的目录路径（迁移搬运旧碎片目录时用）。
  Directory dayDirectoryOf(String dateKey) => _dayDirectoryFor(dateKey);

  /// 读取一天的全部页；没有内容时返回一个空默认页。
  Future<DiaryDay> loadDay(String dateKey) {
    return _synchronized(dateKey, () => _readDay(dateKey));
  }

  /// 整体保存一天：先写页文件，再写日索引，最后清理被移除的页目录。
  Future<void> saveDay(String dateKey, DiaryDay day) {
    return _synchronized(dateKey, () => _saveDay(dateKey, day.pages));
  }

  /// 追加一页（编辑器新建页、机器人追加内容共用）。
  Future<void> appendPage(String dateKey, DiaryPage page) {
    return _synchronized(dateKey, () async {
      final day = await _readDay(dateKey);
      final pages = [
        for (final item in day.pages)
          if (item.id != page.id) item,
        page,
      ];
      await _saveDay(dateKey, pages);
    });
  }

  Future<DiaryDay> _readDay(String dateKey) async {
    final main = await _locateMainFile(dateKey);
    if (main == null) {
      return DiaryDay(
        dateKey: dateKey,
        pages: [DiaryPage(id: '', title: '', body: '')],
      );
    }
    final raw = await main.readAsString();
    final directory = _dayDirectoryFor(dateKey);
    final ids = <String>[];
    for (final line in raw.split('\n')) {
      final id = DiaryPageFile.referencePageId(line);
      if (id != null) {
        ids.add(DiaryPageFile.directoryNameFor(id));
      }
    }
    if (ids.isEmpty) {
      // 旧格式（页标记 + 内联碎片）：读侧兜底转换，不写盘；迁移会正式落盘。
      final expanded = await _readDayContent(dateKey);
      final bundle = DiaryLegacyPages.convert(expanded, dateKey: dateKey);
      return DiaryDay(dateKey: dateKey, pages: bundle.pages);
    }

    final pages = <DiaryPage>[];
    for (final id in ids) {
      final file = File(
        p.join(
          directory.path,
          DiaryPageFile.pagesDirectoryName,
          id,
          DiaryPageFile.contentFileName,
        ),
      );
      if (!await file.exists()) {
        continue;
      }
      final page = DiaryPageFile.parse(
        await file.readAsString(),
        fallbackId: id,
      );
      pages.add(
        page.copyWith(
          body: DiaryAttachmentMarkdown.addFolderPrefix(
            page.body,
            '${DiaryPageFile.pagesDirectoryName}/$id',
          ),
        ),
      );
    }
    if (pages.isEmpty) {
      pages.add(DiaryPage(id: '', title: '', body: ''));
    }
    return DiaryDay(dateKey: dateKey, pages: pages);
  }

  Future<void> _saveDay(String dateKey, List<DiaryPage> rawPages) async {
    final directory = _dayDirectoryFor(dateKey);
    final pages = DiaryPages.ensureIds(rawPages);
    final meaningful = _persistedPages(pages);
    final main = await _prepareMainFile(dateKey);
    final pagesDirectory = Directory(
      p.join(directory.path, DiaryPageFile.pagesDirectoryName),
    );

    final written = <String>{};
    for (final page in meaningful) {
      final id = DiaryPageFile.directoryNameFor(page.id);
      written.add(id);
      final body = DiaryAttachmentMarkdown.removeFolderPrefix(
        page.body,
        '${DiaryPageFile.pagesDirectoryName}/$id',
      );
      final file = File(
        p.join(
          directory.path,
          DiaryPageFile.pagesDirectoryName,
          id,
          DiaryPageFile.contentFileName,
        ),
      );
      final text = DiaryPageFile.serialize(page.copyWith(body: body));
      if (!await file.exists() || await file.readAsString() != text) {
        await file.parent.create(recursive: true);
        await writeStringAtomically(file, text);
      }
    }

    if (await pagesDirectory.exists()) {
      await for (final item in pagesDirectory.list(followLinks: false)) {
        if (item is! Directory) {
          continue;
        }
        if (!written.contains(p.basename(item.path))) {
          await _deleteDirectoryQuietly(item);
        }
      }
    }

    final indexText = [
      for (final page in meaningful)
        DiaryPageFile.referenceLine(page.title, page.id),
    ].join('\n');
    if (indexText.trim().isEmpty) {
      if (await main.exists()) {
        await main.delete();
      }
    } else {
      await writeStringAtomically(main, indexText);
    }
    // 页目录被清空后顺手删掉 pages/，否则日期目录永远判不了空。
    if (await pagesDirectory.exists()) {
      var empty = true;
      await for (final _ in pagesDirectory.list(followLinks: false)) {
        empty = false;
        break;
      }
      if (empty) {
        await pagesDirectory.delete();
      }
    }
    await _pruneDayDirectory(dateKey);
  }

  String _composePages(List<DiaryPage> pages) {
    final composed = _persistedPages(pages);
    if (composed.isEmpty) {
      return '';
    }
    return DiaryPages.join(composed);
  }

  /// 决定哪些页需要落盘/拼装：第一页是默认页，只要还有任何子页就始终保留
  /// （即使标题、正文、状态、标签全空），避免空默认页被过滤后整目录被清理，
  /// 让有标题的子页顶替成第一页。只有一天完全没有内容时才整体省略。
  List<DiaryPage> _persistedPages(List<DiaryPage> pages) {
    if (pages.isEmpty) {
      return const <DiaryPage>[];
    }
    bool hasContent(DiaryPage page) =>
        page.title.trim().isNotEmpty ||
        page.body.trim().isNotEmpty ||
        page.hasStatus ||
        page.tags.any((tag) => tag.trim().isNotEmpty);
    final children = [
      for (final page in pages.skip(1))
        if (hasContent(page)) page,
    ];
    if (children.isEmpty) {
      return hasContent(pages.first)
          ? <DiaryPage>[pages.first]
          : const <DiaryPage>[];
    }
    return <DiaryPage>[pages.first, ...children];
  }

  /// 在锁内读取、修改并写回日记正文。
  ///
  /// 兼容旧调用：读端把页拼成旧格式（页标记），写回时再拆成一页一页。
  Future<String?> updateContent(
    String dateKey,
    String Function(String content) transform,
  ) {
    return _synchronized(dateKey, () async {
      final content = _composePages((await _readDay(dateKey)).pages);
      final updated = transform(content);
      if (updated == content) {
        return null;
      }
      final bundle = DiaryLegacyPages.convert(updated, dateKey: dateKey);
      await _saveDay(dateKey, bundle.pages);
      return updated;
    });
  }

  /// 读取一天的正文：主文件 + 它引用到的 Segment 文件。
  ///
  /// 交给界面的是**内联形态**（Segment 标记块原样展开），所以编辑器与预览
  /// 不需要知道 Segment 其实存在独立文件里。引用行指向的文件缺失或不是合法
  /// Segment 文件时，这一行原样保留，不吞掉用户内容。
  Future<String> _readDayContent(String dateKey) async {
    final file = await _locateMainFile(dateKey);
    if (file == null) {
      return '';
    }
    final raw = await file.readAsString();
    if (!raw.contains('](')) {
      return raw;
    }

    final directory = _dayDirectoryFor(dateKey);
    final lines = raw.split('\n');
    final out = <String>[];
    for (final line in lines) {
      final target = DiarySegmentFile.referenceTarget(line);
      if (target == null) {
        out.add(line);
        continue;
      }
      // 目标可能是平铺的 `seg_xxx.md`，也可能是目录形态的
      // `seg_xxx/content.md`；两种都拼在当天目录下。
      final segments = DiarySegmentFile.targetSegments(target);
      if (segments == null) {
        out.add(line);
        continue;
      }
      final segmentFile = File(p.joinAll([directory.path, ...segments]));
      if (!await segmentFile.exists()) {
        out.add(line);
        continue;
      }
      final segment = DiarySegmentFile.parse(await segmentFile.readAsString());
      if (segment == null) {
        out.add(line);
        continue;
      }
      // D6：碎片里的附件链接在磁盘上相对碎片目录，在内存里相对当天目录，
      // 预览与查看附件都按当天目录解析。写回时会改回去。
      if (segments.length > 1) {
        final folder = segments.first;
        segment.body = DiaryAttachmentMarkdown.addFolderPrefix(
          segment.body,
          folder,
        );
        for (final log in segment.logs) {
          log.text = DiaryAttachmentMarkdown.addFolderPrefix(log.text, folder);
        }
      }
      out.add(DiarySegmentFile.serialize(segment));
    }
    return out.join('\n');
  }

  /// 写入一天的正文：Segment 块各写一个目录，主文件只留引用行。
  ///
  /// 目录形态：碎片正文落在 `<日期>/<碎片目录>/content.md`，同一目录里还可以
  /// 平铺若干资料文档（`*.md`，见 [DiarySegmentDocNames]）。
  /// 旧形态的平铺文件（`<日期>/seg_xxx.md`）在这次写入时被升级：目录形态写好
  /// 后，平铺文件随"不再被引用"一起删掉，不留两份。
  Future<void> _writeDayContent(String dateKey, String content) async {
    final directory = _dayDirectoryFor(dateKey);
    final main = await _prepareMainFile(dateKey);
    final previousFiles = await _referencedSegmentFiles(dateKey);

    final rendered = <DiaryBlock>[];
    final written = <String>{};
    for (final block in DiarySegmentMarkdown.splitBlocks(content)) {
      if (block is! DiarySegmentBlock) {
        rendered.add(block);
        continue;
      }
      final target = DiarySegmentFile.contentPathFor(block.id);
      final targetSegments = DiarySegmentFile.targetSegments(target);
      if (targetSegments != null) {
        // D6：内存里相对当天目录，写回磁盘时改回相对碎片目录。
        final folder = targetSegments.first;
        block.body = DiaryAttachmentMarkdown.removeFolderPrefix(
          block.body,
          folder,
        );
        for (final log in block.logs) {
          log.text = DiaryAttachmentMarkdown.removeFolderPrefix(
            log.text,
            folder,
          );
        }
      }
      if (written.add(target)) {
        if (targetSegments == null) {
          rendered.add(
            DiaryTextBlock(DiarySegmentFile.referenceLine(block.title, target)),
          );
          continue;
        }
        final segmentFile = File(
          p.joinAll([directory.path, ...targetSegments]),
        );
        await segmentFile.parent.create(recursive: true);
        final text = DiarySegmentFile.serialize(block);
        // 只有真正变化才落盘：一次保存通常只有一段 Segment 被改过。
        if (!await segmentFile.exists() ||
            await segmentFile.readAsString() != text) {
          await writeStringAtomically(segmentFile, text);
        }
      }
      rendered.add(
        DiaryTextBlock(DiarySegmentFile.referenceLine(block.title, target)),
      );
    }

    // 本次不再被引用的 Segment 随引用一起消失：引用是"这一段还在不在"
    // 的唯一依据，删除 Segment 靠的就是这一步。目录形态删整个目录，
    // 平铺形态删文件。
    for (final target in previousFiles.difference(written)) {
      await _releaseRemovedSegment(directory, target);
    }

    final mainText = DiarySegmentMarkdown.joinBlocks(rendered);
    if (mainText.trim().isEmpty) {
      if (await main.exists()) {
        await main.delete();
      }
    } else {
      await writeStringAtomically(main, mainText);
    }

    await _pruneDayDirectory(dateKey);
  }

  /// 处理一个不再被引用的碎片目标。
  ///
  /// 目录形态（`<目录>/content.md`）删整个目录；平铺形态（`<文件名>.md`）
  /// 没有目录，删文件本身。
  Future<void> _releaseRemovedSegment(
    Directory dayDirectory,
    String target,
  ) async {
    final segments = DiarySegmentFile.targetSegments(target);
    if (segments == null) {
      return;
    }
    if (segments.length < 2) {
      await _deleteQuietly(File(p.join(dayDirectory.path, segments.first)));
      return;
    }

    final folder = segments.first;
    await _deleteDirectoryQuietly(Directory(p.join(dayDirectory.path, folder)));
  }

  /// 对账并修复一天：修引用行标题、主文件丢失时按 Segment 文件重建清单。
  ///
  /// 孤儿文件只在报告里返回，不删除——用户可能手动改过文件。
  Future<DiaryRepairReport> repairDate(String dateKey) {
    return _synchronized(dateKey, () async {
      final directory = _dayDirectoryFor(dateKey);
      if (!await directory.exists()) {
        return const DiaryRepairReport();
      }
      return DiaryRepair(
        dayDirectory: directory,
        mainFileName: '${_validatedDateKey(dateKey)}.md',
      ).run();
    });
  }

  /// 在当天正文末尾追加一段 Segment（选区转 Segment、编辑器新建 Segment 等复用）。
  ///
  /// 只追加、不动已有内容；Segment 内容照常拆成独立文件。
  Future<void> appendSegment(String dateKey, DiarySegmentBlock segment) {
    return _synchronized(dateKey, () async {
      final day = await _readDay(dateKey);
      final page = DiaryPage(
        id: 'pg_${segment.id.replaceFirst(RegExp(r'^seg_'), '')}',
        title: segment.title,
        body: segment.body,
        status: segment.status,
        tags: [...segment.tags],
        created: segment.created,
      );
      await _saveDay(dateKey, [...day.pages, page]);
    });
  }

  /// 主文件当前引用到的 Segment 文件名。
  Future<Set<String>> _referencedSegmentFiles(String dateKey) async {
    final file = await _locateMainFile(dateKey);
    if (file == null) {
      return <String>{};
    }
    final raw = await file.readAsString();
    final names = <String>{};
    for (final line in raw.split('\n')) {
      final name = DiarySegmentFile.referenceTarget(line);
      if (name != null) {
        names.add(name);
      }
    }
    return names;
  }

  static String _lockKey(String dayPath) {
    final normalized = p.normalize(p.absolute(dayPath));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  static Future<T> _synchronized<T>(
    String dateKey,
    Future<T> Function() action,
  ) {
    final key = _lockKey(dateKey);
    final previous = _locks[key] ?? Future<void>.value();
    final completer = Completer<void>();
    _locks[key] = completer.future;
    return previous.then((_) => action()).whenComplete(() {
      completer.complete();
      if (identical(_locks[key], completer.future)) {
        _locks.remove(key);
      }
    });
  }

  /// 把旧布局迁到新布局，一天一次、可重复执行，返回实际改动的天数。
  ///
  /// 主文件 `<date>.md` 搬进 `<date>/<date>.md`，同一天的内联 Segment 拆成
  /// 独立文件、平铺碎片升级成目录形态，全部在**同一把日期锁**内完成。
  /// 本地附件不在这里处理：它们由 `DiaryLocalAttachmentMigration` 迁进资料库。
  Future<int> migrateToDirectoryLayout() async {
    // 只有正文的日期；只有附件没有正文的日子由附件迁移负责。
    final dates = await entryDates();
    var migrated = 0;
    for (final dateKey in dates) {
      final changed = await _synchronized(
        dateKey,
        () => _migrateDayLayout(dateKey),
      );
      if (changed) {
        migrated++;
      }
    }
    return migrated;
  }

  Future<bool> _migrateDayLayout(String dateKey) async {
    var changed = false;

    // 1. 主文件先进目录，后面才能原地改写正文。
    final hadLegacyMain = await _legacyFileFor(dateKey).exists();
    final main = await _prepareMainFile(dateKey);
    if (hadLegacyMain) {
      changed = true;
    }

    // 2. 内联 Segment 拆成独立文件，主文件只留引用行。
    if (await main.exists()) {
      final content = await main.readAsString();
      if (content.contains('segment:start')) {
        await _writeDayContent(dateKey, content);
        changed = true;
      } else if (changed) {
        await writeStringAtomically(main, content);
      }

      // 3. 碎片升级成目录形态：读成内联形态再写回，写端就会拆成
      //    `<碎片目录>/content.md`，旧平铺文件随引用消失被删掉。
      if (await _upgradeFlatSegments(dateKey)) {
        changed = true;
      }
    }
    return changed;
  }

  /// 把仍是平铺形态的碎片升级成目录形态；这次真的升级了才返回 true。
  ///
  /// 已经升级过的日子再跑一次找不到平铺文件，直接返回 false——迁移命令
  /// 统计的是"改动的天数"，不能每次启动都把旧日子算成改过。
  Future<bool> _upgradeFlatSegments(String dateKey) async {
    final directory = _dayDirectoryFor(dateKey);
    if (!await directory.exists()) {
      return false;
    }
    final mainPath = _fileFor(dateKey).path;
    var hasFlat = false;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File &&
          entity.path != mainPath &&
          p.extension(entity.path).toLowerCase() ==
              DiarySegmentFile.extension) {
        hasFlat = true;
        break;
      }
    }
    if (!hasFlat) {
      return false;
    }
    final inline = await _readDayContent(dateKey);
    if (!inline.contains('segment:start')) {
      return false;
    }
    await _writeDayContent(dateKey, inline);
    return true;
  }

  Future<Set<String>> entryDates() async {
    if (!await _directory.exists()) {
      return <String>{};
    }

    final dates = <String>{};
    await for (final entity in _directory.list()) {
      if (entity is File) {
        // 旧布局：`<date>.md`。
        if (p.extension(entity.path).toLowerCase() != '.md') {
          continue;
        }
        final name = p.basenameWithoutExtension(entity.path);
        if (_dateKeyPattern.hasMatch(name)) {
          dates.add(name);
        }
        continue;
      }
      if (entity is Directory) {
        // 新布局：目录里必须有同名主文件，才算是有效的一天。
        final name = p.basename(entity.path);
        if (!_dateKeyPattern.hasMatch(name)) {
          continue;
        }
        final main = File(p.join(entity.path, '$name.md'));
        if (await main.exists()) {
          dates.add(name);
        }
      }
    }
    return dates;
  }

  /// 碎片所属的日期：按碎片目录名在日期目录里找。
  ///
  /// 碎片 id 派生出目录名，目录住在它所属那天的日期目录下；找不到返回 null
  /// （碎片还没落盘，或已经不存在）。
  Future<String?> dateKeyForSegment(String segmentId) async {
    final folder = DiaryPageFile.directoryNameFor(segmentId);
    if (!await _directory.exists()) {
      return null;
    }
    await for (final entity in _directory.list(followLinks: false)) {
      if (entity is! Directory) {
        continue;
      }
      final name = p.basename(entity.path);
      if (!_dateKeyPattern.hasMatch(name)) {
        continue;
      }
      final segmentDirectory = Directory(
        p.join(entity.path, DiaryPageFile.pagesDirectoryName, folder),
      );
      if (await segmentDirectory.exists()) {
        return name;
      }
    }
    return null;
  }

  /// 读取碎片正文（磁盘形态）。
  Future<String> segmentBody(String dateKey, String segmentId) {
    return _synchronized(dateKey, () => _segmentBodyFor(dateKey, segmentId));
  }

  /// 页目录：`<日期>/pages/<页 id>`。
  Directory _segmentDirectoryFor(String dateKey, String segmentId) {
    return Directory(
      p.join(
        _dayDirectoryFor(dateKey).path,
        DiaryPageFile.pagesDirectoryName,
        DiaryPageFile.directoryNameFor(segmentId),
      ),
    );
  }

  /// 资料条目目录的绝对路径；还没落盘时返回 null。
  ///
  /// 「在资源管理器中打开」用它拿到真实目录，不动任何文件。
  Future<String?> segmentDirectoryPath(String dateKey, String segmentId) async {
    final directory = _segmentDirectoryFor(dateKey, segmentId);
    return await directory.exists() ? directory.path : null;
  }

  /// 列出资料条目里的全部文档：主文档（`content.md`）排最前，其余按标题排序。
  ///
  /// 目录还不存在（碎片没落盘）时返回空列表，不抛异常。
  Future<List<DiarySegmentDoc>> segmentDocs(String dateKey, String segmentId) {
    return _synchronized(dateKey, () => _segmentDocsFor(dateKey, segmentId));
  }

  Future<List<DiarySegmentDoc>> _segmentDocsFor(
    String dateKey,
    String segmentId,
  ) async {
    final directory = _segmentDirectoryFor(dateKey, segmentId);
    if (!await directory.exists()) {
      return const <DiarySegmentDoc>[];
    }
    final docs = <DiarySegmentDoc>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) {
        continue;
      }
      final name = p.basename(entity.path);
      if (!name.toLowerCase().endsWith(DiarySegmentDocNames.extension)) {
        continue;
      }
      final primary = DiarySegmentDocNames.isPrimary(name);
      if (!primary && !DiarySegmentDocNames.isValid(name)) {
        continue;
      }
      String text;
      try {
        text = await entity.readAsString();
      } on FileSystemException {
        text = '';
      }
      final stat = await entity.stat();
      docs.add(
        DiarySegmentDoc(
          fileName: name,
          title: primary
              ? _primaryDocTitle(text)
              : DiarySegmentDocNames.titleFrom(name, text),
          size: stat.size,
          modifiedAt: stat.modified,
          isPrimary: primary,
        ),
      );
    }
    docs.sort((a, b) {
      if (a.isPrimary != b.isPrimary) {
        return a.isPrimary ? -1 : 1;
      }
      final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      return byTitle != 0
          ? byTitle
          : a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase());
    });
    return docs;
  }

  /// 主文档的展示标题取 segment 头里的标题；解析不到时退回「主文档」。
  String _primaryDocTitle(String text) {
    final page = DiaryPageFile.parse(text, fallbackId: '');
    final title = page.title.trim();
    return title.isEmpty ? '主文档' : title;
  }

  /// 读一份文档的原始 Markdown。
  Future<String> readSegmentDoc(
    String dateKey,
    String segmentId,
    String fileName,
  ) {
    return _synchronized(dateKey, () async {
      final file = _segmentDocFile(dateKey, segmentId, fileName);
      if (!await file.exists()) {
        throw DiarySegmentDocException('文档不存在：$fileName');
      }
      return file.readAsString();
    });
  }

  /// 读全部文档的原始 Markdown（键是文件名）。
  ///
  /// 参考资料区要扫描所有文档里的 `library://` 引用，不能只看主文档。
  Future<Map<String, String>> segmentDocTexts(
    String dateKey,
    String segmentId,
  ) {
    return _synchronized(dateKey, () async {
      final docs = await _segmentDocsFor(dateKey, segmentId);
      final result = <String, String>{};
      for (final doc in docs) {
        final file = File(
          p.join(_segmentDirectoryFor(dateKey, segmentId).path, doc.fileName),
        );
        if (!await file.exists()) {
          continue;
        }
        result[doc.fileName] = await file.readAsString();
      }
      return result;
    });
  }

  /// 写一份文档（原子写）。主文档与额外文档都走这里；主文档的 segment 头由
  /// 编辑弹窗负责，纯文档编辑器不会碰它。
  Future<void> saveSegmentDoc(
    String dateKey,
    String segmentId,
    String fileName,
    String content,
  ) {
    return _synchronized(dateKey, () async {
      final file = _segmentDocFile(dateKey, segmentId, fileName);
      if (!await file.exists()) {
        throw DiarySegmentDocException('文档不存在：$fileName');
      }
      await writeStringAtomically(file, content);
    });
  }

  /// 在资料条目里新建一份普通文档（不会建主文档）。
  ///
  /// 还没有落盘（目录里没有 `content.md`）时拒绝：先保存碎片，避免建出
  /// 一个没有主文档的孤儿目录。
  Future<DiarySegmentDoc> createSegmentDoc(
    String dateKey,
    String segmentId, {
    String? name,
  }) {
    return _synchronized(dateKey, () async {
      final directory = _segmentDirectoryFor(dateKey, segmentId);
      final primary = File(
        p.join(directory.path, DiaryPageFile.contentFileName),
      );
      if (!await primary.exists()) {
        throw const DiarySegmentDocException('这条碎片还没有落盘，先保存再新建文档');
      }
      final existing = <String>[];
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) {
          continue;
        }
        final fileName = p.basename(entity.path);
        if (fileName.toLowerCase().endsWith(DiarySegmentDocNames.extension)) {
          existing.add(fileName);
        }
      }
      final desired = DiarySegmentDocNames.uniqueName(
        existing,
        DiarySegmentDocNames.sanitize(name ?? DiarySegmentDocNames.defaultStem),
      );
      final file = File(p.join(directory.path, desired));
      final title = p.basenameWithoutExtension(desired).trim();
      await writeStringAtomically(file, '# $title\n');
      final stat = await file.stat();
      return DiarySegmentDoc(
        fileName: desired,
        title: title,
        size: stat.size,
        modifiedAt: stat.modified,
        isPrimary: false,
      );
    });
  }

  /// 重命名一份普通文档；主文档名固定为 `content.md`，不许改。
  ///
  /// 返回清洗后的新文件名。当天主文件不引用额外文档，所以改名不需要改写
  /// 任何引用；正文里的 `library://` 引用也不含文档名。
  Future<String> renameSegmentDoc(
    String dateKey,
    String segmentId,
    String fileName,
    String newName,
  ) {
    return _synchronized(dateKey, () async {
      if (DiarySegmentDocNames.isPrimary(fileName)) {
        throw const DiarySegmentDocException('主文档不能重命名');
      }
      final from = _segmentDocFile(dateKey, segmentId, fileName);
      if (!await from.exists()) {
        throw DiarySegmentDocException('文档不存在：$fileName');
      }
      final target = DiarySegmentDocNames.sanitize(newName);
      if (DiarySegmentDocNames.isPrimary(target)) {
        throw const DiarySegmentDocException('content.md 是主文档名，不能占用');
      }
      final to = File(p.join(p.dirname(from.path), target));
      if (p.equals(from.path, to.path)) {
        return target;
      }
      if (await to.exists()) {
        throw DiarySegmentDocException('已存在同名文档：$target');
      }
      try {
        await from.rename(to.path);
      } on FileSystemException catch (error) {
        throw DiarySegmentDocException('无法重命名文档：${error.message}');
      }
      return target;
    });
  }

  /// 删除一份普通文档；主文档不能删（删主文档等于删掉整个碎片）。
  Future<void> deleteSegmentDoc(
    String dateKey,
    String segmentId,
    String fileName,
  ) {
    return _synchronized(dateKey, () async {
      if (DiarySegmentDocNames.isPrimary(fileName)) {
        throw const DiarySegmentDocException('主文档不能删除');
      }
      final file = _segmentDocFile(dateKey, segmentId, fileName);
      if (!await file.exists()) {
        return;
      }
      try {
        await file.delete();
      } on FileSystemException catch (error) {
        throw DiarySegmentDocException('无法删除文档：${error.message}');
      }
    });
  }

  /// 这个碎片是否还有主文档之外的额外文档。
  ///
  /// 「取消碎片」会把主文档正文还原进当天日记并删掉碎片目录，多文档时
  /// 额外文档会跟着丢，所以调用方要先问它。
  Future<bool> segmentHasExtraDocs(String dateKey, String segmentId) async {
    final docs = await segmentDocs(dateKey, segmentId);
    return docs.any((doc) => !doc.isPrimary);
  }

  /// 单个资料条目的文档/引用统计；没落盘时返回空统计。
  Future<SegmentDocStats> segmentDocStats(
    String dateKey,
    String segmentId,
  ) async {
    final stats = await segmentDocStatsForDate(dateKey);
    return stats[DiarySegmentFile.directoryNameFor(segmentId)] ??
        const SegmentDocStats();
  }

  /// 某一天全部资料条目的文档/引用统计，键是碎片目录名。
  ///
  /// 一次目录遍历同时算「额外文档数」和「`library://item/` 引用次数」，
  /// 供当天卡片角标与主题时间线共用，避免每张卡片各自读一遍文件。
  Future<Map<String, SegmentDocStats>> segmentDocStatsForDate(String dateKey) {
    return _synchronized(dateKey, () async {
      final directory = _dayDirectoryFor(dateKey);
      if (!await directory.exists()) {
        return const <String, SegmentDocStats>{};
      }
      final pagesDirectory = Directory(
        p.join(directory.path, DiaryPageFile.pagesDirectoryName),
      );
      if (!await pagesDirectory.exists()) {
        return const <String, SegmentDocStats>{};
      }
      final result = <String, SegmentDocStats>{};
      await for (final entity in pagesDirectory.list(followLinks: false)) {
        if (entity is! Directory) {
          continue;
        }
        final name = p.basename(entity.path);
        final primary = File(
          p.join(entity.path, DiaryPageFile.contentFileName),
        );
        if (!await primary.exists()) {
          // 没有主文档的目录不是资料条目（可能是当天附件目录）。
          continue;
        }
        var extraDocs = 0;
        var libraryRefs = 0;
        await for (final child in entity.list(followLinks: false)) {
          if (child is! File) {
            continue;
          }
          final fileName = p.basename(child.path);
          if (!fileName.toLowerCase().endsWith('.md')) {
            continue;
          }
          if (!DiarySegmentDocNames.isPrimary(fileName)) {
            extraDocs++;
          }
          libraryRefs += await _countLibraryRefs(child);
        }
        if (extraDocs > 0 || libraryRefs > 0) {
          result[name] = SegmentDocStats(
            extraDocs: extraDocs,
            libraryRefs: libraryRefs,
          );
        }
      }
      return result;
    });
  }

  /// 统计一份文档里的资料库引用次数。
  ///
  /// 超过 4 MB 的文档跳过扫描：引用行总在文件靠前或正文里，但为了不把
  /// 大文档整个读进内存，宁可少算也不拖慢当天加载。
  Future<int> _countLibraryRefs(File file) async {
    try {
      final stat = await file.stat();
      if (stat.size > 4 * 1024 * 1024) {
        return 0;
      }
      final text = await file.readAsString();
      return RegExp('library://item/').allMatches(text).length;
    } on FileSystemException {
      return 0;
    }
  }

  /// 当天所有资料条目的额外文档（正文 + 文件名 + 所属资料标题）。
  ///
  /// 供跨天搜索与 CLI 使用：主文档已经内联在当天正文里，这里只返回额外文档；
  /// 超过 [maxBytes] 的文档跳过，避免一次搜索把大文件全读进内存。
  Future<List<({String segmentId, String title, String fileName, String text})>>
  extraDocsForDate(String dateKey, {int maxBytes = 1024 * 1024}) {
    return _synchronized(dateKey, () async {
      final directory = _dayDirectoryFor(dateKey);
      if (!await directory.exists()) {
        return const <
          ({String segmentId, String title, String fileName, String text})
        >[];
      }
      final pagesDirectory = Directory(
        p.join(directory.path, DiaryPageFile.pagesDirectoryName),
      );
      if (!await pagesDirectory.exists()) {
        return const <
          ({String segmentId, String title, String fileName, String text})
        >[];
      }
      final result =
          <({String segmentId, String title, String fileName, String text})>[];
      await for (final entity in pagesDirectory.list(followLinks: false)) {
        if (entity is! Directory) {
          continue;
        }
        final contentFile = File(
          p.join(entity.path, DiaryPageFile.contentFileName),
        );
        if (!await contentFile.exists()) {
          continue;
        }
        var segmentId = p.basename(entity.path);
        var title = '';
        try {
          final page = DiaryPageFile.parse(
            await contentFile.readAsString(),
            fallbackId: segmentId,
          );
          final id = page.id.trim();
          if (id.isNotEmpty) {
            segmentId = id;
          }
          title = page.title.trim();
        } on FileSystemException {
          // 主文档读不出来时按目录名兜底，搜索结果仍可跳转。
        }
        await for (final child in entity.list(followLinks: false)) {
          if (child is! File) {
            continue;
          }
          final fileName = p.basename(child.path);
          if (!fileName.toLowerCase().endsWith(
            DiarySegmentDocNames.extension,
          )) {
            continue;
          }
          if (DiarySegmentDocNames.isPrimary(fileName)) {
            continue;
          }
          final stat = await child.stat();
          if (stat.size > maxBytes) {
            continue;
          }
          String text;
          try {
            text = await child.readAsString();
          } on FileSystemException {
            continue;
          }
          result.add((
            segmentId: segmentId,
            title: title.isEmpty ? segmentId : title,
            fileName: fileName,
            text: text,
          ));
        }
      }
      return result;
    });
  }

  File _segmentDocFile(String dateKey, String segmentId, String fileName) {
    final name = p.basename(fileName);
    if (name != fileName || !DiarySegmentDocNames.isValid(name)) {
      throw DiarySegmentDocException('文档名不合法：$fileName');
    }
    return File(p.join(_segmentDirectoryFor(dateKey, segmentId).path, name));
  }

  /// 读碎片正文（磁盘形态：链接相对碎片目录）。
  Future<String> _segmentBodyFor(String dateKey, String segmentId) async {
    final file = File(
      p.join(
        _dayDirectoryFor(dateKey).path,
        DiaryPageFile.pagesDirectoryName,
        DiaryPageFile.directoryNameFor(segmentId),
        DiaryPageFile.contentFileName,
      ),
    );
    if (!await file.exists()) {
      return '';
    }
    return DiaryPageFile.parse(
      await file.readAsString(),
      fallbackId: segmentId,
    ).body;
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // 删不掉就留着，下次保存时会再清一次。
    }
  }

  /// 静默删除整个碎片目录。
  static Future<void> _deleteDirectoryQuietly(Directory directory) async {
    try {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } on FileSystemException {
      // 目录被占用时保留，不影响其它碎片。
    }
  }

  Future<void> migrateFromDatabase(Database db) async {
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name = 'diary_entries'",
    );
    if (tables.isEmpty) {
      return;
    }

    final rows = await db.query('diary_entries');
    for (final row in rows) {
      final dateKey = row['date'] as String?;
      final content = row['content'] as String? ?? '';
      if (dateKey == null ||
          !_dateKeyPattern.hasMatch(dateKey) ||
          content.trim().isEmpty) {
        continue;
      }

      final file = _fileFor(dateKey);
      // 两种布局里已有内容就跳过，避免把旧数据再导入一份。
      if (await file.exists() || await _legacyFileFor(dateKey).exists()) {
        continue;
      }
      await file.parent.create(recursive: true);
      await writeStringAtomically(file, content);
    }

    // 迁移成功后删掉旧表：否则每次解锁都会再扫一遍，而且用户在文件布局下
    // 删除某天日记后，下一次解锁又会从残留行把它写回来。
    // 迁移本身可重入，中断时下次继续；只有完整走完才执行 DROP。
    try {
      await db.execute('DROP TABLE IF EXISTS diary_entries');
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Diary',
        '清理已迁移的 diary_entries 表失败，下次启动会重试',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
