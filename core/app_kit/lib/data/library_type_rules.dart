import 'package:path/path.dart' as p;

import '../models/library_bucket.dart';

/// 一条「后缀 → 分类」规则。
///
/// [extension] 一定是小写、不带点；[locked] 为真时界面不能改归类（图片、视频）。
class LibraryTypeRule {
  const LibraryTypeRule({
    required this.extension,
    required this.bucket,
    this.locked = false,
  });

  final String extension;
  final LibraryBucket bucket;
  final bool locked;

  LibraryTypeRule copyWith({LibraryBucket? bucket, bool? locked}) {
    return LibraryTypeRule(
      extension: extension,
      bucket: bucket ?? this.bucket,
      locked: locked ?? this.locked,
    );
  }

  @override
  String toString() => '$extension -> ${bucket.databaseValue}';
}

/// 全局后缀规则表。
///
/// 一个后缀只能属于一个分类（规则表主键保证），没有规则的后缀兜底到
/// [LibraryBucket.attachment]。所有入口共用这一份判定，不要在页面里按扩展名另写一套。
class LibraryTypeRules {
  const LibraryTypeRules([this._rules = const <String, LibraryTypeRule>{}]);

  static const LibraryTypeRules empty = LibraryTypeRules(
    <String, LibraryTypeRule>{},
  );

  final Map<String, LibraryTypeRule> _rules;

  /// 内置默认：图片按「Flutter 能渲染」收，视频按「能外部打开」收。
  static const Map<String, LibraryBucket> builtinBuckets =
      <String, LibraryBucket>{
        // 相册（锁定）
        'jpg': LibraryBucket.photo,
        'jpeg': LibraryBucket.photo,
        'png': LibraryBucket.photo,
        'gif': LibraryBucket.photo,
        'webp': LibraryBucket.photo,
        'bmp': LibraryBucket.photo,
        'heic': LibraryBucket.photo,
        'heif': LibraryBucket.photo,
        // 视频库（锁定）
        'mp4': LibraryBucket.video,
        'mov': LibraryBucket.video,
        'm4v': LibraryBucket.video,
        'avi': LibraryBucket.video,
        'mkv': LibraryBucket.video,
        'webm': LibraryBucket.video,
        'wmv': LibraryBucket.video,
        'flv': LibraryBucket.video,
        'mpg': LibraryBucket.video,
        'mpeg': LibraryBucket.video,
        '3gp': LibraryBucket.video,
        'ts': LibraryBucket.video,
        'm2ts': LibraryBucket.video,
        // 文档库（可改）
        'md': LibraryBucket.document,
        'markdown': LibraryBucket.document,
        'txt': LibraryBucket.document,
        'pdf': LibraryBucket.document,
      };

  static const Set<String> _photoExtensions = <String>{
    'jpg',
    'jpeg',
    'png',
    'gif',
    'webp',
    'bmp',
    'heic',
    'heif',
  };

  static const Set<String> _videoExtensions = <String>{
    'mp4',
    'mov',
    'm4v',
    'avi',
    'mkv',
    'webm',
    'wmv',
    'flv',
    'mpg',
    'mpeg',
    '3gp',
    'ts',
    'm2ts',
  };

  /// 图片/视频后缀：归类锁定。
  static bool isLockedExtension(String extension) =>
      _photoExtensions.contains(extension) ||
      _videoExtensions.contains(extension);

  static bool isBuiltinExtension(String extension) =>
      builtinBuckets.containsKey(normalizeExtension(extension));

  static LibraryBucket builtinBucketFor(String extension) =>
      builtinBuckets[normalizeExtension(extension)] ?? LibraryBucket.attachment;

  /// 规则表初始内容：只写与兜底值不同的内置后缀。
  static List<LibraryTypeRule> defaultRules() {
    return [
      for (final entry in builtinBuckets.entries)
        LibraryTypeRule(
          extension: entry.key,
          bucket: entry.value,
          locked: isLockedExtension(entry.key),
        ),
    ];
  }

  /// 小写、去掉前导点、只保留最后一段。
  static String normalizeExtension(String raw) {
    var text = raw.trim().toLowerCase();
    if (text.contains('.')) {
      text = text.substring(text.lastIndexOf('.') + 1);
    }
    return text;
  }

  /// 后缀格式：1–10 位小写字母或数字。
  static bool isValidExtensionFormat(String extension) =>
      RegExp(r'^[a-z0-9]{1,10}$').hasMatch(extension);

  static String extensionOfFileName(String fileName) =>
      normalizeExtension(p.extension(fileName));

  LibraryTypeRule? ruleFor(String extension) =>
      _rules[normalizeExtension(extension)];

  LibraryBucket bucketForExtension(String extension) =>
      ruleFor(extension)?.bucket ?? LibraryBucket.attachment;

  LibraryBucket bucketForFileName(String fileName) =>
      bucketForExtension(extensionOfFileName(fileName));

  bool isLocked(String extension) => ruleFor(extension)?.locked ?? false;

  /// 按分类、再按后缀排序，供规则对话框稳定展示。
  List<LibraryTypeRule> get all {
    final rules = _rules.values.toList()
      ..sort((a, b) {
        final byBucket = a.bucket.index.compareTo(b.bucket.index);
        return byBucket != 0 ? byBucket : a.extension.compareTo(b.extension);
      });
    return rules;
  }

  LibraryTypeRules withRule(LibraryTypeRule rule) {
    return LibraryTypeRules(<String, LibraryTypeRule>{
      ..._rules,
      normalizeExtension(rule.extension): rule,
    });
  }

  LibraryTypeRules withoutExtension(String extension) {
    final next = <String, LibraryTypeRule>{..._rules};
    next.remove(normalizeExtension(extension));
    return LibraryTypeRules(next);
  }
}
