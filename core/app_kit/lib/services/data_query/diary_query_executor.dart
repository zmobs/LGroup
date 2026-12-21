import '../../core/app_logger.dart';
import '../../data/diary_pages.dart';
import '../../data/diary_repository.dart';
import 'data_query_executor.dart';

/// 一次 list / search 最多返回的日记条数。
const int kDiaryQueryMaxEntries = 50;

/// 单篇正文最多回传的字符数，对齐远程 diary.read 的口径。
const int kDiaryQueryMaxContentChars = 20000;

/// search 最多扫描的天数，避免一次请求遍历整个日记库。
const int kDiaryQueryMaxScanDays = 400;

/// 关键词长度上限，防止超长模式拖慢扫描。
const int kDiaryQueryMaxKeywordChars = 100;

final RegExp _dateKeyPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

bool _isValidDateKey(String? value) =>
    value != null &&
    _dateKeyPattern.hasMatch(value) &&
    DateTime.tryParse(value) != null;

/// 主终端侧「日记」只读执行器。
///
/// 只调用 [DiaryRepository] 的只读 API（entryDates / contentFor），不写文件、
/// 不改数据库。授权由注入的 [authorize] 按 worker 注入的可信 requesterTerminalId
/// 决定；结果只含日期键与正文，绝不带本地绝对路径。
class DiaryQueryExecutor implements DataQueryExecutor {
  DiaryQueryExecutor({
    required this.repository,
    required this.authorize,
    this.maxEntries = kDiaryQueryMaxEntries,
    this.maxContentChars = kDiaryQueryMaxContentChars,
    this.maxScanDays = kDiaryQueryMaxScanDays,
  });

  @override
  String get domain => 'diary';

  @override
  Set<String> get ops => const <String>{'list', 'get', 'search'};

  final DiaryRepository repository;

  /// 按发起方 terminalId 决定是否允许读日记；由组合根接到配对名额授权器。
  final Future<bool> Function(String requesterTerminalId) authorize;

  final int maxEntries;
  final int maxContentChars;
  final int maxScanDays;

  @override
  Future<Map<String, Object?>> query({
    required String op,
    required String requesterTerminalId,
    Map<String, dynamic> args = const <String, dynamic>{},
  }) async {
    if (!await authorize(requesterTerminalId)) {
      return _audit(
        op,
        requesterTerminalId,
        _failure(DataQueryErrorCodes.denied),
      );
    }
    try {
      final result = switch (op) {
        'list' => await _list(args),
        'get' => await _get(args),
        'search' => await _search(args),
        _ => _failure(DataQueryErrorCodes.invalidOp),
      };
      return _audit(op, requesterTerminalId, result);
    } catch (_) {
      // 不回显异常文本：里面可能带本地路径或标题内容。
      return _audit(
        op,
        requesterTerminalId,
        _failure(DataQueryErrorCodes.unavailable),
      );
    }
  }

  Future<Map<String, Object?>> _list(Map<String, dynamic> args) async {
    final limit = _readLimit(args);
    final dates = (await repository.entryDates()).toList()..sort();
    final newestFirst = dates.reversed.toList();
    final take = limit < newestFirst.length ? limit : newestFirst.length;
    final entries = <Map<String, Object?>>[];
    for (final id in newestFirst.take(take)) {
      final content = await repository.contentFor(id);
      entries.add(<String, Object?>{
        'id': id,
        'date': id,
        'title': _titleOf(content),
      });
    }
    return <String, Object?>{
      'ok': true,
      'entries': entries,
      'count': entries.length,
      'truncated': take < newestFirst.length,
    };
  }

  Future<Map<String, Object?>> _get(Map<String, dynamic> args) async {
    final id = args['id'];
    if (id is! String || !_isValidDateKey(id)) {
      return _failure(DataQueryErrorCodes.notFound);
    }
    final content = await repository.contentFor(id);
    if (content.isEmpty) {
      return _failure(DataQueryErrorCodes.notFound);
    }
    final truncated = content.length > maxContentChars;
    return <String, Object?>{
      'ok': true,
      'id': id,
      'date': id,
      'content': truncated ? content.substring(0, maxContentChars) : content,
      'truncated': truncated,
    };
  }

  Future<Map<String, Object?>> _search(Map<String, dynamic> args) async {
    final raw = args['keyword'];
    if (raw is! String) {
      return _failure(DataQueryErrorCodes.notFound);
    }
    final keyword = raw.trim();
    if (keyword.isEmpty || keyword.length > kDiaryQueryMaxKeywordChars) {
      return _failure(DataQueryErrorCodes.notFound);
    }
    final limit = _readLimit(args);
    final dates = (await repository.entryDates()).toList()..sort();
    final newestFirst = dates.reversed.toList();
    final scanDays = newestFirst.length > maxScanDays
        ? maxScanDays
        : newestFirst.length;
    final hits = <Map<String, Object?>>[];
    final lower = keyword.toLowerCase();
    for (final id in newestFirst.take(scanDays)) {
      final content = await repository.contentFor(id);
      final index = content.toLowerCase().indexOf(lower);
      if (index >= 0) {
        hits.add(<String, Object?>{
          'id': id,
          'date': id,
          'title': _titleOf(content),
          'snippet': _snippetOf(content, index, keyword.length),
        });
      }
      // 资料条目的额外文档不在当天正文里，单独扫一遍；命中项带上资料与文档名，
      // 分身据此能判断是主内容还是某份资料文档命中。
      if (hits.length < limit) {
        for (final doc in await repository.extraDocsForDate(id)) {
          final docIndex = doc.text.toLowerCase().indexOf(lower);
          if (docIndex < 0) {
            continue;
          }
          hits.add(<String, Object?>{
            'id': id,
            'date': id,
            'title': doc.title,
            'snippet': _snippetOf(doc.text, docIndex, keyword.length),
            'segment': doc.segmentId,
            'doc': doc.fileName,
          });
          if (hits.length >= limit) {
            break;
          }
        }
      }
      if (hits.length >= limit) {
        break;
      }
    }
    return <String, Object?>{
      'ok': true,
      'hits': hits,
      'count': hits.length,
      'truncated': scanDays < newestFirst.length || hits.length >= limit,
    };
  }

  int _readLimit(Map<String, dynamic> args) {
    final raw = args['limit'];
    if (raw is! num) {
      return 20;
    }
    final value = raw.round();
    if (value < 1) {
      return 1;
    }
    return value > maxEntries ? maxEntries : value;
  }

  /// 标题：优先取靠前的非空页标题，没有标题时退回第一行正文。
  ///
  /// [content] 是 `contentFor` 拼出来的正文，多页时带 `page:start` 标记，
  /// 直接取第一行会把标记当成标题。
  static String _titleOf(String content) {
    final pages = DiaryPages.split(content);
    for (final page in pages) {
      final title = page.title.trim();
      if (title.isNotEmpty) {
        return _clipTitle(title);
      }
    }
    for (final page in pages) {
      for (final line in page.body.split('\n')) {
        final text = line.trim();
        if (text.isEmpty) {
          continue;
        }
        return _clipTitle(text.replaceFirst(RegExp(r'^#{1,6}\s*'), '').trim());
      }
    }
    return '';
  }

  static String _clipTitle(String title) =>
      title.length > 120 ? title.substring(0, 120) : title;

  /// 命中处的短摘要，便于分身判断要不要取全文。
  static String _snippetOf(String content, int index, int keywordLength) {
    const radius = 60;
    final start = index > radius ? index - radius : 0;
    final end = (index + keywordLength + radius < content.length)
        ? index + keywordLength + radius
        : content.length;
    final snippet = content.substring(start, end).replaceAll('\n', ' ').trim();
    return snippet.length > 200 ? snippet.substring(0, 200) : snippet;
  }

  Map<String, Object?> _failure(String code) => <String, Object?>{
    'ok': false,
    'code': code,
  };

  /// 审计只记操作、发起方、结果码与条数；不记标题、正文或本地路径。
  Map<String, Object?> _audit(
    String op,
    String requesterTerminalId,
    Map<String, Object?> result,
  ) {
    AppLogger.instance.info(
      'DiaryQuery',
      'op=$op requester=$requesterTerminalId '
          'result=${result['code'] ?? 'ok'} count=${result['count'] ?? '-'}',
    );
    return result;
  }
}
